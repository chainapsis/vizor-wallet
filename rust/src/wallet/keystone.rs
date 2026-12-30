//! Keystone hardware wallet integration.
//!
//! Provides UR encoding/decoding for QR-based Keystone communication.
//! Uses PCZT (ZIP-332) for transaction signing.

mod fountain;

use ur_registry::traits::RegistryItem;
use ur_registry::zcash::zcash_accounts::ZcashAccounts;
use ur_registry::zcash::zcash_batch_sig_result::ZcashBatchSigResult;
use ur_registry::zcash::zcash_pczt::ZcashPczt;
use ur_registry::zcash::zcash_sign_batch::ZcashSignBatch;

use pczt::roles::signer::{
    batch::{BatchSignRequest, BatchSignResponse},
    SpendAuthSignature,
};

// ==================== Data Types ====================

#[derive(Debug, Clone)]
pub struct KeystoneAccountInfo {
    pub name: String,
    pub ufvk: String,
    pub index: u32,
    pub seed_fingerprint: Vec<u8>,
    /// What the wallet needs for the account's key switches and later payments, see
    /// `docs/key-switch.md`. `None` from older firmware.
    pub new_keys: Option<Vec<u8>>,
}

#[derive(Debug, Clone)]
pub struct ZcashBatchMessageInput {
    pub id: String,
    pub pczt_bytes: Vec<u8>,
    /// Number of spend authorization signatures the wallet expects the signer
    /// to return for this PCZT.
    pub expected_signature_count: u32,
}

#[derive(Debug, Clone)]
pub struct ZcashBatchSignResult {
    pub version: u32,
    pub request_id: String,
    pub results: Vec<ZcashBatchSignedMessage>,
}

#[derive(Debug, Clone)]
pub struct ZcashBatchSignedMessage {
    pub id: String,
    pub status: u32,
    pub kind: u32,
    pub signed_pczt_bytes: Vec<u8>,
    pub payload_digest_hex: String,
}

/// Fixed serialized size of one [`SpendAuthSignature`] in the compact storage
/// blob: `pool` (1) + `action_index` little-endian u32 (4) + `sig` (64).
const COMPACT_ACTION_SIG_LEN: usize = 1 + 4 + ZCASH_SIG_LEN;

/// Serialize a per-message signature list to a compact, self-describing byte
/// blob for the encrypted migration DB column.
///
/// The migration store already encrypts an opaque `Vec<u8>` per signed child;
/// this lets the "signatures-only" round-trip persist just the produced
/// signatures (a handful of 69-byte records) in place of a full signed PCZT,
/// shrinking that column substantially. The wire layout is a u32 little-endian
/// count followed by that many `[pool:u8][action_index:u32 le][sig:64]` records.
pub(crate) fn encode_compact_action_sigs(sigs: &[SpendAuthSignature]) -> Result<Vec<u8>, String> {
    let count = u32::try_from(sigs.len())
        .map_err(|_| "Too many compact signatures to encode".to_string())?;
    let capacity = sigs
        .len()
        .checked_mul(COMPACT_ACTION_SIG_LEN)
        .and_then(|body_len| body_len.checked_add(4))
        .ok_or_else(|| "Compact signature blob length overflow".to_string())?;
    let mut out = Vec::with_capacity(capacity);
    out.extend_from_slice(&count.to_le_bytes());
    for sig in sigs {
        out.push(encode_signature_pool(sig.value_pool()));
        let action_index = u32::try_from(sig.action_index())
            .map_err(|_| "Compact signature action index exceeds u32".to_string())?;
        out.extend_from_slice(&action_index.to_le_bytes());
        out.extend_from_slice(sig.signature());
    }
    Ok(out)
}

/// Decode a compact signature blob produced by [`encode_compact_action_sigs`].
pub(crate) fn decode_compact_action_sigs(bytes: &[u8]) -> Result<Vec<SpendAuthSignature>, String> {
    if bytes.len() < 4 {
        return Err("Compact signature blob is too short for its count header".to_string());
    }
    let count = usize::try_from(u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]))
        .map_err(|_| "Compact signature count exceeds usize".to_string())?;
    if count > ZCASH_SIGN_BATCH_MAX_SIGNATURES {
        return Err(format!(
            "Compact signature blob exceeds the {ZCASH_SIGN_BATCH_MAX_SIGNATURES}-signature limit"
        ));
    }
    let body = &bytes[4..];
    let expected = count
        .checked_mul(COMPACT_ACTION_SIG_LEN)
        .ok_or("Compact signature blob length overflow")?;
    if body.len() != expected {
        return Err(format!(
            "Compact signature blob has {} body bytes, expected {expected} for {count} signatures",
            body.len()
        ));
    }

    let mut sigs = Vec::with_capacity(count);
    for record in body.chunks_exact(COMPACT_ACTION_SIG_LEN) {
        let value_pool = decode_signature_pool(u32::from(record[0]))?;
        let action_index = usize::try_from(u32::from_le_bytes([
            record[1], record[2], record[3], record[4],
        ]))
        .map_err(|_| "Compact signature action index exceeds usize".to_string())?;
        let sig: [u8; ZCASH_SIG_LEN] = record[5..]
            .try_into()
            .map_err(|_| "Compact signature record has wrong signature length".to_string())?;
        sigs.push(SpendAuthSignature::from_parts(
            value_pool,
            action_index,
            sig,
        ));
    }
    Ok(sigs)
}

const ZCASH_SIGN_BATCH_TYPE: &str = "zcash-sign-batch";
const ZCASH_SIGN_BATCH_VERSION: u32 = 1;
pub(crate) const ZCASH_SIGN_MESSAGE_KIND_PCZT_V1: u32 = 1;
const ZCASH_SIGN_STATUS_SIGNED: u32 = 0;
// The firmware supports at most 40 PCZTs per signing request.
pub(crate) const ZCASH_SIGN_BATCH_MAX_MESSAGES: usize = 40;
// Keystone firmware 3.1.4 and later reject a `zcash-sign-batch` UR whose
// reassembled CBOR is longer than 32 KiB (`ur_budget.rs` in
// KeystoneHQ/keystone3-firmware, cypherpunk build). The device checks the
// fountain message length on the first frame, so a larger round fails before
// signing starts. The limit is inclusive.
pub(crate) const ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES: usize = 32 * 1024;
// The same firmware check rejects a UR split into more than 256 fountain
// fragments.
const ZCASH_SIGN_BATCH_MAX_UR_FRAGMENTS: usize = 256;
// Keep the signature-only response small enough to scan comfortably.
pub(crate) const ZCASH_SIGN_BATCH_MAX_SIGNATURES: usize = 96;
// Keep the resolved firmware representation 46 KiB below the signer's
// 512-KiB limit.
const ZCASH_SIGN_BATCH_MAX_TOTAL_BYTES: usize = 466 * 1024;
// Keystone retains a normalized batch after resolving compact PCZT fields and
// applies its request limit to that larger representation. Calculate that size
// before displaying a round instead of reserving a fixed expansion estimate.
pub(crate) const ZCASH_SIGN_BATCH_MAX_RESOLVED_TOTAL_BYTES: usize =
    ZCASH_SIGN_BATCH_MAX_TOTAL_BYTES;

const ZCASH_SIG_POOL_ORCHARD: u32 = 0;
const ZCASH_SIG_POOL_IRONWOOD: u32 = 1;
/// A Zcash spend-authorization signature is a 64-byte RedPallas signature.
const ZCASH_SIG_LEN: usize = 64;

fn encode_signature_pool(value_pool: orchard::ValuePool) -> u8 {
    match value_pool {
        orchard::ValuePool::Orchard => 0,
        orchard::ValuePool::Ironwood => 1,
    }
}

fn decode_signature_pool(pool: u32) -> Result<orchard::ValuePool, String> {
    match pool {
        ZCASH_SIG_POOL_ORCHARD => Ok(orchard::ValuePool::Orchard),
        ZCASH_SIG_POOL_IRONWOOD => Ok(orchard::ValuePool::Ironwood),
        other => Err(format!("Unsupported zcash-batch-sig-result pool {other}")),
    }
}

// ==================== UR Encoding/Decoding ====================

