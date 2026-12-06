#[allow(unused_imports)]
pub(crate) use crate::backend::{orchard, pasta_curves, zcash_client_backend, zcash_keys};
use std::fmt;

use orchard::note::{ExtractedNoteCommitment, NoteVersion};
use pasta_curves::group::{ff::PrimeField, Group, GroupEncoding};
use pasta_curves::pallas;
use serde::{Deserialize, Serialize};
use subtle::CtOption;
use thiserror::Error;
use voting_crypto_deps::zip32::Scope;
use zcash_client_backend::proto::service::TreeState;
use zcash_keys::keys::UnifiedFullViewingKey;
use zcash_protocol::consensus::{
    self, BlockHeight, Network as ZcashNetwork, NetworkType, NetworkUpgrade, Parameters,
};
use zeroize::Zeroizing;

use crate::governance::BUNDLE_NOTE_SLOTS;
pub use crate::wire::VotingRoundParams;

/// Lowest valid on-chain proposal identifier. Proposal id 0 is reserved by the
/// vote circuit.
pub const MIN_PROPOSAL_ID: u32 = 1;

/// Highest valid on-chain proposal identifier supported by the vote circuit.
pub const MAX_PROPOSAL_ID: u32 = 50;

/// Minimum number of options a proposal can declare.
pub const MIN_VOTE_OPTIONS: u32 = 2;

/// Maximum number of options a proposal can declare.
pub const MAX_VOTE_OPTIONS: u32 = 8;

pub(crate) const REGTEST_NU6_3_ACTIVATION_HEIGHT: u32 = 10;
pub(crate) const REGTEST_NU7_ACTIVATION_HEIGHT: u32 = 11;

/// Delegation setup field that write-once persistence refuses to overwrite.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum DelegationSetupField {
    PaddedNoteSecrets,
    PcztSighash,
    Tx1Effects,
    /// Exact serialized PCZT for a later external signing request.
    DelegationPczt,
}

impl DelegationSetupField {
    /// Durable column name, matching the wording of the earlier text-only error.
    pub fn column_name(self) -> &'static str {
        match self {
            Self::PaddedNoteSecrets => "padded_note_secrets",
            Self::PcztSighash => "pczt_sighash",
            Self::Tx1Effects => "tx1_effects",
            Self::DelegationPczt => "delegation_pczt",
        }
    }
}

impl fmt::Display for DelegationSetupField {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.column_name())
    }
}

/// Stable category of a [`VotingError`].
///
/// Hosts branch on this instead of parsing error text. The enum is
/// non-exhaustive so new categories can be added without breaking hosts; a
/// host must keep a fallback arm.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum VotingErrorKind {
    InvalidInput,
    KeystoneSignatureConflict,
    ProofFailed,
    Busy,
    Storage,
    Internal,
    InsufficientEligibility,
    NoSpendableNotes,
    SetupAlreadyPersisted,
    DelegationPcztUnavailable,
    DbBusy,
    PirUnavailable,
    /// A bundle's stored delegation setup does not reproduce from the voting
    /// hotkey the host holds.
    ///
    /// It says what disagrees, not what may be done about it: the comparison
    /// is over the stored binding alone, and a bundle whose delegation is
    /// already on chain fails it the same way one that never left the device
    /// does. Rebuilding is safe only when nothing was broadcast, which is a
    /// separate question — ask it with `delegation_broadcast_evidence`, or let
    /// the discard answer it, since it refuses with
    /// [`VotingErrorKind::DelegationAlreadyBroadcast`] rather than destroying
    /// the setup that recovers a round's voting weight.
    DelegationTargetMismatch,
    /// A delegation may already be on chain, so the state the host asked to
    /// clear is the only thing that can recover the round's voting weight.
    DelegationAlreadyBroadcast,
}

fn insufficient_eligibility_message(
    required_weight_zatoshi: &u64,
    selected_weight_zatoshi: &u64,
    selected_notes: &u32,
    snapshot_height: &Option<u64>,
) -> String {
    let suffix = snapshot_height
        .map(|height| format!(" at snapshot height {height}"))
        .unwrap_or_default();
    format!(
        "minimum voting eligibility requires at least one eligible voting bundle with {required_weight_zatoshi} zatoshi voting weight; selected {selected_notes} distinct notes across eligible bundles with {selected_weight_zatoshi} zatoshi eligible bundle weight{suffix}"
    )
}

fn pir_endpoint_suffix(endpoint: &Option<String>) -> String {
    endpoint
        .as_deref()
        .map(|endpoint| format!(" at {endpoint}"))
        .unwrap_or_default()
}

#[derive(Debug, Error)]
pub enum VotingError {
    /// Stored setup is missing the exact transaction needed for Keystone signing.
    #[error("delegation for round={round_id}, bundle={bundle_index} has no persisted PCZT for a Keystone signing request")]
    DelegationPcztUnavailable { round_id: String, bundle_index: u32 },
    #[error("Invalid input: {message}")]
    InvalidInput { message: String },
    #[error("Keystone signature conflict for bundle {bundle_index}")]
    KeystoneSignatureConflict { bundle_index: u32 },
    #[error("Proof generation failed: {message}")]
    ProofFailed { message: String },
    #[error("Voting state is busy: {message}")]
    Busy { message: String },
    /// A durable-state read or write failed before its result could be interpreted.
    #[error("Storage error: {message}")]
    Storage { message: String },
    #[error("Internal error: {message}")]
    Internal { message: String },
    /// The planned note set does not reach the minimum voting weight.
    #[error("{}", insufficient_eligibility_message(.required_weight_zatoshi, .selected_weight_zatoshi, .selected_notes, .snapshot_height))]
    InsufficientEligibility {
        required_weight_zatoshi: u64,
        selected_weight_zatoshi: u64,
        /// Snapshot height the check was evaluated at, when the caller knows it.
        snapshot_height: Option<u64>,
        /// Note slots one bundle must fill before it carries voting weight.
        bundle_note_slots: u32,
        /// Distinct notes that survived bundle planning.
        selected_notes: u32,
    },
    /// The account holds no spendable Orchard notes at the round snapshot.
    #[error("no spendable voting notes at snapshot height {snapshot_height}")]
    NoSpendableNotes { snapshot_height: u64 },
    /// Delegation setup is write-once and a differing value already exists.
    ///
    /// Callers that only need the persisted setup may treat this as success
    /// and reuse the stored artifacts.
    #[error("refusing to overwrite {field} for round={round_id}, bundle={bundle_index}")]
    SetupAlreadyPersisted {
        round_id: String,
        bundle_index: u32,
        field: DelegationSetupField,
    },
    /// SQLite reported the sidecar database busy or locked past its timeout.
    #[error("Voting database is busy: {message}")]
    DbBusy { message: String },
    /// A PIR endpoint could not serve a request.
    ///
    /// `retryable` is true for connection, timeout, transient-status, and
    /// body-read failures where another endpoint or a later attempt may
    /// succeed. It is false for layout or content failures.
    #[error("PIR unavailable{}: {message}", pir_endpoint_suffix(.endpoint))]
    PirUnavailable {
        endpoint: Option<String>,
        http_status: Option<u16>,
        retryable: bool,
        message: String,
    },
    /// The stored delegation setup of `bundle_index` does not reproduce from
    /// the voting hotkey the caller supplied.
    ///
    /// A comparison over the stored binding, and nothing more. It is distinct
    /// from `InvalidInput` because retrying with the same key never succeeds:
    /// either the caller holds the wrong hotkey for this round, or the bundle
    /// is rebuilt against the key it does hold. It is not authorization to
    /// discard anything — a bundle whose delegation is already on chain fails
    /// this comparison exactly as one that never left the device does, and its
    /// setup is then the only thing that can reproduce the round's voting
    /// weight. The message says "if the bundle was never broadcast" for that
    /// reason, and the discard settles the question itself, refusing with
    /// [`VotingError::DelegationAlreadyBroadcast`].
    ///
    /// Preparation is the only path that rebuilds, so the message names it. A
    /// host normally never sees this, because proof reuse absorbs it and
    /// rebuilds; Keystone signing keeps the strict check, since the device
    /// signed the exact PCZT the stored setup describes and this call may be
    /// about to apply that signature. Naming the recovery is what turns that
    /// refusal into an instruction instead of a dead end.
    #[error(
        "bundle {bundle_index}'s stored delegation target does not reproduce from this voting \
         hotkey (van_matches={van_matches}, commitment_matches={commitment_matches}); if the \
         bundle was never broadcast, re-run delegation preparation to rebuild it"
    )]
    DelegationTargetMismatch {
        bundle_index: u32,
        /// Whether the VAN commitment reproduced. It binds the hotkey, the
        /// bundle's total note value and the round, so a false here with a
        /// matching commitment means something other than the hotkey moved.
        van_matches: bool,
        /// Whether the governance output commitment reproduced. It binds the
        /// hotkey and the note's own randomness.
        commitment_matches: bool,
    },
    /// The caller asked to clear state for `bundle_index`, whose delegation may
    /// already be on chain.
    ///
    /// The round's governance nullifiers are deterministic and spent by then,
    /// so its stored setup is the only thing that can reproduce its voting
    /// weight. Nothing was cleared.
    #[error("delegation for bundle {bundle_index} may already be on chain ({evidence}), so its recovery state was kept")]
    DelegationAlreadyBroadcast { bundle_index: u32, evidence: String },
}

