//! Native-only recovery material for the account-zero custody profile.
//!
//! Payloads are plaintext until a platform adapter protects them. They must
//! never be serialized through Dart, logged, or stored without authentication.

use std::collections::{BTreeMap, BTreeSet};

use bip39::{Language, Mnemonic};
use sha2::{Digest as _, Sha256};
use vizor_vault_protocol::{AccountExport, SeedFingerprint, VaultAccountIndex};
use zcash_address::unified::{Encoding, Fvk, Revision, Ufvk, Uitem};
use zcash_protocol::consensus::Parameters as _;
use zeroize::{Zeroize, Zeroizing};

#[cfg(test)]
use crate::zeroize_probe::QuizRandomBytes;
#[cfg(not(test))]
type QuizRandomBytes = [u8; 2];

use crate::spend::SaplingKeyScope;
use crate::{
    FullViewingKey, native_operation::CompletedSigningRound,
    native_operation::NativeSigningRoundOperation, native_operation::PreparedSigningRound,
    native_operation::SigningRoundFinishError, transparent_inputs::TransparentChildId,
};
use vizor_vault_core::{
    NetworkId,
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError},
    transparent_inputs::TransparentAccountContext,
};

mod backup_quiz;
pub mod pq_transparent;
use backup_quiz::BackupQuiz;
pub use backup_quiz::{BACKUP_QUIZ_OPTIONS, BackupQuizOutcome, BackupQuizSnapshot};

pub const WORD_COUNT: usize = 24;
pub const MAX_CONFIRMATION_ATTEMPTS: u8 = 3;
pub const PAYLOAD_BYTES: usize = 80;
const MAGIC: &[u8; 8] = b"VZOFFV1\0";
const VERSION: u16 = 1;
const CONFIRMED: u8 = 1;

#[derive(Debug, PartialEq, Eq)]
pub enum VaultError {
    EntropyUnavailable,
    InvalidWords,
    InvalidConfirmation,
    InvalidDraftProvenance,
    ArithmeticOverflow,
    InvalidPassphraseEncoding,
    PassphraseLimit,
    InvalidPayload,
    DerivationFailed,
    SigningFailed,
    /// A protected record declares a domain outside the required custody domain.
    /// It is never retagged or adopted into another network.
    NetworkMismatch,
}

#[derive(Debug, PartialEq, Eq)]
pub enum VaultSigningRoundFinishError {
    Material(VaultError),
    Round(SigningRoundFinishError),
}

/// Owns a phrase only while a native backup-confirmation screen is active.
pub struct VaultDraft {
    material: VaultMaterial,
    origin: VaultDraftOrigin,
    quiz: BackupQuiz,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum VaultDraftOrigin {
    Created,
    Restored,
}

/// No Debug, Clone, serialization, or seed accessor is provided.
/// Entropy has a stable zeroizing allocation: moving draft/material owners,
/// including out of a process-lived Option, never copies it into those slots.
pub struct VaultMaterial {
    account_index: VaultAccountIndex,
    entropy: Box<Zeroizing<[u8; 32]>>,
    network: NetworkId,
}

/// Authenticated custody in the single canonical record domain. The record's
/// Mainnet commitment validates storage; transaction network selection is a
/// separate explicit derivation step and never changes protected bytes.
pub struct VerifiedVaultCustody {
    entropy: Box<Zeroizing<[u8; 32]>>,
}

impl VerifiedVaultCustody {
    pub fn from_protected_payload(payload: &[u8]) -> Result<Self, VaultError> {
        if payload.len() != PAYLOAD_BYTES
            || &payload[..8] != MAGIC
            || payload[8..10] != VERSION.to_be_bytes()
            || payload[11..15] != VaultAccountIndex::SELECTED.value().to_be_bytes()
            || payload[15] != CONFIRMED
        {
            return Err(VaultError::InvalidPayload);
        }
        // Reject other domains before the decoder can derive any key from its
        // encoded network field. Only the fixed Mainnet record reaches it.
        if payload[10] != NetworkId::Mainnet as u8 {
            return Err(VaultError::InvalidPayload);
        }
        let material =
            VaultMaterial::from_protected_payload_for_network(payload, NetworkId::Mainnet)?;
        Ok(Self {
            entropy: material.entropy,
        })
    }

    /// Consumes verified entropy into short-lived network derivation material.
    /// The caller selects a native policy network, never an untrusted request.
    pub fn derive_network_material(self, network: NetworkId) -> VaultMaterial {
        VaultMaterial::from_entropy(self.entropy, network)
    }
}

/// Process-lived public identity derived coherently from one authenticated
/// vault record. It contains viewing data only, has no serialization traits,
/// and reconstructs public account data only for an explicit native disclosure.
pub struct VaultProcessViewingIdentity {
    signing_account: SigningAccountContext,
    binding: VaultViewingIdentityBinding,
    prepared_pq_address: Option<Zeroizing<String>>,
}

/// Secret material for exactly one freshly authorized signing finish.
///
/// The owned encodings are zeroized on drop. Reconstructed dependency key
/// values, compiler copies, and register copies do not acquire that guarantee.
/// This type is deliberately crate-private, non-Clone, non-Debug, and has no
/// serialization or raw-seed accessor.
pub(crate) struct FreshVaultSigningContext {
    identity: VaultProcessViewingIdentity,
    seed: Option<Box<Zeroizing<[u8; 64]>>>,
    orchard_sk: Option<Box<Zeroizing<[u8; 32]>>>,
}

/// Operation-local prepared keys. The authorizing key is borrowed by scoped
/// signing workers from one erasing allocation.
pub(crate) struct PreparedOperationSigningKeys {
    ask: Box<crate::inline_key_slot::InlineKeySlot<orchard::keys::SpendAuthorizingKey>>,
    transparent_children: BTreeMap<TransparentChildId, Box<Zeroizing<[u8; 32]>>>,
    sapling: BTreeMap<SaplingKeyScope, Box<Zeroizing<[u8; 96]>>>,
}

#[cfg(test)]
thread_local! {
    static TEMPORARY_UFVK_CLEANUP: std::cell::Cell<(usize, usize)> = const {
        std::cell::Cell::new((0, 0))
    };
}

#[cfg(test)]
fn reset_temporary_ufvk_cleanup() {
    TEMPORARY_UFVK_CLEANUP.with(|cleanup| cleanup.set((0, 0)));
}

#[cfg(test)]
fn record_temporary_ufvk_cleanup(cleared: bool) {
    TEMPORARY_UFVK_CLEANUP.with(|cleanup| {
        let (drops, bad) = cleanup.get();
        cleanup.set((drops + 1, bad + usize::from(!cleared)));
    });
}

#[cfg(test)]
fn temporary_ufvk_cleanup() -> (usize, usize) {
    TEMPORARY_UFVK_CLEANUP.with(std::cell::Cell::get)
}

#[cfg(any(test, feature = "test-authorization"))]
thread_local! {
    static SEED_DERIVATIONS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

/// Synthetic fixtures only: BIP39 seed (PBKDF2) derivations on this thread.
#[cfg(any(test, feature = "test-authorization"))]
pub fn seed_derivations_on_this_thread() -> usize {
    SEED_DERIVATIONS.with(std::cell::Cell::get)
}

/// Owns an account export whose canonical UFVK is needed only during one
/// derivation or commitment check.
struct TemporaryAccountExport(Option<AccountExport>);

impl TemporaryAccountExport {
    fn new(export: AccountExport) -> Self {
        Self(Some(export))
    }

    fn export(&self) -> &AccountExport {
        self.0
            .as_ref()
            .expect("temporary account export is present")
    }
}

impl Drop for TemporaryAccountExport {
    fn drop(&mut self) {
        let Some(export) = self.0.as_mut() else {
            return;
        };
        export.canonical_ufvk.zeroize();
        #[cfg(test)]
        record_temporary_ufvk_cleanup(export.canonical_ufvk.is_empty());
    }
}

impl FreshVaultSigningContext {
    #[cfg(test)]
    pub(crate) fn from_material(
        material: VaultMaterial,
        passphrase: Option<&crate::passphrase::NativePassphrase>,
    ) -> Result<Self, VaultError> {
        Self::derive(material, passphrase, None)
    }

    fn derive(
        material: VaultMaterial,
        passphrase: Option<&crate::passphrase::NativePassphrase>,
        authorized: Option<&VaultProcessViewingIdentity>,
    ) -> Result<Self, VaultError> {
        let seed = match passphrase {
            Some(passphrase) => material.seed_with_passphrase(passphrase)?,
            None => material.seed()?,
        };
        let orchard =
            crate::derive_spending_key(material.network, material.account_index, seed.as_slice())
                .map_err(|_| VaultError::DerivationFailed)?;
        let transparent = transparent::keys::AccountPrivKey::from_seed(
            &crate::network_params(material.network),
            seed.as_slice(),
            vizor_vault_core::zip32_account(material.account_index),
        )
        .map(crate::inline_key_slot::InlineKeySlot::new)
        .map_err(|_| VaultError::DerivationFailed)?;
        let export = TemporaryAccountExport::new(material.account_export_from_keys(
            seed.as_slice(),
            orchard.as_ref(),
            transparent.as_ref(),
        )?);
        // A process account is immutable and was decoded and canonicalized at
        // construction. Reuse its public tables only on exact UFVK, network,
        // index, commitment AND seed fingerprint equality. Rebuild the binding
        // from the fresh export and compare it independently with both snapshots.
        let identity = match authorized {
            Some(view)
                if export
                    .export()
                    .same_account_and_fingerprint(view.signing_account.account_export()) =>
            {
                VaultMaterial::bind_identity(export, view.signing_account.clone())
            }
            _ => VaultMaterial::identity_from_export(export)?,
        };
        if orchard::keys::FullViewingKey::from(orchard.as_ref()).to_bytes()
            != identity.binding.orchard_fvk
        {
            return Err(VaultError::DerivationFailed);
        }
        let orchard_sk = Box::new(Zeroizing::new(*orchard.as_ref().to_bytes()));
        // The dependency key is Copy without a zeroizing Drop; its slot erases
        // the derived copy on return and the owned encoding above is retained.
        drop(material);
        Ok(Self {
            identity,
            seed: Some(seed),
            orchard_sk: Some(orchard_sk),
        })
    }

    pub(crate) fn identity(&self) -> &VaultProcessViewingIdentity {
        &self.identity
    }

    pub(crate) fn verify_account(&self, account: &crate::AccountContext) -> bool {
        self.identity.binding.matches_account(account)
    }

    pub(crate) fn verify_transparent_context(&self, context: &TransparentAccountContext) -> bool {
        let binding = &self.identity.binding;
        context.network() == binding.network
            && context.account_index() == binding.account_index
            && context.account_commitment() == binding.account_commitment
            && context.seed_fingerprint() == binding.seed_fingerprint
            && context.serialized_account_pubkey() == binding.transparent_account_pubkey
    }

    pub(crate) fn verify_signing_account(&self, context: &SigningAccountContext) -> bool {
        let base = context.account_export();
        self.verify_account(context.account_context())
            && self.verify_transparent_context(context.transparent_context())
            && base.network == self.identity.binding.network
            && base.account_index == self.identity.binding.account_index.value()
            && base.account_commitment == self.identity.binding.account_commitment
            && *base.seed_fingerprint.as_bytes() == self.identity.binding.seed_fingerprint
    }

    /// Derives each claimed own Quantum-Safe key from the seed and refuses any claim
    /// it does not own. Runs before signing keys are prepared, while the seed exists.
    pub(crate) fn prove_pq_own_keys<'a>(
        &'a self,
        claims: &'a [vizor_vault_core::bonsai::PqOwnKeyClaim],
    ) -> Result<vizor_vault_core::bonsai::ProvenPqOwnKeys<'a>, vizor_vault_core::bonsai::PqError>
    {
        let seed = self
            .seed
            .as_ref()
            .ok_or(vizor_vault_core::bonsai::PqError::Signing)?;
        vizor_vault_core::bonsai::ProvenPqOwnKeys::prove(
            seed.as_slice(),
            self.identity.pq_account()?,
            claims,
        )
    }

    pub(crate) fn prepare_signing_keys(
        &mut self,
        children: BTreeSet<TransparentChildId>,
        scopes: BTreeSet<SaplingKeyScope>,
    ) -> Result<PreparedOperationSigningKeys, VaultError> {
        let seed = self.seed.as_ref().ok_or(VaultError::SigningFailed)?;
        let transparent_children = if children.is_empty() {
            BTreeMap::new()
        } else {
            let account = transparent::keys::AccountPrivKey::from_seed(
                &crate::network_params(self.identity.binding.network),
                seed.as_slice(),
                vizor_vault_core::zip32_account(self.identity.binding.account_index),
            )
            .map(crate::inline_key_slot::InlineKeySlot::new)
            .map_err(|_| VaultError::DerivationFailed)?;
            let account_pubkey: [u8; 65] = account
                .as_ref()
                .to_account_pubkey()
                .serialize()
                .try_into()
                .map_err(|_| VaultError::DerivationFailed)?;
            if account_pubkey != self.identity.binding.transparent_account_pubkey {
                return Err(VaultError::DerivationFailed);
            }
            let mut transparent_children = BTreeMap::new();
            for child in children {
                let index = transparent::keys::NonHardenedChildIndex::from_index(child.child_index)
                    .ok_or(VaultError::DerivationFailed)?;
                let mut key = account
                    .as_ref()
                    .derive_secret_key(crate::transparent_inputs::key_scope(child.scope), index)
                    .map_err(|_| VaultError::DerivationFailed)?;
                let matches =
                    secp256k1::PublicKey::from_secret_key(&key).serialize() == child.pubkey;
                let bytes = Box::new(Zeroizing::new(key.to_secret_bytes()));
                // SecretKey is Copy without Drop, so erase this copy explicitly.
                key.non_secure_erase();
                if !matches {
                    return Err(VaultError::DerivationFailed);
                }
                transparent_children.insert(child, bytes);
            }
            transparent_children
        };
        let mut sapling = BTreeMap::new();
        if !scopes.is_empty() {
            let external = crate::inline_key_slot::InlineKeySlot::new(
                zcash_keys::keys::sapling::spending_key(
                    seed.as_slice(),
                    crate::coin_type(self.identity.binding.network),
                    vizor_vault_core::zip32_account(self.identity.binding.account_index),
                ),
            );
            if external
                .as_ref()
                .to_diversifiable_full_viewing_key()
                .to_bytes()
                != self.identity.binding.sapling_dfvk
            {
                return Err(VaultError::DerivationFailed);
            }
            for scope in scopes {
                let encoded = match scope {
                    SaplingKeyScope::External => {
                        Box::new(Zeroizing::new(external.as_ref().expsk.to_bytes()))
                    }
                    SaplingKeyScope::Internal => {
                        let internal = crate::inline_key_slot::InlineKeySlot::new(
                            external.as_ref().derive_internal(),
                        );
                        Box::new(Zeroizing::new(internal.as_ref().expsk.to_bytes()))
                    }
                };
                sapling.insert(scope, encoded);
            }
        }
        let orchard_sk = self.orchard_sk.take().ok_or(VaultError::SigningFailed)?;
        self.seed = None;
        let sk = Option::<orchard::keys::SpendingKey>::from(
            orchard::keys::SpendingKey::from_bytes(**orchard_sk),
        )
        .map(crate::inline_key_slot::InlineKeySlot::new)
        .ok_or(VaultError::DerivationFailed)?;
        let ask = Box::new(crate::inline_key_slot::InlineKeySlot::new(
            orchard::keys::SpendAuthorizingKey::from(sk.as_ref()),
        ));
        Ok(PreparedOperationSigningKeys {
            ask,
            transparent_children,
            sapling,
        })
    }
}

impl PreparedOperationSigningKeys {
    pub(crate) fn into_sapling_proof_keys(
        self,
        account: &crate::AccountContext,
    ) -> Result<Vec<vizor_vault_protocol::ScopedSaplingProofKey>, VaultError> {
        let mut keys = Vec::with_capacity(self.sapling.len());
        for (scope, encoded) in &self.sapling {
            let fvk = match scope {
                SaplingKeyScope::External => account.sapling_dfvk().fvk().clone(),
                SaplingKeyScope::Internal => account.sapling_dfvk().to_internal_fvk(),
            };
            keys.push(
                vizor_vault_protocol::ScopedSaplingProofKey::from_parts(
                    scope.wire_scope(),
                    &fvk.vk.ak.to_bytes(),
                    &encoded[32..64],
                )
                .map_err(|_| VaultError::DerivationFailed)?,
            );
        }
        // All members have already signed with these verified scoped keys.
        // Each response entry receives one deliberate bounded copy in a fixed
        // allocation. No scalar-bearing buffer grows; old 96-byte owners drop here.
        Ok(keys)
    }
    pub(crate) fn sapling_expanded_key(
        &self,
        scope: SaplingKeyScope,
    ) -> Result<crate::inline_key_slot::InlineKeySlot<sapling::keys::ExpandedSpendingKey>, VaultError>
    {
        let bytes = self
            .sapling
            .get(&scope)
            .ok_or(VaultError::DerivationFailed)?;
        sapling::keys::ExpandedSpendingKey::from_bytes(bytes.as_slice())
            .map(crate::inline_key_slot::InlineKeySlot::new)
            .map_err(|_| VaultError::DerivationFailed)
    }
    pub(crate) fn authorizing_key(&self) -> &orchard::keys::SpendAuthorizingKey {
        self.ask.as_ref().as_ref()
    }