/// Decode a single-part UR string into the raw CBOR bytes for the given
/// registry type. Wraps `ur::decode` and enforces that the decoded UR is
/// single-part (multi-part handled by `decode_ur_part`).
fn decode_single_part_ur(ur_string: &str) -> Result<Vec<u8>, String> {
    // ur crate requires lowercase scheme
    let (kind, cbor) =
        ur::decode(&ur_string.to_lowercase()).map_err(|e| format!("UR decode failed: {e}"))?;
    match kind {
        ur::ur::Kind::SinglePart => Ok(cbor),
        ur::ur::Kind::MultiPart => Err("Expected single-part UR, got multi-part".into()),
    }
}

/// Keystone reads a Bonsai payment only inside the signing request that
/// `sync::bonsai::keystone` builds, never as a bare Bonsai PCZT.
pub(crate) fn ensure_supported_pczt(pczt_bytes: &[u8]) -> Result<(), String> {
    if crate::wallet::sync::is_bonsai_pczt(pczt_bytes) {
        return Err("Keystone Bonsai signing is not supported".into());
    }
    Ok(())
}

/// Encode PCZT bytes as a single-part UR string for QR display.
pub fn encode_pczt_to_ur(pczt_bytes: &[u8]) -> Result<String, String> {
    ensure_supported_pczt(pczt_bytes)?;
    let zcash_pczt = ZcashPczt::new(pczt_bytes.to_vec());
    let cbor_bytes: Vec<u8> = zcash_pczt
        .try_into()
        .map_err(|e: ur_registry::error::URError| format!("CBOR encode failed: {e:?}"))?;
    let mut encoder = ur::Encoder::new(
        &cbor_bytes,
        cbor_bytes.len(), // single part
        ZcashPczt::get_registry_type().get_type(),
    )
    .map_err(|e| format!("UR encode failed: {e}"))?;
    let ur_string = encoder
        .next_part()
        .map_err(|e| format!("UR next_part failed: {e}"))?;
    Ok(ur_string.to_uppercase())
}

/// Decode a single-part UR string from QR scan to PCZT bytes.
pub fn decode_ur_to_pczt(ur_string: &str) -> Result<Vec<u8>, String> {
    let cbor = decode_single_part_ur(ur_string)?;
    let pczt: ZcashPczt = cbor
        .try_into()
        .map_err(|e: ur_registry::error::URError| format!("CBOR decode failed: {e:?}"))?;
    Ok(pczt.get_data())
}

/// Decode a single-part UR string containing ZcashAccounts.
pub fn decode_accounts_ur(ur_string: &str) -> Result<Vec<KeystoneAccountInfo>, String> {
    decode_accounts_cbor(decode_single_part_ur(ur_string)?)
}

/// The accounts in the QR code that connects a Keystone.
pub fn decode_accounts_cbor(cbor: Vec<u8>) -> Result<Vec<KeystoneAccountInfo>, String> {
    let accounts: ZcashAccounts = cbor
        .try_into()
        .map_err(|e: ur_registry::error::URError| format!("CBOR decode: {e:?}"))?;
    let seed_fingerprint = accounts.get_seed_fingerprint();
    // One for each account, in the same order, or none from older firmware.
    let mut new_keys = accounts.get_hardware_wallet_keys().into_iter();
    Ok(accounts
        .get_accounts()
        .iter()
        .map(|a| KeystoneAccountInfo {
            name: a
                .get_name()
                .unwrap_or_else(|| format!("Keystone {}", a.get_index())),
            ufvk: a.get_ufvk(),
            index: a.get_index(),
            seed_fingerprint: seed_fingerprint.clone(),
            new_keys: new_keys.next(),
        })
        .collect())
}

/// Return the shielded input nullifiers used by a PCZT.
///
/// Batch debug flows use this to catch conflicting proposals before the user
/// signs multiple transactions that would double-spend each other.
pub fn pczt_spend_nullifiers(pczt_bytes: &[u8]) -> Result<Vec<String>, String> {
    let pczt = pczt::Pczt::parse(pczt_bytes).map_err(|e| format!("PCZT parse: {e:?}"))?;
    let mut nullifiers = Vec::new();

    for spend in pczt.sapling().spends() {
        nullifiers.push(format!("sapling:{}", hex::encode(spend.nullifier())));
    }
    for action in pczt.orchard().actions() {
        nullifiers.push(format!(
            "orchard:{}",
            hex::encode(action.spend().nullifier())
        ));
    }

    Ok(nullifiers)
}

// ==================== Multi-part UR (Animated QR) ====================

use std::sync::Mutex;

use crate::wallet::failure::{FailureCode, WalletFailure};

/// In-flight multi-part UR scan session. Holds both the decoder and the
/// UR type it was initialized with so we can detect (and auto-reset on) a
/// fresh scan of a different type.
struct UrSession {
    decoder: fountain::Decoder,
    ur_type: String,
}

/// Global stateful UR scan session. `None` means no session in flight.
/// Uses fountain::Decoder instead of KeystoneURDecoder to avoid URType
/// registration issues (zcash-accounts not in URType::from()) and to finish
/// late scans sooner.
static UR_SESSION: std::sync::LazyLock<Mutex<Option<UrSession>>> =
    std::sync::LazyLock::new(|| Mutex::new(None));

pub struct UrDecodeResult {
    pub complete: bool,
    pub progress: u32,
    pub data: Option<Vec<u8>>,
    pub ur_type: Option<String>,
}

/// Extract the UR type (e.g. `"zcash-pczt"`) from a lowercased UR string.
fn parse_ur_type(part_lower: &str) -> Option<&str> {
    part_lower
        .strip_prefix("ur:")
        .and_then(|s| s.split('/').next())
}

/// Discard any in-flight multi-part UR decode state. Called by the scan
/// screen on entry so each new scan starts from a clean slate regardless
/// of how the previous scan ended (cancel, back button, mid-stream error).
pub fn reset_ur_session() {
    if let Ok(mut guard) = UR_SESSION.lock() {
        *guard = None;
    }
}

/// Feed one UR part from a QR frame into the active scan session.
///
/// `expected_ur_type` pins the scan to one UR registry type (e.g.
/// `"zcash-pczt"` or `"zcash-accounts"`). If a part arrives with a different
/// type, this returns an error — catching scan-of-wrong-code up front instead
/// of producing a confusing CBOR decode failure later.
///
/// The session auto-resets when (a) a new scan starts, (b) the expected type
/// changes from the in-flight one, or (c) the multi-part decoder completes.
/// Callers never need to reset manually.
pub fn decode_ur_part(part: &str, expected_ur_type: &str) -> Result<UrDecodeResult, WalletFailure> {
    let mut session_guard = UR_SESSION.lock().map_err(|e| format!("Lock: {e}"))?;

    // ur crate requires lowercase scheme
    let part_lower = part.to_lowercase();

    let part_type = parse_ur_type(&part_lower).ok_or_else(|| {
        WalletFailure::coded(FailureCode::InvalidUr, "Invalid UR: missing type prefix")
    })?;

    if part_type != expected_ur_type {
        return Err(WalletFailure::coded(
            FailureCode::UnexpectedUrType,
            format!("Unexpected UR type: got {part_type:?}, expected {expected_ur_type:?}"),
        ));
    }

    // If there's an in-flight session for a different type, discard it —
    // we're starting a new scan.
    if session_guard
        .as_ref()
        .is_some_and(|s| s.ur_type != expected_ur_type)
    {
        *session_guard = None;
    }

    // Initialize decoder on the first part of a new session.
    if session_guard.is_none() {
        let (kind, cbor) = ur::decode(&part_lower).map_err(|e| format!("UR decode: {e}"))?;

        match kind {
            ur::ur::Kind::SinglePart => {
                log::info!(
                    "keystone: single-part UR decoded ({} bytes, type={expected_ur_type})",
                    cbor.len()
                );
                return Ok(UrDecodeResult {
                    complete: true,
                    progress: 100,
                    data: Some(cbor),
                    ur_type: Some(expected_ur_type.to_string()),
                });
            }
            ur::ur::Kind::MultiPart => {
                let mut decoder = fountain::Decoder::default();
                decoder
                    .receive(&cbor)
                    .map_err(|e| format!("UR receive: {e}"))?;
                let progress = decoder.progress();
                log::info!(
                    "keystone: multi-part UR started (type={expected_ur_type}, progress={progress}%)"
                );
                *session_guard = Some(UrSession {
                    decoder,
                    ur_type: expected_ur_type.to_string(),
                });
                return Ok(UrDecodeResult {
                    complete: false,
                    progress,
                    data: None,
                    ur_type: Some(expected_ur_type.to_string()),
                });
            }
        }
    }

    // Subsequent parts — feed to existing decoder. If the decoder rejects a
    // same-type fragment, treat the session as corrupted and force the caller
    // to restart from a clean fountain-code state.
    let decoder = &mut session_guard.as_mut().unwrap().decoder;
    let received = match ur::decode(&part_lower) {
        Ok((ur::ur::Kind::MultiPart, cbor)) => decoder.receive(&cbor),
        Ok((ur::ur::Kind::SinglePart, _)) => Err("not a multi-part UR".to_string()),
        Err(e) => Err(e.to_string()),
    };
    let progress = decoder.progress();
    let message = match received {
        Ok(message) => message,
        Err(e) => {
            *session_guard = None;
            return Err(WalletFailure::coded(
                FailureCode::UrSessionReset,
                format!("UR session reset: UR receive: {e}"),
            ));
        }
    };

    if let Some(cbor) = message {
        log::info!(
            "keystone: multi-part UR complete ({} bytes, type={expected_ur_type})",
            cbor.len()
        );
        *session_guard = None; // auto-reset for next scan
        return Ok(UrDecodeResult {
            complete: true,
            progress: 100,
            data: Some(cbor),
            ur_type: Some(expected_ur_type.to_string()),
        });
    }

    Ok(UrDecodeResult {
        complete: false,
        progress,
        data: None,
        ur_type: Some(expected_ur_type.to_string()),
    })
}

