//! Native-only multi-wallet custody. No wire types, OS authentication callbacks or I/O live here.
//!
//! The platform keeps the root device-bound and durably reserves a passcode attempt before
//! probing. Selected-wallet secret actions require fresh passcode authorization. Mutations operate on a detached document;
//! publishing its ciphertext and acknowledging durability are platform responsibilities.

mod attempts;
mod name;
mod security_log;
pub use attempts::{
    Attempt, AttemptBudget, AttemptKind, AttemptReservation, COUNTER_BYTES, Clock, DELAYS_MS,
    FAILURE_DECAY_MS,
};
pub use name::{
    VAULT_NAME_ADJECTIVES, VAULT_NAME_ARCHETYPES, WALLET_NAME_MAX_BYTES, WALLET_NAME_MAX_CHARS,
    is_valid_wallet_name,
};
pub use security_log::{
    ACTIVITY_KINDS, ACTIVITY_MAX_DAY, ACTIVITY_RETENTION_DAYS, ACTIVITY_ROWS, ActivityKind,
    activity_append, activity_visible,
};

/// Size of every sealed security log file.
pub const fn security_log_sealed_bytes() -> usize {
    security_log::SEALED_BYTES
}

use argon2::{Algorithm, Argon2, AssociatedData, Block, ParamsBuilder, Version};
use chacha20poly1305::{ChaCha20Poly1305, KeyInit, Nonce, Tag, aead::AeadInOut};
use sha2::{Digest as _, Sha256};
use thiserror::Error;
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use crate::native_vault::VaultMaterial;
use vault_core::NetworkId;

pub const SLOT_COUNT: usize = 5;
pub const ROOT_RECORD_BYTES: usize = 64;
pub const SLOT_PLAINTEXT_BYTES: usize = 256;
pub const WALLET_PRESENTATION_BYTES: usize = 141;
pub const SLOT_METADATA_BYTES: usize = 40;
pub const SLOT_CIPHERTEXT_BYTES: usize = SLOT_PLAINTEXT_BYTES + 16;
pub const SLOT_RECORD_BYTES: usize = SLOT_METADATA_BYTES + SLOT_CIPHERTEXT_BYTES;
pub const HEADER_BYTES: usize = 64 + SLOT_COUNT * SLOT_METADATA_BYTES + 12;
pub const DOCUMENT_BYTES: usize = HEADER_BYTES + SLOT_COUNT * SLOT_CIPHERTEXT_BYTES + 16;
const ROOT_MAGIC: &[u8; 8] = b"VVMROOT1";
const MAGIC: &[u8; 8] = b"VVMSTORE";
const FORMAT: u16 = 1;

/// Provisional RFC9106-sized memory budget; mobile calibration is explicitly outstanding.
/// Only this exact tuple is accepted. Untrusted files cannot choose unbounded KDF costs.
pub const ARGON_MEMORY_KIB: u32 = 65_536;
pub const ARGON_ITERATIONS: u32 = 3;
pub const ARGON_LANES: u32 = 1;
const DERIVED_BYTES: usize = 32 * SLOT_COUNT;

#[derive(Debug, Error, PartialEq, Eq)]
pub enum MultiWalletError {
    #[error("invalid native input")]
    InvalidInput,
    #[error("invalid passcode encoding")]
    InvalidPasscode,
    #[error("invalid root record")]
    InvalidRoot,
    #[error("unsupported storage format")]
    UnsupportedFormat,
    #[error("invalid storage document")]
    InvalidDocument,
    #[error("storage authentication failed")]
    AuthenticationFailed,
    #[error("passcode mismatch")]
    PasscodeMismatch,
    #[error("passcode unavailable")]
    DuplicatePasscode,
    #[error("wallet capacity reached")]
    Full,
    #[error("stale wallet selection")]
    StaleSelection,
    #[error("ambiguous wallet selection")]
    Ambiguous,
    #[error("invalid attempt reservation")]
    InvalidAttempt,
    #[error("attempt worker still in progress")]
    AttemptInProgress,
    #[error("attempt delayed")]
    Delayed(u64),
    #[error("invalid monotonic clock")]
    InvalidClock,
    #[error("randomness unavailable")]
    Random,
    #[error("counter overflow")]
    Overflow,
    #[error("key derivation unavailable")]
    Kdf,
}

fn zero_box<const N: usize>() -> Box<Zeroizing<[u8; N]>> {
    Box::new(Zeroizing::new([0; N]))
}

pub(super) fn random<const N: usize>() -> Result<[u8; N], MultiWalletError> {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).map_err(|_| MultiWalletError::Random)?;
    Ok(bytes)
}

#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum CredentialMethod {
    Pin = 1,
    Password = 2,
}

pub const PIN_DIGITS: usize = 6;
pub const PASSWORD_MIN_BYTES: usize = 8;
pub const PASSWORD_MAX_BYTES: usize = 64;

fn password_is_valid(password: &[u8]) -> bool {
    (PASSWORD_MIN_BYTES..=PASSWORD_MAX_BYTES).contains(&password.len())
        && password.iter().all(|byte| (0x21..=0x7e).contains(byte))
        && password.iter().any(u8::is_ascii_alphabetic)
        && password.iter().any(u8::is_ascii_digit)
        && password.iter().any(|byte| !byte.is_ascii_alphanumeric())
}

/// Exact native-entered credential bytes. No Debug/Clone/serialization implementation.
pub struct Passcode {
    method: CredentialMethod,
    bytes: Box<Zeroizing<Vec<u8>>>,
}
impl Passcode {
    /// The caller must erase its input buffer after this intentional native-only copy.
    pub fn from_digits(digits: &[u8]) -> Result<Self, MultiWalletError> {
        if digits.len() != PIN_DIGITS || !digits.iter().all(u8::is_ascii_digit) {
            return Err(MultiWalletError::InvalidPasscode);
        }
        Ok(Self {
            method: CredentialMethod::Pin,
            bytes: Box::new(Zeroizing::new(digits.to_vec())),
        })
    }
    /// Passwords are exact visible ASCII bytes and are never normalized or trimmed.
    pub fn from_password(password: &[u8]) -> Result<Self, MultiWalletError> {
        if !password_is_valid(password) {
            return Err(MultiWalletError::InvalidPasscode);
        }
        Ok(Self {
            method: CredentialMethod::Password,
            bytes: Box::new(Zeroizing::new(password.to_vec())),
        })
    }
    pub fn from_bytes(bytes: &[u8]) -> Result<Self, MultiWalletError> {
        Self::from_digits(bytes).or_else(|_| Self::from_password(bytes))
    }
    pub fn method(&self) -> CredentialMethod {
        self.method
    }
}
impl Zeroize for Passcode {
    fn zeroize(&mut self) {
        self.bytes.zeroize();
    }
}
impl ZeroizeOnDrop for Passcode {}

