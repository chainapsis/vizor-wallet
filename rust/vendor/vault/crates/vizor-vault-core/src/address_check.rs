//! Bounded, viewing-only address checks used by the mobile address ABI.
//!
//! Numeric values follow the reviewed address-result contract. Evidence validation
//! checks consistency, not cryptographic authority; the verifier checks membership
//! using the supplied paired account and its optional prepared address. Native owner/epoch fencing remains
//! the adapter's responsibility, including draining work before context replacement.

use orchard::keys::Scope;
use std::sync::{Arc, OnceLock};
use thiserror::Error;
use transparent::{
    address::TransparentAddress,
    keys::{AccountPubKey, IncomingViewingKey, NonHardenedChildIndex},
};
use zcash_address::{
    ConversionError, TryFromAddress, ZcashAddress,
    unified::{self, Container},
};
use zcash_protocol::consensus::NetworkType;
use zeroize::Zeroizing;

use crate::{AccountContext, MAX_REVIEW_ADDRESS_BYTES, NetworkId};

pub const MAX_ADDRESS_RECOGNITION_BYTES: usize = 4096;
pub const MAX_SCANNED_ADDRESS_BYTES: usize = MAX_REVIEW_ADDRESS_BYTES;
/// Provisional, pending host measurement and Root's candidate-default review.
pub const TRANSPARENT_SEARCH_LIMIT: u32 = 256;
const CHECK_INTERVAL: u32 = 8;
pub const ORCHARD: u32 = 0x01;
pub const P2PKH: u32 = 0x02;
pub const SAPLING: u32 = 0x04;
pub const P2SH: u32 = 0x08;
pub const OTHER: u32 = 0x10;
/// Verification only. Recognition and unmatched PQ receivers retain OTHER.
pub const PQ_RECEIVE: u32 = 0x20;
const UNSUPPORTED: u32 = P2SH | OTHER;
const ALL_RECEIVERS: u32 = ORCHARD | P2PKH | SAPLING | UNSUPPORTED;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum RecognitionCategory {
    Valid = 1,
    TooLong = 2,
    Malformed = 3,
    NotAddress = 4,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum AddressNetwork {
    Mainnet = 1,
    Testnet = 2,
    Regtest = 3,
}
impl From<NetworkId> for AddressNetwork {
    fn from(value: NetworkId) -> Self {
        match value {
            NetworkId::Mainnet => Self::Mainnet,
            NetworkId::Testnet => Self::Testnet,
        }
    }
}
impl From<NetworkType> for AddressNetwork {
    fn from(value: NetworkType) -> Self {
        match value {
            NetworkType::Main => Self::Mainnet,
            NetworkType::Test => Self::Testnet,
            NetworkType::Regtest => Self::Regtest,
        }
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum AddressKind {
    Ua = 1,
    P2pkh = 2,
    P2sh = 3,
    Tex = 4,
    Sapling = 5,
    Sprout = 6,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum ComponentState {
    Absent = 0,
    OwnedReceive = 1,
    OwnedChange = 2,
    Foreign = 3,
    NotFoundInWindow = 4,
    NotChecked = 5,
}
impl ComponentState {
    fn owned(self) -> bool {
        matches!(self, Self::OwnedReceive | Self::OwnedChange)
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum AddressVerdict {
    OwnedReceive = 1,
    OwnedChange = 2,
    OwnedMixed = 3,
    Foreign = 4,
    Inconclusive = 5,
    Partial = 6,
    MixedMismatch = 7,
    Unsupported = 8,
    WrongNetwork = 9,
    UnavailableNetwork = 10,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Error)]
pub enum AddressCheckError {
    #[error("invalid address-check input")]
    InvalidInput,
    #[error("address-check input exceeds its resource bound")]
    ResourceLimit,
    #[error("address cannot be retained for verification")]
    NotAdmitted,
    #[error("paired public address context is unavailable")]
    Unavailable,
    #[error("address work was cancelled")]
    Cancelled,
    #[error("inconsistent address evidence")]
    InvalidEvidence,
}

/// Contains only bounded structural metadata, never candidate bytes or keys.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct AddressRecognition {
    pub category: RecognitionCategory,
    pub detected_network: Option<AddressNetwork>,
    pub kind: Option<AddressKind>,
    pub receiver_mask: u32,
}

/// Finite category evidence. Validating it does not independently prove ownership.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct AddressEvidence {
    pub kind: AddressKind,
    pub active_network: AddressNetwork,
    pub detected_network: AddressNetwork,
    pub receiver_mask: u32,
    pub orchard_state: ComponentState,
    pub sapling_state: ComponentState,
    pub transparent_state: ComponentState,
    pub unsupported_mask: u32,
    pub search_limit: u32,
}
impl AddressEvidence {
    /// Rejects impossible combinations before deriving the only permitted verdict.
    pub fn verdict(&self) -> Result<AddressVerdict, AddressCheckError> {
        use AddressVerdict as V;
        use ComponentState as S;
        let invalid = AddressCheckError::InvalidEvidence;
        if self.receiver_mask == PQ_RECEIVE {
            return if self.kind == AddressKind::Ua
                && self.active_network != AddressNetwork::Regtest
                && self.active_network == self.detected_network
                && self.orchard_state == S::Absent
                && self.sapling_state == S::Absent
                && self.transparent_state == S::OwnedReceive
                && self.unsupported_mask == 0
                && self.search_limit == 0
            {
                Ok(V::OwnedReceive)
            } else {
                Err(invalid)
            };
        }
        if self.active_network == AddressNetwork::Regtest
            || !valid_kind_mask(self.kind, self.receiver_mask)
            || self.unsupported_mask != self.receiver_mask & UNSUPPORTED
        {
            return Err(invalid);
        }
        let o = self.receiver_mask & ORCHARD != 0;
        let s = self.receiver_mask & SAPLING != 0;
        let t = self.receiver_mask & P2PKH != 0;
        if o == (self.orchard_state == S::Absent)
            || s == (self.sapling_state == S::Absent)
            || t == (self.transparent_state == S::Absent)
        {
            return Err(invalid);
        }
        let network_verdict = if self.detected_network == AddressNetwork::Regtest {
            Some(V::UnavailableNetwork)
        } else if self.detected_network != self.active_network {
            Some(V::WrongNetwork)
        } else {
            None
        };
        if let Some(verdict) = network_verdict {
            if self.search_limit != 0
                || (o && self.orchard_state != S::NotChecked)
                || (s && self.sapling_state != S::NotChecked)
                || (t && self.transparent_state != S::NotChecked)
            {
                return Err(invalid);
            }
            return Ok(verdict);
        }
        if (o
            && !matches!(
                self.orchard_state,
                S::OwnedReceive | S::OwnedChange | S::Foreign
            ))
            || (t
                && !matches!(
                    self.transparent_state,
                    S::OwnedReceive | S::OwnedChange | S::NotFoundInWindow
                ))
            || (s
                && !matches!(
                    self.sapling_state,
                    S::OwnedReceive | S::OwnedChange | S::Foreign
                ))
            || self.search_limit != if t { TRANSPARENT_SEARCH_LIMIT } else { 0 }
        {
            return Err(invalid);
        }
        let states = [
            self.orchard_state,
            self.sapling_state,
            self.transparent_state,
        ];
        if self.unsupported_mask == 0 && states.iter().all(|s| *s == S::Absent || s.owned()) {
            return Ok(
                if states
                    .iter()
                    .all(|s| matches!(s, S::Absent | S::OwnedReceive))
                {
                    V::OwnedReceive
                } else if states
                    .iter()
                    .all(|s| matches!(s, S::Absent | S::OwnedChange))
                {
                    V::OwnedChange
                } else {
                    V::OwnedMixed
                },
            );
        }
        if self.orchard_state == S::Foreign || self.sapling_state == S::Foreign {
            return Ok(
                if self.receiver_mask == ORCHARD || self.receiver_mask == SAPLING {
                    V::Foreign
                } else {
                    V::MixedMismatch
                },
            );
        }
        if self.unsupported_mask != 0 && states.iter().any(|s| s.owned()) {
            return Ok(V::Partial);
        }
        if !o && !s && !t {
            return Ok(V::Unsupported);
        }
        Ok(V::Inconclusive)
    }
}

fn valid_kind_mask(kind: AddressKind, mask: u32) -> bool {
    if mask == 0 || mask & !ALL_RECEIVERS != 0 {
        return false;
    }
    match kind {
        // ZIP 316 R2 permits a lone transparent receiver, never both kinds.
        AddressKind::Ua => mask & (P2PKH | P2SH) != (P2PKH | P2SH),
        AddressKind::P2pkh | AddressKind::Tex => mask == P2PKH,
        AddressKind::P2sh => mask == P2SH,
        AddressKind::Sapling => mask == SAPLING,
        AddressKind::Sprout => mask == OTHER,
    }
}

/// Counts only public derivation work, for cancellation and host measurements.
/// Adapters must not log it or expose it as a new product/result field.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct CheckProgress {
    pub branch_derivations: u32,
    pub child_derivations: u32,
}

/// Owns the original address solely for its consuming result adapter. No Debug,
/// Clone or serialization: do not accidentally log/copy private address data.
pub struct AddressVerification {
    evidence: AddressEvidence,
    verdict: AddressVerdict,
    original: Zeroizing<String>,
}
impl AddressVerification {
    pub fn evidence(&self) -> &AddressEvidence {
        &self.evidence
    }
    pub fn verdict(&self) -> AddressVerdict {
        self.verdict
    }
    pub fn original_address(&self) -> &str {
        self.original.as_str()
    }
}

struct ParsedAddress {
    network: AddressNetwork,
    kind: AddressKind,
    mask: u32,
    orchard: Option<orchard::Address>,
    sapling: Option<sapling::PaymentAddress>,
    transparent: Option<[u8; 20]>,
    pq_only: bool,
}
impl ParsedAddress {
    fn plain(network: NetworkType, kind: AddressKind, mask: u32) -> Self {
        Self {
            network: network.into(),
            kind,
            mask,
            orchard: None,
            sapling: None,
            transparent: None,
            pq_only: false,
        }
    }
}
impl TryFromAddress for ParsedAddress {
    type Error = &'static str;
    fn try_from_sprout(
        net: NetworkType,
        _data: [u8; 64],
    ) -> Result<Self, ConversionError<Self::Error>> {
        Ok(Self::plain(net, AddressKind::Sprout, OTHER))
    }
    fn try_from_sapling(
        net: NetworkType,
        data: [u8; 43],
    ) -> Result<Self, ConversionError<Self::Error>> {
        let mut parsed = Self::plain(net, AddressKind::Sapling, SAPLING);
        parsed.sapling = Some(
            sapling::PaymentAddress::from_bytes(&data)
                .ok_or(ConversionError::User("invalid receiver"))?,
        );
        Ok(parsed)
    }
    fn try_from_unified(
        net: NetworkType,
        data: unified::Address,
    ) -> Result<Self, ConversionError<Self::Error>> {
        let mut parsed = Self::plain(net, AddressKind::Ua, 0);
        parsed.pq_only = matches!(
            data.items_as_parsed(),
            [unified::Uitem::Data(unified::Receiver::PqTransparent(_))]
        );
        for item in data.items_as_parsed() {
            match item {
                unified::Uitem::Data(unified::Receiver::Orchard(bytes)) => {
                    parsed.orchard = Some(
                        Option::from(orchard::Address::from_raw_address_bytes(bytes))
                            .ok_or(ConversionError::User("invalid receiver"))?,
                    );
                    parsed.mask |= ORCHARD;
                }
                unified::Uitem::Data(unified::Receiver::P2pkh(bytes)) => {
                    parsed.transparent = Some(*bytes);
                    parsed.mask |= P2PKH;
                }
                unified::Uitem::Data(unified::Receiver::Sapling(bytes)) => {
                    parsed.sapling = Some(
                        sapling::PaymentAddress::from_bytes(bytes)
                            .ok_or(ConversionError::User("invalid receiver"))?,
                    );
                    parsed.mask |= SAPLING;
                }
                unified::Uitem::Data(unified::Receiver::P2sh(_)) => parsed.mask |= P2SH,
                unified::Uitem::Data(
                    unified::Receiver::Unknown { .. } | unified::Receiver::PqTransparent(_),
                )
                | unified::Uitem::Metadata(_) => parsed.mask |= OTHER,
            }
        }
        Ok(parsed)
    }
    fn try_from_transparent_p2pkh(
        net: NetworkType,
        data: [u8; 20],
    ) -> Result<Self, ConversionError<Self::Error>> {
        let mut parsed = Self::plain(net, AddressKind::P2pkh, P2PKH);
        parsed.transparent = Some(data);
        Ok(parsed)
    }
    fn try_from_transparent_p2sh(
        net: NetworkType,
        _data: [u8; 20],
    ) -> Result<Self, ConversionError<Self::Error>> {
        Ok(Self::plain(net, AddressKind::P2sh, P2SH))
    }
    fn try_from_tex(
        net: NetworkType,
        data: [u8; 20],
    ) -> Result<Self, ConversionError<Self::Error>> {
        let mut parsed = Self::plain(net, AddressKind::Tex, P2PKH);
        parsed.transparent = Some(data);
        Ok(parsed)
    }
}

fn parse(encoded: &str) -> Result<ParsedAddress, RecognitionCategory> {
    if encoded
        .bytes()
        .any(|b| matches!(b, b':' | b'/' | b'?' | b'#' | b'='))
    {
        return Err(RecognitionCategory::NotAddress);
    }
    if encoded.trim() != encoded || encoded.bytes().any(|b| b < 0x20 || b == 0x7f) {
        return Err(RecognitionCategory::Malformed);
    }
    match ZcashAddress::try_from_encoded(encoded) {
        Ok(address) => {
            if Zeroizing::new(address.encode()).as_str() != encoded {
                return Err(RecognitionCategory::Malformed);
            }
            address
                .convert::<ParsedAddress>()
                .map_err(|_| RecognitionCategory::Malformed)
        }
        Err(zcash_address::ParseError::InvalidEncoding | zcash_address::ParseError::Unified(_)) => {
            Err(RecognitionCategory::Malformed)
        }
        Err(zcash_address::ParseError::NotZcash) => {
            const HRPS: [&str; 9] = [
                "u1",
                "utest1",
                "uregtest1",
                "zs1",
                "ztestsapling1",
                "zregtestsapling1",
                "tex1",
                "textest1",
                "texregtest1",
            ];
            let bech = HRPS.iter().any(|prefix| {
                encoded
                    .get(..prefix.len())
                    .is_some_and(|s| s.eq_ignore_ascii_case(prefix))
            });
            let base58 = (26..=128).contains(&encoded.len())
                && ["t1", "t3", "tm", "t2", "zc", "zt"]
                    .iter()
                    .any(|p| encoded.starts_with(p));
            Err(if bech || base58 {
                RecognitionCategory::Malformed
            } else {
                RecognitionCategory::NotAddress
            })
        }
    }
}

pub fn recognize_address(encoded: &str) -> Result<AddressRecognition, AddressCheckError> {
    if encoded.len() > MAX_ADDRESS_RECOGNITION_BYTES {
        return Err(AddressCheckError::ResourceLimit);
    }
    if encoded.is_empty() || !encoded.is_ascii() {
        return Err(AddressCheckError::InvalidInput);
    }
    Ok(match parse(encoded) {
        Ok(parsed) => AddressRecognition {
            category: if encoded.len() > MAX_SCANNED_ADDRESS_BYTES {
                RecognitionCategory::TooLong
            } else {
                RecognitionCategory::Valid
            },
            detected_network: Some(parsed.network),
            kind: Some(parsed.kind),
            receiver_mask: parsed.mask,
        },
        Err(category) => AddressRecognition {
            category,
            detected_network: None,
            kind: None,
            receiver_mask: 0,
        },
    })
}

fn checkpoint(
    current: &mut impl FnMut(CheckProgress) -> bool,
    progress: CheckProgress,
) -> Result<(), AddressCheckError> {
    if current(progress) {
        Ok(())
    } else {
        Err(AddressCheckError::Cancelled)
    }
}

// One fixed window per immutable account and scope. Prepare only public
// points, in index order and only when visited. No scanned address, HASH160,
// hit, verdict or cancellation state survives a call in this structure.
type Slot = OnceLock<Zeroizing<[u8; 33]>>;
const WINDOW: usize = TRANSPARENT_SEARCH_LIMIT as usize;

#[derive(Clone, Default)]
pub(super) struct PublicChildren(OnceLock<Arc<[Slot; WINDOW]>>);

fn search_branch<K: IncomingViewingKey>(
    derive: impl Fn() -> Result<K, AddressCheckError>,
    children: &PublicChildren,
    target: [u8; 20],
    progress: &mut CheckProgress,
    current: &mut impl FnMut(CheckProgress) -> bool,
) -> Result<bool, AddressCheckError> {
    let window = children
        .0
        .get_or_init(|| Arc::new(std::array::from_fn(|_| OnceLock::new())));
    // The branch is visited once even when all its public points are already
    // prepared. Only a new point needs the branch IVK. Keep it call-local.
    progress.branch_derivations += 1;
    let mut branch = None;
    for (index, slot) in window.iter().enumerate() {
        let point = if let Some(bytes) = slot.get() {
            secp256k1::PublicKey::from_slice(bytes.as_slice())
                .map_err(|_| AddressCheckError::Unavailable)?
        } else {
            let key = match &branch {
                Some(key) => key,
                None => branch.insert(derive()?),
            };
            let child = NonHardenedChildIndex::from_index(index as u32)
                .ok_or(AddressCheckError::Unavailable)?;
            let point = key
                .derive_pubkey(child)
                .map_err(|_| AddressCheckError::Unavailable)?;
            slot.get_or_init(|| Zeroizing::new(point.serialize()));
            point
        };
        let address = TransparentAddress::from_pubkey(&point);
        progress.child_derivations += 1;
        if progress.child_derivations.is_multiple_of(CHECK_INTERVAL) {
            checkpoint(current, *progress)?;
        }
        if address == TransparentAddress::PublicKeyHash(target) {
            return Ok(true);
        }
    }
    Ok(false)
}

fn sapling_scope(
    key: &sapling::zip32::DiversifiableFullViewingKey,
    address: &sapling::PaymentAddress,
) -> Option<zip32::Scope> {
    // Compare the complete reconstructed receiver for each scope. The pinned
    // dependency remains unmodified, and a diversifier-only lookup is not
    // sufficient evidence that the incoming address belongs to either scope.
    let diversifier = *address.diversifier();
    if key.diversified_address(diversifier).as_ref() == Some(address) {
        Some(zip32::Scope::External)
    } else if key.diversified_change_address(diversifier).as_ref() == Some(address) {
        Some(zip32::Scope::Internal)
    } else {
        None
    }
}

/// The caller supplies the selected semantic account authority; this function
/// never selects another context or exports a UFVK. Required transparent material
/// prevents an Orchard-only fallback, while the adapter owns pairing/session identity.
/// Uses only public viewing data. The callback checks cancellation/current
/// ownership; it is not an authorization prompt. Callers retain their native final
/// publication fence and must drain this synchronous call before replacing inputs.
pub fn verify_address(
    account: &AccountContext,
    encoded: &str,
    current: impl FnMut(CheckProgress) -> bool,
) -> Result<AddressVerification, AddressCheckError> {
    verify_address_with_prepared_pq(account, encoded, None, current)
}

/// The optional key-0 address must come from the same selected viewing
/// identity as the account. It is never supplied by the QR or derived here.
pub fn verify_address_with_prepared_pq(
    account: &AccountContext,
    encoded: &str,
    prepared_pq: Option<&str>,
    mut current: impl FnMut(CheckProgress) -> bool,
) -> Result<AddressVerification, AddressCheckError> {
    let mut progress = CheckProgress {
        branch_derivations: 0,
        child_derivations: 0,
    };
    checkpoint(&mut current, progress)?;
    if encoded.len() > MAX_SCANNED_ADDRESS_BYTES {
        return Err(AddressCheckError::ResourceLimit);
    }
    if encoded.is_empty() || !encoded.is_ascii() {
        return Err(AddressCheckError::InvalidInput);
    }
    let parsed = parse(encoded).map_err(|_| AddressCheckError::NotAdmitted)?;
    // The paired account is mandatory even when a receiver needs no T search.
    let public_key = &account.transparent_account_pubkey;
    let mut evidence = AddressEvidence {
        kind: parsed.kind,
        active_network: account.network.into(),
        detected_network: parsed.network,
        receiver_mask: parsed.mask,
        orchard_state: if parsed.mask & ORCHARD != 0 {
            ComponentState::NotChecked
        } else {
            ComponentState::Absent
        },
        sapling_state: if parsed.mask & SAPLING != 0 {
            ComponentState::NotChecked
        } else {
            ComponentState::Absent
        },
        transparent_state: if parsed.mask & P2PKH != 0 {
            ComponentState::NotChecked
        } else {
            ComponentState::Absent
        },
        unsupported_mask: parsed.mask & UNSUPPORTED,
        search_limit: 0,
    };
    if evidence.active_network == evidence.detected_network {
        if parsed.pq_only && prepared_pq == Some(encoded) {
            evidence.receiver_mask = PQ_RECEIVE;
            evidence.unsupported_mask = 0;
            evidence.transparent_state = ComponentState::OwnedReceive;
        }
        if let Some(receiver) = parsed.orchard {
            evidence.orchard_state = if account
                .orchard_fvk
                .to_ivk(Scope::External)
                .diversifier_index(&receiver)
                .is_some()
            {
                ComponentState::OwnedReceive
            } else if account
                .orchard_fvk
                .to_ivk(Scope::Internal)
                .diversifier_index(&receiver)
                .is_some()
            {
                ComponentState::OwnedChange
            } else {
                ComponentState::Foreign
            };
        }
        if let Some(receiver) = parsed.sapling {
            evidence.sapling_state = match sapling_scope(account.sapling_dfvk(), &receiver) {
                Some(zip32::Scope::External) => ComponentState::OwnedReceive,
                Some(zip32::Scope::Internal) => ComponentState::OwnedChange,
                None => ComponentState::Foreign,
            };
        }
        if let Some(target) = parsed.transparent {
            let key = AccountPubKey::deserialize(public_key)
                .map_err(|_| AddressCheckError::Unavailable)?;
            evidence.transparent_state = if search_branch(
                || {
                    key.derive_external_ivk()
                        .map_err(|_| AddressCheckError::Unavailable)
                },
                &account.transparent_children[0],
                target,
                &mut progress,
                &mut current,
            )? {
                ComponentState::OwnedReceive
            } else {
                if search_branch(
                    || {
                        key.derive_internal_ivk()
                            .map_err(|_| AddressCheckError::Unavailable)
                    },
                    &account.transparent_children[1],
                    target,
                    &mut progress,
                    &mut current,
                )? {
                    ComponentState::OwnedChange
                } else {
                    ComponentState::NotFoundInWindow
                }
            };
            evidence.search_limit = TRANSPARENT_SEARCH_LIMIT;
        }
    }
    checkpoint(&mut current, progress)?;
    let verdict = evidence.verdict()?;
    let mut original = Zeroizing::new(String::new());
    original
        .try_reserve_exact(encoded.len())
        .map_err(|_| AddressCheckError::ResourceLimit)?;
    original.push_str(encoded);
    Ok(AddressVerification {
        evidence,
        verdict,
        original,
    })
}

#[cfg(test)]
#[path = "address_check_tests.rs"]
mod tests;
