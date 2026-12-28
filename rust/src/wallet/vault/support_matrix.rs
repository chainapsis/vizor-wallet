//! Vault's support matrix, imported with the SDK by `scripts/update_vault_sdk.py`.
//!
//! Each row says whether Vault processes a request. Wallet's tests check, per
//! row, whether Wallet builds that request: the ordinary rows next to the
//! Vault send pipeline, the Quantum-Safe and transparent rows next to the
//! Quantum-Safe pipeline. Wallet must build a row's request exactly when Vault
//! processes it, unless the row lists a known gap with Wallet's side that
//! Wallet has not yet closed (`CLOSED_GAPS`), or spends Sapling outside the pool
//! migration (`SAPLING_MOVE_ROWS`).

use serde_json::Value;

const MATRIX: &str = "vendor/vault-host/fixtures/support-matrix/v1.json";

/// Rows whose Vault side is ready while the Wallet lane that builds them has
/// not landed. Wallet must still not build them; a lane removes its rows when
/// it does. Every id must be a matrix row.
pub(crate) const PENDING: &[(&str, &str)] = &[];

/// The Wallet lane a pending row waits for.
pub(crate) fn pending_lane(id: &str) -> Option<&'static str> {
    PENDING
        .iter()
        .find(|(row, _)| *row == id)
        .map(|(_, lane)| *lane)
}

/// Known gaps that Wallet has closed, ahead of the Vault revision that drops
/// them from the matrix. The matrix is pinned to its Vault source, so it is
/// never edited here. Each entry must still be a listed gap in which Wallet
/// does not build a request that Vault processes. Once a refreshed SDK drops
/// the gap, the entry fails and must be removed.
const CLOSED_GAPS: [&str; 0] = [];

/// The Sapling rows Wallet builds. Vault still reviews Sapling payments, but
/// `ordinary_send_spend_pools` keeps Sapling out of every send, so its notes
/// leave only through the pool migration. The tests below each pipeline check
/// this list against what Wallet builds, and Vault's
/// `scripts/check-wallet-parity.py` reads it.
const SAPLING_MOVE_ROWS: [&str; 1] = ["ordinary-sapling-own-ironwood"];

#[derive(Debug)]
pub(crate) struct Row {
    pub(crate) id: String,
    pub(crate) mode: String,
    pub(crate) funding: String,
    pub(crate) recipient: String,
    pub(crate) output_pool: Option<String>,
    /// `payment` or `voting_delegation`.
    pub(crate) review: Option<String>,
    pub(crate) vault_processes: bool,
    /// What Wallet must do: Vault's result, or the known gap's Wallet side.
    /// False for a [`PENDING`] row.
    pub(crate) wallet_creates: bool,
    /// The public sample Vault checks the row with.
    pub(crate) sample: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Pipeline {
    /// `vault_send::Ordinary`: one round of a one-step proposal or a TEX pair.
    Ordinary,
    /// A single signing round containing one or two version 7 members.
    QuantumSafe,
    /// `vault_send::Migration`: one Immediate Ironwood migration transaction.
    Migration,
}

impl Row {
    /// The Wallet pipeline that would build this row's request. Shielding uses an ordinary payment round.
    pub(crate) fn pipeline(&self) -> Pipeline {
        if self.sample.starts_with("immediate_migration:") {
            return Pipeline::Migration;
        }
        match (self.mode.as_str(), self.funding.as_str()) {
            ("ordinary", "transparent")
                if self.recipient == "own_shielded"
                    && self.review.as_deref() == Some("payment") =>
            {
                Pipeline::Ordinary
            }
            ("ordinary", "orchard") if self.output_pool.as_deref() == Some("quantum_safe") => {
                Pipeline::QuantumSafe
            }
            ("ordinary", "quantum_safe" | "transparent") => Pipeline::QuantumSafe,
            ("ordinary" | "batch" | "voting", "orchard" | "sapling") => Pipeline::Ordinary,
            other => panic!("{}: no Wallet pipeline for {other:?}", self.id),
        }
    }
}

fn text(value: &Value) -> String {
    value.as_str().unwrap().to_owned()
}

pub(crate) fn rows() -> Vec<Row> {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(MATRIX);
    let matrix: Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    assert_eq!(matrix["schema"], "vizor.vault.support-matrix.v1");
    let rows: Vec<Row> = matrix["rows"]
        .as_array()
        .unwrap()
        .iter()
        .map(|row| {
            let vault_processes = row["vault"]["processes"].as_bool().unwrap();
            let gap = &row["known_gap"];
            let id = text(&row["id"]);
            let closed = CLOSED_GAPS.contains(&id.as_str());
            let wallet_creates = if gap.is_null() {
                assert!(!closed, "{id}: Vault's matrix no longer lists this gap");
                vault_processes
            } else if closed {
                assert!(
                    vault_processes && !gap["wallet_creates"].as_bool().unwrap(),
                    "{id}: not a gap that Wallet closes by building the request"
                );
                vault_processes
            } else {
                gap["wallet_creates"].as_bool().unwrap()
            } && pending_lane(&id).is_none();
            let wallet_creates = wallet_creates
                && (row["funding"] != "sapling" || SAPLING_MOVE_ROWS.contains(&id.as_str()));
            Row {
                id,
                mode: text(&row["mode"]),
                funding: text(&row["funding"]),
                recipient: text(&row["recipient"]),
                output_pool: row["output_pool"].as_str().map(str::to_owned),
                review: row["vault"]["review"].as_str().map(str::to_owned),
                vault_processes,
                wallet_creates,
                sample: text(&row["sample"]),
            }
        })
        .collect();
    assert!(!rows.is_empty());
    for closed in CLOSED_GAPS {
        assert!(
            rows.iter().any(|row| row.id == closed),
            "{closed}: no such row in Vault's matrix"
        );
    }
    for id in SAPLING_MOVE_ROWS {
        assert!(
            rows.iter()
                .any(|row| row.id == id && row.funding == "sapling" && row.vault_processes),
            "{id}: not a Sapling row that Vault processes"
        );
    }
    rows
}

/// Failures that mean the test account was not ready, not that Wallet
/// refused the request. A gap may never rest on one of them.
const SETUP_FAILURES: [&str; 6] = [
    "Not enough",
    "must sync",
    "not active",
    "not activated",
    "Account not found",
    "Proposal not found",
];

/// Panics when a Wallet refusal is really a test setup failure.
pub(crate) fn require_refusal(row: &Row, error: &str) {
    assert!(
        !SETUP_FAILURES.iter().any(|setup| error.contains(setup)),
        "{}: Wallet failed for a setup reason, not a refusal: {error}",
        row.id
    );
}

#[test]
fn every_row_has_one_wallet_pipeline_and_gaps_are_disagreements() {
    let matrix: Value = serde_json::from_slice(
        &std::fs::read(std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(MATRIX)).unwrap(),
    )
    .unwrap();
    let rows = rows();
    for (row, raw) in rows.iter().zip(matrix["rows"].as_array().unwrap()) {
        row.pipeline();
        if !raw["known_gap"].is_null() && !CLOSED_GAPS.contains(&row.id.as_str()) {
            assert_ne!(row.wallet_creates, row.vault_processes, "{}", row.id);
        }
    }
    for (id, lane) in PENDING {
        assert!(
            rows.iter().any(|row| row.id == *id),
            "{id}: pending for {lane} but not a matrix row"
        );
    }
}
