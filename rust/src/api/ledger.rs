//! Flutter Rust Bridge surface for the experimental Ledger integration.

use crate::wallet::ledger;
pub use crate::wallet::ledger::LedgerAppSupport;
use flutter_rust_bridge::DartFnFuture;
use sha2::{Digest, Sha256};

/// Public account material approved by the user on the Ledger device.
pub struct LedgerAccountExport {
    pub receive_key: Option<String>,
    pub ufvk: String,
    pub seed_fingerprint: Vec<u8>,
    pub account_index: u32,
}

/// One transport-neutral APDU command. Mobile native code owns only the BLE
/// session and byte exchange; Rust remains the Zcash protocol authority.
pub struct LedgerApduCommand {
    pub cla: u8,
    pub ins: u8,
    pub p1: u8,
    pub p2: u8,
    pub data: Vec<u8>,
}

pub struct LedgerUfvkApduPlan {
    pub first: LedgerApduCommand,
    pub continuation: LedgerApduCommand,
}

/// Complete ordered APDU exchange for one PCZT signing operation.
pub struct LedgerPcztApduPlan {
    /// Exchange and verify this probe before sending any command below.
    pub device_account_key_request: LedgerApduCommand,
    pub expected_device_public_key: Vec<u8>,
    pub commands: Vec<LedgerApduCommand>,
}

/// The application currently running on the connected Ledger device.
pub struct LedgerDeviceApp {
    pub app_name: String,
    pub app_version: String,
}

/// A Ledger-produced spend authorization signature. `pool` is `0` for
/// Orchard and `1` for Ironwood; `sig` is always 64 bytes.
pub struct LedgerActionSig {
    pub pool: u8,
    pub action_index: u32,
    pub sig: Vec<u8>,
}

/// Durable Ledger operation metadata. Signed PCZT bytes never cross this API.
pub struct LedgerSignedOperation {
    pub operation_id: String,
    pub account_uuid: String,
    pub kind: String,
    pub external_ref: Option<String>,
    pub expiry_height: Option<u32>,
    pub shielded_zatoshi: Option<u64>,
    pub state: String,
    pub txid: Option<String>,
    pub status: Option<String>,
    pub message: Option<String>,
    /// `message` as sentences; empty for rows earlier builds wrote and for
    /// retryable errors. See [`crate::api::sync::BroadcastNotice`].
    pub notices: Vec<crate::api::sync::BroadcastNotice>,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
}

/// Result of broadcasting a checkpointed Ledger operation.
pub struct LedgerSignedOperationBroadcastResult {
    pub operation_id: String,
    pub txid: String,
    pub status: String,
    pub message: Option<String>,
    /// `message` as sentences; see [`crate::api::sync::BroadcastNotice`].
    pub notices: Vec<crate::api::sync::BroadcastNotice>,
    pub requires_ack: bool,
}

/// Read the application currently running on the connected Ledger device.
pub fn ledger_device_app() -> Result<LedgerDeviceApp, String> {
    ledger::get_device_app().map(to_device_app)
}

/// Open the Zcash app when needed, reconnect, and verify it is running.
pub fn ledger_open_zcash_app(network: String) -> Result<LedgerDeviceApp, String> {
    ledger::open_zcash_app(ledger_coin_type(&network)?).map(to_device_app)
}

/// Cancel the Ledger operation currently waiting for device interaction.
#[flutter_rust_bridge::frb(sync)]
pub fn ledger_cancel_operation() {
    ledger::cancel_operation();
}

/// Whether `proposal_id` is a Bonsai payment. A Ledger account signs one with
/// [`ledger_bonsai_execute_proposal`] instead of the PCZT signing flow.
#[flutter_rust_bridge::frb(sync)]
pub fn ledger_bonsai_owns_proposal(proposal_id: u64, send_flow_id: String) -> bool {
    #[cfg(feature = "bonsai-hardware")]
    {
        matches!(
            crate::wallet::sync::bonsai::request_context(proposal_id, &send_flow_id),
            Ok(Some(_))
        )
    }
    #[cfg(not(feature = "bonsai-hardware"))]
    {
        let _ = (proposal_id, send_flow_id);
        false
    }
}

/// Discovers a Ledger account's Bonsai receipts, setting up keys on the device
/// whenever discovery needs more. Each key takes the device about 11 seconds.
/// `app_version` is the version app readiness reported.
pub fn ledger_bonsai_refresh(
    db_path: String,
    network: String,
    lightwalletd_url: String,
    account_uuid: String,
    app_version: String,
) -> Result<bool, String> {
    #[cfg(feature = "bonsai-hardware")]
    {
        let network = parse_ledger_bonsai_network(&db_path, &network)?;
        tokio::runtime::Runtime::new()
            .map_err(|e| e.to_string())?
            .block_on(crate::wallet::network::in_pq_network(
                network,
                crate::wallet::sync::bonsai::ledger::refresh(
                    &db_path,
                    &lightwalletd_url,
                    &account_uuid,
                    app_version,
                ),
            ))
    }
    #[cfg(not(feature = "bonsai-hardware"))]
    {
        let _ = (
            db_path,
            network,
            lightwalletd_url,
            account_uuid,
            app_version,
        );
        Err(crate::api::sync::BONSAI_HARDWARE_UNAVAILABLE.into())
    }
}

