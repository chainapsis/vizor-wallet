//! Local estimate only. Mirrors wallet-libraries #703 (next_key_switch)
//! and common 58530c03 v7/pq_shielded/fees.rs (Regtest).
//! Recheck both against the released NU9 rules before relying on new weights.
use super::{ConsolidationCandidate, PlannedBatch, ShieldedPool, GROUP};
use std::cmp::Reverse;

#[derive(Clone, Copy)]
enum SwitchFees {
    Sdk,
    Fixed,
}

impl SwitchFees {
    // Internal estimates only. Orchard spends still need an Ironwood output
    // JoinSplit, but never use Ironwood inputs to pay their fees.
    fn fee(self, pool: ShieldedPool, groups: usize) -> u64 {
        let (joins, spends) = match pool {
            ShieldedPool::Ironwood => (groups, 0),
            ShieldedPool::Orchard => (1, groups),
            ShieldedPool::Sapling => unreachable!("not a key switch pool"),
        };
        match self {
            Self::Sdk => 400 * (120 + 180 * joins as u64 + 170 * spends as u64),
            Self::Fixed => match joins + spends {
                1 => 300_000,
                2 => 500_000,
                3 => 700_000,
                _ => unreachable!("unsupported key switch shape"),
            },
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct Projection {
    switches: usize,
    net: u64,
}

// The first Ironwood JoinSplit pays the fee. For Orchard it receives the
// entire withdrawal, so both Orchard groups can fund that JoinSplit.
fn project_groups(pool: ShieldedPool, mut groups: &[u64], fees: SwitchFees) -> Projection {
    let mut result = Projection::default();
    while !groups.is_empty() {
        let best = (1..=groups.len().min(2))
            .filter_map(|count| {
                let fee = fees.fee(pool, count);
                let total = groups[..count].iter().sum::<u64>();
                let payer = if pool == ShieldedPool::Orchard {
                    total
                } else {
                    groups[0]
                };
                (payer > fee).then(|| (total - fee, Reverse(fee), count))
            })
            .max();
        let Some((net, _, count)) = best else { break };
        result.switches += 1;
        result.net += net;
        groups = &groups[count..];
    }
    result
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct PoolEstimate {
    count: usize,
    projections: [Projection; 2],
}

impl PoolEstimate {
    pub(super) fn new(pool: ShieldedPool, amounts: impl Iterator<Item = u64>) -> Self {
        let mut amounts: Vec<_> = amounts.collect();
        amounts.sort_unstable_by(|a, b| b.cmp(a));
        let groups: Vec<_> = amounts
            .chunks(GROUP as usize)
            .map(|chunk| chunk.iter().sum())
            .collect();
        Self {
            count: amounts.len(),
            projections: [SwitchFees::Sdk, SwitchFees::Fixed]
                .map(|fees| project_groups(pool, &groups, fees)),
        }
    }

    pub(super) fn can_reduce_switches(&self) -> bool {
        self.projections.iter().all(|p| p.switches > 1)
    }

    pub(super) fn improves_on(&self, before: &Self) -> bool {
        self.projections
            .iter()
            .zip(before.projections)
            .all(|(new, old)| new.switches > 0 && new.switches < old.switches && new.net >= old.net)
    }

    fn preserves_savings(&self, base: &Self, marginal: u64) -> bool {
        // Extending an existing batch adds one action per extra input.
        // A pool can only use its own additional fee allowance.
        let extra_fee = base.count.saturating_sub(self.count) as u64 * marginal;
        self.projections
            .iter()
            .zip(base.projections)
            .all(|(new, old)| {
                new.switches <= old.switches && new.net >= old.net.saturating_sub(extra_fee)
            })
    }
}

pub(super) struct Estimates {
    pub(super) ironwood: PoolEstimate,
    pub(super) orchard: PoolEstimate,
}

impl Estimates {
    /// Only untouched notes and the exact outputs after today's fees.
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
        Self {
            ironwood: estimate(ironwood, ShieldedPool::Ironwood),
            orchard: estimate(orchard, ShieldedPool::Orchard),
        }
    }

    pub(super) fn can_reduce_switches(&self) -> bool {
        self.ironwood.can_reduce_switches() || self.orchard.can_reduce_switches()
    }

    fn improved_by(&self, i: &PoolEstimate, o: &PoolEstimate) -> bool {
        // A consolidation always replaces at least two notes with one.
        (i.count < self.ironwood.count || o.count < self.orchard.count)
            && (*i == self.ironwood || i.improves_on(&self.ironwood))
            && (*o == self.orchard || o.improves_on(&self.orchard))
    }

    pub(super) fn improves_on(&self, before: &Self) -> bool {
        before.improved_by(&self.ironwood, &self.orchard)
    }

    pub(super) fn preserves_savings(&self, base: &Self, marginal: u64) -> bool {
        self.ironwood.preserves_savings(&base.ironwood, marginal)
            && self.orchard.preserves_savings(&base.orchard, marginal)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ShieldedPool::{Ironwood, Orchard};

    #[test]
    fn both_fee_models_cover_separate_switch_shapes() {
        for (pool, count, sdk, fixed) in [
            (Ironwood, 1, 120_000, 300_000),
            (Ironwood, 11, 192_000, 500_000),
            (Orchard, 1, 188_000, 500_000),
            (Orchard, 11, 256_000, 700_000),
        ] {
            let estimate = PoolEstimate::new(pool, vec![1_000_000; count].into_iter());
            assert_eq!(
                estimate.projections,
                [sdk, fixed].map(|fee| Projection {
                    switches: 1,
                    net: count as u64 * 1_000_000 - fee,
                })
            );
        }
    }

    #[test]
    fn only_orchard_can_pool_group_values_to_pay_the_fee() {
        use SwitchFees::{Fixed, Sdk};
        assert_eq!(project_groups(Orchard, &[500_000], Fixed).switches, 0);
        assert_eq!(project_groups(Orchard, &[500_001], Fixed).net, 1);
        assert_eq!(project_groups(Orchard, &[400_000; 2], Fixed).net, 100_000);
        assert_eq!(project_groups(Ironwood, &[400_000; 2], Fixed).switches, 2);
        assert_eq!(project_groups(Ironwood, &[400_000; 2], Sdk).switches, 1);
        assert_eq!(project_groups(Ironwood, &[120_000], Sdk).switches, 0);
        assert_eq!(project_groups(Ironwood, &[120_001], Sdk).net, 1);
        assert_eq!(project_groups(Ironwood, &[100_000; 2], Sdk).switches, 0);
        assert_eq!(project_groups(Ironwood, &[150_000; 2], Sdk).switches, 2);
        // A second group exactly covering its incremental cost loses the tie.
        assert_eq!(
            project_groups(Ironwood, &[1_000_000, 72_000], Sdk).net,
            880_000
        );
    }

    #[test]
    fn neither_pool_can_subsidize_the_other() {
        let before = Estimates {
            ironwood: PoolEstimate::new(Ironwood, [600_000; 26].into_iter()),
            orchard: PoolEstimate::new(Orchard, [6_000; 21].into_iter()),
        };
        let ironwood = PoolEstimate::new(Ironwood, [600_000; 16].into_iter().chain([5_990_000]));
        let orchard = PoolEstimate::new(Orchard, [6_000; 9].into_iter().chain([59_000]));
        assert!(before.improved_by(&ironwood, &before.orchard));
        assert!(!before.improved_by(&ironwood, &orchard));
        assert!(!before.improves_on(&before));
    }

    #[test]
    fn headroom_cannot_spend_another_pools_fee_allowance() {
        let pool = PoolEstimate {
            count: 20,
            projections: [Projection {
                switches: 1,
                net: 1_000_000,
            }; 2],
        };
        let base = Estimates {
            ironwood: pool,
            orchard: pool,
        };
        let mut next = Estimates {
            ironwood: pool,
            orchard: pool,
        };
        next.ironwood.count -= 2;
        next.orchard.count -= 1;
        next.orchard.projections[0].net -= 1_001;
        assert!(!next.preserves_savings(&base, 1_000));
        next.orchard.projections[0].net += 1;
        assert!(next.preserves_savings(&base, 1_000));
    }

    #[test]
    fn each_fee_model_must_reduce_switches_without_losing_value() {
        let estimate = |switches, net| PoolEstimate {
            count: 10,
            projections: [Projection { switches, net }; 2],
        };
        let before = estimate(2, 500);
        assert!(estimate(1, 500).improves_on(&before));
        for scenario in 0..2 {
            for (switches, net) in [(0, 0), (1, 499), (2, 501)] {
                let mut after = estimate(1, 500);
                after.projections[scenario] = Projection { switches, net };
                assert!(!after.improves_on(&before));
            }
            let mut plan = before;
            plan.count -= 1;
            plan.projections[scenario].net = 497;
            assert!(plan.preserves_savings(&before, 3));
            assert!(!plan.preserves_savings(&before, 2));
            plan.projections[scenario].switches = 3;
            assert!(!plan.preserves_savings(&before, 3));
        }
    }
}