impl VotingError {
    /// Stable category of this error.
    pub fn kind(&self) -> VotingErrorKind {
        match self {
            Self::InvalidInput { .. } => VotingErrorKind::InvalidInput,
            Self::KeystoneSignatureConflict { .. } => VotingErrorKind::KeystoneSignatureConflict,
            Self::ProofFailed { .. } => VotingErrorKind::ProofFailed,
            Self::Busy { .. } => VotingErrorKind::Busy,
            Self::Storage { .. } => VotingErrorKind::Storage,
            Self::Internal { .. } => VotingErrorKind::Internal,
            Self::InsufficientEligibility { .. } => VotingErrorKind::InsufficientEligibility,
            Self::NoSpendableNotes { .. } => VotingErrorKind::NoSpendableNotes,
            Self::SetupAlreadyPersisted { .. } => VotingErrorKind::SetupAlreadyPersisted,
            Self::DelegationPcztUnavailable { .. } => VotingErrorKind::DelegationPcztUnavailable,
            Self::DbBusy { .. } => VotingErrorKind::DbBusy,
            Self::PirUnavailable { .. } => VotingErrorKind::PirUnavailable,
            Self::DelegationTargetMismatch { .. } => VotingErrorKind::DelegationTargetMismatch,
            Self::DelegationAlreadyBroadcast { .. } => VotingErrorKind::DelegationAlreadyBroadcast,
        }
    }

    /// Whether repeating the same operation later, or against another
    /// endpoint, has a reasonable chance of succeeding.
    pub fn retryable(&self) -> bool {
        matches!(
            self,
            Self::Busy { .. }
                | Self::DbBusy { .. }
                | Self::PirUnavailable {
                    retryable: true,
                    ..
                }
        )
    }

    /// Attaches the snapshot height to an eligibility failure that was
    /// evaluated without one. Other errors are returned unchanged.
    pub fn with_snapshot_height(self, height: u64) -> Self {
        match self {
            Self::InsufficientEligibility {
                required_weight_zatoshi,
                selected_weight_zatoshi,
                snapshot_height: None,
                bundle_note_slots,
                selected_notes,
            } => Self::InsufficientEligibility {
                required_weight_zatoshi,
                selected_weight_zatoshi,
                snapshot_height: Some(height),
                bundle_note_slots,
                selected_notes,
            },
            other => other,
        }
    }

    /// Classifies a SQLite failure, keeping `context` in the message.
    pub(crate) fn from_sqlite(context: &str, error: &rusqlite::Error) -> Self {
        let message = format!("{context}: {error}");
        if is_sqlite_busy(error) {
            Self::DbBusy { message }
        } else {
            Self::Storage { message }
        }
    }
}

pub(crate) fn is_sqlite_busy(error: &rusqlite::Error) -> bool {
    matches!(
        error,
        rusqlite::Error::SqliteFailure(failure, _)
            if matches!(
                failure.code,
                rusqlite::ErrorCode::DatabaseBusy | rusqlite::ErrorCode::DatabaseLocked
            )
    )
}

impl From<rusqlite::Error> for VotingError {
    fn from(error: rusqlite::Error) -> Self {
        Self::from_sqlite("sqlite", &error)
    }
}

/// Zcash network selector used by wallet-facing voting APIs.
///
/// The enum replaces the historical `network_id` convention, where `0`
/// meant testnet and `1` meant mainnet. Use [`Network::id`] only when calling
/// legacy internals that still take the numeric representation.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Network {
    Testnet,
    Mainnet,
    Regtest,
}

impl Network {
    /// Vote-chain deployment identifier conventionally paired with this
    /// network: `zvote-1` for mainnet and `svote-1` for the shared
    /// staging chain used by testnet and regtest wallets.
    ///
    /// This is a convention, not an authenticated value; a deployment that
    /// rotates chain ids must supply the id from configuration through
    /// [`crate::ChainSubmissionClientConfig::with_vote_chain_id`].
    pub fn default_vote_chain_id(self) -> &'static str {
        match self {
            Self::Mainnet => "zvote-1",
            Self::Testnet | Self::Regtest => "svote-1",
        }
    }
}

impl Parameters for Network {
    fn network_type(&self) -> NetworkType {
        match self {
            Self::Mainnet => NetworkType::Main,
            Self::Testnet => NetworkType::Test,
            Self::Regtest => NetworkType::Regtest,
        }
    }

    fn activation_height(&self, nu: NetworkUpgrade) -> Option<BlockHeight> {
        match self {
            Self::Mainnet => ZcashNetwork::MainNetwork.activation_height(nu),
            Self::Testnet => ZcashNetwork::TestNetwork.activation_height(nu),
            Self::Regtest => match nu {
                NetworkUpgrade::Overwinter
                | NetworkUpgrade::Sapling
                | NetworkUpgrade::Blossom
                | NetworkUpgrade::Heartwood
                | NetworkUpgrade::Canopy
                | NetworkUpgrade::Nu5
                | NetworkUpgrade::Nu6
                | NetworkUpgrade::Nu6_1
                | NetworkUpgrade::Nu6_2 => Some(BlockHeight::from_u32(1)),
                NetworkUpgrade::Nu6_3 => {
                    Some(BlockHeight::from_u32(REGTEST_NU6_3_ACTIVATION_HEIGHT))
                }
                // Regtest mirrors the Zebra/Zakura fixtures that activate NU7 at height 11.
                NetworkUpgrade::Nu7 => Some(BlockHeight::from_u32(REGTEST_NU7_ACTIVATION_HEIGHT)),
                #[cfg(feature = "zakura")]
                NetworkUpgrade::Nu8 => None,
            },
        }
    }
}

/// Unwrap a `CtOption`, returning a `VotingError` on `None`.
pub fn ct_option_to_result<T>(opt: CtOption<T>, msg: &str) -> Result<T, VotingError> {
    if opt.is_some().into() {
        Ok(opt.unwrap())
    } else {
        Err(VotingError::Internal {
            message: msg.to_string(),
        })
    }
}

/// Validated, secret-free recipient for a delegation output.
///
/// Raw Orchard receiver bytes do not encode a network, so the explicit network
/// is part of the target's application context.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct VotingHotkeyTarget {
    raw_orchard_address: [u8; 43],
    address_index: u32,
    network: Network,
}

impl VotingHotkeyTarget {
    /// Validates raw Orchard receiver bytes and binds them to a network.
    ///
    /// Version 1 targets always use address index zero.
    ///
    /// # Errors
    ///
    /// Returns [`VotingError::InvalidInput`] when `bytes` is not exactly 43
    /// bytes or is not a valid Orchard raw address encoding.
    pub fn from_raw_orchard_address(bytes: &[u8], network: Network) -> Result<Self, VotingError> {
        let raw_orchard_address: [u8; 43] =
            bytes.try_into().map_err(|_| VotingError::InvalidInput {
                message: format!(
                    "raw_orchard_address must be exactly 43 bytes, got {}",
                    bytes.len()
                ),
            })?;

        orchard::Address::from_raw_address_bytes(&raw_orchard_address)
            .into_option()
            .ok_or_else(|| VotingError::InvalidInput {
                message: "raw_orchard_address is not a valid Orchard address".to_string(),
            })?;

        Ok(Self {
            raw_orchard_address,
            address_index: crate::hotkey::VOTING_HOTKEY_ADDRESS_INDEX,
            network,
        })
    }

    /// Returns the validated 43-byte Orchard raw address.
    pub fn raw_orchard_address(&self) -> &[u8; 43] {
        &self.raw_orchard_address
    }

    /// Returns the fixed version 1 address index.
    pub fn address_index(&self) -> u32 {
        self.address_index
    }

    /// Returns the network context bound to these network-neutral receiver bytes.
    pub fn network(&self) -> Network {
        self.network
    }
}