/// The Quantum-Safe coins the Ledger signs for Bonsai payment `proposal_id`,
/// or 0 when it is not one. The review screen estimates the signing time from
/// it.
#[flutter_rust_bridge::frb(sync)]
pub fn ledger_bonsai_proposal_coins(proposal_id: u64, send_flow_id: String) -> u32 {
    #[cfg(feature = "bonsai-hardware")]
    {
        crate::wallet::sync::bonsai::pq_coins(proposal_id, &send_flow_id)
            .map_or(0, |coins| coins as u32)
    }
    #[cfg(not(feature = "bonsai-hardware"))]
    {
        let _ = (proposal_id, send_flow_id);
        0
    }
}

/// A step of a Ledger Bonsai payment, for the send status screen.
pub enum LedgerBonsaiPaymentStep {
    /// Sending the payment to the Ledger.
    Sending,
    /// The Ledger shows the payment and waits for the hold to sign.
    AwaitingApproval,
    /// The Ledger signs coin `coin` of `coins`.
    Signing,
    /// The Ledger has signed every coin, and the wallet stores and broadcasts
    /// the payment.
    Broadcasting,
    /// The payment is done, and `result` says whether it was broadcast.
    Done,
}

/// An event of [`ledger_bonsai_execute_proposal`].
pub struct LedgerBonsaiPaymentEvent {
    pub step: LedgerBonsaiPaymentStep,
    /// The coin being signed, counting from 1, while `step` is `Signing`.
    pub coin: u32,
    /// The payment's Quantum-Safe coins while `step` is `Signing`.
    pub coins: u32,
    /// The payment's result when `step` is `Done`.
    pub result: Option<crate::api::sync::ExecuteProposalResult>,
}

/// Has the Ledger review and sign a Bonsai payment from `propose_send`, then
/// stores and broadcasts it. Streams each step and ends with `Done` or an
/// error. Closing the stream does not cancel the payment.
pub fn ledger_bonsai_execute_proposal(
    db_path: String,
    network: String,
    lightwalletd_url: String,
    proposal_id: u64,
    send_flow_id: String,
    app_version: String,
    sink: crate::frb_generated::StreamSink<LedgerBonsaiPaymentEvent>,
) -> Result<(), String> {
    // The signer reports steps from its own thread.
    let sink = std::sync::Arc::new(sink);
    #[cfg(feature = "bonsai-hardware")]
    let result = (|| -> Result<crate::api::sync::ExecuteProposalResult, String> {
        use crate::wallet::ledger::bonsai::PaymentProgress;
        parse_ledger_bonsai_network(&db_path, &network)?;
        let steps = sink.clone();
        let progress = Box::new(move |progress: PaymentProgress| {
            log::info!("Ledger Bonsai payment: {progress:?}");
            let (step, coin, coins) = match progress {
                PaymentProgress::Sending => (LedgerBonsaiPaymentStep::Sending, 0, 0),
                PaymentProgress::AwaitingApproval => {
                    (LedgerBonsaiPaymentStep::AwaitingApproval, 0, 0)
                }
                PaymentProgress::Signing { coin, coins } => {
                    (LedgerBonsaiPaymentStep::Signing, coin as u32, coins as u32)
                }
                PaymentProgress::Broadcasting => (LedgerBonsaiPaymentStep::Broadcasting, 0, 0),
            };
            let _ = steps.add(LedgerBonsaiPaymentEvent {
                step,
                coin,
                coins,
                result: None,
            });
        });
        let r = tokio::runtime::Runtime::new()
            .map_err(|e| e.to_string())?
            .block_on(crate::wallet::sync::bonsai::execute_ledger(
                &db_path,
                &lightwalletd_url,
                proposal_id,
                &send_flow_id,
                app_version,
                progress,
            ))?;
        Ok(crate::api::sync::ExecuteProposalResult {
            txids: r.txids,
            status: r.status,
            broadcasted_count: r.broadcasted_count,
            total_count: r.total_count,
            message: r.message,
            notices: vec![],
            broadcast_failure_kind: r.broadcast_failure_kind,
            frozen_pool: r.frozen_pool,
        })
    })();
    #[cfg(not(feature = "bonsai-hardware"))]
    let result = {
        let _ = (
            db_path,
            network,
            lightwalletd_url,
            proposal_id,
            send_flow_id,
            app_version,
        );
        Err::<crate::api::sync::ExecuteProposalResult, String>(
            crate::api::sync::BONSAI_HARDWARE_UNAVAILABLE.into(),
        )
    };
    // Dart reads the stream, not this function's result, so errors go there too.
    let _ = match result {
        Ok(result) => sink.add(LedgerBonsaiPaymentEvent {
            step: LedgerBonsaiPaymentStep::Done,
            coin: 0,
            coins: 0,
            result: Some(result),
        }),
        Err(error) => sink.add_error(error),
    };
    Ok(())
}