pub struct RootRecord {
    store: [u8; 16],
    secret: Box<Zeroizing<[u8; 32]>>,
}
impl RootRecord {
    pub fn generate() -> Result<Self, MultiWalletError> {
        let store = random()?;
        let mut secret = zero_box();
        getrandom::fill(secret.as_mut().as_mut_slice()).map_err(|_| MultiWalletError::Random)?;
        if store == [0; 16] || secret.iter().all(|b| *b == 0) {
            return Err(MultiWalletError::Random);
        }
        Ok(Self { store, secret })
    }
    pub fn store_id(&self) -> [u8; 16] {
        self.store
    }
    fn key(&self) -> Result<&[u8; 32], MultiWalletError> {
        if self.store == [0; 16] || self.secret.iter().all(|b| *b == 0) {
            return Err(MultiWalletError::InvalidRoot);
        }
        Ok(&self.secret)
    }
    pub fn protected_record(
        &self,
    ) -> Result<Box<Zeroizing<[u8; ROOT_RECORD_BYTES]>>, MultiWalletError> {
        let mut bytes = zero_box();
        bytes[..8].copy_from_slice(ROOT_MAGIC);
        bytes[8..10].copy_from_slice(&FORMAT.to_be_bytes());
        bytes[16..32].copy_from_slice(&self.store);
        bytes[32..].copy_from_slice(self.key()?);
        Ok(bytes)
    }
    pub fn from_protected_record(bytes: &[u8]) -> Result<Self, MultiWalletError> {
        if bytes.len() != ROOT_RECORD_BYTES
            || &bytes[..8] != ROOT_MAGIC
            || bytes[8..10] != FORMAT.to_be_bytes()
            || bytes[10..16].iter().any(|b| *b != 0)
        {
            return Err(MultiWalletError::InvalidRoot);
        }
        let mut secret = zero_box();
        secret.copy_from_slice(&bytes[32..]);
        let value = Self {
            store: bytes[16..32].try_into().expect("fixed root id"),
            secret,
        };
        value.key()?;
        Ok(value)
    }
}
impl Zeroize for RootRecord {
    fn zeroize(&mut self) {
        self.secret.zeroize();
        self.store.zeroize();
    }
}
impl ZeroizeOnDrop for RootRecord {}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum SetupOrigin {
    Unknown = 0,
    Created = 1,
    Restored = 2,
}

/// Whether a setup month has the stored form, `YYYY-MM`.
pub fn is_setup_month(month: &str) -> bool {
    month_number(month).is_some()
}

fn canonical_month_number(month: u32) -> bool {
    (1..=9999).contains(&(month / 100)) && (1..=12).contains(&(month % 100))
}

fn month_number(month: &str) -> Option<u32> {
    let b = month.as_bytes();
    if b.len() != 7 || b[4] != b'-' || !b[..4].iter().chain(&b[5..]).all(u8::is_ascii_digit) {
        return None;
    }
    let year = month[..4].parse::<u32>().ok()?;
    let month = month[5..].parse::<u32>().ok()?;
    let number = year * 100 + month;
    canonical_month_number(number).then_some(number)
}

/// One fixed native payload. Entropy and presentation fields share one zeroizing allocation.
pub struct WalletPlaintext(Box<Zeroizing<[u8; SLOT_PLAINTEXT_BYTES]>>);
impl WalletPlaintext {
    pub fn from_material(
        material: VaultMaterial,
        name: &str,
        avatar: u8,
    ) -> Result<Self, MultiWalletError> {
        if !is_valid_wallet_name(name) || avatar > 15 {
            return Err(MultiWalletError::InvalidDocument);
        }
        let mut value = Self(zero_box());
        let entropy = material.into_multi_wallet_entropy();
        value.0[..32].copy_from_slice(entropy.as_slice());
        value.0[32..34].copy_from_slice(&(name.len() as u16).to_be_bytes());
        value.0[34..34 + name.len()].copy_from_slice(name.as_bytes());
        value.0[162] = avatar;
        value.0[163] = 1; // This constructor accepts already-confirmed/restored VaultMaterial only.
        Ok(value)
    }
    fn presentation(&self) -> Box<Zeroizing<[u8; WALLET_PRESENTATION_BYTES]>> {
        let mut bytes = zero_box();
        bytes.copy_from_slice(&self.0[32..173]);
        bytes
    }

