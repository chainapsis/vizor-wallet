//! Operations for Vizor's isolated desktop regtest session. The Flutter side
//! owns account creation, SQLite files, payment links and confirmation gestures.
use crate::{
    network::Network,
    payment::{Chain, Fee, Fund, Plan, Receipt, derive, receiver},
    queries::{self, Credit, Registration, Registry, balance, registry, resolve, scan},
};
use anyhow::{Context, Result, bail, ensure};
use ironwood_pki_protocol::{
    CONFIRMATION_DEPTH_BLOCKS, DISCOVERY_ACTION_BYTES, DISCOVERY_ROW_ENTRIES_COUNT_MAX,
    DISCOVERY_SPAN_BLOCKS_MAX, DiscoveryTag, KeyDigest, REGISTRATION_ACTION_BYTES, ShortReceiver,
    channel_tag,
};
use ironwood_pki_relay::{
    GIFT_SWEEP_CONFIRMATIONS_MIN, PqPaymentRequest, SHORT_ADDRESS_CONFIRMATIONS_MIN,
};
use ironwood_regtest::{
    hybrid::{Recipient, Wallet},
    node::ACTIVATION,
    transaction::Hash,
    wallet::Purse,
};
use orchard::keys::{FullViewingKey, SpendingKey};
use reqwest::StatusCode;
use serde::Deserialize;
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet};
use zeroize::ZeroizeOnDrop;

#[derive(Deserialize, ZeroizeOnDrop)]
#[serde(deny_unknown_fields)]
pub struct Command {
    pub op: String,
    #[serde(default)]
    phrase: String,
    #[serde(default)]
    input: String,
    #[serde(default)]
    amount: u64,
    #[serde(default, rename = "fragmentLength")]
    fragment_length: usize,
}

struct Account {
    sk: SpendingKey,
    wallet: Wallet,
    settled: Vec<Credit>,
}

impl Account {
    fn new(net: &Network, sk: SpendingKey, index: u32) -> Result<Self> {
        let wallet = receiver(&sk, &net.node, index)?;
        Ok(Self {
            sk,
            wallet,
            settled: Vec::new(),
        })
    }
    fn digest(&self, net: &Network) -> KeyDigest {
        self.wallet.identity.ek_digest(&net.node.genesis)
    }
    fn first(&self, net: &Network) -> DiscoveryTag {
        self.wallet.first(&net.node.genesis)
    }
    async fn lookup(
        &self,
        net: &Network,
        chain: &mut Chain,
        tags: &[DiscoveryTag],
    ) -> Result<Vec<Credit>> {
        scan(net, chain, &self.sk, &self.wallet, tags).await
    }
    async fn first_credits(&self, net: &Network, chain: &mut Chain) -> Result<Vec<Credit>> {
        self.lookup(net, chain, &[self.first(net)]).await
    }
    fn request(&self) -> Result<Value> {
        let uri = self.wallet.request()?;
        let req = PqPaymentRequest::decode_uri(&uri)?;
        Ok(json!({"uri":uri,"address":req.address,"keyBytes":req.ek.as_bytes().len()}))
    }
}

struct Channel {
    short: ShortReceiver,
    send: Hash,
    receive: Hash,
    payments: Vec<Receipt>,
}
struct Fork {
    base: u32,
    initial: Fund,
    losing: Receipt,
    orphan_rank: u32,
    losing_tip: u32,
    winning: Option<Receipt>,
}

pub struct Session {
    net: Network,
    chain: Chain,
    directory: Registry,
    sender: Fund,
    owner: Account,
    destination: Option<Recipient>,
    pending: Option<Registration>,
    last: Option<Receipt>,
    first_fund: Option<Fund>,
    channel: Option<Channel>,
    gift: Option<Receipt>,
    fork: Option<Fork>,
    offline: Vec<Receipt>,
    offline_digest: Option<KeyDigest>,
}

