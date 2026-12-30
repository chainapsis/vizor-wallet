//! Local estimate only. Mirrors wallet-libraries 19400dc2 pq_shielded.rs
//! (next_key_switch) and common 58530c03 v7/pq_shielded/fees.rs (Regtest).
//! Recheck both against the released NU9 rules before relying on new weights.
use super::{ConsolidationCandidate, PlannedBatch, ShieldedPool, GROUP};
use std::cmp::Reverse;

const N: usize = GROUP as usize;

#[derive(Clone, Copy)]
enum SwitchFees {
    Sdk,
    Fixed,
}

impl SwitchFees {
    // Internal estimates in zatoshis. The quoted NU8 transaction fees never
    // use these values. Even Orchard-only switches need one output JoinSplit.
    fn fee(self, joins: usize, spends: usize) -> u64 {
        match self {
            Self::Sdk => 400 * (120 + 180 * joins as u64 + 170 * spends as u64),
            Self::Fixed => match (joins, spends) {
                (1, 0) => 300_000,
                (2, 0) | (1, 1) => 500_000,
                (1, 2) | (2, 1) => 700_000,
                _ => unreachable!("unsupported key switch shape"),
            },
        }
    }
}

#[derive(Clone, Copy, Default, Debug, PartialEq, Eq)]
struct Projection {
    switches: usize,
    net: u64,
}

// Both slices are in descending order. Like the SDK, choose the highest
// net value at each step, breaking ties by lower fee, then input counts.
// The first JoinSplit must cover the entire fee, including Orchard proofs.
fn project(mut ironwood: &[u64], mut orchard: &[u64], fees: SwitchFees) -> Projection {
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
            let fee = fees.fee(joins, spends);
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

// wallet-libraries PR 703 switches each pool independently. Run the same
// selector on each pool alone so neither pool can subsidize the other's fee.
fn pool_scenarios(ironwood: &[u64], orchard: &[u64], fees: SwitchFees) -> [Projection; 2] {
    let mixed = project(ironwood, orchard, fees);
    if ironwood.is_empty() || orchard.is_empty() {
        return [mixed, mixed];
    }
    let i = project(ironwood, &[], fees);
    let o = project(&[], orchard, fees);
    let separate = Projection {
        switches: i.switches + o.switches,
        net: i.net + o.net,
    };
    [mixed, separate]
}

pub(super) struct Estimates([Projection; 4]);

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
        let [sdk, sdk_separate] = pool_scenarios(&i, &o, SwitchFees::Sdk);
        let [fixed, fixed_separate] = pool_scenarios(&i, &o, SwitchFees::Fixed);
        Self([sdk, sdk_separate, fixed, fixed_separate])
    }

    pub(super) fn can_reduce_switches(&self) -> bool {
        self.0.iter().all(|projection| projection.switches > 1)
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
    fn both_fee_models_cover_every_switch_shape() {
        for (i, o, sdk, fixed) in [
            (1, 0, 120_000, 300_000),
            (11, 0, 192_000, 500_000),
            (0, 1, 188_000, 500_000),
            (0, 11, 256_000, 700_000),
            (1, 1, 188_000, 500_000),
            (11, 1, 260_000, 700_000),
            (1, 11, 256_000, 700_000),
        ] {
            for (fees, cost) in [(SwitchFees::Sdk, sdk), (SwitchFees::Fixed, fixed)] {
                let result = project(&vec![1_000_000; i], &vec![1_000_000; o], fees);
                assert_eq!(
                    result,
                    Projection {
                        switches: 1,
                        net: (i + o) as u64 * 1_000_000 - cost
                    }
                );
            }
        }
    }

    #[test]
    fn first_group_must_cover_the_fee_and_tiny_tails_stay_behind() {
        use SwitchFees::{Fixed, Sdk};
        assert_eq!(project(&[], &[500_000], Fixed).switches, 0);
        assert_eq!(project(&[], &[500_001], Fixed).net, 1);
        // 20 inputs cover 500k together but the first 10 cannot pay it.
        assert_eq!(project(&[40_000; 20], &[], Fixed).switches, 2);
        assert_eq!(project(&[40_000; 20], &[], Sdk).switches, 1);
        assert_eq!(project(&[120_000], &[], Sdk).switches, 0);
        assert_eq!(project(&[120_001], &[], Sdk).net, 1);
        assert_eq!(project(&[10_000; 20], &[], Sdk).switches, 0);
        assert_eq!(project(&[15_000; 20], &[], Sdk).switches, 2);
        assert_eq!(
            project(&[100_000; 21], &[], Sdk),
            project(&[100_000; 20], &[], Sdk)
        );
        // A second group exactly covering its incremental cost loses the tie.
        let tied = [[100_000; 10].as_slice(), &[72_000]].concat();
        assert_eq!(project(&tied, &[], Sdk).net, 880_000);
    }

    #[test]
    fn separate_switches_pay_for_each_pool_from_its_own_notes() {
        for (fees, mixed_fee, separate_fee) in [
            (SwitchFees::Sdk, 188_000, 120_000 + 188_000),
            (SwitchFees::Fixed, 500_000, 300_000 + 500_000),
        ] {
            let [mixed, separate] = pool_scenarios(&[1_000_000], &[1_000_000], fees);
            assert_eq!(
                mixed,
                Projection {
                    switches: 1,
                    net: 2_000_000 - mixed_fee
                }
            );
            assert_eq!(
                separate,
                Projection {
                    switches: 2,
                    net: 2_000_000 - separate_fee
                }
            );
        }
        let [mixed, separate] = pool_scenarios(&[290_000], &[280_000], SwitchFees::Fixed);
        assert_eq!(mixed.net, 70_000);
        assert_eq!(separate, Projection::default());
    }

    #[test]
    fn each_scenario_must_reduce_switches_without_losing_value() {
        let estimate =
            |switches, net| Estimates(std::array::from_fn(|_| Projection { switches, net }));
        let before = estimate(2, 500);
        assert!(estimate(1, 500).improves_on(&before));
        for scenario in 0..before.0.len() {
            for (switches, net) in [(0, 0), (1, 499), (2, 501)] {
                let mut after = estimate(1, 500);
                after.0[scenario] = Projection { switches, net };
                assert!(!after.improves_on(&before));
            }
        }
    }
}