/// Number of animated-QR parts to emit for a UR whose payload spans
/// `fragment_count` fragments. The encoder emits the pure fragments first; using
/// a short fountain tail lets the scanner recover from a missed frame without
/// forcing the user to wait for a full loop.
fn ur_part_count(fragment_count: usize) -> usize {
    if fragment_count <= 1 {
        return fragment_count;
    }

    let redundant_parts = fragment_count.div_ceil(10).max(2);
    fragment_count + redundant_parts
}

/// Encode PCZT bytes into multiple UR parts for animated QR display.
pub fn encode_pczt_ur_parts(
    pczt_bytes: &[u8],
    max_fragment_len: usize,
) -> Result<Vec<String>, String> {
    ensure_supported_pczt(pczt_bytes)?;
    let zcash_pczt = ZcashPczt::new(pczt_bytes.to_vec());
    let cbor_bytes: Vec<u8> = zcash_pczt
        .try_into()
        .map_err(|e: ur_registry::error::URError| format!("CBOR encode: {e:?}"))?;

    let mut encoder = ur::Encoder::new(
        &cbor_bytes,
        max_fragment_len,
        ZcashPczt::get_registry_type().get_type(),
    )
    .map_err(|e| format!("UR encoder: {e}"))?;

    let count = ur_part_count(encoder.fragment_count());
    let mut parts = Vec::with_capacity(count);
    for _ in 0..count {
        let part = encoder
            .next_part()
            .map_err(|e| format!("UR next_part: {e}"))?;
        parts.push(part.to_uppercase());
    }

    log::info!("keystone: encoded PCZT into {} UR parts", parts.len());
    Ok(parts)
}

/// Encode several redacted PCZTs into the versioned Postcard payload carried by
/// a `zcash-sign-batch` UR.
pub(crate) fn encode_zcash_sign_batch_postcard(
    messages: &[ZcashBatchMessageInput],
) -> Result<Vec<u8>, String> {
    if messages.is_empty() || messages.len() > ZCASH_SIGN_BATCH_MAX_MESSAGES {
        return Err(format!(
            "Zcash batch requires 1 to {ZCASH_SIGN_BATCH_MAX_MESSAGES} messages"
        ));
    }

    let mut ids = std::collections::HashSet::new();
    let mut payloads = std::collections::HashSet::new();
    let mut pczts = Vec::with_capacity(messages.len());
    let mut total_payload_bytes = 0usize;
    let mut total_signature_count = 0usize;
    for message in messages {
        ensure_supported_pczt(&message.pczt_bytes)?;
        if message.id.is_empty() {
            return Err("Zcash batch message id must not be empty".to_string());
        }
        if !ids.insert(message.id.as_bytes().to_vec()) {
            return Err(format!("Duplicate Zcash batch message id {}", message.id));
        }
        if message.pczt_bytes.is_empty() {
            return Err(format!(
                "Zcash batch message {} has an empty payload",
                message.id
            ));
        }
        if !payloads.insert(message.pczt_bytes.clone()) {
            return Err("Duplicate Zcash batch payload".to_string());
        }
        total_payload_bytes = total_payload_bytes
            .checked_add(message.pczt_bytes.len())
            .ok_or("Zcash batch payload byte count overflow")?;
        if total_payload_bytes > ZCASH_SIGN_BATCH_MAX_TOTAL_BYTES {
            return Err(format!(
                "Zcash batch PCZTs exceed {ZCASH_SIGN_BATCH_MAX_TOTAL_BYTES} bytes"
            ));
        }
        let pczt = pczt::Pczt::parse(&message.pczt_bytes)
            .map_err(|e| format!("Invalid PCZT for batch message {}: {e:?}", message.id))?;
        total_signature_count = total_signature_count
            .checked_add(
                usize::try_from(message.expected_signature_count)
                    .map_err(|_| "Zcash batch signature count exceeds usize")?,
            )
            .ok_or("Zcash batch signature count overflow")?;
        if total_signature_count > ZCASH_SIGN_BATCH_MAX_SIGNATURES {
            return Err(format!(
                "Zcash batch expects more than {ZCASH_SIGN_BATCH_MAX_SIGNATURES} spend signatures"
            ));
        }
        pczts.push(pczt);
    }

    BatchSignRequest::new(pczts)
        .serialize()
        .map_err(|e| format!("Encode PCZT batch signing request: {e:?}"))
}

#[derive(Clone)]
struct PreparedZcashBatchMessage {
    compact_pczt: pczt::Pczt,
    resolved_pczt: pczt::Pczt,
    compact_payload_len: usize,
    expected_signature_count: usize,
}

struct ZcashSignBatchRoundSize {
    compact_payload_bytes: usize,
    compact_request_bytes: usize,
    compact_cbor_bytes: usize,
    resolved_request_bytes: usize,
    expected_signature_count: usize,
}

impl ZcashSignBatchRoundSize {
    fn fits(&self, request_id_len: usize) -> bool {
        self.compact_payload_bytes <= ZCASH_SIGN_BATCH_MAX_TOTAL_BYTES
            && request_id_len.saturating_add(self.compact_request_bytes)
                <= ZCASH_SIGN_BATCH_MAX_TOTAL_BYTES
            && self.compact_cbor_bytes <= ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES
            && request_id_len.saturating_add(self.resolved_request_bytes)
                <= ZCASH_SIGN_BATCH_MAX_RESOLVED_TOTAL_BYTES
            && self.expected_signature_count <= ZCASH_SIGN_BATCH_MAX_SIGNATURES
    }
}