impl Session {
    pub async fn start(cmd: &Command) -> Result<(Self, Value)> {
        ensure!(cmd.op == "fund");
        let mut net = Network::open().await?;
        ensure!(net.node.tip().await? == ACTIVATION + 2);
        let key = derive(&cmd.phrase)?;
        let owner = Account::new(&net, key.clone(), 0)?;
        let note = Purse::shield_to(&net.node, 2, key.clone()).await?.note();
        let sender = Fund { key, note };
        let directory = registry(&net)?;
        net.publish().await?;
        let mut chain = Chain::default();
        chain.update(&net.node).await?;
        chain.witness(&sender.key, &note)?;
        let mut result = owner.request()?;
        result["balance"] = json!(sender.value());
        result["tip"] = json!(net.node.tip().await?);
        result["genesis"] = json!(hex::encode(net.node.genesis));
        Ok((
            Self {
                net,
                chain,
                directory,
                sender,
                owner,
                destination: None,
                pending: None,
                last: None,
                first_fund: None,
                channel: None,
                gift: None,
                fork: None,
                offline: Vec::new(),
                offline_digest: None,
            },
            result,
        ))
    }

    async fn registry_size(&self) -> Result<u32> {
        let (tip, hash) = self.net.view().await?;
        Ok(registry(&self.net)?
            .fetch_verified_map(tip, &hash)
            .await?
            .total_entries_count)
    }

    fn set_account(&mut self, sk: SpendingKey, index: u32) -> Result<Value> {
        self.owner = Account::new(&self.net, sk, index)?;
        self.destination = None;
        self.pending = None;
        let mut result = self.owner.request()?;
        result["digest"] = json!(self.owner.digest(&self.net));
        result["index"] = json!(index);
        Ok(result)
    }

    async fn spend(&mut self, plan: Plan<'_>) -> Result<Receipt> {
        let receipt = self
            .sender
            .spend(&self.net.node, &mut self.chain, plan)
            .await?;
        self.sender.note = receipt.residual.context("missing change")?;
        self.last = Some(receipt.clone());
        Ok(receipt)
    }

    async fn send(&mut self, to: &Recipient, tags: &[DiscoveryTag], each: u64) -> Result<Receipt> {
        self.spend(Plan::Send {
            to,
            tags,
            each,
            legacy: None,
            sweep: false,
        })
        .await
    }

    async fn send_first(&mut self, to: &Recipient, amount: u64) -> Result<Receipt> {
        self.send(to, &[to.first(&self.net.node.genesis)], amount)
            .await
    }

    async fn register_self(&mut self) -> Result<Registration> {
        let previous = self.registry_size().await?;
        let identity = receiver(&self.sender.key, &self.net.node, 1)?;
        let spend = self.spend(Plan::Registration(&identity)).await?;
        let reg = Registration::read(&self.net.node, spend.height, previous, &identity).await?;
        ensure!(reg.keys == 1 && reg.padding == 1 && reg.txid == spend.txid);
        Ok(reg)
    }

    async fn batch(&mut self) -> Result<Value> {
        let previous = self.registry_size().await?;
        // Align inclusion with the 4-block publisher tick to show exactly
        // two confirmations, then the two-block anchor, then the QR threshold.
        let tip = self.net.node.tip().await?;
        self.net.extend((tip + 1).next_multiple_of(4) - 1).await?;
        let batch = self.net.control("batch").await?;
        let height = u32::try_from(batch["height"].as_u64().context("missing batch")?)?;
        let reg = Registration::read(&self.net.node, height, previous, &self.owner.wallet).await?;
        ensure!(reg.keys == 2 && reg.padding == 0);
        self.net.node.mine(1).await?;
        self.net.control("publish").await?;
        let result = reg.verify(&self.net, &self.owner.wallet, false).await?;
        ensure!(result["confirmations"] == 2 && result.get("short").is_none());
        self.pending = Some(reg);
        Ok(result)
    }

