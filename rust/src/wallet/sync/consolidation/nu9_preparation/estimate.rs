//! Local estimate only. Mirrors wallet-libraries 19400dc2 pq_shielded.rs
//! (next_key_switch) and common 58530c03 v7/pq_shielded/fees.rs (Regtest).
//! Recheck both against the released NU9 rules before relying on new weights.
use super::{ConsolidationCandidate, PlannedBatch, ShieldedPool, GROUP};
use std::cmp::Reverse;

const FEES_PER_ACTION: [u64; 3] = [200, 400, 600]; // 50%, 100%, 150%
const N: usize = GROUP as usize;

#[derive(Default, Debug, PartialEq, Eq)]
struct Projection {
    switches: usize,
    net: u64,
}

// Both slices are in descending order. Like the SDK, choose the highest
// net value at each step, breaking ties by lower fee, then input counts.
// The first JoinSplit must cover the entire fee, including Orchard proofs.
fn project(mut ironwood: &[u64], mut orchard: &[u64], rate: u64) -> Projection {
    let mut result = Projection::default();
    loop {
        let group = |values: &[u64], offset| values.iter().skip(offset).take(N).sum::<u64>();
        let i1 = group(ironwood, 0);
        let i2 = group(ironwood, N);
        let o1 = group(orchard, 0);
        let o2 = group(orchard, N);
        let mut best = None;
        for (joins, spends) in [(1, 0), (1, 1), (1, 2), (2, 0), (2, 1)] {
            let i = ironwood.len().min(joins * N);
            let o = orchard.len().min(spends * N);
            if (joins == 2 && i <= N) || spends != o.div_ceil(N) {
                continue;
            }
            let fee = rate * (120 + 180 * joins as u64 + 170 * spends as u64);
            let first = i1 + [0, o1, o1 + o2][spends];
            if first > fee {
                let moved = first - fee + if joins == 2 { i2 } else { 0 };
                best = best.max(Some((moved, Reverse(fee), i, o)));
            }
        }
        let Some((net, _, i, o)) = best else {
            return result;
        };
        result.switches += 1;
        result.net += net;
        ironwood = &ironwood[i..];
        orchard = &orchard[o..];
    }
}

pub(super) struct Estimates([Projection; 3]);

impl Estimates {
    /// Use only the untouched notes plus the exact change outputs of the
    /// proposed batches. Their values already exclude today's actual fees.
    pub(super) fn new(
        ironwood: &[ConsolidationCandidate],
        orchard: &[ConsolidationCandidate],
        outputs: &[PlannedBatch],
    ) -> Self {
        let values = |notes: &[ConsolidationCandidate], pool| {
            let mut amounts: Vec<_> = notes
                .iter()
                .map(|n| n.value_zatoshi)
                .chain(
                    outputs
                        .iter()
                        .filter(|b| b.pool == pool)
                        .map(|b| b.plan.output_value_zatoshi),
                )
                .collect();
            amounts.sort_unstable_by(|a, b| b.cmp(a));
            amounts
        };
        let i = values(ironwood, ShieldedPool::Ironwood);
        let o = values(orchard, ShieldedPool::Orchard);
        Self(FEES_PER_ACTION.map(|rate| project(&i, &o, rate)))
    }

    pub(super) fn improves_on(&self, before: &Self) -> bool {
        self.0
            .iter()
            .zip(&before.0)
            .all(|(new, old)| new.switches > 0 && new.switches < old.switches && new.net >= old.net)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn first_group_must_cover_the_fee_and_tiny_tails_stay_behind() {
        for (i, o, cost) in [
            (1, 0, 120_000),
            (0, 1, 188_000),
            (11, 0, 192_000),
            (11, 1, 260_000),
            (0, 11, 256_000),
        ] {
            let result = project(&vec![1_000_000; i], &vec![1_000_000; o], 400);
            assert_eq!(
                result,
                Projection {
                    switches: 1,
                    net: (i + o) as u64 * 1_000_000 - cost
                }
            );
        }
        assert_eq!(project(&[120_000], &[], 400).switches, 0);
        assert_eq!(project(&[120_001], &[], 400).net, 1);
        assert_eq!(project(&[10_000; 20], &[], 400).switches, 0);
        assert_eq!(project(&[15_000; 20], &[], 400).switches, 2);
        assert_eq!(
            project(&[100_000; 21], &[], 400),
            project(&[100_000; 20], &[], 400)
        );
        // A second group exactly covering its incremental cost loses the tie.
        let tied = [[100_000; 10].as_slice(), &[72_000]].concat();
        assert_eq!(project(&tied, &[], 400).net, 880_000);
    }

    #[test]
    fn each_scenario_must_reduce_switches_without_losing_value() {
        let estimate =
            |switches, net| Estimates(FEES_PER_ACTION.map(|_| Projection { switches, net }));
        let before = estimate(2, 500);
        assert!(estimate(1, 500).improves_on(&before));
        for scenario in 0..3 {
            for (switches, net) in [(0, 0), (1, 499), (2, 501)] {
                let mut after = estimate(1, 500);
                after.0[scenario] = Projection { switches, net };
                assert!(!after.improves_on(&before));
            }
        }
    }
}
