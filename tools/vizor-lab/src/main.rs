//! Check the iPhone proofs before reporting a median from its timing log.
use std::{env, fs, path::PathBuf, thread};

fn main() {
    let mut args = env::args().skip(1);
    let directory = PathBuf::from(args.next().expect("expected a proof directory"));
    let case = args.next().expect("expected a workload name");
    assert!(args.next().is_none(), "unexpected argument");
    let log = fs::read_to_string(directory.join("timing.csv")).expect("read iPhone timings");
    let median = median_ms(&log, &case).expect("expected three runs of this workload and revision");
    thread::Builder::new()
        .stack_size(32 << 20)
        .spawn(move || {
            vizor_lab::run(&directory, &case, true);
            println!("Verified {case} 3/3, median {median:.3} ms");
        })
        .unwrap()
        .join()
        .unwrap();
}

fn median_ms(log: &str, case: &str) -> Option<f64> {
    let mut rows = log.lines();
    if rows.next()? != format!("case,{case},{}", vizor_lab::COMMON_REVISION)
        || rows.next_back()? != format!("complete,{case}")
    {
        return None;
    }
    let mut times = Vec::new();
    for row in rows.filter_map(|line| line.strip_prefix("prove,")) {
        let mut fields = row.split(',');
        let index: usize = fields.next()?.parse().ok()?;
        let elapsed: f64 = fields.next()?.parse().ok()?;
        if index != times.len() + 1 || !elapsed.is_finite() || elapsed <= 0. {
            return None;
        }
        times.push(elapsed);
    }
    times.sort_by(f64::total_cmp);
    (times.len() == 3).then(|| times[1])
}

#[test]
fn accepts_only_three_complete_matching_runs() {
    let log = format!(
        "case,pay2,{}\nprove,1,3\nprove,2,1\nprove,3,2\ncomplete,pay2\n",
        vizor_lab::COMMON_REVISION
    );
    assert_eq!(median_ms(&log, "pay2"), Some(2.));
    assert_eq!(median_ms(&log, "pay5"), None);
    assert_eq!(median_ms(&log.replace("prove,3", "prove,2"), "pay2"), None);
    assert_eq!(median_ms(&log.replace("complete,pay2", ""), "pay2"), None);
}