    async fn confirm(&mut self, unlock: bool) -> Result<Value> {
        let reg = self.pending.as_ref().context("missing registration")?;
        self.net
            .extend(
                reg.height
                    + if unlock {
                        SHORT_ADDRESS_CONFIRMATIONS_MIN - 1
                    } else {
                        CONFIRMATION_DEPTH_BLOCKS
                    },
            )
            .await?;
        self.net.control("publish").await?;
        let status = reg.verify(&self.net, &self.owner.wallet, unlock).await?;
        ensure!(status.get("short").is_some() == unlock);
        Ok(status)
    }

    async fn receive(&mut self, kind: &str) -> Result<Value> {
        if kind == "receiveSweep" {
            let height = self.last.as_ref().context("missing sweep")?.height;
            self.net
                .extend(height + GIFT_SWEEP_CONFIRMATIONS_MIN - 1)
                .await?;
            self.net.control("publish").await?;
        } else {
            self.net.publish().await?;
        }
        let credits = self.owner.first_credits(&self.net, &mut self.chain).await?;
        let last = self.last.as_ref().context("missing receipt")?;
        // Bob registers the same key that received the first payment. Both
        // direct credits remain in the wallet, but only the new one belongs
        // on this receipt. Reconcile all older notes before adding it.
        ensure!(credits.len() == self.owner.settled.len() + 1);
        for (old, found) in self.owner.settled.iter().zip(&credits) {
            ensure!(old.txid == found.txid && old.action == found.action && old.note == found.note);
        }
        let credit = credits.last().context("missing incoming payment")?;
        ensure!(credit.txid == last.txid && last.kem == [credit.kem]);
        let mut result = json!({"balance":balance(&credits),"amount":credit.value,"txid":credit.txid,
            "height":credit.height,"confirmations":self.net.node.tip().await?-credit.height+1});
        match kind {
            "receiveFull" => {
                ensure!(self.registry_size().await? == 0);
                self.first_fund = Some(Fund {
                    key: self.owner.sk.clone(),
                    note: credit.note,
                });
            }
            "receiveShort" => {
                let reg = self.pending.as_ref().context("unregistered")?;
                let short = self
                    .owner
                    .wallet
                    .identity
                    .short_receiver(&self.net.node.genesis, reg.rank);
                self.channel = Some(Channel {
                    short,
                    send: last.kem[0],
                    receive: credit.kem,
                    payments: Vec::new(),
                });
            }
            "receiveSweep" => {
                let receipt = self.gift.as_ref().context("funding")?;
                ensure!(
                    last.change == 0
                        && result["confirmations"] == GIFT_SWEEP_CONFIRMATIONS_MIN
                        && receipt.amount == credit.value + last.price.fee
                        && last.txid != receipt.txid
                );
                result["funding"] = json!(receipt.txid);
            }
            "receiveMixed" => {
                ensure!(
                    last.price.outputs == 3
                        && last.price.logical == 18
                        && credit.value < last.amount
                );
                let legacy = last.legacy.context("missing confirmed legacy credit")?;
                ensure!(last.amount == credit.value + legacy);
                // A recipient learns its own credit. Keep other outputs
                // and the fee solely in the sender's receipt.
            }
            "receiveDiversified" => {
                ensure!(self.owner.sk.to_bytes() == self.sender.key.to_bytes());
            }
            _ => bail!("unknown receipt"),
        }
        self.owner.settled = credits;
        Ok(result)
    }

    async fn recurring(&mut self, amount: u64) -> Result<Value> {
        let channel = self.channel.as_ref().context("no channel")?;
        let counter = channel.payments.len() as u64;
        ensure!(counter < 3);
        let (to, queries) = resolve(&self.net, &mut self.directory, &channel.short).await?;
        ensure!(queries == 0);
        let tag = channel_tag(&self.net.node.genesis, &channel.send, counter);
        let payment = self.send(&to, &[tag], amount).await?;
        let mut result = json!(payment);
        result["counter"] = json!(counter);
        result["queries"] = json!(queries);
        result["tag"] = json!(hex::encode(tag.as_bytes()));
        self.channel.as_mut().unwrap().payments.push(payment);
        Ok(result)
    }

