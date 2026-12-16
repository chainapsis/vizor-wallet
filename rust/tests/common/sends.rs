//! Tests that build real spends use the upgrade-aware chain. The legacy
//! receive and recovery fixtures in the parent module use zcashd.
use super::{create_wallet_with_birthday, path_str, sapling_params, REGTEST_NETWORK};
use rust_lib_zcash_wallet::api::{simple, sync as sync_api};
use std::path::Path;
use std::sync::Once;

#[path = "nu7.rs"]
mod nu7;
pub(crate) use nu7::{latest_height as current_tip_height, lightwalletd_url, mine as mine_blocks};

// The legacy zcashd chain ends at NU6.2. The current proving library only
// builds transactions from NU6.3. Use the same node and consensus settings
// as the upgrade tests, after both scheduled upgrades.
pub fn ensure_send_chain() {
    static START: Once = Once::new();
    START.call_once(|| {
        let (ironwood, nu7) = nu7::configured_heights();
        simple::configure_regtest_ironwood_activation_height(ironwood.try_into().unwrap()).unwrap();
        simple::configure_regtest_nu7_activation_height(nu7.try_into().unwrap()).unwrap();
        nu7::run_harness("up.sh", &["--allow-upgraded"]);
        nu7::mine_to(nu7 + 1);
    });
}

pub fn sync_wallet(path: &Path) {
    nu7::sync(&path_str(path));
}

/// Two logical actions at NU7's marginal fee of 1,000 zatoshi.
pub const CLAIM_FEE: u64 = 2_000;

/// Produce an ordinary shielded payment of the exact requested value. The
/// regtest subsidy can halve while several suites share a chain.
pub fn fund_exact(address: &str, amount_zat: u64) -> String {
    let (dir, funder) = create_wallet_with_birthday("Funder", Some(current_tip_height()));
    let db = dir.path().join("zcash_wallet.db");
    let mut inputs = 0;
    for blocks in [4_u64, 8, 16, 32] {
        nu7::run_harness("fund.sh", &[&funder.unified_address, &blocks.to_string()]);
        mine_blocks(110); // Coinbase maturity plus the wallet confirmation window.
        sync_wallet(&db);
        inputs += blocks;
        let policy = sync_api::get_wallet_fee_policy(path_str(&db), REGTEST_NETWORK.into())
            .expect("post-activation fee policy");
        assert_eq!(policy.minimum_fee_zatoshi, CLAIM_FEE);
        let available = super::get_balance(&db, &funder.account_uuid).spendable;
        if available >= amount_zat + inputs * policy.marginal_fee_zatoshi {
            let id = execute_send(
                &db,
                &funder.account_uuid,
                &funder.mnemonic,
                address,
                amount_zat,
            );
            mine_blocks(10);
            return id;
        }
    }
    panic!("insufficient mining subsidy for the requested funding, start a fresh test chain");
}

pub fn execute_send(
    db_path: &Path,
    sender_account_uuid: &str,
    sender_mnemonic: &str,
    to_address: &str,
    amount_zatoshi: u64,
) -> String {
    let send_flow_id = "regtest-send-flow";
    let proposal = sync_api::propose_send(
        path_str(db_path),
        REGTEST_NETWORK.into(),
        sender_account_uuid.into(),
        send_flow_id.into(),
        to_address.into(),
        amount_zatoshi,
        None,
        None,
    )
    .expect("propose_send");

    let sapling_params = if proposal.needs_sapling_params {
        Some(
            sapling_params().expect(
                "proposal needs Sapling params, but REGTEST_SAPLING_PARAMS_DIR is missing or incomplete",
            ),
        )
    } else {
        None
    };

    let receipt = sync_api::execute_proposal(
        path_str(db_path),
        lightwalletd_url(),
        proposal.proposal_id,
        send_flow_id.into(),
        sender_mnemonic.as_bytes().to_vec(),
        sapling_params.as_ref().map(|p| p.spend_path.clone()),
        sapling_params.as_ref().map(|p| p.output_path.clone()),
    )
    .expect("execute_proposal");
    assert_eq!(receipt.status, "broadcasted", "{:?}", receipt.message);
    receipt.txids
}