/// Ledger Bonsai runs wherever this process activated Bonsai: Regtest, or a
/// Bonsai Testnet fork.
#[cfg(feature = "bonsai-hardware")]
fn parse_ledger_bonsai_network(
    db_path: &str,
    network: &str,
) -> Result<crate::wallet::network::WalletNetwork, String> {
    let network = parse_ledger_db_network(db_path, network)?;
    if network == crate::wallet::network::WalletNetwork::Main
        || crate::wallet::network::bonsai_activation(network).is_none()
    {
        return Err("Quantum-Safe payments are not activated on this network".into());
    }
    Ok(network)
}

/// Reject a PCZT shape that the currently supported Ledger Zcash app cannot
/// sign correctly. This release gate intentionally sits above the raw
/// transport signer so a future app build can still be exercised by canaries.

/// Export a Unified Full Viewing Key for `m/32'/coin_type'/account'` after the
/// user approves the request on the Ledger device.
pub fn ledger_export_ufvk(account_index: u32, network: String) -> Result<String, String> {
    let coin_type = ledger_coin_type(&network)?;
    let ufvk = ledger::get_ufvk(account_index, coin_type, None)?;
    ledger::account_identity::wallet_export(crate::wallet::keys::parse_network(&network)?, ufvk)
}

/// Export the UFVK and the stable derivation metadata Vizor needs to import
/// the corresponding watch-only account. The current Ledger APDU does not
/// expose the ZIP-32 seed fingerprint, so the PoC uses a domain-separated hash
/// of the approved UFVK as non-secret account metadata. `app_version` is the
/// version app readiness reported; the export session must find the same app.
pub fn ledger_export_account(
    account_index: u32,
    network: String,
    app_version: String,
) -> Result<LedgerAccountExport, String> {
    let coin_type = ledger_coin_type(&network)?;
    let ufvk = ledger::get_ufvk(account_index, coin_type, Some(&app_version))?;
    let ufvk = ledger::account_identity::wallet_export(
        crate::wallet::keys::parse_network(&network)?,
        ufvk,
    )?;
    Ok(LedgerAccountExport {
        receive_key: None,
        seed_fingerprint: ledger_account_fingerprint(&ufvk, account_index).to_vec(),
        ufvk,
        account_index,
    })
}

/// The first event marks approval. Only the final event carries a complete account.
pub struct LedgerExportEvent {
    pub account: Option<LedgerAccountExport>,
}

/// Exports a Ledger account with its first receive key. The stream carries
/// both progress and failures because Flutter does not await the task itself.
pub fn ledger_export_account_with_receive_key(
    account_index: u32,
    network: String,
    app_version: String,
    sink: crate::frb_generated::StreamSink<LedgerExportEvent>,
) -> Result<(), String> {
    if let Err(error) = export_account_to_stream(account_index, network, app_version, &sink) {
        let _ = sink.add_error(error);
    }
    Ok(())
}

fn export_account_to_stream(
    account_index: u32,
    network: String,
    app_version: String,
    sink: &crate::frb_generated::StreamSink<LedgerExportEvent>,
) -> Result<(), String> {
    #[cfg(all(
        feature = "bonsai-hardware",
        any(
            target_os = "macos",
            target_os = "linux",
            target_os = "windows",
            target_os = "ios",
            target_os = "android"
        )
    ))]
    {
        let coin_type = ledger_coin_type(&network)?;
        let network = crate::wallet::keys::parse_network(&network)?;
        if crate::wallet::network::bonsai_activation(network).is_none() || coin_type != 1 {
            return Err("PQ transparent payments are not enabled on this network".into());
        }
        let prepared = ledger::bonsai::export_account(
            network,
            account_index,
            coin_type,
            &app_version,
            || {
                sink.add(LedgerExportEvent { account: None })
                    .map_err(|_| "Ledger export cancelled".to_owned())
            },
        )?;
        let ufvk = prepared.ufvk.clone();
        return sink
            .add(LedgerExportEvent {
                account: Some(LedgerAccountExport {
                    seed_fingerprint: ledger_account_fingerprint(&ufvk, account_index).to_vec(),
                    ufvk,
                    account_index,
                    receive_key: Some(crate::wallet::keys::stage_receive_key(prepared)?),
                }),
            })
            .map_err(|_| "Ledger export cancelled".into());
    }
    #[cfg(not(all(
        feature = "bonsai-hardware",
        any(
            target_os = "macos",
            target_os = "linux",
            target_os = "windows",
            target_os = "ios",
            target_os = "android"
        )
    )))]
    {
        let _ = (account_index, network, app_version, sink);
        Err("Ledger PQ transparent support is disabled".into())
    }
}

