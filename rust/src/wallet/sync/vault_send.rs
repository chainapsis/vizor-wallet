//! One reviewed proposal, one signing owner, one terminal submission.
use super::{proposal_locks, stored_proposal_lock};
use crate::wallet::{
    failure::{FailureCode, WalletFailure},
    keys,
    network::WalletNetwork,
    vault::{
        qr_transport::VaultRequestQrProfile,
        signing::round_plan::{OrdinaryRoundPlan, RoundPlanError},
        AccountExport,
    },
};
use zcash_primitives::transaction::TxId;
use zeroize::Zeroizing;

pub(crate) mod deposit;

pub(crate) enum Payment {
    Ordinary(Ordinary),
    Hwks(Box<super::key_switch::VaultTransfer>),
    #[cfg(feature = "bonsai-regtest")]
    /// v7 spends retain the SDK reservation through signing, cancellation and broadcast.
    V7(Box<super::bonsai::vault::V7Round>),
}

pub(crate) struct Ordinary {
    path: String,
    network: WalletNetwork,
    uuid: String,
    id: u64,
    flow: String,
    originals: Zeroizing<Vec<Vec<u8>>>,
    plan: OrdinaryRoundPlan,
    deposit: Option<Deposit>,
}

struct Deposit {
    intent_id: String,
    // Once submission starts, only its outcome or chain settlement can
    // release this attempt. Dropping a broadcast future is not proof of failure.
    broadcast_started: bool,
}

fn identity(path: &str, network: WalletNetwork, uuid: &str) -> Result<AccountExport, String> {
    keys::get_verified_vault_signing_account(path, network, uuid)?
        .map(|a| a.export)
        .ok_or_else(|| "Vault account unavailable".into())
}

pub(super) mod transparent_keys;

fn request_error(error: RoundPlanError) -> String {
    match error {
        RoundPlanError::TransportCapacity => "vault_request_too_large".to_string(),
        _ => format!("Vault request refused: {error:?}"),
    }
}

impl Payment {
    pub(crate) async fn prepare(
        path: String,
        url: &str,
        network_name: &str,
        uuid: String,
        id: u64,
        flow: String,
        profile: VaultRequestQrProfile,
    ) -> Result<Self, String> {
        if let Some(transfer) = super::key_switch::claim(id, &flow)? {
            let prepared = super::key_switch::VaultTransfer::prepare(
                transfer,
                &path,
                url,
                network_name,
                &uuid,
                id,
                profile,
            )
            .await;
            if prepared.is_err() {
                super::discard_proposal(id, &flow)?;
            }
            return prepared.map(|p| Self::Hwks(Box::new(p)));
        }
        #[cfg(feature = "bonsai-regtest")]
        if let Some(round) = super::bonsai::vault::V7Round::prepare_for_signing(
            &path,
            url,
            id,
            &flow,
            network_name,
            &uuid,
        )
        .await?
        {
            return Ok(Self::V7(Box::new(round)));
        }
        // Claim once before preflight. A duplicate attempt must never release
        // another in-flight approval's lock after the proposal was consumed.
        let proposal = super::consume_stored_proposal(id, &flow, "Proposal not found")?;
        let prepared = async {
            let network = keys::parse_network(network_name)?;
            let lock = stored_proposal_lock(id, &flow)?;
            if lock.db_path != path
                || lock.network != network
                || proposal.account_id != keys::parse_account_uuid(&uuid)?
                || proposal.network != network
            {
                return Err("Expected a matching Vault proposal".into());
            }
            let source = identity(&path, network, &uuid)?;
            let originals = Zeroizing::new(match proposal.proposal.steps().len() {
                1 => {
                    let account = proposal.account_id;
                    let original =
                        super::pczt::create_pczt_from_stored(&path, url, network, proposal)
                            .await
                            .map_err(|e| e.message)?;
                    vec![transparent_keys::describe_payment(
                        &path, network, account, original,
                    )?]
                }
                2 => {
                    super::pczt::create_tex_from_stored(
                        &path,
                        url,
                        network,
                        proposal,
                        super::pczt::TexSigner::Vault,
                    )
                    .await?
                    .pczts
                }
                _ => return Err("Unsupported Vault proposal steps".into()),
            });
            let plan = OrdinaryRoundPlan::new(&source, &views(&originals), profile)
                .map_err(request_error)?;
            let payment = Ordinary {
                path,
                network,
                uuid,
                id,
                flow: flow.clone(),
                originals,
                plan,
                deposit: None,
            };
            payment.check()?;
            Ok(Self::Ordinary(payment))
        }
        .await;
        if prepared.is_err() {
            super::discard_proposal(id, &flow)?;
        }
        prepared
    }

    /// Bind the order before showing the first QR so the final response
    /// can checkpoint the transaction without a round trip through Dart.
    pub(crate) fn bind_deposit(&mut self, intent_id: String) -> Result<(), String> {
        if let Self::Ordinary(p) = self {
            if p.deposit.is_none() && p.originals.len() == 1 && !intent_id.trim().is_empty() {
                p.deposit = Some(Deposit {
                    intent_id,
                    broadcast_started: false,
                });
                return Ok(());
            }
        }
        self.cancel()?;
        Err("Expected a single Vault deposit with a swap intent".into())
    }

    pub(crate) fn request(&self) -> Result<Vec<u8>, String> {
        match self {
            Self::Hwks(p) => p.request(),
            Self::Ordinary(p) => p.request(),
            #[cfg(feature = "bonsai-regtest")]
            Self::V7(p) => p.request(),
        }
    }

    pub(crate) fn requires_bonsai(&self) -> Result<bool, String> {
        match self {
            #[cfg(feature = "bonsai-regtest")]
            Self::V7(p) => p.requires_bonsai(),
            Self::Ordinary(_) | Self::Hwks(_) => Ok(false),
        }
    }

    /// One-based request number, total QR rounds and total original transactions.
    pub(crate) fn progress(&self) -> (u32, u32, u32) {
        match self {
            Self::Hwks(_) => (1, 1, 1),
            Self::Ordinary(p) => (
                (p.plan.round_index() + 1) as u32,
                p.plan.round_count() as u32,
                p.originals.len() as u32,
            ),
            #[cfg(feature = "bonsai-regtest")]
            Self::V7(p) => (1, 1, p.original_count()),
        }
    }

    pub(crate) fn accept(&mut self, response: &[u8]) -> Result<bool, String> {
        match self {
            Self::Ordinary(p) => {
                p.accept(response)?;
                Ok(p.plan.is_accepted())
            }
            Self::Hwks(p) => p.accept(response).map(|()| true),
            #[cfg(feature = "bonsai-regtest")]
            Self::V7(p) => p.accept(response).map(|()| true),
        }
    }

    /// The txid and expiry height of each transaction this payment will
    /// broadcast, in broadcast order. Both are fixed once the originals are
    /// IO-finalized, so a caller can record them before any signature exists.
    pub(crate) fn prepared_transactions(&self) -> Result<Vec<(TxId, u32)>, String> {
        match self {
            Self::Ordinary(p) => p
                .originals
                .iter()
                .map(|original| {
                    Ok((
                        super::txid_from_io_finalized_pczt(original)?,
                        super::expiry_height_from_io_finalized_pczt(original)?,
                    ))
                })
                .collect(),
            Self::Hwks(p) => p.prepared_transactions(),
            #[cfg(feature = "bonsai-regtest")]
            Self::V7(_) => Err("Quantum-Safe payments have no prepared transactions".into()),
        }
    }

    pub(crate) fn cancel(&self) -> Result<(), String> {
        match self {
            Self::Hwks(p) => p.cancel(),
            Self::Ordinary(p) => p.cancel(),
            #[cfg(feature = "bonsai-regtest")]
            Self::V7(p) => p.cancel(),
        }
    }

    pub(crate) async fn broadcast(
        &mut self,
        url: &str,
        spend: Option<&str>,
        output: Option<&str>,
    ) -> Result<super::StoreAndBroadcastPcztsResult, WalletFailure> {
        match self {
            Self::Hwks(p) => p.broadcast(url).await,
            Self::Ordinary(p) => p.broadcast(url, spend, output).await,
            #[cfg(feature = "bonsai-regtest")]
            // SQLite's PQ funding check borrows a connection across awaits.
            // Poll it on this worker while retaining the bridge's busy guard.
            Self::V7(p) => tokio::task::block_in_place(|| {
                tokio::runtime::Handle::current().block_on(p.broadcast(url))
            }),
        }
    }

    /// Broadcasts a swap or Pay deposit already checkpointed at acceptance.
    pub(crate) async fn broadcast_deposit(
        &mut self,
        url: &str,
        spend: Option<&str>,
        output: Option<&str>,
        intent_id: &str,
    ) -> Result<super::StoreAndBroadcastPcztsResult, WalletFailure> {
        match self {
            Self::Ordinary(p) => p.broadcast_deposit(url, spend, output, intent_id).await,
            Self::Hwks(_) => Err("A shielded Vault transfer is not a deposit".into()),
            #[cfg(feature = "bonsai-regtest")]
            Self::V7(_) => Err("A Quantum-Safe payment is not a deposit".into()),
        }
    }
}