    pub(crate) fn transparent_secret_key(
        &self,
        child: &TransparentChildId,
    ) -> Result<secp256k1::SecretKey, VaultError> {
        let bytes = self
            .transparent_children
            .get(child)
            .ok_or(VaultError::DerivationFailed)?;
        secp256k1::SecretKey::from_secret_bytes(**bytes.as_ref())
            .map_err(|_| VaultError::DerivationFailed)
    }
}

/// Viewing data is private even though this binding cannot authorize spending.
/// Prepared rounds own a snapshot independently of the process identity.
#[derive(Clone, PartialEq, Eq)]
pub(crate) struct VaultViewingIdentityBinding {
    network: NetworkId,
    account_index: VaultAccountIndex,
    account_commitment: vizor_vault_protocol::AccountCommitment,
    orchard_fvk: [u8; 96],
    sapling_dfvk: [u8; 128],
    seed_fingerprint: [u8; 32],
    transparent_account_pubkey: [u8; 65],
}

impl std::fmt::Debug for VaultViewingIdentityBinding {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("VaultViewingIdentityBinding")
            .finish_non_exhaustive()
    }
}

impl Drop for VaultViewingIdentityBinding {
    fn drop(&mut self) {
        self.account_commitment.0.zeroize();
        self.orchard_fvk.zeroize();
        self.sapling_dfvk.zeroize();
        self.seed_fingerprint.zeroize();
        self.transparent_account_pubkey.zeroize();

        #[cfg(test)]
        tests::observe_binding_drop(self);
    }
}

impl VaultViewingIdentityBinding {
    fn matches_account(&self, account: &crate::AccountContext) -> bool {
        account.network() == self.network
            && account.account_index() == self.account_index
            && account.orchard_fvk_bytes() == self.orchard_fvk
            && account.sapling_dfvk().to_bytes() == self.sapling_dfvk
            && account.account_commitment() == self.account_commitment
            && account.transparent_account_pubkey() == self.transparent_account_pubkey
    }
}

impl VaultProcessViewingIdentity {
    /// The public key-0 address prepared with this viewing identity. No seed or
    /// account public-key array is retained. Signing identities stay unprepared.
    pub fn prepared_pq_receive_address(&self) -> Option<&str> {
        self.prepared_pq_address.as_deref().map(String::as_str)
    }

    pub fn signing_account(&self) -> &SigningAccountContext {
        &self.signing_account
    }

    /// Reconstructs an explicitly requested disclosure from viewing data only.
    /// No seed or passphrase is retained or re-derived for account connection.
    fn viewing_export(&self) -> Result<AccountExport, VaultError> {
        let binding = &self.binding;
        let canonical = Ufvk::try_from_items(
            Revision::R0,
            vec![
                Uitem::Data(Fvk::Orchard(binding.orchard_fvk)),
                Uitem::Data(Fvk::Sapling(binding.sapling_dfvk)),
                Uitem::Data(Fvk::P2pkh(binding.transparent_account_pubkey)),
            ],
        )
        .map_err(|_| VaultError::DerivationFailed)?
        .encode(&crate::network_params(binding.network).network_type());
        let mut export = AccountExport::new(
            binding.network,
            binding.account_index.value(),
            SeedFingerprint::new(binding.seed_fingerprint),
            canonical,
        )
        .map_err(|_| VaultError::DerivationFailed)?;
        let bound = binding.account_commitment;
        let context = self.signing_account.account_context();
        if export.account_commitment != bound
            || binding.account_index != context.account_index()
            || bound != context.account_commitment()
            || export.network != context.network()
        {
            export.canonical_ufvk.zeroize();
            return Err(VaultError::DerivationFailed);
        }
        Ok(export)
    }

    pub fn account_export(&self) -> Result<AccountExport, VaultError> {
        self.viewing_export()
    }

    /// Compares every public identity component needed by supported profiles.
    pub fn matches(&self, other: &Self) -> bool {
        self.binding == other.binding
    }

    pub(crate) fn binding(&self) -> &VaultViewingIdentityBinding {
        &self.binding
    }

    /// Prepares one independent review from the selected process identity.
    /// This grants no signing or publication authority.
    pub fn prepare_signing_request(
        &self,
        policy: vizor_vault_core::spend::SpendPolicy,
        request: vizor_vault_protocol::signing_round::SigningRoundRequest,
        limits: SigningRoundLimits,
    ) -> Result<PreparedSigningRound, SigningRoundPrepareError> {
        crate::native_operation::prepare_signing_request(self, policy, request, limits)
    }
}

#[cfg(test)]
pub(crate) fn process_viewing_identity_from_raw_seed_for_test(
    network: NetworkId,
    seed: &[u8],
) -> Result<VaultProcessViewingIdentity, VaultError> {
    VaultMaterial::from_entropy(Box::new(Zeroizing::new([0; 32])), network)
        .process_viewing_identity_from_seed(seed)
}

impl VaultDraft {
    /// Creates new custody. Setup always uses the canonical Mainnet record;
    /// Testnet material comes only from `VerifiedVaultCustody::derive_network_material`.
    pub fn generate() -> Result<Self, VaultError> {
        Self::generate_in(NetworkId::Mainnet)
    }

    /// Synthetic fixtures only: product setup cannot choose another network.
    #[cfg(any(test, feature = "test-authorization"))]
    pub fn generate_for_network(network: NetworkId) -> Result<Self, VaultError> {
        Self::generate_in(network)
    }

    fn generate_in(network: NetworkId) -> Result<Self, VaultError> {
        let mut entropy = Box::new(Zeroizing::new([0; 32]));
        getrandom::fill(entropy.as_mut().as_mut()).map_err(|_| VaultError::EntropyUnavailable)?;
        Self::new(
            VaultMaterial::from_entropy(entropy, network),
            VaultDraftOrigin::Created,
        )
    }

    /// Restores custody into the canonical Mainnet record. Word indices avoid
    /// building an immutable full-phrase string in an IME.
    pub fn restore(words: &[u16]) -> Result<Self, VaultError> {
        Self::restore_in(words, NetworkId::Mainnet)
    }

    /// Synthetic fixtures only: product restoration cannot choose another network.
    #[cfg(any(test, feature = "test-authorization"))]
    pub fn restore_for_network(words: &[u16], network: NetworkId) -> Result<Self, VaultError> {
        Self::restore_in(words, network)
    }