/// Build the Zcash app's UFVK request without opening a desktop transport.
pub fn ledger_build_ufvk_apdu_plan(
    account_index: u32,
    network: String,
) -> Result<LedgerUfvkApduPlan, String> {
    let (first, continuation) =
        ledger::apdu::ufvk_commands(account_index, ledger_coin_type(&network)?)?;
    Ok(LedgerUfvkApduPlan {
        first: to_apdu_command(first),
        continuation: to_apdu_command(continuation),
    })
}

/// Parse status-bearing DMK responses, validate the UFVK using the existing
/// Zcash decoder, and produce the same import metadata as the macOS path.
pub fn ledger_parse_mobile_ufvk_responses(
    account_index: u32,
    network: String,
    responses: Vec<Vec<u8>>,
) -> Result<LedgerAccountExport, String> {
    ledger_coin_type(&network)?;
    let ufvk = ledger::apdu::decode_raw_ufvk_responses(&responses)?;
    let network = crate::wallet::keys::parse_network(&network)?;
    let ufvk = ledger::account_identity::wallet_export(network, ufvk)?;
    zcash_keys::keys::UnifiedFullViewingKey::decode(&network, &ufvk)
        .map_err(|error| format!("Failed to parse Ledger UFVK: {error}"))?;
    Ok(LedgerAccountExport {
        receive_key: None,
        seed_fingerprint: ledger_account_fingerprint(&ufvk, account_index).to_vec(),
        ufvk,
        account_index,
    })
}

/// Verify a Ledger export against a stored account, allowing only a stored-only
/// Sapling component. Does not access the device or change either viewing key.
pub fn ledger_account_viewing_keys_match(
    expected_ufvk: String,
    exported_ufvk: String,
    network: String,
) -> Result<bool, String> {
    use zcash_protocol::consensus::Parameters as _;

    ledger_coin_type(&network)?;
    let network = crate::wallet::keys::parse_network(&network)?;
    ledger::account_identity::viewing_keys_match(
        &expected_ufvk,
        &exported_ufvk,
        network.network_type(),
    )
}

/// Build the transport-neutral compact shielded PCZT signing exchange.
/// `app_support` comes from the connected app's version; see
/// `ledgerAppSupport` in `lib/src/features/ledger/ledger_capability.dart`.
pub fn ledger_build_pczt_signing_apdu_plan(
    db_path: String,
    account_uuid: String,
    pczt_bytes: Vec<u8>,
    network: String,
    app_support: LedgerAppSupport,
) -> Result<LedgerPcztApduPlan, String> {
    let expected = expected_ledger_account(&db_path, &network, &account_uuid)?;
    ledger::validate_pczt_account(&pczt_bytes, expected)?;
    Ok(LedgerPcztApduPlan {
        device_account_key_request: to_apdu_command(expected.device_key().request()?),
        expected_device_public_key: expected.device_public_key.to_vec(),
        commands: ledger::build_account_signing_plan(
            &pczt_bytes,
            false,
            app_support,
            ledger_viewing_key(&db_path, &network, &account_uuid, app_support)?.as_ref(),
        )?
        .into_iter()
        .map(to_apdu_command)
        .collect(),
    })
}

/// Build the transport-neutral full PCZT signing exchange.
pub fn ledger_build_pczt_full_signing_apdu_plan(
    db_path: String,
    account_uuid: String,
    pczt_bytes: Vec<u8>,
    network: String,
    app_support: LedgerAppSupport,
) -> Result<LedgerPcztApduPlan, String> {
    let expected = expected_ledger_account(&db_path, &network, &account_uuid)?;
    ledger::validate_pczt_account(&pczt_bytes, expected)?;
    Ok(LedgerPcztApduPlan {
        device_account_key_request: to_apdu_command(expected.device_key().request()?),
        expected_device_public_key: expected.device_public_key.to_vec(),
        commands: ledger::build_account_signing_plan(
            &pczt_bytes,
            true,
            app_support,
            ledger_viewing_key(&db_path, &network, &account_uuid, app_support)?.as_ref(),
        )?
        .into_iter()
        .map(to_apdu_command)
        .collect(),
    })
}

/// Refuse a different seed/account before the mobile transport sends PCZT bytes.
/// `expected_public_key` comes from the signing plan's stored-account UFVK.
/// This is an account-key check, not hardware attestation.
pub fn ledger_validate_device_account_response(
    expected_public_key: Vec<u8>,
    response: Vec<u8>,
) -> Result<(), String> {
    let expected: [u8; 33] = expected_public_key
        .try_into()
        .map_err(|_| "Ledger expected public key must be 33 bytes")?;
    let data = ledger::apdu::decode_raw_response(&response)?;
    ledger::device_account::verify_public_key(&expected, &data)
}

/// Validate raw compact-signing responses and return shielded signatures.
pub fn ledger_finalize_mobile_pczt_signing(
    db_path: String,
    account_uuid: String,
    pczt_bytes: Vec<u8>,
    network: String,
    responses: Vec<Vec<u8>>,
) -> Result<Vec<LedgerActionSig>, String> {
    let expected = expected_ledger_account(&db_path, &network, &account_uuid)?;
    ledger::validate_pczt_account(&pczt_bytes, expected)?;
    to_action_sigs(ledger::finalize_pczt_signing(&pczt_bytes, &responses)?)
}

