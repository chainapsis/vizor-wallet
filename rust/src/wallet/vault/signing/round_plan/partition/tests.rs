use super::*;

// Independent exhaustive cut oracle. Enumerate full partitions without
// using the planner's search order, reachability or predecessor state.
fn oracle(
    n: usize,
    cap: usize,
    fits: impl Fn(Range<usize>) -> bool,
) -> Result<Vec<Range<usize>>, RoundPlanError> {
    let mut best: Option<Vec<usize>> = None;
    for cuts in 0..1usize << (n - 1) {
        let mut ends = Vec::new();
        let mut start = 0;
        for end in 1..=n {
            if end == n || cuts & (1 << (end - 1)) != 0 {
                if end - start > cap || !fits(start..end) {
                    break;
                }
                ends.push(end);
                start = end;
            }
        }
        if start == n
            && best.as_ref().is_none_or(|old| {
                ends.len() < old.len() || (ends.len() == old.len() && ends > *old)
            })
        {
            best = Some(ends);
        }
    }
    let mut start = 0;
    Ok(best
        .ok_or(RoundPlanError::TransportCapacity)?
        .into_iter()
        .map(|end| {
            let range = start..end;
            start = end;
            range
        })
        .collect())
}

fn compare(n: usize, cap: usize, fits: impl Fn(Range<usize>) -> bool) {
    let originals = vec![&[1u8][..]; n];
    let mut tried = std::collections::BTreeSet::new();
    let result = minimum_partition(&originals, cap, |r| {
        assert!(r.start < r.end && r.end <= n && r.len() <= cap);
        assert!(tried.insert((r.start, r.end)));
        Ok(fits(r))
    });
    assert_eq!(result, oracle(n, cap, fits));
    assert!(tried.len() <= n * (n + 1) / 2);
}

#[test]
fn all_small_graphs_and_every_cut_through_twelve() {
    for n in 1..=4 {
        for graph in 0..1usize << (n * (n + 1) / 2) {
            compare(n, n, |r| {
                graph & (1 << (r.end * (r.end - 1) / 2 + r.start)) != 0
            });
        }
    }
    for n in 5..=12 {
        for seed in 0..48 {
            compare(n, 1 + seed % n, |r| {
                (17 * r.start + r.end * r.end + 7 * seed + r.len() * seed) % 11 < seed % 12
            });
        }
    }
}

#[test]
fn bisection_over_splits_and_greedy_can_miss_the_only_path() {
    let weights = [8, 4, 3, 2];
    let originals = [&[1u8][..]; 4];
    assert_eq!(
        minimum_partition(&originals, 4, |r| Ok(weights[r].iter().sum::<usize>() <= 9)),
        Ok(vec![0..1, 1..4])
    );
    assert_eq!(
        minimum_partition(&originals, 4, |r| Ok(matches!(
            (r.start, r.end),
            (0, 3) | (0, 1) | (1, 4)
        ))),
        Ok(vec![0..1, 1..4])
    );
    assert_eq!(
        minimum_partition(&originals, 3, |_| Ok(true)),
        Ok(vec![0..3, 3..4])
    );
}

#[test]
fn capacity_alone_allows_a_split() {
    let originals = [&[1u8][..]; 3];
    for error in [
        RoundPlanError::Original,
        RoundPlanError::Source,
        RoundPlanError::Bounds,
        RoundPlanError::State,
        RoundPlanError::Response,
        RoundPlanError::Request,
        RoundPlanError::TransportCapacity,
    ] {
        let mut calls = 0;
        assert_eq!(
            minimum_partition(&originals, 3, |_| {
                calls += 1;
                Err(error)
            }),
            Err(error)
        );
        assert_eq!(calls, 1);
    }
    assert_eq!(
        minimum_partition(&originals, 3, |r| Ok(!r.contains(&1))),
        Err(RoundPlanError::TransportCapacity)
    );
}

#[test]
fn operation_limits_are_separate_from_request_limits() {
    let one = &[1u8][..];
    let full = vec![one; vizor_vault_protocol::signing_limits::MAX_PLAN_ORIGINALS];
    assert_eq!(
        minimum_partition(&full, full.len(), |_| Ok(true)),
        Ok(vec![0..full.len()])
    );
    let all = [one; 64];
    assert_eq!(
        minimum_partition(&all, 40, |_| Ok(true)),
        Ok(vec![0..40, 40..64])
    );
    assert_eq!(
        minimum_partition(&all, vizor_vault_protocol::signing_limits::MEMBERS, |_| Ok(
            true
        )),
        Ok(vec![0..64])
    );
    assert_eq!(
        minimum_partition(&[one; MAX_MEMBERS + 1], MAX_MEMBERS, |_| unreachable!()),
        Err(RoundPlanError::Source)
    );
    assert_eq!(
        minimum_partition(&[], 1, |_| unreachable!()),
        Err(RoundPlanError::Source)
    );
    assert_eq!(
        minimum_partition(&[&[]], 1, |_| unreachable!()),
        Err(RoundPlanError::Original)
    );
    assert_eq!(
        minimum_partition(&all, 0, |_| unreachable!()),
        Err(RoundPlanError::Bounds)
    );
    let chunk = vec![0u8; STATE_BYTES / 64];
    let mut exact = [chunk.as_slice(); 64];
    assert_eq!(minimum_partition(&exact, 64, |_| Ok(true)), Ok(vec![0..64]));
    let larger = vec![0u8; chunk.len() + 1];
    exact[63] = &larger;
    assert_eq!(
        minimum_partition(&exact, 64, |_| unreachable!()),
        Err(RoundPlanError::Bounds)
    );
}