    async fn sync_channel(&mut self) -> Result<Value> {
        self.net.publish().await?;
        let channel = self.channel.as_ref().context("no channel")?;
        ensure!(channel.payments.len() == 3);
        let tags = (0..3)
            .map(|i| channel_tag(&self.net.node.genesis, &channel.receive, i))
            .collect::<Vec<_>>();
        ensure!(tags[0] != tags[1] && tags[1] != tags[2] && tags[0] != tags[2]);
        let credits = self.owner.lookup(&self.net, &mut self.chain, &tags).await?;
        ensure!(credits.len() == 3);
        for (c, p) in credits.iter().zip(&channel.payments) {
            ensure!(c.txid == p.txid && c.value == p.amount && p.kem == [c.kem]);
        }
        let first = self.owner.first_credits(&self.net, &mut self.chain).await?;
        ensure!(first.len() == self.owner.settled.len() && first.len() == 2);
        ensure!(
            first
                .iter()
                .zip(&self.owner.settled)
                .all(|(a, b)| a.txid == b.txid && a.note == b.note)
        );
        Ok(
            json!({"history":credits, "balance":balance(&credits)+balance(&first),"amount":balance(&credits)}),
        )
    }

    async fn fund_gift(&mut self, cmd: &Command) -> Result<Value> {
        let account = Account::new(&self.net, derive(&cmd.phrase)?, 0)?;
        let to = Recipient::from_uri(&account.wallet.request()?)?;
        let receipt = self.send_first(&to, cmd.amount).await?;
        self.net.publish().await?;
        let mut result = json!(receipt);
        result["address"] = account.request()?["address"].clone();
        self.gift = Some(receipt);
        Ok(result)
    }

    async fn sweep(&mut self, cmd: &Command) -> Result<Value> {
        let gift = Account::new(&self.net, derive(&cmd.phrase)?, 0)?;
        ensure!(gift.digest(&self.net) != self.owner.digest(&self.net));
        let credits = gift.first_credits(&self.net, &mut self.chain).await?;
        let funding = self.gift.as_ref().context("gift not funded")?;
        ensure!(
            credits.len() == 1 && credits[0].txid == funding.txid && credits[0].value == cmd.amount
        );
        let claim = Fund {
            key: gift.sk,
            note: credits[0].note,
        };
        let amount = claim
            .value()
            .checked_sub(Fee::quote(2, DISCOVERY_ACTION_BYTES).fee)
            .context("gift below fee")?;
        let to = Recipient::from_uri(&self.owner.wallet.request()?)?;
        let swept = claim
            .spend(
                &self.net.node,
                &mut self.chain,
                Plan::Send {
                    to: &to,
                    tags: &[to.first(&self.net.node.genesis)],
                    each: amount,
                    legacy: None,
                    sweep: true,
                },
            )
            .await?;
        ensure!(swept.residual.is_none() && swept.change == 0);
        self.chain.update(&self.net.node).await?;
        ensure!(
            self.chain.witness(&claim.key, &claim.note).is_err(),
            "gift remains spendable"
        );
        let result = json!(swept);
        self.last = Some(swept);
        Ok(result)
    }

    // Keep the receiver offline. Only its public request and the sender's receipts
    // survive. The receiver reconstructs history without those receipts.
    fn wipe(&mut self) -> Result<Value> {
        let digest = self.owner.digest(&self.net);
        self.offline_digest = Some(digest);
        self.owner = Account::new(&self.net, self.sender.key.clone(), 0)?;
        self.destination = None;
        self.pending = None;
        self.chain = Chain::default();
        Ok(json!({"digest":digest,"erased":true}))
    }

    async fn offline(&mut self, cmd: &Command) -> Result<Value> {
        let to = queries::full_request(
            &self.net.node.genesis,
            &cmd.input,
            self.offline_digest.context("receiver still online")?,
        )?;
        let boundary = ACTIVATION + DISCOVERY_SPAN_BLOCKS_MAX;
        self.net.extend(boundary - 8).await?;
        let first = self.send_first(&to, cmd.amount).await?;
        self.net.extend(boundary - 1).await?;
        self.net.control("publish").await?;
        ensure!(first.height < boundary);
        let mut result = json!(first);
        result["boundary"] = json!(boundary);
        self.offline = vec![first];
        Ok(result)
    }

