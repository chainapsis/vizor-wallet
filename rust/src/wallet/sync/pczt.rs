//! Hardware-wallet PCZT pipeline.
//!
//! Software sends are handled by `sync/send.rs`. This module owns the
//! PCZT pipeline used by Keystone signing. A proposal is IO-finalized and
//! proved locally. Normal sends carry a batch-redacted signer view to Keystone
//! and receive only compact Orchard/Ironwood signatures in return.
//!
//! ```text
//!   1. create_pczt_from_proposal                      → base PCZT (phone)
//!      (IO-finalized, no proofs, no signatures)
//!         │
//!         ├── 2a. add_proofs_to_pczt(base, params?)   → pcztWithProofs   (phone, CPU)
//!         │       (Orchard or Ironwood proof; Sapling output proofs if
//!         │        the proposal has a non-empty Sapling bundle)
//!         │
//!         └── 2b. prepare_pczt_for_keystone_batch(base) → compact signer PCZT
//!                 → zcash-sign-batch QR
//!                 → device signs Orchard/Ironwood spend_auth_sig
//!                 → zcash-batch-sig-result QR           → signatures only
//!                                                             │
//!   3. store_and_broadcast_pczts_with_compact_signatures_for_proposal(
//!        [pcztWithProofs...], [signatures...],                   │
//!      )                                               → validate/finalize all
//!                                                        + ordered broadcast
//!                                                        + atomic prefix store ◄┘
//! ```
//!
//! The batch response cannot carry transparent-input or Sapling spend
//! signatures. TEX and transparent shielding therefore retain the full-PCZT
//! compatibility path until the batch protocol can represent those signatures.
//!
//! ## Critical invariants (each of these was a real regression at some point)
//!
//! 1. **Send validates every returned PCZT before touching the DB or network.**
//!    For TEX, round 2 must contain exactly one transparent input spending the
//!    extracted round-1 txid. Swaps, duplicates, modified effects, and missing
//!    shielded or transparent signatures are rejected before persistence.
//!
//! 2. **Authority is checked before broadcast; broadcast precedes persistence.**
//!    Transparent input authorization holds a SQLite writer reservation until
//!    each request has been handed to the transport, so recovery cannot revoke
//!    it between check and send. A rejected transaction is kept like an
//!    ambiguous one, because nodes re-queue rejected transactions. A rejection
//!    without an expiry height stays out of the wallet DB. Storage is atomic
//!    for the attempted prefix and, if TEX funding is ambiguous, its signed
//!    payment. Sync retries the pair in dependency order.
//!
//! 3. **Sapling params must be passed to BOTH `add_proofs_to_pczt`
//!    AND the final store/broadcast call whenever the PCZT contains a
//!    Sapling bundle.** `add_proofs_to_pczt` uses `LocalTxProver` to
//!    build Sapling output proofs; finalization
//!    uses `LocalTxProver::verifying_keys()` to validate the
//!    extracted transaction and to let
//!    `extract_and_store_transaction_from_pczt` store it. If the
//!    caller supplied params to `add_proofs_to_pczt` but passed
//!    `None` here, extraction bails with `SaplingRequired` and the
//!    user sees a cryptic error after already downloading 50MB of
//!    params and approving on the device. The Dart call site in
//!    `send_screen.dart` threads
//!    `proposal.needsSaplingParams ? spendPath : null` into both.
//!
//! 4. **`PROPOSAL_STORE` is consume-on-entry for both execute paths,
//!    while its wallet-input lock remains releasable until the flow
//!    finishes.** `create_pczt_from_proposal` removes the replayable
//!    proposal at the top. A second call with the same `proposal_id`
//!    returns "Proposal not found (expired or already consumed)".
//!    `discard_proposal` is idempotent and releases the retained
//!    owner-scoped input lock after hardware cancel or pre-store failure.
//!    Successful post-broadcast storage finishes proposal bookkeeping because
//!    the persisted transactions now own recovery.

use std::convert::Infallible;

use transparent::address::TransparentAddress;
use transparent::bundle::{OutPoint, TxOut};
use transparent::keys::TransparentKeyScope;
use zcash_address::{ToAddress, ZcashAddress};
use zcash_client_backend::data_api::{Account, OutputLockStore, WalletRead};
use zcash_client_backend::proposal::{Proposal, Step, StepOutputIndex};
use zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient;
use zcash_client_backend::wallet::WalletTransparentOutput;
use zcash_primitives::transaction::{
    builder::{cached_orchard_proving_key, BundlePadding},
    Transaction, TxId,
};
use zcash_proofs::prover::LocalTxProver;
use zcash_protocol::consensus::{NetworkConstants, Parameters};

use crate::wallet::db::with_wallet_db_write_lock;
use crate::wallet::failure::{FailureCode, WalletFailure};
use crate::wallet::network::WalletNetwork;
use crate::wallet::sync_engine::{PendingUpgrade, TipRequestScope};

use super::broadcast_notice::{self, BroadcastNotice};
use super::hardware_authority::DispatchRefusal;
use super::{
    consume_stored_proposal, discard_stored_proposal, finish_stored_proposal, open_wallet_db,
    retain_stored_proposal_lock_until_expiry, stored_proposal_lock, StoredOvkPolicy,
    StoredProposal,
};

/// PCZT creation always uses the sender's OVK, so a proposal that requires
/// `Discard` must not reach it. Releases the consumed proposal's input lock.
fn reject_discard_ovk_proposal(stored: &StoredProposal) -> Result<(), String> {
    if stored.ovk_policy != StoredOvkPolicy::Discard {
        return Ok(());
    }
    let error = "Gift Card claim proposals cannot be signed as a PCZT".to_string();
    match finish_stored_proposal(stored.proposal_id, &stored.send_flow_id, true) {
        Ok(()) => Err(error),
        Err(cleanup_error) => Err(format!(
            "{error}; additionally failed to release proposal inputs: {cleanup_error}"
        )),
    }
}

pub struct TexPcztPair {
    pub pczts: Vec<Vec<u8>>,
    pub signer_pczts: Vec<Vec<u8>>,
}

#[derive(Debug)]
pub struct KeystoneBatchPczt {
    pub redacted_pczt: Vec<u8>,
    pub expected_signature_count: u32,
}

pub struct StoreAndBroadcastPcztsResult {
    pub txids: String,
    pub status: String,
    pub broadcasted_count: u32,
    pub total_count: u32,
    /// [`broadcast_notice::english`] of [`Self::notices`].
    pub message: Option<String>,
    pub notices: Vec<BroadcastNotice>,
}

impl StoreAndBroadcastPcztsResult {
    pub(crate) const PENDING_BROADCAST: &'static str = "pending_broadcast";
    const BROADCASTED: &'static str = "broadcasted";
    const BROADCAST_UNKNOWN: &'static str = "broadcast_unknown";
    const PARTIAL_BROADCAST: &'static str = "partial_broadcast";
    const BROADCASTED_STORAGE_FAILED: &'static str = "broadcasted_storage_failed";
    const EXPIRED: &'static str = "expired";
}

#[derive(Debug)]
enum AtomicPcztStoreError {
    Sqlite(rusqlite::Error),
    Store(String),
}

impl From<rusqlite::Error> for AtomicPcztStoreError {
    fn from(error: rusqlite::Error) -> Self {
        Self::Sqlite(error)
    }
}

impl std::fmt::Display for AtomicPcztStoreError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Sqlite(error) => write!(formatter, "{error}"),
            Self::Store(error) => formatter.write_str(error),
        }
    }
}

fn singleton_proposal(
    source: &Proposal<super::send::WalletFeeRule, zcash_client_sqlite::ReceivedNoteId>,
    step: Step<zcash_client_sqlite::ReceivedNoteId>,
) -> Result<Proposal<super::send::WalletFeeRule, zcash_client_sqlite::ReceivedNoteId>, String> {
    Proposal::multi_step(
        source.fee_rule().clone(),
        source.min_target_height(),
        source.confirmations_policy(),
        nonempty::NonEmpty::singleton(step),
    )
    .map(|proposal| proposal.with_proposed_version(source.proposed_version()))
    .map_err(|e| format!("Build TEX PCZT step proposal: {e}"))
}

fn tex_ephemeral_output_index<F>(
    outputs: &[TxOut],
    expected_value: zcash_protocol::value::Zatoshis,
    mut address_scope: F,
) -> Result<usize, String>
where
    F: FnMut(&TransparentAddress) -> Result<Option<TransparentKeyScope>, String>,
{
    let mut matches = Vec::new();
    for (index, output) in outputs.iter().enumerate() {
        if output.value() != expected_value {
            continue;
        }
        let Some(address) = output.recipient_address() else {
            continue;
        };
        if address_scope(&address)? == Some(TransparentKeyScope::EPHEMERAL) {
            matches.push(index);
        }
    }
    if matches.len() != 1 {
        return Err("TEX ephemeral output is not uniquely identifiable".to_string());
    }
    Ok(matches[0])
}

fn transparent_output_user_address(
    network: WalletNetwork,
    output: &pczt::transparent::Output,
) -> Result<String, String> {
    let script = zcash_script::script::PubKey::parse(&zcash_script::script::Code(
        output.script_pubkey().clone(),
    ))
    .map_err(|_| "TEX PCZT has an invalid transparent output script")?;
    let address = TransparentAddress::from_script_pubkey(&script)
        .ok_or("TEX PCZT has an unsupported transparent output script")?;
    Ok(match address {
        TransparentAddress::PublicKeyHash(hash) => {
            ZcashAddress::from_transparent_p2pkh(network.network_type(), hash).encode()
        }
        TransparentAddress::ScriptHash(hash) => {
            ZcashAddress::from_transparent_p2sh(network.network_type(), hash).encode()
        }
    })
}

/// Produces the signer-only view accepted by Keystone's transparent-output
/// checker. ZIP 320 stores an ephemeral output without `user_address`, while a
/// TEX payment stores its `tex1...` address. Keystone instead requires every
/// transparent output to carry the matching legacy t-address. The first round
/// also needs its BIP 44 metadata so the device displays the ephemeral output
/// as wallet-owned change rather than as a payment.
pub(super) fn prepare_tex_pczt_for_keystone(
    pczt_bytes: &[u8],
    network: WalletNetwork,
    owned_output_derivation: Option<(usize, [u8; 33], transparent::pczt::Bip32Derivation)>,
) -> Result<Vec<u8>, String> {
    use pczt::roles::updater::Updater;

    crate::wallet::keystone::ensure_supported_pczt(pczt_bytes)?;
    let pczt = pczt::Pczt::parse(pczt_bytes).map_err(|e| format!("Parse TEX PCZT: {e:?}"))?;
    let output_addresses = pczt
        .transparent()
        .outputs()
        .iter()
        .map(|output| transparent_output_user_address(network, output))
        .collect::<Result<Vec<_>, _>>()?;
    if owned_output_derivation
        .as_ref()
        .is_some_and(|(index, _, _)| *index >= output_addresses.len())
    {
        return Err("TEX ephemeral signer metadata references a missing output".to_string());
    }

    let mut owned_output_derivation = owned_output_derivation;
    let pczt = Updater::new(pczt)
        .update_transparent_with(|mut updater| {
            for (index, user_address) in output_addresses.into_iter().enumerate() {
                let derivation = match owned_output_derivation.as_ref() {
                    Some((owned_index, _, _)) if *owned_index == index => {
                        owned_output_derivation.take()
                    }
                    _ => None,
                };
                updater.update_output_with(index, |mut output| {
                    output.set_user_address(user_address);
                    if let Some((_, pubkey, derivation)) = derivation {
                        output.set_bip32_derivation(pubkey, derivation);
                    }
                    Ok(())
                })?;
            }
            Ok(())
        })
        .map_err(|e| format!("Prepare TEX PCZT for Keystone: {e:?}"))?
        .finish();

    serialize_signer_view(apply_signer_redaction(pczt, false))
}

/// A height no later than the one `tx` was built for, from the transaction
/// alone: its expiry less the longest expiry window. A hardware transaction
/// expires that window after its target height, or sooner at the end of its
/// consensus branch, so this never exceeds the target. `None` without an
/// expiry height.
fn earliest_inclusion_bound(
    network: &WalletNetwork,
    tx: &Transaction,
) -> Option<zcash_protocol::consensus::BlockHeight> {
    use zcash_primitives::transaction::builder::default_tx_expiry_delta;
    use zcash_protocol::consensus::BlockHeight;

    let expiry = u32::from(tx.expiry_height());
    if expiry == 0 {
        return None;
    }
    // The window can differ on either side of an upgrade: take the longer.
    let at_expiry = default_tx_expiry_delta(network, BlockHeight::from_u32(expiry));
    let before = default_tx_expiry_delta(
        network,
        BlockHeight::from_u32(expiry.saturating_sub(at_expiry)),
    );
    Some(BlockHeight::from_u32(
        expiry.saturating_sub(at_expiry.max(before)).max(1),
    ))
}

/// Records that this wallet built `tx`, after chain-style storage that does
/// not. A transaction without an expiry height gets no record.
pub(crate) fn record_creation_of_fallback_round<DbT>(
    db: &mut DbT,
    network: &WalletNetwork,
    tx: &Transaction,
) -> Result<(), DbT::Error>
where
    DbT: zcash_client_backend::data_api::status::TransactionStatusWrite,
{
    match earliest_inclusion_bound(network, tx) {
        Some(earliest) => db.record_transaction_created(tx.txid(), earliest),
        None => Ok(()),
    }
}

pub(crate) struct ExtractedPcztTransaction {
    pub txid: TxId,
    pub raw_tx: Vec<u8>,
    pub tx: Transaction,
}

/// Computes the transaction ID committed to by an IO-finalized v5 or v6 PCZT.
///
/// ZIP 244 transaction IDs commit only to transaction effects, so proofs and
/// authorization data do not need to be present. Rejecting modifiable PCZTs is
/// important here: the returned ID is only stable once every input and output
/// set has been finalized.
pub(crate) fn txid_from_io_finalized_pczt(pczt_bytes: &[u8]) -> Result<TxId, String> {
    use zcash_primitives::transaction::txid::{to_txid, TxIdDigester};

    let pczt = parse_payment_pczt(pczt_bytes)?;
    if pczt.global().inputs_modifiable()
        || pczt.global().outputs_modifiable()
        || pczt.global().shielded_modifiable()
    {
        return Err("PCZT IO is not finalized".to_string());
    }

    let effects = pczt
        .into_effects()
        .map_err(|e| format!("Extract PCZT effects: {e:?}"))?;
    let txid_parts = effects.digest(TxIdDigester);
    Ok(to_txid(
        effects.version(),
        effects.transaction_branch(),
        &txid_parts,
    ))
}

/// Restore the wire ID when processing wallet requests locally. This can only
/// decode effects. The account gate controls creation and the live server must
/// still confirm the exact ID before submission.
pub(crate) fn parse_payment_pczt(bytes: &[u8]) -> Result<pczt::Pczt, String> {
    let pczt = pczt::Pczt::parse(bytes).map_err(|e| format!("Parse PCZT: {e:?}"))?;
    let raw = *pczt.global().consensus_branch_id();
    if let Some(branch) = zcash_primitives::transaction::TransactionBranch::compatible_nu8(raw) {
        pczt.with_expected_branch(branch)
            .ok_or_else(|| "Payment branch mismatch".to_string())
    } else {
        Ok(pczt)
    }
}

/// Returns the expiry height committed to by an IO-finalized PCZT.
pub(crate) fn expiry_height_from_io_finalized_pczt(pczt_bytes: &[u8]) -> Result<u32, String> {
    let pczt = parse_payment_pczt(pczt_bytes)?;
    if pczt.global().inputs_modifiable()
        || pczt.global().outputs_modifiable()
        || pczt.global().shielded_modifiable()
    {
        return Err("PCZT IO is not finalized".to_string());
    }

    let effects = pczt
        .into_effects()
        .map_err(|e| format!("Extract PCZT effects: {e:?}"))?;
    Ok(u32::from(effects.expiry_height()))
}

pub(super) fn ironwood_orchard_proving_key() -> &'static orchard::circuit::ProvingKey {
    cached_orchard_proving_key(ironwood_orchard_circuit_version())
        .expect("the current Orchard circuit supports proving")
}

/// Starts process-lifetime post-NU6.3 Orchard proving-key warm-up.
///
/// Returns immediately. A proof requested before warm-up completes blocks on
/// the transaction builder's shared cache, so this is a latency optimization
/// rather than a correctness requirement.
///
/// This also arms the key's prepared commitment tables once it exists (see
/// [`start_ironwood_prepared_commitment_warmup`]).
pub fn start_orchard_proving_key_warmup() {
    zcash_client_backend::start_orchard_proving_key_warmup(ironwood_orchard_circuit_version());
    start_ironwood_prepared_commitment_warmup();
}

/// Arms the Ironwood proving key's prepared commitment tables once warm-up
/// has produced the key.
///
/// `ProvingKey::prepare_proving` builds the fixed-base tables that the
/// prover's polynomial commitments evaluate through. Key generation does not
/// build them, so without this every send takes the unprepared path.
///
/// Runs on its own thread: reaching the key means blocking on the builder's
/// shared cache until warm-up finishes, while the FRB entry point must stay
/// non-blocking. Starts at most once per process, and a failed spawn leaves
/// the flag clear so a later send retries — losing preparation costs latency,
/// never correctness.
///
/// halo2 routes through the tables only on pools of at most eight effective
/// threads (ten for Orchard's `k = 11` SRS on AArch64 macOS), falling back to
/// the planned multiexp past that. So this pays off on phones and is neutral
/// on wide desktop pools, where the tables are retained but unread.
///
/// Only the Ironwood key is armed; `FixedPostNu6_2` is the legacy branch and
/// does not justify a second set of tables.
fn start_ironwood_prepared_commitment_warmup() {
    use std::sync::atomic::AtomicBool;

    static STARTED: AtomicBool = AtomicBool::new(false);

    start_ironwood_prepared_commitment_warmup_with(&STARTED, |task| {
        std::thread::Builder::new()
            .name("orchard-prepared-commitment-warmup".to_string())
            .spawn(task)
            .map(|_| ())
    });
}

fn start_ironwood_prepared_commitment_warmup_with(
    started: &std::sync::atomic::AtomicBool,
    spawn: impl FnOnce(fn()) -> std::io::Result<()>,
) {
    use std::sync::atomic::Ordering;

    if started
        .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
        .is_err()
    {
        return;
    }

    if let Err(error) = spawn(prepare_ironwood_commitments) {
        started.store(false, Ordering::Release);
        log::warn!("orchard: could not start prepared commitment warm-up: {error}");
    }
}

fn prepare_ironwood_commitments() {
    // Blocks until key warm-up has populated the shared cache.
    let armed = ironwood_orchard_proving_key().prepare_proving();
    log::info!("orchard: prepared commitment tables armed={armed}");
}

/// The Orchard circuit version implied by a PCZT's `consensus_branch_id`.
///
/// Per ZIP 229 the Orchard bundle format — and therefore the circuit its
/// proofs are built and verified with — is keyed on the consensus branch, NOT
/// the transaction version (the pczt crate's `orchard_bundle_format` applies
/// the same branch-keyed mapping when parsing the bundle). In particular a
/// post-NU6.3 legacy-V5 transaction still carries an `orchard_v3`-format
/// bundle, so it needs the post-NU6.3 keys; branches at or before NU6.2 use
/// the fixed post-NU6.2 circuit for verification. Common v3 rejects proving
/// with historical circuits; a request to add such a proof returns an error.
fn orchard_circuit_version_for_consensus_branch(
    consensus_branch_id: u32,
) -> orchard::circuit::OrchardCircuitVersion {
    use zcash_protocol::consensus::{BranchId, OrchardProtocolRevision};

    // NU7 keeps Orchard protocol V3, so it shares the post-NU6.3 circuit.
    if BranchId::try_from(consensus_branch_id)
        .unwrap_or(BranchId::Nu8)
        .orchard_protocol_revision()
        == Some(OrchardProtocolRevision::V3)
    {
        return ironwood_orchard_circuit_version();
    }
    orchard::circuit::OrchardCircuitVersion::FixedPostNu6_2
}

/// Selects the cached Orchard proving key for the circuit implied by a PCZT's
/// consensus branch (see [`orchard_circuit_version_for_consensus_branch`]).
fn orchard_proving_key_for_consensus_branch(
    consensus_branch_id: u32,
) -> Result<&'static orchard::circuit::ProvingKey, String> {
    cached_orchard_proving_key(orchard_circuit_version_for_consensus_branch(
        consensus_branch_id,
    ))
    .map_err(|e| format!("Orchard proving circuit is unsupported: {e:?}"))
}

/// Builds the Orchard verifying key for the circuit implied by a PCZT's
/// consensus branch (see [`orchard_circuit_version_for_consensus_branch`]).
pub(super) fn orchard_verifying_key_for_consensus_branch(
    consensus_branch_id: u32,
) -> orchard::circuit::VerifyingKey {
    orchard::circuit::VerifyingKey::build(orchard_circuit_version_for_consensus_branch(
        consensus_branch_id,
    ))
}

fn ironwood_orchard_circuit_version() -> orchard::circuit::OrchardCircuitVersion {
    orchard::circuit::OrchardCircuitVersion::PostNu6_3
}

/// Create a PCZT from a stored proposal (for hardware wallet signing).
///
/// This is the hardware-wallet analogue of `execute_proposal`, and
/// mirrors its lifecycle: the proposal is **removed** from the store
/// on entry, so any subsequent failure (PCZT creation error,
/// hardware signing cancel, broadcast rejection) can't leave a
/// replayable proposal ID behind. If the caller aborts the send flow
/// before reaching this function (e.g. the confirmation dialog is
/// cancelled), Dart is expected to call [`discard_proposal`]
/// explicitly to release the stored proposal. After this function succeeds,
/// the caller must also discard when the hardware flow ends so the retained
/// owner-scoped wallet lock is released.
pub async fn create_pczt_from_proposal(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    proposal_id: u64,
    send_flow_id: &str,
) -> Result<Vec<u8>, WalletFailure> {
    use zcash_client_backend::data_api::wallet::create_pczt_from_proposal_on_branch as zcb_create_pczt;
    use zcash_client_backend::wallet::OvkPolicy;

    // Consume the proposal up-front (matches execute_proposal), so
    // that any later failure path leaves the PROPOSAL_STORE clean.
    let stored = consume_stored_proposal(
        proposal_id,
        send_flow_id,
        "Proposal not found (expired or already consumed)",
    )?;
    reject_discard_ovk_proposal(&stored)?;

    let proposal_lock = match stored_proposal_lock(stored.proposal_id, &stored.send_flow_id) {
        Ok(lock) => lock,
        Err(error) => {
            return match finish_stored_proposal(stored.proposal_id, &stored.send_flow_id, true) {
                Ok(()) => Err(error.into()),
                Err(cleanup_error) => Err(format!(
                    "{error}; additionally failed to release proposal inputs: {cleanup_error}"
                )
                .into()),
            };
        }
    };
    if proposal_lock.db_path != db_path || proposal_lock.network != network {
        let error = "Proposal belongs to a different wallet database or network".to_string();
        return match finish_stored_proposal(stored.proposal_id, &stored.send_flow_id, true) {
            Ok(()) => Err(error.into()),
            Err(cleanup_error) => Err(format!(
                "{error}; additionally failed to release proposal inputs: {cleanup_error}"
            )
            .into()),
        };
    }
    let live_send =
        match super::send::live_send_context(lightwalletd_url, network, &stored.proposal).await {
            Ok(live_send) => live_send,
            Err(error) => {
                return match finish_stored_proposal(stored.proposal_id, &stored.send_flow_id, true)
                {
                    Ok(()) => Err(error),
                    Err(cleanup_error) => Err(WalletFailure {
                        message: format!(
                        "{error}; additionally failed to release proposal inputs: {cleanup_error}"
                    ),
                        ..error
                    }),
                };
            }
        };
    let runtime_network = live_send.network;
    let live_expiry_height = live_send.expiry_height;

    let result = with_wallet_db_write_lock("pczt.create_pczt_from_proposal", || {
        // The live-tip request above yields to Dart. A concurrent cancel may
        // have released this proposal while it was in flight, so re-check the
        // process-local capability after acquiring the wallet write lock and
        // before recreating any DB lock.
        let current_lock = stored_proposal_lock(stored.proposal_id, &stored.send_flow_id)?;
        if current_lock.owner != proposal_lock.owner
            || current_lock.db_path != proposal_lock.db_path
            || current_lock.network != proposal_lock.network
        {
            return Err(
                "Hardware proposal input lock changed while refreshing chain tip".to_string(),
            );
        }
        let mut db = open_wallet_db(db_path, network)?;
        let limits = super::tx_limits::tx_limits_for_account(&db, stored.account_id)?;
        let _step_byte_estimates =
            super::tx_limits::validate_proposal_limits(&stored.proposal, network, limits)?;
        super::send::check_hardware_branch(&db, stored.account_id, live_send.payment)?;
        db.lock_outputs(
            &super::send::proposal_input_refs(&stored.proposal),
            current_lock.owner,
            live_expiry_height,
        )
        .map_err(|e| format!("Revalidate hardware proposal input locks: {e:?}"))?;
        super::proposal_locks::update_expiry(db_path, current_lock.owner, live_expiry_height)?;
        // The transaction version rides on the proposal; expiry is pinned to
        // the live chain tip obtained immediately before this DB operation.
        let proposal_for_pczt = stored
            .proposal
            .clone()
            .with_proposed_version(stored.proposed_tx_version);
        let pczt = zcb_create_pczt::<_, _, Infallible, _, Infallible, _>(
            &mut db,
            &runtime_network,
            live_send.payment,
            stored.account_id,
            OvkPolicy::Sender,
            &proposal_for_pczt,
            Some(live_expiry_height),
            BundlePadding::DEFAULT,
        )
        .map_err(|e| format!("Create PCZT failed: {e}"))?;
        let pczt_bytes = super::proposal_locks::bind_pczt(pczt, current_lock.owner)
            .serialize()
            .map_err(|e| format!("Serialize PCZT: {e:?}"))?;

        // Approval waits belong to this process. Only a durable checkpoint or
        // the pre-broadcast boundary promotes the reservation to restart-safe.
        Ok(pczt_bytes)
    });

    match result {
        Ok(pczt_bytes) => Ok(pczt_bytes),
        Err(error) => {
            match finish_stored_proposal(stored.proposal_id, &stored.send_flow_id, true) {
                Ok(()) => Err(error.into()),
                Err(cleanup_error) => Err(format!(
                    "{error}; additionally failed to release proposal inputs: {cleanup_error}"
                )
                .into()),
            }
        }
    }
}