/// Validate raw full-signing responses and return the signed PCZT.
pub fn ledger_finalize_mobile_pczt_full_signing(
    db_path: String,
    account_uuid: String,
    pczt_bytes: Vec<u8>,
    network: String,
    responses: Vec<Vec<u8>>,
) -> Result<Vec<u8>, String> {
    let expected = expected_ledger_account(&db_path, &network, &account_uuid)?;
    ledger::validate_pczt_account(&pczt_bytes, expected)?;
    ledger::finalize_pczt_full_signing(&pczt_bytes, &responses)
}

fn to_apdu_command(command: ledger::apdu::ApduCommand) -> LedgerApduCommand {
    LedgerApduCommand {
        cla: command.cla,
        ins: command.ins,
        p1: command.p1,
        p2: command.p2,
        data: command.data,
    }
}

fn ledger_account_fingerprint(ufvk: &str, account_index: u32) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(b"vizor-ledger-account-fingerprint-v1\0");
    hasher.update(account_index.to_be_bytes());
    hasher.update(ufvk.as_bytes());
    hasher.finalize().into()
}

/// Stream an Orchard/Ironwood PCZT into the Ledger app and return only the
/// spend authorization signatures after on-device review and approval.
pub fn ledger_sign_pczt(
    db_path: String,
    account_uuid: String,
    pczt_bytes: Vec<u8>,
    network: String,
    app_support: LedgerAppSupport,
    app_version: Option<String>,
) -> Result<Vec<LedgerActionSig>, String> {
    let expected = expected_ledger_account(&db_path, &network, &account_uuid)?;
    ledger::validate_pczt_account(&pczt_bytes, expected)?;
    to_action_sigs(ledger::sign_pczt_for_account_with_progress(
        &pczt_bytes,
        &|_, _| {},
        app_support,
        app_version.as_deref(),
        &expected.device_key(),
        ledger_viewing_key(&db_path, &network, &account_uuid, app_support)?.as_ref(),
    )?)
}

fn to_action_sigs(
    signatures: Vec<pczt::roles::signer::SpendAuthSignature>,
) -> Result<Vec<LedgerActionSig>, String> {
    signatures
        .iter()
        .map(|signature| {
            let pool = match signature.value_pool() {
                orchard::ValuePool::Orchard => 0,
                orchard::ValuePool::Ironwood => 1,
            };
            let action_index = u32::try_from(signature.action_index())
                .map_err(|_| "Ledger signature action index exceeds u32")?;
            Ok(LedgerActionSig {
                pool,
                action_index,
                sig: signature.signature().to_vec(),
            })
        })
        .collect()
}

/// Stream a PCZT into Ledger, validate every returned transparent and
/// Orchard-family signature, and return the fully signed PCZT clone.
pub fn ledger_sign_pczt_full(
    db_path: String,
    account_uuid: String,
    pczt_bytes: Vec<u8>,
    network: String,
    app_support: LedgerAppSupport,
    app_version: Option<String>,
) -> Result<Vec<u8>, String> {
    let expected = expected_ledger_account(&db_path, &network, &account_uuid)?;
    ledger::validate_pczt_account(&pczt_bytes, expected)?;
    ledger::sign_pczt_full_for_account_with_progress(
        &pczt_bytes,
        &|_, _| {},
        app_support,
        app_version.as_deref(),
        &expected.device_key(),
        ledger_viewing_key(&db_path, &network, &account_uuid, app_support)?.as_ref(),
    )
    .map_err(|error| {
        log::error!(
            "ledger: PCZT signing failed ({} bytes): {error}",
            pczt_bytes.len()
        );
        error
    })
}

/// Durably checkpoint a Ledger-signed PCZT pair before any broadcast attempt.
pub fn ledger_checkpoint_signed_operation(
    db_path: String,
    network: String,
    operation_id: String,
    account_uuid: String,
    kind: String,
    external_ref: Option<String>,
    pczt_with_proofs_bytes: Vec<u8>,
    pczt_with_signatures_bytes: Vec<u8>,
) -> Result<LedgerSignedOperation, crate::api::sync::ApiWalletError> {
    let network = parse_ledger_db_network(&db_path, &network)?;
    ledger::checkpoint_signed_operation(
        &db_path,
        network,
        &operation_id,
        &account_uuid,
        &kind,
        external_ref.as_deref(),
        &pczt_with_proofs_bytes,
        &pczt_with_signatures_bytes,
    )
    .map(to_signed_operation)
    .map_err(Into::into)
}

