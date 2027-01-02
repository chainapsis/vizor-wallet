use std::fmt;

use prost::Message as _;
use vizor_vault_protocol::pq_keys::{AccountPqKeys, ShieldedPqKeys, ACCOUNT_QR_PQ_KEYS};
use vizor_vault_protocol::{MAX_ACCOUNT_BODY_BYTES, MAX_UFVK_BYTES};
use zcash_client_backend::pq_shielded::ViewingKeys;
use zcash_keys::keys::UnifiedFullViewingKey;
use zeroize::{Zeroize, Zeroizing};

use crate::wallet::network::WalletNetwork;

const MAX_NATIVE_IDENTITY_BYTES: usize = MAX_UFVK_BYTES + 64;

/// Private signing-owner snapshot. It binds the retained derivation, with
/// no optional QR display name, receiver keys or shareable account envelope.
#[derive(prost::Message)]
#[prost(skip_debug)]
struct NativeIdentity {
    #[prost(uint32, tag = "1")]
    network: u32,
    #[prost(uint32, tag = "2")]
    account_index: u32,
    #[prost(bytes = "vec", tag = "3")]
    fingerprint: Vec<u8>,
    #[prost(string, tag = "4")]
    ufvk: String,
}

impl Drop for NativeIdentity {
    fn drop(&mut self) {
        self.fingerprint.zeroize();
        self.ufvk.zeroize();
    }
}

/// Public error categories deliberately exclude viewing keys and QR input.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Error {
    SizeLimit,
    InvalidProtobuf,
    UnsupportedMessage,
    UnsupportedRequest,
    UnsupportedNetwork,
    UnsupportedAccount,
    InvalidViewingKey,
    CommitmentMismatch,
    NonCanonical,
    InvalidQrFrame,
    FrameKind,
    FragmentLimit,
    MixedSession,
    ResourceLimit,
    ClockWentBackwards,
    Closed,
}

impl fmt::Display for Error {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnsupportedRequest => formatter.write_str("Update Vizor to read this QR."),
            _ => write!(formatter, "Vault account: {self:?}"),
        }
    }
}

impl std::error::Error for Error {}

/// A checked native hardware identity. The account QR is only an import transport;
/// neither its fingerprint label nor its serialization grants signing authority.
#[derive(Clone)]
pub struct AccountExport {
    network: WalletNetwork,
    account_index: u32,
    seed_fingerprint: [u8; 32],
    ufvk: String,
    commitment: [u8; 32],
    display_name: Option<String>,
    /// Verified against this account before either import or rescan.
    pq_keys: Option<AccountPqKeys>,
    shielded_pq_keys: Option<Box<ShieldedPqKeys>>,
}

// QR account equality follows the commitment. Key 4 is a derivation hint;
// signing and recovery compare the retained native derivation separately.
impl PartialEq for AccountExport {
    fn eq(&self, other: &Self) -> bool {
        self.network == other.network
            && self.account_index == other.account_index
            && self.ufvk == other.ufvk
            && self.commitment == other.commitment
    }
}
impl Eq for AccountExport {}

/// An account admitted by the companion's supported native hardware profile.
/// The private field prevents unchecked wire data from entering account import.
pub struct AdmittedAccountExport(AccountExport);

impl AdmittedAccountExport {
    pub fn account(&self) -> &AccountExport {
        &self.0
    }
}

impl fmt::Debug for AccountExport {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("AccountExport")
            .field("network", &self.network)
            .field("account_index", &self.account_index)
            .finish_non_exhaustive()
    }
}

