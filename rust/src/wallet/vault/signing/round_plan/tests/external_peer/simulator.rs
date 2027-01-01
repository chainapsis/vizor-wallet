//! Public synthetic vectors only. Do not print review data, addresses or frames.
use super::*;
use serde_json::Value;
use vizor_vault_protocol::signing_limits::REVIEW_JSON_BYTES;

pub(super) const REVIEW_LINE: usize = 8192 + 2 * REVIEW_JSON_BYTES;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Wire {
    v: u8,
    seq: u32,
    event: String,
    frame: Option<Vec<u8>>,
    stage: Option<String>,
    code: Option<String>,
    status: Option<String>,
    network: Option<String>,
    account_commitment: Option<String>,
    unique: Option<u32>,
    expected: Option<u32>,
    purpose: Option<String>,
    binding: Option<String>,
    review_json: Option<String>,
    frame_count: Option<u32>,
    coarser: Option<Vec<u32>>,
    repair: Option<u32>,
    slot: Option<u32>,
    side: Option<usize>,
    png: Option<String>,
}

pub(super) enum Event {
    Ready(String, String),
    Frame(Option<String>),
    Address(AddressResult),
    Refused(String),
    Reviewed {
        binding: String,
        purpose: String,
        raw: String,
    },
    Display(u32),
    Other,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct AddressResult {
    v: u8,
    seq: u32,
    event: String,
    pub address: String,
    pub verdict: u32,
    pub address_kind: u32,
    pub active_network: u32,
    pub detected_network: u32,
    pub receiver_mask: u32,
    orchard_state: u32,
    pub orchard_keys: u32,
    sapling_state: u32,
    transparent_state: u32,
    unsupported_mask: u32,
    search_limit: u32,
}
pub(super) fn decode(line: &[u8]) -> Option<Reply> {
    let wire: Wire = match serde_json::from_slice(line) {
        Ok(wire) => wire,
        Err(_) => {
            let r: AddressResult = serde_json::from_slice(line).ok()?;
            if r.v != 2
                || r.event != "address_verified"
                || line.len() > 8192
                || r.search_limit > 256
                || r.orchard_keys > 2
                || r.unsupported_mask & !r.receiver_mask != 0
                || [r.orchard_state, r.sapling_state, r.transparent_state]
                    .into_iter()
                    .any(|n| n > 5)
            {
                return None;
            }
            return Some(Reply {
                v: r.v,
                seq: r.seq,
                event: r.event.clone(),
                sim: Some(Event::Address(r)),
                frame: None,
                stage: None,
                code: None,
            });
        }
    };
    if wire.v != 2 || (line.len() > 8192 && wire.event != "reviewed") {
        return None;
    }
    let sim = match wire.event.as_str() {
        "ready" if matches!(wire.network.as_deref(), Some("testnet" | "mainnet")) => {
            Event::Ready(wire.account_commitment?, wire.network?)
        }
        "reviewed" => {
            let raw = wire.review_json?;
            if raw.len() > REVIEW_JSON_BYTES {
                return None;
            }
            Event::Reviewed {
                binding: wire.binding?,
                purpose: wire.purpose?,
                raw,
            }
        }
        "response_ready" | "account_ready" => {
            let count = wire.frame_count?;
            let coarser = wire.coarser?;
            let cycles = if wire.event == "response_ready" { 2 } else { 1 };
            let slots = cycles * coarser.iter().map(|n| u64::from(*n)).sum::<u64>()
                + u64::from(count)
                + u64::from(wire.repair?);
            if count == 0
                || count > vizor_vault_protocol::MAX_SIGNING_RESPONSE_SOURCE_PARTS
                || coarser.len() > 2
                || slots > vizor_vault_protocol::MAX_SIGNING_RESPONSE_SLOTS as u64
            {
                return None;
            }
            Event::Display(count)
        }
        "frame"
            if wire.side? <= vizor_vault_protocol::signing_limits::MAX_SIDE
                && (wire.slot? as usize) < vizor_vault_protocol::MAX_SIGNING_RESPONSE_SLOTS =>
        {
            Event::Frame(wire.png)
        }
        "progress" if wire.unique? > 0 && wire.expected? > 0 => Event::Other,
        "refused" if wire.code.as_deref() == Some("policy") => Event::Refused(wire.status?),
        "error" if wire.status.is_some() => Event::Other,
        "closed" | "cancelled" | "rejected" => Event::Other,
        _ => return None,
    };
    Some(Reply {
        v: wire.v,
        seq: wire.seq,
        event: wire.event,
        frame: wire.frame,
        stage: wire.stage,
        code: wire.code,
        sim: Some(sim),
    })
}

#[derive(Deserialize)]
pub(super) struct Review {
    schema_version: u32,
    profile: String,
    purpose: String,
    network: String,
    account_commitment: String,
    operation_id: String,
    request_digest: String,
    member_count: usize,
    #[serde(rename = "review_binding")]
    pub(super) binding: String,
    pub(super) content: Value,
}

impl Peer {
    pub(super) fn spawn_sim(account: &str, pq_keys: bool) -> Self {
        Self::on_network(account, pq_keys, "testnet")
    }
    pub(super) fn on_network(account: &str, pq_keys: bool, network: &str) -> Self {
        let mut cmd = Command::new(
            std::env::var_os("VIZOR_VAULT_SIM").expect("set VIZOR_VAULT_SIM to vault-sim"),
        );
        cmd.arg("stdio");
        let mut peer = Self::spawn(cmd, 2);
        let reply =
            peer.send(json!({"op":"open","account":account,"pq_keys":pq_keys,"network":network}));
        let Some(Event::Ready(commitment, actual)) = reply.sim else {
            panic!("simulator did not open")
        };
        assert_eq!(actual, network);
        peer.commitment = Some(commitment);
        peer
    }
    pub(super) fn review(&mut self, original: &[u8]) -> Review {
        self.bound_review(original, "payment")
    }
    pub(super) fn bound_review(&mut self, original: &[u8], expected: &str) -> Review {
        let Some(Event::Reviewed {
            binding,
            purpose,
            raw,
        }) = self.send(json!({"op":"review"})).sim
        else {
            panic!("missing mobile review")
        };
        let review: Review = serde_json::from_str(&raw).expect("mobile review schema");
        assert!(review.schema_version == 1 && review.profile == "signing_request");
        assert!(review.purpose == purpose && purpose == expected);
        // Resolve identity from Wallet's retained request, before approval.
        let request = SigningRoundRequest::decode(original).unwrap();
        let network = match request.network() {
            vizor_vault_protocol::NetworkId::Mainnet => "mainnet",
            vizor_vault_protocol::NetworkId::Testnet => "testnet",
        };
        assert_eq!(review.network, network);
        assert!(Some(&review.account_commitment) == self.commitment.as_ref());
        assert!(review.operation_id == hex::encode(request.operation_id().as_bytes()));
        assert!(review.request_digest == hex::encode(request.round_digest().as_bytes()));
        assert_eq!(review.member_count, request.children().len());
        assert!(review.account_commitment == hex::encode(request.account_commitment().as_bytes()));
        if matches!(expected, "key_switch" | "pq_shielded") {
            assert_eq!(review.member_count, 1);
            assert!(review.content.get("members").is_none());
        } else {
            let members = review.content["members"].as_array().unwrap();
            assert_eq!(members.len(), request.children().len());
            for (member, child) in members.iter().zip(request.children()) {
                let r = child.request();
                assert!(member["review"]["request_id"] == hex::encode(r.request_id.as_bytes()));
                assert!(
                    member["review"]["request_digest"] == hex::encode(r.request_digest.as_bytes())
                );
            }
        }
        assert!(binding == review.binding && binding.len() == 64);
        assert!(self
            .feed_review
            .take()
            .is_some_and(|observed| observed.as_str() == raw));
        review
    }
    pub(super) fn approve(&mut self, binding: &str) -> u32 {
        let r = self.send(json!({"op":"approve","binding":binding}));
        assert!(
            r.event == "response_ready",
            "approval failed at {:?}",
            r.stage
        );
        let Some(Event::Display(n)) = r.sim else {
            panic!("missing response schedule")
        };
        n
    }
    pub(super) fn reject(&mut self) {
        self.expect(json!({"op":"reject"}), "rejected");
    }
}

impl Review {
    pub(super) fn external_payment(&self, address: &str, amount: u64) {
        let outputs = self.content["members"][0]["review"]["outputs"]
            .as_array()
            .unwrap();
        assert!(outputs.iter().any(|o| o["role"] == "external_payment"
            && o["amount_zat"] == amount
            && o["address"] == address));
    }