/// Public delegation target validated for one vote chain and round.
///
/// The fields remain opaque so public secret-free delegation entry points can
/// accept only a target produced by [`crate::wire::VotingHotkeyTargetV1::validate_for`].
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct RoundBoundVotingHotkeyTarget {
    target: VotingHotkeyTarget,
    vote_chain_id: String,
    vote_round_id: [u8; 32],
}

impl RoundBoundVotingHotkeyTarget {
    pub(crate) fn from_validated_parts(
        target: VotingHotkeyTarget,
        vote_chain_id: String,
        vote_round_id: [u8; 32],
    ) -> Self {
        Self {
            target,
            vote_chain_id,
            vote_round_id,
        }
    }

    /// Returns the validated secret-free Orchard target.
    pub fn target(&self) -> VotingHotkeyTarget {
        self.target
    }

    /// Returns the vote chain identifier bound during validation.
    pub fn vote_chain_id(&self) -> &str {
        &self.vote_chain_id
    }

    /// Returns the canonical 32-byte round identifier bound during validation.
    pub fn vote_round_id(&self) -> &[u8; 32] {
        &self.vote_round_id
    }

    /// Rejects use of this target with a different voting round.
    pub(crate) fn validate_round(
        &self,
        round_params: &VotingRoundParams,
    ) -> Result<(), VotingError> {
        let target_round_id = hex::encode(self.vote_round_id);
        if target_round_id != round_params.vote_round_id {
            return Err(VotingError::InvalidInput {
                message: format!(
                    "voting target round does not match delegation round (target {target_round_id}, round {})",
                    round_params.vote_round_id
                ),
            });
        }
        Ok(())
    }
}

/// Voting hotkey material used as the delegation output target and vote signer.
#[derive(PartialEq, Eq)]
pub struct VotingHotkey {
    stored_secret: Zeroizing<Vec<u8>>,
    raw_orchard_address: [u8; 43],
    address_index: u32,
    network: Network,
}

impl VotingHotkey {
    /// Reconstructs a voting hotkey from previously stored hotkey secret bytes.
    ///
    /// `stored_secret` must be material previously returned by
    /// [`VotingHotkey::stored_secret`] after [`crate::hotkey::generate_random_voting_hotkey`].
    /// It is not wallet seed or mnemonic-derived material.
    ///
    /// # Errors
    ///
    /// Returns [`VotingError::InvalidInput`] when `stored_secret` is not the
    /// expected stored hotkey length or cannot produce an Orchard key for
    /// `network`.
    pub fn from_stored_secret(stored_secret: &[u8], network: Network) -> Result<Self, VotingError> {
        crate::hotkey::voting_hotkey_from_stored_secret(stored_secret, network)
    }

    /// Builds a voting hotkey from crate-derived secret material and address bytes.
    pub(crate) fn from_parts(
        stored_secret: Vec<u8>,
        raw_orchard_address: [u8; 43],
        address_index: u32,
        network: Network,
    ) -> Self {
        Self {
            stored_secret: Zeroizing::new(stored_secret),
            raw_orchard_address,
            address_index,
            network,
        }
    }

    /// Returns the opaque hotkey secret that should be stored for later reuse.
    ///
    /// Wallet integrations should treat these bytes as an opaque app-owned
    /// voting hotkey secret, not as wallet seed material. Restoring the same
    /// bytes also reconstructs deterministic local-delegation VAN blindings.
    pub fn stored_secret(&self) -> &[u8] {
        self.stored_secret.as_slice()
    }

    /// Returns the raw Orchard address bytes used as the delegation PCZT output.
    pub fn raw_orchard_address(&self) -> &[u8; 43] {
        &self.raw_orchard_address
    }

    /// Returns the Orchard address index used for governance metadata.
    pub fn address_index(&self) -> u32 {
        self.address_index
    }

    /// Returns the network used to derive this hotkey's Orchard address.
    pub fn network(&self) -> Network {
        self.network
    }

    /// Returns the validated public delegation target without exposing the
    /// voting hotkey secret.
    pub fn delegation_target(&self) -> VotingHotkeyTarget {
        debug_assert_eq!(
            self.address_index,
            crate::hotkey::VOTING_HOTKEY_ADDRESS_INDEX
        );
        VotingHotkeyTarget::from_raw_orchard_address(&self.raw_orchard_address, self.network)
            .expect("VotingHotkey stores a validated Orchard address")
    }
}

impl Clone for VotingHotkey {
    fn clone(&self) -> Self {
        Self::from_parts(
            self.stored_secret.as_slice().to_vec(),
            self.raw_orchard_address,
            self.address_index,
            self.network,
        )
    }
}

impl fmt::Debug for VotingHotkey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("VotingHotkey")
            .field("stored_secret_len", &self.stored_secret.len())
            .field("raw_orchard_address", &self.raw_orchard_address)
            .field("address_index", &self.address_index)
            .field("network", &self.network)
            .finish()
    }
}

/// A shielded voting note from the wallet DB.
///
/// This branch supports Ironwood/V3 note material for NU6.3 voting rounds.
/// `NoteInfo` contains the fields needed for delegation proof construction and
/// governance PCZT building.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NoteInfo {
    /// Extracted note commitment (cmx), recomputed from note parts.
    pub commitment: Vec<u8>,
    /// Nullifier (32 bytes).
    pub nullifier: Vec<u8>,
    /// Note value in zatoshis.
    pub value: u64,
    /// Position in the note commitment tree.
    pub position: u64,
    /// Diversifier bytes (11 bytes).
    pub diversifier: Vec<u8>,
    /// Rho field (32 bytes, LE encoding of pallas::Base).
    pub rho: Vec<u8>,
    /// Random seed (32 bytes).
    pub rseed: Vec<u8>,
    /// Key scope: 0 = external, 1 = internal.
    pub scope: u32,
    /// Unified full viewing key string for this note's account.
    pub ufvk_str: String,
}

impl NoteInfo {
    /// Builds voting note metadata from a shielded note owned by the given UFVK.
    ///
    /// The `orchard` crate represents both Orchard/V2 and Ironwood/V3 notes, but
    /// voting is Ironwood-only: the delegation circuit accepts V3 real notes
    /// exclusively. Non-V3 notes are rejected here rather than at proof time,
    /// because `NoteInfo` does not carry the note version and the mismatch
    /// would otherwise surface only after the governance PCZT has been built
    /// and signed.
    ///
    /// # Errors
    ///
    /// Returns [`VotingError::InvalidInput`] if `ufvk` has no Orchard component
    /// or if `note` is not an Ironwood/V3 note.
    pub fn from_orchard_note<P: consensus::Parameters>(
        note: &orchard::note::Note,
        position: u64,
        scope: Scope,
        ufvk: &UnifiedFullViewingKey,
        network: &P,
    ) -> Result<Self, VotingError> {
        if note.version() != NoteVersion::V3 {
            return Err(VotingError::InvalidInput {
                message: format!(
                    "voting requires Ironwood/V3 notes, got {:?}",
                    note.version()
                ),
            });
        }
        let fvk = ufvk.orchard().ok_or_else(|| VotingError::InvalidInput {
            message: "ufvk has no Orchard component".to_string(),
        })?;
        let nullifier = note.nullifier(fvk);
        let commitment: ExtractedNoteCommitment = note.commitment().into();
        let scope = match scope {
            Scope::External => 0,
            Scope::Internal => 1,
        };

        Ok(Self {
            commitment: commitment.to_bytes().to_vec(),
            nullifier: nullifier.to_bytes().to_vec(),
            value: note.value().inner(),
            position,
            diversifier: note.recipient().diversifier().as_array().to_vec(),
            rho: note.rho().to_bytes().to_vec(),
            rseed: note.rseed().as_bytes().to_vec(),
            scope,
            ufvk_str: crate::backend::encode_full_viewing_key(ufvk, network)?,
        })
    }
}

/// A snapshot-eligible shielded note selected for voting.
///
/// `NoteInfo` is the executable proof input. `NoteRef` keeps wallet/UI metadata
/// beside the same note material so SDKs can display the selected notes.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NoteRef {
    /// Shielded pool label for wallet/UI display, such as `orchard` or `ironwood`.
    pub pool: String,
    pub txid_hex: String,
    pub output_index: u32,
    pub value_zatoshi: u64,
    /// Compatibility field for callers that display individual note rows.
    ///
    /// Voting power is quantized per smart bundle, not per note. This mirrors
    /// `value_zatoshi` so sub-divisor notes remain visible to callers while
    /// [`crate::note_bundling::voting_power`] reports the real bundle-quantized total.
    pub voting_weight_zatoshi: u64,
    pub commitment: Vec<u8>,
    pub nullifier: Vec<u8>,
    pub diversifier: Vec<u8>,
    pub rho: Vec<u8>,
    pub rseed: Vec<u8>,
    pub scope: u32,
    pub ufvk_str: String,
    pub commitment_tree_position: u64,
    pub mined_height: u64,
    pub anchor_height: u64,
}

