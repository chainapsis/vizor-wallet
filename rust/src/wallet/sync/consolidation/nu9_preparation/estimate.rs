//! Local estimate only. Mirrors `plan_key_switches` of the wallet library,
//! which makes one proof of up to ten notes per switch, and common 58530c03
//! v7/pq_shielded/fees.rs (Regtest).
//! Recheck both against the released NU9 rules before relying on new weights.
use super::{ConsolidationCandidate, PlannedBatch, ShieldedPool, GROUP};
use std::collections::HashMap;

#[derive(Clone, Copy)]
enum SwitchFees {
    Sdk,
    Fixed,
}

impl SwitchFees {
    // Internal estimates only. Orchard spends still need an Ironwood output
    // JoinSplit, but never use Ironwood inputs to pay their fees.
    fn fee(self, pool: ShieldedPool) -> u64 {
        match (self, pool) {
            (Self::Sdk, ShieldedPool::Ironwood) => 400 * (120 + 180),
            (Self::Sdk, ShieldedPool::Orchard) => 400 * (120 + 180 + 170),
            (Self::Fixed, ShieldedPool::Ironwood) => 300_000,
            (Self::Fixed, ShieldedPool::Orchard) => 500_000,
            (_, ShieldedPool::Sapling) => unreachable!("not a key switch pool"),
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct Projection {
    switches: usize,
    net: u64,
}

/// Switches the `groups` one by one, largest first, until one doesn't cover its fee.
fn project_groups(pool: ShieldedPool, groups: &[u64], fees: SwitchFees) -> Projection {
    let fee = fees.fee(pool);
    let paying = groups.iter().take_while(|&&group| group > fee);
    paying.fold(Projection::default(), |total, group| Projection {
        switches: total.switches + 1,
        net: total.net + group - fee,
    })
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct PoolEstimate {
    count: usize,
    projections: [Projection; 2],
}

impl PoolEstimate {
    /// The switches for `notes` and the `combined` outputs of today's transactions.
    /// The notes at each one-time address take their own. Those count even if they
    /// aren't worth their fee, since they would stay behind unless combined now.
    pub(super) fn new(
        pool: ShieldedPool,
        notes: &[ConsolidationCandidate],
        combined: impl Iterator<Item = u64>,
    ) -> Self {
        let mut amounts: Vec<_> = combined.collect();
        let count = notes.len() + amounts.len();
        let mut one_time = HashMap::<_, Vec<_>>::new();
        for note in notes {
            match note.one_time_key {
                Some(key) => one_time.entry(key).or_default().push(note.value_zatoshi),
                None => amounts.push(note.value_zatoshi),
            }
        }
        let in_groups = |amounts: &mut Vec<u64>| -> Vec<u64> {
            amounts.sort_unstable_by(|a, b| b.cmp(a));
            let groups = amounts.chunks(GROUP as usize);
            groups.map(|group| group.iter().sum()).collect()
        };
        let groups = in_groups(&mut amounts);
        let apart: Vec<_> = one_time.values_mut().flat_map(in_groups).collect();
        Self {
            count,
            projections: [SwitchFees::Sdk, SwitchFees::Fixed].map(|fees| {
                let own = project_groups(pool, &groups, fees);
                apart.iter().fold(own, |total, group| Projection {
                    switches: total.switches + 1,
                    net: total.net + group.saturating_sub(fees.fee(pool)),
                })
            }),
        }
    }

    pub(super) fn can_reduce_switches(&self) -> bool {
        self.projections.iter().all(|p| p.switches > 1)
    }

    /// Fewer switches have to move more value too. Otherwise a plan could only combine
    /// notes that stay behind anyway.
    pub(super) fn improves_on(&self, before: &Self) -> bool {
        self.projections
            .iter()
            .zip(before.projections)
            .all(|(new, old)| new.switches > 0 && new.switches < old.switches && new.net > old.net)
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
            let combined = outputs.iter().filter(|b| b.pool == pool);
            PoolEstimate::new(pool, notes, combined.map(|b| b.plan.output_value_zatoshi))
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
    fn every_ten_notes_take_a_switch_that_pays_its_own_fee() {
        for (pool, sdk, fixed) in [(Ironwood, 120_000, 300_000), (Orchard, 188_000, 500_000)] {
            for (count, switches) in [(1, 1), (10, 1), (11, 2), (21, 3)] {
                let estimate = PoolEstimate::new(pool, &[], vec![1_000_000; count].into_iter());
                assert_eq!(
                    estimate.projections,
                    [sdk, fixed].map(|fee| Projection {
                        switches,
                        net: count as u64 * 1_000_000 - switches as u64 * fee,
                    })
                );
            }
            for (fees, fee) in [(SwitchFees::Sdk, sdk), (SwitchFees::Fixed, fixed)] {
                let project = |groups: &[u64]| project_groups(pool, groups, fees);
                assert_eq!(project(&[fee]), Projection::default());
                // The first group has plenty, but can't pay for the second one.
                let one = Projection {
                    switches: 1,
                    net: 9 * fee,
                };
                assert_eq!(project(&[10 * fee, fee]), one);
                let two = Projection {
                    switches: 2,
                    net: 9 * fee + 1,
                };
                assert_eq!(project(&[10 * fee, fee + 1]), two);
            }
        }
    }

    #[test]
    fn neither_pool_can_subsidize_the_other() {
        let before = Estimates {
            ironwood: PoolEstimate::new(Ironwood, &[], [600_000; 26].into_iter()),
            orchard: PoolEstimate::new(Orchard, &[], [6_000; 21].into_iter()),
        };
        let ironwood =
            PoolEstimate::new(Ironwood, &[], [600_000; 16].into_iter().chain([5_990_000]));
        let orchard = PoolEstimate::new(Orchard, &[], [6_000; 9].into_iter().chain([59_000]));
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
    fn each_fee_model_must_reduce_switches_and_move_more_value() {
        let estimate = |switches, net| PoolEstimate {
            count: 10,
            projections: [Projection { switches, net }; 2],
        };
        let before = estimate(2, 500);
        assert!(estimate(1, 501).improves_on(&before));
        for scenario in 0..2 {
            for (switches, net) in [(0, 0), (1, 500), (2, 501)] {
                let mut after = estimate(1, 501);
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