    pub(super) fn fixed(&self) {
        let expected = SigningRoundResponse::decode(include_bytes!(
            "../../../../fixtures/independent/response.pb"
        ))
        .unwrap();
        assert!(self.binding == hex::encode(expected.aggregate_review_hash().as_bytes()));
        assert!(self.purpose == "payment" && self.member_count == 1);
        let c = &self.content;
        assert!(c["verified_intermediates"].as_array().unwrap().is_empty());
        assert!(c["fee_zat"] == 10_000 && c["total_leaving_zat"] == 210_000);
        let outputs = c["members"][0]["review"]["outputs"].as_array().unwrap();
        assert_eq!(outputs.len(), 2);
        assert!(outputs[0]["role"] == "external_payment" && outputs[0]["amount_zat"] == 200_000);
        assert!(outputs[1]["role"] == "owned_internal" && outputs[1]["amount_zat"] == 790_000);
    }
    pub(super) fn ordinary(&self, tex: bool, to: &str, fee: u64, original: &[u8]) {
        assert!(self.purpose == "payment" && self.member_count == if tex { 2 } else { 1 });
        let c = &self.content;
        assert!(c["fee_zat"] == fee && c["total_leaving_zat"] == 100_000 + fee);
        let links = c["verified_intermediates"].as_array().unwrap();
        assert_eq!(links.len(), usize::from(tex));
        let members = c["members"].as_array().unwrap();
        assert_eq!(members.len(), self.member_count);
        let final_review = &members.last().unwrap()["review"];
        // One 1,000,000-zat input funds the payment and its one internal change row.
        let parent = &members[0]["review"];
        let rows = parent["outputs"].as_array().unwrap();
        assert_eq!(rows.len(), 2);
        assert_eq!(
            rows.iter()
                .filter(|o| o["pool"] == "ironwood"
                    && o["role"] == "owned_internal"
                    && o["amount_zat"] == 900_000 - fee)
                .count(),
            1
        );
        if tex {
            let request = SigningRoundRequest::decode(original).unwrap();
            let pczt = pczt::Pczt::parse(request.children()[0].request().pczt()).unwrap();
            let [funding] = pczt.transparent().outputs().as_slice() else {
                panic!("expected one TEX intermediate")
            };
            let value = *funding.value();
            assert!(links[0]["pool"] == "transparent" && links[0]["parent_ordinal"] == 0);
            assert!(links[0]["action_index"] == 0 && links[0]["value_zat"] == value);
            // Wallet supplies the ephemeral derivation, so Vault verifies the
            // linked funding output as owned, separate from Ironwood change.
            assert!(rows.iter().any(|o| o["pool"] == "transparent"
                && o["action_index"] == 0
                && o["role"] == "owned_internal"
                && o["amount_zat"] == value
                && o["receiver_hex"] == hex::encode(funding.script_pubkey())));
            assert_eq!(final_review["outputs"].as_array().unwrap().len(), 1);
            assert!(final_review["fee_zat"] == value - 100_000);
            assert!(parent["fee_zat"] == fee - (value - 100_000));
        }
        let mut payees = final_review["outputs"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|o| o["role"] == "external_payment");
        let target = payees.next().expect("recipient");
        assert!(
            payees.next().is_none() && target["address"] == to && target["amount_zat"] == 100_000
        );
        assert!(target["address_kind"] == if tex { "tex" } else { "transparent" });
    }
}

impl Peer {
    pub(super) fn account_case(case: &str) -> Self {
        let (profile, keys) = match case {
            "acct-base" => ("base", false),
            "acct-a" => ("pass-a", false),
            "acct-a-return" => ("pass-a-nfd", false),
            "acct-b" => ("pass-b", false),
            "acct-wrong" => ("pass-b", true),
            "acct-keys" => ("base", true),
            _ => panic!("unknown public profile"),
        };
        Peer::spawn_sim(profile, keys)
    }
}

pub(in crate::wallet::vault::signing::round_plan) fn accounts_and_fixed() {
    accounts(|case| {
        let mut p = Peer::account_case(case);
        let bytes = p.scan();
        p.close();
        bytes
    });
    let _scope = network::enter_pq_network(WalletNetwork::Test);
    let peer = Peer::spawn_sim("base", true);
    let peer = fixed_round(peer, End::Approve).unwrap();

    peer.close();
    assert!(fixed_round(Peer::spawn_sim("base", false), End::CancelReview).is_none());
    assert!(fixed_round(Peer::spawn_sim("base", false), End::CancelScan).is_none());
}

pub(in crate::wallet::vault::signing::round_plan) async fn dynamic_payments() {
    dynamic::ordinary(false, dynamic::Action::Approve).await;
    dynamic::ordinary(true, dynamic::Action::Approve).await;
    dynamic::ordinary(false, dynamic::Action::RejectThenRetry).await;
}