impl NoteRef {
    /// Converts this wallet-selected note into the core voting note payload.
    pub fn to_voting_note_info(&self) -> NoteInfo {
        NoteInfo {
            commitment: self.commitment.clone(),
            nullifier: self.nullifier.clone(),
            value: self.value_zatoshi,
            position: self.commitment_tree_position,
            diversifier: self.diversifier.clone(),
            rho: self.rho.clone(),
            rseed: self.rseed.clone(),
            scope: self.scope,
            ufvk_str: self.ufvk_str.clone(),
        }
    }
}

/// Spendable notes at a voting snapshot, plus the anchor tree state for proofs.
#[derive(Clone, Debug)]
pub struct SelectedNotes {
    pub notes: Vec<NoteRef>,
    pub snapshot_height: u64,
    pub anchor_tree_state: TreeState,
}

impl SelectedNotes {
    /// Returns deterministic notes in the shape expected by proof APIs.
    pub fn voting_note_infos(&self) -> Vec<NoteInfo> {
        self.notes
            .iter()
            .map(NoteRef::to_voting_note_info)
            .collect()
    }
}

/// Delegation action for Keystone signing.
#[derive(Clone, Debug)]
pub struct DelegationAction {
    pub action_bytes: Vec<u8>,
    pub rk: Vec<u8>,
    /// Governance nullifiers, always padded to [`BUNDLE_NOTE_SLOTS`].
    pub gov_nullifiers: Vec<Vec<u8>>,
    /// 32-byte governance commitment (VAN).
    pub van: Vec<u8>,
    /// 32-byte blinding factor used for VAN (must be persisted for later use).
    pub van_comm_rand: Vec<u8>,
    /// Nullifiers for zero-value padded notes (needed for circuit witness in later steps).
    pub dummy_nullifiers: Vec<Vec<u8>>,
    /// Constrained rho for the signed note (32 bytes). Spec §1.3.4.1.
    pub rho_signed: Vec<u8>,
    /// Extracted note commitments (cmx) for padded dummy notes.
    /// Needed for ZKP witness construction in later steps.
    pub padded_cmx: Vec<Vec<u8>>,
    /// Signed note nullifier (32 bytes). Public input to ZKP #1.
    pub nf_signed: Vec<u8>,
    /// Output note commitment (32 bytes). Public input to ZKP #1.
    pub cmx_new: Vec<u8>,
    /// Spend auth randomizer scalar (32 bytes). Needed for Keystone signing.
    pub alpha: Vec<u8>,
    /// Spend authorization signature over `sighash` (64 bytes), supplied after Keystone signing.
    pub spend_auth_sig: Option<Vec<u8>>,
    /// Signed note rseed (32 bytes). Needed for witness reconstruction.
    pub rseed_signed: Vec<u8>,
    /// Output note rseed (32 bytes). Needed for witness reconstruction.
    pub rseed_output: Vec<u8>,
}

/// Governance PCZT for Keystone signing.
///
/// Contains a serialized PCZT whose governance action belongs to the Ironwood
/// shielded protocol for NU6.3 voting rounds. The PCZT's rk and ZIP-244 sighash
/// are internally consistent, so Keystone's SpendAuth signature will verify
/// against them.
#[derive(Clone, Debug)]
pub struct GovernancePczt {
    /// Serialized PCZT bytes ready for UR-encoding and Keystone signing.
    pub pczt_bytes: Vec<u8>,
    /// Randomized verification key (32 bytes). Extracted from the PCZT spend action.
    pub rk: Vec<u8>,
    /// Spend auth randomizer scalar (32 bytes). Needed for ZKP witness.
    pub alpha: Vec<u8>,
    /// Signed note nullifier (32 bytes). Public input to ZKP #1.
    pub nf_signed: Vec<u8>,
    /// Output note commitment (32 bytes). Public input to ZKP #1.
    pub cmx_new: Vec<u8>,
    /// Governance nullifiers, always padded to [`BUNDLE_NOTE_SLOTS`].
    pub gov_nullifiers: Vec<Vec<u8>>,
    /// 32-byte governance commitment (VAN).
    pub van: Vec<u8>,
    /// 32-byte blinding factor used for VAN (must be persisted for later use).
    pub van_comm_rand: Vec<u8>,
    /// Nullifiers for zero-value padded notes (needed for circuit witness).
    pub dummy_nullifiers: Vec<Vec<u8>>,
    /// Constrained rho for the signed note (32 bytes). Spec §1.3.4.1.
    pub rho_signed: Vec<u8>,
    /// Extracted note commitments (cmx) for padded dummy notes.
    pub padded_cmx: Vec<Vec<u8>>,
    /// Signed note rseed (32 bytes). Needed for witness reconstruction.
    pub rseed_signed: Vec<u8>,
    /// Output note rseed (32 bytes). Needed for witness reconstruction.
    pub rseed_output: Vec<u8>,
    /// Canonical delegation action payload for cosmos chain submission.
    pub action_bytes: Vec<u8>,
    /// Index of the paired governance action whose spend and output produce
    /// `nf_signed`, `rk`, `alpha`, and `cmx_new`.
    /// (Actions are padded/shuffled by the Builder.)
    pub action_index: usize,
    /// Padded note secrets: N_padded * 64 bytes (32 rho + 32 rseed per padded note).
    /// Needed to thread Phase 1 randomness to Phase 2 (ZCA-74 fix).
    pub padded_note_secrets: Vec<(Vec<u8>, Vec<u8>)>,
    /// ZIP-244 sighash extracted from the PCZT (32 bytes).
    /// Both Keystone and non-Keystone paths sign this.
    pub pczt_sighash: Vec<u8>,
    /// Versioned effecting data for reconstructing the Ironwood TX1 sighash.
    /// This contains transaction data only, never PCZT signer metadata.
    pub tx1_effects: Vec<u8>,
}

/// El Gamal ciphertext of a voting share.
///
/// SECURITY: `plaintext_value` and `randomness` are secret client-side fields.
/// Only `c1`, `c2`, and `share_index` may be sent to the helper server.
/// Leaking `randomness` lets the helper recover plaintext shares via
/// `v*G = C2 - r*pk`, breaking voter privacy. Do NOT derive `Serialize`
/// on this struct without skipping these fields. `Debug` is hand-written
/// below to redact the secret fields — do not replace it with a derive.
#[derive(Clone)]
pub struct EncryptedShare {
    pub c1: Vec<u8>,
    pub c2: Vec<u8>,
    pub share_index: u32,
    /// Raw share value. SECRET — must not be sent over the network.
    pub plaintext_value: u64,
    /// El Gamal randomness `r` (32 bytes, LE pallas::Scalar repr).
    /// Deterministically derived from (sk, round_id, proposal_id, van_commitment, share_index)
    /// so the client can re-derive it after a crash. SECRET — must not be sent over the network.
    pub randomness: Vec<u8>,
}

/// Hand-written so `{:?}` (and `Debug` on any enclosing struct, e.g.
/// `VoteCommitmentBundle`) never prints `randomness` or `plaintext_value`.
/// With `randomness` and the public `c2`/`ea_pk`, the share plaintext is
/// recoverable via `v*G = C2 - r*pk`; `plaintext_value` is the plaintext itself.
impl std::fmt::Debug for EncryptedShare {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("EncryptedShare")
            .field("c1", &hex::encode(&self.c1))
            .field("c2", &hex::encode(&self.c2))
            .field("share_index", &self.share_index)
            .field("plaintext_value", &"<redacted>")
            .field("randomness", &"<redacted>")
            .finish()
    }
}