    async fn burst(&mut self, cmd: &Command) -> Result<Value> {
        let to = queries::full_request(
            &self.net.node.genesis,
            &cmd.input,
            self.offline_digest.context("missing public request")?,
        )?;
        let tag = to.first(&self.net.node.genesis);
        let payment = self.send(&to, &[tag; 10], cmd.amount).await?;
        ensure!(payment.height == ACTIVATION + DISCOVERY_SPAN_BLOCKS_MAX);
        ensure!(payment.kem.iter().collect::<BTreeSet<_>>().len() == 10);
        self.net.publish().await?;
        let mut result = json!(payment);
        let overflow = queries::overflow_count(&self.net, tag, payment.height).await?;
        let rows = payment
            .kem
            .len()
            .checked_sub(overflow)
            .context("invalid overflow")?;
        ensure!(rows == DISCOVERY_ROW_ENTRIES_COUNT_MAX as usize && overflow > 0);
        result["rowEntries"] = json!(rows);
        result["overflowEntries"] = json!(overflow);
        result["count"] = json!(payment.kem.len());
        self.offline.push(payment);
        Ok(result)
    }

    async fn restore(&mut self, cmd: &Command) -> Result<Value> {
        let mut result = self.set_account(derive(&cmd.phrase)?, 0)?;
        ensure!(
            self.offline_digest == Some(self.owner.digest(&self.net)) && self.offline.len() == 2
        );
        // No retained witness or incoming history is used in recovery.
        self.chain = Chain::default();
        let recovered = self.owner.first_credits(&self.net, &mut self.chain).await?;
        let mut by_tx = BTreeMap::<String, u64>::new();
        for c in &recovered {
            *by_tx.entry(c.txid.clone()).or_default() += c.value;
        }
        let expected = self
            .offline
            .iter()
            .map(|p| (p.txid.clone(), p.amount))
            .collect::<BTreeMap<_, _>>();
        let expected_notes = self.offline.iter().map(|p| p.kem.len()).sum::<usize>();
        ensure!(expected == by_tx && by_tx.len() == 2 && recovered.len() == expected_notes);
        ensure!(recovered[0].span == 0 && recovered[1..].iter().all(|c| c.span == 1));
        result["history"] = json!(recovered);
        result["balance"] = json!(balance(&recovered));
        result["transactions"] = json!(by_tx.len());
        result["notes"] = json!(recovered.len());
        result["expectedNotes"] = json!(expected_notes);
        result["spans"] = json!(
            recovered
                .iter()
                .map(|c| c.span)
                .collect::<BTreeSet<_>>()
                .len()
        );
        self.owner.settled = recovered;
        Ok(result)
    }

    async fn fork_branch(&mut self, index: u32, amount: u64) -> Result<(Receipt, Receipt)> {
        let identity = receiver(&self.sender.key, &self.net.node, index)?;
        let registration = self.spend(Plan::Registration(&identity)).await?;
        let to = Recipient::from_uri(&self.owner.wallet.request()?)?;
        let payment = self.send_first(&to, amount).await?;
        Ok((registration, payment))
    }

    async fn partition(&mut self, amount: u64) -> Result<Value> {
        let base = self.net.node.tip().await?;
        let initial = self.sender.clone();
        let previous_keys = self.registry_size().await?;
        self.net.control("partition").await?;
        let (registration, losing) = self.fork_branch(4, amount).await?;
        let losing_tip = self.net.publish().await?;
        let tentative = self.owner.first_credits(&self.net, &mut self.chain).await?;
        ensure!(
            tentative.len() == 1
                && tentative[0].txid == losing.txid
                && balance(&tentative) == amount
        );
        ensure!(self.registry_size().await? == previous_keys + 1);
        let result = json!({"fork":base,"height":losing.height,"txid":losing.txid,"pending":balance(&tentative),
            "balance": balance(&self.owner.settled),
            "registration":registration.txid});
        self.fork = Some(Fork {
            base,
            initial,
            losing,
            orphan_rank: previous_keys,
            losing_tip,
            winning: None,
        });
        Ok(result)
    }

