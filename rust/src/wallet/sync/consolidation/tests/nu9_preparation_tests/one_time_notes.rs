//! Notes at one-time addresses, which only software accounts can sign for. Swaps pay to
//! those with Enhance swap privacy on.
use super::{continuation::confirm, *};

/// The notes an account would review: how many it has, how many stay, and how many
/// transactions combine the rest.
fn review(own: &[u64], one_time: &[(u64, u64)]) -> Option<(u32, u32, u32)> {
    review_with_orchard(&[], own, one_time)
}

/// The same for an account that also has `orchard` notes.
fn review_with_orchard(
    orchard: &[u64],
    own: &[u64],
    one_time: &[(u64, u64)],
) -> Option<(u32, u32, u32)> {
    let network = activate_nu8();
    let (_dir, path, account, _, _) =
        seed_regtest_wallet_with_one_time_notes(orchard, own, one_time, None);
    let quote = get_nu9_preparation_status(&path, network, &account).unwrap();
    quote.map(|(status, _)| {
        (
            status.spendable_note_count,
            status.target_notes_max,
            status.batches_needed_count,
        )
    })
}

/// Combining the one-time notes makes one ordinary note, so the account needs one switch
/// after NU9 instead of six.
#[test]
fn a_software_account_combines_its_one_time_notes() {
    let network = activate_nu8();
    let one_time: Vec<_> = (0..5).map(|index| (index, 2_000_000)).collect();
    // The ordinary notes are smaller, but the one-time notes go first.
    let own = [1_000_000; 5];
    let (_dir, path, account, seed, _) =
        seed_regtest_wallet_with_one_time_notes(&[], &own, &one_time, None);
    let (status, tokens) = get_nu9_preparation_status(&path, network, &account)
        .unwrap()
        .unwrap();
    assert_eq!(status.spendable_note_count, 10);
    assert_eq!(status.notes_to_consolidate_count, 5);
    assert_eq!(status.target_notes_max, 6);
    assert_eq!(status.estimated_total_fee_zatoshi, 5_000);
    assert_eq!(tokens.len(), 1);

    let mut db = open_wallet_db(&path, network).unwrap();
    let id = parse_account_uuid(&account).unwrap();
    let read = |db: &WalletDatabase| {
        query_authoritative_consolidation_notes(db, &path, network, id).unwrap()
    };
    let initial = read(&db);
    let (txid, built) = create_and_store_consolidation_tx(
        &path,
        network,
        &account,
        seed,
        regtest_network(15),
        0,
        Some(status.target_notes_max),
        Some(&tokens),
    )
    .unwrap();
    assert_eq!((built.inputs_count, built.output_zatoshi), (5, 9_995_000));
    confirm(&mut db, initial, txid);
    let notes = read(&db).ironwood;
    assert_eq!(notes.len(), 6);
    assert!(notes.iter().all(|n| n.one_time_key_id().is_none()));
    let quote = get_nu9_preparation_status(&path, network, &account).unwrap();
    assert!(quote.is_none());
}

#[test]
fn a_software_account_is_only_asked_about_one_time_notes() {
    // Without one it can make its own switches, however many notes it has.
    assert_eq!(review(&[1_000_000; 25], &[]), None);
    // One is enough, even if it isn't worth a switch and would stay behind.
    for value in [1_000_000, 50_000] {
        assert_eq!(review(&[1_000_000; 2], &[(0, value)]), Some((3, 2, 1)));
    }
    // Another note has to stay spendable meanwhile.
    assert_eq!(review(&[1_000_000], &[(0, 1_000_000)]), None);
    // One that costs more to combine than it holds isn't worth it.
    assert_eq!(review(&[1_000_000; 2], &[(0, 1_500)]), None);
    // Neither is it worth it if the tiny notes together still can't pay for a switch.
    let tiny = [(0, 20_000), (1, 20_000), (2, 1_000_000)];
    assert_eq!(review(&[], &tiny), None);
    // Orchard notes only go along with a one-time note, never instead of it.
    let orchard = [1_000_000; 11];
    let one = [(0, 1_000_000)];
    assert_eq!(review_with_orchard(&orchard, &[1_000_000], &one), None);
    let both = review_with_orchard(&orchard, &[1_000_000; 2], &one);
    assert_eq!(both.map(|(_, _, transactions)| transactions), Some(2));
    // Two at one address share a switch, so they only go together.
    let shared = [(0, 1_000_000), (0, 1_000_000)];
    assert_eq!(review(&[1_000_000; 5], &shared), Some((7, 6, 1)));
    // One address with more than ten notes takes several.
    assert_eq!(review(&[], &[(0, 1_000_000); 21]), Some((21, 11, 1)));
}