/// Complete vote commitment bundle for submission to vote chain.
#[derive(Clone, Debug)]
pub struct VoteCommitmentBundle {
    pub van_nullifier: Vec<u8>,
    pub vote_authority_note_new: Vec<u8>,
    pub vote_commitment: Vec<u8>,
    pub proposal_id: u32,
    pub proof: Vec<u8>,
    /// Encrypted shares generated by the ZKP #2 builder (16 shares).
    /// These are the exact ciphertexts committed in the vote commitment hash
    /// and must be used for reveal-share payloads.
    pub enc_shares: Vec<EncryptedShare>,
    /// Tree anchor height used for the proof.
    pub anchor_height: u32,
    /// Voting round ID as a canonical Pallas field element encoded in 64
    /// lowercase hex characters.
    pub vote_round_id: String,
    /// Poseidon hash of encrypted share coordinates (canonical 32-byte
    /// little-endian `pallas::Base` representation).
    /// Intermediate value: vote_commitment = H(DOMAIN_VC, voting_round_id, shares_hash, proposal_id, vote_decision).
    pub shares_hash: Vec<u8>,
    /// Per-share blind factors (16 x 32 bytes, LE pallas::Base repr).
    /// Deterministically derived from (sk, round_id, proposal_id, van_commitment, share_index).
    pub share_blinds: Vec<Vec<u8>>,
    /// All 16 pre-computed per-share Poseidon commitments (32 bytes each,
    /// little-endian `pallas::Base` representations).
    /// share_comm_i = Poseidon(blind_i, c1_i_x, c2_i_x, c1_i_y, c2_i_y).
    /// Sent as public inputs to ZKP #3; the helper only needs the primary blind.
    pub share_comms: Vec<Vec<u8>>,
    /// Compressed r_vpk (32 bytes) for sighash computation and signature verification.
    pub r_vpk_bytes: Vec<u8>,
    /// Spend-auth randomizer alpha_v (32 bytes, LE scalar repr).
    /// Needed to sign the TX2 sighash: rsk_v = ask_v.randomize(&alpha_v).
    pub alpha_v: Vec<u8>,
}

/// Wire-safe encrypted share containing only public ciphertext components.
///
/// Before protocol use, `c1` and `c2` are validated as canonical compressed,
/// non-identity Pallas points by [`validate_encrypted_shares`].
///
/// Secrets (`plaintext_value`, `randomness`) are kept inside Rust and never cross the FFI boundary.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct WireEncryptedShare {
    #[serde(with = "crate::wire::serde_base64_bytes")]
    pub c1: Vec<u8>,
    #[serde(with = "crate::wire::serde_base64_bytes")]
    pub c2: Vec<u8>,
    pub share_index: u32,
}

impl From<&EncryptedShare> for WireEncryptedShare {
    fn from(s: &EncryptedShare) -> Self {
        Self {
            c1: s.c1.clone(),
            c2: s.c2.clone(),
            share_index: s.share_index,
        }
    }
}

impl From<EncryptedShare> for WireEncryptedShare {
    fn from(s: EncryptedShare) -> Self {
        Self {
            c1: s.c1,
            c2: s.c2,
            share_index: s.share_index,
        }
    }
}

/// Payload sent to helper server for delegated share submission.
#[derive(Clone, Debug)]
pub struct SharePayload {
    /// Voting round ID as 32 bytes encoded in lowercase hex.
    pub vote_round_id: String,
    pub shares_hash: Vec<u8>,
    pub proposal_id: u32,
    pub vote_decision: u32,
    pub enc_share: WireEncryptedShare,
    pub tree_position: u64,
    /// All encrypted shares (public components only).
    pub all_enc_shares: Vec<WireEncryptedShare>,
    /// All 16 pre-computed per-share Poseidon commitments (32 bytes each).
    /// Provided as public inputs to ZKP #3.
    pub share_comms: Vec<Vec<u8>>,
    /// Blind factor for this specific share (32 bytes, LE pallas::Base repr).
    /// Only the revealed share's blind is needed for ZKP #3.
    pub primary_blind: Vec<u8>,
}

/// Durable helper-delivery and confirmation state for one committed share.
#[derive(Clone, Debug)]
pub struct ShareDelegationRecord {
    /// Stable vote-round identifier.
    pub round_id: String,
    /// Index of the committed vote bundle that owns the share.
    pub bundle_index: u32,
    /// Proposal whose vote commitment contains the share.
    pub proposal_id: u32,
    /// Position of the share within that proposal's commitment.
    pub share_index: u32,
    /// Canonical helper URLs that definitely acknowledged the share.
    pub sent_to_urls: Vec<String>,
    /// Canonical helpers whose acceptance outcome is unknown.
    ///
    /// They do not count toward definite placement. Early replenishment
    /// excludes them, while overdue duplicate-safe recovery may retry them.
    pub ambiguous_urls: Vec<String>,
    /// Helpers whose POST was durably recorded before dispatch but has not yet
    /// reached a definite outcome. After restart these are treated as
    /// outcome-unknown under the same early-versus-overdue retry policy.
    pub attempting_urls: Vec<String>,
    /// Desired number of definite helper placements.
    ///
    /// Zero identifies records created before placement targets were stored;
    /// tracking derives the canonical target from the current helper set.
    pub target_count: u32,
    /// Precomputed 32-byte reveal nullifier used for helper status queries.
    pub nullifier: Vec<u8>,
    /// Whether the configured-helper confirmation quorum was durably observed.
    pub confirmed: bool,
    /// Unix seconds: when the helper should submit the share (0 = immediate).
    pub submit_at: u64,
    /// Unix seconds: when the share was delegated.
    pub created_at: u64,
}

/// Computed signature fields for cast-vote TX submission.
/// Returned by `sign_cast_vote` after ZKP #2 builds the vote commitment bundle.
/// The sighash is computed on-chain from the message fields; the client only
/// needs to provide the signature (which was signed over the same sighash).
#[derive(Clone, Debug)]
pub struct CastVoteSignature {
    /// Spend auth signature over the canonical sighash (64 bytes).
    pub vote_auth_sig: Vec<u8>,
}

/// All fields needed to submit a delegation TX to the chain.
/// Fields from DB (proof, rk, nf_signed, cmx_new, gov_comm, gov_nullifiers,
/// alpha, tx1_effects) plus computed fields (spend_auth_sig, sighash).
#[derive(Clone, Debug)]
pub struct DelegationSubmissionData {
    pub proof: Vec<u8>,
    pub rk: Vec<u8>,
    pub nf_signed: Vec<u8>,
    pub cmx_new: Vec<u8>,
    pub gov_comm: Vec<u8>,
    pub gov_nullifiers: Vec<Vec<u8>>,
    pub alpha: Vec<u8>,
    pub vote_round_id: String,
    /// Spend auth signature over sighash (64 bytes).
    ///
    /// Legacy seed paths compute this from `seed + alpha`; new integrations pass
    /// an externally produced SpendAuth signature.
    pub spend_auth_sig: Vec<u8>,
    /// ZIP-244 sighash extracted from the finalized delegation PCZT (32 bytes).
    pub sighash: Vec<u8>,
    /// Versioned effecting data needed to reconstruct the Ironwood TX1 sighash.
    pub tx1_effects: Vec<u8>,
}

/// Result of real delegation proof generation (ZKP #1).
#[derive(Clone, Debug)]
pub struct DelegationProofResult {
    /// Halo2 proof bytes.
    pub proof: Vec<u8>,
    /// 12 public input field elements, each as 32-byte LE arrays.
    pub public_inputs: Vec<Vec<u8>>,
    /// Signed note nullifier (32 bytes) — the ZKP's nf_signed (v=0 note).
    pub nf_signed: Vec<u8>,
    /// Output note commitment (32 bytes) — the ZKP's cmx_new (v=0 note).
    pub cmx_new: Vec<u8>,
    /// 5 governance nullifiers (each 32 bytes).
    pub gov_nullifiers: Vec<Vec<u8>>,
    /// Governance commitment / VAN (32 bytes).
    pub van_comm: Vec<u8>,
    /// Randomized verification key (32 bytes, compressed).
    pub rk: Vec<u8>,
}

/// Result of pre-fetching PIR-backed IMT non-membership proofs for ZKP #1.
#[derive(Clone, Debug)]
pub struct DelegationPirPrecomputeResult {
    /// Number of nullifier proofs that were already cached for this bundle.
    pub cached_count: u32,
    /// Number of nullifier proofs fetched from the PIR server during this call.
    pub fetched_count: u32,
}

/// Result of the bundle- and round-independent PIR proof precompute
/// ([`crate::precompute::precompute_pir_proofs`]) against the IMT root the connected
/// PIR server currently serves.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PirCachePrecomputeResult {
    /// Number of nullifiers that already had a cached proof under the served root.
    pub cached_count: u32,
    /// Number of proofs fetched from the PIR server during this call.
    pub fetched_count: u32,
    /// IMT root the PIR server served, as 32 little-endian bytes. Every proof
    /// fetched or counted as cached by this call verifies under this root.
    pub served_root: Vec<u8>,
}