    async fn rejoin(&mut self, amount: u64) -> Result<Value> {
        let fork = self.fork.as_ref().context("missing fork")?;
        self.net.control("winner").await?;
        ensure!(self.net.node.tip().await? == fork.base && amount != fork.losing.amount);
        self.sender = fork.initial.clone();
        let goal = fork.losing_tip + 8;
        let (registration, winning) = self.fork_branch(5, amount).await?;
        self.net.extend(goal).await?;
        self.net.control("rejoin").await?;
        let rewind = self.net.control("rewind").await?;
        let fork = self.fork.as_mut().unwrap();
        ensure!(rewind["fork"] == fork.base);
        let mut result = json!({"fork":fork.base,"height":winning.height,"txid":winning.txid,
            "registration":registration.txid,"pending":fork.losing.amount});
        for route in ["registry", "discovery"] {
            let response = reqwest::get(format!("{}/{route}/v1/map", self.net.url)).await?;
            ensure!(response.status() == StatusCode::SERVICE_UNAVAILABLE);
            result[route] = json!(response.status().as_u16());
        }
        // A failed sync cannot replace the last settled view.
        let failed = self
            .owner
            .first_credits(&self.net, &mut self.chain)
            .await
            .err()
            .context("sync succeeded during catch-up")?;
        ensure!(matches!(
            failed.downcast_ref::<ironwood_pki_discovery::DiscoveryError>(),
            Some(ironwood_pki_discovery::DiscoveryError::ServiceUnavailable)
        ));
        result["balance"] = json!(balance(&self.owner.settled));
        fork.winning = Some(winning);
        Ok(result)
    }

    async fn retry(&mut self) -> Result<Value> {
        let parity = self.net.control("parity").await?;
        ensure!(parity["parity"] == true);
        let fork = self.fork.as_ref().context("missing fork")?;
        let winner = fork.winning.as_ref().context("missing winning branch")?;
        let mut client = registry(&self.net)?;
        let winning_key = receiver(&self.sender.key, &self.net.node, 5)?;
        queries::check_rejoined_relay(&self.net, &winning_key).await?;
        let short = winning_key
            .identity
            .short_receiver(&self.net.node.genesis, fork.orphan_rank);
        resolve(&self.net, &mut client, &short).await?;
        let orphan = receiver(&self.sender.key, &self.net.node, 4)?
            .identity
            .short_receiver(&self.net.node.genesis, fork.orphan_rank);
        ensure!(resolve(&self.net, &mut client, &orphan).await.is_err());
        ensure!(self.registry_size().await? == fork.orphan_rank + 1);
        let settled = self.owner.first_credits(&self.net, &mut self.chain).await?;
        ensure!(
            settled.len() == 1
                && settled[0].txid == winner.txid
                && settled[0].height == winner.height
                && balance(&settled) == winner.amount
                && settled[0].txid != fork.losing.txid
        );
        let agree = self.net.control("agree").await?;
        self.owner.settled = settled;
        Ok(
            json!({"balance":balance(&self.owner.settled),"txid":winner.txid,
            "height":winner.height,"orphan":fork.losing.txid,
            "parity":parity["parity"],"hash":agree["hash"],"history":self.owner.settled}),
        )
    }