impl AccountExport {
    /// The SDK accepts only the closed, canonical Protobuf account schema.
    /// Account QR serialization is never persisted.
    pub fn decode(bytes: &[u8]) -> Result<Self, Error> {
        if bytes.is_empty() || bytes.len() > MAX_ACCOUNT_BODY_BYTES {
            return Err(Error::SizeLimit);
        }
        let vizor_vault_protocol::Message::AccountExport(source) =
            vizor_vault_protocol::Message::decode_for_kind(
                vizor_vault_protocol::MessageKind::Account,
                bytes,
            )
            .map_err(protocol_error)?
        else {
            return Err(Error::UnsupportedMessage);
        };
        let network = match source.network {
            vizor_vault_protocol::NetworkId::Mainnet => WalletNetwork::Main,
            vizor_vault_protocol::NetworkId::Testnet => WalletNetwork::Test,
        };
        // The SDK decode already matched the wire commitment to this account.
        let mut account = Self::from_native(
            network,
            source.account_index,
            *source.seed_fingerprint.as_bytes(),
            &source.canonical_ufvk,
        )?;
        account.display_name = source.display_name.clone();
        if source
            .pq_keys
            .as_ref()
            .is_some_and(|keys| keys.public_keys().len() != usize::from(ACCOUNT_QR_PQ_KEYS))
        {
            return Err(Error::UnsupportedRequest);
        }
        if source.pq_keys.is_some() || source.shielded_pq_keys.is_some() {
            // Core verifies field 25 against transparent 0/0 (including the
            // commitment and fingerprint) even without the public receiver.
            let context =
                vizor_vault_core::signing_account::SigningAccountContext::from_account_export(
                    &source,
                )
                .map_err(|_| Error::CommitmentMismatch)?;
            if source.pq_keys.is_some() {
                context
                    .verified_quantum_safe_key()
                    .map_err(|_| Error::CommitmentMismatch)?
                    .ok_or(Error::CommitmentMismatch)?;
            }
            account.pq_keys = source.pq_keys.clone();
            account.shielded_pq_keys = source.shielded_pq_keys.clone();
        }
        Ok(account)
    }

    pub(crate) fn from_native(
        network: WalletNetwork,
        account_index: u32,
        seed_fingerprint: [u8; 32],
        ufvk: &str,
    ) -> Result<Self, Error> {
        if account_index != 0 {
            return Err(Error::UnsupportedAccount);
        }
        validate_account_ufvk(network, ufvk)?;
        Ok(Self {
            network,
            account_index,
            seed_fingerprint,
            ufvk: ufvk.to_owned(),
            commitment: compute_commitment(network, account_index, ufvk)?,
            display_name: None,
            pq_keys: None,
            shielded_pq_keys: None,
        })
    }

    /// The Quantum-Safe public keys the account QR carries, from key 0.
    pub(crate) fn pq_keys(&self) -> Option<&[[u8; 40]]> {
        self.pq_keys.as_ref().map(AccountPqKeys::public_keys)
    }

    pub(crate) fn has_shielded_keys(&self) -> bool {
        self.shielded_pq_keys.is_some()
    }

    /// Wallet-library profile, in the same order as ViewingKeys::to_bytes.
    pub(crate) fn shielded_viewing_keys(&self) -> Result<Option<ViewingKeys>, Error> {
        let Some(keys) = &self.shielded_pq_keys else {
            return Ok(None);
        };
        let ufvk = UnifiedFullViewingKey::decode(&self.network, &self.ufvk)
            .map_err(|_| Error::InvalidViewingKey)?;
        let legacy = ufvk.orchard().ok_or(Error::InvalidViewingKey)?.to_bytes();
        let mut profile = Zeroizing::new([0; ViewingKeys::BYTES]);
        let (fvk, rest) = profile.split_at_mut(legacy.len());
        let (secret, public) = rest.split_at_mut(keys.trapdoor_secret.len());
        fvk.copy_from_slice(&legacy);
        secret.copy_from_slice(&keys.trapdoor_secret[..]);
        public.copy_from_slice(&keys.public_key);
        ViewingKeys::from_bytes(&profile)
            .map(Some)
            .ok_or(Error::InvalidViewingKey)
    }

    pub(crate) fn display_name(&self) -> Option<&str> {
        self.display_name.as_deref()
    }

    pub fn validate_identity(&self, wallet_network: WalletNetwork) -> Result<(), Error> {
        if self.network == WalletNetwork::Regtest || self.network != wallet_network {
            return Err(Error::UnsupportedNetwork);
        }
        if self.account_index != 0 {
            return Err(Error::UnsupportedAccount);
        }
        validate_account_ufvk(self.network, &self.ufvk)
    }