pub(super) const EXPIRED_RESPONSE: &str = "vault_response_expired";

/// Check the signed originals against the latest local tip before retaining
/// any response. Broadcast still checks the live network independently.
fn check_response_expiry(
    path: &str,
    network: WalletNetwork,
    originals: &[Vec<u8>],
) -> Result<(), String> {
    use zcash_client_backend::data_api::WalletRead;
    let tip = super::open_wallet_db_for_read(path, network)?
        .chain_height()
        .map_err(|e| e.to_string())?
        .ok_or("Sync before signing with Vault")?;
    for original in originals {
        let expiry = super::expiry_height_from_io_finalized_pczt(original)?;
        if expiry != 0 && u32::from(tip) >= expiry {
            return Err(EXPIRED_RESPONSE.into());
        }
    }
    Ok(())
}

fn views(originals: &[Vec<u8>]) -> Vec<&[u8]> {
    originals.iter().map(Vec::as_slice).collect()
}

impl Ordinary {
    fn check(&self) -> Result<AccountExport, String> {
        let lock = stored_proposal_lock(self.id, &self.flow)?;
        if lock.db_path != self.path || lock.network != self.network {
            return Err("Vault proposal changed".into());
        }
        for original in self.originals.iter() {
            if proposal_locks::pczt_owner(original)? != Some(lock.owner) {
                return Err("Vault proposal changed".into());
            }
        }
        let source = identity(&self.path, self.network, &self.uuid)?;
        self.plan
            .check(&source, &views(&self.originals))
            .map_err(|_| "Vault signing account changed")?;
        Ok(source)
    }

    pub(crate) fn request(&self) -> Result<Vec<u8>, String> {
        self.check()?;
        self.plan
            .request_bytes()
            .map(|b| b.to_vec())
            .map_err(|_| "Vault request unavailable".into())
    }

    pub(crate) fn accept(&mut self, response: &[u8]) -> Result<(), String> {
        let source = self.check()?;
        let stage = self
            .plan
            .stage_response(&source, &views(&self.originals), response)
            .map_err(|_| "Vault response does not match this payment")?;
        self.check()?;
        check_response_expiry(&self.path, self.network, &self.originals)?;
        if let Some(deposit) = &self.deposit {
            if self.plan.round_index() + 1 == self.plan.round_count() {
                self.checkpoint_deposit(
                    &deposit.intent_id,
                    stored_proposal_lock(self.id, &self.flow)?.owner,
                )?;
            }
        }
        self.plan
            .publish(stage)
            .map_err(|_| "Vault payment already signed".into())
    }

    pub(crate) fn cancel(&self) -> Result<(), String> {
        if let Some(deposit) = &self.deposit {
            if self.plan.is_accepted() && !deposit.broadcast_started {
                // Cancellation or endpoint selection failed before submission.
                let owner = stored_proposal_lock(self.id, &self.flow)?.owner;
                deposit::close_unsent(&self.path, self.network, &deposit.intent_id, owner)?;
            }
        }
        super::discard_proposal(self.id, &self.flow)
    }

    pub(crate) async fn broadcast(
        &self,
        url: &str,
        spend: Option<&str>,
        output: Option<&str>,
    ) -> Result<super::StoreAndBroadcastPcztsResult, WalletFailure> {
        if self.deposit.is_some() {
            return Err("Use the Vault deposit broadcast for this payment".into());
        }
        let (proofs, signatures) = self.prove(spend, output)?;
        self.submit(url, &proofs, &signatures, spend, output).await
    }

    fn prove(
        &self,
        spend: Option<&str>,
        output: Option<&str>,
    ) -> Result<(Vec<Vec<u8>>, Vec<Vec<u8>>), WalletFailure> {
        let source = self.check()?;
        let proved = self
            .plan
            .prove_payment(&source, &views(&self.originals), spend, output)?;
        self.check()?;
        Ok(proved)
    }

    async fn broadcast_deposit(
        &mut self,
        url: &str,
        spend: Option<&str>,
        output: Option<&str>,
        intent_id: &str,
    ) -> Result<super::StoreAndBroadcastPcztsResult, WalletFailure> {
        let deposit = self
            .deposit
            .as_mut()
            .filter(|d| d.intent_id == intent_id)
            .ok_or("Vault deposit intent does not match this payment")?;
        if !self.plan.is_accepted() {
            return Err("Vault deposit is not signed".into());
        }
        deposit.broadcast_started = true;
        let owner = stored_proposal_lock(self.id, &self.flow)?.owner;
        let result = self
            .send_checkpointed(url, spend, output, intent_id, owner)
            .await;
        match &result {
            Ok(result) => {
                // A failed write leaves the attempt open for deposit::attempt
                // to settle from the chain; the broadcast itself succeeded.
                match deposit::record_result(
                    &self.path,
                    self.network,
                    intent_id,
                    &super::txid_from_io_finalized_pczt(&self.originals[0])?.to_string(),
                    result,
                ) {
                    // Refused before submission: the attempt is closed.
                    Ok(true) if result.status == super::StoreAndBroadcastPcztsResult::EXPIRED => {
                        self.forget_reservation();
                    }
                    Ok(true) => {}
                    Ok(false) => return Err("The Vault deposit attempt was replaced".into()),
                    Err(error) => log::warn!("vault deposit: result not recorded: {error}"),
                }
            }
            // Nothing was sent, and the same signatures can go again once the
            // wallet catches up: the attempt and its reservation stay.
            Err(failure) if failure.code == Some(FailureCode::RetryAfterRecovery) => {}
            // Every other failure, a resend's included, came before the
            // deposit reached a node (see deposit::checkpoint): close the
            // attempt this payment holds and release its reservation
            // together. Before a checkpoint, or for another payment's
            // attempt, nothing closes.
            Err(_) => match deposit::close_unsent(&self.path, self.network, intent_id, owner) {
                Ok(true) => self.forget_reservation(),
                Ok(false) => {}
                // The attempt stays open with its inputs, and settles from
                // the chain once its expiry height passes.
                Err(error) => log::warn!("vault deposit: attempt not closed: {error}"),
            },
        }
        result
    }

    fn checkpoint_deposit(
        &self,
        intent_id: &str,
        owner: zcash_client_backend::wallet::LockOwner,
    ) -> Result<(), String> {
        let original = &self.originals[0];
        let prepared = [(
            super::txid_from_io_finalized_pczt(original)?,
            super::expiry_height_from_io_finalized_pczt(original)?,
        )];
        deposit::checkpoint(
            &self.path,
            self.network,
            &self.uuid,
            intent_id,
            owner,
            &prepared,
        )
    }

    /// Recheck the attempt before proving, including on a retry.
    async fn send_checkpointed(
        &self,
        url: &str,
        spend: Option<&str>,
        output: Option<&str>,
        intent_id: &str,
        owner: zcash_client_backend::wallet::LockOwner,
    ) -> Result<super::StoreAndBroadcastPcztsResult, WalletFailure> {
        self.checkpoint_deposit(intent_id, owner)?;
        let (proofs, signatures) = self.prove(spend, output)?;
        // The attempt now holds the reservation, so a failure releases
        // nothing here; broadcast_deposit settles the attempt.
        super::store_and_broadcast_signed_pczts_for_checkpointed_proposal(
            &self.path,
            url,
            self.network,
            self.id,
            &self.flow,
            &proofs,
            &signatures,
            spend,
            output,
        )
        .await
    }

    /// Drops this process's hold on a reservation its closed attempt
    /// released. Unlocking is owner-scoped and idempotent.
    fn forget_reservation(&self) {
        if let Err(error) = super::discard_proposal(self.id, &self.flow) {
            log::warn!("vault deposit: released reservation not forgotten: {error}");
        }
    }

    async fn submit(
        &self,
        url: &str,
        proofs: &[Vec<u8>],
        signatures: &[Vec<u8>],
        spend: Option<&str>,
        output: Option<&str>,
    ) -> Result<super::StoreAndBroadcastPcztsResult, WalletFailure> {
        super::store_and_broadcast_signed_pczts_for_proposal(
            &self.path,
            url,
            self.network,
            self.id,
            &self.flow,
            proofs,
            signatures,
            spend,
            output,
        )
        .await
    }
}

#[cfg(test)]
pub(super) mod tests {
    use super::*;
    use crate::wallet::sync::open_wallet_db_for_read;
    const ORIGINAL: &[u8] = include_bytes!("../vault/fixtures/independent/original.pczt");
    const RESPONSE: &[u8] = include_bytes!("../vault/fixtures/independent/response.pb");

    #[test]
    fn only_transport_capacity_reports_an_oversized_request() {
        assert_eq!(
            request_error(RoundPlanError::TransportCapacity),
            "vault_request_too_large"
        );
        assert_eq!(
            request_error(RoundPlanError::Original),
            "Vault request refused: Original"
        );
    }

    // Only Wallet-produced PCZTs use the minimal encoding here. An imported
    // v2 PCZT can be valid even when the same transaction fits in v1.
    fn check_wallet_encoding(bytes: &[u8], retained: bool) {
        let pczt = pczt::Pczt::parse(bytes).unwrap();
        assert_eq!(
            pczt.global()
                .proprietary()
                .contains_key(proposal_locks::OWNER_KEY),
            retained
        );
        assert!(pczt.serialize().unwrap().as_slice() == bytes);
    }