/// Per-nullifier outcome of validating the bundle-independent PIR proof cache
/// against an expected IMT root.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PirProofCacheStatus {
    /// A cached proof exists under the expected root and verifies for this nullifier.
    Valid,
    /// Proofs exist for this nullifier, but only under other roots (older or
    /// newer snapshots) — none under the expected root.
    StaleRoot,
    /// No cached proof exists for this nullifier under any root.
    Missing,
    /// A row exists under the expected root but is corrupt: its blobs do not
    /// decode, or the proof fails out-of-circuit verification.
    Invalid,
}

/// One entry of a [`PirCacheValidationReport`], in input order.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PirProofCacheEntry {
    /// The 32-byte nullifier this entry describes.
    pub nullifier: Vec<u8>,
    pub status: PirProofCacheStatus,
    /// Roots other than the expected one that this nullifier has cached proofs
    /// under (32 little-endian bytes each, most recently updated first).
    pub other_roots: Vec<Vec<u8>>,
}

/// Result of the offline validation of cached PIR proofs against an expected
/// IMT root ([`crate::precompute::validate_cached_pir_proofs`]).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PirCacheValidationReport {
    /// One entry per input nullifier: notes first, then extras, duplicates included.
    pub entries: Vec<PirProofCacheEntry>,
    pub valid_count: u32,
    pub stale_root_count: u32,
    pub missing_count: u32,
    pub invalid_count: u32,
}

/// Merkle witness for a note in the selected shielded commitment tree.
#[derive(Clone, Debug)]
pub struct WitnessData {
    pub note_commitment: Vec<u8>,
    pub position: u64,
    pub root: Vec<u8>,
    pub auth_path: Vec<Vec<u8>>,
}

/// Callback for delegation workflow progress events.
pub trait DelegationProgressReporter: Send + Sync {
    fn on_progress(&self, progress: crate::delegate::DelegationProgress);
}

/// Deprecated alias retained for existing SDK integrations.
#[deprecated(note = "use DelegationProgressReporter")]
pub trait DelegationStageReporter: Send + Sync {
    fn on_stage(&self, stage: crate::delegate::DelegationProgress);
}

#[allow(deprecated)]
impl<T> DelegationStageReporter for T
where
    T: DelegationProgressReporter + ?Sized,
{
    fn on_stage(&self, stage: crate::delegate::DelegationProgress) {
        self.on_progress(stage);
    }
}

fn clamp_delegation_progress(
    progress: crate::delegate::DelegationProgress,
) -> crate::delegate::DelegationProgress {
    match progress {
        crate::delegate::DelegationProgress::ProofProgress(value) => {
            crate::delegate::DelegationProgress::ProofProgress(value.clamp(0.0, 1.0))
        }
        progress => progress,
    }
}

/// Delegation progress reporter backed by a closure.
pub struct DelegationProgressBridge<F>
where
    F: Fn(crate::delegate::DelegationProgress) + Send + Sync + 'static,
{
    on_progress: F,
}

impl<F> DelegationProgressBridge<F>
where
    F: Fn(crate::delegate::DelegationProgress) + Send + Sync + 'static,
{
    pub fn new(on_progress: F) -> Self {
        Self { on_progress }
    }
}

impl<F> DelegationProgressReporter for DelegationProgressBridge<F>
where
    F: Fn(crate::delegate::DelegationProgress) + Send + Sync + 'static,
{
    fn on_progress(&self, progress: crate::delegate::DelegationProgress) {
        (self.on_progress)(clamp_delegation_progress(progress));
    }
}

/// Deprecated alias retained for existing SDK integrations.
#[deprecated(note = "use DelegationProgressBridge")]
pub type DelegationStageBridge<F> = DelegationProgressBridge<F>;

impl<T> DelegationProgressReporter for T
where
    T: ProgressReporter + ?Sized,
{
    fn on_progress(&self, progress: crate::delegate::DelegationProgress) {
        if let crate::delegate::DelegationProgress::ProofProgress(value) =
            clamp_delegation_progress(progress)
        {
            self.on_progress(value);
        }
    }
}

/// Callback for cast-vote lifecycle and proof progress stages.
pub trait VoteCommitStageReporter: Send + Sync {
    fn on_stage(&self, stage: crate::vote::VoteCommitStage);
}

fn clamp_vote_commit_stage(stage: crate::vote::VoteCommitStage) -> crate::vote::VoteCommitStage {
    match stage {
        crate::vote::VoteCommitStage::ProofProgress {
            proposal_id,
            bundle_index,
            progress,
        } => crate::vote::VoteCommitStage::ProofProgress {
            proposal_id,
            bundle_index,
            progress: progress.clamp(0.0, 1.0),
        },
        stage => stage,
    }
}

/// Cast-vote stage reporter backed by a closure.
pub struct VoteCommitStageBridge<F>
where
    F: Fn(crate::vote::VoteCommitStage) + Send + Sync + 'static,
{
    on_stage: F,
}

impl<F> VoteCommitStageBridge<F>
where
    F: Fn(crate::vote::VoteCommitStage) + Send + Sync + 'static,
{
    pub fn new(on_stage: F) -> Self {
        Self { on_stage }
    }
}

impl<F> VoteCommitStageReporter for VoteCommitStageBridge<F>
where
    F: Fn(crate::vote::VoteCommitStage) + Send + Sync + 'static,
{
    fn on_stage(&self, stage: crate::vote::VoteCommitStage) {
        (self.on_stage)(clamp_vote_commit_stage(stage));
    }
}

impl<T> VoteCommitStageReporter for T
where
    T: ProgressReporter + ?Sized,
{
    fn on_stage(&self, stage: crate::vote::VoteCommitStage) {
        if let crate::vote::VoteCommitStage::ProofProgress { progress, .. } =
            clamp_vote_commit_stage(stage)
        {
            self.on_progress(progress);
        }
    }
}

/// Callback for proof-generation progress in flows that only report fractions.
pub trait ProgressReporter: Send + Sync {
    fn on_progress(&self, progress: f64);
}

/// No-op progress reporter for contexts where progress isn't observed.
pub struct NoopProgressReporter;

impl ProgressReporter for NoopProgressReporter {
    fn on_progress(&self, _progress: f64) {}
}

// --- Validation helpers ---

pub fn validate_32_bytes(v: &[u8], name: &str) -> Result<(), VotingError> {
    if v.len() != 32 {
        return Err(VotingError::InvalidInput {
            message: format!("{} must be 32 bytes, got {}", name, v.len()),
        });
    }
    Ok(())
}

pub fn validate_share_index(index: u32) -> Result<(), VotingError> {
    if index > 15 {
        return Err(VotingError::InvalidInput {
            message: format!("share_index must be 0..15, got {}", index),
        });
    }
    Ok(())
}

/// Validates that a proposal id is within the vote circuit's on-chain range.
pub fn validate_proposal_id(proposal_id: u32) -> Result<(), VotingError> {
    if !(MIN_PROPOSAL_ID..=MAX_PROPOSAL_ID).contains(&proposal_id) {
        return Err(VotingError::InvalidInput {
            message: format!(
                "proposal_id must be {}..={}, got {}",
                MIN_PROPOSAL_ID, MAX_PROPOSAL_ID, proposal_id
            ),
        });
    }
    Ok(())
}

/// Validates the declared option count for a proposal.
pub fn validate_vote_options(num_options: u32) -> Result<(), VotingError> {
    if !(MIN_VOTE_OPTIONS..=MAX_VOTE_OPTIONS).contains(&num_options) {
        return Err(VotingError::InvalidInput {
            message: format!(
                "num_options must be {}..={}, got {}",
                MIN_VOTE_OPTIONS, MAX_VOTE_OPTIONS, num_options
            ),
        });
    }
    Ok(())
}

/// Validates a zero-indexed vote decision against the proposal option count.
pub fn validate_vote_decision(decision: u32, num_options: u32) -> Result<(), VotingError> {
    validate_vote_options(num_options)?;
    if decision >= num_options {
        return Err(VotingError::InvalidInput {
            message: format!(
                "vote_decision must be in [0, {}), got {}",
                num_options, decision
            ),
        });
    }
    Ok(())
}

pub fn validate_notes(notes: &[NoteInfo]) -> Result<(), VotingError> {
    if notes.is_empty() || notes.len() > BUNDLE_NOTE_SLOTS {
        return Err(VotingError::InvalidInput {
            message: format!(
                "notes must have 1..={BUNDLE_NOTE_SLOTS} entries, got {}",
                notes.len()
            ),
        });
    }
    for (i, note) in notes.iter().enumerate() {
        validate_32_bytes(&note.commitment, &format!("notes[{}].commitment", i))?;
        validate_32_bytes(&note.nullifier, &format!("notes[{}].nullifier", i))?;
    }
    Ok(())
}