fn prepare_zcash_batch_messages(
    messages: &[ZcashBatchMessageInput],
) -> Result<Vec<PreparedZcashBatchMessage>, String> {
    let mut ids = std::collections::HashSet::with_capacity(messages.len());
    let mut payloads = std::collections::HashSet::with_capacity(messages.len());
    let mut prepared = Vec::with_capacity(messages.len());
    for message in messages {
        ensure_supported_pczt(&message.pczt_bytes)?;
        if message.id.is_empty() {
            return Err("Zcash batch message id must not be empty".to_string());
        }
        if !ids.insert(message.id.as_str()) {
            return Err(format!("Duplicate Zcash batch message id {}", message.id));
        }
        if message.pczt_bytes.is_empty() {
            return Err(format!(
                "Zcash batch message {} has an empty payload",
                message.id
            ));
        }
        if !payloads.insert(message.pczt_bytes.as_slice()) {
            return Err("Duplicate Zcash batch payload".to_string());
        }

        let compact_pczt = pczt::Pczt::parse(&message.pczt_bytes)
            .map_err(|e| format!("Invalid PCZT for batch message {}: {e:?}", message.id))?;
        let mut resolved_pczt = compact_pczt.clone();
        resolved_pczt.resolve_fields().map_err(|e| {
            format!(
                "Resolve PCZT fields for batch message {}: {e:?}",
                message.id
            )
        })?;
        prepared.push(PreparedZcashBatchMessage {
            expected_signature_count: usize::try_from(message.expected_signature_count)
                .map_err(|_| "Zcash batch signature count exceeds usize")?,
            compact_pczt,
            resolved_pczt,
            compact_payload_len: message.pczt_bytes.len(),
        });
    }
    Ok(prepared)
}

fn zcash_sign_batch_round_size(
    messages: &[PreparedZcashBatchMessage],
    request_id_len: usize,
) -> Result<ZcashSignBatchRoundSize, String> {
    let compact_payload_bytes = messages.iter().try_fold(0usize, |total, message| {
        total
            .checked_add(message.compact_payload_len)
            .ok_or("Zcash batch payload byte count overflow")
    })?;
    let expected_signature_count = messages.iter().try_fold(0usize, |total, message| {
        total
            .checked_add(message.expected_signature_count)
            .ok_or("Zcash batch signature count overflow")
    })?;
    let compact_request = BatchSignRequest::new(
        messages
            .iter()
            .map(|message| message.compact_pczt.clone())
            .collect(),
    )
    .serialize()
    .map_err(|e| format!("Encode compact PCZT batch signing request: {e:?}"))?;
    let compact_request_bytes = compact_request.len();
    let compact_cbor: Vec<u8> = ZcashSignBatch::new(vec![b'r'; request_id_len], compact_request)
        .try_into()
        .map_err(|e: ur_registry::error::URError| {
            format!("Encode compact zcash-sign-batch envelope: {e:?}")
        })?;
    let resolved_request_bytes = BatchSignRequest::new(
        messages
            .iter()
            .map(|message| message.resolved_pczt.clone())
            .collect(),
    )
    .serialize()
    .map_err(|e| format!("Encode resolved PCZT batch signing request: {e:?}"))?
    .len();

    Ok(ZcashSignBatchRoundSize {
        compact_payload_bytes,
        compact_request_bytes,
        compact_cbor_bytes: compact_cbor.len(),
        resolved_request_bytes,
        expected_signature_count,
    })
}

/// Partitions ordered PCZTs into signing rounds that fit both the compact QR
/// request and Keystone's larger post-`resolve_fields` retained request.
pub fn zcash_sign_batch_round_message_counts(
    request_id: &str,
    messages: &[ZcashBatchMessageInput],
    max_messages: usize,
) -> Result<Vec<u32>, String> {
    if request_id.is_empty() {
        return Err("Zcash batch request id must not be empty".to_string());
    }
    if messages.is_empty() {
        return Ok(Vec::new());
    }
    if max_messages == 0 {
        return Err("Zcash signing round message limit must be positive".to_string());
    }

    let prepared = prepare_zcash_batch_messages(messages)?;
    let round_limit = max_messages.min(ZCASH_SIGN_BATCH_MAX_MESSAGES);
    // This is an upper bound for every actual `round-X-of-Y` request id because
    // a request cannot have more rounds than messages.
    let max_round_request_id_len = format!(
        "{request_id}-round-{}-of-{}",
        messages.len(),
        messages.len()
    )
    .len();
    let mut counts = Vec::new();
    let mut start = 0usize;
    let mut largest_compact_cbor = 0usize;
    let mut largest_resolved_request = 0usize;
    let mut largest_signature_count = 0usize;

    while start < prepared.len() {
        let remaining = prepared.len() - start;
        let max_count = remaining.min(round_limit);
        let mut low = 1usize;
        let mut high = max_count;
        let mut best: Option<(usize, ZcashSignBatchRoundSize)> = None;
        while low <= high {
            let candidate_count = low + (high - low) / 2;
            let size = zcash_sign_batch_round_size(
                &prepared[start..start + candidate_count],
                max_round_request_id_len,
            )?;
            if size.fits(max_round_request_id_len) {
                best = Some((candidate_count, size));
                low = candidate_count + 1;
            } else {
                high = candidate_count - 1;
            }
        }

        let Some((count, size)) = best else {
            return Err(format!(
                "Zcash batch message {} exceeds Keystone's signing round limits",
                messages[start].id
            ));
        };
        largest_compact_cbor = largest_compact_cbor.max(size.compact_cbor_bytes);
        largest_resolved_request = largest_resolved_request.max(size.resolved_request_bytes);
        largest_signature_count = largest_signature_count.max(size.expected_signature_count);
        counts.push(
            u32::try_from(count)
                .map_err(|_| "Zcash signing round message count exceeds u32".to_string())?,
        );
        start += count;
    }

    log::info!(
        "keystone: partitioned Zcash sign batch: messages={} rounds={} largest_compact_cbor_bytes={} largest_resolved_request_bytes={} largest_expected_signatures={}",
        messages.len(),
        counts.len(),
        largest_compact_cbor,
        largest_resolved_request,
        largest_signature_count,
    );
    Ok(counts)
}

#[cfg(test)]
pub(crate) fn resolved_zcash_sign_batch_request_len(
    messages: &[ZcashBatchMessageInput],
) -> Result<usize, String> {
    let prepared = prepare_zcash_batch_messages(messages)?;
    Ok(zcash_sign_batch_round_size(&prepared, 1)?.resolved_request_bytes)
}

/// Encode several redacted PCZTs into the `zcash-sign-batch` outer CBOR
/// envelope used by the Keystone batch-signing firmware.
pub fn encode_zcash_sign_batch_ur_parts(
    request_id: &str,
    messages: &[ZcashBatchMessageInput],
    max_fragment_len: usize,
) -> Result<Vec<String>, String> {
    if request_id.is_empty() {
        return Err("Zcash batch request id must not be empty".to_string());
    }
    let payload_bytes = messages
        .iter()
        .map(|message| message.pczt_bytes.len())
        .sum::<usize>();
    let postcard = encode_zcash_sign_batch_postcard(messages)?;
    let postcard_len = postcard.len();
    if request_id.len().saturating_add(postcard_len) > ZCASH_SIGN_BATCH_MAX_TOTAL_BYTES {
        return Err(format!(
            "Zcash batch request exceeds {ZCASH_SIGN_BATCH_MAX_TOTAL_BYTES} bytes"
        ));
    }
    let cbor: Vec<u8> = ZcashSignBatch::new(request_id.as_bytes().to_vec(), postcard)
        .try_into()
        .map_err(|e: ur_registry::error::URError| {
            format!("Encode zcash-sign-batch CBOR envelope: {e:?}")
        })?;
    let cbor_len = cbor.len();
    if cbor_len > ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES {
        return Err(format!(
            "Zcash batch QR request exceeds {ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES} bytes"
        ));
    }
    let mut ur_encoder = ur::Encoder::new(&cbor, max_fragment_len, ZCASH_SIGN_BATCH_TYPE)
        .map_err(|e| format!("UR encoder: {e}"))?;
    let fragment_count = ur_encoder.fragment_count();
    if fragment_count > ZCASH_SIGN_BATCH_MAX_UR_FRAGMENTS {
        return Err(format!(
            "Zcash batch QR request needs {fragment_count} fragments; Keystone accepts at most \
             {ZCASH_SIGN_BATCH_MAX_UR_FRAGMENTS}"
        ));
    }
    let count = ur_part_count(fragment_count);
    let mut parts = Vec::with_capacity(count);
    for _ in 0..count {
        let part = ur_encoder
            .next_part()
            .map_err(|e| format!("UR next_part: {e}"))?;
        parts.push(part.to_uppercase());
    }

    log::info!(
        "keystone: encoded Zcash sign batch: messages={} payload_bytes={} postcard_bytes={} \
         cbor_bytes={} max_fragment_len={} ur_parts={}",
        messages.len(),
        payload_bytes,
        postcard_len,
        cbor_len,
        max_fragment_len,
        parts.len()
    );
    Ok(parts)
}