/// Creates the two dependent ZIP-320 PCZTs used by Keystone's non-batch
/// signer. The first PCZT fixes the ephemeral output and therefore its txid;
/// the second replaces the proposal's prior-step reference with that exact
/// outpoint while retaining the wallet's ephemeral BIP32 metadata.
pub async fn create_tex_pczts_from_proposal(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    proposal_id: u64,
    send_flow_id: &str,
) -> Result<TexPcztPair, String> {
    use zcash_client_backend::data_api::wallet::create_pczt_from_proposal_on_branch as zcb_create_pczt;
    use zcash_client_backend::wallet::OvkPolicy;

    let stored = consume_stored_proposal(
        proposal_id,
        send_flow_id,
        "Proposal not found (expired or already consumed)",
    )?;
    reject_discard_ovk_proposal(&stored)?;
    if stored.proposal.steps().len() != 2 {
        let _ = finish_stored_proposal(stored.proposal_id, &stored.send_flow_id, true);
        return Err("Keystone TEX signing requires exactly two proposal steps".to_string());
    }
    let proposal_lock = match stored_proposal_lock(stored.proposal_id, &stored.send_flow_id) {
        Ok(lock) => lock,
        Err(error) => {
            let _ = finish_stored_proposal(stored.proposal_id, &stored.send_flow_id, true);
            return Err(error);
        }
    };
    if proposal_lock.db_path != db_path || proposal_lock.network != network {
        let _ = finish_stored_proposal(stored.proposal_id, &stored.send_flow_id, true);
        return Err("Proposal belongs to a different wallet database or network".to_string());
    }
    let live_send =
        match super::send::live_send_context(lightwalletd_url, network, &stored.proposal).await {
            Ok(live_send) => live_send,
            Err(error) => {
                let _ = finish_stored_proposal(stored.proposal_id, &stored.send_flow_id, true);
                return Err(error.into());
            }
        };
    let runtime_network = live_send.network;
    let live_expiry_height = live_send.expiry_height;

    let result = with_wallet_db_write_lock("pczt.create_tex_pczts_from_proposal", || {
        let current_lock = stored_proposal_lock(stored.proposal_id, &stored.send_flow_id)?;
        if current_lock.owner != proposal_lock.owner
            || current_lock.db_path != proposal_lock.db_path
            || current_lock.network != proposal_lock.network
        {
            return Err(
                "Hardware proposal input lock changed while refreshing chain tip".to_string(),
            );
        }
        let mut db = open_wallet_db(db_path, network)?;
        let limits = super::tx_limits::tx_limits_for_account(&db, stored.account_id)?;
        let _step_byte_estimates =
            super::tx_limits::validate_proposal_limits(&stored.proposal, network, limits)?;
        super::send::check_hardware_branch(&db, stored.account_id, live_send.payment)?;
        db.lock_outputs(
            &super::send::proposal_input_refs(&stored.proposal),
            current_lock.owner,
            live_expiry_height,
        )
        .map_err(|e| format!("Revalidate hardware proposal input locks: {e:?}"))?;
        super::proposal_locks::update_expiry(db_path, current_lock.owner, live_expiry_height)?;

        let first_step = stored.proposal.steps().first().clone();
        let first_proposal = singleton_proposal(&stored.proposal, first_step.clone())?;
        // Without this snapshot a cancel could not return the address, so stop
        // before the backend reserves one.
        let reserved_before = super::proposal_locks::reserved_ephemeral_addresses(db_path)?;
        let first_pczt = zcb_create_pczt::<_, _, Infallible, _, Infallible, _>(
            &mut db,
            &runtime_network,
            live_send.payment,
            stored.account_id,
            OvkPolicy::Sender,
            &first_proposal,
            Some(live_expiry_height),
            BundlePadding::DEFAULT,
        );
        // The backend reserves the ephemeral address even when this step fails.
        // Best effort: failing here would not release it either, and an
        // unrecorded address only stays reserved after a cancel.
        if let Err(error) = super::proposal_locks::record_ephemeral_reservations(
            db_path,
            current_lock.owner,
            &reserved_before,
        ) {
            log::warn!("TEX ephemeral reservation was not recorded: {error}");
        }
        let first_pczt = first_pczt.map_err(|e| format!("Create TEX PCZT step 1 failed: {e}"))?;

        let second_source = stored.proposal.steps().last();
        if second_source.prior_step_inputs().len() != 1 {
            return Err("TEX proposal step 2 must spend exactly one prior output".to_string());
        }
        let prior = second_source.prior_step_inputs()[0];
        if prior.step_index() != 0 {
            return Err("TEX proposal step 2 references the wrong prior step".to_string());
        }
        let expected_value = match prior.output_index() {
            StepOutputIndex::Change(index) => first_step
                .balance()
                .proposed_change()
                .get(index)
                .filter(|change| change.is_ephemeral())
                .map(|change| change.value())
                .ok_or("TEX proposal does not reference ephemeral change")?,
            StepOutputIndex::Payment(_) => {
                return Err("TEX proposal must reference ephemeral change".to_string())
            }
        };
        let first_effects = first_pczt
            .clone()
            .into_effects()
            .map_err(|e| format!("Extract TEX PCZT step 1 effects: {e:?}"))?;
        let outputs = &first_effects
            .transparent_bundle()
            .ok_or("TEX PCZT step 1 has no transparent output")?
            .vout;
        let output_index = tex_ephemeral_output_index(outputs, expected_value, |address| {
            db.get_transparent_address_metadata(stored.account_id, address)
                .map(|metadata| metadata.and_then(|metadata| metadata.source().scope()))
                .map_err(|e| format!("Read TEX ephemeral address metadata: {e}"))
        })?;
        let txout = outputs
            .get(output_index)
            .ok_or("TEX ephemeral output index is missing from transaction effects")?;
        let ephemeral_address = txout
            .recipient_address()
            .ok_or("TEX ephemeral output has an unsupported script")?;
        let address_metadata = db
            .get_transparent_address_metadata(stored.account_id, &ephemeral_address)
            .map_err(|e| format!("Read TEX ephemeral address metadata: {e}"))?
            .ok_or("TEX ephemeral address metadata is missing")?;
        let scope = address_metadata
            .source()
            .scope()
            .filter(|scope| *scope == TransparentKeyScope::EPHEMERAL)
            .ok_or("TEX output is not derived from the ephemeral scope")?;
        let address_index = address_metadata
            .source()
            .address_index()
            .ok_or("TEX ephemeral output address index is missing")?;
        let account = db
            .get_account(stored.account_id)
            .map_err(|e| format!("Read TEX account: {e}"))?
            .ok_or("TEX account is missing")?;
        let account_derivation = account
            .source()
            .key_derivation()
            .ok_or("TEX hardware account derivation metadata is missing")?;
        let transparent_fvk = account
            .ufvk()
            .and_then(|ufvk| ufvk.transparent())
            .ok_or("TEX hardware account has no transparent viewing key")?;
        let ephemeral_pubkey = transparent_fvk
            .derive_address_pubkey(scope, address_index)
            .map_err(|e| format!("Derive TEX ephemeral public key: {e}"))?
            .serialize();
        let hardened = 1 << 31;
        let ephemeral_derivation = transparent::pczt::Bip32Derivation::parse(
            account_derivation.seed_fingerprint().to_bytes(),
            vec![
                44 | hardened,
                network.network_type().coin_type() | hardened,
                u32::from(account_derivation.account_index()) | hardened,
                2,
                address_index.index(),
            ],
        )
        .map_err(|e| format!("Build TEX ephemeral BIP 44 derivation: {e:?}"))?;
        let first_bytes = super::proposal_locks::bind_pczt(first_pczt, current_lock.owner)
            .serialize()
            .map_err(|e| format!("Serialize TEX PCZT step 1: {e:?}"))?;
        let first_signer_bytes = prepare_tex_pczt_for_keystone(
            &first_bytes,
            network,
            Some((output_index, ephemeral_pubkey, ephemeral_derivation)),
        )?;
        let first_txid = txid_from_io_finalized_pczt(&first_bytes)?;
        let explicit_input = WalletTransparentOutput::from_parts(
            OutPoint::new(*first_txid.as_ref(), output_index as u32),
            txout.clone(),
            None,
            Some(()),
            Some(TransparentKeyScope::EPHEMERAL),
            None,
        )
        .ok_or("TEX ephemeral output has an unsupported script")?;
        let second_step = Step::from_parts(
            &[],
            second_source.transaction_request().clone(),
            second_source.payment_pools().clone(),
            vec![explicit_input],
            second_source.shielded_inputs().cloned(),
            second_source.anchor_height(),
            vec![],
            second_source.balance().clone(),
            second_source.is_shielding(),
            network.is_nu_active(
                zcash_protocol::consensus::NetworkUpgrade::Nu6_3,
                zcash_protocol::consensus::BlockHeight::from(stored.proposal.min_target_height()),
            ),
        )
        .map_err(|e| format!("Build TEX PCZT step 2: {e}"))?;
        let second_proposal = singleton_proposal(&stored.proposal, second_step)?;
        let second_pczt = zcb_create_pczt::<_, _, Infallible, _, Infallible, _>(
            &mut db,
            &runtime_network,
            live_send.payment,
            stored.account_id,
            OvkPolicy::Sender,
            &second_proposal,
            Some(live_expiry_height),
            BundlePadding::DEFAULT,
        )
        .map_err(|e| format!("Create TEX PCZT step 2 failed: {e}"))?;
        let second_inputs = second_pczt.transparent().inputs();
        if second_inputs.len() != 1
            || second_inputs[0].prevout_txid() != first_txid.as_ref()
            || *second_inputs[0].prevout_index() != output_index as u32
        {
            return Err("TEX PCZT step 2 does not spend the exact step 1 output".to_string());
        }
        let second_bytes = super::proposal_locks::bind_pczt(second_pczt, current_lock.owner)
            .serialize()
            .map_err(|e| format!("Serialize TEX PCZT step 2: {e:?}"))?;
        let second_signer_bytes = prepare_tex_pczt_for_keystone(&second_bytes, network, None)?;

        Ok(TexPcztPair {
            pczts: vec![first_bytes, second_bytes],
            signer_pczts: vec![first_signer_bytes, second_signer_bytes],
        })
    });
    if result.is_err() {
        let _ = finish_stored_proposal(stored.proposal_id, &stored.send_flow_id, true);
    }
    result
}

/// Release a stored proposal without executing it. Called from the
/// Dart send flow when the user cancels before
/// [`create_pczt_from_proposal`] (e.g. dismisses the confirmation
/// dialog, cancels the Sapling params download prompt). Idempotent:
/// safe to call for a proposal that has already been consumed or
/// never existed.
pub fn discard_proposal(proposal_id: u64, send_flow_id: &str) -> Result<(), String> {
    #[cfg(feature = "bonsai-regtest")]
    super::bonsai::discard(proposal_id, send_flow_id)?;
    discard_stored_proposal(proposal_id, send_flow_id)
}

/// Forget the in-memory proposal capability while leaving its wallet input
/// lock in place until the proposal's original expiry height.
///
/// Call this after a broadcast result that may have reached the network but
/// could not be stored locally. It prevents an immediate conflicting send.
pub fn retain_proposal_lock_until_expiry(
    proposal_id: u64,
    send_flow_id: &str,
) -> Result<(), String> {
    retain_stored_proposal_lock_until_expiry(proposal_id, send_flow_id)
}

/// Add Orchard (and, if needed, Sapling) proofs to a PCZT locally.
/// Returns a PCZT-with-proofs, which must later be combined with the
/// compact signatures returned by the hardware signer. The legacy TEX and
/// transparent-shielding paths combine it with a full signed PCZT instead.
///
/// Sapling params paths are only required when the PCZT contains a
/// non-empty Sapling bundle (e.g. the recipient is a Sapling-only
/// address or a Unified Address without an Orchard receiver).
/// Orchard-only sends can pass `None` for both paths. This matches
/// the Zashi / zcash-android-wallet-sdk hardware-wallet flow: the
/// hardware device only signs Orchard spends, the phone generates
/// all ZK proofs.
pub fn add_proofs_to_pczt(
    pczt_bytes: &[u8],
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<Vec<u8>, String> {
    use pczt::roles::prover::Prover;

    let pczt = parse_payment_pczt(pczt_bytes)?;
    let consensus_branch_id = *pczt.global().consensus_branch_id();

    let mut prover = Prover::new(pczt);

    if prover.requires_orchard_proof() {
        prover = prover
            .create_orchard_proof(orchard_proving_key_for_consensus_branch(
                consensus_branch_id,
            )?)
            .map_err(|e| format!("Orchard proof: {e:?}"))?;
    }

    if prover.requires_ironwood_proof() {
        prover = prover
            .create_ironwood_proof(ironwood_orchard_proving_key())
            .map_err(|e| format!("Ironwood proof: {e:?}"))?;
    }

    if prover.requires_sapling_proofs() {
        match (spend_params_path, output_params_path) {
            (Some(sp), Some(op)) if !sp.is_empty() && !op.is_empty() => {
                let local_prover =
                    LocalTxProver::new(std::path::Path::new(sp), std::path::Path::new(op));
                prover = prover
                    .create_sapling_proofs(&local_prover, &local_prover)
                    .map_err(|e| format!("Sapling proofs: {e:?}"))?;
            }
            _ => {
                return Err(
                    "PCZT requires Sapling proofs but no Sapling params were supplied. \
                     Download sapling-spend.params and sapling-output.params first."
                        .into(),
                );
            }
        }
    }

    prover
        .finish()
        .serialize()
        .map_err(|e| format!("Serialize PCZT with proofs: {e:?}"))
}

/// Legacy full-PCZT redaction for transparent-input transactions that the
/// signatures-only batch response cannot represent.
pub fn redact_pczt_for_signer(pczt_bytes: &[u8]) -> Result<Vec<u8>, String> {
    redact_pczt_for_signer_inner(pczt_bytes, false)
}

/// Redact a PCZT for a Keystone batch-signing request.
///
/// The v6 path uses librustzcash's batch signer policy, including its checked
/// compaction of regenerable Orchard and Ironwood fields. Keystone requires an
/// entirely unsigned batch request, so this additionally removes signatures
/// retained on preauthorized padding spends. The wallet keeps the unredacted
/// PCZT for proof and signature combination.
pub fn redact_pczt_for_batch_signer(pczt_bytes: &[u8]) -> Result<Vec<u8>, String> {
    redact_pczt_for_signer_inner(pczt_bytes, true)
}

/// Enforce Keystone's per-round signature cap before displaying the request QR.
fn checked_keystone_batch_signature_count(count: usize) -> Result<u32, WalletFailure> {
    if count == 0 {
        return Err("PCZT has no Orchard or Ironwood spends for Keystone to sign".into());
    }
    if count > crate::wallet::keystone::ZCASH_SIGN_BATCH_MAX_SIGNATURES {
        return Err(WalletFailure::coded(
            FailureCode::KeystoneBatchSignatureLimit,
            format!(
                "Keystone batch signing supports at most {} spend signatures per transaction; \
                 this transaction requires {count}",
                crate::wallet::keystone::ZCASH_SIGN_BATCH_MAX_SIGNATURES,
            ),
        ));
    }
    u32::try_from(count).map_err(|_| "Keystone signature count exceeds u32".into())
}

/// Prepare one PCZT for Keystone's signatures-only batch protocol.
///
/// The compact response can carry only Orchard and Ironwood spend
/// authorization signatures and at most 96 signatures for one transaction.
/// Reject unsupported inputs and oversized signing sets before the QR is
/// displayed so callers cannot start a round the device cannot complete.
pub fn prepare_pczt_for_keystone_batch(
    pczt_bytes: &[u8],
) -> Result<KeystoneBatchPczt, WalletFailure> {
    crate::wallet::keystone::ensure_supported_pczt(pczt_bytes)?;
    let pczt = pczt::Pczt::parse(pczt_bytes)
        .map_err(|e| format!("Parse PCZT for Keystone batch signing: {e:?}"))?;
    if !pczt.transparent().inputs().is_empty() {
        return Err(WalletFailure::coded(
            FailureCode::KeystoneBatchUnsupportedInput,
            "Keystone batch signing does not support transparent transaction inputs",
        ));
    }
    if !pczt.sapling().spends().is_empty() {
        return Err(WalletFailure::coded(
            FailureCode::KeystoneBatchUnsupportedInput,
            "Keystone batch signing does not support Sapling transaction inputs",
        ));
    }

    let expected_signature_count =
        checked_keystone_batch_signature_count(unsigned_orchard_action_locations(&pczt).len())?;

    Ok(KeystoneBatchPczt {
        redacted_pczt: serialize_signer_view(apply_signer_redaction(pczt, true))?,
        expected_signature_count,
    })
}

/// Applies the standard signer policy, plus Keystone's additional migration
/// batch redaction when requested.
fn apply_signer_redaction(pczt: pczt::Pczt, for_batch: bool) -> pczt::Pczt {
    use pczt::roles::redactor::Redactor;

    // The compact signer view requires PCZT v2, while v5 signing uses v1 on
    // the wire. Keep the existing local redaction policy for v5 batches.
    let compact =
        for_batch && *pczt.global().tx_version() == zcash_protocol::constants::V6_TX_VERSION;
    let pczt = if compact {
        zcash_client_backend::data_api::wallet::redact_pczt_for_batch_signer(&pczt)
    } else {
        pczt
    };

    fn redact_bundle(
        r: &mut pczt::roles::redactor::orchard::OrchardRedactor<'_>,
        clear_signatures: bool,
    ) {
        r.redact_actions(|mut ar| {
            ar.clear_spend_witness();
            ar.redact_output_proprietary("zcash_client_backend:output_info");
            if clear_signatures {
                // librustzcash retains signatures for preauthorized protocol
                // padding spends. Keystone's batch protocol rejects any
                // request containing a spend-authorization signature; the
                // wallet-owned base retains these signatures for extraction.
                ar.clear_spend_auth_sig();
            }
        });
    }

    let mut redactor = Redactor::new(pczt)
        .redact_global_with(|mut r| {
            r.redact_proprietary("zcash_client_backend:proposal_info");
            r.redact_proprietary(super::proposal_locks::OWNER_KEY);
        })
        .redact_orchard_with(|mut r| {
            redact_bundle(&mut r, for_batch);
        });

    redactor = redactor.redact_ironwood_with(|mut r| {
        redact_bundle(&mut r, for_batch);
    });

    redactor
        .redact_sapling_with(|mut r| {
            // The generic helper retains Sapling witnesses for signers that
            // verify nullifiers. Preserve Keystone's existing omission.
            r.redact_spends(|mut sr| sr.clear_witness());
            r.redact_outputs(|mut or| {
                or.redact_proprietary("zcash_client_backend:output_info");
            });
        })
        .redact_transparent_with(|mut r| {
            r.redact_outputs(|mut or| {
                or.redact_proprietary("zcash_client_backend:output_info");
            });
        })
        .finish()
}

/// Shared parser and serializer for [`redact_pczt_for_signer`] and
/// [`redact_pczt_for_batch_signer`].
fn redact_pczt_for_signer_inner(pczt_bytes: &[u8], for_batch: bool) -> Result<Vec<u8>, String> {
    crate::wallet::keystone::ensure_supported_pczt(pczt_bytes)?;
    let pczt = pczt::Pczt::parse(pczt_bytes).map_err(|e| format!("Parse PCZT: {e:?}"))?;

    serialize_signer_view(apply_signer_redaction(pczt, for_batch))
}

fn serialize_signer_view(pczt: pczt::Pczt) -> Result<Vec<u8>, String> {
    if *pczt.global().tx_version() == 5 {
        pczt::v1::Pczt::try_from(pczt)
            .map_err(|e| format!("Serialize legacy PCZT for signer: {e:?}"))
            .map(|v1| v1.serialize())
    } else {
        pczt.serialize()
            .map_err(|e| format!("Serialize PCZT for signer: {e:?}"))
    }
}

/// Replaces a deferred v6 Orchard anchor and sets spend witnesses selected by
/// their nullifiers.
///
/// Nullifiers are resolved before the PCZT is mutated. Every requested
/// nullifier must be unique and must identify exactly one action, preventing a
/// witness from being silently applied to the wrong spend when action order is
/// randomized. The existing anchor is cleared because staged transactions are
/// initially constructed with a placeholder anchor; the upstream Updater then
/// enforces that the transaction format supports deferred anchor updates and
/// that no proof is already present.
pub(crate) fn set_orchard_anchor_and_witnesses<'a>(
    pczt_bytes: &[u8],
    anchor: orchard::Anchor,
    spend_witnesses: impl IntoIterator<Item = (&'a str, &'a orchard::tree::MerklePath)>,
) -> Result<Vec<u8>, String> {
    use pczt::roles::{redactor::Redactor, updater::Updater};

    let pczt = pczt::Pczt::parse(pczt_bytes).map_err(|e| format!("Parse PCZT: {e:?}"))?;
    let mut requested_nullifiers = std::collections::HashSet::new();
    let mut witness_updates = Vec::new();
    for (spend_nullifier_hex, witness) in spend_witnesses {
        let spend_nullifier = parse_32_byte_hex(spend_nullifier_hex, "Orchard spend nullifier")?;
        if !requested_nullifiers.insert(spend_nullifier) {
            return Err("Duplicate Orchard spend nullifier requested".to_string());
        }

        let mut action_indices =
            pczt.orchard()
                .actions()
                .iter()
                .enumerate()
                .filter_map(|(index, action)| {
                    (*action.spend().nullifier() == spend_nullifier).then_some(index)
                });
        let action_index = action_indices
            .next()
            .ok_or_else(|| "Orchard spend nullifier not found in PCZT".to_string())?;
        if action_indices.next().is_some() {
            return Err("Orchard spend nullifier matched multiple PCZT actions".to_string());
        }
        witness_updates.push((action_index, witness.clone()));
    }
    if witness_updates.is_empty() {
        return Err("No Orchard spend witnesses provided".to_string());
    }

    let pczt = Redactor::new(pczt)
        .redact_orchard_with(|mut redactor| redactor.clear_anchor())
        .finish();
    let updated = Updater::new(pczt)
        .set_orchard_anchor(anchor)
        .map_err(|e| format!("Set Orchard anchor in PCZT: {e}"))?
        .set_orchard_spend_witnesses(witness_updates)
        .map_err(|e| format!("Set Orchard witnesses in PCZT: {e}"))?
        .finish();

    updated
        .serialize()
        .map_err(|e| format!("Serialize updated PCZT: {e:?}"))
}

