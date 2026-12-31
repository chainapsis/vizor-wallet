//! Vizor streams its own block ranges and routes public requests individually.
//! Keep the checks at those boundaries in sync with wallet-libraries' private
//! sync/payloads.rs and pq_shielded/hybrid_ironwood.rs checks.
use orchard::bundle::opaque_payloads::OPAQUE_PAYLOAD_LEN;
use std::collections::HashSet;
use tonic::Status;
use zcash_client_backend::proto::compact_formats::{CompactBlock, CompactOrchardAction, CompactTx};
use zcash_note_encryption::COMPACT_NOTE_SIZE;
use zcash_primitives::transaction::{v7::ironwood_joinsplit::OutputRef, Transaction};
use zcash_protocol::consensus::TxIndex;

fn valid_payloads(tx: &CompactTx) -> bool {
    let payloads = &tx.ironwood_opaque_payloads;
    match tx.ironwood_bundle_variant {
        0 => payloads.is_empty(),
        1 => {
            !tx.ironwood_actions.is_empty()
                && tx.ironwood_actions.len() == payloads.len()
                && payloads.iter().all(|p| p.len() == OPAQUE_PAYLOAD_LEN)
        }
        _ => false,
    }
}

pub(crate) fn validate_block(block: &CompactBlock) -> Result<(), Status> {
    if !block.ironwood_opaque_payloads_included {
        return Err(Status::data_loss(
            "Missing Ironwood payload coverage marker",
        ));
    }
    if block.header.is_empty() {
        if block.hash.len() != 32 || block.prev_hash.len() != 32 {
            return Err(Status::data_loss("Invalid compact block hash"));
        }
    } else if block.header().is_none() {
        return Err(Status::data_loss("Invalid compact block header"));
    }

    let mut ids = HashSet::new();
    let mut previous = None;
    for tx in &block.vtx {
        if tx.txid.len() != 32
            || !ids.insert(&tx.txid)
            || TxIndex::try_from(tx.index).is_err()
            || previous.is_some_and(|prior| tx.index <= prior)
        {
            return Err(Status::data_loss("Invalid compact transaction order or ID"));
        }
        previous = Some(tx.index);
        if !valid_payloads(tx) {
            return Err(Status::data_loss("Incomplete Ironwood JoinSplit payloads"));
        }
    }
    Ok(())
}

pub(crate) fn is_compact_form(compact: &CompactTx, transaction: &Transaction) -> bool {
    let outputs = || {
        let bundle = transaction.ironwood_joinsplits().into_iter();
        bundle.flat_map(|bundle| bundle.outputs())
    };
    let same = |(item, action): (OutputRef<'_>, &CompactOrchardAction)| {
        let output = item.output;
        action.nullifier == item.rho.to_bytes()
            && action.cmx == output.cmx().to_bytes()
            && action.ephemeral_key == output.ephemeral_key().0
            && output.enc_ciphertext().starts_with(&action.ciphertext)
            && action.ciphertext.len() == COMPACT_NOTE_SIZE
    };
    // The nullifiers that no output is paired with.
    let spends = || {
        let bundle = transaction.ironwood_joinsplits().into_iter();
        let joinsplits = bundle.flat_map(|bundle| bundle.joinsplits());
        joinsplits.flat_map(|j| j.nullifiers.iter().skip(j.outputs.len()))
    };
    let listed = compact.ironwood_spend_nullifiers.iter();
    let mut actions = compact.ironwood_actions.iter();
    compact.txid == transaction.txid().as_ref()
        && compact.ironwood_bundle_variant == 1
        && transaction.ironwood_joinsplits().is_some()
        && outputs()
            .map(|item| item.payload.as_bytes())
            .eq(compact.ironwood_opaque_payloads.iter().map(Vec::as_slice))
        && transaction
            .ironwood_bundle()
            .into_iter()
            .flat_map(|bundle| bundle.actions())
            .all(|action| actions.next() == Some(&CompactOrchardAction::from(action)))
        && spends()
            .map(|nf| nf.to_bytes().to_vec())
            .eq(listed.cloned())
        && outputs().count() == actions.len()
        && outputs().zip(actions).all(same)
}