pub fn validate_round_params(params: &VotingRoundParams) -> Result<(), VotingError> {
    validate_vote_round_id_hex(&params.vote_round_id)?;
    validate_32_bytes(&params.ea_pk, "ea_pk")?;
    validate_32_bytes(&params.nc_root, "nc_root")?;
    validate_32_bytes(&params.nullifier_imt_root, "nullifier_imt_root")?;
    Ok(())
}

/// Validates a vote chain identifier used by public delegation handoffs.
///
/// Valid identifiers contain 1 to 128 printable non-whitespace ASCII bytes.
pub(crate) fn validate_vote_chain_id(vote_chain_id: &str) -> Result<(), VotingError> {
    if vote_chain_id.is_empty() || vote_chain_id.len() > 128 {
        return Err(VotingError::InvalidInput {
            message: format!(
                "vote_chain_id must be 1 to 128 bytes, got {}",
                vote_chain_id.len()
            ),
        });
    }

    if !vote_chain_id.bytes().all(|byte| byte.is_ascii_graphic()) {
        return Err(VotingError::InvalidInput {
            message: "vote_chain_id must contain only printable ASCII without whitespace"
                .to_string(),
        });
    }

    Ok(())
}

/// Validate a hex-encoded voting round id.
///
/// A valid round id is exactly 32 bytes encoded as lowercase hex, and those
/// bytes must be a canonical little-endian [`pallas::Base`] encoding. This
/// validates the round-id representation accepted by the voting circuits; it
/// does not recompute the on-chain Poseidon preimage for the round id.
pub fn validate_vote_round_id_hex(vote_round_id: &str) -> Result<(), VotingError> {
    if vote_round_id.len() != 64 {
        return Err(VotingError::InvalidInput {
            message: format!(
                "vote_round_id must be 64 lowercase hex characters, got {}",
                vote_round_id.len()
            ),
        });
    }
    if !vote_round_id
        .bytes()
        .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
    {
        return Err(VotingError::InvalidInput {
            message: "vote_round_id must be lowercase hex".to_string(),
        });
    }
    let bytes = hex::decode(vote_round_id).map_err(|e| VotingError::InvalidInput {
        message: format!("vote_round_id is not valid hex: {e}"),
    })?;
    validate_vote_round_id_bytes(&bytes)
}

/// Validate raw voting round-id bytes as a canonical Pallas base-field element.
pub fn validate_vote_round_id_bytes(vote_round_id: &[u8]) -> Result<(), VotingError> {
    let bytes: [u8; 32] = vote_round_id
        .try_into()
        .map_err(|_| VotingError::InvalidInput {
            message: format!(
                "vote_round_id must be 32 bytes, got {}",
                vote_round_id.len()
            ),
        })?;
    Option::<pallas::Base>::from(pallas::Base::from_repr(bytes)).ok_or_else(|| {
        VotingError::InvalidInput {
            message: "vote_round_id is not a canonical Pallas field element".to_string(),
        }
    })?;
    Ok(())
}

