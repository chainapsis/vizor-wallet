//! Ledger Zcash signing and desktop USB transport.
//!
//! Device limits are in `limits`; see `docs/ledger/limitations.md` before
//! changing a product flow. Action capacity and recipient review slots are
//! separate budgets. Every USB operation opens a fresh HID session.

pub(crate) mod account_identity;
pub(crate) mod apdu;
#[cfg(feature = "bonsai-hardware")]
pub(crate) mod bonsai;
pub(crate) mod device_account;
pub(crate) mod limits;
mod operations;
mod parse;
mod serializer;
mod user_address;

pub(crate) use operations::{
    acknowledge as acknowledge_signed_operation, broadcast as broadcast_signed_operation,
    checkpoint as checkpoint_signed_operation,
    checkpoint_batch as checkpoint_signed_operation_batch,
    delete_for_account_with_tx as delete_signed_operations_for_account_with_tx,
    list as list_signed_operations, recover_shield_reservations, SignedOperationMetadata,
};

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
mod transport;

use std::{
    sync::{
        atomic::{AtomicU64, Ordering},
        Mutex,
    },
    thread,
    time::{Duration, Instant},
};

use orchard::ValuePool;
use pczt::roles::signer::{Signer, SpendAuthSignature};

use self::{
    apdu::{ApduCommand, ZCASH_CLA},
    serializer::{packet_p1, packet_p2},
};
use self::{
    parse::{parse_pczt, parse_pczt_with_viewing_key},
    serializer::serialize_pczt,
};

static LEDGER_OPERATION: Mutex<()> = Mutex::new(());
static LEDGER_OPERATION_STATE: OperationState = OperationState::new();
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
static LEDGER_SIGNING_READY_AT: Mutex<Option<Instant>> = Mutex::new(None);
const LEDGER_OPERATION_TIMEOUT: Duration = Duration::from_secs(5 * 60);
const APP_TRANSITION_TIMEOUT: Duration = Duration::from_secs(10);
const APP_TRANSITION_POLL_INTERVAL: Duration = Duration::from_millis(200);
const SIGNING_STATUS_COOLDOWN: Duration = Duration::from_secs(4);
const SIGNING_STATUS_POLL_INTERVAL: Duration = Duration::from_millis(100);
/// What the connected Zcash app can sign, from its version; see
/// `ledgerAppSupport` in `lib/src/features/ledger/ledger_capability.dart`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LedgerAppSupport {
    /// A memo the app shows as a hash (3.9.4).
    pub memo_hash: bool,
    /// The NU7 consensus branch (3.10.0).
    pub nu7_branch: bool,
    /// An Orchard spend paying into Ironwood (3.10.0).
    pub orchard_to_ironwood: bool,
    /// Display the entered unified address (3.11.0).
    pub user_address: bool,
    /// The NU8 consensus branch (3.12.0).
    pub nu8_branch: bool,
}

impl LedgerAppSupport {
    /// 3.12.0.
    pub(crate) const NEWEST: Self = Self {
        memo_hash: true,
        nu7_branch: true,
        orchard_to_ironwood: true,
        user_address: true,
        nu8_branch: true,
    };
    /// 3.9.3, the oldest app Vizor signs with.
    #[cfg(test)]
    pub(crate) const OLDEST: Self = Self {
        memo_hash: false,
        nu7_branch: false,
        orchard_to_ironwood: false,
        user_address: false,
        nu8_branch: false,
    };
}

