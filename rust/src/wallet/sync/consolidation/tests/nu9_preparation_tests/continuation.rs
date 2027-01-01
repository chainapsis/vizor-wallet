//! Scan real consolidation transactions between approvals. Tests sign the first
//! batch locally to exercise the same wallet spend records used after hardware
//! signing, without depending on a connected device.
use super::*;
use incrementalmerkletree::frontier::Frontier;
use orchard::{note::ExtractedNoteCommitment, tree::MerkleHashOrchard};
use zcash_client_backend::{
    data_api::{
        chain::{scan_cached_blocks, ChainState},
        WalletWrite,
    },
    proto::compact_formats::{ChainMetadata, CompactBlock, CompactTx},
};
use zcash_primitives::block::BlockHash;

pub(super) fn confirm(db: &mut WalletDatabase, mut initial: AuthoritativeSpendableNotes, txid: TxId) {
    let frontier = |notes: &mut Vec<ReceivedNote<ReceivedNoteId, orchard::Note>>| {
        notes.sort_by_key(|n| n.note_commitment_tree_position());
        let mut tree = Frontier::empty();
        for note in notes {
            let cmx = ExtractedNoteCommitment::from(note.note().commitment());
            assert!(tree.append(MerkleHashOrchard::from_cmx(&cmx)));
        }
        tree
    };
    let mut last_hash = [0u8; 32];
    last_hash[0] = 15;
    let prior = ChainState::new(
        15.into(),
        BlockHash(last_hash),
        Frontier::empty(),
        frontier(&mut initial.orchard),
        frontier(&mut initial.ironwood),
    );
    let tx = db.get_transaction(txid).unwrap().unwrap();
    let mined = CompactTx {
        txid: txid.as_ref().to_vec(),
        actions: tx
            .orchard_bundle()
            .into_iter()
            .flat_map(|b| b.actions().iter())
            .map(Into::into)
            .collect(),
        ironwood_actions: tx
            .ironwood_bundle()
            .into_iter()
            .flat_map(|b| b.actions().iter())
            .map(Into::into)
            .collect(),
        ..Default::default()
    };
    let blocks = (16..=17u32)
        .map(|height| {
            let prev_hash = last_hash.to_vec();
            last_hash[0] = height as u8;
            CompactBlock {
                height: height.into(),
                hash: last_hash.to_vec(),
                prev_hash,
                time: 1_700_000_000 + height * 75,
                vtx: if height == 16 {
                    vec![mined.clone()]
                } else {
                    vec![]
                },
                chain_metadata: Some(ChainMetadata {
                    orchard_commitment_tree_size: (initial.orchard.len() + mined.actions.len())
                        as u32,
                    ironwood_commitment_tree_size: (initial.ironwood.len()
                        + mined.ironwood_actions.len())
                        as u32,
                    ..Default::default()
                }),
                ..Default::default()
            }
        })
        .collect();
    db.update_chain_tip(17.into()).unwrap();
    scan_cached_blocks(
        &WalletNetwork::Regtest,
        &VecBlockSource(blocks),
        db,
        16.into(),
        &prior,
        2,
    )
    .unwrap();
}

