//! Process-wide CPU helper-thread budget shared across `vizor-vault-core` and `vizor-vault-store`.
//!
//! Bounds short-lived parallel crypto/verification helpers to at most
//! `available_parallelism().min(4) - 1` concurrent background threads (at most
//! 4 total threads including the caller). Prevents nested fan-out (e.g. batch
//! signing workers each spawning per-action helpers) on mobile devices while
//! allowing every caller to fall back cleanly to serial execution when the
//! budget is exhausted or the OS refuses thread creation.

use std::sync::{
    OnceLock,
    atomic::{AtomicUsize, Ordering},
};

/// Maximum total concurrent threads (caller + helpers) for CPU parallel work.
pub const MAX_THREADS: usize = 4;

/// Maximum helper slots (caller occupies one thread).
pub const MAX_HELPERS: usize = MAX_THREADS - 1;

struct Budget(AtomicUsize);

impl Budget {
    const fn new() -> Self {
        Self(AtomicUsize::new(0))
    }

    fn try_acquire(&self, limit: usize) -> Option<Permit<'_>> {
        if limit == 0 {
            return None;
        }
        self.0
            .fetch_update(Ordering::AcqRel, Ordering::Acquire, |active| {
                (active < limit).then_some(active + 1)
            })
            .ok()
            .map(|_| Permit(self))
    }

    fn acquire_up_to(
        &self,
        requested: usize,
        limit: usize,
    ) -> ([Option<Permit<'_>>; MAX_HELPERS], usize) {
        let want = requested.min(limit).min(MAX_HELPERS);
        let mut permits = [const { None }; MAX_HELPERS];
        let mut count = 0;
        for slot in permits.iter_mut().take(want) {
            match self.try_acquire(limit) {
                Some(permit) => {
                    *slot = Some(permit);
                    count += 1;
                }
                None => break,
            }
        }
        (permits, count)
    }

    #[cfg(test)]
    fn active(&self) -> usize {
        self.0.load(Ordering::Acquire)
    }
}

struct Permit<'a>(&'a Budget);

impl Drop for Permit<'_> {
    fn drop(&mut self) {
        self.0.0.fetch_sub(1, Ordering::AcqRel);
    }
}

static GLOBAL: Budget = Budget::new();
static LIMIT: OnceLock<usize> = OnceLock::new();

fn global_limit() -> usize {
    *LIMIT.get_or_init(|| {
        std::thread::available_parallelism()
            .map_or(1, usize::from)
            .min(MAX_THREADS)
            .saturating_sub(1)
    })
}

/// RAII token representing one active helper-thread slot in the global budget.
/// Released automatically on drop, including during stack unwinding.
pub struct WorkerPermit {
    _permit: Permit<'static>,
}

/// Attempts to acquire one helper-thread slot without blocking.
pub fn try_acquire() -> Option<WorkerPermit> {
    GLOBAL
        .try_acquire(global_limit())
        .map(|_permit| WorkerPermit { _permit })
}

/// Attempts to acquire up to `requested` helper-thread slots without blocking
/// or heap allocation. Returns the slot array and the number acquired.
pub fn acquire_up_to(requested: usize) -> ([Option<WorkerPermit>; MAX_HELPERS], usize) {
    let (raw, count) = GLOBAL.acquire_up_to(requested, global_limit());
    (
        raw.map(|slot| slot.map(|_permit| WorkerPermit { _permit })),
        count,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn budget_caps_helpers_and_releases_on_drop_and_unwind() {
        let budget = Budget::new();
        assert!(budget.try_acquire(0).is_none());

        let (mut permits, count) = budget.acquire_up_to(8, MAX_HELPERS);
        assert_eq!(count, MAX_HELPERS);
        assert_eq!(budget.active(), MAX_HELPERS);
        // Nested acquisition while all helper slots are busy returns None.
        assert!(budget.try_acquire(MAX_HELPERS).is_none());

        // Dropping one permit frees exactly one slot.
        permits[0] = None;
        assert_eq!(budget.active(), MAX_HELPERS - 1);
        let replacement = budget.try_acquire(MAX_HELPERS);
        assert!(replacement.is_some());
        assert_eq!(budget.active(), MAX_HELPERS);
        assert!(budget.try_acquire(MAX_HELPERS).is_none());

        drop(replacement);
        drop(permits);
        assert_eq!(budget.active(), 0);

        // Panic inside a worker still returns the permit via Drop.
        let panicked = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            let _permit = budget.try_acquire(1).expect("slot available");
            assert_eq!(budget.active(), 1);
            panic!("simulated worker panic");
        }));
        assert!(panicked.is_err());
        assert_eq!(budget.active(), 0);
        assert!(budget.try_acquire(1).is_some());
    }

    #[test]
    fn budget_respects_lower_core_counts() {
        let budget = Budget::new();
        let (permits, count) = budget.acquire_up_to(3, 1);
        assert_eq!(count, 1);
        assert_eq!(budget.active(), 1);
        assert!(budget.try_acquire(1).is_none());
        drop(permits);
        assert_eq!(budget.active(), 0);
    }
}