/// Validate any number of notes for a round (>0). Checks commitments/nullifiers.
/// Unlike `validate_notes` (which enforces 1-5 per bundle), this allows any count.
pub fn validate_notes_for_round(notes: &[NoteInfo]) -> Result<(), VotingError> {
    if notes.is_empty() {
        return Err(VotingError::InvalidInput {
            message: "notes must not be empty".to_string(),
        });
    }
    for (i, note) in notes.iter().enumerate() {
        validate_32_bytes(&note.commitment, &format!("notes[{}].commitment", i))?;
        validate_32_bytes(&note.nullifier, &format!("notes[{}].nullifier", i))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    mod error_kind;

    use super::*;
    use crate::governance::BALLOT_DIVISOR;
    use orchard::note::{ExtractedNoteCommitment, NoteVersion};
    use orchard::value::NoteValue;
    use voting_crypto_deps::rand::rngs::OsRng;
    use voting_crypto_deps::zip32::{AccountId, Scope};
    use zcash_keys::keys::UnifiedSpendingKey;
    use zcash_protocol::consensus::TEST_NETWORK;

    fn placeholder_tree_state(snapshot_height: u64) -> TreeState {
        TreeState {
            network: "test".to_string(),
            height: snapshot_height,
            hash: String::new(),
            time: 0,
            sapling_tree: String::new(),
            orchard_tree: String::new(),
            ironwood_tree: String::new(),
        }
    }

    #[test]
    fn vote_decision_validation_rejects_invalid_option_counts() {
        assert!(validate_vote_decision(0, MIN_VOTE_OPTIONS).is_ok());
        assert!(validate_vote_decision(MAX_VOTE_OPTIONS - 1, MAX_VOTE_OPTIONS).is_ok());

        assert!(validate_vote_decision(0, MIN_VOTE_OPTIONS - 1).is_err());
        assert!(validate_vote_decision(0, MAX_VOTE_OPTIONS + 1).is_err());
        assert!(validate_vote_decision(2, 2).is_err());
    }

    #[test]
    fn selected_notes_convert_to_voting_note_info() {
        let selected = SelectedNotes {
            notes: vec![NoteRef {
                pool: "orchard".to_string(),
                txid_hex: hex::encode([9u8; 32]),
                output_index: 2,
                value_zatoshi: 13_000_000,
                voting_weight_zatoshi: BALLOT_DIVISOR,
                commitment: vec![1; 32],
                nullifier: vec![2; 32],
                diversifier: vec![3; 11],
                rho: vec![4; 32],
                rseed: vec![5; 32],
                scope: 1,
                ufvk_str: "uviewtest".to_string(),
                commitment_tree_position: 42,
                mined_height: 100,
                anchor_height: 123,
            }],
            snapshot_height: 123,
            anchor_tree_state: placeholder_tree_state(123),
        };

        let infos = selected.voting_note_infos();

        assert_eq!(infos.len(), 1);
        assert_eq!(infos[0].value, 13_000_000);
        assert_eq!(infos[0].position, 42);
        assert_eq!(infos[0].commitment, vec![1; 32]);
        assert_eq!(infos[0].nullifier, vec![2; 32]);
        assert_eq!(infos[0].diversifier, vec![3; 11]);
        assert_eq!(infos[0].rho, vec![4; 32]);
        assert_eq!(infos[0].rseed, vec![5; 32]);
        assert_eq!(infos[0].scope, 1);
        assert_eq!(infos[0].ufvk_str, "uviewtest");
    }

    #[test]
    fn delegation_progress_bridge_forwards_clamped_proof_progress() {
        use std::sync::{Arc, Mutex};

        let seen = Arc::new(Mutex::new(Vec::new()));
        let seen_for_reporter = seen.clone();
        let reporter = DelegationProgressBridge::new(move |progress| {
            seen_for_reporter.lock().unwrap().push(progress);
        });

        reporter.on_progress(crate::delegate::DelegationProgress::PcztBuilding);
        reporter.on_progress(crate::delegate::DelegationProgress::ProofProgress(1.5));

        assert_eq!(
            *seen.lock().unwrap(),
            vec![
                crate::delegate::DelegationProgress::PcztBuilding,
                crate::delegate::DelegationProgress::ProofProgress(1.0),
            ]
        );
    }

    #[test]
    fn vote_commit_stage_bridge_forwards_clamped_proof_progress() {
        use std::sync::{Arc, Mutex};

        let seen = Arc::new(Mutex::new(Vec::new()));
        let seen_for_reporter = seen.clone();
        let reporter = VoteCommitStageBridge::new(move |stage| {
            seen_for_reporter.lock().unwrap().push(stage);
        });

        reporter.on_stage(crate::vote::VoteCommitStage::ProofStarting {
            proposal_id: 1,
            bundle_index: 2,
        });
        reporter.on_stage(crate::vote::VoteCommitStage::ProofProgress {
            proposal_id: 1,
            bundle_index: 2,
            progress: 1.5,
        });

        assert_eq!(
            *seen.lock().unwrap(),
            vec![
                crate::vote::VoteCommitStage::ProofStarting {
                    proposal_id: 1,
                    bundle_index: 2,
                },
                crate::vote::VoteCommitStage::ProofProgress {
                    proposal_id: 1,
                    bundle_index: 2,
                    progress: 1.0,
                },
            ]
        );
    }

    #[test]
    fn from_orchard_note_populates_note_info() {
        let seed = [0x42u8; 32];
        let account = AccountId::try_from(0u32).unwrap();
        let usk = UnifiedSpendingKey::from_seed(&TEST_NETWORK, &seed, account).unwrap();
        let ufvk = usk.to_unified_full_viewing_key();
        let fvk = ufvk.orchard().unwrap().clone();
        let address = fvk.address_at(0u32, Scope::External);

        let mut rng = OsRng;
        let note = test_note(&fvk, address, NoteVersion::V3, &mut rng);

        let note_info =
            NoteInfo::from_orchard_note(&note, 42, Scope::External, &ufvk, &TEST_NETWORK).unwrap();
        let commitment: ExtractedNoteCommitment = note.commitment().into();

        assert_eq!(note_info.commitment, commitment.to_bytes().to_vec());
        assert_eq!(
            note_info.nullifier,
            note.nullifier(&fvk).to_bytes().to_vec()
        );
        assert_eq!(note_info.value, 12_500_000);
        assert_eq!(note_info.position, 42);
        assert_eq!(
            note_info.diversifier,
            note.recipient().diversifier().as_array().to_vec()
        );
        assert_eq!(note_info.rho, note.rho().to_bytes().to_vec());
        assert_eq!(note_info.rseed, note.rseed().as_bytes().to_vec());
        assert_eq!(note_info.scope, 0);
        assert_eq!(
            note_info.ufvk_str,
            crate::backend::encode_full_viewing_key(&ufvk, &TEST_NETWORK).unwrap()
        );
    }

    #[test]
    fn from_orchard_note_rejects_non_ironwood_notes() {
        let seed = [0x42u8; 32];
        let account = AccountId::try_from(0u32).unwrap();
        let usk = UnifiedSpendingKey::from_seed(&TEST_NETWORK, &seed, account).unwrap();
        let ufvk = usk.to_unified_full_viewing_key();
        let fvk = ufvk.orchard().unwrap().clone();
        let address = fvk.address_at(0u32, Scope::External);

        let mut rng = OsRng;
        let note = test_note(&fvk, address, NoteVersion::V2, &mut rng);

        let err = NoteInfo::from_orchard_note(&note, 42, Scope::External, &ufvk, &TEST_NETWORK)
            .expect_err("Orchard/V2 notes are not eligible for voting");

        assert!(
            err.to_string().contains("requires Ironwood/V3 notes"),
            "{err}"
        );
    }

    fn test_note(
        fvk: &orchard::keys::FullViewingKey,
        address: orchard::Address,
        version: NoteVersion,
        rng: &mut OsRng,
    ) -> orchard::Note {
        let (_, _, parent_note) = voting_crypto_deps::dummy_note(&mut *rng, None, NoteVersion::V2);
        voting_crypto_deps::new_note(
            address,
            NoteValue::from_raw(12_500_000),
            voting_crypto_deps::rho_from_nullifier(parent_note.nullifier(fvk)),
            version,
            rng,
        )
    }

    #[test]
    fn validate_vote_round_id_accepts_canonical_lowercase_hex() {
        assert!(validate_vote_round_id_hex(&"01".repeat(32)).is_ok());
    }

    #[test]
    fn validate_vote_round_id_rejects_non_canonical_field_encoding() {
        assert!(validate_vote_round_id_hex(&"ff".repeat(32)).is_err());
    }

    #[test]
    fn validate_vote_round_id_rejects_uppercase_hex() {
        assert!(validate_vote_round_id_hex(&"AA".repeat(32)).is_err());
    }

    fn encrypted_share(c1: pallas::Point, c2: pallas::Point) -> WireEncryptedShare {
        WireEncryptedShare {
            c1: c1.to_bytes().to_vec(),
            c2: c2.to_bytes().to_vec(),
            share_index: 0,
        }
    }

    #[test]
    fn encrypted_share_validation_accepts_nonidentity_pallas_points() {
        let share = encrypted_share(
            pallas::Point::generator(),
            pallas::Point::generator() * pallas::Scalar::from(2),
        );

        assert!(validate_encrypted_shares(&[share]).is_ok());
    }

    #[test]
    fn encrypted_share_validation_rejects_malformed_points() {
        let valid = pallas::Point::generator();
        for (c1, c2) in [
            (vec![0xff; 32], valid.to_bytes().to_vec()),
            (valid.to_bytes().to_vec(), vec![0xff; 32]),
        ] {
            let share = WireEncryptedShare {
                c1,
                c2,
                share_index: 0,
            };
            assert!(validate_encrypted_shares(&[share]).is_err());
        }
    }

    #[test]
    fn encrypted_share_validation_rejects_identity_points() {
        let identity = pallas::Point::identity();
        let valid = pallas::Point::generator();
        for share in [
            encrypted_share(identity, valid),
            encrypted_share(valid, identity),
        ] {
            let error = validate_encrypted_shares(&[share]).unwrap_err();
            assert!(error.to_string().contains("identity point"), "{error}");
        }
    }

    #[test]
    fn voting_hotkey_exposes_validated_secret_free_target() {
        let hotkey = VotingHotkey::from_stored_secret(&[0xAB; 64], Network::Regtest).unwrap();

        let target = hotkey.delegation_target();
        let reconstructed = VotingHotkeyTarget::from_raw_orchard_address(
            hotkey.raw_orchard_address(),
            Network::Regtest,
        )
        .unwrap();

        assert_eq!(target, reconstructed);
        assert_eq!(target.raw_orchard_address(), hotkey.raw_orchard_address());
        assert_eq!(target.address_index(), 0);
        assert_eq!(target.network(), Network::Regtest);
    }

    #[test]
    fn voting_hotkey_target_rejects_wrong_length_and_invalid_address() {
        let short =
            VotingHotkeyTarget::from_raw_orchard_address(&[0u8; 42], Network::Testnet).unwrap_err();
        assert!(short
            .to_string()
            .contains("raw_orchard_address must be exactly 43 bytes"));

        let long =
            VotingHotkeyTarget::from_raw_orchard_address(&[0u8; 44], Network::Testnet).unwrap_err();
        assert!(long
            .to_string()
            .contains("raw_orchard_address must be exactly 43 bytes"));

        let invalid = VotingHotkeyTarget::from_raw_orchard_address(&[0xFF; 43], Network::Testnet)
            .unwrap_err();
        assert!(invalid
            .to_string()
            .contains("raw_orchard_address is not a valid Orchard address"));
    }

    #[test]
    fn voting_hotkey_target_binds_explicit_network_context() {
        let hotkey = VotingHotkey::from_stored_secret(&[0xAB; 64], Network::Testnet).unwrap();
        let testnet = hotkey.delegation_target();
        let mainnet = VotingHotkeyTarget::from_raw_orchard_address(
            hotkey.raw_orchard_address(),
            Network::Mainnet,
        )
        .unwrap();

        assert_eq!(testnet.raw_orchard_address(), mainnet.raw_orchard_address());
        assert_ne!(testnet, mainnet);
    }

    #[test]
    fn vote_chain_id_requires_printable_non_whitespace_ascii() {
        assert!(validate_vote_chain_id("!").is_ok());
        assert!(validate_vote_chain_id(&"~".repeat(128)).is_ok());

        for invalid in [
            String::new(),
            "x".repeat(129),
            "chain id".to_string(),
            "chain\n".to_string(),
            "chaîn".to_string(),
        ] {
            assert!(validate_vote_chain_id(&invalid).is_err(), "{invalid:?}");
        }
    }
}

/// Validates encrypted-share indexes and compressed Pallas ciphertext points.
///
/// Both ciphertext components must use canonical encodings of non-identity
/// points because the reveal protocol binds their affine x and y coordinates.
pub fn validate_encrypted_shares(shares: &[WireEncryptedShare]) -> Result<(), VotingError> {
    for (i, share) in shares.iter().enumerate() {
        validate_encrypted_share_point(&share.c1, &format!("enc_shares[{i}].c1"))?;
        validate_encrypted_share_point(&share.c2, &format!("enc_shares[{i}].c2"))?;
        validate_share_index(share.share_index)?;
    }
    Ok(())
}

fn validate_encrypted_share_point(bytes: &[u8], field: &str) -> Result<(), VotingError> {
    let encoded: [u8; 32] = bytes.try_into().map_err(|_| VotingError::InvalidInput {
        message: format!("{field} must be 32 bytes, got {}", bytes.len()),
    })?;
    let point =
        Option::<pallas::Point>::from(pallas::Point::from_bytes(&encoded)).ok_or_else(|| {
            VotingError::InvalidInput {
                message: format!("{field} is not a valid compressed Pallas point"),
            }
        })?;
    if bool::from(point.is_identity()) {
        return Err(VotingError::InvalidInput {
            message: format!("{field} must not be the identity point"),
        });
    }
    Ok(())
}
