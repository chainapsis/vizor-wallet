//! Metadata-only voting projection from one persisted SDK setup snapshot.
//!
//! This does not admit governance or verify a signing response. The native
//! owner must still bind the account, round, hotkey and lifecycle, and shared
//! core must verify the exact decorated request/response before application.
//! Owned fields and wire buffers clear on drop. Upstream PCZT/SDK allocations
//! do not zeroize; residual private data in the native heap remains possible.

use pczt::roles::updater::Updater;
use vizor_vault_core::governance::{
    context_key, GovernanceBindings, GovernanceContext, PaddingOpening, RealNoteOpening, NOTE_SLOTS,
};
use vizor_vault_core::MAX_PCZT_BYTES;
use zcash_voting::{
    backend::orchard::keys::FullViewingKey,
    delegate::{KeystoneSigningRequest, PreparedDelegationBundle},
    storage::{queries, VotingDb},
    VotingError,
};
use zeroize::{Zeroize, Zeroizing};

use super::governance_original::{MappedVotingOriginal, RetainedVotingOriginal};

/// The shared value type deliberately has no opening-bearing Debug output.
/// Clears only the fields owned by this scoped value, including on rejection.
/// It cannot erase the upstream PCZT/role/SDK copies described above.
struct ScopedContext(GovernanceContext);

impl Drop for ScopedContext {
    fn drop(&mut self) {
        self.0.round_id.zeroize();
        self.0.round_name.zeroize();
        self.0.snapshot_height.zeroize();
        for note in &mut self.0.real_notes {
            note.scope.zeroize();
            note.diversifier.zeroize();
            note.value_zat.zeroize();
            note.rho.zeroize();
            note.rseed.zeroize();
        }
        for note in &mut self.0.padding {
            note.rho.zeroize();
            note.rseed.zeroize();
        }
        self.0.van_blinding.zeroize();
    }
}

/// Derived wallet facts are private too; this guard owns their fixed arrays.
struct ScopedBindings(GovernanceBindings);

impl Drop for ScopedBindings {
    fn drop(&mut self) {
        self.0.raw_value_zat.zeroize();
        self.0.ballots.zeroize();
        self.0.delegated_value_zat.zeroize();
        self.0.commitments.zeroize();
        self.0.nullifiers.zeroize();
        self.0.van.zeroize();
        self.0.rho.zeroize();
    }
}

fn invalid_context() -> VotingError {
    VotingError::InvalidInput {
        message: "Could not prepare voting signing. Return to the review and try again.".into(),
    }
}

fn fixed<const N: usize>(bytes: &[u8]) -> Result<[u8; N], VotingError> {
    bytes.try_into().map_err(|_| invalid_context())
}