pub(crate) fn set_orchard_anchor_and_witness(
    pczt_bytes: &[u8],
    anchor: orchard::Anchor,
    witness: &orchard::tree::MerklePath,
    spend_nullifier_hex: &str,
) -> Result<Vec<u8>, String> {
    set_orchard_anchor_and_witnesses(pczt_bytes, anchor, [(spend_nullifier_hex, witness)])
}

fn parse_32_byte_hex(value: &str, label: &str) -> Result<[u8; 32], String> {
    let mut bytes = [0u8; 32];
    hex::decode_to_slice(value, &mut bytes).map_err(|e| format!("Decode {label}: {e}"))?;
    Ok(bytes)
}

pub(super) fn combine_pczts(proofs: &[u8], sigs: &[u8]) -> Result<pczt::Pczt, String> {
    use pczt::roles::{combiner::Combiner, redactor::Redactor};

    let p = parse_payment_pczt(proofs)?;
    let s = parse_payment_pczt(sigs)?;
    // The signer view may normalize a TEX output's display-only `user_address`
    // to its legacy t-address for Keystone. The wallet-owned proof PCZT keeps
    // the authoritative TEX metadata, so do not let the signer copy conflict
    // with or replace it during the merge.
    let s = Redactor::new(s)
        .redact_transparent_with(|mut redactor| {
            redactor.redact_outputs(|mut output| output.clear_user_address());
        })
        .finish();
    Combiner::new(vec![p, s])
        .combine()
        .map_err(|e| format!("Combine PCZTs: {e:?}"))
}

pub(super) fn ensure_signed_pczt_matches_base(proofs: &[u8], sigs: &[u8]) -> Result<(), String> {
    let expected = txid_from_io_finalized_pczt(proofs)?;
    let actual = txid_from_io_finalized_pczt(sigs)?;
    if expected != actual {
        return Err("Signed PCZT transaction effects do not match the requested PCZT".to_string());
    }
    Ok(())
}

fn ensure_tex_pczt_dependency(proofs: &[Vec<u8>]) -> Result<(), String> {
    if proofs.len() != 2 {
        return Ok(());
    }
    let first_txid = txid_from_io_finalized_pczt(&proofs[0])?;
    let second = pczt::Pczt::parse(&proofs[1])
        .map_err(|error| format!("Parse TEX PCZT round 2: {error:?}"))?;
    let inputs = second.transparent().inputs();
    if inputs.len() != 1 || inputs[0].prevout_txid() != first_txid.as_ref() {
        return Err(
            "TEX signed PCZT round 2 does not spend the exact round 1 transaction".to_string(),
        );
    }
    Ok(())
}