    fn restore_in(words: &[u16], network: NetworkId) -> Result<Self, VaultError> {
        if words.len() != WORD_COUNT || words.iter().any(|word| *word >= 2048) {
            return Err(VaultError::InvalidWords);
        }
        // Decode the first 256 bits; the final 8 bits are the BIP39 checksum.
        let mut entropy = Box::new(Zeroizing::new([0; 32]));
        for (index, word) in words.iter().enumerate() {
            for bit in 0..11 {
                let offset = index * 11 + bit;
                if offset < 256 {
                    entropy[offset / 8] |= (((word >> (10 - bit)) & 1) as u8) << (7 - offset % 8);
                }
            }
        }
        let checksum = Zeroizing::new(<[u8; 32]>::from(Sha256::digest(entropy.as_slice())));
        if (words[23] & 0xff) as u8 != checksum[0] {
            return Err(VaultError::InvalidWords);
        }
        Self::new(
            VaultMaterial::from_entropy(entropy, network),
            VaultDraftOrigin::Restored,
        )
    }

    #[cfg(test)]
    pub(crate) fn from_entropy_for_network(
        mut entropy: Zeroizing<[u8; 32]>,
        network: NetworkId,
    ) -> Result<Self, VaultError> {
        let owned = Box::new(Zeroizing::new(*entropy));
        // Erase the consumed argument in place before constructing the owner.
        // All subsequent draft/material transfers move only this allocation.
        entropy.zeroize();
        Self::new(
            VaultMaterial::from_entropy(owned, network),
            VaultDraftOrigin::Created,
        )
    }

    fn new(material: VaultMaterial, origin: VaultDraftOrigin) -> Result<Self, VaultError> {
        Ok(Self {
            material,
            origin,
            quiz: BackupQuiz::default(),
        })
    }

    pub fn word_indices(&self) -> Result<Zeroizing<[u16; WORD_COUNT]>, VaultError> {
        self.material.word_indices()
    }

    pub fn begin_backup_quiz(&mut self) -> Result<BackupQuizSnapshot, VaultError> {
        self.validate_quiz_origin()?;
        let words = self.material.word_indices()?;
        self.quiz.begin(&words, Self::quiz_random_sample)
    }

    pub fn return_to_backup_words(&mut self) -> Result<(), VaultError> {
        self.validate_quiz_origin()?;
        self.quiz.return_to_words()
    }

    pub fn choose_backup_word(
        &mut self,
        generation: u64,
        position: u8,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        self.validate_quiz_origin()?;
        let words = self.material.word_indices()?;
        self.quiz
            .choose(&words, generation, position, Self::quiz_random_sample)
    }

    /// Synthetic memory observers only: address and length of the live boxed
    /// backup distractor bank. The draft must stay alive while the region is read.
    #[cfg(any(test, feature = "test-authorization"))]
    pub fn backup_quiz_bank_region_for_test(&self) -> (*const u8, usize) {
        self.quiz.bank_region_for_test()
    }

    pub fn backup_quiz_verified(&self) -> bool {
        self.origin == VaultDraftOrigin::Created && self.quiz.verified()
    }

    pub fn resume_backup_quiz(
        &mut self,
        generation: u64,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        self.validate_quiz_origin()?;
        let words = self.material.word_indices()?;
        self.quiz
            .resume(&words, generation, Self::quiz_random_sample)
    }

    pub fn complete_backup_quiz(self) -> Result<VaultMaterial, VaultError> {
        if !self.backup_quiz_verified() {
            return Err(VaultError::InvalidConfirmation);
        }
        Ok(self.material)
    }

    pub fn prepare_quiz_confirmed_storage(&self) -> Result<VaultMaterial, VaultError> {
        self.validate_quiz_origin()?;
        if !self.quiz.verified() {
            return Err(VaultError::InvalidConfirmation);
        }
        Ok(self.copy_storage_material())
    }

    fn validate_quiz_origin(&self) -> Result<(), VaultError> {
        if self.origin != VaultDraftOrigin::Created {
            return Err(VaultError::InvalidDraftProvenance);
        }
        Ok(())
    }

    fn quiz_random_sample() -> Result<u16, VaultError> {
        let mut bytes = Zeroizing::new(QuizRandomBytes::default());
        Self::fill_quiz_random(&mut bytes[..])?;
        Ok(u16::from_be_bytes([bytes[0], bytes[1]]))
    }

    fn fill_quiz_random(bytes: &mut [u8]) -> Result<(), VaultError> {
        #[cfg(test)]
        if let Some(result) = crate::zeroize_probe::fill_quiz(bytes) {
            return result;
        }
        getrandom::fill(bytes).map_err(|_| VaultError::EntropyUnavailable)
    }

    pub fn prepare_restored_storage(&self) -> Result<VaultMaterial, VaultError> {
        if self.origin != VaultDraftOrigin::Restored {
            return Err(VaultError::InvalidDraftProvenance);
        }
        Ok(self.copy_storage_material())
    }

    fn copy_storage_material(&self) -> VaultMaterial {
        let mut entropy = Box::new(Zeroizing::new([0; 32]));
        entropy.copy_from_slice(self.material.entropy.as_slice());
        VaultMaterial {
            entropy,
            network: self.material.network,
            account_index: self.material.account_index,
        }
    }

    pub fn complete_restore(self) -> Result<VaultMaterial, VaultError> {
        if self.origin != VaultDraftOrigin::Restored {
            return Err(VaultError::InvalidDraftProvenance);
        }
        Ok(self.material)
    }
}

impl VaultMaterial {
    fn from_entropy(entropy: Box<Zeroizing<[u8; 32]>>, network: NetworkId) -> Self {
        Self {
            entropy,
            network,
            account_index: VaultAccountIndex::SELECTED,
        }
    }

    pub(crate) fn into_multi_wallet_entropy(self) -> Box<Zeroizing<[u8; 32]>> {
        self.entropy
    }

    pub(crate) fn from_multi_wallet_entropy(
        entropy: Box<Zeroizing<[u8; 32]>>,
        network: NetworkId,
    ) -> Self {
        Self::from_entropy(entropy, network)
    }

    pub const fn network(&self) -> NetworkId {
        self.network
    }

    fn mnemonic(&self) -> Result<Mnemonic, VaultError> {
        // The pinned dependency clears its owned word indices on Drop.
        Mnemonic::from_entropy(self.entropy.as_slice()).map_err(|_| VaultError::DerivationFailed)
    }

    fn seed(&self) -> Result<Box<Zeroizing<[u8; 64]>>, VaultError> {
        self.seed_with_normalized_passphrase("")
    }

    fn seed_with_normalized_passphrase(
        &self,
        normalized_passphrase: &str,
    ) -> Result<Box<Zeroizing<[u8; 64]>>, VaultError> {
        #[cfg(any(test, feature = "test-authorization"))]
        SEED_DERIVATIONS.with(|count| count.set(count.get() + 1));
        Ok(Box::new(Zeroizing::new(
            self.mnemonic()?.to_seed_normalized(normalized_passphrase),
        )))
    }