/// Durably checkpoint every proof/signature PCZT pair for one Ledger operation.
/// The complete batch is validated and committed as a single recoverable row.
pub fn ledger_checkpoint_signed_operation_batch(
    db_path: String,
    network: String,
    operation_id: String,
    account_uuid: String,
    kind: String,
    external_ref: Option<String>,
    pczt_with_proofs: Vec<Vec<u8>>,
    pczt_with_signatures: Vec<Vec<u8>>,
) -> Result<LedgerSignedOperation, crate::api::sync::ApiWalletError> {
    let network = parse_ledger_db_network(&db_path, &network)?;
    ledger::checkpoint_signed_operation_batch(
        &db_path,
        network,
        &operation_id,
        &account_uuid,
        &kind,
        external_ref.as_deref(),
        &pczt_with_proofs,
        &pczt_with_signatures,
    )
    .map(to_signed_operation)
    .map_err(Into::into)
}

/// List checkpointed Ledger operations without exposing either PCZT blob.
pub fn ledger_list_signed_operations(
    db_path: String,
    network: String,
    account_uuid: Option<String>,
) -> Result<Vec<LedgerSignedOperation>, String> {
    let network = parse_ledger_db_network(&db_path, &network)?;
    ledger::list_signed_operations(&db_path, network, account_uuid.as_deref())
        .map(|operations| operations.into_iter().map(to_signed_operation).collect())
}

/// Broadcast one checkpointed operation. Its signed bytes are loaded only in Rust.
pub async fn ledger_broadcast_signed_operation(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    operation_id: String,
    spend_params_path: Option<String>,
    output_params_path: Option<String>,
) -> Result<LedgerSignedOperationBroadcastResult, crate::api::sync::ApiWalletError> {
    let network = parse_ledger_db_network(&db_path, &network)?;
    ledger::broadcast_signed_operation(
        &db_path,
        &lightwalletd_url,
        network,
        &operation_id,
        spend_params_path.as_deref(),
        output_params_path.as_deref(),
    )
    .await
    .map(|result| LedgerSignedOperationBroadcastResult {
        operation_id: result.operation_id,
        txid: result.txid,
        status: result.status,
        message: result.message,
        notices: crate::api::sync::api_broadcast_notices(result.notices),
        requires_ack: result.requires_ack,
    })
    .map_err(Into::into)
}

/// Acknowledge and delete an operation whose broadcast result is pending.
pub fn ledger_ack_signed_operation(
    db_path: String,
    network: String,
    operation_id: String,
) -> Result<(), String> {
    let network = parse_ledger_db_network(&db_path, &network)?;
    ledger::acknowledge_signed_operation(&db_path, network, &operation_id)
}

fn to_signed_operation(operation: ledger::SignedOperationMetadata) -> LedgerSignedOperation {
    LedgerSignedOperation {
        operation_id: operation.operation_id,
        account_uuid: operation.account_uuid,
        kind: operation.kind,
        external_ref: operation.external_ref,
        expiry_height: operation.expiry_height,
        shielded_zatoshi: operation.shielded_zatoshi,
        state: operation.state,
        txid: operation.txid,
        status: operation.status,
        message: operation.message,
        notices: crate::api::sync::api_broadcast_notices(operation.notices),
        created_at_ms: operation.created_at_ms,
        updated_at_ms: operation.updated_at_ms,
    }
}

fn to_device_app(app: ledger::DeviceAppInfo) -> LedgerDeviceApp {
    LedgerDeviceApp {
        app_name: app.name,
        app_version: app.version,
    }
}

fn parse_ledger_db_network(
    db_path: &str,
    network: &str,
) -> Result<crate::wallet::network::WalletNetwork, String> {
    ledger_coin_type(network)?;
    let network = crate::wallet::keys::parse_network(network)?;
    crate::wallet::keys::ensure_db_migrated_once(db_path, network)?;
    Ok(network)
}

fn expected_ledger_account(
    db_path: &str,
    network: &str,
    account_uuid: &str,
) -> Result<ledger::ExpectedAccount, String> {
    let coin_type = ledger_coin_type(network)?;
    let network = parse_ledger_db_network(db_path, network)?;
    let metadata =
        crate::wallet::keys::get_ledger_account_signing_metadata(db_path, network, account_uuid)?;
    Ok(ledger::ExpectedAccount {
        account_index: metadata.account_index,
        coin_type,
        seed_fingerprint: metadata.seed_fingerprint,
        device_public_key: metadata.device_public_key,
    })
}

// Viewing keys stay inside Rust; no seed or device exchange is needed for output classification.
fn ledger_viewing_key(
    db_path: &str,
    network: &str,
    account_uuid: &str,
    app_support: LedgerAppSupport,
) -> Result<Option<orchard::keys::FullViewingKey>, String> {
    if !app_support.user_address {
        return Ok(None);
    }
    let network = crate::wallet::keys::parse_network(network)?;
    let (ufvk, _) = crate::wallet::keys::get_account_viewing_keys(db_path, network, account_uuid)?;
    zcash_keys::keys::UnifiedFullViewingKey::decode(&network, &ufvk)
        .map_err(|_| "Ledger account viewing key is invalid".to_string())?
        .orchard()
        .cloned()
        .ok_or_else(|| "Ledger account has no Orchard viewing key".into())
        .map(Some)
}