/// Load the Sapling spend/output verifying keys from local params files, when
/// both paths are provided. Migration PCZTs are Orchard/Ironwood-only and pass
/// `None`; see invariant (3) in the module docstring for when params are
/// required.
fn load_sapling_verifying_keys(
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Option<(
    sapling_crypto::circuit::SpendVerifyingKey,
    sapling_crypto::circuit::OutputVerifyingKey,
)> {
    match (spend_params_path, output_params_path) {
        (Some(sp), Some(op)) if !sp.is_empty() && !op.is_empty() => {
            let prover = LocalTxProver::new(std::path::Path::new(sp), std::path::Path::new(op));
            Some(prover.verifying_keys())
        }
        _ => None,
    }
}

/// Finalize transparent spends and extract the fully-authorized transaction
/// from a combined PCZT (proofs + signatures already merged).
///
/// This is the single, shared tail of every extraction path. Both
/// [`prepare_signed_pczts`] (which combines a proofs-PCZT with a full
/// redacted signed PCZT) and [`apply_sigs_and_extract`] (which applies a
/// compact signature list directly onto the proofs-PCZT) funnel into here, so
/// the two produce identical transactions by construction.
pub(super) fn finalize_and_extract(
    combined: pczt::Pczt,
    sapling_vks: Option<&(
        sapling_crypto::circuit::SpendVerifyingKey,
        sapling_crypto::circuit::OutputVerifyingKey,
    )>,
) -> Result<ExtractedPcztTransaction, String> {
    use pczt::roles::spend_finalizer::SpendFinalizer;
    use pczt::roles::tx_extractor::TransactionExtractor;

    let finalized_pczt = SpendFinalizer::new(combined)
        .finalize_spends()
        .map_err(|e| format!("Finalize transparent spends in PCZT: {e:?}"))?;

    let consensus_branch_id = *finalized_pczt.global().consensus_branch_id();
    // A single branch-keyed verifying key covers every Orchard-shaped bundle:
    // the Orchard and Ironwood bundles of a v6 transaction share the
    // post-NU6.3 circuit (see `orchard_circuit_version_for_consensus_branch`).
    let orchard_vk = orchard_verifying_key_for_consensus_branch(consensus_branch_id);

    let mut extractor = TransactionExtractor::new(finalized_pczt).with_orchard(&orchard_vk);
    if let Some((spend_vk, output_vk)) = sapling_vks {
        extractor = extractor.with_sapling(spend_vk, output_vk);
    }

    let tx = extractor
        .extract()
        .map_err(|e| format!("Extract TX from PCZT: {e:?}"))?;
    zcash_client_backend::data_api::wallet::validate_extracted_transaction_limits(
        &tx,
        &zcash_client_backend::proposal::TxLimits::desktop(),
    )
    .map_err(|e| match e {
        zcash_client_backend::proposal::ProposalError::TxLimitExceeded {
            actions_required,
            actions_max,
            bytes_estimated,
            bytes_max,
        } => super::tx_limits::format_tx_limit_exceeded_error(
            actions_required,
            actions_max,
            bytes_estimated,
            bytes_max,
            false,
        ),
        other => format!("Validate extracted transaction limits: {other:?}"),
    })?;
    let txid = tx.txid();
    let mut raw_tx = Vec::new();
    tx.write(&mut raw_tx)
        .map_err(|e| format!("Serialize TX: {e}"))?;

    Ok(ExtractedPcztTransaction { txid, raw_tx, tx })
}

/// Combines a proofs-PCZT with a full signed PCZT. Only tests call it now; the
/// broadcast paths prepare their batches with [`prepare_signed_pczts`].
#[cfg(test)]
pub(crate) fn extract_transaction_from_pczt(
    pczt_with_proofs_bytes: &[u8],
    pczt_with_signatures_bytes: &[u8],
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<ExtractedPcztTransaction, String> {
    let sapling_vks = load_sapling_verifying_keys(spend_params_path, output_params_path);
    ensure_signed_pczt_matches_base(pczt_with_proofs_bytes, pczt_with_signatures_bytes)?;
    let combined = combine_pczts(pczt_with_proofs_bytes, pczt_with_signatures_bytes)?;
    finalize_and_extract(combined, sapling_vks.as_ref())
}

/// The error for a broadcast that transparent broadcast authority refused for
/// good before anything was sent: quarantine, a hold, a policy that no longer
/// admits the inputs, or unknown, spent or immature inputs. A proposal's own
/// release already ends it; without one, the Ledger outbox reads the code,
/// discards the operation and releases its inputs instead of retrying it
/// until expiry.
fn final_refusal(refusal: DispatchRefusal) -> WalletFailure {
    WalletFailure::coded(FailureCode::AuthorityRefused, String::from(refusal))
}

/// The error for a refused broadcast that carries no retained batch: coded
/// retryable while private recovery catches up or the wallet is too busy to
/// reserve, so the caller keeps its signed payload and offers to send it
/// again.
fn retryable_refusal(refusal: DispatchRefusal) -> WalletFailure {
    if refusal.is_retryable() {
        WalletFailure::coded(FailureCode::RetryAfterRecovery, String::from(refusal))
    } else {
        String::from(refusal).into()
    }
}

/// A failure after which the validated signed batch and its proposal stay
/// available, so the same signatures can be sent again after sync.
fn retry_after_recovery(error: impl std::fmt::Display) -> WalletFailure {
    WalletFailure::coded(FailureCode::RetryAfterRecovery, error.to_string())
}

struct PreparedSignedPczt {
    combined: pczt::Pczt,
    extracted: ExtractedPcztTransaction,
}

/// When sync is ahead of the submission reply, the SDK cannot accept that
/// reply at the wallet's newer tip. Record reviewed addresses before scanning
/// the raw transaction: a scan fills missing addresses but cannot recover a
/// TEX address or the other receivers in a unified address from the chain.
fn record_reviewed_recipients<DbT>(
    db: &mut DbT,
    network: WalletNetwork,
    item: &PreparedSignedPczt,
    observed: zcash_protocol::consensus::BlockHeight,
) -> Result<(), DbT::Error>
where
    DbT: zcash_client_backend::data_api::ll::LowLevelWalletWrite,
{
    use zcash_client_backend::wallet::Recipient;
    let tx = &item.extracted.tx;
    let accounts = db.get_funding_accounts(tx)?;
    if accounts.len() != 1 {
        // Leave attribution to normal transaction recovery if ambiguous.
        return Ok(());
    }
    let sender = *accounts.iter().next().expect("one funding account");
    let mut reference = None;
    for_each_reviewed_recipient(network, item, |index, pool, _, value, address| {
        let tx_ref = match reference {
            Some(id) => id,
            None => {
                let id = db.put_tx_data(tx, None, None, None, observed)?;
                reference = Some(id);
                id
            }
        };
        db.put_sent_output(
            sender,
            tx_ref,
            index,
            &Recipient::External {
                recipient_address: address,
                output_pool: pool,
            },
            value,
            None,
        )
    })
}

fn for_each_reviewed_recipient<E>(
    network: WalletNetwork,
    item: &PreparedSignedPczt,
    mut visit: impl FnMut(
        usize,
        zcash_protocol::PoolType,
        zcash_address::unified::Receiver,
        zcash_protocol::value::Zatoshis,
        ZcashAddress,
    ) -> Result<(), E>,
) -> Result<(), E> {
    use zcash_address::unified::Receiver;
    use zcash_protocol::{value::Zatoshis, PoolType, ShieldedPool};

    let tx = &item.extracted.tx;
    let mut record = |index, pool, receiver, value, original: &str| {
        let Ok(address) = ZcashAddress::try_from_encoded(original) else {
            return Ok(());
        };
        if !address.matches_receiver(&receiver)
            || zcash_keys::address::Address::decode(&network, original).is_none()
        {
            return Ok(());
        }
        visit(index, pool, receiver, value, address)
    };
    if let Some(bundle) = tx.transparent_bundle() {
        for (index, (output, metadata)) in bundle
            .vout
            .iter()
            .zip(item.combined.transparent().outputs())
            .enumerate()
        {
            let Some(original) = metadata.user_address() else {
                continue;
            };
            let receiver = match output.recipient_address() {
                Some(TransparentAddress::PublicKeyHash(hash)) => Receiver::P2pkh(hash),
                Some(TransparentAddress::ScriptHash(hash)) => Receiver::P2sh(hash),
                _ => continue,
            };
            record(
                index,
                PoolType::TRANSPARENT,
                receiver,
                output.value(),
                original,
            )?;
        }
    }
    for (pool, bundle) in [
        (ShieldedPool::Orchard, item.combined.orchard()),
        (ShieldedPool::Ironwood, item.combined.ironwood()),
    ] {
        for (index, action) in bundle.actions().iter().enumerate() {
            let output = action.output();
            if let (Some(original), Some(receiver), Some(value)) =
                (output.user_address(), output.recipient(), *output.value())
            {
                if let Ok(amount) = Zatoshis::from_u64(value) {
                    if value > 0 {
                        record(
                            index,
                            PoolType::Shielded(pool),
                            Receiver::Orchard(*receiver),
                            amount,
                            original,
                        )?;
                    }
                }
            }
        }
    }
    Ok(())
}

// The SDK keeps an existing non-null sent address on conflict. If sync
// already saved a single receiver, restore the address the user reviewed.
// Match the exact output and its chain-derived address. A payment may be
// to this wallet, so preserve the destination account independently.
fn restore_scanned_recipients(
    path: &str,
    network: WalletNetwork,
    items: &[PreparedSignedPczt],
) -> Result<(), String> {
    use crate::wallet::db::{open_wallet_raw_conn_with_timeout, WALLET_DB_BUSY_TIMEOUT};
    use zcash_address::{
        unified::{self, Encoding, Receiver},
        ToAddress,
    };
    use zcash_protocol::{PoolType, ShieldedPool};

    let mut conn = open_wallet_raw_conn_with_timeout(path, WALLET_DB_BUSY_TIMEOUT)?;
    let tx = conn.transaction().map_err(|e| e.to_string())?;
    let net = network.network_type();
    for item in items {
        for_each_reviewed_recipient(network, item, |index, pool, receiver, value, address| {
            let scanned = match receiver {
                Receiver::P2pkh(hash) => ZcashAddress::from_transparent_p2pkh(net, hash),
                Receiver::P2sh(hash) => ZcashAddress::from_transparent_p2sh(net, hash),
                Receiver::Orchard(_) => {
                    let Ok(ua) = unified::Address::try_from_items(
                        unified::Revision::R0,
                        vec![unified::Uitem::Data(receiver)],
                    ) else {
                        return Ok(());
                    };
                    ZcashAddress::from_unified(net, ua)
                }
                _ => return Ok(()),
            };
            if address == scanned {
                return Ok(());
            }
            let code = match pool {
                PoolType::Transparent => 0,
                PoolType::Shielded(ShieldedPool::Orchard) => 3,
                PoolType::Shielded(ShieldedPool::Ironwood) => 4,
                _ => return Ok(()),
            };
            tx.execute(
                "UPDATE sent_notes SET to_address = ?1
                 WHERE transaction_id = (SELECT id_tx FROM transactions WHERE txid = ?2)
                   AND output_pool = ?3 AND output_index = ?4 AND value = ?5
                   AND to_address = ?6",
                rusqlite::params![
                    address.encode(),
                    item.extracted.txid.as_ref(),
                    code,
                    index,
                    value.into_u64(),
                    scanned.encode()
                ],
            )
            .map_err(|e| e.to_string())?;
            Ok::<_, String>(())
        })?;
    }
    tx.commit().map_err(|e| e.to_string())
}

/// Recognizes validated transaction effects with current mined evidence in one read snapshot.
/// Parse the entire stored payload and match its computed transaction ID: shielded
/// binding signatures are randomized on extraction and need not be byte-identical.
/// Missing, malformed, or mismatched payloads and mining evidence awaiting a rescan
/// are retryable: neither permits submission, expiry, or a success acknowledgment.
/// Historical mining outside pending recovery does not prove current mining.
fn stored_mined_transactions(
    db_path: &str,
    network: WalletNetwork,
    prepared: &[PreparedSignedPczt],
) -> Result<Vec<bool>, String> {
    use rusqlite::OptionalExtension;
    use zcash_client_backend::data_api::scanning::ScanPriority;
    let conn = crate::wallet::db::open_readonly_conn_with_timeout(
        db_path,
        Some(crate::wallet::db::READ_DB_BUSY_TIMEOUT),
    )?;
    let snapshot = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    let wallet = zcash_client_sqlite::WalletDb::from_connection(&*snapshot, network, (), ());
    let pending_ranges = wallet
        .suggest_scan_ranges()
        .map_err(|e| format!("Read hardware recovery scan ranges: {e}"))?
        .into_iter()
        .filter(|range| {
            !matches!(
                range.priority(),
                ScanPriority::Ignored | ScanPriority::Scanned
            )
        })
        .map(|range| range.block_range().clone())
        .collect::<Vec<_>>();
    let awaiting_rescan =
        super::transactions::unmined_txids_with_mined_output_evidence(&snapshot, &pending_ranges)?;
    let mut query = snapshot
        .prepare("SELECT raw, mined_height FROM transactions WHERE txid = ?1")
        .map_err(|e| format!("Read stored hardware transaction: {e}"))?;
    prepared
        .iter()
        .map(|item| {
            let txid: &[u8] = item.extracted.txid.as_ref();
            let stored: Option<(Option<Vec<u8>>, Option<u32>)> = query
                .query_row([txid], |row| Ok((row.get(0)?, row.get(1)?)))
                .optional()
                .map_err(|e| format!("Read stored hardware transaction: {e}"))?;
            match stored {
                Some((raw, Some(_))) => {
                    let matches = raw.as_deref().is_some_and(|raw| {
                        let mut remaining = raw;
                        Transaction::read_for_branch(&mut remaining, item.extracted.tx.transaction_branch())
                            .is_ok_and(|stored| remaining.is_empty() && stored.txid() == item.extracted.txid)
                    });
                    if matches {
                        Ok(true)
                    } else {
                        Err(format!("The stored mined transaction {} has a missing, malformed, or mismatched payload; retry after sync recovers its payload", item.extracted.txid))
                    }
                }
                _ if awaiting_rescan.contains(txid) => Err(format!(
                    "Hardware transaction {} is awaiting mined-state recovery; retry after sync", item.extracted.txid
                )),
                _ => Ok(false),
            }
        })
        .collect()
}

#[derive(Debug, PartialEq, Eq)]
enum PcztBroadcastAttempt {
    Accepted,
    TransportUnknown(String),
    /// A rejection the server sent after it received the whole transaction.
    /// Zebra and Zakura re-queue a rejected transaction for later blocks, so
    /// this is no proof the transaction was dropped.
    Rejected(String),
    /// A rejection of a transaction without an expiry height, which would
    /// hold its inputs forever if it were kept.
    DefiniteRejection(String),
    RouteUnavailable(WalletFailure),
}

#[derive(Debug, PartialEq, Eq)]
struct PcztBroadcastPlan {
    persisted_prefix_len: usize,
    broadcasted_count: u32,
    status: &'static str,
    notice: Option<BroadcastNotice>,
}

#[derive(Debug, PartialEq, Eq)]
enum PcztBroadcastStep {
    Continue,
    Stop(PcztBroadcastPlan),
    Fail(WalletFailure),
}

fn pczt_broadcast_step(
    index: usize,
    total_count: usize,
    attempt: PcztBroadcastAttempt,
) -> PcztBroadcastStep {
    match attempt {
        PcztBroadcastAttempt::Accepted if index + 1 < total_count => PcztBroadcastStep::Continue,
        PcztBroadcastAttempt::Accepted => PcztBroadcastStep::Stop(PcztBroadcastPlan {
            persisted_prefix_len: index + 1,
            broadcasted_count: (index + 1) as u32,
            status: StoreAndBroadcastPcztsResult::BROADCASTED,
            notice: None,
        }),
        PcztBroadcastAttempt::TransportUnknown(error) => {
            PcztBroadcastStep::Stop(PcztBroadcastPlan {
                // A TEX funding transaction may mine even when its reply is
                // lost. Keep the signed spend of its ephemeral output too.
                persisted_prefix_len: if total_count == 2 { 2 } else { index + 1 },
                broadcasted_count: index as u32,
                status: if index == 0 {
                    StoreAndBroadcastPcztsResult::BROADCAST_UNKNOWN
                } else {
                    StoreAndBroadcastPcztsResult::PARTIAL_BROADCAST
                },
                notice: Some(BroadcastNotice::transaction_unknown(
                    index as u32 + 1,
                    total_count as u32,
                    error,
                )),
            })
        }
        // A rejected transaction may still be mined, so keep it like
        // an unknown result: its inputs stay spent until it expires.
        PcztBroadcastAttempt::Rejected(error) => pczt_broadcast_step(
            index,
            total_count,
            PcztBroadcastAttempt::TransportUnknown(error),
        ),
        PcztBroadcastAttempt::DefiniteRejection(error) if index == 0 => {
            PcztBroadcastStep::Fail(error.into())
        }
        PcztBroadcastAttempt::DefiniteRejection(error) => {
            PcztBroadcastStep::Stop(PcztBroadcastPlan {
                // Without an expiry height the rejected PCZT would hold its
                // inputs forever. Only the accepted dependency prefix is stored.
                persisted_prefix_len: index,
                broadcasted_count: index as u32,
                status: StoreAndBroadcastPcztsResult::PARTIAL_BROADCAST,
                notice: Some(BroadcastNotice::transaction_rejected(
                    index as u32 + 1,
                    total_count as u32,
                    error,
                )),
            })
        }
        PcztBroadcastAttempt::RouteUnavailable(error) if index == 0 => {
            PcztBroadcastStep::Fail(error)
        }
        PcztBroadcastAttempt::RouteUnavailable(error) => {
            PcztBroadcastStep::Stop(PcztBroadcastPlan {
                persisted_prefix_len: index,
                broadcasted_count: index as u32,
                status: StoreAndBroadcastPcztsResult::PARTIAL_BROADCAST,
                notice: Some(BroadcastNotice::route_unavailable(
                    index as u32 + 1,
                    total_count as u32,
                    error.to_string(),
                )),
            })
        }
    }
}

fn release_pczt_proposal_after_failure<T>(
    proposal_id: u64,
    send_flow_id: &str,
    error: impl Into<WalletFailure>,
) -> Result<T, WalletFailure> {
    let error = error.into();
    match finish_stored_proposal(proposal_id, send_flow_id, true) {
        Ok(()) => Err(error),
        Err(cleanup_error) => Err(WalletFailure {
            message: format!(
                "{error}; additionally failed to release proposal inputs: {cleanup_error}"
            ),
            ..error
        }),
    }
}

fn release_signed_pczt_operation_after_failure<T>(
    proposal: Option<(u64, &str)>,
    error: impl Into<WalletFailure>,
) -> Result<T, WalletFailure> {
    match proposal {
        Some((proposal_id, send_flow_id)) => {
            release_pczt_proposal_after_failure(proposal_id, send_flow_id, error)
        }
        None => Err(error.into()),
    }
}

fn prepare_signed_pczts(
    proofs: &[Vec<u8>],
    signatures: &[Vec<u8>],
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<Vec<PreparedSignedPczt>, String> {
    if proofs.is_empty() || proofs.len() != signatures.len() {
        return Err("Invalid signed PCZT round count".to_string());
    }
    ensure_tex_pczt_dependency(proofs)?;
    let sapling_vks = load_sapling_verifying_keys(spend_params_path, output_params_path);
    let mut seen = std::collections::HashSet::new();
    let prepared = proofs
        .iter()
        .zip(signatures)
        .enumerate()
        .map(|(index, (proof, signature))| {
            ensure_signed_pczt_matches_base(proof, signature)?;
            let combined = combine_pczts(proof, signature)?;
            let extracted = finalize_and_extract(combined.clone(), sapling_vks.as_ref())
                .map_err(|error| format!("Validate signed PCZT round {}: {error}", index + 1))?;
            if !seen.insert(extracted.txid) {
                return Err("Duplicate signed PCZT transaction".to_string());
            }
            Ok(PreparedSignedPczt {
                combined,
                extracted,
            })
        })
        .collect::<Result<Vec<_>, String>>()?;
    if prepared.len() == 2 {
        let second_inputs = prepared[1]
            .extracted
            .tx
            .transparent_bundle()
            .map(|bundle| bundle.vin.as_slice())
            .unwrap_or_default();
        if second_inputs.len() != 1
            || second_inputs[0].prevout().hash() != prepared[0].extracted.txid.as_ref()
        {
            return Err(
                "TEX signed PCZT round 2 does not spend the exact round 1 transaction".to_string(),
            );
        }
    }
    Ok(prepared)
}

fn prepare_compact_signed_pczts(
    proofs: &[Vec<u8>],
    signatures: &[Vec<pczt::roles::signer::SpendAuthSignature>],
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<Vec<PreparedSignedPczt>, String> {
    if proofs.is_empty() || proofs.len() != signatures.len() {
        return Err("Invalid Keystone signature batch message count".to_string());
    }
    ensure_tex_pczt_dependency(proofs)?;
    let sapling_vks = load_sapling_verifying_keys(spend_params_path, output_params_path);
    let mut seen = std::collections::HashSet::new();
    let prepared = proofs
        .iter()
        .zip(signatures)
        .enumerate()
        .map(|(index, (proof, signatures))| {
            preflight_orchard_spend_auth_signatures(proof, signatures).map_err(|error| {
                format!(
                    "Validate Keystone signature batch message {}: {error}",
                    index + 1
                )
            })?;
            let pczt = pczt::Pczt::parse(proof)
                .map_err(|error| format!("Parse PCZT with proofs: {error:?}"))?;
            let combined = apply_compact_orchard_spend_auth_signatures(pczt, signatures)?;
            let extracted =
                finalize_and_extract(combined.clone(), sapling_vks.as_ref()).map_err(|error| {
                    format!(
                        "Finalize Keystone signature batch message {}: {error}",
                        index + 1
                    )
                })?;
            if !seen.insert(extracted.txid) {
                return Err("Duplicate signed PCZT transaction".to_string());
            }
            Ok(PreparedSignedPczt {
                combined,
                extracted,
            })
        })
        .collect::<Result<Vec<_>, String>>()?;
    Ok(prepared)
}

enum PcztSignatures<'a> {
    Full(&'a [Vec<u8>]),
    Compact(&'a [Vec<pczt::roles::signer::SpendAuthSignature>]),
}

pub(crate) fn validate_signed_pczts(
    proofs: &[Vec<u8>],
    signatures: &[Vec<u8>],
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<(), String> {
    prepare_signed_pczts(proofs, signatures, spend_params_path, output_params_path).map(|_| ())
}

/// Legacy full-PCZT completion for transparent-input transactions. It
/// validates every signed PCZT, broadcasts it in dependency order, and then
/// atomically persists the accepted-or-ambiguous prefix, including the
/// signed payment when TEX funding has an uncertain outcome. Definite
/// rejections are never written to the wallet DB. The outer SQLite transaction
/// makes each PCZT-aware store participate in the same commit, so a later store
/// failure rolls back every earlier item in the prefix.
/// Incomplete mined evidence or a recovery read error preserves the proposal
/// input lock so the same signed batch can be retried after sync.
pub async fn store_and_broadcast_signed_pczts_for_proposal(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    proposal_id: u64,
    send_flow_id: &str,
    proofs: &[Vec<u8>],
    signatures: &[Vec<u8>],
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<StoreAndBroadcastPcztsResult, WalletFailure> {
    store_and_broadcast_pczts_for_proposal(
        db_path,
        lightwalletd_url,
        network,
        proposal_id,
        send_flow_id,
        proofs,
        PcztSignatures::Full(signatures),
        spend_params_path,
        output_params_path,
    )
    .await
}

/// Validate a signatures-only Keystone response, broadcast the corresponding
/// wallet-owned proof PCZTs in dependency order, and atomically persist the
/// accepted-or-ambiguous prefix plus the payment for ambiguous TEX funding.
/// Incomplete mined evidence or a recovery read error preserves the proposal
/// input lock so the same signed batch can be retried after sync.
pub async fn store_and_broadcast_pczts_with_compact_signatures_for_proposal(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    proposal_id: u64,
    send_flow_id: &str,
    proofs: &[Vec<u8>],
    signatures: &[Vec<pczt::roles::signer::SpendAuthSignature>],
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<StoreAndBroadcastPcztsResult, WalletFailure> {
    store_and_broadcast_pczts_for_proposal(
        db_path,
        lightwalletd_url,
        network,
        proposal_id,
        send_flow_id,
        proofs,
        PcztSignatures::Compact(signatures),
        spend_params_path,
        output_params_path,
    )
    .await
}

async fn store_and_broadcast_pczts_for_proposal(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    proposal_id: u64,
    send_flow_id: &str,
    proofs: &[Vec<u8>],
    signatures: PcztSignatures<'_>,
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<StoreAndBroadcastPcztsResult, WalletFailure> {
    let (_claim, proposal_lock) = super::ProposalBroadcast::claim(proposal_id, send_flow_id)?;
    if proposal_lock.db_path != db_path || proposal_lock.network != network {
        return release_pczt_proposal_after_failure(
            proposal_id,
            send_flow_id,
            "Proposal belongs to a different wallet database or network".to_string(),
        );
    }

    store_and_broadcast_pczts_inner(
        db_path,
        lightwalletd_url,
        network,
        proofs,
        signatures,
        spend_params_path,
        output_params_path,
        Some((proposal_id, send_flow_id)),
    )
    .await
}

pub(crate) async fn store_and_broadcast_signed_pczts(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    proofs: &[Vec<u8>],
    signatures: &[Vec<u8>],
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<StoreAndBroadcastPcztsResult, WalletFailure> {
    store_and_broadcast_pczts_inner(
        db_path,
        lightwalletd_url,
        network,
        proofs,
        PcztSignatures::Full(signatures),
        spend_params_path,
        output_params_path,
        None,
    )
    .await
}

async fn store_and_broadcast_pczts_inner(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    proofs: &[Vec<u8>],
    signatures: PcztSignatures<'_>,
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
    proposal: Option<(u64, &str)>,
) -> Result<StoreAndBroadcastPcztsResult, WalletFailure> {
    use zcash_client_backend::data_api::wallet::{
        decrypt_and_store_transaction, extract_and_store_transaction_from_pczt,
        extract_and_store_transaction_from_pczt_on_branch,
    };

    // This performs all correlation, dependency, signature, proof, and
    // finalization checks before either the DB or the network is touched.
    let prepared = match signatures {
        PcztSignatures::Full(signatures) => {
            prepare_signed_pczts(proofs, signatures, spend_params_path, output_params_path)
        }
        PcztSignatures::Compact(signatures) => {
            prepare_compact_signed_pczts(proofs, signatures, spend_params_path, output_params_path)
        }
    };
    let prepared = match prepared {
        Ok(prepared) => prepared,
        Err(error) => {
            return release_signed_pczt_operation_after_failure(proposal, error);
        }
    };
    let sapling_vks = load_sapling_verifying_keys(spend_params_path, output_params_path);

    let txids = prepared
        .iter()
        .map(|item| item.extracted.txid.to_string())
        .collect::<Vec<_>>();
    let txids_joined = txids.join(",");
    let total_count = prepared.len() as u32;

    // The signed batch is valid. Missing recovery evidence or a read failure
    // must preserve its retry capability and input reservations until sync can
    // restore that evidence; these errors do not abandon the proposal.
    let mined =
        stored_mined_transactions(db_path, network, &prepared).map_err(retry_after_recovery)?;
    if mined.iter().all(|mined| *mined) {
        if proposal.is_none() {
            with_wallet_db_write_lock("pczt.restore_mined_recipients", || {
                restore_scanned_recipients(db_path, network, &prepared)
            })
            .map_err(retry_after_recovery)?;
        }
        if let Some((proposal_id, send_flow_id)) = proposal {
            if let Err(error) = finish_stored_proposal(proposal_id, send_flow_id, false) {
                log::warn!("keystone: mined transactions reconciled but proposal lock bookkeeping failed: {error}");
            }
        }
        return Ok(StoreAndBroadcastPcztsResult {
            txids: txids_joined,
            status: StoreAndBroadcastPcztsResult::BROADCASTED.to_string(),
            broadcasted_count: total_count,
            total_count,
            message: None,
            notices: Vec::new(),
        });
    }

    let mined_count = mined.iter().filter(|mined| **mined).count() as u32;
    // A Keystone retry after a failed store can still have funding on the
    // network even before sync observes it. Read the reservation before this
    // attempt marks it, so a first preflight failure still releases the inputs.
    let recovering_tex = match proposal {
        Some((id, flow)) if total_count == 2 && mined_count == 0 => {
            let lock = stored_proposal_lock(id, flow).map_err(retry_after_recovery)?;
            super::proposal_locks::is_durable_with_timeout(
                db_path,
                lock.owner,
                crate::wallet::db::READ_DB_BUSY_TIMEOUT,
            )
            .map_err(retry_after_recovery)?
        }
        _ => false,
    };
    let rpc_failure = |error: String| {
        if mined_count > 0 || recovering_tex {
            Err(retry_after_recovery(error))
        } else {
            release_signed_pczt_operation_after_failure(proposal, error)
        }
    };

    // Only unmined rounds need a live tip and expiry checks. Mined evidence is
    // already a completed submission, even after the original expiry height.
    let unmined = prepared
        .iter()
        .zip(&mined)
        .filter_map(|(item, mined)| (!*mined).then_some(&item.extracted.tx))
        .collect::<Vec<_>>();
    let unmined = unmined.as_slice();
    let expiry_scope = TipRequestScope::capture();
    let expiry_transport =
        match crate::wallet::sync_engine::open_isolated_lwd_transport(lightwalletd_url).await {
            Ok(transport) => transport,
            Err(error) => {
                return rpc_failure(format!("Failed to open the broadcast route: {error}"));
            }
        };
    let resolved = match crate::wallet::sync_engine::resolve_send_network_with_client(
        &mut CompactTxStreamerClient::new(expiry_transport.clone()),
        lightwalletd_url,
        network,
        expiry_scope,
        |pending| batch_precedes_upgrade(unmined, pending),
    )
    .await
    {
        Ok(resolved) => resolved,
        Err(error) => {
            return rpc_failure(format!(
                "Failed to read the chain tip before broadcast: {error}"
            ));
        }
    };
    let latest_height = u64::from(resolved.tip_height);
    // Ends a batch whose unsent rounds nodes would reject as expiring soon.
    let refuse_expired = |notice: BroadcastNotice| {
        let error = notice.sentence();
        let result = StoreAndBroadcastPcztsResult {
            txids: txids_joined.clone(),
            // Preserve a mined round's result metadata through the Ledger
            // acknowledgment boundary; only wholly unmined batches expire.
            status: if mined.iter().any(|mined| *mined) {
                StoreAndBroadcastPcztsResult::PARTIAL_BROADCAST
            } else {
                StoreAndBroadcastPcztsResult::EXPIRED
            }
            .to_string(),
            broadcasted_count: mined.iter().filter(|mined| **mined).count() as u32,
            total_count,
            message: Some(error.clone()),
            notices: vec![notice],
        };
        match proposal {
            Some((proposal_id, send_flow_id)) => {
                match finish_stored_proposal(proposal_id, send_flow_id, true) {
                    Ok(()) => Ok(result),
                    Err(cleanup_error) => Err(format!(
                        "{error}; additionally failed to release proposal inputs: {cleanup_error}"
                    )
                    .into()),
                }
            }
            None => Ok(result),
        }
    };
    if let Some(error) = unmined
        .iter()
        .find_map(|tx| pczt_broadcast_branch_and_expiry_error(&resolved.network, tx, latest_height))
    {
        return refuse_expired(error);
    }
    // A branch mismatch can be temporary. Once the signed rounds expire,
    // finish recovery even if the server never reports the old ID again.
    // Only Ledger uses the durable signed-operation path.
    let ledger = proposal.is_none();
    // Recovery can submit these exact bytes once the branch is confirmed.
    // Do not invite a second payment or acknowledge the signed checkpoint.
    let pending_branch = || StoreAndBroadcastPcztsResult {
        txids: txids_joined.clone(),
        status: StoreAndBroadcastPcztsResult::PENDING_BROADCAST.into(),
        broadcasted_count: mined_count,
        total_count,
        message: Some("The signed payment is pending network branch confirmation.".into()),
        notices: Vec::new(),
    };
    if let Err(error) = check_signed_branches(resolved.payment, unmined, ledger) {
        if ledger {
            return Ok(pending_branch());
        }
        return rpc_failure(error);
    }
    let mut first_transport = Some((expiry_transport, expiry_scope));
    let batch = prepared
        .iter()
        .map(|item| &item.extracted.tx)
        .collect::<Vec<_>>();
    let batch = batch.as_slice();
    let mined_rounds = mined.as_slice();
    // Keep the observation from each submission route, including attempts
    // that leave the wallet but never return a response.
    let mut observations = vec![None; prepared.len()];
    let mut newly_broadcasted = 0;
    let broadcast_plan = 'broadcast: loop {
        for (index, item) in prepared.iter().enumerate() {
            if mined[index] {
                match pczt_broadcast_step(index, prepared.len(), PcztBroadcastAttempt::Accepted) {
                    PcztBroadcastStep::Continue => continue,
                    PcztBroadcastStep::Stop(mut plan) => {
                        plan.broadcasted_count = mined_count + newly_broadcasted;
                        break 'broadcast plan;
                    }
                    PcztBroadcastStep::Fail(_) => unreachable!(),
                }
            }
            // A permanent refusal ends the batch at the accepted prefix.
            let partial = move |notice| PcztBroadcastPlan {
                persisted_prefix_len: index,
                broadcasted_count: mined_count + newly_broadcasted,
                status: StoreAndBroadcastPcztsResult::PARTIAL_BROADCAST,
                notice: Some(notice),
            };
            // Once funding has left the wallet, sync must own the signed
            // payment too if the next route or recovery check is unavailable.
            let retry_payment = |notice| {
                if ledger && prepared.len() == 2 {
                    // The durable checkpoint owns both signatures until the
                    // recipient round can be checked on a working route.
                    return PcztBroadcastPlan {
                        status: StoreAndBroadcastPcztsResult::PENDING_BROADCAST,
                        ..partial(notice)
                    };
                }
                PcztBroadcastPlan {
                    persisted_prefix_len: if prepared.len() == 2 { 2 } else { index },
                    ..partial(notice)
                }
            };
            let transport = if let Some(transport) = first_transport.take() {
                Ok(transport)
            } else {
                let scope = TipRequestScope::capture();
                crate::wallet::sync_engine::open_isolated_lwd_transport(lightwalletd_url)
                    .await
                    .map(|transport| (transport, scope))
            };
            let (transport, tip_scope) = match transport {
                Ok(transport) => transport,
                Err(error) if newly_broadcasted == 0 => return rpc_failure(error.to_string()),
                Err(error) => {
                    break 'broadcast retry_payment(BroadcastNotice::route_unavailable(
                        index as u32 + 1,
                        total_count,
                        error.to_string(),
                    ))
                }
            };
            let earlier = &batch[..index];
            if newly_broadcasted == 0 && mined_count == 0 {
                // Recovery may inherit the entire TEX pair even if only the
                // funding transaction leaves the wallet. Check the payment's
                // sole input against that parent before starting either round.
                let rounds = if prepared.len() == 2 { 2 } else { 1 };
                for (round, tx) in unmined[..rounds].iter().enumerate() {
                    match super::hardware_authority::await_authority(
                        db_path,
                        network,
                        tx,
                        &unmined[..round],
                        latest_height,
                    )
                    .await
                    {
                        Ok(()) => {}
                        Err(refusal) if refusal.is_retryable() => {
                            return Err(retryable_refusal(refusal))
                        }
                        Err(refusal) => {
                            return release_signed_pczt_operation_after_failure(
                                proposal,
                                final_refusal(refusal),
                            )
                        }
                    }
                }
            }
            let mut unsent_proposal = None;
            if newly_broadcasted == 0 {
                if let Some((proposal_id, send_flow_id)) = proposal {
                    if super::mark_proposal_broadcast_started(proposal_id, send_flow_id)? {
                        unsent_proposal = proposal;
                    }
                }
            }
            // Each round opens its own connection, which may see a different
            // branch. Check all remaining rounds before sending this one.
            let remaining = &unmined[newly_broadcasted as usize..];
            // A busy writer invalidates the preflight. Repeat discovery on the
            // same connection after waiting, without holding the wallet writer.
            let deadline = std::time::Instant::now() + super::hardware_authority::CATCH_UP_WAIT;
            let response = loop {
                // Do all discovery before dispatch reserves the SQLite writer.
                let check = ensure_pczt_submission_unexpired(
                    &transport,
                    lightwalletd_url,
                    network,
                    tip_scope,
                    ledger,
                    remaining,
                )
                .await;
                let response = match check {
                    Err(error) => Ok(Err(error)),
                    Ok((tip, info)) => {
                        observations[index] = info;
                        let transport = transport.clone();
                        super::hardware_authority::dispatch(
                            db_path,
                            network,
                            &item.extracted.tx,
                            earlier,
                            latest_height,
                            |dispatched| async move {
                                if tip > latest_height {
                                    super::hardware_authority::confirm_at_network_tip(
                                        db_path,
                                        network,
                                        batch,
                                        mined_rounds,
                                        tip,
                                    )
                                    .map_err(PcztSubmissionError::Authority)?;
                                }
                                tip_scope.ensure_current(|| false).map_err(|e| {
                                    PcztSubmissionError::TipUnavailable(e.to_string())
                                })?;
                                crate::wallet::sync_engine::send_transaction_signalling(
                                    transport,
                                    &item.extracted.raw_tx,
                                    dispatched,
                                )
                                .await
                                .map_err(PcztSubmissionError::Transport)
                            },
                        )
                        .await
                    }
                };
                match response {
                    Err(super::hardware_authority::DispatchRefusal::Unavailable(_))
                        if std::time::Instant::now() < deadline =>
                    {
                        tokio::time::sleep(super::hardware_authority::CATCH_UP_POLL).await;
                    }
                    other => break other,
                }
            };
            let attempt = match response
                // A refusal at the fresh tip is handled like one before it.
                .and_then(|sent| match sent {
                    Err(PcztSubmissionError::Authority(refusal)) => Err(refusal),
                    sent => Ok(sent),
                }) {
                Ok(Ok(response)) => {
                    match super::broadcast::send_response_rejection_error(&response) {
                        Some(error) if u32::from(item.extracted.tx.expiry_height()) == 0 => {
                            PcztBroadcastAttempt::DefiniteRejection(error)
                        }
                        Some(error) => PcztBroadcastAttempt::Rejected(error),
                        None => PcztBroadcastAttempt::Accepted,
                    }
                }
                Ok(Err(PcztSubmissionError::Transport(error))) => {
                    PcztBroadcastAttempt::TransportUnknown(error.to_string())
                }
                Ok(Err(PcztSubmissionError::Expired(notice))) => {
                    if newly_broadcasted == 0 {
                        return refuse_expired(notice);
                    }
                    break 'broadcast partial(notice);
                }
                Ok(Err(PcztSubmissionError::BranchUnconfirmed)) if newly_broadcasted == 0 => {
                    return Ok(pending_branch());
                }
                Ok(Err(PcztSubmissionError::BranchUnconfirmed)) => {
                    // TEX funding already left the wallet. Store that round and
                    // retain the signed pair so recovery can finish the payment.
                    break 'broadcast PcztBroadcastPlan {
                        status: StoreAndBroadcastPcztsResult::PENDING_BROADCAST,
                        notice: None,
                        persisted_prefix_len: index,
                        broadcasted_count: mined_count + newly_broadcasted,
                    };
                }
                Ok(Err(PcztSubmissionError::TipUnavailable(error))) => {
                    if newly_broadcasted == 0 {
                        return rpc_failure(error);
                    }
                    break 'broadcast retry_payment(BroadcastNotice::text(error));
                }
                Ok(Err(PcztSubmissionError::Authority(_))) => {
                    unreachable!("a fresh-tip refusal is mapped to a dispatch refusal")
                }
                // A block landed after the wait, or the wallet stayed too busy
                // to reserve. Nothing was sent, and the retained batch stays
                // retryable, or is released if the user cancels instead.
                Err(refusal)
                    if refusal.is_retryable() && newly_broadcasted == 0 && mined_count == 0 =>
                {
                    if let Some((proposal_id, send_flow_id)) = unsent_proposal {
                        super::clear_unsent_proposal_broadcast(proposal_id, send_flow_id);
                    }
                    return Err(retryable_refusal(refusal));
                }
                Err(refusal) if refusal.is_retryable() => {
                    break 'broadcast retry_payment(BroadcastNotice::text(refusal.to_string()));
                }
                // Refused for good with nothing sent: the batch fails whole.
                Err(refusal) if index == 0 && mined_count == 0 => {
                    PcztBroadcastAttempt::RouteUnavailable(final_refusal(refusal))
                }
                Err(error) => PcztBroadcastAttempt::RouteUnavailable(error.to_string().into()),
            };
            if matches!(attempt, PcztBroadcastAttempt::Accepted) {
                newly_broadcasted += 1;
            }
            // The funding route checked both rounds. Its observation covers
            // storage of the pending payment only. Sync rechecks before sending.
            if index == 0
                && total_count == 2
                && matches!(
                    attempt,
                    PcztBroadcastAttempt::Rejected(_) | PcztBroadcastAttempt::TransportUnknown(_)
                )
            {
                observations[1] = observations[0].clone();
            }
            match pczt_broadcast_step(index, prepared.len(), attempt) {
                PcztBroadcastStep::Continue => {}
                PcztBroadcastStep::Stop(mut plan) => {
                    plan.broadcasted_count = mined_count + newly_broadcasted;
                    if mined_count > 0
                        && plan.status == StoreAndBroadcastPcztsResult::BROADCAST_UNKNOWN
                    {
                        plan.status = StoreAndBroadcastPcztsResult::PARTIAL_BROADCAST;
                    }
                    break 'broadcast plan;
                }
                PcztBroadcastStep::Fail(error) if mined_count > 0 => {
                    break 'broadcast partial(BroadcastNotice::text(error.message));
                }
                PcztBroadcastStep::Fail(error) => {
                    return release_signed_pczt_operation_after_failure(proposal, error);
                }
            }
        }
        unreachable!("a non-empty PCZT set always yields a terminal broadcast plan");
    };

    let store_result: Result<(), String> = with_wallet_db_write_lock(
        "pczt.store_broadcast_pczts",
        || {
            let mut db = open_wallet_db(db_path, network)?;
            let primary_result = db.transactionally(|transactional_db| {
                for (index, item) in prepared
                    .iter()
                    .take(broadcast_plan.persisted_prefix_len)
                    .enumerate()
                {
                    if mined[index] {
                        continue;
                    }
                    let consensus_branch_id = *item.combined.global().consensus_branch_id();
                    let orchard_vk =
                        orchard_verifying_key_for_consensus_branch(consensus_branch_id);
                    let keys = sapling_vks.as_ref().map(|(spend, output)| (spend, output));
                    if let Some(info) = &observations[index] {
                        use zcash_client_backend::data_api::WalletWrite;

                        // The SDK checks this submission route's validated height
                        // against the wallet tip. Advance the scan queue in the
                        // same transaction as the payment. Never rewind newer sync
                        // progress or rewrite the server's observation.
                        let observed = u32::try_from(info.block_height)
                            .map_err(|e| AtomicPcztStoreError::Store(e.to_string()))?;
                        let tip = transactional_db
                            .chain_height()
                            .map_err(|e| AtomicPcztStoreError::Store(e.to_string()))?;
                        if tip.is_some_and(|height| u32::from(height) < observed) {
                            transactional_db
                                .update_chain_tip(observed.into())
                                .map_err(|e| AtomicPcztStoreError::Store(e.to_string()))?;
                        }
                        extract_and_store_transaction_from_pczt_on_branch::<
                            _,
                            zcash_client_sqlite::ReceivedNoteId,
                        >(
                            transactional_db,
                            &resolved.network,
                            info,
                            item.combined.clone(),
                            keys,
                            Some(&orchard_vk),
                        )
                    } else {
                        extract_and_store_transaction_from_pczt::<
                            _,
                            zcash_client_sqlite::ReceivedNoteId,
                        >(
                            transactional_db,
                            &resolved.network,
                            item.combined.clone(),
                            keys,
                            Some(&orchard_vk),
                        )
                    }
                    .map_err(|error| {
                        AtomicPcztStoreError::Store(format!(
                            "Store signed PCZT round {}: {error}",
                            index + 1
                        ))
                    })?;
                }
                Ok::<(), AtomicPcztStoreError>(())
            });
            if let Err(primary_error) = primary_result {
                log::warn!(
                    "keystone: atomic PCZT-aware storage failed after broadcast: {primary_error}. \
                 Falling back to chain-style transaction storage."
                );
                db.transactionally(|transactional_db| {
                for (index, item) in prepared
                    .iter()
                    .take(broadcast_plan.persisted_prefix_len)
                    .enumerate()
                {
                    if mined[index] {
                        continue;
                    }
                    if let Some(info) = &observations[index] {
                        let observed = u32::try_from(info.block_height)
                            .map_err(|e| AtomicPcztStoreError::Store(e.to_string()))?;
                        record_reviewed_recipients(transactional_db, network, item, observed.into())
                            .map_err(|e| AtomicPcztStoreError::Store(format!("Record reviewed recipient: {e}")))?;
                    }
                    decrypt_and_store_transaction(
                        &resolved.network,
                        transactional_db,
                        &item.extracted.tx,
                        None,
                    )
                    .map_err(|error| {
                        AtomicPcztStoreError::Store(format!(
                            "Fallback-store broadcast PCZT round {}: {error}",
                            index + 1
                        ))
                    })?;
                    // Chain-style storage does not say this wallet built
                    // the transaction. Without that, private status cannot
                    // tell a transaction that is not mined yet from a
                    // missing answer, and the sync fails on it.
                    record_creation_of_fallback_round(
                        transactional_db,
                        &network,
                        &item.extracted.tx,
                    )
                    .map_err(|error| {
                        AtomicPcztStoreError::Store(format!(
                            "Record creation of broadcast PCZT round {}: {error}",
                            index + 1
                        ))
                    })?;
                }
                Ok::<(), AtomicPcztStoreError>(())
            })
            .map_err(|fallback_error| {
                format!(
                    "Primary PCZT storage failed: {primary_error}. Fallback storage failed: {fallback_error}"
                )
            })?;
            }
            if ledger {
                restore_scanned_recipients(
                    db_path,
                    network,
                    &prepared[..broadcast_plan.persisted_prefix_len],
                )?;
            }
            Ok(())
        },
    );

    if let Err(storage_error) = store_result {
        // An uncertain recipient submission must not be acknowledged until
        // both rounds are saved. Keystone also needs the caller to keep the
        // pair on uncertain funding. Ledger records that outcome and the IDs
        // in its still-retryable checkpoint instead.
        if total_count == 2
            && broadcast_plan.persisted_prefix_len == 2
            && (broadcast_plan.status == StoreAndBroadcastPcztsResult::PARTIAL_BROADCAST
                || (proposal.is_some()
                    && broadcast_plan.status == StoreAndBroadcastPcztsResult::BROADCAST_UNKNOWN))
        {
            return Err(retry_after_recovery(
                BroadcastNotice::storage_failed(storage_error).sentence(),
            ));
        }
        let retain_error = proposal.and_then(|(proposal_id, send_flow_id)| {
            retain_stored_proposal_lock_until_expiry(proposal_id, send_flow_id).err()
        });
        let notices = broadcast_plan
            .notice
            .into_iter()
            .chain([BroadcastNotice::storage_failed(storage_error)])
            .chain(retain_error.map(BroadcastNotice::retention_failed))
            .collect::<Vec<_>>();
        return Ok(StoreAndBroadcastPcztsResult {
            txids: txids_joined,
            status: if broadcast_plan.broadcasted_count == total_count {
                StoreAndBroadcastPcztsResult::BROADCASTED_STORAGE_FAILED.to_string()
            } else {
                broadcast_plan.status.to_string()
            },
            broadcasted_count: broadcast_plan.broadcasted_count,
            total_count,
            message: broadcast_notice::english(&notices),
            notices,
        });
    }

    // The persisted transactions now own recovery, so the original
    // proposal input lock is no longer needed.
    if let Some((proposal_id, send_flow_id)) = proposal {
        if let Err(error) = finish_stored_proposal(proposal_id, send_flow_id, false) {
            log::warn!(
                "keystone: transactions stored but proposal lock bookkeeping failed: {error}"
            );
        }
    }

    let notices = broadcast_plan
        .notice
        .map(|notice| vec![notice, BroadcastNotice::stored_locally()])
        .unwrap_or_default();
    Ok(StoreAndBroadcastPcztsResult {
        txids: txids_joined,
        status: broadcast_plan.status.to_string(),
        broadcasted_count: broadcast_plan.broadcasted_count,
        total_count,
        message: broadcast_notice::english(&notices),
        notices,
    })
}

/// A compact signature response that could not be applied.
#[derive(Debug)]
pub(crate) enum SpendAuthSignatureError {
    /// A signature failed verification against its action's `rk`, so a key
    /// other than this account's produced it.
    Mismatch(String),
    /// The response is malformed, incomplete, or targets the wrong actions.
    Invalid(String),
}

impl From<SpendAuthSignatureError> for String {
    fn from(error: SpendAuthSignatureError) -> Self {
        match error {
            SpendAuthSignatureError::Mismatch(message)
            | SpendAuthSignatureError::Invalid(message) => message,
        }
    }
}

/// Applies externally-produced Orchard-protocol spend-authorization
/// signatures to a parsed PCZT.
///
/// This is deliberately proof-agnostic. For v6 transactions, `Signer::new`
/// uses the pre-authorization sighash, and
/// `Signer::apply_orchard_spend_auth_signature` verifies each signature
/// against the selected action's `rk` before storing it.
pub(super) fn apply_compact_orchard_spend_auth_signatures(
    pczt: pczt::Pczt,
    sigs: &[pczt::roles::signer::SpendAuthSignature],
) -> Result<pczt::Pczt, SpendAuthSignatureError> {
    use pczt::roles::signer::Signer;

    let mut signer = Signer::new(pczt)
        .map_err(|e| SpendAuthSignatureError::Invalid(format!("Create PCZT signer: {e:?}")))?;
    let mut seen_sigs = std::collections::HashSet::new();
    for action_sig in sigs {
        if !seen_sigs.insert((action_sig.value_pool(), action_sig.action_index())) {
            return Err(SpendAuthSignatureError::Invalid(format!(
                "Duplicate compact signature for pool {:?} action {}",
                action_sig.value_pool(),
                action_sig.action_index()
            )));
        }
        signer
            .apply_orchard_spend_auth_signature(action_sig)
            .map_err(|e| {
                let message = format!(
                    "Apply {:?} signature at action {}: {e:?}",
                    action_sig.value_pool(),
                    action_sig.action_index()
                );
                if is_invalid_external_signature(&e) {
                    SpendAuthSignatureError::Mismatch(message)
                } else {
                    SpendAuthSignatureError::Invalid(message)
                }
            })?;
    }

    Ok(signer.finish())
}

/// Only a signature that fails verification against the action's `rk` means
/// another key signed; a malformed action is an invalid response.
fn is_invalid_external_signature(error: &pczt::roles::signer::Error) -> bool {
    use orchard::pczt::SignerError::InvalidExternalSignature;
    use pczt::roles::signer::Error;

    matches!(
        error,
        Error::OrchardSign(InvalidExternalSignature)
            | Error::IronwoodSign(InvalidExternalSignature)
    )
}

/// Verifies a compact signature response against the wallet's unredacted,
/// IO-finalized base PCZT before any dependent transaction is broadcast.
///
/// The wallet-owned base has a useful invariant: the IO Finalizer has already
/// authorized true dummy spends, while real spends that require an external
/// signer still have no `spend_auth_sig`. Therefore `sigs` must contain exactly
/// one unique signature for every unsigned Orchard or Ironwood action and none
/// for an already-authorized dummy action. Every supplied signature is then
/// cryptographically verified by the upstream [`Signer`] role.
///
/// This does not require proofs, spend witnesses, or finalized v6 anchors. It
/// intentionally does not reverify the existing true-dummy signatures, which
/// were produced locally by the IO Finalizer and are not part of the device's
/// signing responsibility. The contract consequently requires the caller to
/// pass the wallet's own unmodified, unredacted base PCZT rather than the
/// signer-redacted transport copy.
///
/// [`Signer`]: pczt::roles::signer::Signer
pub(crate) fn preflight_orchard_spend_auth_signatures(
    base_pczt_bytes: &[u8],
    sigs: &[pczt::roles::signer::SpendAuthSignature],
) -> Result<(), String> {
    check_orchard_spend_auth_signatures(base_pczt_bytes, sigs).map_err(String::from)
}

/// [`preflight_orchard_spend_auth_signatures`] that keeps a key mismatch
/// distinguishable from a malformed response.
pub(crate) fn check_orchard_spend_auth_signatures(
    base_pczt_bytes: &[u8],
    sigs: &[pczt::roles::signer::SpendAuthSignature],
) -> Result<(), SpendAuthSignatureError> {
    let invalid = SpendAuthSignatureError::Invalid;
    let pczt = parse_payment_pczt(base_pczt_bytes).map_err(invalid)?;

    let required = unsigned_orchard_action_locations(&pczt);

    let mut provided = std::collections::HashSet::new();
    for action_sig in sigs {
        let location = (action_sig.value_pool(), action_sig.action_index());
        if !provided.insert(location) {
            return Err(invalid(format!(
                "Duplicate compact signature for pool {:?} action {}",
                action_sig.value_pool(),
                action_sig.action_index()
            )));
        }
        if !required.contains(&location) {
            return Err(invalid(format!(
                "Unexpected compact signature for pool {:?} action {}; the action is absent or already authorized",
                action_sig.value_pool(),
                action_sig.action_index()
            )));
        }
    }

    if provided.len() != required.len() {
        return Err(invalid(format!(
            "Missing {} required compact spend-authorization signature(s)",
            required.len() - provided.len()
        )));
    }

    apply_compact_orchard_spend_auth_signatures(pczt, sigs).map(|_| ())
}

fn unsigned_orchard_action_locations(
    pczt: &pczt::Pczt,
) -> std::collections::HashSet<(orchard::ValuePool, usize)> {
    pczt.orchard()
        .actions()
        .iter()
        .enumerate()
        .filter_map(|(action_index, action)| {
            action
                .spend()
                .spend_auth_sig()
                .is_none()
                .then_some((orchard::ValuePool::Orchard, action_index))
        })
        .chain(
            pczt.ironwood()
                .actions()
                .iter()
                .enumerate()
                .filter_map(|(action_index, action)| {
                    action
                        .spend()
                        .spend_auth_sig()
                        .is_none()
                        .then_some((orchard::ValuePool::Ironwood, action_index))
                }),
        )
        .collect()
}

/// Apply a compact, signatures-only response onto the wallet's own
/// proofs-PCZT, then finalize and extract the transaction — the wallet side of
/// the "signatures-only" round-trip.
///
/// This is the equivalent of [`prepare_signed_pczts`] for the compact
/// path: instead of receiving a full redacted signed PCZT back from the device
/// and combining it, the device returns only the produced spend-authorization
/// signatures (decoded into [`SpendAuthSignature`]s).
/// We load the proofs-PCZT the wallet already holds into the [`Signer`] role
/// and re-apply each signature by (pool, action index).
/// [`Signer::apply_orchard_spend_auth_signature`] verifies each signature
/// against the action before storing it, so an incorrect or mismatched
/// signature fails here rather than at broadcast. The finalize + extract tail
/// is shared with the full path via [`finalize_and_extract`], which guarantees
/// the two paths produce identical transaction bytes and txid.
///
/// `sigs` must be the decoded signatures for the single message whose
/// proofs-PCZT is passed in. Sapling params are only required when the PCZT
/// carries a non-empty Sapling bundle (see the module docstring); migration
/// PCZTs are Orchard/Ironwood-only and pass `None`.
///
/// [`SpendAuthSignature`]: pczt::roles::signer::SpendAuthSignature
/// [`Signer`]: pczt::roles::signer::Signer
pub(crate) fn apply_sigs_and_extract(
    pczt_with_proofs_bytes: &[u8],
    sigs: &[pczt::roles::signer::SpendAuthSignature],
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<ExtractedPcztTransaction, String> {
    let sapling_vks = load_sapling_verifying_keys(spend_params_path, output_params_path);

    let pczt = pczt::Pczt::parse(pczt_with_proofs_bytes)
        .map_err(|e| format!("Parse PCZT with proofs: {e:?}"))?;
    let signed = apply_compact_orchard_spend_auth_signatures(pczt, sigs)?;
    finalize_and_extract(signed, sapling_vks.as_ref())
}

/// Read the spend-authorization signatures out of a fully-signed PCZT as a
/// compact [`SpendAuthSignature`] list — the inverse of
/// [`apply_sigs_and_extract`]'s input.
///
/// This is the local-signing analogue of decoding a device's compact
/// `zcash-batch-sig-result`: the software migration path signs a base PCZT with the
/// USK and then needs only the produced signatures (not the whole signed PCZT)
/// to persist for later finalization, so the encrypted migration DB column
/// stores the same compact form the hardware path stores. Every Orchard and
/// Ironwood action whose spend carries a `spend_auth_sig` is emitted with its
/// pool and action index; actions without a signature are skipped.
///
/// [`SpendAuthSignature`]: pczt::roles::signer::SpendAuthSignature
pub(crate) fn extract_compact_sigs_from_signed_pczt(
    signed_pczt_bytes: &[u8],
) -> Result<Vec<pczt::roles::signer::SpendAuthSignature>, String> {
    let pczt =
        pczt::Pczt::parse(signed_pczt_bytes).map_err(|e| format!("Parse signed PCZT: {e:?}"))?;

    extract_compact_sigs_from_pczt(&pczt)
}

/// Extract only signatures for actions that were unsigned in `base_pczt_bytes`.
///
/// Locally signed PCZTs also contain the IO Finalizer's signatures for true
/// dummy padding spends. Those signatures are already present in the base and
/// are not part of the compact signer response persisted by migration flows.
pub(crate) fn extract_required_compact_sigs_from_signed_pczt(
    base_pczt_bytes: &[u8],
    signed_pczt_bytes: &[u8],
) -> Result<Vec<pczt::roles::signer::SpendAuthSignature>, String> {
    let base_pczt = pczt::Pczt::parse(base_pczt_bytes)
        .map_err(|e| format!("Parse base PCZT for compact signature extraction: {e:?}"))?;
    let required = unsigned_orchard_action_locations(&base_pczt);
    let mut sigs = extract_compact_sigs_from_signed_pczt(signed_pczt_bytes)?;
    sigs.retain(|sig| required.contains(&(sig.value_pool(), sig.action_index())));
    Ok(sigs)
}

/// Read and validate the compact spend-authorization signature list from an
/// already parsed signed PCZT.
pub(crate) fn extract_compact_sigs_from_pczt(
    signed_pczt: &pczt::Pczt,
) -> Result<Vec<pczt::roles::signer::SpendAuthSignature>, String> {
    let sigs = pczt::roles::signer::extract_orchard_spend_auth_signatures(signed_pczt);

    if sigs.is_empty() {
        return Err("Signed PCZT has no spend-authorization signatures".to_string());
    }
    Ok(sigs)
}

/// Why a dispatched PCZT broadcast did not return a send response.
pub(super) enum PcztSubmissionError {
    /// The Ledger checkpoint remains eligible for recovery on its original branch.
    BranchUnconfirmed,
    /// Inside the expiring-soon margin at the fresh tip; nothing was sent.
    Expired(BroadcastNotice),
    /// The fresh tip could not be read; nothing was sent.
    TipUnavailable(String),
    /// The transparent inputs were not authorized at the fresh tip; nothing
    /// was sent.
    Authority(DispatchRefusal),
    /// `SendTransaction` began, so the outcome is unknown.
    Transport(tonic::Status),
}

fn check_signed_branches(
    payment: zcash_client_backend::proto::PaymentBranch,
    txs: &[&Transaction],
    ledger: bool,
) -> Result<(), String> {
    if !ledger {
        payment
            .require_device_support()
            .map_err(|e| e.to_string())?;
    }
    // The height checks below handle known upgrades, including their retry
    // policy. Two IDs can select identical NU8 rules but sign different bytes.
    for tx in txs {
        let signed = tx.transaction_branch();
        if signed != payment.branch()
            && (signed.raw() != u32::from(signed.rules())
                || payment.require_device_support().is_err())
        {
            return Err("Payment branch changed. Review a new payment.".into());
        }
    }
    Ok(())
}

fn batch_precedes_upgrade(txs: &[&Transaction], pending: PendingUpgrade) -> bool {
    !txs.is_empty()
        && txs
            .iter()
            .all(|tx| pending.allows(tx.consensus_branch_id(), tx.expiry_height()))
}

/// Recheck the remaining rounds on the current submission connection after
/// waiting for authority and the wallet. A block may have landed meanwhile.
pub(super) async fn ensure_pczt_submission_unexpired(
    transport: &tonic::transport::Channel,
    lightwalletd_url: &str,
    network: WalletNetwork,
    tip_scope: TipRequestScope,
    ledger: bool,
    unmined: &[&Transaction],
) -> Result<
    (
        u64,
        Option<zcash_client_backend::proto::service::LightdInfo>,
    ),
    PcztSubmissionError,
> {
    let resolved = crate::wallet::sync_engine::resolve_send_network_with_client(
        &mut CompactTxStreamerClient::new(transport.clone()),
        lightwalletd_url,
        network,
        tip_scope,
        |pending| batch_precedes_upgrade(unmined, pending),
    )
    .await
    .map_err(|error| {
        PcztSubmissionError::TipUnavailable(format!(
            "Failed to read the chain tip before broadcast: {error}"
        ))
    })?;
    let height = u64::from(resolved.tip_height);
    for tx in unmined {
        let capped = resolved.payment.cap_expiry(tx.expiry_height());
        if capped != tx.expiry_height() {
            if let Some(error) = pczt_broadcast_expiry_error(
                &resolved.network,
                &tx.txid(),
                u32::from(capped),
                height,
            ) {
                return Err(PcztSubmissionError::Expired(error));
            }
        }
        if let Some(error) =
            pczt_fresh_submission_future_branch_error(&resolved.network, tx, height)
        {
            return Err(PcztSubmissionError::TipUnavailable(error));
        }
        if let Some(error) = pczt_broadcast_branch_and_expiry_error(&resolved.network, tx, height) {
            return Err(PcztSubmissionError::Expired(error));
        }
    }
    check_signed_branches(resolved.payment, unmined, ledger).map_err(|error| {
        if ledger {
            PcztSubmissionError::BranchUnconfirmed
        } else {
            PcztSubmissionError::TipUnavailable(error)
        }
    })?;
    if resolved.payment.require_device_support().is_ok() {
        return Ok((height, None));
    }
    // The SDK storage API needs the actual server reply. Confirm it still
    // agrees with the selection (including quorum and the expiry boundary).
    // Only Ledger reaches this point. If the read fails or a block lands
    // between reads, keep the signed payment even after TEX funding was sent.
    let mut info = crate::wallet::sync_engine::get_lightd_info(&mut CompactTxStreamerClient::new(
        transport.clone(),
    ))
    .await
    .map_err(|_| PcztSubmissionError::BranchUnconfirmed)?;
    tip_scope
        .ensure_current(|| false)
        .map_err(|_| PcztSubmissionError::BranchUnconfirmed)?;
    if network == WalletNetwork::Regtest && info.chain_name == "test" {
        info.chain_name = "regtest".into();
    }
    let current = info
        .payment_branch(&resolved.network, resolved.tip_height.into())
        .map_err(|_| PcztSubmissionError::BranchUnconfirmed)?;
    if current != resolved.payment {
        return Err(PcztSubmissionError::BranchUnconfirmed);
    }
    Ok((height, Some(info)))
}

/// Refuses to submit a signed transaction whose consensus branch is not yet
/// active at the server's fresh next block, so it is not broadcast into a node
/// rejection that would be retained as an ambiguous spend.
fn pczt_fresh_submission_future_branch_error<P: Parameters>(
    network: &P,
    tx: &Transaction,
    current_height: u64,
) -> Option<String> {
    use zcash_protocol::consensus::{BlockHeight, BranchId};

    let next_height = u32::try_from(current_height.saturating_add(1)).unwrap_or(u32::MAX);
    let expected_branch = BranchId::for_height(network, BlockHeight::from_u32(next_height));
    let tx_branch = tx.consensus_branch_id();
    if tx_branch != expected_branch
        && !crate::wallet::network::branch_precedes(tx_branch, expected_branch)
    {
        return Some(format!(
            "Transaction consensus branch ({tx_branch:?}) is not yet active at next block {next_height} (expected {expected_branch:?}); try again after activation or switch server"
        ));
    }
    None
}

/// Refuses a signed transaction whose consensus branch no longer matches the
/// active/pending branch at `current_height + 1`, or whose expiry (capped at
/// the branch boundary) would be rejected as expiring soon.
fn pczt_broadcast_branch_and_expiry_error<P: Parameters>(
    network: &P,
    tx: &Transaction,
    current_height: u64,
) -> Option<BroadcastNotice> {
    use crate::wallet::network_upgrade;
    use zcash_protocol::consensus::{BlockHeight, BranchId};

    let next_height = u32::try_from(current_height.saturating_add(1)).unwrap_or(u32::MAX);
    let expected_branch = BranchId::for_height(network, BlockHeight::from_u32(next_height));
    let tx_branch = tx.consensus_branch_id();
    let expiry_height = u32::from(tx.expiry_height());
    if crate::wallet::network::branch_precedes(tx_branch, expected_branch) {
        return Some(BroadcastNotice::expired(
            tx.txid().to_string(),
            expiry_height,
            current_height,
        ));
    }
    // Only cap at expected_branch's end when the tx belongs to expected_branch;
    // a newer-branch tx observed against a slightly stale cached tip (e.g. A-2)
    // must not be falsely expired before the fresh pre-send check runs.
    let effective_expiry = if tx_branch != expected_branch {
        expiry_height
    } else if expiry_height == 0 {
        network_upgrade::next_activation_after(network, BlockHeight::from_u32(next_height))
            .map_or(0, |next| {
                u32::from((next - 1).max(BlockHeight::from_u32(next_height)))
            })
    } else {
        u32::from(network_upgrade::cap_expiry_at_branch_end(
            network,
            BlockHeight::from_u32(next_height),
            BlockHeight::from_u32(expiry_height),
        ))
    };
    pczt_broadcast_expiry_error(network, &tx.txid(), effective_expiry, current_height)
}

/// Refuses a signed transaction nodes would reject as expiring soon. Device
/// approval can outlast the margin the PCZT was built with.
fn pczt_broadcast_expiry_error<P: Parameters>(
    network: &P,
    txid: &TxId,
    expiry_height: u32,
    current_height: u64,
) -> Option<BroadcastNotice> {
    use crate::wallet::network_upgrade;

    let next_height = current_height.saturating_add(1);
    if expiry_height == 0
        || next_height + u64::from(network_upgrade::TX_EXPIRING_SOON_BLOCKS)
            <= u64::from(expiry_height)
    {
        None
    } else if current_height < u64::from(expiry_height)
        && network_upgrade::crosses(network, expiry_height, expiry_height.saturating_add(1))
    {
        // Capped at the last block before an upgrade, which has not activated
        // yet. From then on it is plainly expired and can be rebuilt at once.
        Some(BroadcastNotice::text(network_upgrade::SEND_HOLD_MESSAGE))
    } else {
        Some(BroadcastNotice::expired(
            txid.to_string(),
            expiry_height,
            current_height,
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use zcash_client_backend::data_api::{WalletRead, WalletWrite};
    use zcash_protocol::consensus::BlockHeight;

    #[test]
    fn rejects_bonsai_before_preparing_keystone_signer_views() {
        let bytes = b"PCZT\x04\x00\x00\x00";
        let expected = "Keystone Bonsai signing is not supported";
        assert_eq!(
            prepare_pczt_for_keystone_batch(bytes).unwrap_err().message,
            expected
        );
        assert_eq!(redact_pczt_for_signer(bytes).unwrap_err(), expected);
        assert_eq!(redact_pczt_for_batch_signer(bytes).unwrap_err(), expected);
        assert_eq!(
            prepare_tex_pczt_for_keystone(bytes, WalletNetwork::Regtest, None).unwrap_err(),
            expected,
        );
    }

    fn expiry_message<P: Parameters>(
        network: &P,
        txid: &TxId,
        expiry_height: u32,
        current_height: u64,
    ) -> Option<String> {
        pczt_broadcast_expiry_error(network, txid, expiry_height, current_height)
            .map(|notice| notice.sentence())
    }

    #[tokio::test]
    async fn pczt_submission_rejects_pre_authority_transport_after_route_change() {
        use crate::network_privacy;
        use zcash_primitives::transaction::{Authorized, TransactionData, TxVersion};
        use zcash_protocol::consensus::BranchId;

        let _route = network_privacy::test_route_policy::lock_route_policy();
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_with(
            Vec::new(),
            3_000_000,
            |_| {},
        )
        .await;
        let scope = TipRequestScope::capture();
        let transport = crate::wallet::sync_engine::open_isolated_lwd_transport(&server.url)
            .await
            .unwrap();
        crate::wallet::sync_engine::latest_block_for_transaction_with_client(
            &mut CompactTxStreamerClient::new(transport.clone()),
            &server.url,
            WalletNetwork::Main,
            scope,
        )
        .await
        .unwrap();
        let tx = TransactionData::<Authorized>::from_parts(
            TxVersion::V5,
            BranchId::Nu5,
            0,
            BlockHeight::from_u32(3_001_000),
            None,
            None,
            None,
            None,
        )
        .freeze()
        .unwrap();

        // Authority/device approval may yield while the route changes. The
        // final check must use the scope captured before opening the channel.
        network_privacy::begin_tor_enable();
        network_privacy::disable_tor();
        let error = ensure_pczt_submission_unexpired(
            &transport,
            &server.url,
            WalletNetwork::Main,
            scope,
            false,
            &[&tx],
        )
        .await
        .unwrap_err();
        match error {
            PcztSubmissionError::TipUnavailable(message) => {
                assert!(message.contains("tip request route changed"), "{message}");
            }
            _ => panic!("old transport must fail as a route error before submission"),
        }
        assert_eq!(server.count("/GetLatestBlock"), 1);
        assert_eq!(server.count("/SendTransaction"), 0);
    }

    #[cfg(feature = "bonsai-hardware")]
    #[tokio::test]
    async fn ledger_storage_uses_the_submission_routes_exact_branch() {
        use crate::wallet::{network, sync_engine};
        use zcash_primitives::transaction::{
            Authorized, TransactionBranch, TransactionData, TxVersion,
        };

        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        network::configure_regtest_nu6_3_activation_height(2).unwrap();
        network::configure_regtest_nu7_activation_height(2).unwrap();
        network::configure_bonsai(2, 5).unwrap();
        let server = sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
        let branch = TransactionBranch::compatible_nu8(0x12345678).unwrap();
        *server.pq_branch.lock().unwrap() = branch.raw();
        let tx = TransactionData::<Authorized>::from_parts_on_branch(
            TxVersion::V6,
            branch,
            0,
            60.into(),
            None,
            None,
            None,
            None,
        )
        .unwrap()
        .freeze()
        .unwrap();
        let transport = sync_engine::open_isolated_lwd_transport(&server.url)
            .await
            .unwrap();
        let txs = [&tx];
        let check = || {
            ensure_pczt_submission_unexpired(
                &transport,
                &server.url,
                WalletNetwork::Regtest,
                TipRequestScope::capture(),
                true,
                &txs,
            )
        };
        let Ok((_, Some(info))) = check().await else {
            panic!("matching Ledger payment must retain its submission metadata");
        };
        assert_eq!(info.consensus_branch_id, "12345678");
        assert_eq!(info.block_height, 20);
        *server.pq_branch.lock().unwrap() = branch.raw() + 1;
        assert!(matches!(
            check().await,
            Err(PcztSubmissionError::BranchUnconfirmed)
        ));
        assert_eq!(server.count("/SendTransaction"), 0);
    }

    #[test]
    fn pczt_broadcast_requires_every_ledger_signature_to_match_the_live_id() {
        use zcash_client_backend::proto::service::LightdInfo;
        use zcash_primitives::transaction::{Authorized, TransactionData, TxVersion};
        let tip = 3_685_010u32;
        let select = |id: u32| {
            LightdInfo {
                chain_name: "main".into(),
                block_height: tip.into(),
                consensus_branch_id: format!("{id:08x}"),
                ..Default::default()
            }
            .payment_branch(&WalletNetwork::Main, tip.into())
            .unwrap()
        };
        let live = select(0x12345678);
        let other = select(0x12345679);
        let signed = |branch| {
            TransactionData::<Authorized>::from_parts_on_branch(
                TxVersion::V6,
                branch,
                0,
                (tip + 40).into(),
                None,
                None,
                None,
                None,
            )
            .unwrap()
            .freeze()
            .unwrap()
        };
        let tx = signed(live.branch());
        let stale = signed(other.branch());
        assert!(check_signed_branches(live, &[&tx], true).is_ok());
        assert!(check_signed_branches(live, &[&tx], false).is_err());
        assert!(check_signed_branches(live, &[&tx, &stale], true).is_err());
        assert!(check_signed_branches(other, &[&tx], true).is_err());
        assert!(check_signed_branches(
            select(zcash_protocol::consensus::BranchId::Nu8.into()),
            &[&tx],
            true
        )
        .is_err());
    }

    #[test]
    fn pczt_broadcast_rejects_stale_branch_and_holds_uncapped_tx_near_runtime_upgrade() {
        use zcash_primitives::transaction::{Authorized, TransactionData, TxVersion};
        use zcash_protocol::consensus::BranchId;

        let tip = 3_500_000u32;
        let tx = TransactionData::<Authorized>::from_parts(
            TxVersion::V5,
            BranchId::Nu6_3,
            0,
            BlockHeight::from_u32(tip + 40),
            None,
            None,
            None,
            None,
        )
        .freeze()
        .unwrap();

        // Active runtime NU7 rejects a tx signed on NU6.3 with the localized expired notice.
        let active_nu7 = crate::wallet::network::RuntimeNetwork::with_upgrade_activation(
            WalletNetwork::Main,
            zcash_protocol::consensus::NetworkUpgrade::Nu7,
            BlockHeight::from_u32(3_428_144),
        );
        let notice =
            pczt_broadcast_branch_and_expiry_error(&active_nu7, &tx, u64::from(tip)).unwrap();
        assert_eq!(notice.kind, "expired");

        // Pending runtime NU7 two blocks ahead holds an uncapped NU6.3 tx.
        let pending_nu7 = crate::wallet::network::RuntimeNetwork::with_upgrade_activation(
            WalletNetwork::Main,
            zcash_protocol::consensus::NetworkUpgrade::Nu7,
            BlockHeight::from_u32(tip + 2),
        );
        let notice =
            pczt_broadcast_branch_and_expiry_error(&pending_nu7, &tx, u64::from(tip)).unwrap();
        assert_eq!(
            notice.sentence(),
            crate::wallet::network_upgrade::SEND_HOLD_MESSAGE
        );

        // Pending runtime NU7 well outside the hold window still allows broadcast.
        let distant_nu7 = crate::wallet::network::RuntimeNetwork::with_upgrade_activation(
            WalletNetwork::Main,
            zcash_protocol::consensus::NetworkUpgrade::Nu7,
            BlockHeight::from_u32(tip + 20),
        );
        assert!(
            pczt_broadcast_branch_and_expiry_error(&distant_nu7, &tx, u64::from(tip)).is_none()
        );

        // Zero-expiry tx is also held when an upgrade is imminent.
        let zero_expiry_tx = TransactionData::<Authorized>::from_parts(
            TxVersion::V5,
            BranchId::Nu6_3,
            0,
            BlockHeight::from_u32(0),
            None,
            None,
            None,
            None,
        )
        .freeze()
        .unwrap();
        let notice =
            pczt_broadcast_branch_and_expiry_error(&pending_nu7, &zero_expiry_tx, u64::from(tip))
                .unwrap();
        assert_eq!(
            notice.sentence(),
            crate::wallet::network_upgrade::SEND_HOLD_MESSAGE
        );

        // Newer-branch tx (NU7) checked against a slightly stale cached tip (A - 2)
        // is not falsely expired or capped at the old branch boundary.
        let newer_branch_tx = TransactionData::<Authorized>::from_parts(
            TxVersion::V5,
            BranchId::Nu7,
            0,
            BlockHeight::from_u32(tip + 40),
            None,
            None,
            None,
            None,
        )
        .freeze()
        .unwrap();
        assert!(pczt_broadcast_branch_and_expiry_error(
            &pending_nu7,
            &newer_branch_tx,
            u64::from(tip)
        )
        .is_none());
        // The fresh pre-submission check must refuse that future-branch tx
        // before calling SendTransaction.
        assert!(pczt_fresh_submission_future_branch_error(
            &pending_nu7,
            &newer_branch_tx,
            u64::from(tip)
        )
        .is_some());
        assert!(pczt_fresh_submission_future_branch_error(
            &pending_nu7,
            &newer_branch_tx,
            u64::from(tip + 1)
        )
        .is_none());
    }

    #[tokio::test]
    async fn pczt_fresh_submission_refuses_future_branch_before_broadcast() {
        use crate::network_privacy;
        use zcash_primitives::transaction::{Authorized, TransactionData, TxVersion};
        use zcash_protocol::consensus::BranchId;

        let _route = network_privacy::test_route_policy::lock_route_policy();
        let tip = 3_600_000u32;
        let server =
            crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_broadcast(u64::from(tip))
                .await;
        let scope = TipRequestScope::capture();
        let transport = crate::wallet::sync_engine::open_isolated_lwd_transport(&server.url)
            .await
            .unwrap();
        let signed = |branch, expiry| {
            TransactionData::<Authorized>::from_parts(
                TxVersion::V5,
                branch,
                0,
                BlockHeight::from_u32(expiry),
                None,
                None,
                None,
                None,
            )
            .freeze()
            .unwrap()
        };
        let first = signed(BranchId::Nu7, tip + 40);
        let nu8_tx = signed(BranchId::Nu8, tip + 40);
        let pending = PendingUpgrade::for_test(WalletNetwork::Main, tip, tip + 50);
        assert!(batch_precedes_upgrade(&[&first], pending));
        for expiry in [0, tip + 50, tip + 51] {
            let later = signed(BranchId::Nu7, expiry);
            assert!(!batch_precedes_upgrade(&[&first, &later], pending));
        }
        assert!(!batch_precedes_upgrade(&[&first, &nu8_tx], pending));

        let error = ensure_pczt_submission_unexpired(
            &transport,
            &server.url,
            WalletNetwork::Main,
            scope,
            false,
            &[&first, &nu8_tx],
        )
        .await
        .unwrap_err();
        match error {
            PcztSubmissionError::TipUnavailable(message) => {
                assert!(message.contains("not yet active"), "{message}");
            }
            _ => panic!("future-branch tx must be refused before broadcast"),
        }
    }

    #[test]
    fn tex_ephemeral_output_selection_uses_wallet_scope_not_value_alone() {
        let expected_value = zcash_protocol::value::Zatoshis::const_from_u64(50_000);
        let ordinary_address = TransparentAddress::PublicKeyHash([1; 20]);
        let ephemeral_address = TransparentAddress::PublicKeyHash([2; 20]);
        let outputs = vec![
            TxOut::new(expected_value, ordinary_address.script().into()),
            TxOut::new(expected_value, ephemeral_address.script().into()),
        ];

        let selected = tex_ephemeral_output_index(&outputs, expected_value, |address| {
            Ok(if address == &ephemeral_address {
                Some(TransparentKeyScope::EPHEMERAL)
            } else {
                Some(TransparentKeyScope::EXTERNAL)
            })
        })
        .unwrap();

        assert_eq!(selected, 1);
    }

    #[test]
    fn tex_keystone_signer_view_normalizes_transparent_output_metadata() {
        use ::transparent::keys::{AccountPrivKey, IncomingViewingKey, NonHardenedChildIndex};
        use pczt::roles::{creator::Creator, io_finalizer::IoFinalizer, updater::Updater};
        use zcash_primitives::transaction::{
            builder::{BuildConfig, Builder},
            fees::zip317,
        };

        let network = WalletNetwork::Main;
        let seed = [7u8; 32];
        let account = AccountPrivKey::from_seed(&network, &seed, zip32::AccountId::ZERO).unwrap();
        let account_pubkey = account.to_account_pubkey();
        let (source_address, source_index) = account_pubkey
            .derive_external_ivk()
            .unwrap()
            .default_address();
        let source_pubkey = account_pubkey
            .derive_address_pubkey(TransparentKeyScope::EXTERNAL, source_index)
            .unwrap();
        let ephemeral_index = NonHardenedChildIndex::ZERO;
        let ephemeral_address = account_pubkey
            .derive_ephemeral_ivk()
            .unwrap()
            .derive_ephemeral_address(ephemeral_index)
            .unwrap();
        let ephemeral_pubkey = account_pubkey
            .derive_address_pubkey(TransparentKeyScope::EPHEMERAL, ephemeral_index)
            .unwrap()
            .serialize();

        let coin = TxOut::new(
            zcash_protocol::value::Zatoshis::const_from_u64(1_000_000),
            source_address.script().into(),
        );
        let mut builder = Builder::new(
            network,
            10_000_000.into(),
            BuildConfig::Standard {
                sapling_anchor: None,
                orchard_anchor: None,
                ironwood_anchor: None,
                orchard_padding: BundlePadding::DEFAULT,
                ironwood_padding: BundlePadding::DEFAULT,
            },
        );
        builder
            .add_transparent_p2pkh_input(source_pubkey, OutPoint::new([1; 32], 0), coin)
            .unwrap();
        builder
            .add_transparent_output(
                &ephemeral_address,
                zcash_protocol::value::Zatoshis::const_from_u64(990_000),
            )
            .unwrap();
        let zcash_primitives::transaction::builder::PcztResult { pczt_parts, .. } = builder
            .build_for_pczt(
                voting_crypto_deps::rand::rngs::OsRng,
                &zip317::FeeRule::standard(),
            )
            .unwrap();
        let base = IoFinalizer::new(Creator::build_from_parts(pczt_parts).unwrap())
            .finalize_io()
            .unwrap();
        let base_bytes = base.clone().serialize().unwrap();

        let seed_fingerprint = [8u8; 32];
        let hardened = 1 << 31;
        let path = vec![
            44 | hardened,
            133 | hardened,
            hardened,
            2,
            ephemeral_index.index(),
        ];
        let derivation =
            transparent::pczt::Bip32Derivation::parse(seed_fingerprint, path.clone()).unwrap();
        let first_signer = prepare_tex_pczt_for_keystone(
            &base_bytes,
            network,
            Some((0, ephemeral_pubkey, derivation)),
        )
        .unwrap();
        let expected_t_address = match ephemeral_address {
            TransparentAddress::PublicKeyHash(hash) => {
                ZcashAddress::from_transparent_p2pkh(network.network_type(), hash).encode()
            }
            TransparentAddress::ScriptHash(_) => unreachable!(),
        };
        pczt::roles::verifier::Verifier::new(pczt::Pczt::parse(&first_signer).unwrap())
            .with_transparent::<Infallible, _>(|bundle| {
                let output = &bundle.outputs()[0];
                assert_eq!(
                    output.user_address().as_deref(),
                    Some(expected_t_address.as_str())
                );
                let stored = output.bip32_derivation().get(&ephemeral_pubkey).unwrap();
                assert_eq!(stored.seed_fingerprint(), &seed_fingerprint);
                assert_eq!(
                    stored
                        .derivation_path()
                        .iter()
                        .map(|child| child.index() | u32::from(child.is_hardened()) * hardened)
                        .collect::<Vec<_>>(),
                    path
                );
                Ok(())
            })
            .unwrap();

        let tex_address = match ephemeral_address {
            TransparentAddress::PublicKeyHash(hash) => {
                ZcashAddress::from_tex(network.network_type(), hash).encode()
            }
            TransparentAddress::ScriptHash(_) => unreachable!(),
        };
        let tex_base = Updater::new(base)
            .update_transparent_with(|mut updater| {
                updater.update_output_with(0, |mut output| {
                    output.set_user_address(tex_address.clone());
                    Ok(())
                })
            })
            .unwrap()
            .finish()
            .serialize()
            .unwrap();
        let second_signer = prepare_tex_pczt_for_keystone(&tex_base, network, None).unwrap();
        pczt::roles::verifier::Verifier::new(pczt::Pczt::parse(&second_signer).unwrap())
            .with_transparent::<Infallible, _>(|bundle| {
                assert_eq!(
                    bundle.outputs()[0].user_address().as_deref(),
                    Some(expected_t_address.as_str())
                );
                Ok(())
            })
            .unwrap();

        let combined = combine_pczts(&tex_base, &second_signer).unwrap();
        assert_eq!(
            combined.transparent().outputs()[0]
                .user_address()
                .as_deref(),
            Some(tex_address.as_str())
        );
    }

    #[test]
    fn only_a_refusal_that_can_clear_keeps_the_signature() {
        let catching_up = retryable_refusal(DispatchRefusal::CatchingUp(
            "Transparent broadcast authority unavailable".into(),
        ));
        // Dart offers to retry the same signature only for this code.
        assert_eq!(catching_up.code, Some(FailureCode::RetryAfterRecovery));
        // A wallet too busy to reserve decided nothing about the transaction.
        let busy = retryable_refusal(DispatchRefusal::Unavailable(
            "Reserve transparent broadcast authority: database is locked".into(),
        ));
        assert_eq!(busy.code, Some(FailureCode::RetryAfterRecovery));
        let refused = retryable_refusal(DispatchRefusal::Refused(
            "Transparent broadcast authority unavailable".into(),
        ));
        assert_eq!(refused.code, None, "{refused}");
        // The message is for people only; it carries no marker.
        assert!(!catching_up.message.contains("retryable"), "{catching_up}");
    }

    #[test]
    fn pczt_single_rejection_is_kept_like_an_unknown_result() {
        let step =
            pczt_broadcast_step(0, 1, PcztBroadcastAttempt::Rejected("rejected".to_string()));

        assert_eq!(
            step,
            pczt_broadcast_step(
                0,
                1,
                PcztBroadcastAttempt::TransportUnknown("rejected".to_string()),
            )
        );
        let PcztBroadcastStep::Stop(plan) = step else {
            panic!("a rejected single transaction must be kept");
        };
        assert_eq!(plan.persisted_prefix_len, 1);
        assert_eq!(plan.broadcasted_count, 0);
        assert_eq!(plan.status, StoreAndBroadcastPcztsResult::BROADCAST_UNKNOWN);
    }

    #[test]
    fn tex_funding_rejection_keeps_the_payment_without_claiming_submission() {
        let step =
            pczt_broadcast_step(0, 2, PcztBroadcastAttempt::Rejected("rejected".to_string()));

        let PcztBroadcastStep::Stop(plan) = step else {
            panic!("the signed TEX pair must be retained");
        };
        assert_eq!(plan.persisted_prefix_len, 2);
        assert_eq!(plan.broadcasted_count, 0);
        assert_eq!(plan.status, StoreAndBroadcastPcztsResult::BROADCAST_UNKNOWN);
    }

    #[test]
    fn pczt_longer_set_first_rejection_is_kept_like_an_unknown_result() {
        // Only a two-round set is a validated TEX pair.
        let step =
            pczt_broadcast_step(0, 3, PcztBroadcastAttempt::Rejected("rejected".to_string()));

        let PcztBroadcastStep::Stop(plan) = step else {
            panic!("a rejected first submission outside a TEX pair must be kept");
        };
        assert_eq!(plan.persisted_prefix_len, 1);
        assert_eq!(plan.status, StoreAndBroadcastPcztsResult::BROADCAST_UNKNOWN);
    }

    #[test]
    fn pczt_single_rejection_without_expiry_never_persists() {
        let step = pczt_broadcast_step(
            0,
            1,
            PcztBroadcastAttempt::DefiniteRejection("rejected".to_string()),
        );

        assert_eq!(step, PcztBroadcastStep::Fail("rejected".into()));
    }

    #[test]
    fn pczt_set_child_rejection_is_kept_like_an_unknown_result() {
        let step =
            pczt_broadcast_step(1, 2, PcztBroadcastAttempt::Rejected("rejected".to_string()));

        assert_eq!(
            step,
            pczt_broadcast_step(
                1,
                2,
                PcztBroadcastAttempt::TransportUnknown("rejected".to_string()),
            )
        );
        let PcztBroadcastStep::Stop(plan) = step else {
            panic!("child rejection must stop with a partial-broadcast plan");
        };
        assert_eq!(plan.persisted_prefix_len, 2);
        assert_eq!(plan.broadcasted_count, 1);
        assert_eq!(plan.status, StoreAndBroadcastPcztsResult::PARTIAL_BROADCAST);
    }

    #[test]
    fn pczt_set_child_rejection_without_expiry_persists_only_accepted_parent() {
        let step = pczt_broadcast_step(
            1,
            2,
            PcztBroadcastAttempt::DefiniteRejection("rejected".to_string()),
        );

        let PcztBroadcastStep::Stop(plan) = step else {
            panic!("child rejection must stop with a partial-broadcast plan");
        };
        assert_eq!(plan.persisted_prefix_len, 1);
        assert_eq!(plan.broadcasted_count, 1);
        assert_eq!(plan.status, StoreAndBroadcastPcztsResult::PARTIAL_BROADCAST);
    }

    #[test]
    fn tex_funding_transport_failure_keeps_both_rounds() {
        let step = pczt_broadcast_step(
            0,
            2,
            PcztBroadcastAttempt::TransportUnknown("deadline".to_string()),
        );

        let PcztBroadcastStep::Stop(plan) = step else {
            panic!("ambiguous broadcast must stop with a recovery plan");
        };
        assert_eq!(plan.persisted_prefix_len, 2);
        assert_eq!(plan.broadcasted_count, 0);
        assert_eq!(plan.status, StoreAndBroadcastPcztsResult::BROADCAST_UNKNOWN);
    }

    #[test]
    fn outer_wallet_transaction_rolls_back_prior_write_on_later_error() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path = db_path.to_str().unwrap();
        let phrase = crate::wallet::keys::generate_mnemonic();
        let seed = crate::wallet::keys::mnemonic_to_seed(&phrase).unwrap();
        crate::wallet::keys::init_db_and_create_account(
            db_path,
            WalletNetwork::Regtest,
            &seed,
            Some(100),
            "test",
        )
        .unwrap();

        let mut db = open_wallet_db(db_path, WalletNetwork::Regtest).unwrap();
        db.update_chain_tip(BlockHeight::from_u32(110)).unwrap();
        let result = db.transactionally(|transactional_db| {
            // Exercise a prior wallet write inside the same outer WalletDb
            // transaction primitive used by the production PCZT store loop.
            transactional_db
                .update_chain_tip(BlockHeight::from_u32(120))
                .map_err(|error| AtomicPcztStoreError::Store(error.to_string()))?;
            // A later store error must roll back the earlier wallet write.
            Err::<(), AtomicPcztStoreError>(AtomicPcztStoreError::Store(
                "forced second-round store failure".to_string(),
            ))
        });
        assert!(result.is_err());
        assert_eq!(db.chain_height().unwrap(), Some(BlockHeight::from_u32(110)));
    }

    /// A hardware round kept through chain-style storage still records that
    /// this wallet built it, so its private status lookup carries a creation
    /// bound: without one, a transaction that is not mined yet fails the sync.
    #[test]
    fn a_fallback_stored_round_keeps_a_creation_bound() {
        use zcash_client_backend::data_api::status::{
            TransactionStatusMode, TransactionStatusRead, TransactionStatusWork,
        };
        use zcash_client_backend::data_api::wallet::decrypt_and_store_transaction;
        use zcash_primitives::transaction::{Authorized, TransactionData, TxVersion};
        use zcash_protocol::consensus::BranchId;

        let network = WalletNetwork::Regtest;
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path = db_path.to_str().unwrap();
        let seed = crate::wallet::keys::mnemonic_to_seed(&crate::wallet::keys::generate_mnemonic())
            .unwrap();
        crate::wallet::keys::init_db_and_create_account(db_path, network, &seed, Some(100), "test")
            .unwrap();
        let mut db = open_wallet_db(db_path, network).unwrap();
        db.update_chain_tip(BlockHeight::from_u32(110)).unwrap();
        db.set_status_mode(TransactionStatusMode::Private);

        let tx_expiring_at = |expiry| {
            TransactionData::<Authorized>::from_parts(
                TxVersion::V5,
                BranchId::Nu5,
                0,
                BlockHeight::from_u32(expiry),
                None,
                None,
                None,
                None,
            )
            .freeze()
            .unwrap()
        };
        let bound = |db: &crate::wallet::sync::WalletDatabase, txid| match db
            .transaction_status_work_for(txid)
            .unwrap()
        {
            TransactionStatusWork::Private(request) => request.earliest_possible_inclusion(),
            TransactionStatusWork::Public(_) => panic!("status work is private"),
        };

        let tx = tx_expiring_at(150);
        let expected = earliest_inclusion_bound(&network, &tx).unwrap();
        assert!(expected < tx.expiry_height());
        decrypt_and_store_transaction(&network, &mut db, &tx, None).unwrap();
        assert_eq!(bound(&db, tx.txid()), None, "chain-style storage alone");
        record_creation_of_fallback_round(&mut db, &network, &tx).unwrap();
        let recorded = bound(&db, tx.txid()).expect("a creation bound");
        assert!(recorded <= expected);

        // Without an expiry height nothing bounds when it was built.
        let unbounded = tx_expiring_at(0);
        assert_eq!(earliest_inclusion_bound(&network, &unbounded), None);
        decrypt_and_store_transaction(&network, &mut db, &unbounded, None).unwrap();
        record_creation_of_fallback_round(&mut db, &network, &unbounded).unwrap();
        assert_eq!(bound(&db, unbounded.txid()), None);
    }

    #[test]
    fn orchard_circuit_version_follows_consensus_branch() {
        use zcash_protocol::consensus::BranchId;

        // Branches at or before NU6.2 verify the Orchard pool under the
        // fixed post-NU6.2 circuit. NU6.2 matches the crate's own bundle-format
        // mapping; earlier branches deliberately do NOT (the crate maps them to
        // the insecure pre-NU6.2 format, which the wallet never proves with).
        assert_eq!(
            orchard_circuit_version_for_consensus_branch(u32::from(BranchId::Nu6_2)),
            orchard::bundle::BundleVersion::orchard_v2().circuit_version(),
        );
        assert_eq!(
            orchard_circuit_version_for_consensus_branch(u32::from(BranchId::Nu6_1)),
            orchard::circuit::OrchardCircuitVersion::FixedPostNu6_2,
        );
        assert_eq!(
            orchard_circuit_version_for_consensus_branch(u32::from(BranchId::Nu5)),
            orchard::circuit::OrchardCircuitVersion::FixedPostNu6_2,
        );

        // NU6.3 selects the post-NU6.3 circuit from the branch alone — the tx
        // version is not consulted, so a post-activation legacy-V5 PCZT gets
        // the same keys as a V6 one (both carry `orchard_v3`-format bundles).
        assert_eq!(
            orchard_circuit_version_for_consensus_branch(u32::from(BranchId::Nu6_3)),
            orchard::bundle::BundleVersion::orchard_v3().circuit_version(),
        );

        // NU7 keeps Orchard protocol V3, so it must not fall back to the
        // legacy circuit.
        assert_eq!(
            orchard_circuit_version_for_consensus_branch(u32::from(BranchId::Nu7)),
            orchard::bundle::BundleVersion::orchard_v3().circuit_version(),
        );
    }

    #[test]
    fn prepared_commitment_warmup_is_single_flight_over_the_builder_key() {
        use std::sync::{
            atomic::{AtomicBool, AtomicUsize, Ordering},
            Barrier,
        };

        const CALLERS: usize = 8;
        let started = AtomicBool::new(false);
        let spawn_calls = AtomicUsize::new(0);
        let barrier = Barrier::new(CALLERS);
        std::thread::scope(|scope| {
            for _ in 0..CALLERS {
                scope.spawn(|| {
                    barrier.wait();
                    start_ironwood_prepared_commitment_warmup_with(&started, |task| {
                        spawn_calls.fetch_add(1, Ordering::Relaxed);
                        task();
                        Ok(())
                    });
                });
            }
        });
        start_ironwood_prepared_commitment_warmup_with(&started, |_| {
            panic!("prepared commitment warm-up scheduled more than once")
        });
        assert_eq!(spawn_calls.load(Ordering::Relaxed), 1);

        let builder_key = cached_orchard_proving_key(ironwood_orchard_circuit_version()).unwrap();
        assert!(std::ptr::eq(ironwood_orchard_proving_key(), builder_key));
        assert!(builder_key.prepare_proving());
    }

    #[test]
    fn historical_orchard_proving_returns_an_error() {
        let error = orchard_proving_key_for_consensus_branch(u32::from(
            zcash_protocol::consensus::BranchId::Nu6_2,
        ))
        .unwrap_err();
        assert!(error.contains("Orchard proving circuit is unsupported"));
    }

    #[test]
    fn prepared_commitment_warmup_retries_after_spawn_failure() {
        use std::sync::atomic::{AtomicBool, Ordering};

        let started = AtomicBool::new(false);
        start_ironwood_prepared_commitment_warmup_with(&started, |_| {
            Err(std::io::Error::other("simulated spawn failure"))
        });
        assert!(!started.load(Ordering::Acquire));

        start_ironwood_prepared_commitment_warmup_with(&started, |_| Ok(()));
        assert!(started.load(Ordering::Acquire));
    }

    #[test]
    fn pczt_broadcast_expiry_allows_no_expiry() {
        let txid = TxId::from_bytes([0; 32]);

        assert!(expiry_message(&WalletNetwork::Test, &txid, 0, 500).is_none());
    }

    #[test]
    fn pczt_broadcast_expiry_allows_unexpired_tx() {
        let txid = TxId::from_bytes([0; 32]);

        // The next block is 501; nodes take a transaction expiring at 504.
        assert!(expiry_message(&WalletNetwork::Test, &txid, 504, 500).is_none());
    }

    #[test]
    fn pczt_broadcast_expiry_rejects_expired_tx() {
        let txid = TxId::from_bytes([0; 32]);

        let err = expiry_message(&WalletNetwork::Test, &txid, 500, 500).unwrap();

        assert!(err.contains("expired before broadcast"));
        assert!(err.contains("expiry height 500"));
        assert!(err.contains("current chain height 500"));
    }

    #[test]
    fn pczt_broadcast_expiry_rejects_tx_expiring_soon() {
        let txid = TxId::from_bytes([0; 32]);

        let err = expiry_message(&WalletNetwork::Test, &txid, 503, 500).unwrap();

        assert!(err.contains("expired before broadcast"));
    }

    /// The pre-broadcast check at each tip for a PCZT built five blocks
    /// before NU7, whose expiry is capped at the last old-branch block.
    #[test]
    fn pczt_broadcast_expiry_by_tip_around_the_upgrade() {
        use zcash_protocol::consensus::NetworkUpgrade;

        let network = WalletNetwork::Test;
        let txid = TxId::from_bytes([0; 32]);
        let a = u32::from(network.activation_height(NetworkUpgrade::Nu7).unwrap());
        let hold = crate::wallet::network_upgrade::SEND_HOLD_MESSAGE;
        for (tip, expected) in [
            (a - 6, None),
            (a - 5, None),
            (a - 4, Some(hold)),
            (a - 3, Some(hold)),
            (a - 2, Some(hold)),
            (a - 1, Some("expired before broadcast")),
            (a, Some("expired before broadcast")),
        ] {
            let error = expiry_message(&network, &txid, a - 1, u64::from(tip));
            match expected {
                None => assert!(error.is_none(), "tip A-{}: {error:?}", a - tip),
                Some(text) => assert!(
                    error.as_deref().is_some_and(|e| e.contains(text)),
                    "tip {tip}: {error:?}"
                ),
            }
        }
    }

    #[test]
    fn pczt_broadcast_expiry_reports_the_upgrade_for_a_capped_expiry() {
        use zcash_protocol::consensus::NetworkUpgrade;

        let network = WalletNetwork::Test;
        let txid = TxId::from_bytes([0; 32]);
        let activation = u32::from(network.activation_height(NetworkUpgrade::Nu7).unwrap());
        let capped_expiry = activation - 1;

        // Built at A - 5, the last tip a capped expiry still clears.
        assert!(
            expiry_message(&network, &txid, capped_expiry, u64::from(activation - 5),).is_none()
        );
        // One block arrived during device approval.
        assert_eq!(
            expiry_message(&network, &txid, capped_expiry, u64::from(activation - 4)),
            Some(crate::wallet::network_upgrade::SEND_HOLD_MESSAGE.to_string())
        );
        // Once its last block is the tip, a new transaction can target NU7.
        assert!(
            expiry_message(&network, &txid, capped_expiry, u64::from(activation - 1),)
                .unwrap()
                .contains("expired before broadcast")
        );
    }

    #[test]
    fn keystone_batch_signature_limit_accepts_96_and_rejects_97() {
        let limit = crate::wallet::keystone::ZCASH_SIGN_BATCH_MAX_SIGNATURES;

        assert_eq!(checked_keystone_batch_signature_count(limit), Ok(96));
        assert_eq!(
            checked_keystone_batch_signature_count(limit + 1).unwrap_err(),
            WalletFailure::coded(
                FailureCode::KeystoneBatchSignatureLimit,
                "Keystone batch signing supports at most 96 spend signatures per transaction; \
                 this transaction requires 97"
            )
        );
    }

    // The headline correctness gate for the "signatures-only" round-trip: for a
    // real migration-shaped PCZT (Orchard spend -> Ironwood output), producing
    // the extracted transaction via the compact `apply_sigs_and_extract` path
    // must yield the same txid as the legacy "full redacted signed PCZT +
    // combine + extract" path. Same txid => the compact path is equivalent.
    //
    // Note on raw bytes: the extracted transactions are the same length and
    // agree everywhere except the Orchard/Ironwood binding signatures, which
    // `TransactionExtractor` regenerates with a fresh `OsRng` on every call.
    // Those bytes are NOT covered by the ZIP-244 txid (which commits to effects,
    // not authorizing data), so the txid match is the meaningful equivalence and
    // full raw-byte identity across two independent extractions is not
    // achievable for either path.
    mod sigs_only_byte_identity {
        // The functions under test live at the module file scope, which is two
        // levels up from this nested test module.
        use super::super::{
            apply_sigs_and_extract, check_orchard_spend_auth_signatures,
            ensure_signed_pczt_matches_base, ensure_tex_pczt_dependency,
            expiry_height_from_io_finalized_pczt, extract_compact_sigs_from_signed_pczt,
            extract_transaction_from_pczt, ironwood_orchard_proving_key,
            preflight_orchard_spend_auth_signatures, prepare_compact_signed_pczts,
            prepare_pczt_for_keystone_batch, redact_pczt_for_signer,
            set_orchard_anchor_and_witnesses, txid_from_io_finalized_pczt, validate_signed_pczts,
            SpendAuthSignatureError,
        };
        use orchard::tree::MerkleHashOrchard;
        use pczt::roles::signer::SpendAuthSignature;
        use pczt::roles::{
            creator::Creator, io_finalizer::IoFinalizer, prover::Prover, signer::Signer,
            updater::Updater,
        };
        use shardtree::{store::memory::MemoryShardStore, ShardTree};
        use voting_crypto_deps::rand::rngs::OsRng;
        use zcash_primitives::transaction::{builder::PcztResult, fees::zip317};
        use zcash_protocol::{
            consensus::{BlockHeight, NetworkType, NetworkUpgrade, Parameters},
            memo::MemoBytes,
            value::Zatoshis,
        };

        // A consensus-parameter set that activates NU6.3 (Ironwood) at a low
        // height, matching the pinned pczt crate's own end-to-end test harness.
        #[derive(Clone, Copy, Debug)]
        struct Nu6_3Network;

        impl Parameters for Nu6_3Network {
            fn network_type(&self) -> NetworkType {
                NetworkType::Test
            }

            fn activation_height(&self, nu: NetworkUpgrade) -> Option<BlockHeight> {
                match nu {
                    NetworkUpgrade::Nu6_3 => Some(BlockHeight::from_u32(10)),
                    _ => zcash_protocol::consensus::MAIN_NETWORK.activation_height(nu),
                }
            }
        }

        /// Builds a real, IO-finalized v6 migration PCZT (single Orchard spend ->
        /// Ironwood output), returning the base PCZT bytes, the Orchard spend
        /// authorizing key, and the spend action index. This is the same shape
        /// the wallet's migration pipeline produces, minus the wallet DB.
        fn build_migration_base_pczt() -> (
            Vec<u8>,
            orchard::keys::SpendAuthorizingKey,
            usize,
            [u8; 32],
            Vec<u32>,
            [u8; 96],
        ) {
            let seed = [7u8; 32];
            let seed_fingerprint = [8u8; 32];
            let account_index = zip32::AccountId::ZERO;
            let orchard_sk = orchard::keys::SpendingKey::from_zip32_seed(&seed, 133, account_index)
                .expect("valid Orchard ZIP 32 spending key");
            let orchard_ask = orchard::keys::SpendAuthorizingKey::from(&orchard_sk);
            let orchard_fvk = orchard::keys::FullViewingKey::from(&orchard_sk);
            let orchard_ovk = orchard_fvk.to_ovk(orchard::keys::Scope::Internal);
            let recipient = orchard_fvk.address_at(0u32, orchard::keys::Scope::Internal);

            // Model an already-received V2 note without proving a historical
            // output, which the current builder deliberately rejects.
            let value = orchard::value::NoteValue::from_raw(1_000_000);
            let rho = orchard::note::Rho::from_bytes(&[1; 32]).unwrap();
            let rseed = (0u8..=255)
                .find_map(|byte| {
                    orchard::note::RandomSeed::from_bytes([byte; 32], &rho).into_option()
                })
                .unwrap();
            let note = orchard::Note::from_parts(
                recipient,
                value,
                rho,
                rseed,
                orchard::note::NoteVersion::V2,
            )
            .unwrap();

            // Single-leaf Orchard tree for the spend witness/anchor.
            let (anchor, merkle_path) = {
                let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
                let leaf = MerkleHashOrchard::from_cmx(&cmx);
                let mut tree = ShardTree::<_, 32, 16>::new(
                    MemoryShardStore::<MerkleHashOrchard, u32>::empty(),
                    100,
                );
                tree.append(leaf, incrementalmerkletree::Retention::Marked)
                    .unwrap();
                tree.checkpoint(9_999_999).unwrap();
                let position = 0.into();
                let merkle_path = tree
                    .witness_at_checkpoint_depth(position, 0)
                    .unwrap()
                    .unwrap();
                let anchor = merkle_path.root(leaf);
                (anchor.into(), merkle_path.into())
            };

            // Build a v6 transaction that spends Orchard and outputs to Ironwood
            // (the migration shape).
            let mut builder = crate::wallet::sync::send::migration_child_builder(
                Nu6_3Network,
                10_000_000.into(),
                10_000_000.into(),
                anchor,
            )
            .unwrap();
            builder
                .add_orchard_spend::<zip317::FeeRule>(orchard_fvk.clone(), note, merkle_path)
                .unwrap();
            builder
                .add_ironwood_output::<zip317::FeeRule>(
                    Some(orchard_ovk),
                    recipient,
                    // 1_000_000 input - the 15_000 ZIP-317 fee (3 logical
                    // actions: 2 padded Orchard + 1 unpadded Ironwood).
                    Zatoshis::const_from_u64(985_000),
                    MemoBytes::empty(),
                )
                .unwrap();
            let PcztResult {
                pczt_parts,
                orchard_meta,
                ..
            } = builder
                .build_for_pczt(OsRng, &zip317::FeeRule::standard())
                .unwrap();
            assert_eq!(
                u32::from(pczt_parts.expiry_height),
                crate::wallet::sync::migration::zip318_canonical_migration_expiry_height(
                    &Nu6_3Network,
                    10_000_000
                )
                .unwrap()
            );

            let base = Creator::build_from_parts(pczt_parts).unwrap();
            let base = IoFinalizer::new(base).finalize_io().unwrap();
            let spend_index = orchard_meta.spend_action_index(0).unwrap();
            let account_child: zip32::ChildIndex = account_index.into();
            let derivation_path = vec![
                zip32::ChildIndex::hardened(32).index(),
                zip32::ChildIndex::hardened(133).index(),
                account_child.index(),
            ];
            let zip32_derivation =
                orchard::pczt::Zip32Derivation::parse(seed_fingerprint, derivation_path.clone())
                    .expect("valid ZIP 32 derivation");
            let base = Updater::new(base)
                .update_orchard_with(|mut updater| {
                    updater.update_action_with(spend_index, |mut action_updater| {
                        action_updater.set_spend_zip32_derivation(zip32_derivation);
                        Ok(())
                    })
                })
                .unwrap()
                .finish();

            (
                base.serialize().unwrap(),
                orchard_ask,
                spend_index,
                seed_fingerprint,
                derivation_path,
                orchard_fvk.to_bytes(),
            )
        }

        /// Reads the Orchard spend-authorization signature back out of a signed
        /// PCZT's action as raw `[u8; 64]` bytes — the wire form the device sends
        /// in a `zcash-batch-sig-result`. The pczt wire `Spend` already stores the
        /// signature as `[u8; 64]`, so this is exactly the bytes the compact
        /// path receives.
        fn orchard_spend_auth_sig_bytes(signed: &pczt::Pczt, spend_index: usize) -> [u8; 64] {
            (*signed
                .orchard()
                .actions()
                .get(spend_index)
                .expect("spend action present")
                .spend()
                .spend_auth_sig())
            .expect("Orchard spend should be signed")
        }

        /// Produces the deferred form used by staged transactions: the PCZT is
        /// IO-finalized but unproved, and both v6 anchors and all spend
        /// witnesses are absent. Its true dummy spends retain their locally
        /// created signatures, while the real Orchard spend remains unsigned.
        fn build_deferred_base_and_valid_sig() -> (Vec<u8>, SpendAuthSignature, usize) {
            use pczt::roles::redactor::Redactor;

            let (base_bytes, orchard_ask, spend_index, _, _, _) = build_migration_base_pczt();
            let deferred = Redactor::new(pczt::Pczt::parse(&base_bytes).unwrap())
                .redact_orchard_with(|mut r| {
                    r.redact_actions(|mut ar| ar.clear_spend_witness());
                    r.clear_anchor();
                })
                .redact_ironwood_with(|mut r| {
                    r.redact_actions(|mut ar| ar.clear_spend_witness());
                    r.clear_anchor();
                })
                .finish();

            // Signing this unproved, anchorless PCZT demonstrates that the v6
            // pre-authorization sighash is sufficient. Preflight independently
            // applies and verifies the resulting signature below.
            let mut signer = Signer::new(deferred.clone()).unwrap();
            signer.sign_orchard(spend_index, &orchard_ask).unwrap();
            let signature = SpendAuthSignature::from_parts(
                orchard::ValuePool::Orchard,
                spend_index,
                orchard_spend_auth_sig_bytes(&signer.finish(), spend_index),
            );

            (deferred.serialize().unwrap(), signature, spend_index)
        }

        #[test]
        fn orchard_witnesses_are_matched_by_nullifier_not_request_order() {
            use pczt::roles::redactor::Redactor;

            let (base_bytes, _, _, _, _, _) = build_migration_base_pczt();
            let base = pczt::Pczt::parse(&base_bytes).unwrap();
            assert_eq!(base.orchard().actions().len(), 2);

            let nullifiers = base
                .orchard()
                .actions()
                .iter()
                .map(|action| hex::encode(action.spend().nullifier()))
                .collect::<Vec<_>>();
            let zero =
                Option::<MerkleHashOrchard>::from(MerkleHashOrchard::from_bytes(&[0; 32])).unwrap();
            let witnesses = [
                orchard::tree::MerklePath::from_parts(3, [zero; 32]),
                orchard::tree::MerklePath::from_parts(7, [zero; 32]),
            ];
            let replacement_anchor = orchard::Anchor::empty_tree();

            // Supply the nullifiers in the opposite order from the randomized
            // action list. The nullifier helper must still place each witness on
            // the same action as the explicit-index Updater reference below.
            let actual = set_orchard_anchor_and_witnesses(
                &base_bytes,
                replacement_anchor,
                [
                    (nullifiers[1].as_str(), &witnesses[1]),
                    (nullifiers[0].as_str(), &witnesses[0]),
                ],
            )
            .unwrap();

            let anchor_cleared = Redactor::new(base)
                .redact_orchard_with(|mut redactor| redactor.clear_anchor())
                .finish();
            let expected = Updater::new(anchor_cleared)
                .set_orchard_anchor(replacement_anchor)
                .unwrap()
                .set_orchard_spend_witnesses([(0, witnesses[0].clone()), (1, witnesses[1].clone())])
                .unwrap()
                .finish();
            let actual = pczt::Pczt::parse(&actual).unwrap();
            assert_eq!(actual.orchard(), expected.orchard());

            let duplicate_err = set_orchard_anchor_and_witnesses(
                &base_bytes,
                replacement_anchor,
                [
                    (nullifiers[0].as_str(), &witnesses[0]),
                    (nullifiers[0].as_str(), &witnesses[1]),
                ],
            )
            .unwrap_err();
            assert!(duplicate_err.contains("Duplicate Orchard spend nullifier"));
        }

        #[tokio::test]
        async fn io_finalized_pczt_txid_matches_extracted_transaction_in_mined_recovery() {
            let (base_bytes, orchard_ask, spend_index, _, _, _) = build_migration_base_pczt();
            let pre_signature_txid = txid_from_io_finalized_pczt(&base_bytes)
                .expect("IO-finalized PCZT effects should have a stable txid");
            let pre_signature_expiry = expiry_height_from_io_finalized_pczt(&base_bytes)
                .expect("IO-finalized PCZT effects should have a stable expiry height");

            let pk = ironwood_orchard_proving_key();
            let proofs = Prover::new(pczt::Pczt::parse(&base_bytes).unwrap())
                .create_orchard_proof(pk)
                .unwrap()
                .create_ironwood_proof(pk)
                .unwrap()
                .finish()
                .serialize()
                .unwrap();
            let mut signer = Signer::new(pczt::Pczt::parse(&base_bytes).unwrap()).unwrap();
            signer.sign_orchard(spend_index, &orchard_ask).unwrap();
            let signed = redact_pczt_for_signer(&signer.finish().serialize().unwrap()).unwrap();
            let extracted = extract_transaction_from_pczt(&proofs, &signed, None, None).unwrap();

            assert_eq!(pre_signature_txid, extracted.txid);
            assert_eq!(
                pre_signature_expiry,
                u32::from(extracted.tx.expiry_height())
            );
            let retried = extract_transaction_from_pczt(&proofs, &signed, None, None).unwrap();
            assert_eq!(extracted.txid, retried.txid);
            assert_ne!(
                extracted.raw_tx, retried.raw_tx,
                "randomized binding signatures"
            );

            // A fresh extraction has different authorization bytes, but the
            // mined transaction must reconcile offline without overwriting it.
            use crate::wallet::{ledger, sync::WalletNetwork};
            let directory = tempfile::tempdir().unwrap();
            let path = directory.path().join("wallet.db");
            let path = path.to_str().unwrap();
            crate::wallet::keys::ensure_db_initialized(path, WalletNetwork::Regtest).unwrap();
            let conn = rusqlite::Connection::open(path).unwrap();
            conn.execute(
                "INSERT INTO transactions (txid, raw, mined_height, min_observed_height)
                 VALUES (?1, ?2, 10000001, 10000000)",
                rusqlite::params![extracted.txid.as_ref(), &extracted.raw_tx],
            )
            .unwrap();
            ledger::checkpoint_signed_operation_batch(
                path,
                WalletNetwork::Regtest,
                "shielded-recovery",
                "account-1",
                "send",
                None,
                &[proofs],
                &[signed],
            )
            .unwrap();
            let result = ledger::broadcast_signed_operation(
                path,
                "http://127.0.0.1:1",
                WalletNetwork::Regtest,
                "shielded-recovery",
                None,
                None,
            )
            .await
            .expect("same mined effects must reconcile despite new binding signatures");
            assert_eq!(result.status, "broadcasted");
            assert_eq!(result.txid, extracted.txid.to_string());
            assert!(
                !result.requires_ack,
                "ordinary sends complete their outbox immediately"
            );
            let stored: Vec<u8> = conn
                .query_row(
                    "SELECT raw FROM transactions WHERE txid = ?1",
                    [extracted.txid.as_ref()],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(stored, extracted.raw_tx);
            assert!(
                ledger::list_signed_operations(path, WalletNetwork::Regtest, None)
                    .unwrap()
                    .is_empty()
            );
        }

        #[test]
        fn signed_pczt_correlation_rejects_a_swapped_transaction() {
            let (first, ..) = build_migration_base_pczt();
            let (second, ..) = build_migration_base_pczt();
            assert_ne!(
                txid_from_io_finalized_pczt(&first).unwrap(),
                txid_from_io_finalized_pczt(&second).unwrap()
            );

            let error = ensure_signed_pczt_matches_base(&first, &second).unwrap_err();
            assert!(error.contains("transaction effects do not match"));
        }

        #[test]
        fn extraction_rejects_a_missing_transparent_signature() {
            use ::transparent::{
                bundle::{OutPoint, TxOut},
                keys::{AccountPrivKey, IncomingViewingKey, TransparentKeyScope},
            };
            use zcash_primitives::transaction::builder::{BuildConfig, Builder, BundlePadding};

            let (first, ..) = build_migration_base_pczt();
            let first_txid = txid_from_io_finalized_pczt(&first).unwrap();
            let account =
                AccountPrivKey::from_seed(&Nu6_3Network, &[1; 32], zip32::AccountId::ZERO).unwrap();
            let (address, index) = account
                .to_account_pubkey()
                .derive_external_ivk()
                .unwrap()
                .default_address();
            let pubkey = account
                .to_account_pubkey()
                .derive_address_pubkey(TransparentKeyScope::EXTERNAL, index)
                .unwrap();
            let coin = TxOut::new(Zatoshis::const_from_u64(1_000_000), address.script().into());
            let mut builder = Builder::new(
                Nu6_3Network,
                10_000_000.into(),
                BuildConfig::Standard {
                    sapling_anchor: None,
                    orchard_anchor: None,
                    ironwood_anchor: None,
                    orchard_padding: BundlePadding::DEFAULT,
                    ironwood_padding: BundlePadding::DEFAULT,
                },
            );
            builder
                .add_transparent_p2pkh_input(pubkey, OutPoint::new(*first_txid.as_ref(), 1), coin)
                .unwrap();
            builder
                .add_transparent_output(&address, Zatoshis::const_from_u64(990_000))
                .unwrap();
            let PcztResult { pczt_parts, .. } = builder
                .build_for_pczt(OsRng, &zip317::FeeRule::standard())
                .unwrap();
            let unsigned = IoFinalizer::new(Creator::build_from_parts(pczt_parts).unwrap())
                .finalize_io()
                .unwrap()
                .serialize()
                .unwrap();

            ensure_tex_pczt_dependency(&[first.clone(), unsigned.clone()]).unwrap();
            let reversed =
                ensure_tex_pczt_dependency(&[unsigned.clone(), first.clone()]).unwrap_err();
            assert!(reversed.contains("does not spend the exact round 1 transaction"));

            let validation_error = validate_signed_pczts(
                &[unsigned.clone(), first.clone()],
                &[unsigned.clone(), first],
                None,
                None,
            )
            .unwrap_err();
            assert!(validation_error.contains("does not spend the exact round 1 transaction"));

            let error = match extract_transaction_from_pczt(&unsigned, &unsigned, None, None) {
                Ok(_) => panic!("transparent input must be signed"),
                Err(error) => error,
            };
            assert!(error.contains("Finalize transparent spends"));

            let error = prepare_pczt_for_keystone_batch(&unsigned)
                .expect_err("the compact response cannot carry transparent signatures");
            assert_eq!(
                error.code,
                Some(crate::wallet::failure::FailureCode::KeystoneBatchUnsupportedInput)
            );
            assert!(error
                .message
                .contains("does not support transparent transaction inputs"));
        }

        #[test]
        fn compact_signature_preflight_accepts_unproved_anchorless_v6_pczt() {
            let (deferred_bytes, signature, spend_index) = build_deferred_base_and_valid_sig();
            let deferred = pczt::Pczt::parse(&deferred_bytes).unwrap();

            assert!(deferred.orchard().anchor().is_none());
            assert!(deferred.ironwood().anchor().is_none());
            assert!(deferred.orchard().actions()[spend_index]
                .spend()
                .spend_auth_sig()
                .is_none());
            assert!(deferred.ironwood().actions()[0]
                .spend()
                .spend_auth_sig()
                .is_some());

            preflight_orchard_spend_auth_signatures(&deferred_bytes, &[signature])
                .expect("valid v6 signature should preflight without proofs or anchors");
        }

        #[test]
        fn compact_signature_preflight_enforces_exact_required_set_and_validity() {
            let (deferred_bytes, valid, spend_index) = build_deferred_base_and_valid_sig();

            let missing = preflight_orchard_spend_auth_signatures(&deferred_bytes, &[])
                .expect_err("the real Orchard spend requires one device signature");
            assert!(missing.contains("Missing 1 required compact spend-authorization signature"));

            let duplicate = preflight_orchard_spend_auth_signatures(
                &deferred_bytes,
                &[valid.clone(), valid.clone()],
            )
            .expect_err("duplicate locations must be rejected");
            assert!(duplicate.contains("Duplicate compact signature"));

            // The Ironwood action is a true dummy spend whose signature was
            // already created locally by IO finalization. It is deliberately
            // outside the device-required set.
            let dummy =
                SpendAuthSignature::from_parts(orchard::ValuePool::Ironwood, 0, *valid.signature());
            let unexpected = preflight_orchard_spend_auth_signatures(&deferred_bytes, &[dummy])
                .expect_err("a signature for an already-authorized dummy is unexpected");
            assert!(unexpected.contains("action is absent or already authorized"));

            let mut invalid_bytes = *valid.signature();
            invalid_bytes[0] ^= 1;
            let invalid = SpendAuthSignature::from_parts(
                orchard::ValuePool::Orchard,
                spend_index,
                invalid_bytes,
            );
            let invalid = preflight_orchard_spend_auth_signatures(&deferred_bytes, &[invalid])
                .expect_err("an invalid signature must fail cryptographic verification");
            assert!(invalid.contains("Apply Orchard signature"));

            // Only a failed verification reads as a key mismatch.
            let forged = SpendAuthSignature::from_parts(
                orchard::ValuePool::Orchard,
                spend_index,
                invalid_bytes,
            );
            assert!(matches!(
                check_orchard_spend_auth_signatures(&deferred_bytes, &[forged]),
                Err(SpendAuthSignatureError::Mismatch(_))
            ));
            assert!(matches!(
                check_orchard_spend_auth_signatures(&deferred_bytes, &[]),
                Err(SpendAuthSignatureError::Invalid(_))
            ));
        }

        #[test]
        fn only_an_invalid_external_signature_reads_as_a_key_mismatch() {
            let (deferred_bytes, valid, spend_index) = build_deferred_base_and_valid_sig();

            let mut forged_bytes = *valid.signature();
            forged_bytes[0] ^= 1;
            let forged = SpendAuthSignature::from_parts(
                orchard::ValuePool::Orchard,
                spend_index,
                forged_bytes,
            );
            match check_orchard_spend_auth_signatures(&deferred_bytes, &[forged]) {
                Err(SpendAuthSignatureError::Mismatch(message)) => {
                    assert!(message.contains("InvalidExternalSignature"), "{message}");
                }
                other => panic!("expected a key mismatch, got {other:?}"),
            }

            // Corrupt the spent note's nullifier so the Signer's consistency
            // check fails before any signature is verified.
            let nullifier = *pczt::Pczt::parse(&deferred_bytes)
                .unwrap()
                .orchard()
                .actions()[spend_index]
                .spend()
                .nullifier();
            let offset = deferred_bytes
                .windows(nullifier.len())
                .position(|window| window == nullifier)
                .expect("serialized PCZT contains the spend nullifier");
            let mut malformed_bytes = deferred_bytes.clone();
            malformed_bytes[offset] ^= 1;
            match check_orchard_spend_auth_signatures(&malformed_bytes, &[valid]) {
                Err(SpendAuthSignatureError::Invalid(message)) => {
                    assert!(message.contains("OrchardVerify"), "{message}");
                }
                other => panic!("expected an invalid response, got {other:?}"),
            }
        }

        #[test]
        fn compact_sigs_path_matches_full_signed_pczt_path() {
            let (base_bytes, orchard_ask, spend_index, _, _, _) = build_migration_base_pczt();

            // The wallet's own proofs-PCZT clone: Orchard + Ironwood proofs over
            // the same base. This is what both extraction paths consume. Both
            // bundles of a v6 transaction use the post-NU6.3 circuit.
            let pk = ironwood_orchard_proving_key();
            let proofs_pczt = Prover::new(pczt::Pczt::parse(&base_bytes).unwrap())
                .create_orchard_proof(pk)
                .unwrap()
                .create_ironwood_proof(pk)
                .unwrap()
                .finish();
            let proofs_bytes = proofs_pczt.serialize().unwrap();

            // OLD path: sign the base PCZT to get a full signed PCZT, redact it
            // for transport the way the wallet does before combining, then
            // combine with the proofs clone and extract.
            let mut signer = Signer::new(pczt::Pczt::parse(&base_bytes).unwrap()).unwrap();
            signer.sign_orchard(spend_index, &orchard_ask).unwrap();
            let signed_pczt = signer.finish();
            let sig_bytes = orchard_spend_auth_sig_bytes(&signed_pczt, spend_index);
            let redacted_signed_bytes =
                redact_pczt_for_signer(&signed_pczt.clone().serialize().unwrap())
                    .expect("redact signed PCZT for transport");

            let old =
                extract_transaction_from_pczt(&proofs_bytes, &redacted_signed_bytes, None, None)
                    .expect("old combine+extract path should succeed");

            // A SECOND full-path extraction of the very same inputs. The
            // `TransactionExtractor` creates the Orchard/Ironwood binding
            // signatures with a fresh `OsRng` each call (no caller-controllable
            // RNG seam), and RedDSA binding signatures are randomized, so even
            // two identical full-path extractions are NOT byte-identical: they
            // differ only in those binding-signature bytes. We use this as the
            // baseline for "divergence inherent to extraction".
            let old_again =
                extract_transaction_from_pczt(&proofs_bytes, &redacted_signed_bytes, None, None)
                    .expect("second old combine+extract path should succeed");

            // The software path's compact extraction reads back every
            // spend-authorization signature in the signed PCZT — the real
            // spend's signature plus the dummy-spend signatures the IO
            // Finalizer produced for padding actions. The real signature must
            // be among them at the spend's (pool, action index).
            let extracted_sigs =
                extract_compact_sigs_from_signed_pczt(&signed_pczt.serialize().unwrap())
                    .expect("extract compact sigs from signed PCZT");
            assert!(
                extracted_sigs.contains(&SpendAuthSignature::from_parts(
                    orchard::ValuePool::Orchard,
                    spend_index,
                    sig_bytes,
                )),
                "compact sig extraction must include the signer's signature at the spend index"
            );

            // NEW path: hand the SAME signature to the compact path as a
            // (pool, action_index, sig) list and apply it onto the proofs clone.
            let sigs = vec![SpendAuthSignature::from_parts(
                orchard::ValuePool::Orchard,
                spend_index,
                sig_bytes,
            )];
            let new = apply_sigs_and_extract(&proofs_bytes, &sigs, None, None)
                .expect("compact apply_sigs_and_extract path should succeed");
            let prepared = prepare_compact_signed_pczts(
                std::slice::from_ref(&proofs_bytes),
                std::slice::from_ref(&sigs),
                None,
                None,
            )
            .expect("send orchestration should accept the same compact signatures");
            assert_eq!(prepared[0].extracted.txid, new.txid);

            // The software migration path applies the FULL extracted set
            // (dummy-spend signatures included) onto a proofs base that already
            // carries the dummy signatures; re-applying an rk-valid signature
            // is an overwrite, not an error, and yields the same transaction.
            let software = apply_sigs_and_extract(&proofs_bytes, &extracted_sigs, None, None)
                .expect("software-path apply of all extracted sigs should succeed");
            assert_eq!(
                software.txid, new.txid,
                "applying the full extracted signature set must produce the same txid"
            );

            // Headline correctness gate: the compact sigs-only path produces the
            // SAME txid as the full signed-PCZT path. Under ZIP-244 the txid
            // commits to the transaction effects and *excludes* the authorizing
            // data (the randomized binding signatures), so an identical txid means
            // the two paths built the identical transaction.
            assert_eq!(
                old.txid, new.txid,
                "compact sigs-only path must produce the same txid as the full signed-PCZT path"
            );

            // The transactions are the same size down to the byte.
            assert_eq!(
                old.raw_tx.len(),
                new.raw_tx.len(),
                "compact and full paths must produce the same-length transaction"
            );

            // The only raw-byte differences between the compact path and the full
            // path are the freshly-randomized binding signatures. We measure this
            // two ways and require the compact path to be no noisier than the
            // full path's own non-determinism, both bounded by the two 64-byte
            // binding signatures (Orchard + Ironwood = 128 bytes). We bound rather
            // than require exact equality of the diff counts because RedDSA
            // signature bytes are uniformly random, so two random 64-byte
            // signatures coincide in a few byte positions by chance, making the
            // raw differing-byte count jitter slightly below 128.
            let count_diffs = |a: &[u8], b: &[u8]| a.iter().zip(b).filter(|(x, y)| x != y).count();
            let inherent_diff = count_diffs(&old.raw_tx, &old_again.raw_tx);
            let compact_vs_full_diff = count_diffs(&old.raw_tx, &new.raw_tx);

            // Two independent full-path extractions are already non-identical:
            // this proves the divergence is inherent to `TransactionExtractor`'s
            // randomized binding signatures, not something the compact path
            // introduced.
            assert!(
                inherent_diff > 0,
                "two full-path extractions are expected to differ in their randomized binding \
                 signatures"
            );
            assert!(
                inherent_diff <= 128,
                "inherent binding-signature divergence ({inherent_diff} bytes) must be within the \
                 two 64-byte binding signatures"
            );
            assert!(
                compact_vs_full_diff <= 128,
                "the compact path must not diverge from the full path beyond the two 64-byte \
                 binding signatures ({compact_vs_full_diff} bytes differ)"
            );

            // The extracted transaction re-derives the same txid through the real
            // `Transaction` type, confirming the compact path emits a
            // structurally valid, consensus-identical transaction.
            assert_eq!(new.tx.txid(), old.tx.txid());
        }

        // The batch redaction of a migration-shaped PCZT: the upstream
        // compact-PCZT format. Every action sheds `cv_net` and `cmx`, both
        // wallet-decryptable output ciphertexts (the Ironwood migration output
        // AND the deterministic zero-value Orchard output) travel as stripped
        // memo plaintext, preauthorized dummy spends shed their signatures and
        // `alpha`, and the v6 bundle anchors and `bsk`s are cleared. The wallet
        // retains the unredacted PCZT for proof/extraction.
        #[test]
        fn batch_redaction_elides_verified_fields_and_signs_identically() {
            use crate::wallet::sync::pczt::{
                prepare_pczt_for_keystone_batch, redact_pczt_for_batch_signer,
            };
            use orchard::primitives::redpallas::{Signature, SpendAuth, VerificationKey};
            use pczt::roles::redactor::Redactor;

            fn preauthorized_spend_action_indices(bundle: &pczt::orchard::Bundle) -> Vec<usize> {
                bundle
                    .actions()
                    .iter()
                    .enumerate()
                    .filter_map(|(index, action)| {
                        action.spend().spend_auth_sig().is_some().then_some(index)
                    })
                    .collect()
            }

            let (base_bytes, orchard_ask, spend_index, _, _, _) = build_migration_base_pczt();
            let base = pczt::Pczt::parse(&base_bytes).unwrap();
            let orchard_preauthorized = preauthorized_spend_action_indices(base.orchard());
            let ironwood_preauthorized = preauthorized_spend_action_indices(base.ironwood());
            assert_eq!(orchard_preauthorized.len(), 1);
            assert_eq!(ironwood_preauthorized.len(), 1);

            let batch = redact_pczt_for_batch_signer(&base_bytes).unwrap();
            let prepared = prepare_pczt_for_keystone_batch(&base_bytes).unwrap();
            assert_eq!(prepared.expected_signature_count, 1);
            assert_eq!(prepared.redacted_pczt, batch);
            // The point of the compact format: a migration child small enough
            // for a short device QR carousel. The retained bytes are dominated
            // by the still-required `out_ciphertext`s and the
            // sighash-committed action fields.
            assert!(
                batch.len() < 1_900,
                "batch-redacted migration child should stay under ~1.9 kB, got {} bytes",
                batch.len(),
            );

            let parsed = pczt::Pczt::parse(&batch).unwrap();
            // V6 signatures do not commit to anchors, so both bundle anchors
            // are elided; the wallet's retained PCZT owns the real anchors.
            assert!(parsed.orchard().anchor().is_none());
            assert!(parsed.ironwood().anchor().is_none());
            assert_eq!(parsed.orchard().actions().len(), 2);
            assert_eq!(parsed.ironwood().actions().len(), 1);

            // Both pools: `cv_net` and `cmx` are elided, while the ciphertext
            // rides as memo plaintext (proving BOTH outputs elide). The other
            // sighash-committed fields stay byte-identical to the base.
            for (action, base_action) in parsed
                .orchard()
                .actions()
                .iter()
                .zip(base.orchard().actions().iter())
                .chain(
                    parsed
                        .ironwood()
                        .actions()
                        .iter()
                        .zip(base.ironwood().actions().iter()),
                )
            {
                assert!(action.spend().spend_auth_sig().is_none());
                assert!(action.cv_net().is_none());
                assert!(matches!(
                    action.output().enc_ciphertext(),
                    pczt::orchard::EncCiphertext::MemoPlaintext(_)
                ));
                assert_eq!(action.spend().nullifier(), base_action.spend().nullifier());
                assert_eq!(action.spend().rk(), base_action.spend().rk());
                assert!(action.output().cmx().is_none());
                assert_eq!(
                    action.output().ephemeral_key(),
                    base_action.output().ephemeral_key()
                );
            }

            let clear_fvks = |pczt: pczt::Pczt| {
                Redactor::new(pczt)
                    .redact_orchard_with(|mut r| {
                        r.redact_actions(|mut action| action.clear_spend_fvk());
                    })
                    .redact_ironwood_with(|mut r| {
                        r.redact_actions(|mut action| action.clear_spend_fvk());
                    })
                    .finish()
                    .serialize()
                    .unwrap()
            };
            assert_eq!(
                clear_fvks(parsed.clone()),
                batch,
                "batch redaction must already have cleared both pools' spend FVKs",
            );

            let clear_alphas =
                |pczt: pczt::Pczt, orchard_indices: &[usize], ironwood_indices: &[usize]| {
                    let mut redactor = Redactor::new(pczt).redact_orchard_with(|mut r| {
                        for index in orchard_indices {
                            r.redact_action(*index, |mut ar| ar.clear_spend_alpha());
                        }
                    });
                    redactor = redactor.redact_ironwood_with(|mut r| {
                        for index in ironwood_indices {
                            r.redact_action(*index, |mut ar| ar.clear_spend_alpha());
                        }
                    });
                    redactor.finish().serialize().unwrap()
                };
            assert_eq!(
                clear_alphas(
                    parsed.clone(),
                    &orchard_preauthorized,
                    &ironwood_preauthorized,
                ),
                batch,
                "dummy spend alphas must already be absent",
            );
            assert_ne!(
                clear_alphas(parsed.clone(), &[spend_index], &[]),
                batch,
                "the real spend must retain alpha for the device signer",
            );

            // The device path: `resolve_fields` recomputes `cv_net` from the
            // wire values and `rcv` and re-encrypts each memo plaintext from
            // the wire note fields. Both outputs must round-trip
            // byte-identically to the unredacted base.
            let mut refilled = pczt::Pczt::parse(&batch).unwrap();
            refilled.resolve_fields().unwrap();
            // `resolve_fields` does not resurrect anchors; v6 parsing
            // tolerates their absence.
            assert!(refilled.orchard().anchor().is_none());
            assert!(refilled.ironwood().anchor().is_none());
            for (reb, orig) in refilled
                .orchard()
                .actions()
                .iter()
                .zip(base.orchard().actions().iter())
                .chain(
                    refilled
                        .ironwood()
                        .actions()
                        .iter()
                        .zip(base.ironwood().actions().iter()),
                )
            {
                assert_eq!(reb.cv_net(), orig.cv_net());
                assert_eq!(reb.output().cmx(), orig.output().cmx());
                assert_eq!(
                    reb.output().enc_ciphertext(),
                    orig.output().enc_ciphertext()
                );
            }

            // "Signs identically", literally: the resolved compact request
            // yields a byte-identical v6 shielded sighash to the unredacted
            // base...
            let refilled_signer = Signer::new(refilled).unwrap();
            let mut base_signer = Signer::new(pczt::Pczt::parse(&base_bytes).unwrap()).unwrap();
            assert_eq!(
                refilled_signer.shielded_sighash(),
                base_signer.shielded_sighash(),
                "the compact request must produce the exact sighash of the unredacted base",
            );

            // ...so a signature produced over the base verifies against the
            // compact request's own sighash and wire `rk` — the transport
            // contract the device round-trip relies on.
            base_signer.sign_orchard(spend_index, &orchard_ask).unwrap();
            let sig_bytes = orchard_spend_auth_sig_bytes(&base_signer.finish(), spend_index);
            let wire_rk = *parsed
                .orchard()
                .actions()
                .get(spend_index)
                .unwrap()
                .spend()
                .rk();
            VerificationKey::<SpendAuth>::try_from(wire_rk)
                .unwrap()
                .verify(
                    &refilled_signer.shielded_sighash(),
                    &Signature::<SpendAuth>::from(sig_bytes),
                )
                .expect(
                    "base-side signature must verify under the compact request's sighash and rk",
                );
        }
    }

    #[tokio::test]
    async fn gift_card_claim_proposal_is_rejected_before_pczt_and_releases_lock() {
        use super::super::{proposal_locks, StoredProposalLock, PROPOSAL_STORE};
        use ::transparent::bundle::{OutPoint, TxOut};
        use std::collections::BTreeMap;
        use zcash_client_backend::{
            data_api::wallet::ConfirmationsPolicy,
            fees::TransactionBalance,
            proposal::Proposal,
            wallet::{LockOwner, WalletTransparentOutput},
            zip321::{Payment, TransactionRequest},
        };
        use zcash_keys::address::Address;
        use zcash_protocol::{value::Zatoshis, PoolType};

        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("claim.db");
        let path = path.to_str().unwrap().to_owned();
        crate::wallet::keys::ensure_db_initialized(&path, WalletNetwork::Test).unwrap();
        let address = TransparentAddress::PublicKeyHash([7; 20]);
        let utxo = WalletTransparentOutput::from_parts(
            OutPoint::new([9; 32], 0),
            TxOut::new(Zatoshis::const_from_u64(100_000), address.script().into()),
            Some(BlockHeight::from_u32(1)),
            None,
            None,
            None,
        )
        .unwrap();
        let payment = Payment::new(
            Address::Transparent(address).to_zcash_address(&WalletNetwork::Test),
            Some(Zatoshis::const_from_u64(90_000)),
            None,
            None,
            None,
            vec![],
        )
        .unwrap();
        // Proposal contents are irrelevant: rejection happens before any build.
        let proposal = Proposal::single_step(
            TransactionRequest::new(vec![payment]).unwrap(),
            BTreeMap::from([(0, PoolType::TRANSPARENT)]),
            vec![utxo],
            None,
            BlockHeight::from_u32(1),
            TransactionBalance::new(vec![], Zatoshis::const_from_u64(10_000)).unwrap(),
            super::super::send::ConservativeZip317FeeRule::for_target(
                &crate::wallet::network::WalletNetwork::Regtest,
                zcash_protocol::consensus::BlockHeight::from_u32(120),
            ),
            BlockHeight::from_u32(2).into(),
            ConfirmationsPolicy::default(),
            false,
            false,
        )
        .unwrap();
        let id = 9_100_001u64;
        let flow = "gift-claim-flow";
        let owner = LockOwner::new([41; 32]);
        proposal_locks::persist(&path, owner, &[], BlockHeight::from_u32(100)).unwrap();
        {
            let mut store = PROPOSAL_STORE.lock().unwrap();
            store.locks.insert(
                id,
                StoredProposalLock {
                    inputs: crate::wallet::sync::send::proposal_input_refs(&proposal),
                    network: WalletNetwork::Test,
                    db_path: path.clone(),
                    owner,
                    send_flow_id: flow.to_string(),
                },
            );
            store.proposals.insert(
                id,
                StoredProposal {
                    proposal_id: id,
                    proposal,
                    proposed_tx_version: None,
                    network: WalletNetwork::Test,
                    account_id: crate::wallet::keys::parse_account_uuid(
                        "550e8400-e29b-41d4-a716-446655440000",
                    )
                    .unwrap(),
                    send_flow_id: flow.to_string(),
                    ovk_policy: StoredOvkPolicy::Discard,
                },
            );
        }

        let error =
            create_pczt_from_proposal(&path, "http://127.0.0.1:1", WalletNetwork::Test, id, flow)
                .await
                .unwrap_err();

        assert!(
            error.message.contains("cannot be signed as a PCZT"),
            "{error}"
        );
        let store = PROPOSAL_STORE.lock().unwrap();
        assert!(!store.proposals.contains_key(&id));
        assert!(!store.locks.contains_key(&id));
    }
}