    pub fn name(&self) -> &str {
        let len = u16::from_be_bytes([self.0[32], self.0[33]]) as usize;
        std::str::from_utf8(&self.0[34..34 + len]).expect("validated wallet name")
    }
    fn set_presentation(&mut self, name: &str, avatar: u8) -> Result<(), MultiWalletError> {
        if !is_valid_wallet_name(name) || avatar > 15 {
            return Err(MultiWalletError::InvalidDocument);
        }
        self.0[32..162].fill(0);
        self.0[32..34].copy_from_slice(&(name.len() as u16).to_be_bytes());
        self.0[34..34 + name.len()].copy_from_slice(name.as_bytes());
        self.0[162] = avatar;
        Ok(())
    }
    pub fn avatar(&self) -> u8 {
        self.0[162]
    }
    pub fn set_setup(
        &mut self,
        origin: SetupOrigin,
        month: Option<&str>,
    ) -> Result<(), MultiWalletError> {
        let bytes = month.map(str::as_bytes);
        if let Some(bytes) = bytes
            && (bytes.len() != 7
                || bytes[4] != b'-'
                || !bytes[..4].iter().all(u8::is_ascii_digit)
                || !bytes[5..].iter().all(u8::is_ascii_digit)
                || &bytes[..4] == b"0000"
                || (&bytes[5..] < b"01".as_slice() || &bytes[5..] > b"12".as_slice()))
        {
            return Err(MultiWalletError::InvalidDocument);
        }
        if self.0[173..178].iter().any(|byte| *byte != 0) {
            return Err(MultiWalletError::InvalidDocument);
        }
        self.0[164] = origin as u8;
        self.0[165..173].fill(0);
        if let Some(bytes) = bytes {
            self.0[165] = 1;
            self.0[166..173].copy_from_slice(bytes);
        }
        Ok(())
    }
    fn parse(bytes: &[u8]) -> Result<Self, MultiWalletError> {
        if bytes.len() != SLOT_PLAINTEXT_BYTES {
            return Err(MultiWalletError::InvalidDocument);
        }
        let len = u16::from_be_bytes([bytes[32], bytes[33]]) as usize;
        if len > WALLET_NAME_MAX_BYTES
            || bytes[34 + len..162].iter().any(|b| *b != 0)
            || bytes[162] > 15
            || bytes[163] != 1
            || bytes[164] > 2
            || bytes[165] > 1
            || bytes[173..].iter().any(|b| *b != 0)
        {
            return Err(MultiWalletError::InvalidDocument);
        }
        let name = std::str::from_utf8(&bytes[34..34 + len])
            .map_err(|_| MultiWalletError::InvalidDocument)?;
        let name = name::stored_wallet_name(name).ok_or(MultiWalletError::InvalidDocument)?;
        let mut value = Self(zero_box());
        value.0.copy_from_slice(bytes);
        if name.len() != len {
            value.set_presentation(name, bytes[162])?;
        }
        let origin = match bytes[164] {
            0 => SetupOrigin::Unknown,
            1 => SetupOrigin::Created,
            2 => SetupOrigin::Restored,
            _ => return Err(MultiWalletError::InvalidDocument),
        };
        if bytes[165] == 0 {
            if bytes[166..173].iter().any(|b| *b != 0) {
                return Err(MultiWalletError::InvalidDocument);
            }
        } else {
            let month = std::str::from_utf8(&bytes[166..173])
                .map_err(|_| MultiWalletError::InvalidDocument)?;
            value.set_setup(origin, Some(month))?;
        }
        Ok(value)
    }
    pub fn into_material(self, network: NetworkId) -> Result<VaultMaterial, MultiWalletError> {
        if self.0[163] != 1 {
            return Err(MultiWalletError::InvalidDocument);
        }
        let mut entropy = zero_box();
        entropy.copy_from_slice(&self.0[..32]);
        Ok(VaultMaterial::from_multi_wallet_entropy(entropy, network))
    }
    pub fn with_material<T>(
        &self,
        network: NetworkId,
        body: impl FnOnce(&VaultMaterial) -> T,
    ) -> Result<T, MultiWalletError> {
        if self.0[163] != 1 {
            return Err(MultiWalletError::InvalidDocument);
        }
        let mut entropy = zero_box();
        entropy.copy_from_slice(&self.0[..32]);
        let material = VaultMaterial::from_multi_wallet_entropy(entropy, network);
        Ok(body(&material))
    }
}
impl Zeroize for WalletPlaintext {
    fn zeroize(&mut self) {
        self.0.zeroize();
    }
}
impl ZeroizeOnDrop for WalletPlaintext {}