/// The BIP 44 coin type of the Ledger app that serves `network`: 133 for the
/// distributed Zcash app on mainnet, or 1 for its testnet build. Only a
/// `bonsai-hardware` build pairs Regtest, or Testnet when it serves a Bonsai Testnet
/// (see `ledger::pairs_on_testnet`), to test Bonsai signing.
fn ledger_coin_type(network: &str) -> Result<u32, String> {
    match network.trim() {
        "main" => Ok(133),
        "test" if ledger::pairs_on_testnet() => Ok(1),
        #[cfg(feature = "bonsai-hardware")]
        "regtest" => Ok(1),
        _ => Err("Ledger is currently supported only for Zcash mainnet".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::{ledger_account_fingerprint, ledger_account_viewing_keys_match, ledger_coin_type};

    #[test]
    fn old_app_does_not_load_output_classification_keys() {
        // Neither network parsing nor opening a database is needed for this feature.
        assert!(super::ledger_viewing_key(
            "unused.db",
            "not-a-network",
            "not-an-account",
            super::LedgerAppSupport::OLDEST,
        )
        .unwrap()
        .is_none());
    }

    #[test]
    fn account_fingerprint_is_stable_and_account_scoped() {
        let first = ledger_account_fingerprint("uview-test", 0);
        assert_eq!(first, ledger_account_fingerprint("uview-test", 0));
        assert_ne!(first, ledger_account_fingerprint("uview-test", 1));
        assert_ne!(first, ledger_account_fingerprint("uview-other", 0));
    }

    #[test]
    fn ledger_network_gate_rejects_non_mainnet_before_device_access() {
        assert_eq!(ledger_coin_type("main"), Ok(133));
        // Only a `bonsai-hardware` build pairs Regtest, for Bonsai testing.
        assert_eq!(
            ledger_coin_type("regtest").ok(),
            cfg!(feature = "bonsai-hardware").then_some(1)
        );
        let refused: &[&str] = if cfg!(feature = "bonsai-hardware") {
            &[]
        } else {
            &["test", "regtest"]
        };
        for network in refused {
            assert!(ledger_coin_type(network).unwrap_err().contains("mainnet"));
            assert!(ledger_account_viewing_keys_match(
                String::new(),
                String::new(),
                (*network).into()
            )
            .unwrap_err()
            .contains("mainnet"));
        }
    }

    #[cfg(feature = "bonsai-regtest")]
    #[test]
    fn only_a_hardware_build_pairs_ledger_on_a_bonsai_testnet() {
        crate::wallet::network::configure_testnet_bonsai(4_726_000).unwrap();
        let paired = cfg!(feature = "bonsai-hardware").then_some(1);
        assert_eq!(ledger_coin_type("test").ok(), paired);
        assert_eq!(ledger_coin_type("regtest").ok(), paired);
        assert_eq!(
            super::ledger_build_ufvk_apdu_plan(0, "test".into()).is_ok(),
            paired.is_some()
        );
    }

    /// A default build refuses Ledger Bonsai before touching the wallet.
    #[cfg(not(feature = "bonsai-hardware"))]
    #[test]
    fn default_build_refuses_ledger_bonsai() {
        use super::*;
        assert!(!ledger_bonsai_owns_proposal(1, "flow".into()));
        let missing = || "/nonexistent/wallet.db".to_string();
        assert_eq!(
            ledger_bonsai_refresh(
                missing(),
                "regtest".into(),
                String::new(),
                String::new(),
                String::new()
            ),
            Err(crate::api::sync::BONSAI_HARDWARE_UNAVAILABLE.into())
        );
        assert_eq!(ledger_bonsai_proposal_coins(1, "flow".into()), 0);
    }
}

/// Operation-local signing events. Closing the observer must not cancel signing.
pub struct LedgerSigningEvent {
    pub phase: String,
    /// Model of the USB device opened for this signing attempt; never cached account metadata.
    pub device_model: Option<String>,
    pub signed_pczt: Option<Vec<u8>>,
    pub signatures: Vec<LedgerActionSig>,
    pub error: Option<String>,
}

/// USB signing with coarse progress and one terminal result, without polling the device.
pub fn ledger_sign_with_progress(
    db_path: String,
    account_uuid: String,
    pczt_bytes: Vec<u8>,
    network: String,
    compact: bool,
    app_support: LedgerAppSupport,
    app_version: Option<String>,
    sink: crate::frb_generated::StreamSink<LedgerSigningEvent>,
) {
    let progress = |phase: &str, device_model: Option<&str>| {
        let _ = sink.add(LedgerSigningEvent {
            phase: phase.into(),
            device_model: device_model.map(str::to_owned),
            signed_pczt: None,
            signatures: vec![],
            error: None,
        });
    };
    let result = (|| -> Result<LedgerSigningEvent, String> {
        let expected = expected_ledger_account(&db_path, &network, &account_uuid)?;
        ledger::validate_pczt_account(&pczt_bytes, expected)?;
        let (signed_pczt, signatures) = if compact {
            (
                None,
                to_action_sigs(ledger::sign_pczt_for_account_with_progress(
                    &pczt_bytes,
                    &progress,
                    app_support,
                    app_version.as_deref(),
                    &expected.device_key(),
                    ledger_viewing_key(&db_path, &network, &account_uuid, app_support)?.as_ref(),
                )?)?,
            )
        } else {
            (
                Some(ledger::sign_pczt_full_for_account_with_progress(
                    &pczt_bytes,
                    &progress,
                    app_support,
                    app_version.as_deref(),
                    &expected.device_key(),
                    ledger_viewing_key(&db_path, &network, &account_uuid, app_support)?.as_ref(),
                )?),
                vec![],
            )
        };
        Ok(LedgerSigningEvent {
            phase: "complete".into(),
            device_model: None,
            signed_pczt,
            signatures,
            error: None,
        })
    })();
    let _ = sink.add(result.unwrap_or_else(|error| LedgerSigningEvent {
        phase: "failed".into(),
        device_model: None,
        signed_pczt: None,
        signatures: vec![],
        error: Some(error),
    }));
}

/// BLE transport for [ledger_export_account_with_receive_key]. Commands are issued by the same Rust signer as USB.
pub fn ledger_mobile_export_account_with_receive_key(
    exchange: impl Fn(LedgerApduCommand) -> DartFnFuture<Vec<u8>> + Send + Sync + 'static,
    account_index: u32,
    network: String,
    app_version: String,
    sink: crate::frb_generated::StreamSink<LedgerExportEvent>,
) -> Result<(), String> {
    #[cfg(all(
        feature = "bonsai-hardware",
        any(target_os = "android", target_os = "ios", target_os = "macos")
    ))]
    {
        ledger::bonsai::with_exchange(Box::new(move |cmd| exchange(to_apdu_command(cmd))), || {
            ledger_export_account_with_receive_key(account_index, network, app_version, sink)
        })
    }
    #[cfg(not(all(
        feature = "bonsai-hardware",
        any(target_os = "android", target_os = "ios", target_os = "macos")
    )))]
    {
        let _ = (exchange, account_index, network, app_version);
        let error = String::from("Ledger BLE Bonsai is unavailable on this platform");
        let _ = sink.add_error(error);
        Ok(())
    }
}