    pub fn admit(self, wallet_network: WalletNetwork) -> Result<AdmittedAccountExport, Error> {
        self.validate_identity(wallet_network)?;
        Ok(AdmittedAccountExport(self))
    }

    pub fn network(&self) -> WalletNetwork {
        self.network
    }

    pub fn account_index(&self) -> u32 {
        self.account_index
    }

    pub fn seed_fingerprint(&self) -> &[u8; 32] {
        &self.seed_fingerprint
    }

    pub fn ufvk(&self) -> &str {
        &self.ufvk
    }

    pub fn commitment(&self) -> &[u8; 32] {
        &self.commitment
    }

    /// This Protobuf account message is a transient import/export transport.
    pub fn encode_zeroizing(&self) -> Result<Zeroizing<Vec<u8>>, Error> {
        vizor_vault_protocol::Message::AccountExport(self.as_protocol_export())
            .encode_zeroizing()
            .map_err(protocol_error)
    }

    pub(crate) fn as_protocol_export(&self) -> vizor_vault_protocol::AccountExport {
        let mut export = vizor_vault_protocol::AccountExport::new(
            self.protocol_network(),
            self.account_index,
            vizor_vault_protocol::SeedFingerprint::new(self.seed_fingerprint),
            self.ufvk.clone(),
        )
        .expect("checked native hardware identity")
        .with_display_name(self.display_name.clone())
        .expect("validated informational name")
        .with_pq_keys(self.pq_keys.clone());
        export.shielded_pq_keys = self.shielded_pq_keys.clone();
        export
    }

    pub(crate) fn protocol_network(&self) -> vizor_vault_protocol::NetworkId {
        match self.network {
            WalletNetwork::Main => vizor_vault_protocol::NetworkId::Mainnet,
            WalletNetwork::Test => vizor_vault_protocol::NetworkId::Testnet,
            WalletNetwork::Regtest => unreachable!("identity admits only public networks"),
        }
    }

    /// Retained transaction identity snapshot, distinct from the account QR.
    /// This local record fences public keys/derivation while original-PCZT,
    /// request/response and durable owner checks retain their own authority.
    pub(crate) fn encode_native_identity(&self) -> Zeroizing<Vec<u8>> {
        Zeroizing::new(
            NativeIdentity {
                network: u32::from(network_id(self.network).expect("public network")),
                account_index: self.account_index,
                fingerprint: self.seed_fingerprint.to_vec(),
                ufvk: self.ufvk.clone(),
            }
            .encode_to_vec(),
        )
    }

    pub(crate) fn decode_native_identity(bytes: &[u8]) -> Result<Self, Error> {
        if bytes.is_empty() || bytes.len() > MAX_NATIVE_IDENTITY_BYTES {
            return Err(Error::SizeLimit);
        }
        let snapshot = NativeIdentity::decode(bytes).map_err(|_| Error::InvalidProtobuf)?;
        // Prost accepts unknown, duplicate and out-of-order fields. Reject all
        // of them, plus overlong varints and explicitly encoded defaults.
        if Zeroizing::new(snapshot.encode_to_vec()).as_slice() != bytes {
            return Err(Error::NonCanonical);
        }
        let network = match snapshot.network {
            1 => WalletNetwork::Main,
            2 => WalletNetwork::Test,
            _ => return Err(Error::UnsupportedNetwork),
        };
        let fingerprint = snapshot
            .fingerprint
            .as_slice()
            .try_into()
            .map_err(|_| Error::InvalidProtobuf)?;
        Self::from_native(network, snapshot.account_index, fingerprint, &snapshot.ufvk)
    }

    pub(crate) fn signing_account_context(
        &self,
    ) -> Result<vizor_vault_core::signing_account::SigningAccountContext, Error> {
        vizor_vault_core::signing_account::SigningAccountContext::from_account_export(
            &self.as_protocol_export(),
        )
        .map_err(|_| Error::InvalidViewingKey)
    }