/// Decode the raw CBOR payload from a `zcash-sign-result` UR.
pub fn decode_zcash_sign_result_cbor(cbor: &[u8]) -> Result<ZcashBatchSignResult, String> {
    let mut decoder = minicbor::Decoder::new(cbor);
    let len = required_len(decoder.map(), "zcash-sign-result map")?;
    let mut version = None;
    let mut request_id = None;
    let mut results = None;

    for _ in 0..len {
        match decoder
            .u8()
            .map_err(|e| format!("CBOR decode result key: {e}"))?
        {
            1 => {
                version = Some(
                    decoder
                        .u32()
                        .map_err(|e| format!("CBOR decode result version: {e}"))?,
                );
            }
            2 => {
                request_id = Some(decode_bytes_string(&mut decoder, "result request id")?);
            }
            3 => {
                results = Some(decode_signed_messages(&mut decoder)?);
            }
            _ => decoder
                .skip()
                .map_err(|e| format!("CBOR skip unknown result field: {e}"))?,
        }
    }

    if decoder.position() != cbor.len() {
        return Err("Trailing data after zcash-sign-result".to_string());
    }

    let version = version.ok_or_else(|| "Missing zcash-sign-result version".to_string())?;
    if version != ZCASH_SIGN_BATCH_VERSION {
        return Err(format!("Unsupported zcash-sign-result version {version}"));
    }

    Ok(ZcashBatchSignResult {
        version,
        request_id: request_id.ok_or_else(|| "Missing zcash-sign-result request id".to_string())?,
        results: results.ok_or_else(|| "Missing zcash-sign-result results".to_string())?,
    })
}

/// Decode the outer CBOR envelope and versioned Postcard payload from a compact
/// `zcash-batch-sig-result` UR, returning the firmware version and echoed
/// request id alongside the upstream response after enforcing wallet policy.
pub fn decode_zcash_batch_sign_response(
    cbor: &[u8],
) -> Result<(Vec<u8>, Vec<u8>, BatchSignResponse), String> {
    let result = ZcashBatchSigResult::try_from(cbor.to_vec())
        .map_err(|e| format!("Invalid zcash-batch-sig-result CBOR envelope: {e:?}"))?;
    let firmware_version = result.get_firmware_version().to_vec();
    if result.get_request_id().is_empty() {
        return Err("Zcash batch result request id must not be empty".to_string());
    }
    let response = BatchSignResponse::parse(result.get_data())
        .map_err(|e| format!("Invalid PCZT batch signing response: {e:?}"))?;
    if response.signatures().is_empty()
        || response.signatures().len() > ZCASH_SIGN_BATCH_MAX_MESSAGES
    {
        return Err(format!(
            "PCZT batch signing response must contain 1 to {ZCASH_SIGN_BATCH_MAX_MESSAGES} results"
        ));
    }

    for signatures in response.signatures() {
        let mut locations = std::collections::HashSet::new();
        for signature in signatures {
            if !locations.insert((signature.value_pool(), signature.action_index())) {
                return Err(format!(
                    "Duplicate PCZT signature for pool {:?} action {}",
                    signature.value_pool(),
                    signature.action_index()
                ));
            }
        }
    }

    Ok((firmware_version, result.get_request_id().to_vec(), response))
}

fn decode_signed_messages(
    decoder: &mut minicbor::Decoder<'_>,
) -> Result<Vec<ZcashBatchSignedMessage>, String> {
    let len = required_len(decoder.array(), "zcash-sign-result results array")?;
    if len == 0 || len as usize > ZCASH_SIGN_BATCH_MAX_MESSAGES {
        return Err(format!(
            "zcash-sign-result must contain 1 to {ZCASH_SIGN_BATCH_MAX_MESSAGES} results"
        ));
    }

    let mut results = Vec::with_capacity(len as usize);
    for _ in 0..len {
        results.push(decode_signed_message(decoder)?);
    }
    Ok(results)
}

fn decode_signed_message(
    decoder: &mut minicbor::Decoder<'_>,
) -> Result<ZcashBatchSignedMessage, String> {
    let len = required_len(decoder.map(), "zcash-sign-message-result map")?;
    let mut id = None;
    let mut status = None;
    let mut kind = None;
    let mut payload = None;
    let mut digest = None;

    for _ in 0..len {
        match decoder
            .u8()
            .map_err(|e| format!("CBOR decode message result key: {e}"))?
        {
            1 => id = Some(decode_bytes_string(decoder, "message result id")?),
            2 => {
                status = Some(
                    decoder
                        .u32()
                        .map_err(|e| format!("CBOR decode message result status: {e}"))?,
                );
            }
            3 => {
                kind = Some(
                    decoder
                        .u32()
                        .map_err(|e| format!("CBOR decode message result kind: {e}"))?,
                );
            }
            4 => {
                payload = Some(
                    decoder
                        .bytes()
                        .map_err(|e| format!("CBOR decode message result payload: {e}"))?
                        .to_vec(),
                );
            }
            6 => {
                digest = Some(
                    decoder
                        .bytes()
                        .map_err(|e| format!("CBOR decode message result digest: {e}"))?
                        .to_vec(),
                );
            }
            _ => decoder
                .skip()
                .map_err(|e| format!("CBOR skip unknown message result field: {e}"))?,
        }
    }

    let status = status.ok_or_else(|| "Missing message result status".to_string())?;
    if status != ZCASH_SIGN_STATUS_SIGNED {
        return Err(format!("Unsupported message result status {status}"));
    }
    let kind = kind.ok_or_else(|| "Missing message result kind".to_string())?;
    if kind != ZCASH_SIGN_MESSAGE_KIND_PCZT_V1 {
        return Err(format!("Unsupported message result kind {kind}"));
    }
    let signed_pczt_bytes = payload.ok_or_else(|| "Missing signed PCZT payload".to_string())?;
    let digest = digest.ok_or_else(|| "Missing signed payload digest".to_string())?;
    if digest != sha256(&signed_pczt_bytes) {
        return Err("Signed payload digest mismatch".to_string());
    }

    Ok(ZcashBatchSignedMessage {
        id: id.ok_or_else(|| "Missing message result id".to_string())?,
        status,
        kind,
        signed_pczt_bytes,
        payload_digest_hex: hex::encode(digest),
    })
}

fn required_len(
    result: Result<Option<u64>, minicbor::decode::Error>,
    label: &str,
) -> Result<u64, String> {
    result
        .map_err(|e| format!("CBOR decode {label}: {e}"))?
        .ok_or_else(|| format!("Indefinite {label} is unsupported"))
}

fn decode_bytes_string(decoder: &mut minicbor::Decoder<'_>, label: &str) -> Result<String, String> {
    let bytes = decoder
        .bytes()
        .map_err(|e| format!("CBOR decode {label}: {e}"))?;
    Ok(String::from_utf8(bytes.to_vec()).unwrap_or_else(|_| hex::encode(bytes)))
}

fn sha256(bytes: &[u8]) -> [u8; 32] {
    use sha2::Digest;

    sha2::Sha256::digest(bytes).into()
}

#[cfg(test)]
mod tests {
    use super::*;

    const TEST_FIRMWARE_VERSION: [u8; 3] = [1, 2, 3];

    #[test]
    fn rejects_bonsai_before_encoding_any_keystone_request() {
        let bytes = b"PCZT\x04\x00\x00\x00";
        let expected = "Keystone Bonsai signing is not supported";
        assert_eq!(encode_pczt_to_ur(bytes).unwrap_err(), expected);
        assert_eq!(encode_pczt_ur_parts(bytes, 100).unwrap_err(), expected);
        let messages = [ZcashBatchMessageInput {
            id: "bonsai".into(),
            pczt_bytes: bytes.to_vec(),
            expected_signature_count: 1,
        }];
        assert_eq!(
            encode_zcash_sign_batch_postcard(&messages).unwrap_err(),
            expected
        );
        assert_eq!(
            zcash_sign_batch_round_message_counts("request", &messages, 1).unwrap_err(),
            expected,
        );
        assert_eq!(
            encode_zcash_sign_batch_ur_parts("request", &messages, 100).unwrap_err(),
            expected,
        );
    }

