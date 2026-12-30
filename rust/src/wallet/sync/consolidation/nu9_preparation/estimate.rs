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

impl Projection {
    fn combined(self, other: Self) -> Self {
        Self {
            switches: self.switches + other.switches,
            net: self.net + other.net,
        }
    }

    fn improves_on(self, old: Self) -> bool {
        self.switches > 0 && self.switches < old.switches && self.net >= old.net
    }
}

// Every switch consumes whole groups (including the final partial group).
// Comparing group counts breaks ties in the same order as input counts.
fn project_groups(mut ironwood: &[u64], mut orchard: &[u64], fees: SwitchFees) -> Projection {
    let mut result = Projection::default();
    loop {
        let i1 = ironwood.first().copied().unwrap_or_default();
        let i2 = ironwood.get(1).copied().unwrap_or_default();
        let o1 = orchard.first().copied().unwrap_or_default();
        let o2 = orchard.get(1).copied().unwrap_or_default();
        let mut best = None;
        for (joins, spends) in [(1, 0), (1, 1), (1, 2), (2, 0), (2, 1)] {
            let i = ironwood.len().min(joins);
            let o = spends;
            if (joins == 2 && i < 2) || spends > orchard.len() {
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

/// Reuse one pool's group sums and separate-switch projections across all
/// pairings with the other pool. No input identities are needed here.
#[cfg_attr(test, derive(Debug, PartialEq, Eq))]
pub(super) struct PoolEstimate {
    groups: Vec<u64>,
    sdk: Projection,
    fixed: Projection,
}

impl PoolEstimate {
    pub(super) fn new(pool: ShieldedPool, amounts: impl Iterator<Item = u64>) -> Self {
        let mut amounts: Vec<_> = amounts.collect();
        amounts.sort_unstable_by(|a, b| b.cmp(a));
        let groups: Vec<_> = amounts.chunks(N).map(|chunk| chunk.iter().sum()).collect();
        let separate = |fees| match pool {
            ShieldedPool::Ironwood => project_groups(&groups, &[], fees),
            ShieldedPool::Orchard => project_groups(&[], &groups, fees),
            ShieldedPool::Sapling => unreachable!("not a key switch pool"),
        };
        Self {
            sdk: separate(SwitchFees::Sdk),
            fixed: separate(SwitchFees::Fixed),
            groups,
        }
    }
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
        let estimate = |notes: &[ConsolidationCandidate], pool| {
            PoolEstimate::new(
                pool,
                notes.iter().map(|n| n.value_zatoshi).chain(
                    outputs
                        .iter()
                        .filter(|b| b.pool == pool)
                        .map(|b| b.plan.output_value_zatoshi),
                ),
            )
        };
        let i = estimate(ironwood, ShieldedPool::Ironwood);
        let o = estimate(orchard, ShieldedPool::Orchard);
        Self::combine(&i, &o)
    }

    fn combine(i: &PoolEstimate, o: &PoolEstimate) -> Self {
        let sdk = i.sdk.combined(o.sdk);
        let fixed = i.fixed.combined(o.fixed);
        if i.groups.is_empty() || o.groups.is_empty() {
            return Self([sdk, sdk, fixed, fixed]);
        }
        Self([
            project_groups(&i.groups, &o.groups, SwitchFees::Sdk),
            sdk,
            project_groups(&i.groups, &o.groups, SwitchFees::Fixed),
            fixed,
        ])
    }

    pub(super) fn improved_by(&self, i: &PoolEstimate, o: &PoolEstimate) -> bool {
        // Independent switches (wallet-libraries PR 703) are mandatory.
        // Rule out losing pairs before simulating mixed switches.
        let [_, sdk, _, fixed] = self.0;
        i.sdk.combined(o.sdk).improves_on(sdk)
            && i.fixed.combined(o.fixed).improves_on(fixed)
            && Self::combine(i, o).improves_on(self)
    }

    pub(super) fn can_reduce_switches(&self) -> bool {
        self.0.iter().all(|projection| projection.switches > 1)
    }

    /// Headroom may cost additional NU8 actions, but must not add a
    /// projected switch or lose any more value than those actions cost.
    pub(super) fn preserves_savings(&self, base: &Self, extra_fee: u64) -> bool {
        self.0.iter().zip(&base.0).all(|(new, old)| {
            new.switches <= old.switches && new.net >= old.net.saturating_sub(extra_fee)
        })
    }

    pub(super) fn improves_on(&self, before: &Self) -> bool {
        self.0
            .iter()
            .zip(&before.0)
            .all(|(new, old)| new.improves_on(*old))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pool_scenarios(i: &[u64], o: &[u64], fees: SwitchFees) -> [Projection; 2] {
        let ironwood = PoolEstimate::new(ShieldedPool::Ironwood, i.iter().copied());
        let orchard = PoolEstimate::new(ShieldedPool::Orchard, o.iter().copied());
        let Estimates([sdk, separate, fixed, fixed_separate]) =
            Estimates::combine(&ironwood, &orchard);
        match fees {
            SwitchFees::Sdk => [sdk, separate],
            SwitchFees::Fixed => [fixed, fixed_separate],
        }
    }

    fn project(i: &[u64], o: &[u64], fees: SwitchFees) -> Projection {
        pool_scenarios(i, o, fees)[0]
    }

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
    fn headroom_must_preserve_each_switch_and_value_estimate_except_the_added_fee() {
        let base = Estimates(
            [Projection {
                switches: 2,
                net: 500,
            }; 4],
        );
        for scenario in 0..4 {
            let mut plan = Estimates(base.0);
            plan.0[scenario].net = 497;
            assert!(plan.preserves_savings(&base, 3));
            assert!(!plan.preserves_savings(&base, 2));
            plan.0[scenario].switches = 3;
            assert!(!plan.preserves_savings(&base, 3));
        }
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