struct Slot(Box<Zeroizing<[u8; SLOT_RECORD_BYTES]>>);
impl Slot {
    fn empty() -> Self {
        Self(zero_box())
    }
    fn occupied(&self) -> bool {
        self.0[0] == 1
    }
    fn generation(&self) -> u64 {
        u64::from_be_bytes(self.0[20..28].try_into().expect("fixed generation"))
    }
    fn id(&self) -> [u8; 16] {
        self.0[4..20].try_into().expect("fixed wallet id")
    }
    fn validate(&self) -> Result<(), MultiWalletError> {
        if self.0[0] > 1 || self.0[1..4] != [0; 3] {
            return Err(MultiWalletError::InvalidDocument);
        }
        if self.occupied() {
            if self.id() == [0; 16] || self.generation() == 0 {
                return Err(MultiWalletError::InvalidDocument);
            }
        } else if self.0[4..20]
            .iter()
            .chain(self.0[28..].iter())
            .any(|b| *b != 0)
        {
            return Err(MultiWalletError::InvalidDocument);
        }
        Ok(())
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum StartupScreen {
    Welcome,
    Passcode,
}

/// Unauthenticated public occupancy classification; it does not prove an empty store.
/// Normal initialization, overwrite and wallet mutation require authenticated state.
/// Native adapters may use Welcome only as one guard for separately admitted
/// unusable-root retirement, under their exact on-disk snapshot and writer fence.
/// This hint alone never grants permission to delete or replace a usable store.
pub struct UnauthenticatedStartupHint(StartupScreen);
impl UnauthenticatedStartupHint {
    pub fn screen(&self) -> StartupScreen {
        self.0
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub struct WalletSelection {
    store: [u8; 16],
    wallet: [u8; 16],
    slot: u8,
    generation: u64,
}
impl WalletSelection {
    pub fn store_id(self) -> [u8; 16] {
        self.store
    }
    pub fn wallet_id(self) -> [u8; 16] {
        self.wallet
    }
    pub fn slot(self) -> u8 {
        self.slot
    }
    pub fn generation(self) -> u64 {
        self.generation
    }
}

pub struct SelectedWallet {
    selection: WalletSelection,
    occupied_count: u8,
    key: Box<Zeroizing<[u8; 32]>>,
    activity_key: Box<Zeroizing<[u8; 32]>>,
    document: [u8; 32],
    presentation: Box<Zeroizing<[u8; WALLET_PRESENTATION_BYTES]>>,
    credential_method: CredentialMethod,
}
impl SelectedWallet {
    /// Count from the authenticated document that established this selection.
    pub fn occupied_count(&self) -> u8 {
        self.occupied_count
    }
    pub fn presentation(&self) -> &[u8; WALLET_PRESENTATION_BYTES] {
        &self.presentation
    }
    /// Validated stored presentation name; empty slots have no local alias.
    pub fn account_display_name(&self) -> Option<&str> {
        let len = usize::from(u16::from_be_bytes(
            self.presentation[..2]
                .try_into()
                .expect("fixed name length"),
        ));
        let name =
            std::str::from_utf8(&self.presentation[2..2 + len]).expect("validated stored name");
        (!name.is_empty()).then_some(name)
    }
    /// The account QR bounds the NFC name independently of local presentation.
    pub fn account_qr_name(&self) -> Option<&str> {
        self.account_display_name().and_then(name::account_qr_name)
    }
    /// Returns only a stable persona label, never the native activity/name key.
    /// No seed read, hidden record, metadata write or RNG is needed for disclosure.
    pub fn derived_account_qr_name(
        &self,
        fingerprint: &[u8; 32],
    ) -> Result<String, MultiWalletError> {
        name::derived_account_qr_name(&self.activity_key, fingerprint)
    }
    pub fn selection(&self) -> WalletSelection {
        self.selection
    }
    pub fn credential_method(&self) -> CredentialMethod {
        self.credential_method
    }
    pub fn matches_document(&self, document: &VaultDocument) -> bool {
        self.selection.store == document.store && self.document == document.commitment()
    }
    pub fn confirmed_by(&self, committed: &CommittedDocument) -> bool {
        self.selection.store == committed.store && self.document == committed.document
    }
}
impl Zeroize for SelectedWallet {
    fn zeroize(&mut self) {
        self.key.zeroize();
        self.activity_key.zeroize();
        self.presentation.zeroize();
    }
}
impl ZeroizeOnDrop for SelectedWallet {}

pub struct UnlockedWallet {
    selected: SelectedWallet,
    plaintext: WalletPlaintext,
}
impl UnlockedWallet {
    pub fn selection(&self) -> WalletSelection {
        self.selected.selection
    }
    pub fn credential_method(&self) -> CredentialMethod {
        self.selected.credential_method
    }
    pub fn into_parts(self) -> (SelectedWallet, WalletPlaintext) {
        (self.selected, self.plaintext)
    }
}

/// Action-local authorization for the second, separately budgeted candidate in a PIN change.
/// The native action owner must drop this on lock/cancellation and bound its lifetime.
pub struct PasscodeChange {
    selection: WalletSelection,
    document_generation: u64,
    used: bool,
    credential_method: CredentialMethod,
}

/// Action-local add authorization. Never kept while waiting for PIN input; no wallet entropy.
pub struct PreparedAddition {
    store: [u8; 16],
    document_generation: u64,
    slot: usize,
    slot_generation: u64,
    key: Option<Box<Zeroizing<[u8; 32]>>>,
    credential_method: CredentialMethod,
}
impl Zeroize for PreparedAddition {
    fn zeroize(&mut self) {
        self.key = None;
    }
}
impl ZeroizeOnDrop for PreparedAddition {}

/// Ciphertext prepared for native durable replacement, not evidence that a write happened.
pub struct PendingWrite {
    bytes: Vec<u8>,
    store: [u8; 16],
    generation: u64,
    document: [u8; 32],
}
pub struct CommittedDocument {
    store: [u8; 16],
    generation: u64,
    document: [u8; 32],
}
impl PendingWrite {
    pub fn bytes(&self) -> &[u8] {
        &self.bytes
    }
    /// Native must supply readback AFTER its complete durable commit, never the input buffer.
    pub fn acknowledge(self, readback: &[u8]) -> Result<CommittedDocument, MultiWalletError> {
        if self.bytes != readback {
            return Err(MultiWalletError::InvalidDocument);
        }
        Ok(CommittedDocument {
            store: self.store,
            generation: self.generation,
            document: self.document,
        })
    }
}
impl CommittedDocument {
    pub fn matches(&self, document: &VaultDocument) -> bool {
        self.store == document.store
            && self.generation == document.generation
            && self.document == document.commitment()
    }
    pub fn store_id(&self) -> [u8; 16] {
        self.store
    }
    pub fn generation(&self) -> u64 {
        self.generation
    }
}

/// An authenticated operation-local snapshot. Never keep an unsealed document between actions.
pub struct VaultDocument {
    activity_context: Box<Zeroizing<[u8; 32]>>,
    store: [u8; 16],
    salt: [u8; 16],
    generation: u64,
    slots: [Slot; SLOT_COUNT],
}

pub(super) fn crypt(
    key: &[u8; 32],
    nonce: &[u8; 12],
    aad: &[u8],
    bytes: &[u8],
    encrypt: bool,
) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
    let cipher = ChaCha20Poly1305::new(key.into());
    let mut output = Zeroizing::new(bytes.to_vec());
    if encrypt {
        let tag = cipher
            .encrypt_inout_detached(&Nonce::from(*nonce), aad, output.as_mut_slice().into())
            .map_err(|_| MultiWalletError::AuthenticationFailed)?;
        output.extend_from_slice(&tag);
    } else {
        if output.len() < 16 {
            return Err(MultiWalletError::InvalidDocument);
        }
        let end = output.len() - 16;
        let tag: [u8; 16] = output[end..].try_into().expect("fixed authentication tag");
        output.truncate(end);
        cipher
            .decrypt_inout_detached(
                &Nonce::from(*nonce),
                aad,
                output.as_mut_slice().into(),
                &Tag::from(tag),
            )
            .map_err(|_| MultiWalletError::AuthenticationFailed)?;
    }
    Ok(output)
}

impl VaultDocument {
    /// The native adapter supplies a validated on-disk snapshot, not an uncommitted write buffer.
    pub fn open_committed(
        root: &RootRecord,
        bytes: &[u8],
    ) -> Result<(Self, CommittedDocument), MultiWalletError> {
        let document = Self::open(root, bytes)?;
        let committed = CommittedDocument {
            store: document.store,
            generation: document.generation,
            document: document.commitment(),
        };
        Ok((document, committed))
    }
    pub fn startup_hint(bytes: &[u8]) -> Result<UnauthenticatedStartupHint, MultiWalletError> {
        let occupied = Self::public_occupancy(bytes)?;
        Ok(UnauthenticatedStartupHint(if occupied == 0 {
            StartupScreen::Welcome
        } else {
            StartupScreen::Passcode
        }))
    }
    /// Returns only whether every public slot marker is occupied. This is an
    /// unauthenticated admission hint; protected addition must recheck capacity.
    pub fn capacity_reached_hint(bytes: &[u8]) -> Result<bool, MultiWalletError> {
        Ok(Self::public_occupancy(bytes)? == SLOT_COUNT)
    }
    fn public_occupancy(bytes: &[u8]) -> Result<usize, MultiWalletError> {
        if bytes.len() != DOCUMENT_BYTES || &bytes[..8] != MAGIC {
            return Err(MultiWalletError::InvalidDocument);
        }
        if bytes[8..10] != FORMAT.to_be_bytes() {
            return Err(MultiWalletError::UnsupportedFormat);
        }
        let mut occupied = 0;
        for i in 0..SLOT_COUNT {
            match bytes[64 + i * SLOT_METADATA_BYTES] {
                0 => {}
                1 => occupied += 1,
                _ => return Err(MultiWalletError::InvalidDocument),
            }
        }
        Ok(occupied)
    }
    pub fn prepare_write(&self, root: &RootRecord) -> Result<PendingWrite, MultiWalletError> {
        Ok(PendingWrite {
            bytes: self.seal(root)?,
            store: self.store,
            generation: self.generation,
            document: self.commitment(),
        })
    }
    pub fn empty(root: &RootRecord) -> Result<Self, MultiWalletError> {
        root.key()?;
        Ok(Self {
            activity_context: security_log::root_context(root)?,
            store: root.store,
            salt: random()?,
            generation: 0,
            slots: std::array::from_fn(|_| Slot::empty()),
        })
    }
    pub fn store_id(&self) -> [u8; 16] {
        self.store
    }
    pub fn generation(&self) -> u64 {
        self.generation
    }
    pub fn startup(&self) -> StartupScreen {
        if self.occupied() == 0 {
            StartupScreen::Welcome
        } else {
            StartupScreen::Passcode
        }
    }
    pub fn occupied(&self) -> usize {
        self.slots.iter().filter(|s| s.occupied()).count()
    }
    pub fn slot_record(&self, index: usize) -> Option<&[u8]> {
        self.slots.get(index).map(|s| s.0.as_slice())
    }
    fn commitment(&self) -> [u8; 32] {
        let mut hash = Sha256::new();
        hash.update(b"vault.multi-wallet.storage-commit.v1\0");
        hash.update(self.header([0; 12]));
        for slot in &self.slots {
            hash.update(&slot.0[SLOT_METADATA_BYTES..]);
        }
        hash.finalize().into()
    }

    fn validate(&self) -> Result<(), MultiWalletError> {
        if self.store == [0; 16] || self.salt == [0; 16] {
            return Err(MultiWalletError::InvalidDocument);
        }
        for (i, slot) in self.slots.iter().enumerate() {
            slot.validate()?;
            if slot.occupied()
                && self.slots[..i]
                    .iter()
                    .any(|s| s.occupied() && s.id() == slot.id())
            {
                return Err(MultiWalletError::InvalidDocument);
            }
        }
        if self.generation == 0 && self.occupied() != 0 {
            return Err(MultiWalletError::InvalidDocument);
        }
        Ok(())
    }
    fn header(&self, nonce: [u8; 12]) -> Vec<u8> {
        let mut h = vec![0; HEADER_BYTES];
        h[..8].copy_from_slice(MAGIC);
        h[8..10].copy_from_slice(&FORMAT.to_be_bytes());
        h[12..28].copy_from_slice(&self.store);
        h[28..36].copy_from_slice(&self.generation.to_be_bytes());
        h[36..52].copy_from_slice(&self.salt);
        h[52..56].copy_from_slice(&ARGON_MEMORY_KIB.to_be_bytes());
        h[56..60].copy_from_slice(&ARGON_ITERATIONS.to_be_bytes());
        h[60..64].copy_from_slice(&ARGON_LANES.to_be_bytes());
        for (i, slot) in self.slots.iter().enumerate() {
            h[64 + i * SLOT_METADATA_BYTES..64 + (i + 1) * SLOT_METADATA_BYTES]
                .copy_from_slice(&slot.0[..SLOT_METADATA_BYTES]);
        }
        h[HEADER_BYTES - 12..].copy_from_slice(&nonce);
        h
    }
    pub fn seal(&self, root: &RootRecord) -> Result<Vec<u8>, MultiWalletError> {
        self.validate()?;
        if self.store != root.store {
            return Err(MultiWalletError::InvalidRoot);
        }
        let nonce = random()?;
        let mut result = self.header(nonce);
        let mut body = Zeroizing::new(Vec::with_capacity(SLOT_COUNT * SLOT_CIPHERTEXT_BYTES));
        for slot in &self.slots {
            body.extend_from_slice(&slot.0[SLOT_METADATA_BYTES..]);
        }
        result.extend_from_slice(&crypt(root.key()?, &nonce, &result, &body, true)?);
        Ok(result)
    }
    pub fn open(root: &RootRecord, bytes: &[u8]) -> Result<Self, MultiWalletError> {
        if bytes.len() != DOCUMENT_BYTES || &bytes[..8] != MAGIC {
            return Err(MultiWalletError::InvalidDocument);
        }
        if bytes[8..10] != FORMAT.to_be_bytes() {
            return Err(MultiWalletError::UnsupportedFormat);
        }
        // Authenticate the complete public header before trusting any storage/KDF field.
        let nonce = bytes[HEADER_BYTES - 12..HEADER_BYTES]
            .try_into()
            .expect("fixed outer nonce");
        let body = crypt(
            root.key()?,
            &nonce,
            &bytes[..HEADER_BYTES],
            &bytes[HEADER_BYTES..],
            false,
        )?;
        if bytes[10..12] != [0; 2]
            || bytes[12..28] != root.store
            || bytes[52..56] != ARGON_MEMORY_KIB.to_be_bytes()
            || bytes[56..60] != ARGON_ITERATIONS.to_be_bytes()
            || bytes[60..64] != ARGON_LANES.to_be_bytes()
        {
            return Err(MultiWalletError::InvalidDocument);
        }
        let mut value = Self {
            activity_context: security_log::root_context(root)?,
            store: root.store,
            salt: bytes[36..52].try_into().expect("fixed salt"),
            generation: u64::from_be_bytes(bytes[28..36].try_into().expect("fixed generation")),
            slots: std::array::from_fn(|_| Slot::empty()),
        };
        for (i, slot) in value.slots.iter_mut().enumerate() {
            slot.0[..SLOT_METADATA_BYTES].copy_from_slice(
                &bytes[64 + i * SLOT_METADATA_BYTES..64 + (i + 1) * SLOT_METADATA_BYTES],
            );
            slot.0[SLOT_METADATA_BYTES..]
                .copy_from_slice(&body[i * SLOT_CIPHERTEXT_BYTES..(i + 1) * SLOT_CIPHERTEXT_BYTES]);
        }
        value.validate()?;
        Ok(value)
    }
    fn keys(
        &self,
        credential: &Passcode,
    ) -> Result<Box<Zeroizing<[u8; DERIVED_BYTES]>>, MultiWalletError> {
        let valid = match credential.method {
            CredentialMethod::Pin => {
                credential.bytes.len() == 6 && credential.bytes.iter().all(u8::is_ascii_digit)
            }
            CredentialMethod::Password => password_is_valid(credential.bytes.as_slice()),
        };
        if !valid {
            return Err(MultiWalletError::InvalidPasscode);
        }
        let mut domain = [0; 32];
        let label = match credential.method {
            // Preserve the unshipped PIN test vectors while keeping the password KDF domain
            // cryptographically separate.
            CredentialMethod::Pin => b"VVSlotKeys-v1\0\0\0",
            CredentialMethod::Password => b"VVSlotPwd-v1\0\0\0\0",
        };
        domain[..16].copy_from_slice(label);
        domain[16..].copy_from_slice(&self.store);
        let mut builder = ParamsBuilder::new();
        builder
            .m_cost(ARGON_MEMORY_KIB)
            .t_cost(ARGON_ITERATIONS)
            .p_cost(ARGON_LANES)
            .output_len(DERIVED_BYTES)
            .data(AssociatedData::new(&domain).map_err(|_| MultiWalletError::Kdf)?);
        let params = builder.build().map_err(|_| MultiWalletError::Kdf)?;
        let blocks = params.block_count();
        let mut memory = Zeroizing::new(Vec::<Block>::new());
        memory
            .try_reserve_exact(blocks)
            .map_err(|_| MultiWalletError::Kdf)?;
        memory.resize_with(blocks, Block::new);
        let mut keys = zero_box();
        Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
            .hash_password_into_with_memory(
                credential.bytes.as_slice(),
                &self.salt,
                keys.as_mut().as_mut_slice(),
                memory.as_mut_slice(),
            )
            .map_err(|_| MultiWalletError::Kdf)?;
        Ok(keys)
    }
    fn slot_aad(&self, index: usize, slot: &Slot) -> Vec<u8> {
        let mut aad = b"vault.multi-wallet.slot.v1\0".to_vec();
        aad.extend_from_slice(&self.store);
        aad.push(index as u8);
        aad.extend_from_slice(&slot.0[..SLOT_METADATA_BYTES]);
        aad
    }
    fn selection(&self, index: usize) -> WalletSelection {
        let slot = &self.slots[index];
        WalletSelection {
            store: self.store,
            wallet: slot.id(),
            slot: index as u8,
            generation: slot.generation(),
        }
    }
    fn check_selection(&self, selection: WalletSelection) -> Result<usize, MultiWalletError> {
        let index = selection.slot as usize;
        if index >= SLOT_COUNT
            || !self.slots[index].occupied()
            || self.selection(index) != selection
        {
            return Err(MultiWalletError::StaleSelection);
        }
        Ok(index)
    }
    fn probe_validated<T>(
        &self,
        keys: &[u8; DERIVED_BYTES],
        matched: impl Fn(WalletSelection, WalletPlaintext, &[u8; 32]) -> T,
    ) -> Result<Option<T>, MultiWalletError> {
        let mut found = None;
        let mut count = 0;
        let mut malformed = false;
        for (i, slot) in self.slots.iter().enumerate() {
            if !slot.occupied() {
                continue;
            }
            let key: &[u8; 32] = keys[i * 32..(i + 1) * 32]
                .try_into()
                .expect("fixed subkey domain");
            let nonce = slot.0[28..40].try_into().expect("fixed slot nonce");
            match crypt(
                key,
                &nonce,
                &self.slot_aad(i, slot),
                &slot.0[SLOT_METADATA_BYTES..],
                false,
            ) {
                Ok(plaintext) => {
                    count += 1;
                    match WalletPlaintext::parse(&plaintext) {
                        Ok(plaintext) => {
                            found = Some(matched(self.selection(i), plaintext, key));
                        }
                        Err(_) => malformed = true,
                    }
                }
                Err(MultiWalletError::AuthenticationFailed) => {}
                Err(error) => return Err(error),
            }
        }
        if malformed {
            return Err(MultiWalletError::InvalidDocument);
        }
        if count > 1 {
            return Err(MultiWalletError::Ambiguous);
        }
        Ok(found)
    }
    fn probe(
        &self,
        keys: &[u8; DERIVED_BYTES],
        credential_method: CredentialMethod,
    ) -> Result<Option<UnlockedWallet>, MultiWalletError> {
        self.probe_validated(keys, |selection, plaintext, key| {
            let mut owned = zero_box();
            owned.copy_from_slice(key);
            UnlockedWallet {
                selected: SelectedWallet {
                    selection,
                    occupied_count: self.occupied() as u8,
                    key: owned,
                    activity_key: security_log::derive_key(
                        &plaintext,
                        selection,
                        &self.activity_context,
                    ),
                    document: self.commitment(),
                    presentation: plaintext.presentation(),
                    credential_method,
                },
                plaintext,
            }
        })
    }
    pub fn unlock(
        &mut self,
        pin: &Passcode,
        attempt: &mut Attempt,
    ) -> Result<UnlockedWallet, MultiWalletError> {
        attempt.claim(self.store, AttemptKind::Unlock)?;
        let result = self
            .keys(pin)
            .and_then(|keys| self.probe(&keys, pin.method()));
        attempt.finish()?;
        let result = result?.ok_or(MultiWalletError::PasscodeMismatch)?;
        attempt.valid_credential();
        Ok(result)
    }
    /// Recheck only this selected wallet without switching it or retaining another key.
    pub fn verify_selected_passcode(
        &self,
        selected: WalletSelection,
        pin: &Passcode,
        attempt: &mut Attempt,
    ) -> Result<(), MultiWalletError> {
        attempt.claim(self.store, AttemptKind::Reauthorize)?;
        self.check_selection(selected)?;
        let found = self
            .keys(pin)
            // Verification discards every validated plaintext immediately. It does not
            // construct an unlocked wallet, activity key or seed.
            .and_then(|keys| self.probe_validated(&keys, |selection, _plaintext, _key| selection));
        attempt.finish()?;
        let found = found?.ok_or(MultiWalletError::PasscodeMismatch)?;
        if found != selected {
            return Err(MultiWalletError::PasscodeMismatch);
        }
        attempt.valid_credential();
        Ok(())
    }

    pub fn reopen(&self, selected: &SelectedWallet) -> Result<WalletPlaintext, MultiWalletError> {
        if !selected.matches_document(self) {
            return Err(MultiWalletError::StaleSelection);
        }
        let i = self.check_selection(selected.selection)?;
        let slot = &self.slots[i];
        let nonce = slot.0[28..40].try_into().expect("fixed slot nonce");
        let plaintext = crypt(
            &selected.key,
            &nonce,
            &self.slot_aad(i, slot),
            &slot.0[SLOT_METADATA_BYTES..],
            false,
        )?;
        WalletPlaintext::parse(&plaintext)
    }
    /// Operation-local presentation rewrite after a fresh protected root read.
    /// Keep the existing live selection until the returned candidate is durably acknowledged.
    pub fn rewrite_presentation(
        &mut self,
        selected: &SelectedWallet,
        name: &str,
        avatar: u8,
    ) -> Result<SelectedWallet, MultiWalletError> {
        let i = self.check_selection(selected.selection)?;
        let mut plaintext = self.reopen(selected)?;
        plaintext.set_presentation(name, avatar)?;
        let generation = self
            .generation
            .checked_add(1)
            .ok_or(MultiWalletError::Overflow)?;
        let slot_generation = selected
            .selection
            .generation
            .checked_add(1)
            .ok_or(MultiWalletError::Overflow)?;
        let replacement = self.encrypt_slot(
            i,
            selected.selection.wallet,
            slot_generation,
            &selected.key,
            &plaintext,
        )?;
        let mut key = zero_box();
        key.copy_from_slice(selected.key.as_slice());
        self.slots[i] = replacement;
        self.generation = generation;
        Ok(SelectedWallet {
            selection: self.selection(i),
            occupied_count: self.occupied() as u8,
            key,
            activity_key: security_log::derive_key(
                &plaintext,
                self.selection(i),
                &self.activity_context,
            ),
            document: self.commitment(),
            presentation: plaintext.presentation(),
            credential_method: selected.credential_method,
        })
    }
    fn encrypt_slot(
        &self,
        i: usize,
        id: [u8; 16],
        generation: u64,
        key: &[u8; 32],
        plain: &WalletPlaintext,
    ) -> Result<Slot, MultiWalletError> {
        let mut slot = Slot::empty();
        slot.0[0] = 1;
        slot.0[4..20].copy_from_slice(&id);
        slot.0[20..28].copy_from_slice(&generation.to_be_bytes());
        let nonce = random()?;
        slot.0[28..40].copy_from_slice(&nonce);
        let encrypted = crypt(
            key,
            &nonce,
            &self.slot_aad(i, &slot),
            plain.0.as_slice(),
            true,
        )?;
        slot.0[SLOT_METADATA_BYTES..].copy_from_slice(&encrypted);
        Ok(slot)
    }
    pub fn add(
        &mut self,
        pin: &Passcode,
        plain: WalletPlaintext,
        attempt: &mut Attempt,
    ) -> Result<WalletSelection, MultiWalletError> {
        self.add_opened(pin, plain, attempt)
            .map(|opened| opened.selection())
    }

    /// Retain only the newly selected slot key after the native durable commit.
    pub fn add_opened(
        &mut self,
        pin: &Passcode,
        plain: WalletPlaintext,
        attempt: &mut Attempt,
    ) -> Result<UnlockedWallet, MultiWalletError> {
        drop(WalletPlaintext::parse(plain.0.as_slice())?);
        let mut prepared = self.prepare_add(pin, attempt)?;
        self.finish_add(&mut prepared, plain)
    }
    /// One budgeted guess, before the native recovery draft is consumed. No entropy is retained.
    pub fn prepare_add(
        &self,
        pin: &Passcode,
        attempt: &mut Attempt,
    ) -> Result<PreparedAddition, MultiWalletError> {
        attempt.claim(self.store, AttemptKind::Duplicate)?;
        let candidate = self.keys(pin).and_then(|keys| {
            let found = self.probe(&keys, pin.method())?;
            Ok((keys, found))
        });
        attempt.finish()?;
        let (keys, found) = candidate?;
        if found.is_some() {
            attempt.valid_credential();
            return Err(MultiWalletError::DuplicatePasscode);
        }
        let slot = self
            .slots
            .iter()
            .position(|s| !s.occupied())
            .ok_or(MultiWalletError::Full)?;
        self.generation
            .checked_add(1)
            .ok_or(MultiWalletError::Overflow)?;
        self.slots[slot]
            .generation()
            .checked_add(1)
            .ok_or(MultiWalletError::Overflow)?;
        let mut key = zero_box();
        key.copy_from_slice(&keys[slot * 32..(slot + 1) * 32]);
        Ok(PreparedAddition {
            store: self.store,
            document_generation: self.generation,
            slot,
            slot_generation: self.slots[slot].generation(),
            key: Some(key),
            credential_method: pin.method(),
        })
    }
    /// No second PIN probe: use only the exact checked snapshot and the pending add key.
    pub fn finish_add(
        &mut self,
        prepared: &mut PreparedAddition,
        plain: WalletPlaintext,
    ) -> Result<UnlockedWallet, MultiWalletError> {
        drop(WalletPlaintext::parse(plain.0.as_slice())?);
        let i = prepared.slot;
        if prepared.store != self.store
            || prepared.document_generation != self.generation
            || i >= SLOT_COUNT
            || self.slots[i].occupied()
            || self.slots[i].generation() != prepared.slot_generation
        {
            return Err(MultiWalletError::StaleSelection);
        }
        let key = prepared
            .key
            .as_ref()
            .ok_or(MultiWalletError::StaleSelection)?;
        let generation = self
            .generation
            .checked_add(1)
            .ok_or(MultiWalletError::Overflow)?;
        let slot_generation = prepared
            .slot_generation
            .checked_add(1)
            .ok_or(MultiWalletError::Overflow)?;
        let id = random()?;
        if id == [0; 16] || self.slots.iter().any(|s| s.occupied() && s.id() == id) {
            return Err(MultiWalletError::Random);
        }
        let slot = self.encrypt_slot(i, id, slot_generation, key, &plain)?;
        let key = prepared
            .key
            .take()
            .ok_or(MultiWalletError::StaleSelection)?;
        self.slots[i] = slot;
        self.generation = generation;
        Ok(UnlockedWallet {
            selected: SelectedWallet {
                selection: self.selection(i),
                occupied_count: self.occupied() as u8,
                key,
                activity_key: security_log::derive_key(
                    &plain,
                    self.selection(i),
                    &self.activity_context,
                ),
                document: self.commitment(),
                presentation: plain.presentation(),
                credential_method: prepared.credential_method,
            },
            plaintext: plain,
        })
    }
    pub fn remove(
        &mut self,
        selected: WalletSelection,
        pin: &Passcode,
        attempt: &mut Attempt,
    ) -> Result<(), MultiWalletError> {
        attempt.claim(self.store, AttemptKind::Delete)?;
        let i = self.check_selection(selected)?;
        let found = self
            .keys(pin)
            .and_then(|keys| self.probe(&keys, pin.method()));
        attempt.finish()?;
        let found = found?.ok_or(MultiWalletError::PasscodeMismatch)?;
        if found.selection() != selected {
            return Err(MultiWalletError::PasscodeMismatch);
        }
        let generation = self
            .generation
            .checked_add(1)
            .ok_or(MultiWalletError::Overflow)?;
        let slot_generation = selected
            .generation
            .checked_add(1)
            .ok_or(MultiWalletError::Overflow)?;
        let mut empty = Slot::empty();
        empty.0[20..28].copy_from_slice(&slot_generation.to_be_bytes());
        self.slots[i] = empty;
        self.generation = generation;
        attempt.valid_credential();
        Ok(())
    }
    pub fn begin_passcode_change(
        &self,
        selected: WalletSelection,
        old: &Passcode,
        attempt: &mut Attempt,
    ) -> Result<PasscodeChange, MultiWalletError> {
        attempt.claim(self.store, AttemptKind::Change)?;
        self.check_selection(selected)?;
        let found = self
            .keys(old)
            .and_then(|keys| self.probe(&keys, old.method()));
        attempt.finish()?;
        let found = found?.ok_or(MultiWalletError::PasscodeMismatch)?;
        if found.selection() != selected {
            return Err(MultiWalletError::PasscodeMismatch);
        }
        attempt.valid_credential();
        Ok(PasscodeChange {
            selection: selected,
            document_generation: self.generation,
            used: false,
            credential_method: old.method(),
        })
    }
    /// Complete/persist the old candidate before reserving this new one. No live key is changed;
    /// publish the returned selection only AFTER the candidate document's durable ACK.
    pub fn finish_passcode_change(
        &mut self,
        change: &mut PasscodeChange,
        session: &SelectedWallet,
        new: &Passcode,
        attempt: &mut Attempt,
    ) -> Result<SelectedWallet, MultiWalletError> {
        if new.method() != change.credential_method
            || session.credential_method != change.credential_method
        {
            return Err(MultiWalletError::InvalidPasscode);
        }
        attempt.claim(self.store, AttemptKind::Duplicate)?;
        let selected = change.selection;
        let i = self.check_selection(selected)?;
        if change.used
            || change.document_generation != self.generation
            || session.selection != selected
        {
            return Err(MultiWalletError::StaleSelection);
        }
        let candidate = self.keys(new).and_then(|keys| {
            let found = self.probe(&keys, new.method())?;
            Ok((keys, found))
        });
        attempt.finish()?;
        let (keys, found) = candidate?;
        if found.is_some() {
            attempt.valid_credential();
            return Err(MultiWalletError::DuplicatePasscode);
        }
        // No entropy lives in PasscodeChange while native waits for new PIN input.
        // The current session key reopens only this authenticated action-local snapshot.
        let plaintext = self.reopen(session)?;
        let generation = self
            .generation
            .checked_add(1)
            .ok_or(MultiWalletError::Overflow)?;
        let slot_generation = selected
            .generation
            .checked_add(1)
            .ok_or(MultiWalletError::Overflow)?;
        let key = &keys[i * 32..(i + 1) * 32];
        let replacement = self.encrypt_slot(
            i,
            selected.wallet,
            slot_generation,
            key.try_into().expect("fixed subkey"),
            &plaintext,
        )?;
        let mut owned = zero_box();
        owned.copy_from_slice(key);
        self.slots[i] = replacement;
        self.generation = generation;
        change.used = true;
        Ok(SelectedWallet {
            selection: self.selection(i),
            occupied_count: self.occupied() as u8,
            key: owned,
            activity_key: security_log::derive_key(
                &plaintext,
                self.selection(i),
                &self.activity_context,
            ),
            document: self.commitment(),
            presentation: plaintext.presentation(),
            credential_method: new.method(),
        })
    }
}

#[cfg(test)]
mod tests;