    fn test_pczt(expiry_height: u32) -> pczt::Pczt {
        use pczt::roles::creator::Creator;
        use zcash_protocol::consensus::BranchId;

        Creator::new(BranchId::Nu6.into(), expiry_height, 133, None, None)
            .unwrap()
            .build()
            .unwrap()
    }

    fn test_pczt_bytes(expiry_height: u32) -> Vec<u8> {
        test_pczt(expiry_height).serialize().unwrap()
    }

    fn test_pczt_bytes_with_padding(expiry_height: u32, padding_len: usize) -> Vec<u8> {
        use pczt::roles::updater::Updater;

        Updater::new(test_pczt(expiry_height))
            .update_global_with(|mut global| {
                global.set_proprietary(
                    format!("test-padding-{expiry_height}"),
                    vec![expiry_height as u8; padding_len],
                );
            })
            .finish()
            .serialize()
            .unwrap()
    }

    fn decode_test_ur_parts(parts: &[String]) -> Vec<u8> {
        let first = parts[0].to_lowercase();
        let (kind, message) = ur::decode(&first).expect("UR should decode");
        match kind {
            ur::ur::Kind::SinglePart => message,
            ur::ur::Kind::MultiPart => {
                let mut decoder = ur::Decoder::default();
                for part in parts {
                    decoder
                        .receive(&part.to_lowercase())
                        .expect("receive UR part");
                    if decoder.complete() {
                        break;
                    }
                }
                assert!(decoder.complete());
                decoder
                    .message()
                    .expect("UR message")
                    .expect("complete UR message")
            }
        }
    }

    #[test]
    fn encodes_zcash_sign_batch_ur() {
        let parts = encode_zcash_sign_batch_ur_parts(
            "request-1",
            &[
                ZcashBatchMessageInput {
                    id: "tx-1".to_string(),
                    pczt_bytes: test_pczt_bytes(1),
                    expected_signature_count: 0,
                },
                ZcashBatchMessageInput {
                    id: "tx-2".to_string(),
                    pczt_bytes: test_pczt_bytes(2),
                    expected_signature_count: 0,
                },
            ],
            10_000,
        )
        .expect("batch UR should encode");

        assert_eq!(parts.len(), 1);
        assert!(parts[0].starts_with("UR:ZCASH-SIGN-BATCH/"));

        let cbor = decode_test_ur_parts(&parts);
        let envelope = ZcashSignBatch::try_from(cbor).expect("zcash-sign-batch CBOR should decode");
        assert_eq!(envelope.get_request_id(), b"request-1");
        let request =
            BatchSignRequest::parse(envelope.get_data()).expect("Postcard request should decode");
        assert_eq!(request.pczts().len(), 2);
        assert_eq!(
            request.pczts()[0].clone().serialize().unwrap(),
            test_pczt_bytes(1)
        );
        assert_eq!(
            request.pczts()[1].clone().serialize().unwrap(),
            test_pczt_bytes(2)
        );
    }

    #[test]
    fn encodes_maximum_supported_zcash_sign_batch_messages() {
        let messages = (1..=ZCASH_SIGN_BATCH_MAX_MESSAGES)
            .map(|index| ZcashBatchMessageInput {
                id: format!("tx-{index}"),
                pczt_bytes: test_pczt_bytes(index as u32),
                expected_signature_count: 0,
            })
            .collect::<Vec<_>>();

        let parts = encode_zcash_sign_batch_ur_parts("request-max", &messages, 1_000_000)
            .expect("maximum supported message batch should encode");
        let envelope = ZcashSignBatch::try_from(decode_test_ur_parts(&parts))
            .expect("maximum supported zcash-sign-batch CBOR should decode");
        let request =
            BatchSignRequest::parse(envelope.get_data()).expect("Postcard request should decode");

        assert_eq!(request.pczts().len(), ZCASH_SIGN_BATCH_MAX_MESSAGES);
    }

    #[test]
    fn partitions_zcash_sign_batch_by_requested_message_limit() {
        let messages = (1..=5)
            .map(|index| ZcashBatchMessageInput {
                id: format!("tx-{index}"),
                pczt_bytes: test_pczt_bytes(index),
                expected_signature_count: 0,
            })
            .collect::<Vec<_>>();

        assert_eq!(
            zcash_sign_batch_round_message_counts("request-rounds", &messages, 2).unwrap(),
            vec![2, 2, 1]
        );
    }

    #[test]
    fn partitions_zcash_sign_batch_by_expected_returned_signatures() {
        let messages = [
            ZcashBatchMessageInput {
                id: "tx-1".to_string(),
                pczt_bytes: test_pczt_bytes(1),
                expected_signature_count: 64,
            },
            ZcashBatchMessageInput {
                id: "tx-2".to_string(),
                pczt_bytes: test_pczt_bytes(2),
                expected_signature_count: 64,
            },
            ZcashBatchMessageInput {
                id: "tx-3".to_string(),
                pczt_bytes: test_pczt_bytes(3),
                expected_signature_count: 1,
            },
        ];

        assert_eq!(
            zcash_sign_batch_round_message_counts("request-signatures", &messages, 40).unwrap(),
            vec![1, 2]
        );
        assert_eq!(
            encode_zcash_sign_batch_postcard(&messages).unwrap_err(),
            "Zcash batch expects more than 96 spend signatures"
        );
    }

    #[test]
    fn rejects_zero_zcash_sign_batch_round_limit() {
        let messages = [ZcashBatchMessageInput {
            id: "tx-1".to_string(),
            pczt_bytes: test_pczt_bytes(1),
            expected_signature_count: 0,
        }];

        assert_eq!(
            zcash_sign_batch_round_message_counts("request-rounds", &messages, 0).unwrap_err(),
            "Zcash signing round message limit must be positive"
        );
    }

    #[test]
    fn rejects_maximum_valid_pczts_above_supported_byte_limit() {
        let messages = (1..=ZCASH_SIGN_BATCH_MAX_MESSAGES)
            .map(|index| ZcashBatchMessageInput {
                id: format!("tx-{index}"),
                pczt_bytes: test_pczt_bytes_with_padding(index as u32, 15 * 1024),
                expected_signature_count: 0,
            })
            .collect::<Vec<_>>();

        let error = encode_zcash_sign_batch_ur_parts("request-large", &messages, 1_000_000)
            .expect_err("oversized valid PCZT batch should fail before UR encoding");

        assert_eq!(
            error,
            format!("Zcash batch PCZTs exceed {ZCASH_SIGN_BATCH_MAX_TOTAL_BYTES} bytes")
        );
    }

    #[test]
    fn multipart_zcash_sign_batch_preserves_outer_request_id() {
        let parts = encode_zcash_sign_batch_ur_parts(
            "request-multipart",
            &[ZcashBatchMessageInput {
                id: "tx-1".to_string(),
                pczt_bytes: test_pczt_bytes(1),
                expected_signature_count: 0,
            }],
            20,
        )
        .expect("multipart batch UR should encode");

        assert!(parts.len() > 1);
        let envelope = ZcashSignBatch::try_from(decode_test_ur_parts(&parts))
            .expect("multipart zcash-sign-batch CBOR should decode");

        assert_eq!(envelope.get_request_id(), b"request-multipart");
        assert_eq!(
            BatchSignRequest::parse(envelope.get_data())
                .expect("multipart Postcard request should decode")
                .pczts()
                .len(),
            1
        );
    }

    #[test]
    fn rejects_zcash_sign_batch_above_compact_qr_limit() {
        let messages = [ZcashBatchMessageInput {
            id: "tx-1".to_string(),
            pczt_bytes: test_pczt_bytes_with_padding(1, ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES),
            expected_signature_count: 0,
        }];

        let err = encode_zcash_sign_batch_ur_parts("request-large-qr", &messages, 10_000)
            .expect_err("oversized compact QR request should fail");

        assert_eq!(
            err,
            format!(
                "Zcash batch QR request exceeds {ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES} bytes"
            )
        );
    }