    pub(crate) fn signing_context(&self) -> Result<vizor_vault_core::AccountContext, Error> {
        vizor_vault_core::AccountContext::from_account_export(&self.as_protocol_export())
            .map_err(|_| Error::InvalidViewingKey)
    }

    pub(crate) fn effective_watch_ufvk(&self) -> Result<String, Error> {
        Ok(self.ufvk.clone())
    }
}

fn validate_account_ufvk(wallet_network: WalletNetwork, canonical_ufvk: &str) -> Result<(), Error> {
    use zcash_address::unified::{Encoding, Fvk, Revision, Ufvk, Uitem};
    use zcash_protocol::consensus::NetworkType;
    network_id(wallet_network)?;
    validate_viewing_key(wallet_network, canonical_ufvk)?;
    let decoded = UnifiedFullViewingKey::decode(&wallet_network, canonical_ufvk)
        .map_err(|_| Error::InvalidViewingKey)?;
    let sapling = decoded.sapling().ok_or(Error::InvalidViewingKey)?;
    let orchard = decoded.orchard().ok_or(Error::InvalidViewingKey)?;
    let transparent = decoded.p2pkh().ok_or(Error::InvalidViewingKey)?;
    let rebuilt = Ufvk::try_from_items(
        Revision::R0,
        vec![
            Uitem::Data(Fvk::Orchard(orchard.to_bytes())),
            Uitem::Data(Fvk::Sapling(sapling.to_bytes())),
            Uitem::Data(Fvk::P2pkh(
                transparent
                    .serialize()
                    .try_into()
                    .map_err(|_| Error::InvalidViewingKey)?,
            )),
        ],
    )
    .map_err(|_| Error::InvalidViewingKey)?
    .encode(&match wallet_network {
        WalletNetwork::Main => NetworkType::Main,
        WalletNetwork::Test => NetworkType::Test,
        WalletNetwork::Regtest => return Err(Error::UnsupportedNetwork),
    });
    if rebuilt != canonical_ufvk {
        return Err(Error::InvalidViewingKey);
    }
    Ok(())
}

pub(super) fn compute_commitment(
    network: WalletNetwork,
    account_index: u32,
    ufvk: &str,
) -> Result<[u8; 32], Error> {
    validate_viewing_key(network, ufvk)?;
    let network = match network {
        WalletNetwork::Main => vizor_vault_protocol::NetworkId::Mainnet,
        WalletNetwork::Test => vizor_vault_protocol::NetworkId::Testnet,
        WalletNetwork::Regtest => return Err(Error::UnsupportedNetwork),
    };
    vizor_vault_protocol::compute_account_commitment(network, account_index, ufvk)
        .map(|commitment| *commitment.as_bytes())
        .map_err(protocol_error)
}

/// Keep safe protocol categories distinct without exposing untrusted details.
pub(super) fn protocol_error(error: vizor_vault_protocol::Error) -> Error {
    match error {
        vizor_vault_protocol::Error::UnsupportedRequest => Error::UnsupportedRequest,
        _ => Error::InvalidViewingKey,
    }
}

fn network_id(network: WalletNetwork) -> Result<u8, Error> {
    match network {
        WalletNetwork::Main => Ok(1),
        WalletNetwork::Test => Ok(2),
        WalletNetwork::Regtest => Err(Error::UnsupportedNetwork),
    }
}

fn validate_viewing_key(network: WalletNetwork, ufvk: &str) -> Result<(), Error> {
    if ufvk.is_empty() || ufvk.len() > MAX_UFVK_BYTES || !ufvk.is_ascii() {
        return Err(Error::InvalidViewingKey);
    }
    let decoded =
        UnifiedFullViewingKey::decode(&network, ufvk).map_err(|_| Error::InvalidViewingKey)?;
    if decoded
        .encode(&network)
        .map_err(|_| Error::InvalidViewingKey)?
        != ufvk
    {
        return Err(Error::InvalidViewingKey);
    }
    Ok(())
}