    async fn execute(&mut self, cmd: &Command) -> Result<Value> {
        let amount = cmd.amount;
        match cmd.op.as_str() {
            "create" => {
                let mut status = self.set_account(derive(&cmd.phrase)?, 0)?;
                if cmd.fragment_length > 0 {
                    let uri = status["uri"].as_str().context("missing request")?;
                    let parts = crate::request_qr::encode(uri, cmd.fragment_length)?;
                    ensure!(crate::request_qr::decode(&parts)? == uri.as_bytes());
                    status["frames"] = json!(parts);
                }
                let received = self.owner.first_credits(&self.net, &mut self.chain).await?;
                ensure!(received.is_empty());
                status["balance"] = json!(balance(&received));
                self.owner.settled = received;
                status["registered"] = json!(self.registry_size().await?);
                Ok(status)
            }
            "registrationOffer" => {
                let count = self.registry_size().await?;
                ensure!(count == 0);
                Ok(
                    json!({"registered":count, "digest":self.owner.digest(&self.net),
                    "balance": balance(&self.owner.settled)}),
                )
            }
            "quotePayment" => Ok(json!(Fee::quote(2, DISCOVERY_ACTION_BYTES))),
            "pasteFull" => {
                let digest = self.owner.digest(&self.net);
                let to = queries::full_request(&self.net.node.genesis, &cmd.input, digest)?;
                ensure!(to.address == Recipient::from_uri(&self.owner.wallet.request()?)?.address);
                self.destination = Some(to);
                Ok(
                    json!({"digest":digest,"balance":self.sender.value(),"bytes":cmd.input.len(),"fee":Fee::quote(2,DISCOVERY_ACTION_BYTES).fee}),
                )
            }
            "pasteShort" => {
                let short = queries::decode_short(&cmd.input)?;
                let (to, queries) = resolve(&self.net, &mut self.directory, &short).await?;
                ensure!(queries == 1 && short.digest == self.owner.digest(&self.net));
                self.destination = Some(to);
                Ok(
                    json!({"queries":queries,"rank":short.rank_index,"digest":short.digest,"bytes":short.to_bytes().len(),
                    "fee":Fee::quote(2,DISCOVERY_ACTION_BYTES).fee}),
                )
            }
            "pay" => {
                let to = self
                    .destination
                    .take()
                    .context("missing verified destination")?;
                Ok(json!(self.send_first(&to, amount).await?))
            }
            "receiveFull" | "receiveShort" | "receiveDiversified" | "receiveSweep"
            | "receiveMixed" => self.receive(&cmd.op).await,
            "queue" => {
                let second = receiver(&derive(&cmd.phrase)?, &self.net.node, 0)?;
                let bits = queries::submit(&self.net, &self.owner.wallet, "vizor").await?;
                queries::submit(&self.net, &second, "batch-companion").await?;
                Ok(json!({"bits":bits,"digest":self.owner.digest(&self.net)}))
            }
            "batch" => self.batch().await,
            "discoverable" => self.confirm(false).await,
            "unlock" => self.confirm(true).await,
            "recurring" => self.recurring(amount).await,
            "syncChannel" => self.sync_channel().await,
            "diversify" => {
                let original = receiver(&self.sender.key, &self.net.node, 0)?;
                let mut result = self.set_account(self.sender.key.clone(), 1)?;
                let again = receiver(&self.sender.key, &self.net.node, 1)?;
                ensure!(
                    original.identity.ek() != again.identity.ek()
                        && original.identity.pk_d != again.identity.pk_d
                );
                ensure!(again.request()? == self.owner.wallet.request()?);
                result["original"] = json!(original.identity.ek_digest(&self.net.node.genesis));
                result["balance"] = json!(self.sender.value());
                result["fee"] = json!(Fee::quote(2, REGISTRATION_ACTION_BYTES).fee);
                Ok(result)
            }
            "registerSelf" => {
                let reg = self.register_self().await?;
                let result = json!(reg);
                self.pending = Some(reg);
                Ok(result)
            }
            "payDiversified" => {
                let to = self.destination.take().context("missing short receiver")?;
                let other = self.first_fund.take().context("missing onboarding funds")?;
                let payment = other
                    .spend(
                        &self.net.node,
                        &mut self.chain,
                        Plan::Send {
                            to: &to,
                            tags: &[to.first(&self.net.node.genesis)],
                            each: amount,
                            legacy: None,
                            sweep: false,
                        },
                    )
                    .await?;
                let result = json!(payment);
                self.last = Some(payment);
                Ok(result)
            }
            "quoteGift" => {
                self.chain.update(&self.net.node).await?;
                self.chain.witness(&self.sender.key, &self.sender.note)?;
                let mut quote = json!(Fee::quote(2, DISCOVERY_ACTION_BYTES));
                quote["balance"] = json!(self.sender.value());
                quote["amount"] = json!(amount);
                Ok(quote)
            }
            "fundGift" => self.fund_gift(cmd).await,
            "sweep" => self.sweep(cmd).await,
            "wipe" => self.wipe(),
            "offline" => self.offline(cmd).await,
            "burst" => self.burst(cmd).await,
            "restore" => self.restore(cmd).await,
            "partition" => self.partition(amount).await,
            "rejoin" => self.rejoin(amount).await,
            "retry" => self.retry().await,
            "stale" => {
                let tip = queries::reject_stale(&mut self.net).await?;
                Ok(json!({"rejected":true,"height":tip}))
            }
            "wrongKey" => {
                let short = self.channel.as_ref().context("missing receiver")?.short;
                let rank = queries::reject_key(&self.net, short).await?;
                Ok(json!({"rejected":true,"rank":rank,"digest":short.digest}))
            }
            "badHint" => {
                let credits = self.owner.first_credits(&self.net, &mut self.chain).await?;
                ensure!(credits.len() == 1);
                queries::reject_hint(&self.net, &self.owner.wallet, &credits[0]).await?;
                Ok(json!({"rejected":true,"balance":balance(&credits),
                    "txid":credits[0].txid,"height":credits[0].height}))
            }
            "downgrade" => {
                let uri = self.owner.wallet.request()?;
                let bare = uri.split_once('?').context("request")?.0;
                let digest = self.owner.digest(&self.net);
                queries::full_request(&self.net.node.genesis, &uri, digest)?;
                ensure!(queries::full_request(&self.net.node.genesis, bare, digest).is_err());
                ensure!(self.net.node.call("getrawmempool", json!([])).await? == json!([]));
                Ok(json!({"rejected":true,"digest":digest}))
            }
            "quoteMixed" => Ok(json!(Fee::quote(3, DISCOVERY_ACTION_BYTES))),
            "mixed" => {
                let legacy = FullViewingKey::from(&derive(&cmd.phrase)?);
                let to = Recipient::from_uri(&self.owner.wallet.request()?)?;
                let receipt = self
                    .spend(Plan::Send {
                        to: &to,
                        tags: &[to.first(&self.net.node.genesis)],
                        each: amount,
                        legacy: Some((&legacy, amount / 2)),
                        sweep: false,
                    })
                    .await?;
                let mut result = json!(receipt);
                result["pq"] = json!(amount);
                Ok(result)
            }
            "agree" => self.net.control("agree").await,
            _ => bail!("unknown wallet operation"),
        }
    }

    pub async fn run(&mut self, cmd: &Command) -> Result<Value> {
        let before = self.net.control("stats").await?;
        let mut result = self.execute(cmd).await?;
        let after = self.net.control("stats").await?;
        for (route, field) in [
            ("registry", "registryRequests"),
            ("discovery", "discoveryRequests"),
            ("overflow", "overflowRequests"),
            ("registryHttp", "registryHttp"),
            ("relaySubmissions", "relaySubmissions"),
        ] {
            let total = |v: &Value| v["traffic"][route].as_u64().context("missing traffic");
            result[field] = json!(
                total(&after)?
                    .checked_sub(total(&before)?)
                    .context("counter reset")?
            );
        }
        match cmd.op.as_str() {
            "pasteShort" | "wrongKey" => ensure!(result["registryRequests"] == 1),
            "queue" => ensure!(result["relaySubmissions"] == 2),
            "recurring" | "pasteFull" => ensure!(result["registryHttp"] == 0),
            "restore" => ensure!(
                result["overflowRequests"].as_u64().unwrap() >= 1
                    && result["discoveryRequests"] == 2
            ),
            _ => (),
        }
        result["tip"] = json!(self.net.node.tip().await?);
        Ok(result)
    }
}
