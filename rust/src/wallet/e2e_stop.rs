//! Debug-only stop points for the Bonsai e2e's interrupted scenario
//! (`integration_test/bonsai_interrupted_*_test.dart`). When the file
//! `e2e-stop-at` next to the wallet DB names a point, the code that reaches it
//! deletes that file, writes `e2e-stopped` with the point and a detail, and ends
//! the process, as if the app were quit right there. Release builds compile
//! [`stop_point`] to nothing.

/// Ends the process at `point` if the e2e armed it for the wallet at `db_path`.
/// `detail`, such as a txid or an address, goes into `e2e-stopped` for the next
/// run to check.
pub(crate) fn stop_point(db_path: &str, point: &str, detail: &str) {
    #[cfg(debug_assertions)]
    {
        let Some(dir) = std::path::Path::new(db_path).parent() else {
            return;
        };
        let armed = dir.join("e2e-stop-at");
        if std::fs::read_to_string(&armed).is_ok_and(|armed| armed.trim() == point) {
            let _ = std::fs::remove_file(&armed);
            let _ = std::fs::write(dir.join("e2e-stopped"), format!("{point} {detail}\n"));
            log::warn!("e2e: stopping the app at {point}");
            std::process::exit(0);
        }
    }
    #[cfg(not(debug_assertions))]
    let _ = (db_path, point, detail);
}