const ZCASH_APP_NAME: &str = "Zcash";
/// The testnet build of the Zcash app, which derives at coin type 1. Ledger
/// Bonsai testing on Regtest runs it too.
const ZCASH_TESTNET_APP_NAME: &str = "Zcash Test";
const DASHBOARD_APP_NAMES: [&str; 3] = ["BOLOS", "OLOS", "OLOS\0"];
/// Leads errors where the device's signatures verify against keys other than
/// this account's, so the UI can ask for the Ledger that holds the account.
const SIGNATURE_MISMATCH_PREFIX: &str = "ledger_signature_mismatch: ";
/// Keep this string identical to `ledgerAppChangedError` in
/// `lib/src/features/ledger/services/ledger_failure_guidance.dart`.
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
const LEDGER_APP_CHANGED: &str = "Your Ledger changed. Keep one Ledger connected and try again.";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeviceAppInfo {
    pub name: String,
    pub version: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct ExpectedAccount {
    pub account_index: u32,
    pub coin_type: u32,
    pub seed_fingerprint: [u8; 32],
    pub device_public_key: [u8; 33],
}

impl ExpectedAccount {
    pub(crate) fn device_key(self) -> device_account::DeviceAccountKey {
        device_account::DeviceAccountKey {
            account_index: self.account_index,
            coin_type: self.coin_type,
            public_key: self.device_public_key,
        }
    }
}

struct OperationState {
    next: AtomicU64,
    active: AtomicU64,
    cancelled: AtomicU64,
}

impl OperationState {
    const fn new() -> Self {
        Self {
            next: AtomicU64::new(0),
            active: AtomicU64::new(0),
            cancelled: AtomicU64::new(0),
        }
    }

    fn begin(&self) -> u64 {
        let generation = self.next.fetch_add(1, Ordering::SeqCst).wrapping_add(1);
        assert_ne!(generation, 0, "Ledger operation generation exhausted");
        self.active.store(generation, Ordering::SeqCst);
        generation
    }

    fn finish(&self, generation: u64) {
        let _ = self
            .active
            .compare_exchange(generation, 0, Ordering::SeqCst, Ordering::SeqCst);
    }

    fn cancel_active(&self) {
        let generation = self.active.load(Ordering::SeqCst);
        if generation != 0 {
            self.cancelled.store(generation, Ordering::SeqCst);
        }
    }

    fn is_cancelled(&self, generation: u64) -> bool {
        self.cancelled.load(Ordering::SeqCst) == generation
    }
}

#[derive(Clone, Copy)]
pub(super) struct OperationContext {
    generation: u64,
    deadline: Instant,
}

impl OperationContext {
    pub(super) fn check(&self) -> Result<(), String> {
        self.check_at(Instant::now())
    }

    fn check_at(&self, now: Instant) -> Result<(), String> {
        classify_operation_state(
            LEDGER_OPERATION_STATE.is_cancelled(self.generation),
            now >= self.deadline,
        )
    }

    #[cfg(feature = "bonsai-hardware")]
    fn refresh_after_signature(&mut self, now: Instant) -> Result<(), String> {
        self.check_at(now)?;
        self.deadline = now + LEDGER_OPERATION_TIMEOUT;
        Ok(())
    }

    pub(super) fn remaining(&self) -> Duration {
        self.deadline.saturating_duration_since(Instant::now())
    }
}

struct OperationGuard {
    _lock: std::sync::MutexGuard<'static, ()>,
    context: OperationContext,
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
struct SigningStatusCooldownGuard;

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
impl Drop for SigningStatusCooldownGuard {
    fn drop(&mut self) {
        if let Ok(mut ready_at) = LEDGER_SIGNING_READY_AT.lock() {
            *ready_at = Some(Instant::now() + SIGNING_STATUS_COOLDOWN);
        }
    }
}

impl OperationGuard {
    fn context(&self) -> OperationContext {
        self.context
    }
}

impl Drop for OperationGuard {
    fn drop(&mut self) {
        LEDGER_OPERATION_STATE.finish(self.context.generation);
    }
}

#[derive(Debug, Clone)]
struct TransparentInputSignature {
    signature: Vec<u8>,
    sighash_type: u8,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SignatureRequest {
    Transparent {
        input_index: usize,
    },
    Shielded {
        pool: ValuePool,
        action_index: usize,
        instruction: u8,
    },
}

pub(crate) fn validate_pczt_account(
    pczt_bytes: &[u8],
    expected: ExpectedAccount,
) -> Result<(), String> {
    let parsed = parse_pczt(pczt_bytes)?;
    if parsed.global.coin_type != expected.coin_type {
        return Err(format!(
            "Ledger PCZT coin type {} does not match expected coin type {}",
            parsed.global.coin_type, expected.coin_type
        ));
    }

    for (index, input) in parsed.transparent_inputs.iter().enumerate() {
        validate_transparent_derivation(
            &input.derivation,
            expected,
            &format!("transparent input {index}"),
            true,
        )?;
    }
    for (index, output) in parsed.transparent_outputs.iter().enumerate() {
        if let Some(derivation) = output.derivation.as_ref() {
            validate_transparent_derivation(
                derivation,
                expected,
                &format!("transparent output {index}"),
                false,
            )?;
        }
    }
    if let Some(bundle) = parsed.orchard_bundle.as_ref() {
        for (index, action) in bundle.actions.iter().enumerate() {
            validate_shielded_derivation(
                &action.signing_path,
                &action.seed_fingerprint,
                expected,
                &format!("Orchard action {index}"),
            )?;
        }
    }
    if let Some(bundle) = parsed.ironwood_bundle.as_ref() {
        for (index, action) in bundle.actions.iter().enumerate() {
            validate_shielded_derivation(
                &action.action.signing_path,
                &action.action.seed_fingerprint,
                expected,
                &format!("Ironwood action {index}"),
            )?;
        }
    }
    Ok(())
}

fn validate_transparent_derivation(
    derivation: &parse::Bip32Derivation,
    expected: ExpectedAccount,
    label: &str,
    allow_ephemeral_scope: bool,
) -> Result<(), String> {
    const HARDENED: u32 = 0x8000_0000;
    let expected_path = [
        HARDENED | 44,
        HARDENED | expected.coin_type,
        HARDENED | expected.account_index,
    ];
    let path = &derivation.signing_path;
    let valid_scope = path
        .get(3)
        .is_some_and(|scope| matches!(*scope, 0 | 1) || (allow_ephemeral_scope && *scope == 2));
    let valid_suffix = path.len() == 5 && valid_scope && path[4] & HARDENED == 0;
    if path.get(..3) != Some(expected_path.as_slice()) || !valid_suffix {
        return Err(format!(
            "Ledger {label} derivation path does not belong to account {}",
            expected.account_index
        ));
    }
    validate_fingerprint(&derivation.seed_fingerprint, expected, label)
}

fn validate_shielded_derivation(
    path: &[u32],
    fingerprint: &[u8; 32],
    expected: ExpectedAccount,
    label: &str,
) -> Result<(), String> {
    const HARDENED: u32 = 0x8000_0000;
    let expected_path = [
        HARDENED | 32,
        HARDENED | expected.coin_type,
        HARDENED | expected.account_index,
    ];
    if path != expected_path {
        return Err(format!(
            "Ledger {label} derivation path does not belong to account {}",
            expected.account_index
        ));
    }
    validate_fingerprint(fingerprint, expected, label)
}

fn validate_fingerprint(
    fingerprint: &[u8; 32],
    expected: ExpectedAccount,
    label: &str,
) -> Result<(), String> {
    if fingerprint != &expected.seed_fingerprint {
        Err(format!(
            "Ledger {label} seed fingerprint does not match the selected account"
        ))
    } else {
        Ok(())
    }
}

/// Builds the complete ordered APDU exchange for compact shielded signing.
#[cfg(test)]
pub(crate) fn build_pczt_signing_plan(
    pczt_bytes: &[u8],
    app_support: LedgerAppSupport,
) -> Result<Vec<ApduCommand>, String> {
    build_signing_plan(pczt_bytes, false, app_support, None).map(|(commands, _)| commands)
}

/// Builds the complete ordered APDU exchange for a fully signed PCZT.
#[cfg(any(test, feature = "bonsai-hardware"))]
pub(crate) fn build_pczt_full_signing_plan(
    pczt_bytes: &[u8],
    app_support: LedgerAppSupport,
) -> Result<Vec<ApduCommand>, String> {
    build_signing_plan(pczt_bytes, true, app_support, None).map(|(commands, _)| commands)
}

pub(crate) fn build_account_signing_plan(
    pczt_bytes: &[u8],
    full: bool,
    app_support: LedgerAppSupport,
    viewing_key: Option<&orchard::keys::FullViewingKey>,
) -> Result<Vec<ApduCommand>, String> {
    build_signing_plan(pczt_bytes, full, app_support, viewing_key).map(|(commands, _)| commands)
}

/// Validates raw status-bearing responses and returns compact shielded signatures.
pub fn finalize_pczt_signing(
    pczt_bytes: &[u8],
    responses: &[Vec<u8>],
) -> Result<Vec<SpendAuthSignature>, String> {
    // The device already answered this plan, so no app limit applies.
    let (commands, requests) =
        build_signing_plan(pczt_bytes, false, LedgerAppSupport::NEWEST, None)?;
    let (_, shielded) = decode_signing_responses(&commands, &requests, responses)?;
    preflight_device_signatures(pczt_bytes, &shielded)?;
    Ok(shielded)
}

/// Validates raw status-bearing responses, applies every signature, and returns a signed PCZT.
pub fn finalize_pczt_full_signing(
    pczt_bytes: &[u8],
    responses: &[Vec<u8>],
) -> Result<Vec<u8>, String> {
    let parsed = parse_pczt(pczt_bytes)?;
    // The device already answered this plan, so no app limit applies.
    let (commands, requests) =
        build_signing_plan(pczt_bytes, true, LedgerAppSupport::NEWEST, None)?;
    let (transparent, shielded) = decode_signing_responses(&commands, &requests, responses)?;
    apply_signatures(pczt_bytes, &parsed, &transparent, &shielded)
}

fn build_signing_plan(
    pczt_bytes: &[u8],
    include_transparent: bool,
    app_support: LedgerAppSupport,
    viewing_key: Option<&orchard::keys::FullViewingKey>,
) -> Result<(Vec<ApduCommand>, Vec<SignatureRequest>), String> {
    let parsed =
        parse_pczt_with_viewing_key(pczt_bytes, viewing_key.filter(|_| app_support.user_address))?;
    if !include_transparent && !parsed.transparent_inputs.is_empty() {
        return Err(
            "PCZT has transparent inputs; use sign_pczt_full so Ledger produces every signature after one review"
                .into(),
        );
    }

    let serialized = serialize_pczt(&parsed, app_support)?;
    let mut commands = Vec::new();
    for command in serialized {
        let total = command.packets.len();
        if total == 0 {
            return Err("Ledger PCZT command has no packets".into());
        }
        for (index, data) in command.packets.into_iter().enumerate() {
            commands.push(ApduCommand {
                cla: ZCASH_CLA,
                ins: command.instruction,
                p1: packet_p1(index, total),
                p2: packet_p2(index, total, command.finishes_pczt),
                data,
            });
        }
    }

    let mut requests = Vec::new();
    if include_transparent {
        requests.extend(
            (0..parsed.transparent_inputs.len())
                .map(|input_index| SignatureRequest::Transparent { input_index }),
        );
    }
    if let Some(bundle) = &parsed.orchard_bundle {
        requests.extend(
            bundle
                .actions
                .iter()
                .enumerate()
                .filter(|(_, action)| action.spend_value != 0)
                .map(|(action_index, _)| SignatureRequest::Shielded {
                    pool: ValuePool::Orchard,
                    action_index,
                    instruction: 0x57,
                }),
        );
    }
    if let Some(bundle) = &parsed.ironwood_bundle {
        requests.extend(
            bundle
                .actions
                .iter()
                .enumerate()
                .filter(|(_, action)| action.action.spend_value != 0)
                .map(|(action_index, _)| SignatureRequest::Shielded {
                    pool: ValuePool::Ironwood,
                    action_index,
                    instruction: 0x59,
                }),
        );
    }
    if requests.is_empty() {
        return Err(if include_transparent {
            "PCZT has no real transparent, Orchard, or Ironwood spends for Ledger to sign".into()
        } else {
            "PCZT has no real Orchard or Ironwood spends for Ledger to sign".into()
        });
    }

    for request in &requests {
        let (ins, p2) = match request {
            SignatureRequest::Transparent { input_index } => (0x55, *input_index),
            SignatureRequest::Shielded {
                action_index,
                instruction,
                ..
            } => (*instruction, *action_index),
        };
        commands.push(ApduCommand {
            cla: ZCASH_CLA,
            ins,
            p1: 0,
            p2: u8::try_from(p2).map_err(|_| "Ledger signing index exceeds the APDU range")?,
            data: Vec::new(),
        });
    }
    Ok((commands, requests))
}

fn decode_signing_responses(
    commands: &[ApduCommand],
    requests: &[SignatureRequest],
    responses: &[Vec<u8>],
) -> Result<(Vec<TransparentInputSignature>, Vec<SpendAuthSignature>), String> {
    let payloads = responses
        .iter()
        .enumerate()
        .map(|(index, response)| {
            if index >= commands.len() {
                return Err(format!(
                    "Ledger returned {} APDU response(s); expected {}",
                    responses.len(),
                    commands.len()
                ));
            }
            apdu::decode_raw_response(response)
        })
        .collect::<Result<Vec<_>, _>>()?;
    if responses.len() != commands.len() {
        return Err(format!(
            "Ledger returned {} APDU response(s); expected {}",
            responses.len(),
            commands.len()
        ));
    }
    let packet_count = commands.len() - requests.len();
    for (index, payload) in payloads[..packet_count].iter().enumerate() {
        if !payload.is_empty() {
            return Err(format!(
                "Ledger PCZT APDU {} returned unexpected response data",
                index + 1
            ));
        }
    }

    let mut transparent = Vec::new();
    let mut shielded = Vec::new();
    for (request, payload) in requests.iter().zip(&payloads[packet_count..]) {
        match request {
            SignatureRequest::Transparent { input_index } => transparent.push(
                decode_transparent_signature(payload.clone()).map_err(|error| {
                    format!("Ledger transparent signature {input_index} is invalid: {error}")
                })?,
            ),
            SignatureRequest::Shielded {
                pool, action_index, ..
            } => {
                let signature: [u8; 64] = payload.as_slice().try_into().map_err(|_| {
                    format!(
                        "Ledger returned a {}-byte spend authorization signature; expected 64",
                        payload.len()
                    )
                })?;
                if signature.iter().all(|byte| *byte == 0) {
                    return Err("Ledger returned an all-zero spend authorization signature".into());
                }
                shielded.push(SpendAuthSignature::from_parts(
                    *pool,
                    *action_index,
                    signature,
                ));
            }
        }
    }
    Ok((transparent, shielded))
}

fn decode_transparent_signature(response: Vec<u8>) -> Result<TransparentInputSignature, String> {
    if !(9..=73).contains(&response.len()) {
        return Err(format!(
            "returned {} bytes; expected DER plus sighash type",
            response.len()
        ));
    }
    let (signature, sighash_type) = response.split_at(response.len() - 1);
    if signature[0] & 0xfe != 0x30 {
        return Err("invalid DER sequence tag".into());
    }
    if signature[1] as usize + 2 != signature.len() {
        return Err("invalid DER length".into());
    }
    Ok(TransparentInputSignature {
        signature: signature.to_vec(),
        sighash_type: sighash_type[0],
    })
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
pub fn get_device_app() -> Result<DeviceAppInfo, String> {
    let operation = lock_operation()?;
    read_device_app(operation.context())
}

#[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
pub fn get_device_app() -> Result<DeviceAppInfo, String> {
    Err(unsupported_platform())
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
pub fn open_zcash_app(coin_type: u32) -> Result<DeviceAppInfo, String> {
    let operation = lock_operation()?;
    let context = operation.context();
    let app_name = zcash_app_name(coin_type);
    let current = read_device_app(context)?;
    if current.name == app_name {
        return Ok(current);
    }

    if !is_dashboard_app(&current.name) {
        let transport = transport::LedgerTransport::connect(context)?;
        transport.close_app()?;
        drop(transport);
        wait_for_device_app(context, is_dashboard_app, "Ledger dashboard")?;
    }

    let transport = transport::LedgerTransport::connect(context)?;
    transport.open_app(app_name)?;
    drop(transport);
    wait_for_device_app(context, |name| name == app_name, &format!("{app_name} app"))
}

#[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
pub fn open_zcash_app(_coin_type: u32) -> Result<DeviceAppInfo, String> {
    Err(unsupported_platform())
}

/// App readiness opens its own USB session, and every session takes the first
/// Ledger it finds. UFVK export and signing proceed only on the app readiness
/// verified, so a swapped or second Ledger never answers for another version.
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
fn require_readiness_app(
    app: &transport::RunningDeviceApp,
    expected_version: &str,
) -> Result<(), String> {
    if is_zcash_app(&app.name) && app.version == expected_version {
        Ok(())
    } else {
        Err(LEDGER_APP_CHANGED.into())
    }
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
fn read_device_app(context: OperationContext) -> Result<DeviceAppInfo, String> {
    let app = transport::LedgerTransport::connect(context)?.current_app()?;
    Ok(DeviceAppInfo {
        name: app.name,
        version: app.version,
    })
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
fn wait_for_device_app(
    context: OperationContext,
    matches: impl Fn(&str) -> bool,
    expected: &str,
) -> Result<DeviceAppInfo, String> {
    let deadline = Instant::now() + APP_TRANSITION_TIMEOUT;

    loop {
        context.check()?;
        let observation = match read_device_app(context) {
            Ok(app) if matches(&app.name) => return Ok(app),
            Ok(app) => format!("the device reported {} {}", app.name, app.version),
            Err(error) if is_terminal_app_transition_error(&error) => return Err(error),
            Err(error) => error,
        };

        if Instant::now() >= deadline {
            return Err(format!(
                "Ledger did not become ready in {expected} after switching apps: {observation}"
            ));
        }
        thread::sleep(APP_TRANSITION_POLL_INTERVAL);
    }
}

/// Whether this process pairs Ledger accounts on Testnet. Only a `bonsai-hardware`
/// build serving a Bonsai Testnet does, through the testnet build of the Zcash app.
pub(crate) fn pairs_on_testnet() -> bool {
    #[cfg(feature = "bonsai-hardware")]
    {
        crate::wallet::network::bonsai_activation(crate::wallet::network::WalletNetwork::Test)
            .is_some()
    }
    #[cfg(not(feature = "bonsai-hardware"))]
    {
        false
    }
}

/// The Zcash app this process pairs with (see [`pairs_on_testnet`]). Keep in
/// step with `ledgerZcashAppName` in
/// `lib/src/features/ledger/widgets/ledger_device_app_prompt.dart`.
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
fn zcash_app_name(coin_type: u32) -> &'static str {
    if coin_type == 1 && cfg!(feature = "bonsai-hardware") {
        ZCASH_TESTNET_APP_NAME
    } else {
        ZCASH_APP_NAME
    }
}

/// Whether `name` is the Zcash app this process pairs with, or in a `bonsai-hardware`
/// build also the testnet build that Regtest testing runs.
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
fn is_zcash_app(name: &str) -> bool {
    #[cfg(feature = "bonsai-hardware")]
    if name == ZCASH_TESTNET_APP_NAME {
        return true;
    }
    name == ZCASH_APP_NAME
}

fn is_dashboard_app(name: &str) -> bool {
    DASHBOARD_APP_NAMES.contains(&name)
}

fn is_terminal_app_transition_error(error: &str) -> bool {
    matches!(
        apdu::ledger_status_word(error),
        Some(
            0x5515 | 0x6982 | 0x5303 | 0x5502 | 0x6807 | 0x5501 | 0x6985 | 0x6a80 | 0x6e00 | 0x6d00
        )
    ) || error.contains("locked")
        || error.contains("PIN is not set")
        || error.contains("not installed")
        || error.contains("rejected")
        || error.contains("does not support this command")
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
pub fn get_ufvk(
    account_index: u32,
    coin_type: u32,
    expected_app_version: Option<&str>,
) -> Result<String, String> {
    let operation = lock_operation()?;
    let transport = transport::LedgerTransport::connect_ufvk(operation.context())?;
    if let Some(version) = expected_app_version {
        require_readiness_app(&transport.current_app()?, version)?;
    }
    transport.run_export(|device| device.ufvk(account_index, coin_type))
}

#[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
pub fn get_ufvk(
    _account_index: u32,
    _coin_type: u32,
    _expected_app_version: Option<&str>,
) -> Result<String, String> {
    Err(unsupported_platform())
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
pub fn sign_pczt(
    pczt_bytes: &[u8],
    app_support: LedgerAppSupport,
    expected_app_version: Option<&str>,
) -> Result<Vec<SpendAuthSignature>, String> {
    sign_pczt_with_progress(pczt_bytes, &|_, _| {}, app_support, expected_app_version)
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
pub fn sign_pczt_with_progress(
    pczt_bytes: &[u8],
    progress: &dyn Fn(&str, Option<&str>),
    app_support: LedgerAppSupport,
    expected_app_version: Option<&str>,
) -> Result<Vec<SpendAuthSignature>, String> {
    // Raw developer/canary entry point, without a wallet account context.
    sign_pczt_inner(
        pczt_bytes,
        progress,
        app_support,
        expected_app_version,
        None,
        None,
    )
}

/// Product signing checks the wallet account on this same transport before
/// streaming any PCZT fields. Raw canaries remain separate from this boundary.
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
pub(crate) fn sign_pczt_for_account_with_progress(
    pczt_bytes: &[u8],
    progress: &dyn Fn(&str, Option<&str>),
    app_support: LedgerAppSupport,
    expected_app_version: Option<&str>,
    account_key: &device_account::DeviceAccountKey,
    viewing_key: Option<&orchard::keys::FullViewingKey>,
) -> Result<Vec<SpendAuthSignature>, String> {
    sign_pczt_inner(
        pczt_bytes,
        progress,
        app_support,
        expected_app_version,
        Some(account_key),
        viewing_key,
    )
}

#[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
pub(crate) fn sign_pczt_for_account_with_progress(
    _pczt_bytes: &[u8],
    _progress: &dyn Fn(&str, Option<&str>),
    _app_support: LedgerAppSupport,
    _expected_app_version: Option<&str>,
    _account_key: &device_account::DeviceAccountKey,
    _viewing_key: Option<&orchard::keys::FullViewingKey>,
) -> Result<Vec<SpendAuthSignature>, String> {
    Err(unsupported_platform())
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
fn sign_pczt_inner(
    pczt_bytes: &[u8],
    progress: &dyn Fn(&str, Option<&str>),
    app_support: LedgerAppSupport,
    expected_app_version: Option<&str>,
    account_key: Option<&device_account::DeviceAccountKey>,
    viewing_key: Option<&orchard::keys::FullViewingKey>,
) -> Result<Vec<SpendAuthSignature>, String> {
    let parsed =
        parse_pczt_with_viewing_key(pczt_bytes, viewing_key.filter(|_| app_support.user_address))?;
    if !parsed.transparent_inputs.is_empty() {
        return Err(
            "PCZT has transparent inputs; use sign_pczt_full so Ledger produces every signature after one review"
                .into(),
        );
    }
    let commands = serialize_pczt(&parsed, app_support)?;

    let mut requests = Vec::new();
    if let Some(bundle) = &parsed.orchard_bundle {
        requests.extend(
            bundle
                .actions
                .iter()
                .enumerate()
                .filter(|(_, action)| action.spend_value != 0)
                .map(|(index, _)| (ValuePool::Orchard, index, 0x57)),
        );
    }
    if let Some(bundle) = &parsed.ironwood_bundle {
        requests.extend(
            bundle
                .actions
                .iter()
                .enumerate()
                .filter(|(_, action)| action.action.spend_value != 0)
                .map(|(index, _)| (ValuePool::Ironwood, index, 0x59)),
        );
    }
    if requests.is_empty() {
        return Err("PCZT has no real Orchard or Ironwood spends for Ledger to sign".into());
    }

    let operation = lock_operation()?;
    let _signing_status_cooldown = SigningStatusCooldownGuard;
    let transport = transport::LedgerTransport::connect_signing(operation.context())?;
    if let Some(version) = expected_app_version {
        require_readiness_app(&transport.current_app()?, version)?;
    }
    if let Some(account_key) = account_key {
        transport.verify_account(account_key)?;
    }
    transport.send_pczt_with_progress(&commands, progress)?;
    progress("finishing", transport.device_model());

    let signatures = requests
        .into_iter()
        .map(|(pool, action_index, instruction)| {
            transport
                .sign_action(instruction, action_index)
                .map(|signature| SpendAuthSignature::from_parts(pool, action_index, signature))
        })
        .collect::<Result<Vec<_>, _>>()?;

    preflight_device_signatures(pczt_bytes, &signatures)?;
    Ok(signatures)
}

#[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
pub fn sign_pczt(
    _pczt_bytes: &[u8],
    _app_support: LedgerAppSupport,
    _expected_app_version: Option<&str>,
) -> Result<Vec<SpendAuthSignature>, String> {
    Err(unsupported_platform())
}

#[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
pub fn sign_pczt_with_progress(
    _pczt_bytes: &[u8],
    _progress: &dyn Fn(&str, Option<&str>),
    _app_support: LedgerAppSupport,
    _expected_app_version: Option<&str>,
) -> Result<Vec<SpendAuthSignature>, String> {
    Err(unsupported_platform())
}

/// Streams one PCZT to Ledger for a single transaction review, requests every
/// transparent and Orchard-family signature it requires, verifies those
/// signatures through the PCZT Signer role, and returns the signed PCZT.
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
pub fn sign_pczt_full(
    pczt_bytes: &[u8],
    app_support: LedgerAppSupport,
    expected_app_version: Option<&str>,
) -> Result<Vec<u8>, String> {
    sign_pczt_full_with_progress(pczt_bytes, &|_, _| {}, app_support, expected_app_version)
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
pub fn sign_pczt_full_with_progress(
    pczt_bytes: &[u8],
    progress: &dyn Fn(&str, Option<&str>),
    app_support: LedgerAppSupport,
    expected_app_version: Option<&str>,
) -> Result<Vec<u8>, String> {
    // Raw developer/canary entry point, without a wallet account context.
    sign_pczt_full_inner(
        pczt_bytes,
        progress,
        app_support,
        expected_app_version,
        None,
        None,
    )
}

/// Product signing checks the wallet account on this same transport before
/// streaming any PCZT fields. Raw canaries remain separate from this boundary.
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
pub(crate) fn sign_pczt_full_for_account_with_progress(
    pczt_bytes: &[u8],
    progress: &dyn Fn(&str, Option<&str>),
    app_support: LedgerAppSupport,
    expected_app_version: Option<&str>,
    account_key: &device_account::DeviceAccountKey,
    viewing_key: Option<&orchard::keys::FullViewingKey>,
) -> Result<Vec<u8>, String> {
    sign_pczt_full_inner(
        pczt_bytes,
        progress,
        app_support,
        expected_app_version,
        Some(account_key),
        viewing_key,
    )
}

#[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
pub(crate) fn sign_pczt_full_for_account_with_progress(
    _pczt_bytes: &[u8],
    _progress: &dyn Fn(&str, Option<&str>),
    _app_support: LedgerAppSupport,
    _expected_app_version: Option<&str>,
    _account_key: &device_account::DeviceAccountKey,
    _viewing_key: Option<&orchard::keys::FullViewingKey>,
) -> Result<Vec<u8>, String> {
    Err(unsupported_platform())
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
fn sign_pczt_full_inner(
    pczt_bytes: &[u8],
    progress: &dyn Fn(&str, Option<&str>),
    app_support: LedgerAppSupport,
    expected_app_version: Option<&str>,
    account_key: Option<&device_account::DeviceAccountKey>,
    viewing_key: Option<&orchard::keys::FullViewingKey>,
) -> Result<Vec<u8>, String> {
    let parsed =
        parse_pczt_with_viewing_key(pczt_bytes, viewing_key.filter(|_| app_support.user_address))?;
    let commands = serialize_pczt(&parsed, app_support)?;

    let transparent_requests = 0..parsed.transparent_inputs.len();
    let mut shielded_requests = Vec::new();
    if let Some(bundle) = &parsed.orchard_bundle {
        shielded_requests.extend(
            bundle
                .actions
                .iter()
                .enumerate()
                .filter(|(_, action)| action.spend_value != 0)
                .map(|(index, _)| (ValuePool::Orchard, index, 0x57)),
        );
    }
    if let Some(bundle) = &parsed.ironwood_bundle {
        shielded_requests.extend(
            bundle
                .actions
                .iter()
                .enumerate()
                .filter(|(_, action)| action.action.spend_value != 0)
                .map(|(index, _)| (ValuePool::Ironwood, index, 0x59)),
        );
    }

    if transparent_requests.is_empty() && shielded_requests.is_empty() {
        return Err(
            "PCZT has no real transparent, Orchard, or Ironwood spends for Ledger to sign".into(),
        );
    }

    let operation = lock_operation()?;
    let _signing_status_cooldown = SigningStatusCooldownGuard;
    let transport = transport::LedgerTransport::connect_signing(operation.context())?;
    if let Some(version) = expected_app_version {
        require_readiness_app(&transport.current_app()?, version)?;
    }
    if let Some(account_key) = account_key {
        transport.verify_account(account_key)?;
    }
    transport.send_pczt_with_progress(&commands, progress)?;
    progress("finishing", transport.device_model());

    // Request transparent signatures first, matching the order in which the app
    // receives the PCZT bundles. The device resets its signing state only after
    // every requested transparent and shielded signature has been produced.
    let transparent_signatures = transparent_requests
        .map(|input_index| {
            transport
                .sign_transparent_input(input_index)
                .map(|signature| TransparentInputSignature {
                    signature: signature.signature,
                    sighash_type: signature.sighash_type,
                })
        })
        .collect::<Result<Vec<_>, _>>()?;

    let shielded_signatures = shielded_requests
        .into_iter()
        .map(|(pool, action_index, instruction)| {
            transport
                .sign_action(instruction, action_index)
                .map(|signature| SpendAuthSignature::from_parts(pool, action_index, signature))
        })
        .collect::<Result<Vec<_>, _>>()?;

    apply_signatures(
        pczt_bytes,
        &parsed,
        &transparent_signatures,
        &shielded_signatures,
    )
}

#[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
pub fn sign_pczt_full(
    _pczt_bytes: &[u8],
    _app_support: LedgerAppSupport,
    _expected_app_version: Option<&str>,
) -> Result<Vec<u8>, String> {
    Err(unsupported_platform())
}

#[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
pub fn sign_pczt_full_with_progress(
    _pczt_bytes: &[u8],
    _progress: &dyn Fn(&str, Option<&str>),
    _app_support: LedgerAppSupport,
    _expected_app_version: Option<&str>,
) -> Result<Vec<u8>, String> {
    Err(unsupported_platform())
}

fn signature_mismatch(message: String) -> String {
    format!("{SIGNATURE_MISMATCH_PREFIX}{message}")
}

/// Whether applying a transparent signature failed because the signature did
/// not verify, rather than because the PCZT input was malformed or incomplete.
fn is_transparent_signature_verification_failure(error: &pczt::roles::signer::Error) -> bool {
    matches!(
        error,
        pczt::roles::signer::Error::TransparentSign(
            transparent::pczt::SignerError::InvalidExternalSignature
        )
    )
}

fn preflight_device_signatures(
    pczt_bytes: &[u8],
    signatures: &[SpendAuthSignature],
) -> Result<(), String> {
    crate::wallet::sync::check_orchard_spend_auth_signatures(pczt_bytes, signatures)
        .map_err(device_signature_error)
}

fn device_signature_error(error: crate::wallet::sync::SpendAuthSignatureError) -> String {
    match error {
        crate::wallet::sync::SpendAuthSignatureError::Mismatch(message) => {
            signature_mismatch(message)
        }
        crate::wallet::sync::SpendAuthSignatureError::Invalid(message) => message,
    }
}

fn apply_signatures(
    pczt_bytes: &[u8],
    parsed: &parse::ParsedPczt,
    transparent_signatures: &[TransparentInputSignature],
    shielded_signatures: &[SpendAuthSignature],
) -> Result<Vec<u8>, String> {
    if transparent_signatures.len() != parsed.transparent_inputs.len() {
        return Err(format!(
            "Ledger returned {} transparent signature(s); expected {}",
            transparent_signatures.len(),
            parsed.transparent_inputs.len()
        ));
    }

    preflight_device_signatures(pczt_bytes, shielded_signatures)?;

    let pczt = crate::wallet::sync::parse_payment_pczt(pczt_bytes)?;

    // The upstream transparent Signer locates the validating pubkey for a P2PKH
    // input through its hash160 preimage map. Ledger already required exactly one
    // BIP-32 pubkey per input, so provide that same public data to the Signer role.
    let mut updater = pczt::roles::updater::Updater::new(pczt);
    if !parsed.transparent_inputs.is_empty() {
        updater = updater
            .update_transparent_with(|mut bundle| {
                for (index, input) in parsed.transparent_inputs.iter().enumerate() {
                    bundle.update_input_with(index, |mut input_updater| {
                        input_updater.set_hash160_preimage(input.derivation.pubkey.to_vec());
                        Ok(())
                    })?;
                }
                Ok(())
            })
            .map_err(|e| format!("Prepare transparent PCZT signature validation: {e:?}"))?;
    }

    let mut signer =
        Signer::new(updater.finish()).map_err(|e| format!("Create Ledger PCZT signer: {e:?}"))?;

    for (input_index, (input, ledger_signature)) in parsed
        .transparent_inputs
        .iter()
        .zip(transparent_signatures)
        .enumerate()
    {
        if ledger_signature.sighash_type != input.sighash_type {
            return Err(format!(
                "Ledger transparent signature {input_index} used sighash type {:#04x}; expected {:#04x}",
                ledger_signature.sighash_type, input.sighash_type
            ));
        }

        let mut der = ledger_signature.signature.clone();
        let Some(sequence_tag) = der.first_mut() else {
            return Err(format!(
                "Ledger transparent signature {input_index} is empty"
            ));
        };
        // Ledger stores the derived public key's Y parity in the low bit of the
        // usual 0x30 DER sequence tag. It is metadata, not part of the signature.
        *sequence_tag &= 0xfe;
        let signature = secp256k1::ecdsa::Signature::from_der(&der)
            .map_err(|e| format!("Parse Ledger transparent signature {input_index} as DER: {e}"))?;

        signer
            .append_transparent_signature(input_index, signature)
            .map_err(|e| {
                let message = format!("Validate Ledger transparent signature {input_index}: {e:?}");
                // Only a signature that fails verification means the device
                // signed with another key; the rest are PCZT construction bugs.
                if is_transparent_signature_verification_failure(&e) {
                    signature_mismatch(message)
                } else {
                    message
                }
            })?;
    }

    for signature in shielded_signatures {
        signer
            .apply_orchard_spend_auth_signature(signature)
            .map_err(|e| {
                signature_mismatch(format!(
                    "Apply Ledger {:?} signature at action {}: {e:?}",
                    signature.value_pool(),
                    signature.action_index()
                ))
            })?;
    }

    signer
        .finish()
        .serialize()
        .map_err(|e| format!("Serialize Ledger-signed PCZT: {e:?}"))
}

pub fn cancel_operation() {
    LEDGER_OPERATION_STATE.cancel_active();
}

fn lock_operation() -> Result<OperationGuard, String> {
    let lock = LEDGER_OPERATION
        .lock()
        .map_err(|_| "Ledger operation lock was poisoned".to_string())?;
    let generation = LEDGER_OPERATION_STATE.begin();
    let guard = OperationGuard {
        _lock: lock,
        context: OperationContext {
            generation,
            deadline: Instant::now() + LEDGER_OPERATION_TIMEOUT,
        },
    };
    #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
    wait_for_signing_status(guard.context())?;
    Ok(guard)
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
fn wait_for_signing_status(operation: OperationContext) -> Result<(), String> {
    loop {
        operation.check()?;
        let remaining = {
            let ready_at = LEDGER_SIGNING_READY_AT
                .lock()
                .map_err(|_| "Ledger signing cooldown lock was poisoned".to_string())?;
            signing_status_cooldown_remaining(*ready_at, Instant::now())
        };
        if remaining.is_zero() {
            return Ok(());
        }
        thread::sleep(remaining.min(SIGNING_STATUS_POLL_INTERVAL));
    }
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
fn signing_status_cooldown_remaining(ready_at: Option<Instant>, now: Instant) -> Duration {
    ready_at
        .map(|ready_at| ready_at.saturating_duration_since(now))
        .unwrap_or_default()
}

/// Waits out the status screen the Zcash app shows after returning signatures,
/// while it refuses commands, so a second review can start in the same operation.
#[cfg(feature = "bonsai-hardware")]
pub(super) fn wait_for_signed_status(operation: OperationContext) -> Result<(), String> {
    let ready_at = Instant::now() + SIGNING_STATUS_COOLDOWN;
    loop {
        operation.check()?;
        let remaining = ready_at.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Ok(());
        }
        thread::sleep(remaining.min(SIGNING_STATUS_POLL_INTERVAL));
    }
}

fn classify_operation_state(cancelled: bool, timed_out: bool) -> Result<(), String> {
    if cancelled {
        Err("ledger_cancelled: Ledger operation was cancelled. Retry when ready.".into())
    } else if timed_out {
        Err(
            "Ledger operation timed out waiting for the device. Reopen the Zcash app and retry."
                .into(),
        )
    } else {
        Ok(())
    }
}

#[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
fn unsupported_platform() -> String {
    "Ledger USB is supported only on macOS, Windows, and Linux".into()
}

#[cfg(test)]
mod tests {
    use super::*;
    use pczt::roles::{
        creator::Creator, io_finalizer::IoFinalizer, updater::Updater, verifier::Verifier,
    };
    use transparent::{
        address::TransparentAddress,
        bundle::{OutPoint, TxOut},
    };
    use voting_crypto_deps::rand::rngs::OsRng;
    use zcash_primitives::transaction::{
        builder::{BuildConfig, Builder, BundlePadding, PcztResult},
        fees::zip317,
    };
    use zcash_protocol::{
        consensus::{BlockHeight, NetworkType, NetworkUpgrade, Parameters},
        value::Zatoshis,
    };

    #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
    #[test]
    fn usb_requests_require_the_app_readiness_verified() {
        let app = |name: &str, version: &str| transport::RunningDeviceApp {
            name: name.into(),
            version: version.into(),
        };
        assert!(require_readiness_app(&app("Zcash", "3.9.4"), "3.9.4").is_ok());
        for (name, version) in [("Zcash", "3.9.3"), ("BOLOS", "3.9.4"), ("Bitcoin", "3.9.4")] {
            assert_eq!(
                require_readiness_app(&app(name, version), "3.9.4").unwrap_err(),
                LEDGER_APP_CHANGED
            );
        }
    }

    #[test]
    fn only_failed_signature_verification_reads_as_a_signature_mismatch() {
        use crate::wallet::sync::SpendAuthSignatureError;

        assert_eq!(
            device_signature_error(SpendAuthSignatureError::Mismatch(
                "Apply Orchard signature at action 0: InvalidSpendAuthSignature".into()
            )),
            "ledger_signature_mismatch: Apply Orchard signature at action 0: InvalidSpendAuthSignature"
        );
        assert_eq!(
            device_signature_error(SpendAuthSignatureError::Invalid(
                "Missing 1 required compact spend-authorization signature(s)".into()
            )),
            "Missing 1 required compact spend-authorization signature(s)"
        );
    }

    #[test]
    fn only_an_unverifiable_transparent_signature_reads_as_a_signature_mismatch() {
        use pczt::roles::signer::Error;

        assert!(is_transparent_signature_verification_failure(
            &Error::TransparentSign(transparent::pczt::SignerError::InvalidExternalSignature)
        ));
        for other in [
            Error::InvalidIndex,
            Error::TransparentSign(transparent::pczt::SignerError::MissingPreimage),
            Error::TransparentSign(transparent::pczt::SignerError::UnsupportedPubkey),
            Error::TransparentSign(transparent::pczt::SignerError::WrongSpendingKey),
        ] {
            assert!(
                !is_transparent_signature_verification_failure(&other),
                "{other:?}"
            );
        }
    }

    #[test]
    fn cancellation_targets_only_the_active_operation_generation() {
        let state = OperationState::new();
        let first = state.begin();
        state.cancel_active();
        assert!(state.is_cancelled(first));
        state.finish(first);

        let retry = state.begin();
        assert_ne!(retry, first);
        assert!(!state.is_cancelled(retry));
        state.cancel_active();
        assert!(state.is_cancelled(retry));
        state.finish(retry);
    }

    #[test]
    fn cancellation_with_no_active_operation_does_not_cancel_the_next_one() {
        let state = OperationState::new();
        state.cancel_active();
        let generation = state.begin();
        assert!(!state.is_cancelled(generation));
        state.finish(generation);
    }

    #[cfg(feature = "bonsai-hardware")]
    #[test]
    fn completed_signatures_extend_a_live_payment_but_cannot_revive_a_timeout() {
        let start = Instant::now();
        let mut operation = OperationContext {
            generation: u64::MAX,
            deadline: start + LEDGER_OPERATION_TIMEOUT,
        };
        for coin in 1..=32 {
            let completed = start + Duration::from_secs(11 * coin);
            operation.refresh_after_signature(completed).unwrap();
            assert_eq!(operation.deadline, completed + LEDGER_OPERATION_TIMEOUT);
        }
        let deadline = operation.deadline;
        assert!(operation.refresh_after_signature(deadline).is_err());
        assert_eq!(operation.deadline, deadline);
    }

    #[test]
    fn operation_abort_errors_are_actionable_and_prefer_cancellation() {
        assert_eq!(classify_operation_state(false, false), Ok(()));
        assert!(classify_operation_state(true, false)
            .unwrap_err()
            .starts_with("ledger_cancelled: "));
        assert!(classify_operation_state(false, true)
            .unwrap_err()
            .contains("timed out"));
        assert!(classify_operation_state(true, true)
            .unwrap_err()
            .contains("cancelled"));
    }

    #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
    #[test]
    fn signing_status_cooldown_only_waits_until_the_device_can_receive_apdus() {
        let now = Instant::now();
        assert_eq!(signing_status_cooldown_remaining(None, now), Duration::ZERO);
        assert_eq!(
            signing_status_cooldown_remaining(Some(now + Duration::from_secs(4)), now),
            Duration::from_secs(4)
        );
        assert_eq!(
            signing_status_cooldown_remaining(Some(now), now + Duration::from_millis(1)),
            Duration::ZERO
        );
    }

    #[test]
    fn recognizes_all_dashboard_names_used_by_ledger_os() {
        assert!(is_dashboard_app("BOLOS"));
        assert!(is_dashboard_app("OLOS"));
        assert!(is_dashboard_app("OLOS\0"));
        assert!(!is_dashboard_app("Zcash"));
        assert!(!is_dashboard_app("Bitcoin"));
    }

    #[cfg(feature = "bonsai-regtest")]
    #[test]
    fn only_a_hardware_build_pairs_with_the_testnet_app_on_a_bonsai_testnet() {
        assert_eq!(pairs_on_testnet(), cfg!(feature = "bonsai-hardware"));
        assert_eq!(zcash_app_name(133), "Zcash");
        crate::wallet::network::configure_testnet_bonsai(4_726_000).unwrap();
        let hardware = cfg!(feature = "bonsai-hardware");
        assert_eq!(pairs_on_testnet(), hardware);
        assert_eq!(
            zcash_app_name(1),
            if hardware { "Zcash Test" } else { "Zcash" }
        );
    }

    #[test]
    fn app_transition_retries_transport_and_busy_errors_only() {
        assert!(!is_terminal_app_transition_error("No Ledger device found"));
        assert!(!is_terminal_app_transition_error(
            "Ledger device is busy switching apps; retry shortly"
        ));
        assert!(is_terminal_app_transition_error("Ledger device is locked"));
        assert!(is_terminal_app_transition_error(
            "The Zcash app is not installed on this Ledger"
        ));
        assert!(is_terminal_app_transition_error(
            "Ledger request was rejected on the device"
        ));
        for status in [0x5515, 0x5502, 0x6807, 0x5501, 0x6985, 0x6a80, 0x6d00] {
            assert!(is_terminal_app_transition_error(&apdu::map_status_word(
                status
            )));
        }
        for status in [0x6601, 0x6901, 0xb007] {
            assert!(!is_terminal_app_transition_error(&apdu::map_status_word(
                status
            )));
        }
    }

    #[derive(Clone, Copy, Debug)]
    struct PreNu6_3TestNetwork;

    impl Parameters for PreNu6_3TestNetwork {
        fn network_type(&self) -> NetworkType {
            NetworkType::Test
        }

        fn activation_height(&self, nu: NetworkUpgrade) -> Option<BlockHeight> {
            match nu {
                NetworkUpgrade::Nu6_3 | NetworkUpgrade::Nu7 | NetworkUpgrade::Nu8 => None,
                _ => Some(BlockHeight::from_u32(1)),
            }
        }
    }

    fn transparent_pczt() -> (Vec<u8>, secp256k1::SecretKey, [u8; 33]) {
        transparent_pczt_for_branch(None)
    }

    fn transparent_pczt_for_branch(
        branch: Option<zcash_primitives::transaction::TransactionBranch>,
    ) -> (Vec<u8>, secp256k1::SecretKey, [u8; 33]) {
        let sk = secp256k1::SecretKey::from_secret_bytes([7; 32]).unwrap();
        let pubkey = sk.public_key();
        let pubkey_bytes = pubkey.serialize();
        let address = TransparentAddress::from_pubkey(&pubkey);

        let mut builder = Builder::new(
            PreNu6_3TestNetwork,
            100.into(),
            BuildConfig::Standard {
                sapling_anchor: None,
                orchard_anchor: None,
                ironwood_anchor: None,
                orchard_padding: BundlePadding::DEFAULT,
                ironwood_padding: BundlePadding::DEFAULT,
            },
        );
        builder
            .add_transparent_p2pkh_input(
                pubkey,
                OutPoint::new([1; 32], 0),
                TxOut::new(Zatoshis::const_from_u64(1_000_000), address.script().into()),
            )
            .unwrap();
        builder
            .add_transparent_output(&address, Zatoshis::const_from_u64(990_000))
            .unwrap();
        let PcztResult { pczt_parts, .. } = builder
            .build_for_pczt(OsRng, &zip317::FeeRule::standard())
            .unwrap();
        let created = if let Some(branch) = branch {
            let mut parts = pczt_parts;
            parts.consensus_branch_id = branch.rules();
            Creator::build_from_parts_on_branch(parts, branch).unwrap()
        } else {
            Creator::build_from_parts(pczt_parts).unwrap()
        };
        let pczt = IoFinalizer::new(created).finalize_io().unwrap();

        let derivation = transparent::pczt::Bip32Derivation::parse(
            [0x22; 32],
            vec![0x8000_002c, 0x8000_0001, 0x8000_0000, 0, 0],
        )
        .unwrap();
        let pczt = Updater::new(pczt)
            .update_transparent_with(|mut bundle| {
                bundle.update_input_with(0, |mut input| {
                    input.set_bip32_derivation(pubkey_bytes, derivation);
                    Ok(())
                })
            })
            .unwrap()
            .finish();

        (pczt.serialize().unwrap(), sk, pubkey_bytes)
    }

    #[test]
    fn applies_and_validates_transparent_signature() {
        verify_signature_for_branch(None);
    }

    #[test]
    fn ledger_signature_commits_to_the_unfamiliar_branch() {
        use zcash_primitives::transaction::TransactionBranch;
        let first = TransactionBranch::compatible_nu8(0x12345678).unwrap();
        let other = TransactionBranch::compatible_nu8(0x12345679).unwrap();
        let digest = |branch| {
            let (bytes, _, _) = transparent_pczt_for_branch(Some(branch));
            let pczt = crate::wallet::sync::parse_payment_pczt(&bytes).unwrap();
            Signer::new(pczt).unwrap().transparent_sighash(0).unwrap()
        };
        assert_ne!(digest(first), digest(other));
        verify_signature_for_branch(Some(first));
    }

    fn verify_signature_for_branch(
        branch: Option<zcash_primitives::transaction::TransactionBranch>,
    ) {
        let (pczt_bytes, sk, pubkey) = transparent_pczt_for_branch(branch);
        let parsed = parse_pczt(&pczt_bytes).unwrap();
        if let Some(branch) = branch {
            assert_eq!(parsed.global.consensus_branch_id, branch.raw());
        }
        let sighash = Signer::new(crate::wallet::sync::parse_payment_pczt(&pczt_bytes).unwrap())
            .unwrap()
            .transparent_sighash(0)
            .unwrap();
        let signature = secp256k1::ecdsa::sign(secp256k1::Message::from_digest(sighash), &sk);
        let mut ledger_der = signature.serialize_der().to_vec();
        ledger_der[0] |= 1;

        let signed_bytes = apply_signatures(
            &pczt_bytes,
            &parsed,
            &[TransparentInputSignature {
                signature: ledger_der,
                sighash_type: 1,
            }],
            &[],
        )
        .unwrap();

        let signed = pczt::Pczt::parse(&signed_bytes).unwrap();
        let mut stored_signature = None;
        Verifier::new(signed)
            .with_transparent::<String, _>(|bundle| {
                stored_signature = bundle.inputs()[0]
                    .partial_signatures()
                    .get(&pubkey)
                    .cloned();
                Ok(())
            })
            .unwrap();
        let stored_signature = stored_signature.expect("transparent signature is stored");
        assert_eq!(stored_signature.last(), Some(&1));
    }

    #[test]
    fn pczt_signing_is_bound_to_the_selected_account() {
        let (pczt_bytes, _, _) = transparent_pczt();
        let expected = ExpectedAccount {
            account_index: 0,
            coin_type: 1,
            seed_fingerprint: [0x22; 32],
            device_public_key: [0; 33],
        };
        validate_pczt_account(&pczt_bytes, expected).unwrap();

        let wrong_account = ExpectedAccount {
            account_index: 1,
            ..expected
        };
        assert!(validate_pczt_account(&pczt_bytes, wrong_account)
            .unwrap_err()
            .contains("does not belong to account 1"));

        let wrong_fingerprint = ExpectedAccount {
            seed_fingerprint: [0x23; 32],
            ..expected
        };
        assert!(validate_pczt_account(&pczt_bytes, wrong_fingerprint)
            .unwrap_err()
            .contains("fingerprint"));
    }

    #[test]
    fn zip320_ephemeral_scope_is_allowed_only_for_transparent_inputs() {
        let expected = ExpectedAccount {
            account_index: 0,
            coin_type: 1,
            seed_fingerprint: [0x22; 32],
            device_public_key: [0; 33],
        };
        let derivation = parse::Bip32Derivation {
            pubkey: [0x02; 33],
            signing_path: vec![0x8000_002c, 0x8000_0001, 0x8000_0000, 2, 7],
            seed_fingerprint: [0x22; 32],
        };

        validate_transparent_derivation(&derivation, expected, "transparent input 0", true)
            .unwrap();
        assert!(validate_transparent_derivation(
            &derivation,
            expected,
            "transparent output 0",
            false,
        )
        .unwrap_err()
        .contains("does not belong"));

        let mut unrelated = derivation.clone();
        unrelated.signing_path[3] = 3;
        assert!(
            validate_transparent_derivation(&unrelated, expected, "transparent input 0", true,)
                .is_err()
        );
    }

    #[test]
    fn rejects_transparent_signature_with_wrong_sighash_type() {
        let (pczt_bytes, _, _) = transparent_pczt();
        let parsed = parse_pczt(&pczt_bytes).unwrap();
        let error = apply_signatures(
            &pczt_bytes,
            &parsed,
            &[TransparentInputSignature {
                signature: vec![0x30],
                sighash_type: 2,
            }],
            &[],
        )
        .unwrap_err();
        assert!(error.contains("used sighash type"));
    }

    #[test]
    fn shielded_only_api_rejects_transparent_inputs_before_transport() {
        let (pczt_bytes, _, _) = transparent_pczt();
        assert!(sign_pczt(&pczt_bytes, LedgerAppSupport::OLDEST, None)
            .unwrap_err()
            .contains("use sign_pczt_full"));
    }

    #[test]
    fn full_plan_flattens_pczt_packets_before_transparent_requests() {
        let (pczt_bytes, _, _) = transparent_pczt();
        let commands = build_pczt_full_signing_plan(&pczt_bytes, LedgerAppSupport::OLDEST).unwrap();

        assert_eq!(commands.first().map(|command| command.ins), Some(0x52));
        assert_eq!(commands.last().map(|command| command.ins), Some(0x55));
        assert_eq!(commands.last().map(|command| command.p2), Some(0));
        assert!(commands[..commands.len() - 1]
            .iter()
            .all(|command| matches!(command.ins, 0x52 | 0x53 | 0x54 | 0x56)));
    }

    #[test]
    fn short_mobile_exchange_preserves_terminal_status_error() {
        let (pczt_bytes, _, _) = transparent_pczt();
        let commands = build_pczt_full_signing_plan(&pczt_bytes, LedgerAppSupport::OLDEST).unwrap();
        let mut responses = vec![vec![0x90, 0]; commands.len() - 2];
        responses.push(vec![0x69, 0x85]);

        let error = finalize_pczt_full_signing(&pczt_bytes, &responses).unwrap_err();
        assert!(error.contains("rejected"), "{error}");
        assert!(!error.contains("response(s)"), "{error}");
    }

    #[test]
    fn short_successful_mobile_exchange_reports_response_count() {
        let (pczt_bytes, _, _) = transparent_pczt();
        let commands = build_pczt_full_signing_plan(&pczt_bytes, LedgerAppSupport::OLDEST).unwrap();
        let responses = vec![vec![0x90, 0]; commands.len() - 1];

        assert!(finalize_pczt_full_signing(&pczt_bytes, &responses)
            .unwrap_err()
            .contains("response(s)"));
    }

    #[test]
    fn decodes_ordered_transparent_orchard_and_ironwood_responses() {
        let commands = vec![
            ApduCommand {
                cla: ZCASH_CLA,
                ins: 0x52,
                p1: 0,
                p2: 0,
                data: vec![1],
            },
            ApduCommand {
                cla: ZCASH_CLA,
                ins: 0x55,
                p1: 0,
                p2: 0,
                data: vec![],
            },
            ApduCommand {
                cla: ZCASH_CLA,
                ins: 0x57,
                p1: 0,
                p2: 2,
                data: vec![],
            },
            ApduCommand {
                cla: ZCASH_CLA,
                ins: 0x59,
                p1: 0,
                p2: 3,
                data: vec![],
            },
        ];
        let requests = vec![
            SignatureRequest::Transparent { input_index: 0 },
            SignatureRequest::Shielded {
                pool: ValuePool::Orchard,
                action_index: 2,
                instruction: 0x57,
            },
            SignatureRequest::Shielded {
                pool: ValuePool::Ironwood,
                action_index: 3,
                instruction: 0x59,
            },
        ];
        let mut der = vec![0x30, 0x06, 0x02, 0x01, 1, 0x02, 0x01, 1, 1];
        der.extend_from_slice(&[0x90, 0]);
        let mut orchard = vec![0x11; 64];
        orchard.extend_from_slice(&[0x90, 0]);
        let mut ironwood = vec![0x22; 64];
        ironwood.extend_from_slice(&[0x90, 0]);

        let (transparent, shielded) = decode_signing_responses(
            &commands,
            &requests,
            &[vec![0x90, 0], der, orchard, ironwood],
        )
        .unwrap();

        assert_eq!(transparent.len(), 1);
        assert_eq!(transparent[0].sighash_type, 1);
        assert_eq!(shielded.len(), 2);
        assert_eq!(shielded[0].value_pool(), ValuePool::Orchard);
        assert_eq!(shielded[0].action_index(), 2);
        assert_eq!(shielded[1].value_pool(), ValuePool::Ironwood);
        assert_eq!(shielded[1].action_index(), 3);
    }
}