    fn sign_frames(
        signing: &vizor_vault_core::signing_account::SigningAccountContext,
        request: &[u8],
    ) -> Zeroizing<Vec<u8>> {
        use vizor_vault_core::signing_round_verification::{prepare_request, SigningRoundLimits};
        use vizor_vault_protocol::{
            signing_limits::RESPONSE_FRAGMENT_BYTES,
            signing_round::{
                SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
                SigningRoundResponse,
            },
            QrFrameEncoder, MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS,
        };
        let fvk = signing.account_context().orchard_fvk_bytes();
        assert!(!request.windows(fvk.len()).any(|bytes| bytes == fvk));
        let transport = crate::api::vault_batch::vault_round_transport(
            request.to_vec(),
            VaultRequestQrProfile::Mobile,
        )
        .unwrap();
        let mut receiver = SigningRoundRequestReassembler::new_untimed();
        for _ in 0..MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS {
            let frame = transport.next_request_frame().unwrap();
            if let SigningRoundRequestReceiveStatus::Complete(decoded) =
                receiver.receive(&frame, std::time::Duration::ZERO).unwrap()
            {
                let body = decoded.encode().unwrap();
                assert!(body == request);
                for child in decoded.children() {
                    check_wallet_encoding(child.request().pczt(), false);
                }
                // Predict the primary frames from the pending request before
                // the signer generates any signatures or repair frames.
                let projection = prepare_request(
                    signing,
                    crate::wallet::vault::signing::policy::round(&decoded).unwrap(),
                    *decoded,
                    SigningRoundLimits::for_signing_request().unwrap(),
                )
                .unwrap()
                .response_projection(RESPONSE_FRAGMENT_BYTES)
                .unwrap();
                let signed = crate::wallet::vault::sign_host_request(&body);
                let reply = SigningRoundResponse::decode(&signed).unwrap();
                let encoder =
                    QrFrameEncoder::for_signing_round_response(&reply, RESPONSE_FRAGMENT_BYTES)
                        .unwrap();
                assert_eq!(projection.canonical_bytes(), signed.len());
                assert_eq!(projection.fragment_count(), encoder.fragment_count());
                let received =
                    crate::wallet::vault::qr_transport::tests::receive_reply(&transport, encoder);
                assert!(received.as_slice() == signed);
                return received;
            }
        }
        panic!("ordinary request incomplete");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn send_proposal_round_trips_through_vault() {
        round_trip(false, Stage::Live).await;
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn nu9_preparation_round_trips_through_vault_on_nu8() {
        use crate::wallet::sync::{get_nu9_preparation_status, propose_consolidation_batch};
        use vizor_vault_core::spend::{OutputRole, ReviewPool};
        use zcash_protocol::consensus::BranchId;

        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let network = WalletNetwork::Test;
        let tip = 4_726_050;
        let source = AccountExport::decode(include_bytes!(
            "../vault/fixtures/sapling-viewing-account/testnet-account.pb"
        ))
        .unwrap()
        .admit(network)
        .unwrap();
        let uuid = fund_vault_ironwood_notes(path, tip, source, &[1_000_000; 21]);
        let (status, approval) = get_nu9_preparation_status(path, network, &uuid)
            .unwrap()
            .unwrap();
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_broadcast_on(
            network,
            u64::from(tip),
        )
        .await;
        let proposal = propose_consolidation_batch(
            path,
            network,
            &uuid,
            FLOW,
            0,
            Some(status.target_notes_max),
            Some(&approval),
            Some(&server.url),
        )
        .await
        .unwrap();
        assert_eq!(proposal.inputs_count, 12);
        let mut payment = Payment::prepare(
            path.into(),
            &server.url,
            "test",
            uuid.clone(),
            proposal.proposal_id,
            FLOW.into(),
            VaultRequestQrProfile::Mobile,
        )
        .await
        .unwrap();
        let account = identity(path, network, &uuid).unwrap();
        let response = sign_frames(
            &account.signing_account_context().unwrap(),
            &payment.request().unwrap(),
        );
        assert!(payment.accept(&response).unwrap());
        let Payment::Ordinary(payment) = payment else {
            panic!("expected ordinary Vault signing");
        };
        let (members, _) = payment
            .plan
            .revalidate_accepted_with_sapling_keys(&account, &views(&payment.originals))
            .unwrap();
        assert_eq!(members.len(), 1);
        let review = members[0].review();
        assert_eq!(review.consensus_branch_id, u32::from(BranchId::Nu8));
        assert_eq!(review.fee_zat, proposal.fee_zatoshi);
        let mut outputs = review.outputs.iter().filter(|o| o.amount_zat > 0);
        let change = outputs.next().unwrap();
        assert_eq!(change.role, OutputRole::OwnedInternal);
        assert_eq!(change.pool, ReviewPool::Ironwood);
        assert_eq!(change.amount_zat, proposal.output_zatoshi);
        assert!(outputs.next().is_none());
        assert_eq!(server.count("/SendTransaction"), 0);
        let result = payment.broadcast(&server.url, None, None).await.unwrap();
        assert_eq!(result.status, "broadcasted", "{:?}", result.message);
        assert_eq!(server.count("/SendTransaction"), 1);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn tex_pair_round_trips_through_vault() {
        round_trip(true, Stage::Live).await;
    }

    const FLOW: &str = "host-payment";
    const BELOW: u32 = 4_590_000;
    const TIP: u32 = BELOW + 13;

    #[derive(Clone, Copy, PartialEq)]
    enum Stage {
        Live,
        BeforeExit,
        Relaunched,
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn restart_requires_fresh_ordinary_and_tex_approval() {
        const CHILD: &str = "VIZOR_TEST_ORDINARY_RESTART";
        if let Ok(stage) = std::env::var(CHILD) {
            let tex = std::env::var("VIZOR_TEST_TEX").unwrap().parse().unwrap();
            let stage = match stage.as_str() {
                "approve" => Stage::BeforeExit,
                "recover" => Stage::Relaunched,
                _ => panic!("unknown restart stage"),
            };
            round_trip(tex, stage).await;
            return;
        }

        for tex in [false, true] {
            let dir = tempfile::tempdir().unwrap();
            for stage in ["approve", "recover"] {
                let status = std::process::Command::new(std::env::current_exe().unwrap())
                    .args([
                        "--exact",
                        "wallet::sync::vault_send::tests::restart_requires_fresh_ordinary_and_tex_approval",
                    ])
                    .current_dir(dir.path())
                    .env(CHILD, stage)
                    .env("VIZOR_TEST_TEX", tex.to_string())
                    .status()
                    .unwrap();
                assert!(status.success(), "{stage} failed for tex={tex}");
            }
            // Also catch an exact test filter that accidentally ran zero tests.
            assert!(dir.path().join("payment.sqlite").is_file());
            assert!(!dir.path().join("stale.response").exists());
        }
    }

    fn recover_payment(path: &str, tex: bool) -> String {
        let conn = rusqlite::Connection::open(path).unwrap();
        let count = |sql| conn.query_row(sql, [], |r| r.get::<_, i64>(0)).unwrap();
        let locks = "SELECT COUNT(*) FROM vizor_send_proposal_locks";
        let reserved =
            "SELECT COUNT(*) FROM addresses WHERE key_scope = 2 AND exposed_at_height IS NOT NULL";
        assert_eq!(count(locks), 1);
        assert_eq!(count(reserved), i64::from(tex));
        assert_eq!(
            count(
                "SELECT COUNT(*) FROM transactions WHERE raw IS NOT NULL AND mined_height IS NULL"
            ),
            0
        );
        let id = std::fs::read_to_string("proposal.id")
            .unwrap()
            .parse()
            .unwrap();
        assert!(stored_proposal_lock(id, FLOW).is_err());
        proposal_locks::recover_before_balance(path, WalletNetwork::Test).unwrap();
        assert_eq!(count(locks), 0);
        assert_eq!(count(reserved), 0);
        proposal_locks::recover_previous_process(path, WalletNetwork::Test).unwrap();
        // Stand in for sync correcting the incomplete mined row before reissuing.
        assert_eq!(
            conn.execute(
                "DELETE FROM transactions WHERE txid = ?1 AND raw IS NULL",
                [std::fs::read("incomplete.txid").unwrap()]
            )
            .unwrap(),
            1
        );
        let uuid: uuid::Uuid = conn
            .query_row("SELECT uuid FROM accounts", [], |r| r.get(0))
            .unwrap();
        uuid.to_string()
    }

    fn fund_account(path: &str) -> String {
        fund_account_with(path, false)
    }

    /// One 1,000,000 zat note at the synthetic Vault account, in Sapling or
    /// otherwise Ironwood.
    fn fund_account_with(path: &str, sapling: bool) -> String {
        let pool = if sapling {
            Funding::Sapling
        } else {
            Funding::Ironwood
        };
        let (uuid, tip) = fund_notes(path, pool, 1);
        assert_eq!(tip, TIP);
        uuid
    }

    #[derive(Clone, Copy)]
    enum Funding {
        Sapling,
        /// Notes of the Orchard protocol in the Orchard pool, which Immediate
        /// migration moves to Ironwood.
        Orchard,
        OrchardChange,
        Ironwood,
    }

    /// `notes` 1,000,000 zat notes at the synthetic Vault account, one per
    /// block, then 12 empty blocks. Returns the account and the chain tip.
    fn fund_notes(path: &str, pool: Funding, notes: u32) -> (String, u32) {
        fund_note_values(path, pool, &vec![1_000_000; notes as usize])
    }

    /// One note per value at the synthetic Vault account, one per block, then
    /// 12 empty blocks. Returns the account and the chain tip.
    fn fund_note_values(path: &str, pool: Funding, values: &[u64]) -> (String, u32) {
        let source = AccountExport::decode(include_bytes!(
            "../vault/fixtures/sapling-viewing-account/testnet-account.pb"
        ))
        .unwrap()
        .admit(WalletNetwork::Test)
        .unwrap();

        fund_at(path, pool, values, BELOW, source)
    }

    /// One Ironwood note per value, the last 12 blocks before `tip` empty.
    pub(in crate::wallet::sync) fn fund_vault_ironwood_notes(
        path: &str,
        tip: u32,
        source: crate::wallet::vault::AdmittedAccountExport,
        values: &[u64],
    ) -> String {
        let below = tip - 12 - values.len() as u32;
        let (uuid, height) = fund_at(path, Funding::Ironwood, values, below, source);
        assert_eq!(height, tip);
        uuid
    }

    fn fund_at(
        path: &str,
        pool: Funding,
        values: &[u64],
        below: u32,
        source: crate::wallet::vault::AdmittedAccountExport,
    ) -> (String, u32) {
        let n = WalletNetwork::Test;
        let (uuid, _) =
            keys::import_vault_account(path, n, "Synthetic", &source, u64::from(below + 1))
                .unwrap();
        let ufvk = zcash_keys::keys::UnifiedFullViewingKey::decode(
            &n,
            &source.account().effective_watch_ufvk().unwrap(),
        )
        .unwrap();
        (uuid, scan_funding(path, pool, values, below, &ufvk))
    }

    pub(in crate::wallet::sync) fn fund_orchard_account(
        path: &str,
        signer: Option<keys::HardwareSignerKind>,
        values: &[u64],
    ) -> String {
        use secrecy::{ExposeSecret, SecretVec};
        use zcash_keys::keys::UnifiedSpendingKey;

        let n = WalletNetwork::Test;
        let seed = SecretVec::new(vec![17; 64]);
        let ufvk = UnifiedSpendingKey::from_seed(&n, seed.expose_secret(), zip32::AccountId::ZERO)
            .unwrap()
            .to_unified_full_viewing_key();
        let birthday = Some(u64::from(BELOW + 1));
        let (uuid, _) = match signer {
            None => keys::init_db_and_create_account(path, n, &seed, birthday, "Software"),
            Some(device) => keys::import_hardware_account(
                path,
                n,
                "Hardware",
                &ufvk.encode(&n).unwrap(),
                &zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret())
                    .unwrap()
                    .to_bytes(),
                0,
                birthday,
                device,
            ),
        }
        .unwrap();
        scan_funding(path, Funding::Orchard, values, BELOW, &ufvk);
        uuid
    }

    /// The upgrades of `network`, for the library's test chains.
    pub(in crate::wallet::sync) fn local_network(
        network: WalletNetwork,
    ) -> zcash_protocol::local_consensus::LocalNetwork {
        use zcash_protocol::consensus::{NetworkUpgrade::*, Parameters};
        let height = |upgrade| network.activation_height(upgrade);
        zcash_protocol::local_consensus::LocalNetwork {
            overwinter: height(Overwinter),
            sapling: height(Sapling),
            blossom: height(Blossom),
            heartwood: height(Heartwood),
            canopy: height(Canopy),
            nu5: height(Nu5),
            nu6: height(Nu6),
            nu6_1: height(Nu6_1),
            nu6_2: height(Nu6_2),
            nu6_3: height(Nu6_3),
            nu7: height(Nu7),
            nu8: height(Nu8),
            nu9: height(Nu9),
        }
    }

    fn scan_funding(
        path: &str,
        pool: Funding,
        values: &[u64],
        below: u32,
        ufvk: &zcash_keys::keys::UnifiedFullViewingKey,
    ) -> u32 {
        use zcash_client_backend::data_api::{
            chain::{scan_cached_blocks, ChainState},
            testing::{AddressType, InitialChainState, IronwoodFvk, TestBuilder},
            WalletWrite,
        };
        use zcash_client_sqlite::testing::{db::TestDbFactory, BlockCache};
        use zcash_primitives::block::BlockHash;
        use zcash_protocol::value::Zatoshis;
        let n = WalletNetwork::Test;
        let network = local_network(n);

        let initial = ChainState::empty(below.into(), BlockHash([0; 32]));
        let mut chain = TestBuilder::new()
            .with_network(network)
            .with_data_store_factory(TestDbFactory::default())
            .with_block_cache(BlockCache::new())
            .with_initial_chain_state(|_, _| InitialChainState {
                chain_state: initial.clone(),
                prior_sapling_roots: vec![],
                prior_orchard_roots: vec![],
            })
            .with_account_having_current_birthday()
            .build();
        let notes = values.len() as u32;
        let mut first = None;
        for value in values {
            let value = Zatoshis::from_u64(*value).unwrap();
            let height = match pool {
                Funding::Sapling => {
                    let fvk = ufvk.sapling().unwrap();
                    chain
                        .generate_next_block(fvk, AddressType::DefaultExternal, value)
                        .0
                }
                Funding::Orchard | Funding::OrchardChange => {
                    let fvk = ufvk.orchard().unwrap().clone();
                    let address = if matches!(pool, Funding::OrchardChange) {
                        AddressType::Internal
                    } else {
                        AddressType::DefaultExternal
                    };
                    chain.generate_next_block(&fvk, address, value).0
                }
                Funding::Ironwood => {
                    let fvk = IronwoodFvk(ufvk.orchard().unwrap().clone());
                    chain
                        .generate_next_block(&fvk, AddressType::DefaultExternal, value)
                        .0
                }
            };
            first.get_or_insert(height);
        }
        for _ in 0..12 {
            chain.generate_empty_block();
        }
        let first = first.unwrap();
        let tip = u32::from(first) + notes - 1 + 12;
        let mut db = open_wallet_db_for_read(path, n).unwrap();
        db.update_chain_tip(tip.into()).unwrap();
        scan_cached_blocks(
            &n,
            chain.cache(),
            &mut db,
            first,
            &initial,
            (notes + 12) as usize,
        )
        .unwrap();
        tip
    }

    async fn round_trip(tex: bool, stage: Stage) {
        use zcash_address::ToAddress;
        use zcash_protocol::consensus::Parameters;
        let n = WalletNetwork::Test;
        let temp = (stage == Stage::Live).then(|| tempfile::NamedTempFile::new().unwrap());
        let path = temp
            .as_ref()
            .map_or("payment.sqlite", |f| f.path().to_str().unwrap());
        let uuid = if stage == Stage::Relaunched {
            recover_payment(path, tex)
        } else {
            fund_account(path)
        };
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_broadcast_on(
            n,
            u64::from(TIP),
        )
        .await;
        let to = zcash_keys::address::Address::Transparent(
            transparent::address::TransparentAddress::PublicKeyHash([7; 20]),
        )
        .to_zcash_address(&n)
        .to_string();
        let to = if tex {
            zcash_address::ZcashAddress::from_tex(n.network_type(), [7; 20]).to_string()
        } else {
            to
        };
        let flow = FLOW;
        let proposal = crate::api::sync::propose_send(
            path.into(),
            "test".into(),
            uuid.clone(),
            flow.into(),
            to.clone(),
            100_000,
            None,
            Some("shielded_only".into()),
        )
        .unwrap();
        let mut payment = Payment::prepare(
            path.into(),
            &server.url,
            "test",
            uuid.clone(),
            proposal.proposal_id,
            flow.into(),
            VaultRequestQrProfile::Mobile,
        )
        .await
        .unwrap();
        let signing = identity(path, n, &uuid)
            .unwrap()
            .signing_account_context()
            .unwrap();
        let (_, count, originals) = payment.progress();
        assert_eq!(originals, if tex { 2 } else { 1 });
        for index in 0..count {
            assert_eq!(payment.progress(), (index + 1, count, originals));
            let request = payment.request().unwrap();
            if index == 0 && stage == Stage::Relaunched {
                // Replay input only. Recovery itself has access to just the wallet DB.
                let stale = std::fs::read("stale.response").unwrap();
                assert!(payment.accept(&stale).is_err());
                assert_eq!(payment.request().unwrap(), request);
                assert_eq!(server.count("/SendTransaction"), 0);
            }
            let response = sign_frames(&signing, &request);
            if index == 0 && stage == Stage::BeforeExit {
                std::fs::write("stale.response", response.as_slice()).unwrap();
            }
            assert!(payment.accept(RESPONSE).is_err());
            assert_eq!(payment.request().unwrap(), request);
            assert_eq!(payment.accept(&response).unwrap(), index + 1 == count);
            assert!(payment.accept(&response).is_err());
        }
        let Payment::Ordinary(payment) = payment else {
            panic!("ordinary")
        };
        let source = identity(path, n, &uuid).unwrap();
        for original in payment.originals.iter() {
            check_wallet_encoding(original, true);
        }
        let (members, _) = payment
            .plan
            .revalidate_accepted_with_sapling_keys(&source, &views(&payment.originals))
            .unwrap();
        assert_eq!(members.len(), if tex { 2 } else { 1 });
        assert_ne!(members[0].pczt(), payment.originals[0].as_slice());
        let final_review = members.last().unwrap().review();
        let recipient = final_review
            .outputs
            .iter()
            .find(|output| output.address == to)
            .unwrap();
        assert_eq!(recipient.amount_zat, 100_000);
        if tex {
            use vizor_vault_core::{spend::ReviewPool, transparent_inputs::TransparentInputScope};

            // The second step spends the first step's ephemeral output, even
            // when a restart required a completely new signing operation.
            let parent = members[0].review();
            let [input] = final_review.transparent_inputs.as_slice() else {
                panic!("expected one TEX input");
            };
            assert_eq!(input.scope, TransparentInputScope::Ephemeral);
            assert_eq!(input.prevout_txid, parent.effect_hash);
            let intermediate = parent
                .outputs
                .iter()
                .find(|output| {
                    output.pool == ReviewPool::Transparent
                        && output.action_index == input.prevout_index
                })
                .unwrap();
            assert_eq!(intermediate.amount_zat, input.value_zat);
            assert_eq!(input.value_zat, recipient.amount_zat + final_review.fee_zat);
        }
        if stage == Stage::Live {
            // P2PKH and TEX share a script. The wallet must preserve the
            // declared recipient on the final step, even for a linked pair.
            let mut originals = views(&payment.originals);
            let last = originals.last_mut().unwrap();
            let pczt = pczt::Pczt::parse(last).unwrap();
            assert_eq!(
                pczt.transparent().outputs()[0].user_address().as_ref(),
                Some(&to)
            );
            let stripped = pczt::roles::redactor::Redactor::new(pczt)
                .redact_transparent_with(|mut bundle| {
                    bundle.redact_outputs(|mut output| output.clear_user_address());
                })
                .finish()
                .serialize()
                .unwrap();
            *last = &stripped;
            assert!(matches!(
                OrdinaryRoundPlan::new(&source, &originals, VaultRequestQrProfile::Mobile),
                Err(crate::wallet::vault::signing::round_plan::RoundPlanError::Original)
            ));
        }
        if tex || stage != Stage::Live {
            // Simulate a mined row whose payload has not yet been recovered. The same
            // approved payment must remain usable once the stale evidence is removed.
            let txid =
                super::super::pczt::txid_from_io_finalized_pczt(&payment.originals[0]).unwrap();
            let conn = rusqlite::Connection::open(path).unwrap();
            conn.execute(
                "INSERT INTO transactions (txid, mined_height, min_observed_height) VALUES (?1, ?2, ?2)",
                rusqlite::params![txid.as_ref(), TIP],
            ).unwrap();
            let failure = payment
                .broadcast(&server.url, None, None)
                .await
                .err()
                .unwrap();
            let error = crate::api::sync::ApiWalletError::from(failure);
            assert!(matches!(
                error.code,
                crate::api::sync::ApiWalletErrorCode::RetryAfterRecovery
            ));
            assert_eq!(server.count("/SendTransaction"), 0);
            if stage == Stage::BeforeExit {
                assert!(stored_proposal_lock(payment.id, &payment.flow).is_ok());
                std::fs::write("proposal.id", payment.id.to_string()).unwrap();
                std::fs::write("incomplete.txid", txid.as_ref()).unwrap();
                // Exit without cancelling the approved payment or clearing the lock.
                return;
            }
            assert_eq!(
                conn.execute("DELETE FROM transactions WHERE txid = ?1", [txid.as_ref()])
                    .unwrap(),
                1
            );
            let result = payment.broadcast(&server.url, None, None).await.unwrap();
            assert_eq!(result.status, "broadcasted", "{:?}", result.message);
            assert!(payment.broadcast(&server.url, None, None).await.is_err());
            assert_eq!(server.count("/SendTransaction"), if tex { 2 } else { 1 });
            if stage == Stage::Relaunched {
                std::fs::remove_file("stale.response").unwrap();
            }
        } else {
            payment.cancel().unwrap();
            assert_eq!(server.count("/SendTransaction"), 0);
        }
    }

    /// A distinct Orchard-only card address, as a Gift Card's software
    /// account would give one.
    fn card_address(index: u32) -> String {
        let sk = orchard::keys::SpendingKey::from_bytes([42; 32]).unwrap();
        let receiver = orchard::keys::FullViewingKey::from(&sk)
            .address_at(index, orchard::keys::Scope::External);
        let ua = zcash_keys::address::UnifiedAddress::from_receivers(
            Some(receiver),
            None,
            None,
            None,
            None,
        )
        .unwrap();
        zcash_keys::address::Address::from(ua)
            .to_zcash_address(&WalletNetwork::Test)
            .to_string()
    }

    const CARD_ZAT: u64 = 1_000;

    /// Funds `cards` Gift Cards from the Vault account in one transaction, has
    /// the vendored Vault review and sign it, and broadcasts it. Returns the
    /// largest original PCZT, or the first refusal on the way.
    async fn fund_cards_through_vault(cards: u32) -> Result<usize, String> {
        fund_cards_from_notes(cards, &[1_000_000]).await
    }

    async fn fund_cards_from_notes(cards: u32, notes: &[u64]) -> Result<usize, String> {
        fund_cards_from_pool(Funding::Ironwood, cards, notes, CARD_ZAT).await
    }

    type Planned = (
        vizor_vault_core::spend::SpendShape,
        vizor_vault_core::spend::CompactSignerView,
    );

    /// What the draft check counts for a stored proposal.
    fn planned(proposal_id: u64) -> Planned {
        let store = super::super::PROPOSAL_STORE.lock().unwrap();
        let proposal = &store.proposals[&proposal_id].proposal;
        let branch = zcash_protocol::consensus::BranchId::for_height(
            &WalletNetwork::Test,
            proposal.min_target_height().into(),
        );
        crate::wallet::sync::send::vault_payment_link_batch_counts(proposal, branch).unwrap()
    }

    /// The draft counts are those of the PCZT Vault receives, and their bound
    /// is close to its size. Without key paths a request is 48 bytes shorter
    /// for each spend Vault signs.
    fn check_planned(original: &[u8], request: &[u8], (shape, view): Planned) {
        use crate::wallet::vault::signing::{compact_signer_view, payment_signer_view};
        let request =
            vizor_vault_protocol::signing_round::SigningRoundRequest::decode(request).unwrap();
        let sent = request.children()[0].request().pczt();
        let original = pczt::Pczt::parse(original).unwrap();
        assert!(payment_signer_view(original.clone()).unwrap() == sent);
        let parsed = pczt::Pczt::parse(sent).unwrap();
        let (orchard, ironwood) = (parsed.orchard().actions(), parsed.ironwood().actions());
        assert_eq!(shape.orchard_actions, orchard.len());
        assert_eq!(shape.ironwood_actions, ironwood.len());
        let signed = orchard
            .iter()
            .chain(ironwood)
            .filter(|action| action.spend().spend_auth_sig().is_none())
            .count();
        assert_eq!(shape.required_signatures, signed);
        assert_eq!(view.signed_spends, signed);
        let check_keys = |bundle: &orchard::pczt::Bundle| {
            for action in bundle.actions() {
                let spend = action.spend();
                let padding = spend.spend_auth_sig().is_some();
                assert_eq!(spend.fvk().is_some(), padding);
                if padding {
                    assert_eq!(spend.value().unwrap().inner(), 0);
                }
            }
            Ok(())
        };
        pczt::roles::verifier::Verifier::new(parsed)
            .with_orchard::<(), _>(check_keys)
            .unwrap()
            .with_ironwood::<(), _>(check_keys)
            .unwrap();
        let planned = view.upper_bound_bytes().unwrap();
        let with_paths = compact_signer_view(original).unwrap();
        assert_eq!(with_paths.len(), sent.len() + 48 * signed);
        eprintln!(
            "{signed} spends: {} bytes with key paths, {} without, {planned} planned",
            with_paths.len(),
            sent.len()
        );
        assert!((sent.len()..=sent.len() + 512).contains(&planned));
    }

    async fn fund_cards_from_pool(
        pool: Funding,
        cards: u32,
        notes: &[u64],
        amount: u64,
    ) -> Result<usize, String> {
        let n = WalletNetwork::Test;
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let (uuid, tip) = fund_note_values(path, pool, notes);
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_broadcast_on(
            n,
            u64::from(tip),
        )
        .await;
        let addresses: Vec<_> = (0..cards).map(card_address).collect();
        let flow = "gift-card-vault";
        let proposal = if cards == 1 {
            crate::api::sync::propose_send(
                path.into(),
                "test".into(),
                uuid.clone(),
                flow.into(),
                addresses[0].clone(),
                amount,
                None,
                Some("shielded_only".into()),
            )
            .map_err(|e| e.message)?
        } else {
            crate::api::sync::propose_payment_link_batch(
                path.into(),
                "test".into(),
                uuid.clone(),
                flow.into(),
                addresses.clone(),
                amount,
            )
            .map_err(|e| e.message)?
        };
        let planned = planned(proposal.proposal_id);
        let mut payment = Payment::prepare(
            path.into(),
            &server.url,
            "test",
            uuid.clone(),
            proposal.proposal_id,
            flow.into(),
            VaultRequestQrProfile::Mobile,
        )
        .await?;
        let prepared = payment.prepared_transactions()?;
        assert_eq!(prepared.len(), 1, "a Gift Card funding is one transaction");
        let signing = identity(path, n, &uuid)
            .unwrap()
            .signing_account_context()
            .unwrap();
        assert_eq!(payment.progress(), (1, 1, 1));
        let request = payment.request()?;
        assert!(payment.accept(&sign_frames(&signing, &request))?);
        let Payment::Ordinary(ordinary) = &payment else {
            panic!("ordinary")
        };
        // Gift Card funding retains the account viewing key only in Wallet.
        // Check the actual encoded request for both single and grouped cards.
        let fvk = signing.account_context().orchard_fvk_bytes();
        assert!(ordinary.originals[0]
            .windows(fvk.len())
            .any(|bytes| bytes == fvk));
        assert!(!request.windows(fvk.len()).any(|bytes| bytes == fvk));
        let size = ordinary.originals.iter().map(Vec::len).max().unwrap();
        check_planned(&ordinary.originals[0], &request, planned);
        let source = identity(path, n, &uuid).unwrap();
        let (members, _) = ordinary
            .plan
            .revalidate_accepted_with_sapling_keys(&source, &views(&ordinary.originals))
            .unwrap();
        let review = members.last().unwrap().review();
        // Every card is an external payment of its own amount; nothing else
        // leaves the account.
        for address in &addresses {
            let output = review
                .outputs
                .iter()
                .find(|output| &output.address == address)
                .unwrap_or_else(|| panic!("{address} is not reviewed"));
            assert_eq!(
                output.role,
                vizor_vault_core::spend::OutputRole::ExternalPayment
            );
            assert_eq!(output.amount_zat, amount);
        }
        let external = review
            .outputs
            .iter()
            .filter(|output| output.role != vizor_vault_core::spend::OutputRole::OwnedInternal)
            .count();
        assert_eq!(external, addresses.len());
        assert_eq!(review.fee_zat, proposal.fee_zatoshi);

        let result = payment
            .broadcast(&server.url, None, None)
            .await
            .map_err(|e| e.message)?;
        assert_eq!(result.status, "broadcasted", "{:?}", result.message);
        // Recovery records the prepared txid before signing; it must be the
        // transaction that reached the network.
        assert_eq!(result.txids, prepared[0].0.to_string());
        assert_eq!(server.count("/SendTransaction"), 1);
        Ok(size)
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_gift_card_funding_round_trips_through_vault_with_its_prepared_txid() {
        fund_cards_through_vault(1).await.unwrap();
    }

    /// Groups up to the largest fit one Vault request: 50 cards with dust
    /// change from one Ironwood note are 51 actions.
    #[tokio::test(flavor = "multi_thread")]
    async fn gift_card_groups_fit_one_vault_request() {
        for cards in [2, 30, 40, 50] {
            let size = fund_cards_through_vault(cards)
                .await
                .unwrap_or_else(|e| panic!("{cards} cards: {e}"));
            eprintln!("{cards} cards: original PCZT {size} bytes");
        }
    }

    /// The largest group beside 51 real spends: the spends must fit Vault's
    /// request too.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_full_gift_card_group_funded_from_many_notes_fits_one_vault_request() {
        // 51 notes of 6,000 pay 50 × 1,000 plus 51 actions' fee, so every
        // note is spent.
        let size = fund_cards_from_notes(50, &[6_000; 51]).await.unwrap();
        eprintln!("50 cards from 51 notes: original PCZT {size} bytes");
    }

    const DEPOSIT_INTENT: &str = "swap-intent-1";

    /// A swap deposit to a transparent address, signed by Vault once.
    async fn signed_deposit(
        path: &str,
    ) -> (Ordinary, crate::wallet::sync_engine::test_lwd::CapturingLwd) {
        let n = WalletNetwork::Test;
        let uuid = fund_account(path);
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_broadcast_on(
            n,
            u64::from(TIP),
        )
        .await;
        let payment = sign_deposit(path, &server.url, &uuid, "swap-deposit").await;
        (payment, server)
    }

    async fn sign_deposit(path: &str, url: &str, uuid: &str, flow: &str) -> Ordinary {
        let n = WalletNetwork::Test;
        let mut payment = prepare_deposit(path, url, uuid, flow).await;
        let signing = identity(path, n, uuid)
            .unwrap()
            .signing_account_context()
            .unwrap();
        let (_, count, _) = payment.progress();
        for index in 0..count {
            let response = sign_frames(&signing, &payment.request().unwrap());
            assert_eq!(payment.accept(&response).unwrap(), index + 1 == count);
        }
        let Payment::Ordinary(payment) = payment else {
            panic!("ordinary")
        };
        payment
    }

    fn deposit_proposal(path: &str, uuid: &str, flow: &str) -> u64 {
        let n = WalletNetwork::Test;
        let to = zcash_keys::address::Address::Transparent(
            transparent::address::TransparentAddress::PublicKeyHash([7; 20]),
        )
        .to_zcash_address(&n)
        .to_string();
        let proposal = crate::api::sync::propose_send(
            path.into(),
            "test".into(),
            uuid.to_owned(),
            flow.into(),
            to,
            100_000,
            None,
            Some("shielded_only".into()),
        )
        .unwrap();
        proposal.proposal_id
    }

    async fn prepare_deposit(path: &str, url: &str, uuid: &str, flow: &str) -> Payment {
        let proposal_id = deposit_proposal(path, uuid, flow);
        let mut payment = Payment::prepare(
            path.into(),
            url,
            "test",
            uuid.to_owned(),
            proposal_id,
            flow.into(),
            VaultRequestQrProfile::Mobile,
        )
        .await
        .unwrap();
        payment.bind_deposit(DEPOSIT_INTENT.into()).unwrap();
        payment
    }

    /// The deposit attempt's state, the reservation rows' phases and the
    /// inputs still locked.
    fn deposit_state(path: &str) -> (Option<String>, Vec<String>, u32) {
        use rusqlite::OptionalExtension;
        let conn = rusqlite::Connection::open(path).unwrap();
        let attempt = conn
            .query_row(
                "SELECT state FROM vizor_vault_deposit_attempts WHERE intent_id = ?1",
                [DEPOSIT_INTENT],
                |row| row.get(0),
            )
            .optional()
            .unwrap();
        let phases = conn
            .prepare("SELECT phase FROM vizor_send_proposal_locks ORDER BY phase")
            .unwrap()
            .query_map([], |row| row.get(0))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        let locked = conn
            .query_row(
                "SELECT COUNT(*) FROM ironwood_received_notes WHERE lock_owner IS NOT NULL",
                [],
                |row| row.get(0),
            )
            .unwrap();
        (attempt, phases, locked)
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_signed_deposit_blocks_reopening_before_endpoint_selection_and_releases_on_cancel() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let (payment, server) = signed_deposit(path).await;
        assert!(matches!(
            deposit::attempt(path, &server.url, payment.network, DEPOSIT_INTENT)
                .await
                .unwrap(),
            deposit::Attempt::Pending { .. }
        ));
        assert_eq!(server.count("/SendTransaction"), 0);
        payment.cancel().unwrap();
        assert_eq!(deposit_state(path), (None, vec![], 0));
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_recorded_deposit_restores_its_txid_and_refuses_a_second_approval() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let (uuid, tip) = fund_notes(path, Funding::Ironwood, 2);
        let network = WalletNetwork::Test;
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_broadcast_on(
            network,
            u64::from(tip),
        )
        .await;
        let mut first = sign_deposit(path, &server.url, &uuid, "first").await;
        let result = first
            .broadcast_deposit(&server.url, None, None, DEPOSIT_INTENT)
            .await
            .unwrap();
        deposit::acknowledge(path, network, DEPOSIT_INTENT, &result.txids).unwrap();
        let recovered = deposit::attempt(path, &server.url, network, DEPOSIT_INTENT)
            .await
            .unwrap();
        let deposit::Attempt::Result(stored) = recovered else {
            panic!("lost the first result")
        };
        assert_eq!(stored.txid, result.txids);
        deposit::acknowledge(path, network, DEPOSIT_INTENT, &result.txids).unwrap();

        // A stale signing page still has enough inputs to pay a second time.
        let mut second = prepare_deposit(path, &server.url, &uuid, "second").await;
        let signing = identity(path, network, &uuid)
            .unwrap()
            .signing_account_context()
            .unwrap();
        let response = sign_frames(&signing, &second.request().unwrap());
        let error = second.accept(&response).unwrap_err();
        assert!(
            error.contains("already has an open Vault deposit"),
            "{error}"
        );
        second.cancel().unwrap();
        assert_eq!(server.count("/SendTransaction"), 1);
        assert_eq!(deposit_state(path).0.as_deref(), Some("recorded"));
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn interrupted_deposit_cannot_erase_a_dispatched_attempt_on_retry() {
        use crate::api::vault_send::{prepare_vault_payment, retained_test_request};
        use crate::wallet::sync_engine::test_lwd::CapturingLwd;
        use std::time::Duration;

        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let network = WalletNetwork::Test;
        let (server, gate) = CapturingLwd::start_for_held_broadcast_on(network, TIP.into()).await;
        let uuid = fund_account(path);
        let proposal_id = deposit_proposal(path, &uuid, "swap-deposit");
        let payment = prepare_vault_payment(
            path.into(),
            server.url.clone(),
            "test".into(),
            uuid.clone(),
            proposal_id,
            "swap-deposit".into(),
            VaultRequestQrProfile::Mobile,
            Some(DEPOSIT_INTENT.into()),
        )
        .await
        .unwrap();
        let signing = identity(path, network, &uuid)
            .unwrap()
            .signing_account_context()
            .unwrap();
        let request = payment.request().unwrap();
        let response = sign_frames(&signing, &retained_test_request(&payment));
        assert!(payment
            .accept(&request.transport, Some(response.to_vec()))
            .unwrap());

        let send = |url| payment.broadcast_deposit(url, None, None, DEPOSIT_INTENT.into());
        let mut first = Box::pin(send(server.url.clone()));
        tokio::select! {
            _ = &mut first => panic!("server should be holding the response"),
            _ = tokio::time::sleep(Duration::from_secs(60)) => panic!("no deposit received"),
            _ = async {
                while server.sent_transactions().is_empty() {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            } => {}
        }
        let dispatched = deposit_state(path);
        assert_eq!(dispatched.0.as_deref(), Some("submitting"));
        assert!(dispatched.2 > 0);
        assert!(payment.cancel().is_err());
        drop(first);
        gate.notify_one();

        // A failing endpoint used to clear the checkpoint and unlock the inputs.
        let failure = send("http://127.0.0.1:1".into()).await.err().unwrap();
        assert_eq!(failure.message, "Vault payment is closed");
        payment.cancel().unwrap();
        assert_eq!(deposit_state(path), dispatched);
        assert_eq!(server.sent_transactions().len(), 1);
        assert!(matches!(
            deposit::attempt(path, &server.url, network, DEPOSIT_INTENT)
                .await
                .unwrap(),
            deposit::Attempt::Pending { .. }
        ));
    }

    /// A route that cannot open fails the deposit before any node saw it.
    /// The broadcast path releases nothing the attempt holds; the attempt
    /// then closes and releases its inputs together, so Vault may sign again.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_deposit_that_never_left_closes_its_attempt_with_its_reservation() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let (mut payment, server) = signed_deposit(path).await;
        const UNREACHABLE: &str = "http://127.0.0.1:1";

        // The broadcast path alone, after the checkpoint.
        let (proofs, signatures) = payment.prove(None, None).unwrap();
        let prepared = [(
            super::super::txid_from_io_finalized_pczt(&payment.originals[0]).unwrap(),
            super::super::expiry_height_from_io_finalized_pczt(&payment.originals[0]).unwrap(),
        )];
        let owner = stored_proposal_lock(payment.id, &payment.flow)
            .unwrap()
            .owner;
        deposit::checkpoint(
            path,
            payment.network,
            &payment.uuid,
            DEPOSIT_INTENT,
            owner,
            &prepared,
        )
        .unwrap();
        let checkpointed = deposit_state(path);
        assert_eq!(checkpointed.0.as_deref(), Some("submitting"));
        assert!(checkpointed.2 > 0);
        let failure = super::super::store_and_broadcast_signed_pczts_for_checkpointed_proposal(
            path,
            UNREACHABLE,
            payment.network,
            payment.id,
            &payment.flow,
            &proofs,
            &signatures,
            None,
            None,
        )
        .await
        .err()
        .unwrap();
        assert_ne!(failure.code, Some(FailureCode::RetryAfterRecovery));
        assert_eq!(
            deposit_state(path),
            checkpointed,
            "inputs stay reserved while the attempt is open"
        );

        // The deposit path closes it: the attempt and its reservation go.
        let failure = payment
            .broadcast_deposit(UNREACHABLE, None, None, DEPOSIT_INTENT)
            .await
            .err()
            .unwrap();
        assert_ne!(failure.code, Some(FailureCode::RetryAfterRecovery));
        assert_eq!(deposit_state(path), (None, vec![], 0));
        assert!(stored_proposal_lock(payment.id, &payment.flow).is_err());
        assert_eq!(server.count("/SendTransaction"), 0);
    }

    /// A deposit refused until private recovery catches up keeps its attempt,
    /// reservation and signatures, and goes out on retry without a second
    /// Vault approval.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_retryable_deposit_keeps_its_attempt_and_sends_the_same_signatures() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let (mut payment, server) = signed_deposit(path).await;
        // A mined row whose payload is not recovered yet: Rust refuses with
        // its retry code before anything is sent, as in the send path.
        let txid = super::super::pczt::txid_from_io_finalized_pczt(&payment.originals[0]).unwrap();
        let conn = rusqlite::Connection::open(path).unwrap();
        conn.execute(
            "INSERT INTO transactions (txid, mined_height, min_observed_height) VALUES (?1, ?2, ?2)",
            rusqlite::params![txid.as_ref(), TIP],
        )
        .unwrap();
        let failure = payment
            .broadcast_deposit(&server.url, None, None, DEPOSIT_INTENT)
            .await
            .err()
            .unwrap();
        assert_eq!(failure.code, Some(FailureCode::RetryAfterRecovery));
        let (attempt, phases, locked) = deposit_state(path);
        assert_eq!(attempt.as_deref(), Some("submitting"));
        assert!(phases.iter().all(|phase| phase == "signed") && !phases.is_empty());
        assert!(locked > 0);
        assert!(stored_proposal_lock(payment.id, &payment.flow).is_ok());
        assert_eq!(server.count("/SendTransaction"), 0);

        // A failure before this payment's checkpoint closes nothing it does
        // not hold: here its reservation already belongs to the first intent.
        let kept = deposit_state(path);
        assert!(payment
            .broadcast_deposit(&server.url, None, None, "another-intent")
            .await
            .is_err());
        assert_eq!(deposit_state(path), kept);
        assert!(stored_proposal_lock(payment.id, &payment.flow).is_ok());

        conn.execute("DELETE FROM transactions WHERE txid = ?1", [txid.as_ref()])
            .unwrap();
        let result = payment
            .broadcast_deposit(&server.url, None, None, DEPOSIT_INTENT)
            .await
            .unwrap();
        assert_eq!(result.status, "broadcasted", "{:?}", result.message);
        assert_eq!(result.txids, txid.to_string());
        assert_eq!(deposit_state(path).0.as_deref(), Some("result"));
        assert_eq!(server.count("/SendTransaction"), 1);
    }

    /// `kPaymentLinkVaultBatchMaxCount` in `payment_link_batch_limits.dart`:
    /// the largest group, from one note that splits into four change outputs,
    /// is signed by the vendored Vault from either pool. Orchard funding puts
    /// its spends and its outputs in separate bundles. One card more is
    /// refused by the group bound every signer shares, before any Vault check.
    #[tokio::test(flavor = "multi_thread")]
    async fn the_largest_vault_gift_card_group_fits_four_change_outputs_from_either_pool() {
        const MAX_CARDS: u32 = crate::wallet::sync::send::PAYMENT_LINK_BATCH_MAX_CARDS as u32;
        // 0.5 ZEC leaves change for four outputs of at least 0.1 ZEC.
        const NOTE: u64 = 50_000_000;
        for pool in [Funding::Orchard, Funding::Ironwood] {
            fund_cards_from_pool(pool, MAX_CARDS, &[NOTE], CARD_ZAT)
                .await
                .unwrap_or_else(|e| panic!("{MAX_CARDS} cards: {e}"));
        }
        let refused = propose_cards(Funding::Orchard, MAX_CARDS + 1, &[NOTE], CARD_ZAT)
            .err()
            .expect("one card over the maximum is refused");
        assert_eq!(refused.code, crate::api::sync::ApiWalletErrorCode::Other);
        assert_eq!(
            refused.message,
            format!("Gift Card batch must contain 2 to {MAX_CARDS} cards")
        );
    }

    /// A group within the card bound can still need more than Vault signs in
    /// one request; Vault's own limits refuse it while it is a draft.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_group_needing_more_notes_than_vault_signs_is_refused_as_a_draft() {
        use vizor_vault_core::spend::PROVISIONAL_MAX_REQUIRED_SIGNATURES as MAX_SIGNATURES;
        // Each note adds its value less its own action's fee, so two cards
        // of half what one more note than Vault signs for adds need every
        // one of those notes.
        const NOTE: u64 = 6_000;
        let notes = vec![NOTE; MAX_SIGNATURES + 8];
        let amount = (MAX_SIGNATURES as u64 + 1) * (NOTE - marginal_fee()) / 2;
        let refused = propose_cards(Funding::Ironwood, 2, &notes, amount)
            .err()
            .expect("more spends than one Vault request signs");
        assert_eq!(
            refused.code,
            crate::api::sync::ApiWalletErrorCode::PaymentLinkBatchVaultTooLarge,
            "{}",
            refused.message
        );
    }

    /// Notes of 0.01 ZEC, and the amount of each of `cards` payments that
    /// needs every one of them beside the fee.
    fn every_note(notes: usize, cards: u64) -> (Vec<u64>, u64) {
        const NOTE: u64 = 1_000_000;
        (vec![NOTE; notes], (notes as u64 * NOTE - NOTE / 2) / cards)
    }

    /// With the account FVK removed, 61 external Orchard notes fit both
    /// requests. For an ordinary send the next note hits the action limit.
    const MAX_ORCHARD_NOTES: usize = 61;

    #[tokio::test(flavor = "multi_thread")]
    async fn the_largest_orchard_send_fits_one_vault_request() {
        let (notes, amount) = every_note(MAX_ORCHARD_NOTES, 1);
        fund_cards_from_pool(Funding::Orchard, 1, &notes, amount)
            .await
            .unwrap();
    }

    /// The draft and the signer agree at the compact request limit.
    #[tokio::test(flavor = "multi_thread")]
    async fn an_orchard_send_within_vault_request_size_passes_as_a_draft() {
        let (notes, amount) = every_note(MAX_ORCHARD_NOTES, 1);
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let (uuid, _) = fund_note_values(path, Funding::Orchard, &notes);
        let proposal = crate::api::sync::propose_send(
            path.into(),
            "test".into(),
            uuid,
            "gift-card-vault".into(),
            card_address(0),
            amount,
            None,
            Some("shielded_only".into()),
        )
        .expect("the largest request fits");
        crate::wallet::sync::pczt::discard_proposal(proposal.proposal_id, "gift-card-vault")
            .unwrap();
    }

    /// The action limit must still apply before review even though
    /// removing the account viewing key made the request smaller.
    #[tokio::test(flavor = "multi_thread")]
    async fn an_orchard_send_past_the_action_limit_is_refused_as_a_draft() {
        let (notes, amount) = every_note(MAX_ORCHARD_NOTES + 1, 1);
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let (uuid, _) = fund_note_values(path, Funding::Orchard, &notes);
        let refused = crate::api::sync::propose_send(
            path.into(),
            "test".into(),
            uuid,
            "gift-card-vault".into(),
            card_address(0),
            amount,
            None,
            Some("shielded_only".into()),
        )
        .err()
        .expect("one more Orchard note exceeds the action limit");
        assert!(
            refused
                .message
                .starts_with("TX_LIMIT_EXCEEDED:actions_required=65:actions_max=64:")
                && refused.message.contains(":consolidatable=false "),
            "{}",
            refused.message
        );
    }

    /// Past the platform's own action limit too, Vault gets the smaller-amount
    /// advice: note consolidation has no Vault signing path to offer.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_send_past_the_platform_limit_offers_no_consolidation() {
        let max = crate::wallet::sync::tx_limits::TX_ACTIONS_COUNT_MAX_DESKTOP as usize;
        let (notes, amount) = every_note(max + 1, 1);
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let (uuid, _) = fund_note_values(path, Funding::Ironwood, &notes);
        let send = crate::api::sync::propose_send(
            path.into(),
            "test".into(),
            uuid.clone(),
            "gift-card-vault".into(),
            card_address(0),
            amount,
            None,
            Some("shielded_only".into()),
        )
        .err()
        .expect("more notes than one transaction spends");
        let most = crate::wallet::sync::send::estimate_send_max(
            path,
            WalletNetwork::Test,
            &uuid,
            &card_address(0),
            None,
        )
        .err()
        .expect("more notes than one transaction spends");
        for refused in [send.message, most.to_string()] {
            assert!(
                refused.starts_with("TX_LIMIT_EXCEEDED:")
                    && refused.contains(":consolidatable=false "),
                "{refused}"
            );
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn the_largest_orchard_funded_group_fits_and_one_more_note_is_refused_as_a_draft() {
        let (notes, amount) = every_note(MAX_ORCHARD_NOTES, 2);
        fund_cards_from_pool(Funding::Orchard, 2, &notes, amount)
            .await
            .unwrap();
        let (notes, amount) = every_note(MAX_ORCHARD_NOTES + 1, 2);
        let refused = propose_cards(Funding::Orchard, 2, &notes, amount)
            .err()
            .expect("one more Orchard note than one Vault request carries");
        assert_eq!(
            refused.code,
            crate::api::sync::ApiWalletErrorCode::PaymentLinkBatchVaultTooLarge,
            "{}",
            refused.message
        );
    }

    /// The fee of one more action at the funded tip.
    fn marginal_fee() -> u64 {
        crate::wallet::fees::marginal_fee(&WalletNetwork::Test, TIP.into())
    }

    /// Proposes `cards` Gift Cards of `amount` from a Vault account funded
    /// with `notes`.
    fn propose_cards(
        pool: Funding,
        cards: u32,
        notes: &[u64],
        amount: u64,
    ) -> Result<crate::api::sync::ProposalResult, crate::api::sync::ApiWalletError> {
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let (uuid, _) = fund_note_values(path, pool, notes);
        crate::api::sync::propose_payment_link_batch(
            path.into(),
            "test".into(),
            uuid,
            "gift-card-vault".into(),
            (0..cards).map(card_address).collect(),
            amount,
        )
    }

    #[test]
    fn vault_response_expires_when_the_next_block_would_be_too_late() {
        use zcash_client_backend::data_api::WalletWrite;
        let network = WalletNetwork::Test;
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let originals = [ORIGINAL.to_vec()];
        let expiry = super::super::expiry_height_from_io_finalized_pczt(ORIGINAL).unwrap();
        assert!(expiry > 1);
        let source = AccountExport::decode(include_bytes!(
            "../vault/fixtures/sapling-viewing-account/testnet-account.pb"
        ))
        .unwrap()
        .admit(network)
        .unwrap();
        keys::import_vault_account(path, network, "Synthetic", &source, 3_500_123).unwrap();
        let mut db = open_wallet_db_for_read(path, network).unwrap();
        db.update_chain_tip((expiry - 1).into()).unwrap();
        check_response_expiry(path, network, &originals).unwrap();
        db.update_chain_tip(expiry.into()).unwrap();
        assert_eq!(
            check_response_expiry(path, network, &originals).unwrap_err(),
            EXPIRED_RESPONSE
        );
    }

    #[test]
    fn request_owns_the_original_and_rechecks_its_reservation() {
        let network = WalletNetwork::Test;
        let source = AccountExport::decode(include_bytes!(
            "../vault/fixtures/sapling-viewing-account/testnet-account.pb"
        ))
        .unwrap()
        .admit(network)
        .unwrap();
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let (uuid, _) =
            keys::import_vault_account(path, network, "Synthetic", &source, 3_500_123).unwrap();
        let mut db = open_wallet_db_for_read(path, network).unwrap();
        let flow = "vault-send";
        let (id, owner) = super::super::reserve_proposal_inputs(
            &mut db,
            path,
            network,
            vec![],
            4_800_000.into(),
            flow,
        )
        .unwrap();
        let original = proposal_locks::bind_pczt(pczt::Pczt::parse(ORIGINAL).unwrap(), owner)
            .serialize()
            .unwrap();
        let source = identity(path, network, &uuid).unwrap();
        let plan =
            OrdinaryRoundPlan::new(&source, &[&original], VaultRequestQrProfile::Mobile).unwrap();
        let mut payment = Ordinary {
            path: path.to_string(),
            network,
            uuid,
            id,
            flow: flow.into(),
            originals: Zeroizing::new(vec![original]),
            plan,
            deposit: None,
        };
        let first = payment.request().unwrap();
        assert!(payment.accept(RESPONSE).is_err());
        assert_eq!(payment.request().unwrap(), first);
        assert!(payment
            .plan
            .prove_payment(&source, &views(&payment.originals), None, None)
            .is_err());
        let response = crate::wallet::vault::sign_host_request(&first);
        payment.accept(&response).unwrap();
        assert!(payment.accept(&response).is_err());
        let (members, _) = payment
            .plan
            .revalidate_accepted_with_sapling_keys(&source, &views(&payment.originals))
            .unwrap();
        assert_eq!(members.len(), 1);
        assert_ne!(members[0].pczt(), payment.originals[0].as_slice());
        payment.flow = "other".into();
        assert!(payment.request().is_err());
        payment.flow = flow.into();
        payment.cancel().unwrap();
        assert!(payment.request().is_err());
        assert!(payment.accept(RESPONSE).is_err());
    }

    mod migration;
    mod sapling_padding;
    mod shield;
    mod support_matrix;
}