/// BLE transport for [ledger_bonsai_refresh]. Commands are issued by the same Rust signer as USB.
pub fn ledger_mobile_bonsai_refresh(
    exchange: impl Fn(LedgerApduCommand) -> DartFnFuture<Vec<u8>> + Send + Sync + 'static,
    db_path: String,
    network: String,
    lightwalletd_url: String,
    account_uuid: String,
    app_version: String,
) -> Result<bool, String> {
    #[cfg(all(
        feature = "bonsai-hardware",
        any(target_os = "android", target_os = "ios", target_os = "macos")
    ))]
    {
        ledger::bonsai::with_exchange(Box::new(move |cmd| exchange(to_apdu_command(cmd))), || {
            ledger_bonsai_refresh(
                db_path,
                network,
                lightwalletd_url,
                account_uuid,
                app_version,
            )
        })
    }
    #[cfg(not(all(
        feature = "bonsai-hardware",
        any(target_os = "android", target_os = "ios", target_os = "macos")
    )))]
    {
        let _ = (
            exchange,
            db_path,
            network,
            lightwalletd_url,
            account_uuid,
            app_version,
        );
        let error = String::from("Ledger BLE Bonsai is unavailable on this platform");
        Err(error)
    }
}

/// BLE transport for [ledger_bonsai_execute_proposal]. Commands are issued by the same Rust signer as USB.
pub fn ledger_mobile_bonsai_execute_proposal(
    exchange: impl Fn(LedgerApduCommand) -> DartFnFuture<Vec<u8>> + Send + Sync + 'static,
    db_path: String,
    network: String,
    lightwalletd_url: String,
    proposal_id: u64,
    send_flow_id: String,
    app_version: String,
    sink: crate::frb_generated::StreamSink<LedgerBonsaiPaymentEvent>,
) -> Result<(), String> {
    #[cfg(all(
        feature = "bonsai-hardware",
        any(target_os = "android", target_os = "ios", target_os = "macos")
    ))]
    {
        ledger::bonsai::with_exchange(Box::new(move |cmd| exchange(to_apdu_command(cmd))), || {
            ledger_bonsai_execute_proposal(
                db_path,
                network,
                lightwalletd_url,
                proposal_id,
                send_flow_id,
                app_version,
                sink,
            )
        })
    }
    #[cfg(not(all(
        feature = "bonsai-hardware",
        any(target_os = "android", target_os = "ios", target_os = "macos")
    )))]
    {
        let _ = (
            exchange,
            db_path,
            network,
            lightwalletd_url,
            proposal_id,
            send_flow_id,
            app_version,
        );
        let error = String::from("Ledger BLE Bonsai is unavailable on this platform");
        let _ = sink.add_error(error);
        Ok(())
    }
}