    #[test]
    fn compact_qr_limit_matches_keystone_firmware() {
        // keystone3-firmware `ur_budget.rs` (3.1.4+): reassembled
        // `zcash-sign-batch` CBOR <= 32 KiB in at most 256 fountain parts.
        assert_eq!(ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES, 32 * 1024);
        assert_eq!(ZCASH_SIGN_BATCH_MAX_UR_FRAGMENTS, 256);
    }

    #[test]
    fn round_planner_keeps_every_round_within_firmware_qr_limit() {
        // Five 8-KiB messages cannot share one 32-KiB request.
        let messages: Vec<_> = (1..=5)
            .map(|i| ZcashBatchMessageInput {
                id: format!("tx-{i}"),
                pczt_bytes: test_pczt_bytes_with_padding(i, 8 * 1024),
                expected_signature_count: 0,
            })
            .collect();

        let counts = zcash_sign_batch_round_message_counts("request-firmware-limit", &messages, 40)
            .expect("messages should partition");

        assert!(counts.len() > 1, "expected several rounds, got {counts:?}");
        assert_eq!(counts.iter().sum::<u32>(), 5);
        let rounds = counts.len();
        let mut start = 0usize;
        for (index, count) in counts.iter().enumerate() {
            let end = start + *count as usize;
            let request_id = format!("request-firmware-limit-round-{}-of-{rounds}", index + 1);
            let parts = encode_zcash_sign_batch_ur_parts(&request_id, &messages[start..end], 200)
                .expect("planned round should encode");
            assert!(decode_test_ur_parts(&parts).len() <= 32 * 1024);
            start = end;
        }
    }

    #[test]
    fn rejects_zcash_sign_batch_above_firmware_fragment_limit() {
        let messages = [ZcashBatchMessageInput {
            id: "tx-1".to_string(),
            pczt_bytes: test_pczt_bytes_with_padding(1, 16 * 1024),
            expected_signature_count: 0,
        }];

        // About 16 KiB in 50-byte fragments needs more than 256 parts.
        let err = encode_zcash_sign_batch_ur_parts("request-many-parts", &messages, 50)
            .expect_err("too many fragments should fail");

        assert!(
            err.contains("Keystone accepts at most 256"),
            "unexpected error: {err}"
        );
    }

    #[test]
    fn ur_part_count_adds_small_redundancy_tail() {
        assert_eq!(ur_part_count(0), 0);
        assert_eq!(ur_part_count(1), 1);
        assert_eq!(ur_part_count(20), 22);
        assert_eq!(ur_part_count(36), 40);
        assert_eq!(ur_part_count(57), 63);
    }

    #[test]
    fn rejects_duplicate_batch_message_ids() {
        let err = encode_zcash_sign_batch_ur_parts(
            "request-1",
            &[
                ZcashBatchMessageInput {
                    id: "tx-1".to_string(),
                    pczt_bytes: test_pczt_bytes(1),
                    expected_signature_count: 0,
                },
                ZcashBatchMessageInput {
                    id: "tx-1".to_string(),
                    pczt_bytes: test_pczt_bytes(2),
                    expected_signature_count: 0,
                },
            ],
            10_000,
        )
        .expect_err("duplicate ids should fail");

        assert!(err.contains("Duplicate Zcash batch message id"));
    }

    #[test]
    fn rejects_empty_zcash_batch_request_id() {
        let err = encode_zcash_sign_batch_ur_parts(
            "",
            &[ZcashBatchMessageInput {
                id: "tx-1".to_string(),
                pczt_bytes: test_pczt_bytes(1),
                expected_signature_count: 0,
            }],
            10_000,
        )
        .expect_err("empty request id should fail");

        assert_eq!(err, "Zcash batch request id must not be empty");
    }

    #[test]
    fn rejects_zcash_batch_envelope_above_supported_limit() {
        let request_id = "r".repeat(ZCASH_SIGN_BATCH_MAX_TOTAL_BYTES);
        let err = encode_zcash_sign_batch_ur_parts(
            &request_id,
            &[ZcashBatchMessageInput {
                id: "tx-1".to_string(),
                pczt_bytes: test_pczt_bytes(1),
                expected_signature_count: 0,
            }],
            10_000,
        )
        .expect_err("oversized batch envelope should fail before UR encoding");

        assert_eq!(
            err,
            format!("Zcash batch request exceeds {ZCASH_SIGN_BATCH_MAX_TOTAL_BYTES} bytes")
        );
    }

    #[test]
    fn rejects_final_cbor_envelope_above_compact_limit() {
        let messages = [ZcashBatchMessageInput {
            id: "tx-1".to_string(),
            pczt_bytes: test_pczt_bytes(1),
            expected_signature_count: 0,
        }];
        let postcard = encode_zcash_sign_batch_postcard(&messages)
            .expect("test signing request should serialize");
        let request_id = "r".repeat(ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES - postcard.len());

        let err = encode_zcash_sign_batch_ur_parts(&request_id, &messages, 10_000)
            .expect_err("outer CBOR framing should push the request over the limit");

        assert_eq!(
            err,
            format!(
                "Zcash batch QR request exceeds {ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES} bytes"
            )
        );
    }

    #[test]
    fn decodes_zcash_sign_result_cbor() {
        let signed_one = b"signed-pczt-one".to_vec();
        let signed_two = b"signed-pczt-two".to_vec();
        let cbor = encode_test_sign_result(
            "request-1",
            &[
                ("tx-1", signed_one.clone(), sha256(&signed_one)),
                ("tx-2", signed_two.clone(), sha256(&signed_two)),
            ],
        );

        let decoded = decode_zcash_sign_result_cbor(&cbor).expect("result should decode");

        assert_eq!(decoded.version, ZCASH_SIGN_BATCH_VERSION);
        assert_eq!(decoded.request_id, "request-1");
        assert_eq!(decoded.results.len(), 2);
        assert_eq!(decoded.results[0].id, "tx-1");
        assert_eq!(decoded.results[0].signed_pczt_bytes, signed_one);
        assert_eq!(decoded.results[1].id, "tx-2");
        assert_eq!(decoded.results[1].signed_pczt_bytes, signed_two);
    }

    #[test]
    fn rejects_zcash_sign_result_digest_mismatch() {
        let signed = b"signed-pczt".to_vec();
        let mut wrong_digest = sha256(&signed);
        wrong_digest[0] ^= 0xff;
        let cbor = encode_test_sign_result("request-1", &[("tx-1", signed, wrong_digest)]);

        let err = decode_zcash_sign_result_cbor(&cbor).expect_err("digest mismatch should fail");

        assert_eq!(err, "Signed payload digest mismatch");
    }

    /// One test covers the session because it is global, so tests would share it.
    #[test]
    fn ur_session_finishes_a_late_scan_and_resets_on_another_message() {
        let scan = |part: &str| decode_ur_part(part, "zcash-pczt");
        let frames = |message: &[u8]| {
            let mut encoder = ur::Encoder::new(message, 200, "zcash-pczt").unwrap();
            std::iter::repeat_with(move || encoder.next_part().unwrap().to_uppercase())
        };
        let message: Vec<u8> = (0..10_000u32).map(|i| ((i * i) >> 7) as u8).collect();
        reset_ur_session();

        scan(&frames(&message).next().unwrap()).unwrap();
        let single = ur::ur::encode(b"single", "zcash-pczt");
        for stray in [&frames(&[1; 1000]).next().unwrap(), &single] {
            let error = scan(stray).err().unwrap();
            assert_eq!(error.code, Some(FailureCode::UrSessionReset));
            scan(&frames(&message).next().unwrap()).unwrap();
        }
        reset_ur_session();
        assert_eq!(scan(&single).unwrap().data.unwrap(), b"single");

        // The Keystone has already shown each of the 50 pieces once.
        let mut progress = 0;
        let (read, data) = frames(&message)
            .skip(50)
            .zip(1..)
            .find_map(|(frame, read)| {
                let result = scan(&frame).unwrap();
                assert!(result.progress >= progress);
                progress = result.progress;
                result.data.map(|data| (read, data))
            })
            .unwrap();
        assert_eq!(data, message);
        assert!(read <= 65, "read {read} frames for 50 pieces");
        assert!(UR_SESSION.lock().unwrap().is_none());
    }

