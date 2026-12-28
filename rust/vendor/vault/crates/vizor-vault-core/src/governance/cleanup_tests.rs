use super::*;
use std::cell::Cell;
thread_local! { static DROPS: Cell<([usize;3],usize)> = const { Cell::new(([0;3],0)) }; }
pub(super) fn record(kind: usize, cleared: bool) {
    DROPS.with(|counts| {
        let (mut kinds, bad) = counts.get();
        kinds[kind] += 1;
        counts.set((kinds, bad + usize::from(!cleared)));
    });
}
fn context() -> GovernanceContext {
    GovernanceContext {
        round_id: [0; 32],
        round_name: "Public synthetic election".into(),
        snapshot_height: 3_500_000,
        real_notes: vec![RealNoteOpening {
            scope: 0,
            diversifier: [1; 11],
            value_zat: 12_500_000,
            rho: [0; 32],
            rseed: [1; 32],
        }],
        padding: vec![
            PaddingOpening {
                rho: [0; 32],
                rseed: [2; 32]
            };
            4
        ],
        van_blinding: [0; 32],
    }
}
#[test]
fn governance_owned_fields_clear_on_success_clone_and_every_partial_decode_exit() {
    let original = context();
    let encoded = Zeroizing::new(original.encode().unwrap());
    DROPS.with(|counts| counts.set(([0; 3], 0)));
    drop(original.clone());
    drop(GovernanceContext::decode(&encoded).unwrap());
    for end in 0..encoded.len() {
        assert!(GovernanceContext::decode(&encoded[..end]).is_err());
    }
    let mut invalid = encoded.to_vec();
    invalid.push(0);
    assert!(GovernanceContext::decode(&invalid).is_err());
    let (counts, bad) = DROPS.with(Cell::get);
    assert!(counts.into_iter().all(|count| count > 0));
    assert_eq!(bad, 0);
}
#[test]
fn governance_context_writer_has_no_reallocation_or_output_on_overflow() {
    let max = [0x53; MAX_CONTEXT_BYTES];
    let result = protobuf::encode(MAX_CONTEXT_BYTES, |w| w.bytes(1, &max));
    assert!(result.is_err());
    let encoded = Zeroizing::new(context().encode().unwrap());
    assert!(encoded.len() <= MAX_CONTEXT_BYTES);
    assert!(encoded.capacity() <= MAX_CONTEXT_BYTES);
}
