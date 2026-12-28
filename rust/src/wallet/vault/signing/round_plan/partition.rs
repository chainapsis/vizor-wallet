//! Operation bounds and independent request partitioning. No wire data is retained.
use std::ops::Range;

pub(super) use super::super::round_limits::STATE_BYTES;
pub(crate) use vizor_vault_protocol::signing_limits::MAX_PLAN_ORIGINALS as MAX_MEMBERS;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RoundPlanError {
    Bounds,
    TransportCapacity,
    Source,
    Original,
    Request,
    Response,
    State,
}

/// Find the fewest contiguous requests. Among ties, take the longest
/// available earlier range. The owner must check cancellation and validate
/// each trial using fresh independent wire data. Only capacity refusals are
/// Ok(false). Errors abort planning, including invalid originals or bindings.
///
/// Endpoints are sufficient state because a request has no prefix. Visit
/// them breadth first, trying longer edges first. The first path to each
/// endpoint is therefore optimal, including the tie break. We keep only one
/// predecessor per endpoint and never assume that fit is monotonic.
pub(crate) fn minimum_partition(
    originals: &[&[u8]],
    max_round_members: usize,
    mut fits: impl FnMut(Range<usize>) -> Result<bool, RoundPlanError>,
) -> Result<Vec<Range<usize>>, RoundPlanError> {
    let n = originals.len();
    if !(1..=MAX_MEMBERS).contains(&n) {
        return Err(RoundPlanError::Source);
    }
    if max_round_members == 0 {
        return Err(RoundPlanError::Bounds);
    }
    let mut remaining = STATE_BYTES;
    for original in originals {
        if original.is_empty() {
            return Err(RoundPlanError::Original);
        }
        remaining = remaining
            .checked_sub(original.len())
            .ok_or(RoundPlanError::Bounds)?;
    }

    // At most n * (n + 1) / 2 ranges are tried. Each trial
    // releases its scratch before the next one. No edge payload is cached.
    let mut previous = [None; MAX_MEMBERS + 1];
    let mut queue = [0usize; MAX_MEMBERS + 1];
    let (mut head, mut tail) = (0, 1);
    while head < tail {
        let start = queue[head];
        head += 1;
        let last = start + max_round_members.min(n - start);
        for end in (start + 1..=last).rev() {
            if previous[end].is_some() || !fits(start..end)? {
                continue;
            }
            previous[end] = Some(start);
            if end == n {
                let mut result = Vec::new();
                result
                    .try_reserve_exact(n)
                    .map_err(|_| RoundPlanError::Bounds)?;
                let mut cursor = n;
                while cursor > 0 {
                    let from = previous[cursor].ok_or(RoundPlanError::State)?;
                    result.push(from..cursor);
                    cursor = from;
                }
                result.reverse();
                return Ok(result);
            }
            queue[tail] = end;
            tail += 1;
        }
    }
    Err(RoundPlanError::TransportCapacity)
}

#[cfg(test)]
#[path = "partition/tests.rs"]
mod tests;