#[test]
fn nu9_continues_after_reviewed_change_becomes_spendable() {
    let network = activate_nu8();
    // Each first output is smaller than every remaining original. Including
    // it would replace an approved input as well as inflate the note count.
    let ironwood = [[35_000; 16].as_slice(), &[1_000_000; 20]].concat();
    let orchard = [[60_000; 15].as_slice(), &[1_000_000; 20]].concat();
    for (o, i, first_count, last_fee) in [
        (&[][..], ironwood.as_slice(), 16, 15_000),
        (orchard.as_slice(), &[][..], 15, 16_000),
    ] {
        let (_dir, path, account, seed, _) = seed_regtest_wallet(o, i, Some(HardwareSignerKind::Ledger));
        let id = parse_account_uuid(&account).unwrap();
        let (status, tokens) = get_nu9_preparation_status(&path, network, &account)
            .unwrap()
            .unwrap();
        assert_eq!((tokens.len(), status.target_notes_max), (2, 7));
        let target = Some(status.target_notes_max);
        let mut db = open_wallet_db(&path, network).unwrap();
        let read = |db: &WalletDatabase| {
            query_authoritative_consolidation_notes(db, &path, network, id).unwrap()
        };
        let initial = read(&db);
        let (txid, first) = create_and_store_consolidation_tx(
            &path,
            network,
            &account,
            seed,
            regtest_network(15),
            0,
            target,
            Some(&tokens),
        )
        .unwrap();
        assert_eq!(first.inputs_count, first_count);
        let approve =
            |db: &WalletDatabase, notes: &mut AuthoritativeSpendableNotes, suffix: &[String]| {
                nu9_preparation::approved_batches(db, &path, network, id, notes, 1, target, suffix)
            };
        let pending = approve(&db, &mut read(&db), &tokens[1..]).unwrap();
        confirm(&mut db, initial, txid);
        let mut confirmed = read(&db);
        assert_eq!(confirmed.orchard.len() + confirmed.ironwood.len(), 21);
        assert!(confirmed
            .orchard
            .iter()
            .chain(&confirmed.ironwood)
            .any(|n| n.txid() == &txid));
        let remaining = approve(&db, &mut confirmed, &tokens[1..]).unwrap();
        assert_eq!(remaining[0].plan, pending[0].plan);
        assert_eq!(remaining[0].plan.input_indices.len(), 15);
        assert_eq!(confirmed.orchard.len() + confirmed.ironwood.len(), 20);
        assert!(confirmed
            .orchard
            .iter()
            .chain(&confirmed.ironwood)
            .all(|n| n.txid() != &txid));

        // A different transaction with an equal-valued output cannot stand
        // in for the approved one, even if it is also internal change.
        for scope in [zip32::Scope::External, zip32::Scope::Internal] {
            let mut other = read(&db);
            let change = other
                .orchard
                .iter_mut()
                .chain(&mut other.ironwood)
                .find(|n| n.txid() == &txid)
                .unwrap();
            *change = ReceivedNote::from_parts(
                *change.internal_note_id(),
                TxId::from_bytes([0x77; 32]),
                change.output_index(),
                *change.note(),
                scope,
                change.note_commitment_tree_position(),
                change.mined_height(),
                change.max_shielding_input_height(),
            );
            assert!(approve(&db, &mut other, &tokens[1..]).is_err());
        }
        // Losing an original while gaining the earlier output cannot cancel out.
        if o.is_empty() {
            confirmed.ironwood.remove(0);
        } else {
            confirmed.orchard.remove(0);
        }
        assert!(approve(&db, &mut confirmed, &tokens[1..]).is_err());

        // The same proposal path used by Ledger and Vault must continue
        // with exactly five untouched originals and two projected outputs.
        let last = propose_consolidation_batch_at_live_tip(
            &path,
            network,
            &account,
            "last",
            1,
            target,
            Some(&tokens[1..]),
            Some(regtest_network(17)),
        )
        .unwrap();
        assert_eq!((last.inputs_count, last.fee_zatoshi), (15, last_fee));
        assert_eq!(last.remaining_spendable_note_count, 5);
        assert!(!last.needs_more_batches && !last.needs_more_after_confirmation);
        crate::wallet::sync::pczt::discard_proposal(last.proposal_id, "last").unwrap();

        let round = prepare_keystone_consolidation_round_at_live_tip(
            &path,
            network,
            &account,
            regtest_network(17),
            1,
            target,
            400,
            Some(&tokens[1..]),
        )
        .unwrap();
        assert_eq!(round.remaining_spendable_note_count, 5);
        assert_eq!(
            (round.total_inputs_count, round.total_fee_zatoshi),
            (15, last_fee)
        );
        assert!(!round.needs_more_rounds);
        discard_keystone_consolidation_round(&round.request_id).unwrap();
    }
}

#[test]
fn nu9_continues_when_only_the_second_output_has_confirmed() {
    let network = activate_nu8();
    let (_dir, path, account, seed, _) =
        seed_regtest_wallet(&[], &[400_000; 52], Some(HardwareSignerKind::Ledger));
    let id = parse_account_uuid(&account).unwrap();
    let (status, tokens) = get_nu9_preparation_status(&path, network, &account)
        .unwrap()
        .unwrap();
    assert_eq!(tokens.len(), 3);
    let target = Some(status.target_notes_max);
    let mut db = open_wallet_db(&path, network).unwrap();
    let read = |db: &WalletDatabase| {
        query_authoritative_consolidation_notes(db, &path, network, id).unwrap()
    };
    let initial = read(&db);
    let mut mined = None;
    for prior in 0..2 {
        let (txid, _) = create_and_store_consolidation_tx(
            &path,
            network,
            &account,
            SecretVec::new(seed.expose_secret().clone()),
            regtest_network(15),
            prior,
            target,
            Some(&tokens[prior as usize..]),
        )
        .unwrap();
        mined = Some(txid);
    }
    confirm(&mut db, initial, mined.unwrap());
    let mut notes = read(&db);
    assert_eq!(notes.ironwood.len(), 21);
    let last = nu9_preparation::approved_batches(
        &db,
        &path,
        network,
        id,
        &mut notes,
        2,
        target,
        &tokens[2..],
    )
    .unwrap();
    assert_eq!(notes.ironwood.len(), 20);
    assert_eq!(last[0].plan.input_indices.len(), 16);

    // Changing the previous input commitments must invalidate the suffix
    // even if the output being checked is the other one.
    let mut altered = hex::decode(&tokens[2]).unwrap();
    let first = altered.len() - 64;
    altered[first] ^= 1;
    for invalid in [hex::encode(&altered), hex::encode(&altered[..first])] {
        assert!(nu9_preparation::approved_batches(
            &db,
            &path,
            network,
            id,
            &mut read(&db),
            2,
            target,
            &[invalid],
        )
        .is_err());
    }
}