    fn seed_with_passphrase(
        &self,
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<Box<Zeroizing<[u8; 64]>>, VaultError> {
        self.seed_with_normalized_passphrase(passphrase.normalized())
    }

    pub fn word_indices(&self) -> Result<Zeroizing<[u16; WORD_COUNT]>, VaultError> {
        let mnemonic = self.mnemonic()?;
        let mut words = Zeroizing::new([0; WORD_COUNT]);
        for (target, index) in words.iter_mut().zip(mnemonic.word_indices()) {
            *target = index as u16;
        }
        Ok(words)
    }

    fn account_export_from_seed(&self, seed: &[u8]) -> Result<AccountExport, VaultError> {
        let key = crate::derive_spending_key(self.network, self.account_index, seed)
            .map_err(|_| VaultError::DerivationFailed)?;
        let transparent = transparent::keys::AccountPrivKey::from_seed(
            &crate::network_params(self.network),
            seed,
            vizor_vault_core::zip32_account(self.account_index),
        )
        .map(crate::inline_key_slot::InlineKeySlot::new)
        .map_err(|_| VaultError::DerivationFailed)?;
        self.account_export_from_keys(seed, key.as_ref(), transparent.as_ref())
    }

    /// Preserves the unchanged protected-record integrity commitment. This
    /// record-local value is never the protocol-v1 account identity, which is
    /// the canonical Orchard + Sapling + transparent export.
    fn custody_record_export_from_seed(&self, seed: &[u8]) -> Result<AccountExport, VaultError> {
        let key = crate::derive_spending_key(self.network, self.account_index, seed)
            .map_err(|_| VaultError::DerivationFailed)?;
        let params = crate::network_params(self.network);
        let ufvk = Ufvk::try_from_items(
            Revision::R0,
            vec![Uitem::Data(Fvk::Orchard(
                FullViewingKey::from(key.as_ref()).to_bytes(),
            ))],
        )
        .map_err(|_| VaultError::DerivationFailed)?
        .encode(&params.network_type());
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
            .ok_or(VaultError::DerivationFailed)?;
        AccountExport::new(
            self.network,
            self.account_index.value(),
            SeedFingerprint::new(fingerprint.to_bytes()),
            ufvk,
        )
        .map_err(|_| VaultError::DerivationFailed)
    }

    fn custody_record_export(&self) -> Result<AccountExport, VaultError> {
        let seed = self.seed()?;
        self.custody_record_export_from_seed(seed.as_slice())
    }

    fn account_export_from_keys(
        &self,
        seed: &[u8],
        key: &orchard::keys::SpendingKey,
        transparent: &transparent::keys::AccountPrivKey,
    ) -> Result<AccountExport, VaultError> {
        let sapling = crate::derive_sapling_dfvk(self.network, self.account_index, seed)
            .map_err(|_| VaultError::DerivationFailed)?;
        self.export_viewing_keys(
            seed,
            FullViewingKey::from(key).to_bytes(),
            sapling.to_bytes(),
            transparent,
        )
    }

    fn export_viewing_keys(
        &self,
        seed: &[u8],
        orchard: [u8; 96],
        sapling: [u8; 128],
        transparent: &transparent::keys::AccountPrivKey,
    ) -> Result<AccountExport, VaultError> {
        let params = crate::network_params(self.network);
        let transparent_account_pubkey: [u8; 65] = transparent
            .to_account_pubkey()
            .serialize()
            .try_into()
            .map_err(|_| VaultError::DerivationFailed)?;
        let ufvk = Ufvk::try_from_items(
            Revision::R0,
            vec![
                Uitem::Data(Fvk::Orchard(orchard)),
                Uitem::Data(Fvk::Sapling(sapling)),
                Uitem::Data(Fvk::P2pkh(transparent_account_pubkey)),
            ],
        )
        .map_err(|_| VaultError::DerivationFailed)?
        .encode(&params.network_type());
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
            .ok_or(VaultError::DerivationFailed)?;
        AccountExport::new(
            self.network,
            self.account_index.value(),
            SeedFingerprint::new(fingerprint.to_bytes()),
            ufvk,
        )
        .map_err(|_| VaultError::DerivationFailed)
    }

    /// Export is private wallet data and requires an explicit native reveal.
    pub fn account_export(&self) -> Result<AccountExport, VaultError> {
        let seed = self.seed()?;
        self.account_export_from_seed(seed.as_slice())
    }

    pub fn account_export_with_passphrase(
        &self,
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<AccountExport, VaultError> {
        let seed = self.seed_with_passphrase(passphrase)?;
        self.account_export_from_seed(seed.as_slice())
    }

    /// Derives the complete viewing-only identity used for this process from
    /// authenticated custody material. All views come from the same
    /// short-lived seed before the seed is dropped.
    pub fn process_viewing_identity(&self) -> Result<VaultProcessViewingIdentity, VaultError> {
        let seed = self.seed()?;
        self.process_viewing_identity_from_seed(seed.as_slice())
    }

    pub fn process_viewing_identity_with_passphrase(
        &self,
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let seed = self.seed_with_passphrase(passphrase)?;
        self.process_viewing_identity_from_seed(seed.as_slice())
    }

    /// Consumes authenticated custody material before the derived viewing
    /// identity can be staged or published by a process owner.
    pub fn into_process_viewing_identity_with_passphrase(
        self,
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let seed = self.seed_with_passphrase(passphrase)?;
        let identity = self.prepared_viewing_identity_from_seed(seed.as_slice());
        drop(seed);
        drop(self);
        identity
    }

    fn process_viewing_identity_from_seed(
        &self,
        seed: &[u8],
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let orchard = crate::derive_spending_key(self.network, self.account_index, seed)
            .map_err(|_| VaultError::DerivationFailed)?;
        let transparent = transparent::keys::AccountPrivKey::from_seed(
            &crate::network_params(self.network),
            seed,
            vizor_vault_core::zip32_account(self.account_index),
        )
        .map(crate::inline_key_slot::InlineKeySlot::new)
        .map_err(|_| VaultError::DerivationFailed)?;
        self.process_viewing_identity_from_seed_and_keys(
            seed,
            orchard.as_ref(),
            transparent.as_ref(),
        )
    }

    fn process_viewing_identity_from_seed_and_keys(
        &self,
        seed: &[u8],
        orchard: &orchard::keys::SpendingKey,
        transparent: &transparent::keys::AccountPrivKey,
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let export = TemporaryAccountExport::new(self.account_export_from_keys(
            seed,
            orchard,
            transparent,
        )?);
        Self::identity_from_export(export)
    }

    fn identity_from_export(
        export: TemporaryAccountExport,
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let signing_account = SigningAccountContext::from_account_export(export.export())
            .map_err(|_| VaultError::DerivationFailed)?;
        Ok(Self::bind_identity(export, signing_account))
    }

    fn bind_identity(
        export: TemporaryAccountExport,
        signing_account: SigningAccountContext,
    ) -> VaultProcessViewingIdentity {
        let account = signing_account.account_context();
        let transparent_account_pubkey = account.transparent_account_pubkey();
        let exported = export.export();
        let binding = VaultViewingIdentityBinding {
            network: exported.network,
            account_index: account.account_index(),
            account_commitment: exported.account_commitment,
            orchard_fvk: account.orchard_fvk_bytes(),
            sapling_dfvk: account.sapling_dfvk().to_bytes(),
            seed_fingerprint: *exported.seed_fingerprint.as_bytes(),
            transparent_account_pubkey,
        };
        VaultProcessViewingIdentity {
            signing_account,
            binding,
            prepared_pq_address: None,
        }
    }

    pub fn into_process_viewing_identity(self) -> Result<VaultProcessViewingIdentity, VaultError> {
        let seed = self.seed()?;
        let identity = self.prepared_viewing_identity_from_seed(seed.as_slice());
        drop(seed);
        drop(self);
        identity
    }

    fn prepared_viewing_identity_from_seed(
        &self,
        seed: &[u8],
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let network = self.network;
        let index = self.account_index;
        let derive_orchard = &|| {
            let sk = crate::derive_spending_key(network, index, seed)
                .map_err(|_| VaultError::DerivationFailed)?;
            Ok::<_, VaultError>(FullViewingKey::from(sk.as_ref()).to_bytes())
        };
        let derive_pq = &|| vizor_vault_core::bonsai::prepare_receive_address(seed, network, index);
        // Only borrow the seed. Private keys stay in their deriving thread's
        // erasing slots and every worker joins before the caller drops the seed.
        std::thread::scope(|scope| {
            let orchard = vizor_vault_core::worker_budget::try_acquire().and_then(|permit| {
                std::thread::Builder::new()
                    .spawn_scoped(scope, move || {
                        let _permit = permit;
                        derive_orchard()
                    })
                    .ok()
            });
            let pq = vizor_vault_core::worker_budget::try_acquire().and_then(|permit| {
                std::thread::Builder::new()
                    .spawn_scoped(scope, move || {
                        let _permit = permit;
                        derive_pq()
                    })
                    .ok()
            });
            let transparent = transparent::keys::AccountPrivKey::from_seed(
                &crate::network_params(network),
                seed,
                vizor_vault_core::zip32_account(index),
            )
            .map(crate::inline_key_slot::InlineKeySlot::new)
            .map_err(|_| VaultError::DerivationFailed)?;
            let sapling = crate::derive_sapling_dfvk(network, index, seed)
                .map_err(|_| VaultError::DerivationFailed)?;
            let orchard = match orchard {
                Some(handle) => handle.join().map_err(|_| VaultError::DerivationFailed)??,
                None => derive_orchard()?,
            };
            let export = TemporaryAccountExport::new(self.export_viewing_keys(
                seed,
                orchard,
                sapling.to_bytes(),
                transparent.as_ref(),
            )?);
            drop(transparent);
            let mut identity = Self::identity_from_export(export)?;
            let account = identity
                .pq_account()
                .map_err(|_| VaultError::DerivationFailed)?;
            let pq_address = match pq {
                Some(handle) => handle.join().map_err(|_| VaultError::DerivationFailed)?,
                None => derive_pq(),
            };
            identity.prepared_pq_address = Some(
                pq_address
                    .and_then(|address| address.bind(&account))
                    .map_err(|_| VaultError::DerivationFailed)?,
            );
            Ok(identity)
        })
    }

    /// Consumes authenticated material into a local viewing context. This grants
    /// no signing authority and does not return account bytes to a platform UI.
    pub fn into_review_context(self) -> Result<crate::AccountContext, VaultError> {
        let export = self.account_export()?;
        crate::AccountContext::from_account_export(&export)
            .map_err(|_| VaultError::DerivationFailed)
    }

    /// Consumes authenticated material into the semantic signing account used
    /// by every protocol-v1 review and signing path.
    pub fn into_signing_account_context(self) -> Result<SigningAccountContext, VaultError> {
        let seed = self.seed()?;
        let export = self.account_export_from_seed(seed.as_slice())?;
        SigningAccountContext::from_account_export(&export)
            .map_err(|_| VaultError::DerivationFailed)
    }

    /// Canonical plaintext for one authenticated, atomic platform record.
    pub fn protected_payload(&self) -> Result<Zeroizing<[u8; PAYLOAD_BYTES]>, VaultError> {
        let mut payload = Zeroizing::new([0; PAYLOAD_BYTES]);
        payload[..8].copy_from_slice(MAGIC);
        payload[8..10].copy_from_slice(&VERSION.to_be_bytes());
        payload[10] = self.network as u8;
        payload[11..15].copy_from_slice(&self.account_index.value().to_be_bytes());
        payload[15] = CONFIRMED;
        payload[16..48].copy_from_slice(self.entropy.as_slice());
        let account = TemporaryAccountExport::new(self.custody_record_export()?);
        payload[48..].copy_from_slice(account.export().account_commitment.as_bytes());
        Ok(payload)
    }

    /// Call only after protected retrieval; this is not an authentication API.
    pub fn from_protected_payload(payload: &[u8]) -> Result<Self, VaultError> {
        if payload.len() != PAYLOAD_BYTES
            || &payload[..8] != MAGIC
            || payload[8..10] != VERSION.to_be_bytes()
            || payload[11..15] != VaultAccountIndex::SELECTED.value().to_be_bytes()
            || payload[15] != CONFIRMED
        {
            return Err(VaultError::InvalidPayload);
        }
        let network = NetworkId::try_from(payload[10]).map_err(|_| VaultError::InvalidPayload)?;
        let mut entropy = Box::new(Zeroizing::new([0; 32]));
        entropy.copy_from_slice(&payload[16..48]);
        let material = Self::from_entropy(entropy, network);
        let account = TemporaryAccountExport::new(material.custody_record_export()?);
        if account.export().account_commitment.as_bytes() != &payload[48..] {
            return Err(VaultError::InvalidPayload);
        }
        Ok(material)
    }

    /// Low-level network-bound material decoder for core/fixture consumers. Native
    /// product custody uses `VerifiedVaultCustody` instead. The record is first
    /// validated under its own encoded network and commitment, so a corrupt
    /// record is `InvalidPayload`; a valid record for another network is
    /// `NetworkMismatch` and is never re-derived for `network`.
    /// Call only after protected retrieval; this is not an authentication API.
    pub fn from_protected_payload_for_network(
        payload: &[u8],
        network: NetworkId,
    ) -> Result<Self, VaultError> {
        let material = Self::from_protected_payload(payload)?;
        if material.network != network {
            return Err(VaultError::NetworkMismatch);
        }
        Ok(material)
    }

    /// Synthetic fixtures only: completes an approved round without a current
    /// native authorization claim. Product callers use
    /// [`Self::finish_signing_round_authorized`] after fresh protected retrieval.
    #[cfg(any(test, feature = "test-authorization"))]
    pub fn finish_signing_round(
        self,
        operation: NativeSigningRoundOperation,
        lease: &[u8; 32],
    ) -> Result<CompletedSigningRound, VaultSigningRoundFinishError> {
        self.finish_signing_round_inner(operation, lease, None, None)
    }

    /// Completes a round only when the freshly derived identity still matches
    /// the caller's current native authorization claim.
    pub fn finish_signing_round_authorized(
        self,
        operation: NativeSigningRoundOperation,
        lease: &[u8; 32],
        authorized_identity: &VaultProcessViewingIdentity,
    ) -> Result<CompletedSigningRound, VaultSigningRoundFinishError> {
        self.finish_signing_round_inner(operation, lease, None, Some(authorized_identity))
    }

    fn finish_signing_round_inner(
        self,
        operation: NativeSigningRoundOperation,
        lease: &[u8; 32],
        passphrase: Option<&crate::passphrase::NativePassphrase>,
        authorized_identity: Option<&VaultProcessViewingIdentity>,
    ) -> Result<CompletedSigningRound, VaultSigningRoundFinishError> {
        if !operation.matches_lease(lease) {
            return Err(VaultSigningRoundFinishError::Round(
                SigningRoundFinishError::LeaseMismatch,
            ));
        }
        operation.finish_with_context(authorized_identity, || {
            let context = FreshVaultSigningContext::derive(self, passphrase, authorized_identity)
                .map_err(VaultSigningRoundFinishError::Material)?;
            if authorized_identity.is_some_and(|identity| !identity.matches(context.identity())) {
                return Err(VaultSigningRoundFinishError::Round(
                    SigningRoundFinishError::IdentityMismatch,
                ));
            }
            Ok(context)
        })
    }

    /// Synthetic fixture passphrase variant of [`Self::finish_signing_round`].
    #[cfg(any(test, feature = "test-authorization"))]
    pub fn finish_signing_round_with_passphrase(
        self,
        operation: NativeSigningRoundOperation,
        lease: &[u8; 32],
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<CompletedSigningRound, VaultSigningRoundFinishError> {
        self.finish_signing_round_inner(operation, lease, Some(passphrase), None)
    }

    /// Passphrase variant of [`Self::finish_signing_round_authorized`].
    pub fn finish_signing_round_with_passphrase_authorized(
        self,
        operation: NativeSigningRoundOperation,
        lease: &[u8; 32],
        passphrase: &crate::passphrase::NativePassphrase,
        authorized_identity: &VaultProcessViewingIdentity,
    ) -> Result<CompletedSigningRound, VaultSigningRoundFinishError> {
        self.finish_signing_round_inner(
            operation,
            lease,
            Some(passphrase),
            Some(authorized_identity),
        )
    }
}

/// Static public dictionary, not a phrase supplied by a user or vault.
pub fn english_word(index: u16) -> Option<&'static str> {
    Language::English.word_list().get(index as usize).copied()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quiz_random_sample_clears_bytes_on_success() {
        let probe = crate::zeroize_probe::Probe::begin(false);
        assert_eq!(VaultDraft::quiz_random_sample(), Ok(0x1234));
        probe
            .finish()
            .assert_cleared(crate::zeroize_probe::Kind::Quiz, 1);
    }

    #[test]
    fn quiz_random_sample_clears_bytes_on_entropy_error() {
        let probe = crate::zeroize_probe::Probe::begin(true);
        assert_eq!(
            VaultDraft::quiz_random_sample(),
            Err(VaultError::EntropyUnavailable)
        );
        probe
            .finish()
            .assert_cleared(crate::zeroize_probe::Kind::Quiz, 1);
    }

    fn verify_fixture_response(
        export: &AccountExport,
        request: &vizor_vault_protocol::SigningRequest,
        validated: &vizor_vault_core::spend::ValidatedSpend,
        response: &vizor_vault_protocol::SigningResponse,
        proof_keys: &[vizor_vault_protocol::ScopedSaplingProofKey],
    ) -> Result<(), vizor_vault_core::signing_round_verification::SigningRoundVerificationError>
    {
        use vizor_vault_core::signing_round_verification::{SigningRoundLimits, prepare_request};
        use vizor_vault_protocol::{
            ReviewHash,
            logical_manifest::LogicalOperationId,
            signing_round::{
                SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
                SigningRoundResponseItem,
            },
        };
        assert_eq!(&response.request_id, validated.request_id());
        assert_eq!(
            response.account_commitment,
            validated.account_context().account_commitment()
        );
        assert_eq!(&response.request_digest, validated.request_digest());
        assert_eq!(&response.review_hash, validated.review_hash());
        let round = SigningRoundRequest::new(
            LogicalOperationId::new([0x96; 32]),
            request.network,
            request.account_commitment,
            vec![SigningRoundRequestChild::new(0, request.clone())],
        )
        .unwrap();
        let context = SigningAccountContext::from_account_export(export).unwrap();
        let prepared = prepare_request(
            &context,
            vizor_vault_core::spend::SpendPolicy::provisional(request.network),
            round.clone(),
            SigningRoundLimits::new(64, 4096, 96, 8 * 1024 * 1024, 64).unwrap(),
        )
        .unwrap();
        let response = SigningRoundResponse::new_with_sapling_proof_keys(
            &round,
            ReviewHash::new(*prepared.review().binding().as_bytes()),
            vec![SigningRoundResponseItem::new(response.signatures.clone())],
            proof_keys
                .iter()
                .map(|key| {
                    vizor_vault_protocol::ScopedSaplingProofKey::from_bytes(
                        key.scope(),
                        key.key_bytes(),
                    )
                    .unwrap()
                })
                .collect(),
        )
        .unwrap()
        .encode_sensitive()
        .unwrap();
        prepared.verify_response(&response).map(|_| ())
    }

    #[test]
    fn prepared_operation_signs_owned_sapling_without_inserting_proof_keys() {
        use crate::spend;
        use vizor_vault_core::spend::{ReviewPool, SpendPolicy, SpendScope};
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/sapling-owned-migration");
        for (network, label) in [
            (NetworkId::Mainnet, "mainnet"),
            (NetworkId::Testnet, "testnet"),
        ] {
            for scope in ["external", "internal"] {
                let material = confirmed_for_network(&synthetic_words(), network);
                let export = material.account_export().unwrap();
                let account = crate::AccountContext::from_account_export(&export).unwrap();
                let bytes =
                    std::fs::read(root.join(format!("{label}-{scope}/signer.pczt"))).unwrap();
                let original = pczt::Pczt::parse(&bytes).unwrap();
                pczt::roles::verifier::Verifier::new(original)
                    .with_sapling::<(), _>(|bundle| {
                        assert!(bundle.spends()[0].proof_generation_key().is_none());
                        Ok(())
                    })
                    .unwrap();
                let request = vizor_vault_protocol::SigningRequest::new(
                    vizor_vault_protocol::RequestId::new([0x7a; 32]),
                    network,
                    export.account_commitment,
                    bytes,
                )
                .unwrap();
                let validated = spend::validate_fixture_member(
                    SpendPolicy::provisional(network),
                    &request,
                    &account,
                    SpendScope::Single,
                )
                .unwrap();
                assert_eq!(validated.required_signatures().len(), 1);
                assert_eq!(validated.required_signatures()[0].pool, ReviewPool::Sapling);
                let mut context = FreshVaultSigningContext::from_material(material, None).unwrap();
                let member =
                    spend::revalidate_bundle_member_with_context(validated, &context).unwrap();
                let scopes: BTreeSet<_> = member
                    .validated()
                    .sapling_scopes()
                    .unwrap()
                    .into_iter()
                    .map(SaplingKeyScope::from)
                    .collect();
                assert_eq!(
                    scopes,
                    BTreeSet::from([if scope == "external" {
                        SaplingKeyScope::External
                    } else {
                        SaplingKeyScope::Internal
                    }])
                );
                let keys = context
                    .prepare_signing_keys(BTreeSet::new(), scopes.clone())
                    .unwrap();
                assert!(context.seed.is_none());
                assert_eq!(
                    keys.sapling.keys().copied().collect::<BTreeSet<_>>(),
                    scopes
                );
                assert!(
                    context
                        .prepare_signing_keys(BTreeSet::new(), BTreeSet::new())
                        .is_err()
                );
                let signed =
                    spend::sign_revalidated_bundle_member_with_keys(member, &keys).unwrap();
                assert_eq!(signed.signatures.len(), 1);
                assert_eq!(
                    signed.signatures[0].pool,
                    vizor_vault_protocol::PoolId::Sapling
                );
                let validated = spend::validate_fixture_member(
                    SpendPolicy::provisional(network),
                    &request,
                    &account,
                    SpendScope::Single,
                )
                .unwrap();
                let response = vizor_vault_protocol::SigningResponse::new(
                    signed.request_id,
                    signed.account_commitment,
                    signed.request_digest,
                    signed.review_hash,
                    signed.signatures,
                )
                .unwrap();
                let proof_keys = keys.into_sapling_proof_keys(&account).unwrap();
                verify_fixture_response(&export, &request, &validated, &response, &proof_keys)
                    .unwrap();
                let mut wrong = response.clone();
                wrong.signatures[0].signature[0] ^= 1;
                assert!(
                    verify_fixture_response(&export, &request, &validated, &wrong, &proof_keys)
                        .is_err()
                );
                // The single/flat signer stays closed even after native round
                // members gain Sapling signatures.
                let test_seed = confirmed_for_network(&synthetic_words(), network)
                    .seed()
                    .unwrap();
                assert_eq!(
                    spend::sign_fixture_member(validated, test_seed.as_slice()).unwrap_err(),
                    vizor_vault_core::spend::SpendError::WrongRequestProfile
                );
            }
        }
    }

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    #[test]
    fn secret_source_slot_is_clear_after_preparing_signing_keys() {
        let mut context = Box::new(
            FreshVaultSigningContext::from_material(confirmed(&synthetic_words()), None).unwrap(),
        );
        let seed = Zeroizing::new(context.seed.as_ref().unwrap().as_slice().to_vec());
        let orchard = Zeroizing::new(context.orchard_sk.as_ref().unwrap().as_slice().to_vec());
        let address = std::ptr::from_ref(&*context).cast::<u8>();
        let length = std::mem::size_of_val(&*context);
        std::hint::black_box(&mut *context);
        let keys = context
            .prepare_signing_keys(BTreeSet::new(), BTreeSet::new())
            .unwrap();
        let expected = crate::derive_spending_key(
            context.identity.binding.network,
            context.identity.binding.account_index,
            seed.as_slice(),
        )
        .unwrap();
        let expected_ask = crate::inline_key_slot::InlineKeySlot::new(
            orchard::keys::SpendAuthorizingKey::from(expected.as_ref()),
        );
        assert_eq!(
            orchard::keys::SpendValidatingKey::from(keys.authorizing_key()),
            orchard::keys::SpendValidatingKey::from(expected_ask.as_ref())
        );
        // SAFETY: The boxed context stays allocated and exclusively owned even
        // though its optional payloads were moved. Observe bytes through asm.
        let bytes = unsafe { crate::secret_memory::snapshot(address, length) };
        assert!(
            !bytes
                .windows(seed.len())
                .any(|value| value == seed.as_slice()),
            "the original context still contains the moved seed"
        );
        assert!(
            !bytes
                .windows(orchard.len())
                .any(|value| value == orchard.as_slice()),
            "the original context still contains the moved spending key"
        );
    }

    fn native_passphrase(value: &str) -> crate::passphrase::NativePassphrase {
        crate::passphrase::NativePassphrase::from_utf8(Zeroizing::new(value.as_bytes().to_vec()))
            .unwrap()
    }

    fn decode_hex_64(value: &str) -> [u8; 64] {
        assert_eq!(value.len(), 128);
        let mut decoded = [0; 64];
        for (index, target) in decoded.iter_mut().enumerate() {
            *target = u8::from_str_radix(&value[index * 2..index * 2 + 2], 16).unwrap();
        }
        decoded
    }

    #[test]
    fn passphrase_seed_matches_the_published_bip39_vector() {
        let vault = confirmed(&synthetic_words());
        let passphrase = native_passphrase("TREZOR");
        let seed = vault.seed_with_passphrase(&passphrase).unwrap();
        assert_eq!(
            **seed,
            decode_hex_64(concat!(
                "bda85446c68413707090a52022edd26a1c9462295029f2e60cd7c4f2bbd30971",
                "70af7a4d73245cafa9c3cca8d561a7c3de6f5d4a10be8ed2a5e608d68f92fcc8"
            ))
        );
    }

    #[test]
    fn prepared_pq_address_uses_the_existing_seed_once_for_base_and_hidden() {
        use transparent::pq::{ParameterSet, single_key};
        use zcash_address::unified::{PqScheme, pq_lookup};

        let hidden = native_passphrase("TREZOR");
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let material = || confirmed_for_network(&synthetic_words(), network);
            for passphrase in [None, Some(&hidden)] {
                let raw = match passphrase {
                    None => material().process_viewing_identity(),
                    Some(value) => material().process_viewing_identity_with_passphrase(value),
                }
                .unwrap();
                assert!(raw.prepared_pq_receive_address().is_none());
                let before = seed_derivations_on_this_thread();
                let prepared = match passphrase {
                    None => material().into_process_viewing_identity(),
                    Some(value) => material().into_process_viewing_identity_with_passphrase(value),
                }
                .unwrap();
                assert!(prepared.matches(&raw));
                assert_eq!(prepared.account_export().unwrap().network, network);
                let address = prepared
                    .prepared_pq_receive_address()
                    .expect("key 0 prepared");
                let expected = crate::network_params(network).network_type();
                let parsed = pq_lookup::parse(address, expected).unwrap();
                assert_eq!(parsed.scheme(), PqScheme::Bonsai);
                assert!(parsed.canonical() == address);
                assert!(prepared.prepared_pq_receive_address() == Some(address));
                assert_eq!(seed_derivations_on_this_thread(), before + 1);

                let keys = material().pq_account_keys(passphrase, &prepared).unwrap();
                assert_eq!(
                    (keys.start_index(), keys.public_keys().len()),
                    (
                        0,
                        usize::from(vizor_vault_protocol::pq_keys::ACCOUNT_QR_PQ_KEYS)
                    )
                );
                let commitment =
                    single_key::commitment(ParameterSet::Bonsai, &keys.public_keys()[0]).unwrap();
                assert!(parsed.commitment() == &commitment);
                assert_eq!(seed_derivations_on_this_thread(), before + 2);
                let explicit = Zeroizing::new(
                    material()
                        .pq_receive_address(passphrase, &prepared)
                        .unwrap(),
                );
                assert!(explicit.as_str() == address);
                assert_eq!(seed_derivations_on_this_thread(), before + 3);
            }
        }
    }

    thread_local! {
        static BINDING_DROPS: std::cell::Cell<(usize, usize)> = const { std::cell::Cell::new((0, 0)) };
    }

    // Observe initialized fields after erasure, before the owner is freed.
    pub(super) fn observe_binding_drop(binding: &VaultViewingIdentityBinding) {
        let cleared = binding.account_commitment.as_bytes() == &[0; 32]
            && binding.orchard_fvk == [0; 96]
            && binding.sapling_dfvk == [0; 128]
            && binding.seed_fingerprint == [0; 32]
            && binding.transparent_account_pubkey == [0; 65];
        BINDING_DROPS.with(|counts| {
            let (drops, failures) = counts.get();
            counts.set((drops + 1, failures + usize::from(!cleared)));
        });
    }

    #[test]
    fn viewing_binding_redacts_diagnostics_and_erases_each_owner() {
        let identity = confirmed_for_network(&synthetic_words(), NetworkId::Testnet)
            .into_process_viewing_identity()
            .unwrap();
        let binding = identity.binding();
        assert!(binding.sapling_dfvk != [0; 128]);
        assert_eq!(format!("{binding:?}"), "VaultViewingIdentityBinding { .. }");
        assert_eq!(
            format!("{binding:#?}")
                .split_whitespace()
                .collect::<String>(),
            "VaultViewingIdentityBinding{..}"
        );
        BINDING_DROPS.with(|counts| {
            counts.set((0, 0));
            let snapshot = identity.binding().clone();
            assert_eq!(&snapshot, identity.binding());
            assert_eq!(counts.get(), (0, 0));
            drop(snapshot);
            assert_eq!(counts.get(), (1, 0));
            assert!(identity.binding().sapling_dfvk != [0; 128]);
            drop(identity);
            assert_eq!(counts.get(), (2, 0));
        });
    }

    #[test]
    fn prepared_pq_addresses_follow_their_identity_and_clear_on_retirement() {
        use crate::zeroize_probe::{self, Kind, Probe};

        let record = confirmed_for_network(&synthetic_words(), NetworkId::Mainnet)
            .protected_payload()
            .unwrap();
        let select = |network| {
            VerifiedVaultCustody::from_protected_payload(record.as_slice())
                .unwrap()
                .derive_network_material(network)
        };
        let hidden = native_passphrase("TREZOR");
        let [main, test] = [NetworkId::Mainnet, NetworkId::Testnet].map(|network| {
            let base = select(network).into_process_viewing_identity().unwrap();
            let other = select(network)
                .into_process_viewing_identity_with_passphrase(&hidden)
                .unwrap();
            assert!(!base.matches(&other));
            assert!(base.prepared_pq_receive_address() != other.prepared_pq_receive_address());
            (base, other)
        });
        let before = seed_derivations_on_this_thread();
        let probe = Probe::begin(false);
        for identity in [&main.0, &main.1, &test.0, &test.1] {
            let address = identity.prepared_pq_receive_address().unwrap();
            zeroize_probe::watch(Kind::PreparedPqAddress, address.as_bytes());
        }
        assert!(!main.0.matches(&test.0) && !main.1.matches(&test.1));
        assert!(main.0.prepared_pq_receive_address() != test.0.prepared_pq_receive_address());
        assert!(main.1.prepared_pq_receive_address() != test.1.prepared_pq_receive_address());
        drop(main.1);
        drop(test);
        assert!(
            main.0
                .prepared_pq_receive_address()
                .unwrap()
                .starts_with("tu1")
        );
        drop(main.0);
        probe.finish().assert_cleared(Kind::PreparedPqAddress, 4);
        assert_eq!(seed_derivations_on_this_thread(), before);
    }

    #[test]
    fn temporary_ufvks_clear_without_changing_payload_or_viewing_identity() {
        let words = synthetic_words();
        let material = confirmed(&words);
        let expected_public = material.account_export().unwrap();
        let expected_custody = material.custody_record_export().unwrap();

        reset_temporary_ufvk_cleanup();
        let payload = material.protected_payload().unwrap();
        assert_eq!(
            &payload[48..],
            expected_custody.account_commitment.as_bytes()
        );
        assert_ne!(
            expected_public.account_commitment,
            expected_custody.account_commitment
        );

        let restored = VaultMaterial::from_protected_payload(payload.as_slice()).unwrap();
        let identity = restored.process_viewing_identity().unwrap();
        assert_eq!(
            identity
                .signing_account()
                .account_context()
                .account_commitment(),
            expected_public.account_commitment
        );
        assert!(
            identity
                .account_export()
                .unwrap()
                .same_account_and_fingerprint(&expected_public)
        );

        let (drops, bad) = temporary_ufvk_cleanup();
        assert!(drops >= 3, "custody and public temporary UFVKs clear");
        assert_eq!(bad, 0);
    }

    #[test]
    fn temporary_ufvk_clears_when_payload_commitment_revalidation_fails() {
        let mut payload = confirmed(&synthetic_words()).protected_payload().unwrap();
        payload[PAYLOAD_BYTES - 1] ^= 1;

        reset_temporary_ufvk_cleanup();
        assert!(matches!(
            VaultMaterial::from_protected_payload(payload.as_slice()),
            Err(VaultError::InvalidPayload)
        ));
        assert_eq!(temporary_ufvk_cleanup(), (1, 0));
    }

    #[test]
    fn session_and_record_bind_the_same_checked_index() {
        let material = confirmed(&synthetic_words());
        let view = material.process_viewing_identity().unwrap();
        let account = view.signing_account();
        assert_eq!(
            view.binding.account_index,
            account.account_context().account_index()
        );
        assert_eq!(
            view.binding.account_index,
            account.transparent_context().account_index()
        );
        let mut bytes = material.protected_payload().unwrap();
        assert_eq!(&bytes[11..15], &[0; 4]);
        bytes[14] = 1;
        assert!(matches!(
            VaultMaterial::from_protected_payload(bytes.as_slice()),
            Err(VaultError::InvalidPayload)
        ));
        assert!(matches!(
            VerifiedVaultCustody::from_protected_payload(bytes.as_slice()),
            Err(VaultError::InvalidPayload)
        ));
    }

    #[test]
    fn account_export_context_rejects_substituted_semantic_identity() {
        let material = confirmed(&synthetic_words());
        let export = material.account_export().unwrap();
        assert!(SigningAccountContext::from_account_export(&export).is_ok());
        let mut wrong = export.clone();
        wrong.account_commitment.0[0] ^= 1;
        assert!(SigningAccountContext::from_account_export(&wrong).is_err());
        wrong = export;
        wrong.account_index = 1;
        assert!(SigningAccountContext::from_account_export(&wrong).is_err());
    }

    #[test]
    fn account_export_information_metadata_never_changes_signing_authority() {
        let material = confirmed(&synthetic_words());
        let export = material.account_export().unwrap();
        let annotated = export
            .clone()
            .with_display_name(Some("Vault test build".to_owned()))
            .unwrap();
        let context = SigningAccountContext::from_account_export(&annotated).unwrap();
        assert_eq!(
            context.account_context().account_commitment(),
            export.account_commitment
        );
        assert_eq!(
            context.transparent_context().seed_fingerprint(),
            *export.seed_fingerprint.as_bytes()
        );
        let fresh = FreshVaultSigningContext::from_material(material, None).unwrap();
        assert!(fresh.verify_signing_account(&context));
    }

    #[test]
    fn semantic_equality_cannot_replace_fresh_derivation_checks() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let material = confirmed_for_network(&synthetic_words(), network);
            let export = material.account_export().unwrap();
            let mut changed = export.clone();
            changed.seed_fingerprint.0[0] ^= 1;
            assert_eq!(export, changed);
            let original = SigningAccountContext::from_account_export(&export).unwrap();
            let altered = SigningAccountContext::from_account_export(&changed).unwrap();
            let fresh = FreshVaultSigningContext::from_material(material, None).unwrap();
            assert!(fresh.verify_signing_account(&original));
            assert!(!fresh.verify_signing_account(&altered));
        }
    }

    #[test]
    fn empty_passphrase_preserves_the_base_identity_on_both_networks() {
        let empty = native_passphrase("");
        assert!(std::mem::needs_drop::<crate::passphrase::NativePassphrase>());
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            assert!(
                vault
                    .account_export_with_passphrase(&empty)
                    .unwrap()
                    .same_account_and_fingerprint(&vault.account_export().unwrap())
            );
            let base = vault.process_viewing_identity().unwrap();
            let selected = vault
                .process_viewing_identity_with_passphrase(&empty)
                .unwrap();
            assert!(base.matches(&selected));
        }
    }

    #[test]
    fn nfkd_equivalence_and_exact_text_select_distinct_coherent_identities() {
        let composed = native_passphrase("Café");
        let decomposed = native_passphrase("Cafe\u{301}");
        let spaced = native_passphrase(" Café ");
        let typo = native_passphrase("Cafe");
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let before = vault.protected_payload().unwrap();
            let composed_view = vault
                .process_viewing_identity_with_passphrase(&composed)
                .unwrap();
            let decomposed_view = vault
                .process_viewing_identity_with_passphrase(&decomposed)
                .unwrap();
            let spaced_view = vault
                .process_viewing_identity_with_passphrase(&spaced)
                .unwrap();
            let typo_view = vault
                .process_viewing_identity_with_passphrase(&typo)
                .unwrap();
            assert!(composed_view.matches(&decomposed_view));
            assert!(!composed_view.matches(&spaced_view));
            assert!(!composed_view.matches(&typo_view));
            assert_eq!(
                composed_view.signing_account().account_context().network(),
                network
            );
            assert_eq!(*before, *vault.protected_payload().unwrap());
        }
    }

    #[test]
    fn passphrase_account_export_is_bound_to_the_derived_account() {
        let passphrase = native_passphrase("context only");
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let export = vault.account_export_with_passphrase(&passphrase).unwrap();
            let view = vault
                .process_viewing_identity_with_passphrase(&passphrase)
                .unwrap();
            assert_eq!(export.network, network);
            assert_eq!(
                export.account_commitment,
                view.signing_account()
                    .account_context()
                    .account_commitment()
            );
        }
    }

    #[test]
    fn viewing_only_exports_match_seed_exports_after_custody_is_dropped() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            for text in [None, Some(""), Some("hidden"), Some("é")] {
                let vault = confirmed_for_network(&synthetic_words(), network);
                let passphrase = text.map(native_passphrase);
                let (export, view) = match passphrase.as_ref() {
                    Some(secret) => (
                        vault.account_export_with_passphrase(secret).unwrap(),
                        vault
                            .into_process_viewing_identity_with_passphrase(secret)
                            .unwrap(),
                    ),
                    None => (
                        vault.account_export().unwrap(),
                        vault.into_process_viewing_identity().unwrap(),
                    ),
                };
                drop(passphrase);
                assert!(
                    view.account_export()
                        .unwrap()
                        .same_account_and_fingerprint(&export)
                );
                assert!(
                    view.signing_account()
                        .account_export()
                        .same_account_and_fingerprint(&export)
                );
            }
        }
    }

    #[test]
    fn viewing_export_rechecks_the_bound_commitment_before_disclosure() {
        let mut view = confirmed(&synthetic_words())
            .into_process_viewing_identity()
            .unwrap();
        view.binding.account_commitment.0[0] ^= 1;
        assert!(view.account_export().is_err());
    }

    #[test]
    fn fresh_context_rebuilds_binding_from_custody_even_with_authorized_tables() {
        let words = synthetic_words();
        let passphrase = native_passphrase("caf\u{e9}");
        let normalized = native_passphrase("cafe\u{301}");
        let mut view = confirmed(&words)
            .process_viewing_identity_with_passphrase(&passphrase)
            .unwrap();
        let fresh = |view: &VaultProcessViewingIdentity, pass| {
            FreshVaultSigningContext::derive(confirmed(&words), pass, Some(view)).unwrap()
        };
        reset_temporary_ufvk_cleanup();
        assert!(view.matches(fresh(&view, Some(&normalized)).identity()));
        assert_eq!(temporary_ufvk_cleanup(), (1, 0));
        assert!(!view.matches(fresh(&view, None).identity()));
        view.binding.seed_fingerprint[0] ^= 1;
        assert!(!view.matches(fresh(&view, Some(&passphrase)).identity()));
        view.binding.seed_fingerprint[0] ^= 1;
        view.binding.transparent_account_pubkey[1] ^= 1;
        assert!(!view.matches(fresh(&view, Some(&passphrase)).identity()));
    }

    #[test]
    fn process_viewing_identity_binds_every_view_beyond_account_commitment() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let first = confirmed_for_network(&synthetic_words(), network)
                .into_process_viewing_identity()
                .unwrap();
            let mut substituted = confirmed_for_network(&synthetic_words(), network)
                .into_process_viewing_identity()
                .unwrap();
            assert!(first.matches(&substituted));
            assert_eq!(
                first
                    .signing_account()
                    .account_context()
                    .account_commitment(),
                substituted
                    .signing_account()
                    .account_context()
                    .account_commitment()
            );
            substituted.binding.transparent_account_pubkey[1] ^= 1;
            assert!(!first.matches(&substituted));
            substituted.binding.transparent_account_pubkey[1] ^= 1;
            substituted.binding.seed_fingerprint[0] ^= 1;
            assert!(!first.matches(&substituted));
        }
    }

    #[test]
    fn current_export_reproduces_the_exact_selected_identity() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let view = vault.process_viewing_identity().unwrap();
            let export = view.account_export().unwrap();
            assert!(export.same_account_and_fingerprint(&vault.account_export().unwrap()));
            assert_eq!(export.network, network);
            assert_eq!(export.account_index, 0);
            let restored = vault.process_viewing_identity().unwrap();
            assert!(view.matches(&restored));
            assert_eq!(
                export.account_commitment,
                restored.account_export().unwrap().account_commitment
            );
        }
    }

    #[test]
    fn signing_account_context_is_complete_on_both_networks() {
        use zcash_keys::{address::Address, keys::UnifiedAddressRequest};

        let words = synthetic_words();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&words, network);
            let export = vault.account_export().unwrap();
            assert_eq!(export.network, network);
            assert_eq!(export.account_index, 0);
            let parsed = crate::AccountContext::from_account_export(&export).unwrap();
            assert_ne!(parsed.transparent_account_pubkey(), [0; 65]);
            let params = crate::network_params(network);
            let decoded =
                zcash_keys::keys::UnifiedFullViewingKey::decode(&params, &export.canonical_ufvk)
                    .unwrap();
            let (all_receivers, _) = decoded
                .default_address(UnifiedAddressRequest::AllAvailableKeys)
                .unwrap();
            assert_eq!(
                vizor_vault_core::address_check::verify_address(
                    &parsed,
                    &Address::Unified(Box::new(all_receivers)).encode(&params),
                    |_| true
                )
                .unwrap()
                .verdict(),
                vizor_vault_core::address_check::AddressVerdict::OwnedReceive
            );
            let orchard_only = parsed.orchard_receive_address([0; 11]);
            assert_eq!(
                vizor_vault_core::address_check::verify_address(&parsed, &orchard_only, |_| true)
                    .unwrap()
                    .verdict(),
                vizor_vault_core::address_check::AddressVerdict::OwnedReceive
            );
            let restored = confirmed_for_network(&words, network)
                .into_signing_account_context()
                .unwrap();
            assert!(
                restored
                    .account_export()
                    .same_account_and_fingerprint(&export)
            );
        }
    }

    #[test]
    fn account_context_requires_exact_orchard_sapling_and_p2pkh_profile() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let export = vault.account_export().unwrap();
            let params = crate::network_params(network);
            let decoded =
                zcash_keys::keys::UnifiedFullViewingKey::decode(&params, &export.canonical_ufvk)
                    .unwrap();
            let orchard = Fvk::Orchard(decoded.orchard().unwrap().to_bytes());
            let sapling = Fvk::Sapling(decoded.sapling().unwrap().to_bytes());
            let transparent = Fvk::P2pkh(decoded.p2pkh().unwrap().serialize().try_into().unwrap());
            assert!(crate::AccountContext::from_account_export(&export).is_ok());
            for items in [
                vec![orchard.clone(), transparent.clone()],
                vec![orchard.clone(), sapling.clone()],
                vec![sapling.clone(), transparent.clone()],
                vec![orchard.clone(), sapling.clone(), Fvk::P2pkh([0; 65])],
                vec![
                    orchard,
                    sapling,
                    transparent,
                    Fvk::Unknown {
                        typecode: 0xffff,
                        data: vec![1, 2, 3],
                    },
                ],
            ] {
                let canonical = Ufvk::try_from_items(
                    Revision::R0,
                    items.into_iter().map(Uitem::Data).collect(),
                )
                .unwrap()
                .encode(&params.network_type());
                let invalid =
                    AccountExport::new(network, 0, export.seed_fingerprint, canonical).unwrap();
                assert!(crate::AccountContext::from_account_export(&invalid).is_err());
                assert!(SigningAccountContext::from_account_export(&invalid).is_err());
            }
        }
    }

    #[test]
    fn sapling_viewing_identity_uses_zip32_account_zero_and_binds_all_dfvk_bytes() {
        let mut derived = Vec::new();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let seed = vault.seed().unwrap();
            let expected = zcash_keys::keys::sapling::spending_key(
                seed.as_slice(),
                crate::coin_type(network),
                zip32::AccountId::ZERO,
            )
            .to_diversifiable_full_viewing_key();
            let view = vault.process_viewing_identity().unwrap();
            let label = match network {
                NetworkId::Mainnet => "mainnet",
                NetworkId::Testnet => "testnet",
            };
            crate::wire_binding_vectors::assert_vector(
                &format!("{label}-sapling-dfvk"),
                &expected.to_bytes(),
            );
            crate::wire_binding_vectors::assert_vector(
                &format!("{label}-account-ufvk"),
                view.account_export().unwrap().canonical_ufvk.as_bytes(),
            );
            assert_eq!(view.binding.sapling_dfvk, expected.to_bytes());
            assert_eq!(
                view.signing_account().account_context().sapling_dfvk(),
                &expected
            );
            let context = view.signing_account().account_context().clone();
            let fresh = FreshVaultSigningContext::from_material(
                confirmed_for_network(&synthetic_words(), network),
                None,
            )
            .unwrap();
            assert!(fresh.verify_account(&context));
            for index in [0, 32, 64, 96, 127] {
                let mut changed = expected.to_bytes();
                changed[index] ^= 1;
                let mut changed_view = vault.process_viewing_identity().unwrap();
                changed_view.binding.sapling_dfvk = changed;
                assert!(!view.matches(&changed_view));
            }
            // A different valid diversifier key leaves ak/nk/ovk unchanged.
            // Fresh identity comparison must still reject that substitution.
            let mut changed = expected.to_bytes();
            changed[96] ^= 1;
            let changed_ufvk = Ufvk::try_from_items(
                zcash_address::unified::Revision::R0,
                vec![
                    Fvk::Orchard(context.orchard_fvk_bytes()),
                    Fvk::Sapling(changed),
                    Fvk::P2pkh(context.transparent_account_pubkey()),
                ]
                .into_iter()
                .map(zcash_address::unified::Uitem::Data)
                .collect(),
            )
            .unwrap()
            .encode(&crate::network_params(network).network_type());
            let commitment =
                vizor_vault_protocol::compute_account_commitment(network, 0, &changed_ufvk)
                    .unwrap();
            let changed_context =
                crate::AccountContext::from_ufvk(network, &changed_ufvk, commitment).unwrap();
            assert!(!fresh.verify_account(&changed_context));
            derived.push(expected.to_bytes());
        }
        assert_ne!(derived[0], derived[1]);
    }

    #[test]
    fn viewing_address_checks_preserve_rotation_foreign_and_malformed_results() {
        use vizor_vault_core::{
            address_check::AddressCheckError, address_check::AddressVerdict,
            address_check::verify_address,
        };
        let vault = confirmed(&synthetic_words());
        let account = vault.into_review_context().unwrap();
        let vectors: serde_json::Value = serde_json::from_slice(include_bytes!(
            "../../../fixtures/native-vault/receive-addresses.json"
        ))
        .unwrap();
        for case in vectors["cases"].as_array().unwrap() {
            let result =
                verify_address(&account, case["address"].as_str().unwrap(), |_| true).unwrap();
            let expected = match case["ownership"].as_str().unwrap() {
                "external" => AddressVerdict::OwnedReceive,
                "internal" => AddressVerdict::OwnedChange,
                "not_owned" => AddressVerdict::Foreign,
                _ => panic!("ownership fixture"),
            };
            assert_eq!(result.verdict(), expected);
        }
        assert!(matches!(
            verify_address(&account, "not an address", |_| true),
            Err(AddressCheckError::NotAdmitted)
        ));
    }

    fn synthetic_words() -> [u16; WORD_COUNT] {
        // Published BIP39 entropy-zero vector: 23 times abandon, then art.
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        words
    }

    fn confirmed(words: &[u16]) -> VaultMaterial {
        confirmed_for_network(words, NetworkId::Testnet)
    }

    fn confirmed_for_network(words: &[u16], network: NetworkId) -> VaultMaterial {
        let draft = VaultDraft::restore_for_network(words, network).unwrap();
        draft.complete_restore().unwrap()
    }

    #[test]
    fn known_entropy_vector_round_trips_without_a_phrase_string() {
        let words = synthetic_words();
        let vault = confirmed(&words);
        assert_eq!(**vault.entropy, [0; 32]);
        assert_eq!(*vault.word_indices().unwrap(), words);
        assert_eq!(english_word(0), Some("abandon"));
        assert_eq!(english_word(102), Some("art"));
        assert_eq!(english_word(2048), None);
        let seed = vault.seed().unwrap();
        // Independently fixed PBKDF2-HMAC-SHA512 vector with an empty passphrase.
        let expected: [u8; 64] = [
            0x40, 0x8b, 0x28, 0x5c, 0x12, 0x38, 0x36, 0x00, 0x4f, 0x4b, 0x88, 0x42, 0xc8, 0x93,
            0x24, 0xc1, 0xf0, 0x13, 0x82, 0x45, 0x0c, 0x0d, 0x43, 0x9a, 0xf3, 0x45, 0xba, 0x7f,
            0xc4, 0x9a, 0xcf, 0x70, 0x54, 0x89, 0xc6, 0xfc, 0x77, 0xdb, 0xd4, 0xe3, 0xdc, 0x1d,
            0xd8, 0xcc, 0x6b, 0xc9, 0xf0, 0x43, 0xdb, 0x8a, 0xda, 0x1e, 0x24, 0x3c, 0x4a, 0x0e,
            0xaf, 0xb2, 0x90, 0xd3, 0x99, 0x48, 0x08, 0x40,
        ];
        assert_eq!(**seed, expected);
    }

    #[test]
    fn restore_rejects_length_range_and_checksum() {
        let mut words = synthetic_words();
        assert!(matches!(
            VaultDraft::restore(&words[..12]),
            Err(VaultError::InvalidWords)
        ));
        words[0] = 2048;
        assert!(matches!(
            VaultDraft::restore(&words),
            Err(VaultError::InvalidWords)
        ));
        words[0] = 0;
        words[23] ^= 1;
        assert!(matches!(
            VaultDraft::restore(&words),
            Err(VaultError::InvalidWords)
        ));
    }

    #[test]
    fn restore_completion_is_bound_to_checksum_validated_restore_provenance() {
        let restored = VaultDraft::restore(&synthetic_words()).unwrap();
        assert!(restored.complete_restore().is_ok());

        let generated = VaultDraft::generate().unwrap();
        assert!(matches!(
            generated.complete_restore(),
            Err(VaultError::InvalidDraftProvenance)
        ));
        let entropy_draft =
            VaultDraft::from_entropy_for_network(Zeroizing::new([7; 32]), NetworkId::Testnet)
                .unwrap();
        assert!(matches!(
            entropy_draft.complete_restore(),
            Err(VaultError::InvalidDraftProvenance)
        ));
    }

    fn complete_quiz_for_test(draft: &mut VaultDraft) {
        let words = draft.word_indices().unwrap();
        let mut state = draft.begin_backup_quiz().unwrap();
        for index in 0..WORD_COUNT {
            assert_eq!(state.index as usize, index);
            assert!(draft.prepare_quiz_confirmed_storage().is_err());
            let position = state
                .options
                .iter()
                .position(|word| *word == words[index])
                .unwrap() as u8;
            state = draft
                .choose_backup_word(state.generation, position)
                .unwrap();
        }
        assert_eq!(state.outcome, BackupQuizOutcome::Complete);
    }

    #[test]
    fn prepared_quiz_storage_requires_every_answer_and_keeps_the_draft() {
        let words = synthetic_words();
        let mut created =
            VaultDraft::from_entropy_for_network(Zeroizing::new([0; 32]), NetworkId::Mainnet)
                .unwrap();
        assert!(created.prepare_quiz_confirmed_storage().is_err());
        assert!(created.prepare_restored_storage().is_err());
        complete_quiz_for_test(&mut created);
        let snapshot = created.prepare_quiz_confirmed_storage().unwrap();
        assert_eq!(*created.word_indices().unwrap(), words);
        let completed = created.complete_backup_quiz().unwrap();
        let restored = VaultDraft::restore(&words).unwrap();
        assert!(restored.prepare_quiz_confirmed_storage().is_err());
        let restore_snapshot = restored.prepare_restored_storage().unwrap();
        assert_eq!(
            *snapshot.protected_payload().unwrap(),
            *restore_snapshot.protected_payload().unwrap()
        );
        assert_eq!(
            *snapshot.protected_payload().unwrap(),
            *completed.protected_payload().unwrap()
        );
        assert_eq!(
            *restore_snapshot.protected_payload().unwrap(),
            *restored
                .complete_restore()
                .unwrap()
                .protected_payload()
                .unwrap()
        );
    }

    #[test]
    fn exhausted_quiz_cannot_prepare_storage_without_explicit_restart_and_all_answers() {
        let mut draft =
            VaultDraft::from_entropy_for_network(Zeroizing::new([0; 32]), NetworkId::Mainnet)
                .unwrap();
        let words = draft.word_indices().unwrap();
        let mut state = draft.begin_backup_quiz().unwrap();
        let initial_generation = state.generation;
        for remaining in (0..MAX_CONFIRMATION_ATTEMPTS).rev() {
            let wrong = state
                .options
                .iter()
                .position(|word| *word != words[state.index as usize])
                .unwrap() as u8;
            state = draft.choose_backup_word(state.generation, wrong).unwrap();
            assert_eq!(state.remaining, remaining);
            assert!(draft.prepare_quiz_confirmed_storage().is_err());
        }
        assert_eq!(state.outcome, BackupQuizOutcome::Exhausted);
        assert!(draft.choose_backup_word(initial_generation, 0).is_err());
        assert!(draft.begin_backup_quiz().is_err());
        draft.return_to_backup_words().unwrap();
        complete_quiz_for_test(&mut draft);
        assert!(draft.prepare_quiz_confirmed_storage().is_ok());
    }

    #[test]
    fn one_verified_custody_record_derives_both_networks_without_changing_mainnet() {
        let words = synthetic_words();
        let mainnet = confirmed_for_network(&words, NetworkId::Mainnet);
        let original = mainnet.protected_payload().unwrap();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let expected = confirmed_for_network(&words, network)
                .account_export()
                .unwrap();
            let custody =
                VerifiedVaultCustody::from_protected_payload(original.as_slice()).unwrap();
            let derived = custody.derive_network_material(network);
            assert!(
                derived
                    .account_export()
                    .unwrap()
                    .same_account_and_fingerprint(&expected)
            );
            assert_eq!(
                mainnet.protected_payload().unwrap().as_slice(),
                original.as_slice()
            );
        }
        assert_ne!(
            mainnet.account_export().unwrap().canonical_ufvk,
            VerifiedVaultCustody::from_protected_payload(original.as_slice())
                .unwrap()
                .derive_network_material(NetworkId::Testnet)
                .account_export()
                .unwrap()
                .canonical_ufvk,
        );
    }

    #[test]
    fn custody_record_validation_has_one_fixed_domain_before_network_derivation() {
        let words = synthetic_words();
        let foreign = confirmed_for_network(&words, NetworkId::Testnet)
            .protected_payload()
            .unwrap();
        assert!(matches!(
            VerifiedVaultCustody::from_protected_payload(foreign.as_slice()),
            Err(VaultError::InvalidPayload)
        ));
        let original = confirmed_for_network(&words, NetworkId::Mainnet)
            .protected_payload()
            .unwrap();
        for index in 0..PAYLOAD_BYTES {
            let mut corrupt = Zeroizing::new(*original);
            corrupt[index] ^= 1;
            assert!(
                VerifiedVaultCustody::from_protected_payload(corrupt.as_slice()).is_err(),
                "byte {index}"
            );
        }
    }

    #[test]
    fn payload_binds_every_header_entropy_and_account_byte() {
        let vault = confirmed(&synthetic_words());
        let payload = vault.protected_payload().unwrap();
        let restored = VaultMaterial::from_protected_payload(payload.as_slice()).unwrap();
        assert!(
            restored
                .account_export()
                .unwrap()
                .same_account_and_fingerprint(&vault.account_export().unwrap())
        );
        assert!(VaultMaterial::from_protected_payload(&payload[..79]).is_err());
        let mut extended = Zeroizing::new(payload.to_vec());
        extended.push(0);
        assert!(VaultMaterial::from_protected_payload(&extended).is_err());
        for index in 0..PAYLOAD_BYTES {
            let mut corrupt = Zeroizing::new(*payload);
            corrupt[index] ^= 1;
            assert!(
                VaultMaterial::from_protected_payload(corrupt.as_slice()).is_err(),
                "byte {index}"
            );
        }
    }

    #[test]
    fn payload_round_trips_and_validates_its_encoded_network() {
        let words = synthetic_words();
        let testnet = confirmed_for_network(&words, NetworkId::Testnet);
        let mainnet = confirmed_for_network(&words, NetworkId::Mainnet);
        let testnet_export = testnet.account_export().unwrap();
        let mainnet_export = mainnet.account_export().unwrap();

        assert_eq!(testnet.network(), NetworkId::Testnet);
        assert_eq!(mainnet.network(), NetworkId::Mainnet);
        assert_ne!(
            testnet_export.account_commitment,
            mainnet_export.account_commitment
        );
        assert_ne!(testnet_export.canonical_ufvk, mainnet_export.canonical_ufvk);

        for vault in [testnet, mainnet] {
            let payload = vault.protected_payload().unwrap();
            let restored = VaultMaterial::from_protected_payload(payload.as_slice()).unwrap();
            assert_eq!(restored.network(), vault.network());
            assert!(
                restored
                    .account_export()
                    .unwrap()
                    .same_account_and_fingerprint(&vault.account_export().unwrap())
            );
        }
    }

    #[test]
    fn selected_network_accepts_only_its_own_valid_records() {
        let words = synthetic_words();
        for (encoded, other) in [
            (NetworkId::Testnet, NetworkId::Mainnet),
            (NetworkId::Mainnet, NetworkId::Testnet),
        ] {
            let payload = confirmed_for_network(&words, encoded)
                .protected_payload()
                .unwrap();
            let accepted =
                VaultMaterial::from_protected_payload_for_network(payload.as_slice(), encoded)
                    .unwrap();
            assert_eq!(accepted.network(), encoded);
            assert_eq!(
                VaultMaterial::from_protected_payload_for_network(payload.as_slice(), other).err(),
                Some(VaultError::NetworkMismatch)
            );
            // Integrity failures stay corrupt for either requested network.
            for index in 0..PAYLOAD_BYTES {
                let mut corrupt = Zeroizing::new(*payload);
                corrupt[index] ^= 1;
                for network in [encoded, other] {
                    assert_eq!(
                        VaultMaterial::from_protected_payload_for_network(
                            corrupt.as_slice(),
                            network
                        )
                        .err(),
                        Some(VaultError::InvalidPayload),
                        "byte {index}"
                    );
                }
            }
        }
    }

    #[test]
    fn payload_rejects_cross_network_commitment_relabelling() {
        let words = synthetic_words();
        let testnet = confirmed_for_network(&words, NetworkId::Testnet);
        let mainnet = confirmed_for_network(&words, NetworkId::Mainnet);
        let mut relabelled = testnet.protected_payload().unwrap();
        relabelled[10] = NetworkId::Mainnet as u8;
        assert!(matches!(
            VaultMaterial::from_protected_payload(relabelled.as_slice()),
            Err(VaultError::InvalidPayload)
        ));

        let mainnet_account = mainnet.into_review_context().unwrap();
        let testnet_account = testnet.into_review_context().unwrap();
        let mainnet_address = mainnet_account.orchard_receive_address([0; 11]);
        assert_eq!(
            vizor_vault_core::address_check::verify_address(
                &mainnet_account,
                &mainnet_address,
                |_| true
            )
            .unwrap()
            .verdict(),
            vizor_vault_core::address_check::AddressVerdict::OwnedReceive
        );
        assert_eq!(
            vizor_vault_core::address_check::verify_address(
                &testnet_account,
                &mainnet_address,
                |_| true
            )
            .unwrap()
            .verdict(),
            vizor_vault_core::address_check::AddressVerdict::WrongNetwork
        );
    }

    #[test]
    fn generated_entropy_and_recovery_produce_the_same_account() {
        let mut draft = VaultDraft::generate().unwrap();
        let words = draft.word_indices().unwrap();
        complete_quiz_for_test(&mut draft);
        let created = draft.complete_backup_quiz().unwrap();
        let recovered = VaultDraft::restore(words.as_slice())
            .unwrap()
            .complete_restore()
            .unwrap();
        assert!(
            created
                .account_export()
                .unwrap()
                .same_account_and_fingerprint(&recovered.account_export().unwrap())
        );
        assert_ne!(**created.entropy, [0; 32]);
        let export = created.account_export().unwrap();
        // New custody is always created in the canonical Mainnet record.
        assert_eq!(export.network, NetworkId::Mainnet);
        assert_eq!(export.account_index, 0);
    }

    #[test]
    fn export_is_the_fixed_orchard_sapling_and_transparent_account() {
        let vault = confirmed(&synthetic_words());
        let export = vault.account_export().unwrap();
        let context = SigningAccountContext::from_account_export(&export).unwrap();
        assert!(
            context
                .account_export()
                .same_account_and_fingerprint(&export)
        );
        assert_ne!(
            context.transparent_context().serialized_account_pubkey(),
            [0; 65]
        );
    }

    #[test]
    fn tex_context_hash_uses_the_export_derived_transparent_key() {
        let words = synthetic_words();
        let vault = confirmed(&words);
        let export = vault.account_export().unwrap();
        let context = confirmed(&words).into_signing_account_context().unwrap();
        let hash = vizor_vault_core::signing_account::compute_tex_context_commitment(
            export.network,
            export.account_index,
            export.account_commitment,
            &context.transparent_context().serialized_account_pubkey(),
        )
        .unwrap();
        assert_eq!(
            hash,
            [
                0x58, 0xd6, 0x6e, 0x0a, 0x56, 0x87, 0xa7, 0xe4, 0x75, 0x60, 0x50, 0x1d, 0x64, 0x28,
                0xff, 0xa4, 0x1a, 0x09, 0x79, 0x8f, 0x69, 0xd8, 0xa5, 0xd0, 0x5b, 0xe9, 0x8b, 0x83,
                0x50, 0x69, 0xf6, 0xb2,
            ]
        );
    }

    #[test]
    fn tex_context_hash_does_not_change_the_account_export() {
        let vault = confirmed(&synthetic_words());
        let before = vault.account_export().unwrap();
        let context = vault.process_viewing_identity().unwrap();
        let _ = vizor_vault_core::signing_account::compute_tex_context_commitment(
            before.network,
            before.account_index,
            before.account_commitment,
            &context
                .signing_account()
                .transparent_context()
                .serialized_account_pubkey(),
        )
        .unwrap();
        let after = vault.account_export().unwrap();
        assert_eq!(after, before);
    }

    #[test]
    fn signing_account_context_uses_the_protected_records_exact_network() {
        let words = synthetic_words();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&words, network);
            let export = vault.account_export().unwrap();
            let context = confirmed_for_network(&words, network)
                .into_signing_account_context()
                .unwrap();
            assert_eq!(context.account_context().network(), network);
            assert_eq!(
                context.account_context().account_commitment(),
                export.account_commitment
            );
        }
    }

    #[test]
    fn public_account_export_preserves_the_historical_protected_record() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let payload_before = vault.protected_payload().unwrap();
            let export = vault.account_export().unwrap();
            let context = SigningAccountContext::from_account_export(&export).unwrap();
            assert_eq!(context.account_context().network(), network);
            assert_eq!(*vault.protected_payload().unwrap(), *payload_before);
            assert_eq!(payload_before.len(), PAYLOAD_BYTES);
        }
    }
}
