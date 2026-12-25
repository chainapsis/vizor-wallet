use std::time::{Duration, Instant};

/// The next retry deadline, or the end of the schedule.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum RetryAction {
    RetryAt(Instant),
    Exhausted,
}

/// Tracks consecutive failures against a finite schedule of retry delays.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct BoundedBackoff {
    failures: usize,
}

impl BoundedBackoff {
    /// Applies the next delay from `now`. A failure after the last retry
    /// exhausts the schedule and resets the count.
    pub(crate) fn record_failure(&mut self, schedule: &[Duration], now: Instant) -> RetryAction {
        if let Some(&delay) = schedule.get(self.failures) {
            self.failures += 1;
            RetryAction::RetryAt(now + delay)
        } else {
            self.reset();
            RetryAction::Exhausted
        }
    }

    /// Starts the next failure at the first delay.
    pub(crate) fn reset(&mut self) {
        self.failures = 0;
    }

    /// Whether a failure has been recorded since the last reset.
    pub(crate) fn has_failures(&self) -> bool {
        self.failures > 0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SCHEDULE: [Duration; 2] = [Duration::from_secs(2), Duration::from_secs(5)];

    #[test]
    fn each_delay_starts_at_the_current_failure() {
        let mut backoff = BoundedBackoff::default();
        let mut now = Instant::now();
        assert!(!backoff.has_failures());
        for delay in SCHEDULE {
            assert_eq!(
                backoff.record_failure(&SCHEDULE, now),
                RetryAction::RetryAt(now + delay)
            );
            assert!(backoff.has_failures());
            now += delay;
        }
    }

    #[test]
    fn exhaustion_resets_the_schedule() {
        let mut backoff = BoundedBackoff::default();
        let now = Instant::now();
        for _ in SCHEDULE {
            backoff.record_failure(&SCHEDULE, now);
        }
        assert_eq!(
            backoff.record_failure(&SCHEDULE, now),
            RetryAction::Exhausted
        );
        assert!(!backoff.has_failures());
        assert_eq!(
            backoff.record_failure(&SCHEDULE, now),
            RetryAction::RetryAt(now + SCHEDULE[0])
        );
    }

    #[test]
    fn reset_restarts_an_unfinished_schedule() {
        let mut backoff = BoundedBackoff::default();
        let now = Instant::now();
        backoff.record_failure(&SCHEDULE, now);
        backoff.reset();
        assert!(!backoff.has_failures());
        assert_eq!(
            backoff.record_failure(&SCHEDULE, now),
            RetryAction::RetryAt(now + SCHEDULE[0])
        );
    }

    #[test]
    fn empty_schedule_exhausts_immediately() {
        let mut backoff = BoundedBackoff::default();
        assert_eq!(
            backoff.record_failure(&[], Instant::now()),
            RetryAction::Exhausted
        );
        assert!(!backoff.has_failures());
    }
}