    fn encode_test_sign_result(
        request_id: &str,
        messages: &[(&str, Vec<u8>, [u8; 32])],
    ) -> Vec<u8> {
        let mut cbor = Vec::new();
        let mut encoder = minicbor::Encoder::new(&mut cbor);

        encoder
            .map(3)
            .expect("result map")
            .u8(1)
            .expect("version key")
            .u32(ZCASH_SIGN_BATCH_VERSION)
            .expect("version")
            .u8(2)
            .expect("request key")
            .bytes(request_id.as_bytes())
            .expect("request")
            .u8(3)
            .expect("results key")
            .array(messages.len() as u64)
            .expect("results array");

        for (id, payload, digest) in messages {
            encoder
                .map(5)
                .expect("message map")
                .u8(1)
                .expect("id key")
                .bytes(id.as_bytes())
                .expect("id")
                .u8(2)
                .expect("status key")
                .u32(ZCASH_SIGN_STATUS_SIGNED)
                .expect("status")
                .u8(3)
                .expect("kind key")
                .u32(ZCASH_SIGN_MESSAGE_KIND_PCZT_V1)
                .expect("kind")
                .u8(4)
                .expect("payload key")
                .bytes(payload)
                .expect("payload")
                .u8(6)
                .expect("digest key")
                .bytes(digest)
                .expect("digest");
        }

        cbor
    }

    fn encode_test_sig_result_postcard(
        messages: &[Vec<(orchard::ValuePool, usize, [u8; 64])>],
    ) -> Vec<u8> {
        BatchSignResponse::new(
            messages
                .iter()
                .map(|signatures| {
                    signatures
                        .iter()
                        .map(|(pool, action_index, signature)| {
                            SpendAuthSignature::from_parts(*pool, *action_index, *signature)
                        })
                        .collect()
                })
                .collect(),
        )
        .serialize()
        .unwrap()
    }

    fn wrap_test_sig_result(request_id: &str, postcard: Vec<u8>) -> Vec<u8> {
        ZcashBatchSigResult::new(
            request_id.as_bytes().to_vec(),
            postcard,
            TEST_FIRMWARE_VERSION,
        )
        .try_into()
        .unwrap()
    }

    fn encode_test_sig_result(
        request_id: &str,
        messages: &[Vec<(orchard::ValuePool, usize, [u8; 64])>],
    ) -> Vec<u8> {
        wrap_test_sig_result(request_id, encode_test_sig_result_postcard(messages))
    }

    #[test]
    fn decodes_zcash_batch_sign_response() {
        let sig_a = [0x11u8; 64];
        let sig_b = [0x22u8; 64];
        let sig_c = [0x33u8; 64];
        let cbor = encode_test_sig_result(
            "request-1",
            &[
                vec![
                    (orchard::ValuePool::Orchard, 0, sig_a),
                    (orchard::ValuePool::Ironwood, 3, sig_b),
                ],
                vec![(orchard::ValuePool::Orchard, 7, sig_c)],
            ],
        );

        let (firmware_version, request_id, decoded) =
            decode_zcash_batch_sign_response(&cbor).expect("sig result should decode");

        assert_eq!(firmware_version, TEST_FIRMWARE_VERSION);
        assert_eq!(request_id, b"request-1");
        assert_eq!(decoded.signatures().len(), 2);

        assert_eq!(decoded.signatures()[0].len(), 2);
        assert_eq!(
            decoded.signatures()[0][0].value_pool(),
            orchard::ValuePool::Orchard
        );
        assert_eq!(decoded.signatures()[0][0].action_index(), 0);
        assert_eq!(decoded.signatures()[0][0].signature(), &sig_a);
        assert_eq!(
            decoded.signatures()[0][1].value_pool(),
            orchard::ValuePool::Ironwood
        );
        assert_eq!(decoded.signatures()[0][1].action_index(), 3);
        assert_eq!(decoded.signatures()[0][1].signature(), &sig_b);

        assert_eq!(decoded.signatures()[1].len(), 1);
        assert_eq!(
            decoded.signatures()[1][0].value_pool(),
            orchard::ValuePool::Orchard
        );
        assert_eq!(decoded.signatures()[1][0].action_index(), 7);
        assert_eq!(decoded.signatures()[1][0].signature(), &sig_c);
    }

    #[test]
    fn rejects_zcash_batch_sign_response_unsupported_version() {
        let mut postcard = encode_test_sig_result_postcard(&[vec![]]);
        postcard[4..8].copy_from_slice(&2u32.to_le_bytes());
        let cbor = wrap_test_sig_result("request-1", postcard);

        let err = decode_zcash_batch_sign_response(&cbor).expect_err("bad version should fail");

        assert!(err.contains("UnknownVersion(2)"));
    }

    #[test]
    fn rejects_zcash_batch_sign_response_duplicate_action_signature() {
        let cbor = encode_test_sig_result(
            "request-1",
            &[vec![
                (orchard::ValuePool::Orchard, 0, [0x11; 64]),
                (orchard::ValuePool::Orchard, 0, [0x22; 64]),
            ]],
        );

        let err =
            decode_zcash_batch_sign_response(&cbor).expect_err("duplicate action should fail");

        assert!(err.contains("Duplicate PCZT signature"));
    }

    #[test]
    fn rejects_zcash_batch_sign_response_empty_results() {
        let cbor = encode_test_sig_result("request-1", &[]);

        let err = decode_zcash_batch_sign_response(&cbor).expect_err("empty result should fail");

        assert!(err.contains("must contain 1 to"));
    }

    #[test]
    fn rejects_zcash_batch_sign_response_trailing_data() {
        let mut postcard = encode_test_sig_result_postcard(&[vec![]]);
        postcard.push(0x00);
        let cbor = wrap_test_sig_result("request-1", postcard);

        let err = decode_zcash_batch_sign_response(&cbor).expect_err("trailing data should fail");

        assert!(err.contains("Invalid PCZT batch signing response"));
    }

    #[test]
    fn rejects_zcash_batch_sign_response_empty_request_id() {
        let cbor = encode_test_sig_result("", &[vec![]]);

        let err = decode_zcash_batch_sign_response(&cbor)
            .expect_err("empty result request id should fail");

        assert_eq!(err, "Zcash batch result request id must not be empty");
    }

    #[test]
    fn compact_action_sigs_round_trip() {
        let sigs = vec![
            SpendAuthSignature::from_parts(orchard::ValuePool::Orchard, 0, [0x11; 64]),
            SpendAuthSignature::from_parts(orchard::ValuePool::Ironwood, 12, [0x22; 64]),
        ];
        let blob = encode_compact_action_sigs(&sigs).unwrap();
        // 4-byte count header + 2 records of 69 bytes each.
        assert_eq!(blob.len(), 4 + 2 * COMPACT_ACTION_SIG_LEN);
        assert_eq!(decode_compact_action_sigs(&blob).unwrap(), sigs);
    }

    #[test]
    fn compact_action_sigs_empty_round_trips() {
        let blob = encode_compact_action_sigs(&[]).unwrap();
        assert_eq!(blob, vec![0, 0, 0, 0]);
        assert!(decode_compact_action_sigs(&blob).unwrap().is_empty());
    }

    #[test]
    fn decode_compact_action_sigs_rejects_truncated_body() {
        let mut blob = encode_compact_action_sigs(&[SpendAuthSignature::from_parts(
            orchard::ValuePool::Orchard,
            3,
            [0x33; 64],
        )])
        .unwrap();
        blob.pop(); // drop one signature byte
        let err = decode_compact_action_sigs(&blob).expect_err("truncated blob should fail");
        assert!(err.contains("body bytes"));
    }

    #[test]
    fn decode_compact_action_sigs_rejects_short_header() {
        let err = decode_compact_action_sigs(&[0, 0]).expect_err("short header should fail");
        assert!(err.contains("count header"));
    }

    #[test]
    fn decode_compact_action_sigs_rejects_signature_count_over_limit() {
        let count = u32::try_from(ZCASH_SIGN_BATCH_MAX_SIGNATURES + 1).unwrap();
        let err = decode_compact_action_sigs(&count.to_le_bytes())
            .expect_err("oversized signature count should fail before allocation");
        assert!(err.contains("signature limit"));
    }
}