/// Only native SDK-produced values belong here; none are caller UI assertions.
/// The original padding is read, never generated or repaired to fit a PCZT.
pub(crate) fn capture_and_decorate(
    db: &VotingDb,
    wallet_id: &str,
    prepared: &PreparedDelegationBundle,
    producer: &KeystoneSigningRequest,
    fvk: &FullViewingKey,
    hotkey: &[u8; 43],
) -> Result<MappedVotingOriginal, VotingError> {
    let notes = &prepared.bundle_note_infos;
    if prepared.round_id.len() != 64
        || prepared.round_name.len() > vizor_vault_core::governance::MAX_ROUND_NAME_BYTES
        || !(1..=NOTE_SLOTS).contains(&notes.len())
        || prepared.bundle_index != producer.bundle_index
        || prepared.layout.bundle_count != producer.bundle_count
        || prepared.layout.eligible_weight != producer.eligible_weight_zatoshi
        || !matches!(
            prepared.network,
            zcash_voting::Network::Mainnet | zcash_voting::Network::Testnet
        )
        || wallet_id.is_empty()
        || db.wallet_id() != wallet_id
    {
        return Err(invalid_context());
    }
    let retained = RetainedVotingOriginal::capture(producer).map_err(|_| invalid_context())?;
    let pczt = pczt::Pczt::parse(retained.signer_view()).map_err(|_| invalid_context())?;
    if pczt.ironwood().actions()[0].output().recipient() != &Some(*hotkey) {
        return Err(invalid_context());
    }
    let mut context = ScopedContext(GovernanceContext {
        round_id: fixed(&hex::decode(&prepared.round_id).map_err(|_| invalid_context())?)?,
        round_name: prepared.round_name.clone(),
        snapshot_height: prepared
            .round_params
            .snapshot_height
            .try_into()
            .map_err(|_| invalid_context())?,
        real_notes: Vec::with_capacity(NOTE_SLOTS),
        padding: Vec::with_capacity(NOTE_SLOTS - notes.len()),
        van_blinding: [0; 32],
    });
    for note in notes {
        context.0.real_notes.push(RealNoteOpening {
            scope: note.scope.try_into().map_err(|_| invalid_context())?,
            diversifier: fixed(&note.diversifier)?,
            value_zat: note.value,
            rho: fixed(&note.rho)?,
            rseed: fixed(&note.rseed)?,
        });
    }
    let mut conn = db.conn();
    let tx = conn.transaction()?;
    let id = &prepared.round_id;
    let index = prepared.bundle_index;
    // Establish read locks on both tables through direct typed SQLite calls
    // before using SDK query helpers that wrap some SQLite errors as InvalidInput.
    // Their later reads use these same pinned tables in this read transaction.
    let bounded_round: bool = tx.query_row(
        "SELECT length(round_id) = 64 AND length(network) <= 8 \
         AND snapshot_height BETWEEN 0 AND 4294967295 \
         AND length(ea_pk) = 32 AND length(nc_root) = 32 \
         AND length(nullifier_imt_root) = 32 FROM rounds \
         WHERE round_id = ?1 AND wallet_id = ?2",
        rusqlite::params![id, wallet_id],
        |row| row.get(0),
    )?;
    if !bounded_round {
        return Err(invalid_context());
    }
    // The shared SDK has a legacy position-only carve-out. This unreleased
    // adapter requires current complete note identities instead.
    let bounded_setup: bool = tx.query_row(
        "SELECT length(note_identity_hashes_blob) = ?4 \
             AND length(note_positions_blob) = ?5 \
             AND length(padded_note_secrets) = ?6 \
             AND length(padded_note_data) = ?7 \
             AND length(van_comm_rand) = 32 AND length(rho_signed) = 32 \
             AND length(gov_comm) = 32 AND length(pczt_sighash) = 32 \
             AND length(rk) = 32 AND length(delegation_pczt) BETWEEN 1 AND ?8 \
             FROM bundles \
             WHERE round_id = ?1 AND wallet_id = ?2 AND bundle_index = ?3",
        rusqlite::params![
            id,
            wallet_id,
            index,
            notes.len() * 32,
            notes.len() * 8,
            (NOTE_SLOTS - notes.len()) * 64,
            (NOTE_SLOTS - notes.len()) * 32,
            MAX_PCZT_BYTES
        ],
        |row| row.get(0),
    )?;
    if !bounded_setup {
        return Err(invalid_context());
    }
    let (params, network) = queries::load_round_params_with_network(&tx, id, wallet_id)?;
    let expected = &prepared.round_params;
    if params.vote_round_id != *id
        || params.vote_round_id != expected.vote_round_id
        || params.snapshot_height != expected.snapshot_height
        || params.ea_pk != expected.ea_pk
        || params.nc_root != expected.nc_root
        || params.nullifier_imt_root != expected.nullifier_imt_root
        || network != prepared.network
        || queries::get_bundle_count(&tx, id, wallet_id)? != producer.bundle_count
    {
        return Err(invalid_context());
    }
    queries::require_bundle_notes(&tx, id, wallet_id, index, notes)?;
    let (stored_pczt, stored_sighash, stored_rk): (
        Zeroizing<Vec<u8>>,
        Zeroizing<Vec<u8>>,
        Zeroizing<Vec<u8>>,
    ) = tx.query_row(
        "SELECT delegation_pczt, pczt_sighash, rk FROM bundles \
             WHERE round_id = ?1 AND wallet_id = ?2 AND bundle_index = ?3",
        rusqlite::params![id, wallet_id, index],
        |row| {
            Ok((
                Zeroizing::new(row.get(0)?),
                Zeroizing::new(row.get(1)?),
                Zeroizing::new(row.get(2)?),
            ))
        },
    )?;
    if stored_pczt.as_slice() != producer.pczt_bytes
        || stored_sighash.as_slice() != producer.pczt_sighash.as_slice()
        || stored_rk.as_slice() != producer.rk.as_slice()
    {
        return Err(invalid_context());
    }
    let padding = Zeroizing::new(queries::load_padded_note_secrets(
        &tx, id, wallet_id, index,
    )?);
    if padding.len() != NOTE_SLOTS - notes.len() {
        return Err(invalid_context());
    }
    for (rho, rseed) in padding.iter() {
        context.0.padding.push(PaddingOpening {
            rho: fixed(rho)?,
            rseed: fixed(rseed)?,
        });
    }
    let blind = Zeroizing::new(queries::load_van_comm_rand(&tx, id, wallet_id, index)?);
    context.0.van_blinding = fixed(&blind)?;
    // Cross the wallet/Vault version boundary using the canonical viewing key encoding.
    let vault_fvk = vault_orchard::keys::FullViewingKey::from_bytes(&fvk.to_bytes())
        .ok_or_else(invalid_context)?;
    let bindings = ScopedBindings(
        context
            .0
            .derive_bindings(&vault_fvk, hotkey)
            .map_err(|_| invalid_context())?,
    );
    let stored_padding = Zeroizing::new(queries::load_padded_cmx(&tx, id, wallet_id, index)?);
    let stored_rho = Zeroizing::new(queries::load_rho_signed(&tx, id, wallet_id, index)?);
    let stored_van: Zeroizing<Vec<u8>> = tx.query_row(
        "SELECT gov_comm FROM bundles \
             WHERE round_id = ?1 AND wallet_id = ?2 AND bundle_index = ?3",
        rusqlite::params![id, wallet_id, index],
        |row| row.get(0).map(Zeroizing::new),
    )?;
    if stored_padding.len() != context.0.padding.len()
        || stored_padding
            .iter()
            .zip(&bindings.0.commitments[notes.len()..])
            .any(|(stored, derived)| stored.as_slice() != derived)
        || notes.iter().enumerate().any(|(i, note)| {
            note.commitment.as_slice() != bindings.0.commitments[i]
                || note.nullifier.as_slice() != bindings.0.nullifiers[i]
        })
        || stored_rho.as_slice() != bindings.0.rho
        || stored_van.as_slice() != bindings.0.van
        || producer.delegated_weight_zatoshi != bindings.0.delegated_value_zat
        || producer.display_memo
            != zcash_voting::delegate::display_memo(&context.0.round_name, bindings.0.raw_value_zat)
    {
        return Err(invalid_context());
    }
    let bytes = Zeroizing::new(context.0.encode().map_err(|_| invalid_context())?);
    let decorated = Zeroizing::new(
        Updater::new(pczt)
            .update_global_with(|mut global| {
                global.set_proprietary(context_key().into(), bytes.to_vec())
            })
            .finish()
            .serialize()
            .map_err(|_| invalid_context())?,
    );
    // A read transaction cannot publish signatures or change the setup.
    tx.rollback()?;
    retained
        .bind_decoration(&decorated)
        .map_err(|_| invalid_context())
}
