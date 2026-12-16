//! Shared controls for the upgrade-aware Zebra + lightwalletd test chain.
use std::path::PathBuf;
use std::process::Command;

use rust_lib_zcash_wallet::api::{sync as sync_api, wallet as wallet_api};

const NETWORK: &str = "regtest";

pub(super) fn configured_heights() -> (u64, u64) {
    let read = |name: &str, default: u64| {
        std::env::var(name)
            .ok()
            .map(|value| value.parse().expect("activation height must be a u64"))
            .unwrap_or(default)
    };
    (
        read("NU7_REGTEST_NU63_HEIGHT", 300),
        read("NU7_REGTEST_NU7_HEIGHT", 600),
    )
}

fn repo_root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .expect("rust crate must be inside the repository")
        .to_path_buf()
}

pub(super) fn run_harness(script: &str, args: &[&str]) -> String {
    let (nu6_3, nu7) = configured_heights();
    let path = repo_root().join("scripts").join("nu7-regtest").join(script);
    let output = Command::new(path)
        .args(args)
        .current_dir(repo_root())
        .env("NU7_REGTEST_NU63_HEIGHT", nu6_3.to_string())
        .env("NU7_REGTEST_NU7_HEIGHT", nu7.to_string())
        .output()
        .unwrap_or_else(|error| panic!("run {script}: {error}"));
    assert!(
        output.status.success(),
        "{script} failed\nstdout:\n{}\nstderr:\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8_lossy(&output.stdout).trim().to_string()
}

pub(crate) fn lightwalletd_url() -> String {
    let port =
        std::env::var("NU7_REGTEST_LIGHTWALLETD_PORT").unwrap_or_else(|_| "49067".to_string());
    format!("http://127.0.0.1:{port}")
}

pub(crate) fn latest_height() -> u64 {
    wallet_api::get_latest_block_height(lightwalletd_url(), NETWORK.into())
        .expect("read NU7 regtest tip")
}

pub(crate) fn mine(blocks: u64) {
    run_harness("mine.sh", &[&blocks.to_string()]);
}

pub(super) fn mine_to(height: u64) {
    let tip = latest_height();
    if tip < height {
        mine(height - tip);
    }
}

pub(super) fn sync(db_path: &str) {
    sync_api::run_full_sync_blocking(
        db_path.to_string(),
        lightwalletd_url(),
        NETWORK.to_string(),
        1,
    )
    .expect("sync wallet");
}
