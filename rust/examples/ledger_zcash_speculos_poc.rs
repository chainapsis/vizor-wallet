//! Developer harness for exercising Vizor's production Ledger PCZT serializer
//! and finalizer against a Zcash app running in Speculos.

#[path = "ledger_zcash_speculos_poc/gift_card.rs"]
mod gift_card;
#[path = "ledger_zcash_speculos_poc/migration.rs"]
mod migration;
#[path = "ledger_zcash_speculos_poc/regtest.rs"]
mod regtest;
#[path = "ledger_zcash_speculos_poc/user_address.rs"]
mod user_address;
#[path = "support/voting_fixture.rs"]
mod voting;

use std::{
    env, fs,
    io::{Read, Write},
    net::TcpStream,
    path::PathBuf,
    process,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    thread,
    time::Duration,
};

use rust_lib_zcash_wallet::api::ledger::{
    ledger_build_pczt_full_signing_apdu_plan, ledger_build_ufvk_apdu_plan, ledger_device_app,
    ledger_export_account, ledger_finalize_mobile_pczt_full_signing,
    ledger_parse_mobile_ufvk_responses, ledger_sign_pczt_full,
    ledger_validate_device_account_response, LedgerApduCommand, LedgerAppSupport,
};
use rust_lib_zcash_wallet::{api::wallet::import_hardware_account, wallet::network::WalletNetwork};
use serde_json::{json, Value};
use transparent::{
    address::TransparentAddress,
    bundle::{OutPoint, TxOut},
    keys::{NonHardenedChildIndex, TransparentKeyScope},
};
use url::Url;
use zcash_address::{ToAddress, ZcashAddress};
use zcash_keys::keys::{transparent::gap_limits::GapLimits, UnifiedFullViewingKey};
use zcash_primitives::transaction::{
    builder::{BuildConfig, Builder, BundlePadding, PcztResult},
    fees::zip317,
    txid::{to_txid, TxIdDigester},
    TxVersion,
};
use zcash_protocol::{
    consensus::{BlockHeight, NetworkConstants, NetworkType, NetworkUpgrade, Parameters},
    memo::MemoBytes,
    value::Zatoshis,
};

use pczt::roles::{creator::Creator, io_finalizer::IoFinalizer, updater::Updater};
use shardtree::error::ShardTreeError;
use voting_crypto_deps::rand::rngs::OsRng;
use zcash_client_backend::{
    data_api::{transparent_ledger::TransparentLedgerMode, WalletCommitmentTrees, WalletWrite},
    wallet::WalletTransparentOutput,
};
use zcash_client_sqlite::{util::SystemClock, wallet::commitment_tree, WalletDb};

const DEFAULT_API_URL: &str = "http://127.0.0.1:5000";
const APDU_TIMEOUT: Duration = Duration::from_secs(5 * 60);
const API_TIMEOUT: Duration = Duration::from_secs(3);
// The harness can sign immediately after export, without the product's page
// transitions. Let Speculos finish its UFVK status screen before the next APDU.
const SPECULOS_UFVK_STATUS_WAIT: Duration = Duration::from_secs(4);
const BOLOS_CLA: u8 = 0xb0;
const GET_APP_AND_VERSION: u8 = 0x01;
const MINIMUM_ZCASH_APP_VERSION: (u64, u64, u64) = (3, 9, 3);
/// The canary exercises whichever app build is under test, so Vizor's app
/// version policy must not decide what reaches the device.
const CANARY_APP_SUPPORT: LedgerAppSupport = LedgerAppSupport {
    memo_hash: true,
    nu7_branch: true,
    orchard_to_ironwood: true,
    user_address: false,
    nu8_branch: true,
};
/// The fixture wallet's only transparent UTXO, held at external index 0. The
/// shielding, swap, pay, and TEX step 1 fixtures all spend it: each scenario
/// runs on its own copy of the wallet DB, and hardware broadcasts withhold any
/// transparent input the wallet does not hold.
const FIXTURE_UTXO_TXID: [u8; 32] = [1; 32];
const FIXTURE_UTXO_VALUE: Zatoshis = Zatoshis::const_from_u64(1_000_000);

fn main() {
    if let Err(error) = run() {
        eprintln!("Ledger Speculos PoC error: {error}");
        process::exit(1);
    }
}

fn run() -> Result<(), String> {
    let args = env::args().skip(1).collect::<Vec<_>>();
    if args.first().is_some_and(|arg| arg == "address-smoke") {
        return user_address::run(&args);
    }
    if args
        .iter()
        .any(|arg| matches!(arg.as_str(), "--help" | "-h"))
    {
        println!("{}", usage());
        return Ok(());
    }
    if args.first().is_some_and(|arg| arg.starts_with("regtest-")) {
        return regtest::run(&args);
    }
    let config = Config::parse(args)?;
    if config.desktop_smoke {
        return run_desktop_smoke(config);
    }
    if config.prepare_fixture {
        return run_prepare_fixture(config);
    }
    if config.smoke {
        return run_smoke(config);
    }
    run_file(config)
}

fn run_desktop_smoke(config: Config) -> Result<(), String> {
    if config.network != "main" {
        return Err("Speculos desktop smoke mode currently supports mainnet only".into());
    }
    let client = SpeculosClient::new(&config.api_url)?;
    let signing_api_url = config.signing_api_url.as_deref().ok_or(
        "Desktop smoke mode requires --signing-api-url for the configured signing instance",
    )?;
    let signing_client = SpeculosClient::new(signing_api_url)?;
    signing_client.require_supported_zcash_app()?;

    // Read the app on its own session and hold export and signing to it, as
    // the product's USB readiness does.
    let app_version = ledger_device_app()?.app_version;
    let app_support = desktop_smoke_app_support(&app_version)?;
    println!("app_version={app_version} app_support={app_support:?}");
    let approval = config
        .auto_approve
        .then(|| ApprovalWorker::start(client.clone()));
    let export_result = ledger_export_account(0, config.network.clone(), app_version.clone());
    let automated_ufvk_review = approval
        .map(ApprovalWorker::finish)
        .transpose()?
        .unwrap_or(false);
    let export = export_result.map_err(|error| format!("Desktop UFVK export failed: {error}"))?;
    thread::sleep(SPECULOS_UFVK_STATUS_WAIT);

    let temp_dir =
        tempfile::tempdir().map_err(|error| format!("Create desktop smoke directory: {error}"))?;
    let db_path = temp_dir.path().join("wallet.db");
    let db_path = db_path.to_string_lossy().into_owned();
    let account = import_hardware_account(
        db_path.clone(),
        config.network.clone(),
        "Speculos Ledger".into(),
        export.ufvk.clone(),
        export.seed_fingerprint.clone(),
        export.account_index,
        None,
        "ledger".into(),
        None,
        None,
    )?;
    let pczt = transparent_smoke_pczt(&export.ufvk, &export.seed_fingerprint)?;
    let parsed = pczt::Pczt::parse(&pczt.bytes)
        .map_err(|error| format!("Parse desktop smoke PCZT: {error:?}"))?;
    println!(
        "pczt_tx_version={} pczt_consensus_branch_id={:#010x}",
        parsed.global().tx_version(),
        parsed.global().consensus_branch_id()
    );
    let plan = ledger_build_pczt_full_signing_apdu_plan(
        db_path.clone(),
        account.account_uuid.clone(),
        pczt.bytes.clone(),
        config.network.clone(),
        app_support,
    )?;
    verify_smoke_account_preflight(&signing_client, &plan)?;
    let approval = config
        .auto_approve
        .then(|| ApprovalWorker::start(signing_client));
    let signed_result = ledger_sign_pczt_full(
        db_path,
        account.account_uuid,
        pczt.bytes.clone(),
        config.network,
        app_support,
        Some(app_version),
    );
    let automated_signing_review = approval
        .map(ApprovalWorker::finish)
        .transpose()?
        .unwrap_or(false);
    let signed = signed_result.map_err(|error| format!("Desktop signing failed: {error}"))?;
    if signed == pczt.bytes {
        return Err("Desktop Ledger transport returned the unsigned PCZT unchanged".into());
    }
    if let Some(output_path) = config.output_path {
        fs::write(&output_path, &signed)
            .map_err(|error| format!("Write {}: {error}", output_path.display()))?;
        println!("signed_pczt={}", output_path.display());
    }
    println!("automated_ufvk_review={automated_ufvk_review}");
    println!("automated_signing_review={automated_signing_review}");
    println!("speculos_desktop_smoke=passed");
    Ok(())
}

fn run_prepare_fixture(config: Config) -> Result<(), String> {
    if config.network != "main" {
        return Err("Speculos fixture preparation currently supports mainnet only".into());
    }
    let db_path = config.db_path.ok_or_else(usage)?;
    let pczt_path = config.pczt_path.ok_or_else(usage)?;
    let metadata_path = config.metadata_path.ok_or_else(usage)?;
    let client = SpeculosClient::new(&config.api_url)?;
    client.require_supported_zcash_app()?;
    let (export, automated_review) =
        export_account_from_speculos(&client, &config.network, config.auto_approve)?;
    let (account_uuid, pczt) = prepare_fixture_wallet(
        &db_path,
        &config.network,
        &export.ufvk,
        &export.seed_fingerprint,
        export.account_index,
    )?;
    fs::write(&pczt_path, &pczt.bytes)
        .map_err(|error| format!("Write {}: {error}", pczt_path.display()))?;
    let tex_pczts = tex_smoke_pczts(&export.ufvk, &export.seed_fingerprint)?;
    let tex_step_1_path = pczt_path.with_extension("tex-step-1.pczt");
    let tex_step_2_path = pczt_path.with_extension("tex-step-2.pczt");
    fs::write(&tex_step_1_path, &tex_pczts.step_1)
        .map_err(|error| format!("Write {}: {error}", tex_step_1_path.display()))?;
    fs::write(&tex_step_2_path, &tex_pczts.step_2)
        .map_err(|error| format!("Write {}: {error}", tex_step_2_path.display()))?;
    // A filtered import run must not depend on the voting SDK fixture.
    let voting = if std::env::var("VIZOR_LEDGER_E2E_SKIP_VOTING_FIXTURE").as_deref() == Ok("true") {
        None
    } else {
        let voting_db =
            zcash_voting::round::VotingDb::open(":memory:").map_err(|e| e.to_string())?;
        voting_db.set_wallet_id("speculos-ledger-voting");
        let voting_requests =
            voting::signing_requests(&export.ufvk, &export.seed_fingerprint, &voting_db, true)?;
        let voting_bundle_1 = &voting_requests[0];
        let voting_bundle_2 = &voting_requests[1];
        let voting_bundle_1_path = pczt_path.with_extension("voting-bundle-1.pczt");
        let voting_bundle_2_path = pczt_path.with_extension("voting-bundle-2.pczt");
        fs::write(&voting_bundle_1_path, &voting_bundle_1.redacted_pczt_bytes)
            .map_err(|error| format!("Write {}: {error}", voting_bundle_1_path.display()))?;
        fs::write(&voting_bundle_2_path, &voting_bundle_2.redacted_pczt_bytes)
            .map_err(|error| format!("Write {}: {error}", voting_bundle_2_path.display()))?;
        Some((
            voting_bundle_1_path,
            voting_bundle_2_path,
            voting_bundle_1.action_index,
            voting_bundle_2.action_index,
        ))
    };
    let orchard_spend = post_ironwood_orchard_spend_pczt(&export.ufvk, &export.seed_fingerprint)?;
    let orchard_to_ironwood_path = pczt_path.with_extension("orchard-to-ironwood-v6.pczt");
    fs::write(&orchard_to_ironwood_path, &orchard_spend)
        .map_err(|error| format!("Write {}: {error}", orchard_to_ironwood_path.display()))?;
    let gift_card_account = config
        .gift_card_db_path
        .as_deref()
        .map(|path| gift_card::prepare_wallet(path, &export.ufvk, &export.seed_fingerprint))
        .transpose()?;
    let migration_account = config
        .migration_db_path
        .as_deref()
        .map(|path| {
            migration::prepare_wallet(
                path,
                &export.ufvk,
                &export.seed_fingerprint,
                export.account_index,
            )
        })
        .transpose()?;
    let metadata = json!({
        "appVersion": client.app_and_version()?.1,
        "accountUuid": account_uuid,
        "ufvk": export.ufvk,
        "seedFingerprint": hex::encode(export.seed_fingerprint),
        "accountIndex": export.account_index,
        "transparentAddress": pczt.transparent_address,
        "texAddress": tex_pczts.tex_address,
        "dbPath": db_path,
        "pcztPath": pczt_path,
        "texStep1PcztPath": tex_step_1_path,
        "texStep2PcztPath": tex_step_2_path,
        "votingBundle1PcztPath": voting.as_ref().map(|v| &v.0),
        "votingBundle2PcztPath": voting.as_ref().map(|v| &v.1),
        "votingBundle1ActionIndex": voting.as_ref().map(|v| &v.2),
        "votingBundle2ActionIndex": voting.as_ref().map(|v| &v.3),
        "orchardToIronwoodV6PcztPath": orchard_to_ironwood_path,
        "giftCardAccountUuid": gift_card_account,
        "migrationAccountUuid": migration_account,
    });
    fs::write(&metadata_path, metadata.to_string())
        .map_err(|error| format!("Write {}: {error}", metadata_path.display()))?;
    println!("automated_ufvk_review={automated_review}");
    println!("fixture_metadata={}", metadata_path.display());
    println!("fixture_pczt={}", pczt_path.display());
    println!("speculos_fixture=prepared");
    Ok(())
}

/// Builds the wallet every Speculos scenario starts from: the imported Ledger
/// account, a synthetic chain tip, and the fixture's one transparent UTXO
/// ([`FIXTURE_UTXO_TXID`]). Returns the account UUID and the shielding PCZT.
fn prepare_fixture_wallet(
    db_path: &str,
    network: &str,
    ufvk: &str,
    seed_fingerprint: &[u8],
    account_index: u32,
) -> Result<(String, TransparentSmokePczt), String> {
    let account = import_hardware_account(
        db_path.to_owned(),
        network.to_owned(),
        "Speculos Ledger".into(),
        ufvk.to_owned(),
        seed_fingerprint.to_vec(),
        account_index,
        None,
        "ledger".into(),
        None,
        None,
    )?;
    let pczt = transparent_smoke_pczt(ufvk, seed_fingerprint)?;
    let mut db = WalletDb::for_path(db_path, WalletNetwork::Main, SystemClock, OsRng)
        .map_err(|error| format!("Open fixture wallet DB: {error}"))?
        .with_transparent_ledger_mode(TransparentLedgerMode::Public);
    // After NU7, so the PCZTs the app builds from this wallet carry its branch.
    let chain_tip = BlockHeight::from_u32(3_600_000);
    db.update_chain_tip(chain_tip)
        .map_err(|error| format!("Set fixture chain tip: {error}"))?;
    // Anchors sit at least one block behind the tip, so checkpoint the block below it too.
    for height in [chain_tip - 1, chain_tip] {
        let sapling_checkpoint: Result<_, ShardTreeError<commitment_tree::Error>> =
            db.with_sapling_tree_mut(|tree| tree.checkpoint(height));
        sapling_checkpoint.map_err(|error| format!("Checkpoint fixture Sapling tree: {error}"))?;
        let orchard_checkpoint: Result<_, ShardTreeError<commitment_tree::Error>> =
            db.with_orchard_tree_mut(|tree| tree.checkpoint(height));
        orchard_checkpoint.map_err(|error| format!("Checkpoint fixture Orchard tree: {error}"))?;
        let ironwood_checkpoint: Result<_, ShardTreeError<commitment_tree::Error>> =
            db.with_ironwood_tree_mut(|tree| tree.checkpoint(height));
        ironwood_checkpoint
            .map_err(|error| format!("Checkpoint fixture Ironwood tree: {error}"))?;
    }
    let transparent_utxo = WalletTransparentOutput::from_parts(
        OutPoint::new(FIXTURE_UTXO_TXID, 0),
        TxOut::new(
            FIXTURE_UTXO_VALUE,
            pczt.transparent_receiver.script().into(),
        ),
        Some(chain_tip),
        None,
        None,
        None,
    )
    .ok_or("Build fixture transparent UTXO")?;
    db.put_received_transparent_utxo(&transparent_utxo)
        .map_err(|error| format!("Store fixture transparent UTXO: {error}"))?;
    drop(db);
    let conn = rusqlite::Connection::open(db_path)
        .map_err(|error| format!("Reopen fixture wallet DB: {error}"))?;
    // This isolated fixture represents a recovered wallet, not a live discovery
    // run. External index 0 holds the synthetic UTXO; both trailing gaps are
    // exhausted. complete=2 means both scopes passed the account-level check.
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS ext_vizor_ledger_initial_discovery (
            account_uuid BLOB NOT NULL, key_scope INTEGER NOT NULL CHECK(key_scope IN (0,1)),
            tip_height INTEGER NOT NULL, tip_hash BLOB NOT NULL,
            next_index INTEGER NOT NULL, unused INTEGER NOT NULL, complete INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY(account_uuid,key_scope))",
    )
    .map_err(|error| format!("Create fixture Ledger discovery table: {error}"))?;
    let account_id = uuid::Uuid::parse_str(&account.account_uuid)
        .map_err(|error| format!("Decode fixture account UUID: {error}"))?;
    let gaps = GapLimits::default();
    for (scope, used, gap) in [(0, 1, gaps.external()), (1, 0, gaps.internal())] {
        conn.execute(
            "INSERT INTO ext_vizor_ledger_initial_discovery
                (account_uuid,key_scope,tip_height,tip_hash,next_index,unused,complete)
             VALUES (?1,?2,?3,?4,?5,?6,2)",
            rusqlite::params![
                account_id.as_bytes().as_slice(),
                scope,
                u32::from(chain_tip),
                [0u8; 32].as_slice(), // Synthetic checkpoint; no live chain is queried.
                used + gap,
                gap,
            ],
        )
        .map_err(|error| format!("Complete fixture Ledger discovery scope {scope}: {error}"))?;
    }
    drop(conn);
    let shielding = rust_lib_zcash_wallet::api::sync::get_ledger_shielding_progress(
        db_path.to_owned(),
        network.to_owned(),
        account.account_uuid.clone(),
    )
    .map_err(|error| format!("Validate fixture Ledger shielding readiness: {}", error.message))?;
    if shielding.input_count != 1 || shielding.below_threshold {
        return Err("Ledger fixture must have one shieldable transparent input".into());
    }
    let conn = rusqlite::Connection::open(db_path)
        .map_err(|error| format!("Reopen prepared fixture wallet DB: {error}"))?;
    conn.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);")
        .map_err(|error| format!("Checkpoint fixture wallet DB: {error}"))?;
    drop(conn);
    Ok((account.account_uuid, pczt))
}

fn run_file(config: Config) -> Result<(), String> {
    let db_path = config.db_path.ok_or_else(usage)?;
    let account_uuid = config.account_uuid.ok_or_else(usage)?;
    let pczt_path = config.pczt_path.ok_or_else(usage)?;
    let output_path = config
        .output_path
        .unwrap_or_else(|| pczt_path.with_extension("signed.pczt"));
    let pczt =
        fs::read(&pczt_path).map_err(|error| format!("Read {}: {error}", pczt_path.display()))?;
    let plan = ledger_build_pczt_full_signing_apdu_plan(
        db_path.clone(),
        account_uuid.clone(),
        pczt.clone(),
        config.network.clone(),
        CANARY_APP_SUPPORT,
    )?;
    if plan.commands.is_empty() {
        return Err("Vizor produced an empty Ledger signing plan".into());
    }

    let client = SpeculosClient::new(&config.api_url)?;
    let key_response = client.exchange_apdu(&plan.device_account_key_request)?;
    ledger_validate_device_account_response(plan.expected_device_public_key, key_response)?;
    let (responses, automated_review) =
        exchange_signing_plan(&client, &plan.commands, config.auto_approve)?;

    let signed = ledger_finalize_mobile_pczt_full_signing(
        db_path,
        account_uuid,
        pczt.clone(),
        config.network,
        responses,
    )?;
    if signed == pczt {
        return Err("Vizor finalizer returned the unsigned PCZT unchanged".into());
    }
    fs::write(&output_path, &signed)
        .map_err(|error| format!("Write {}: {error}", output_path.display()))?;
    println!("automated_review={automated_review}");
    println!("signed_pczt={}", output_path.display());
    Ok(())
}

fn run_smoke(config: Config) -> Result<(), String> {
    if config.network != "main" {
        return Err("Speculos smoke mode currently supports mainnet only".into());
    }
    let client = SpeculosClient::new(&config.api_url)?;
    let signing_api_url = config.signing_api_url.as_deref().ok_or(
        "Smoke mode requires --signing-api-url for a Speculos instance using the same seed",
    )?;
    let signing_client = SpeculosClient::new(signing_api_url)?;
    let (export, automated_ufvk_review) =
        export_account_from_speculos(&client, &config.network, config.auto_approve)?;

    let temp_dir =
        tempfile::tempdir().map_err(|error| format!("Create smoke directory: {error}"))?;
    let db_path = temp_dir.path().join("wallet.db");
    let db_path = db_path.to_string_lossy().into_owned();
    let account = import_hardware_account(
        db_path.clone(),
        config.network.clone(),
        "Speculos Ledger".into(),
        export.ufvk.clone(),
        export.seed_fingerprint.clone(),
        export.account_index,
        None,
        "ledger".into(),
        None,
        None,
    )?;
    let pczt = transparent_smoke_pczt(&export.ufvk, &export.seed_fingerprint)?;
    let plan = ledger_build_pczt_full_signing_apdu_plan(
        db_path.clone(),
        account.account_uuid.clone(),
        pczt.bytes.clone(),
        config.network.clone(),
        CANARY_APP_SUPPORT,
    )?;
    verify_smoke_account_preflight(&signing_client, &plan)?;
    let (responses, automated_signing_review) =
        exchange_signing_plan(&signing_client, &plan.commands, config.auto_approve)?;
    let signed = ledger_finalize_mobile_pczt_full_signing(
        db_path,
        account.account_uuid,
        pczt.bytes.clone(),
        config.network,
        responses,
    )?;
    if signed == pczt.bytes {
        return Err("Vizor finalizer returned the smoke PCZT unchanged".into());
    }
    if let Some(output_path) = config.output_path {
        fs::write(&output_path, &signed)
            .map_err(|error| format!("Write {}: {error}", output_path.display()))?;
        println!("signed_pczt={}", output_path.display());
    }
    println!("automated_ufvk_review={automated_ufvk_review}");
    println!("automated_signing_review={automated_signing_review}");
    println!("speculos_smoke=passed");
    Ok(())
}

fn verify_smoke_account_preflight(
    client: &SpeculosClient,
    plan: &rust_lib_zcash_wallet::api::ledger::LedgerPcztApduPlan,
) -> Result<(), String> {
    let key_response = client.exchange_apdu(&plan.device_account_key_request)?;
    let mut wrong_key = plan.expected_device_public_key.clone();
    wrong_key[1] ^= 1;
    let mismatch = ledger_validate_device_account_response(wrong_key, key_response.clone())
        .expect_err("a different account key must fail before PCZT exchange");
    if !mismatch.starts_with("ledger_signature_mismatch:") {
        return Err(format!(
            "Unexpected account-key mismatch result: {mismatch}"
        ));
    }
    ledger_validate_device_account_response(plan.expected_device_public_key.clone(), key_response)?;
    println!("device_account_preflight=passed");
    Ok(())
}

fn export_account_from_speculos(
    client: &SpeculosClient,
    network: &str,
    auto_approve: bool,
) -> Result<
    (
        rust_lib_zcash_wallet::api::ledger::LedgerAccountExport,
        bool,
    ),
    String,
> {
    let ufvk_plan = ledger_build_ufvk_apdu_plan(0, network.into())?;
    let approval = auto_approve.then(|| ApprovalWorker::start(client.clone()));
    let first = client.exchange_apdu(&ufvk_plan.first);
    let automated_review = approval
        .map(ApprovalWorker::finish)
        .transpose()?
        .unwrap_or(false);
    let first = first.map_err(|error| format!("UFVK first APDU failed: {error}"))?;
    println!("ufvk_apdu=1 status={:#06x}", response_status(&first)?);
    let first_payload = first
        .get(..first.len().saturating_sub(2))
        .ok_or("UFVK first response is missing a status word")?;
    let declared_len = first_payload
        .get(..2)
        .map(|prefix| 2 + u16::from_be_bytes([prefix[0], prefix[1]]) as usize)
        .ok_or("UFVK first response is missing its length prefix")?;
    let mut ufvk_responses = vec![first];
    while ufvk_responses
        .iter()
        .map(|response| response.len().saturating_sub(2))
        .sum::<usize>()
        < declared_len
    {
        let continuation = client
            .exchange_apdu(&ufvk_plan.continuation)
            .map_err(|error| format!("UFVK continuation APDU failed: {error}"))?;
        println!(
            "ufvk_apdu={} status={:#06x}",
            ufvk_responses.len() + 1,
            response_status(&continuation)?
        );
        if continuation.len() <= 2 {
            return Err("UFVK continuation ended before the declared length".into());
        }
        ufvk_responses.push(continuation);
    }
    let export = ledger_parse_mobile_ufvk_responses(0, network.to_string(), ufvk_responses)?;
    thread::sleep(SPECULOS_UFVK_STATUS_WAIT);
    Ok((export, automated_review))
}

fn exchange_signing_plan(
    client: &SpeculosClient,
    commands: &[LedgerApduCommand],
    auto_approve: bool,
) -> Result<(Vec<Vec<u8>>, bool), String> {
    client.require_supported_zcash_app()?;
    let mut responses = Vec::with_capacity(commands.len());
    let mut automated_review = false;
    for (index, command) in commands.iter().enumerate() {
        let finishes_pczt = matches!(command.ins, 0x56 | 0x58) && command.p2 == 0x01;
        let approval = if finishes_pczt && auto_approve {
            Some(ApprovalWorker::start(client.clone()))
        } else {
            None
        };
        println!(
            "sending_apdu={}/{} ins={:#04x} p1={:#04x} p2={:#04x} data_len={}",
            index + 1,
            commands.len(),
            command.ins,
            command.p1,
            command.p2,
            command.data.len()
        );
        std::io::stdout()
            .flush()
            .map_err(|error| format!("Flush APDU progress: {error}"))?;
        let response = client.exchange_apdu(command);
        let approval_result = approval.map(ApprovalWorker::finish).transpose()?;
        automated_review |= approval_result.unwrap_or(false);
        let response = response.map_err(|error| {
            format!(
                "APDU {}/{} (INS {:#04x}) failed: {error}",
                index + 1,
                commands.len(),
                command.ins
            )
        })?;
        let status = response_status(&response)?;
        println!(
            "apdu={}/{} ins={:#04x} p1={:#04x} p2={:#04x} data_len={} status={:#06x}",
            index + 1,
            commands.len(),
            command.ins,
            command.p1,
            command.p2,
            command.data.len(),
            status
        );
        if status != 0x9000 {
            return Err(format!(
                "Speculos rejected APDU {}/{} (INS {:#04x}) with status {:#06x}",
                index + 1,
                commands.len(),
                command.ins,
                status
            ));
        }
        responses.push(response);
    }
    Ok((responses, automated_review))
}

#[derive(Clone, Copy, Debug)]
struct PreIronwoodMainNetwork;

impl Parameters for PreIronwoodMainNetwork {
    fn network_type(&self) -> NetworkType {
        NetworkType::Main
    }

    fn activation_height(&self, nu: NetworkUpgrade) -> Option<BlockHeight> {
        // List the active upgrades so one added later stays inactive.
        match nu {
            NetworkUpgrade::Overwinter
            | NetworkUpgrade::Sapling
            | NetworkUpgrade::Blossom
            | NetworkUpgrade::Heartwood
            | NetworkUpgrade::Canopy
            | NetworkUpgrade::Nu5
            | NetworkUpgrade::Nu6
            | NetworkUpgrade::Nu6_1
            | NetworkUpgrade::Nu6_2 => Some(BlockHeight::from_u32(1)),
            // The hardware matrix turns every later upgrade on, NU8 included, to check
            // whether the app signs on an NU8 chain.
            _ if std::env::var_os("VIZOR_LEDGER_SMOKE_ALL_UPGRADES").is_some() => {
                Some(BlockHeight::from_u32(1))
            }
            _ => None,
        }
    }
}

struct TransparentSmokePczt {
    bytes: Vec<u8>,
    transparent_address: String,
    transparent_receiver: TransparentAddress,
}

struct TexSmokePczts {
    step_1: Vec<u8>,
    step_2: Vec<u8>,
    tex_address: String,
}

/// Builds the post-NU6.3 Ledger Orchard-spend canary: the V6
/// Orchard-V2-to-Ironwood transaction used by an ordinary Send.
///
/// Private-migration Orchard self/intermediate stages are intentionally absent:
/// that mode is disabled for Ledger accounts and its 16-action padding exceeds
/// Vizor's 10-action Ledger serialization limit. Ordinary non-Ironwood sends
/// are either re-proposed as V5 or rejected by the cross-address restriction.
fn post_ironwood_orchard_spend_pczt(
    ufvk: &str,
    seed_fingerprint: &[u8],
) -> Result<Vec<u8>, String> {
    use orchard::{
        keys::Scope,
        note::{NoteVersion, RandomSeed, Rho},
        tree::{MerkleHashOrchard, MerklePath},
        value::NoteValue,
        Note,
    };

    let ufvk = UnifiedFullViewingKey::decode(&WalletNetwork::Main, ufvk)
        .map_err(|error| format!("Decode Speculos UFVK for Orchard fixture: {error}"))?;
    let fvk = ufvk
        .orchard()
        .cloned()
        .ok_or("Speculos UFVK has no Orchard full viewing key")?;
    let source_recipient = fvk.address_at(0u32, Scope::Internal);
    let rho = Rho::from_bytes(&[0x31; 32])
        .into_option()
        .ok_or("Build Orchard fixture rho")?;
    let rseed = (0u8..=255)
        .find_map(|byte| RandomSeed::from_bytes([byte; 32], &rho).into_option())
        .ok_or("Build Orchard fixture random seed")?;
    let note = Note::from_parts(
        source_recipient,
        NoteValue::from_raw(1_000_000),
        rho,
        rseed,
        NoteVersion::V2,
    )
    .into_option()
    .ok_or("Build Orchard V2 fixture note")?;
    let zero = MerkleHashOrchard::from_bytes(&[0; 32])
        .into_option()
        .ok_or("Build Orchard fixture empty Merkle node")?;
    let merkle_path = MerklePath::from_parts(0, [zero; 32]);
    let anchor = merkle_path.root(note.commitment().into());

    let mut crossing_builder = Builder::new(
        WalletNetwork::Main,
        BlockHeight::from_u32(4_000_000),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: Some(anchor.into()),
            ironwood_anchor: Some(orchard::Anchor::empty_tree()),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::UNPADDED,
        },
    );
    crossing_builder
        .add_orchard_spend::<zip317::FeeRule>(fvk.clone(), note, merkle_path)
        .map_err(|error| format!("Add Orchard-to-Ironwood fixture spend: {error:?}"))?;
    crossing_builder
        .add_ironwood_output::<zip317::FeeRule>(
            Some(fvk.to_ovk(Scope::Internal)),
            source_recipient,
            Zatoshis::const_from_u64(985_000),
            MemoBytes::empty(),
        )
        .map_err(|error| format!("Add Orchard-to-Ironwood fixture output: {error:?}"))?;
    let to_ironwood = finalize_orchard_spend_fixture(
        crossing_builder
            .build_for_pczt(OsRng, &zip317::FeeRule::standard())
            .map_err(|error| format!("Build Orchard-to-Ironwood fixture PCZT: {error}"))?,
        seed_fingerprint,
        "Orchard-to-Ironwood",
    )?;

    Ok(to_ironwood)
}

fn finalize_orchard_spend_fixture<P: Parameters>(
    build_result: PcztResult<P>,
    seed_fingerprint: &[u8],
    label: &str,
) -> Result<Vec<u8>, String> {
    if build_result.pczt_parts.version != TxVersion::V6 {
        return Err(format!("{label} fixture did not build as V6"));
    }
    let spend_index = build_result
        .orchard_meta
        .spend_action_index(0)
        .ok_or_else(|| format!("{label} fixture has no Orchard spend action"))?;
    let fingerprint: [u8; 32] = seed_fingerprint
        .try_into()
        .map_err(|_| "Speculos Ledger fingerprint must be 32 bytes")?;
    let derivation = orchard::pczt::Zip32Derivation::parse(
        fingerprint,
        vec![0x8000_0020, 0x8000_0085, 0x8000_0000],
    )
    .map_err(|error| format!("Build {label} ZIP-32 derivation: {error:?}"))?;
    let pczt = IoFinalizer::new(
        Creator::build_from_parts(build_result.pczt_parts)
            .ok_or_else(|| format!("Create {label} fixture PCZT"))?,
    )
    .finalize_io()
    .map_err(|error| format!("Finalize {label} fixture PCZT IO: {error:?}"))?;
    Updater::new(pczt)
        .update_orchard_with(|mut bundle| {
            bundle.update_action_with(spend_index, |mut action| {
                action.set_spend_zip32_derivation(derivation);
                Ok(())
            })
        })
        .map_err(|error| format!("Attach {label} fixture derivation: {error:?}"))?
        .finish()
        .serialize()
        .map_err(|error| format!("Serialize {label} fixture PCZT: {error:?}"))
}

fn transparent_smoke_pczt(
    ufvk: &str,
    seed_fingerprint: &[u8],
) -> Result<TransparentSmokePczt, String> {
    let ufvk = UnifiedFullViewingKey::decode(&WalletNetwork::Main, ufvk)
        .map_err(|error| format!("Decode Speculos UFVK for smoke fixture: {error}"))?;
    let account_pubkey = ufvk
        .transparent()
        .ok_or("Speculos UFVK has no transparent account public key")?;
    let child_index = NonHardenedChildIndex::ZERO;
    let pubkey = account_pubkey
        .derive_address_pubkey(TransparentKeyScope::EXTERNAL, child_index)
        .map_err(|error| format!("Derive Speculos transparent public key: {error}"))?;
    let pubkey_bytes = pubkey.serialize();
    let address = TransparentAddress::from_pubkey(&pubkey);

    let mut builder = Builder::new(
        PreIronwoodMainNetwork,
        3_364_601.into(),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: None,
            ironwood_anchor: None,
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    builder
        .add_transparent_p2pkh_input(
            pubkey,
            OutPoint::new(FIXTURE_UTXO_TXID, 0),
            TxOut::new(FIXTURE_UTXO_VALUE, address.script().into()),
        )
        .map_err(|error| format!("Add smoke transparent input: {error}"))?;
    builder
        .add_transparent_output(&address, Zatoshis::const_from_u64(990_000))
        .map_err(|error| format!("Add smoke transparent output: {error}"))?;
    let PcztResult { pczt_parts, .. } = builder
        .build_for_pczt(OsRng, &zip317::FeeRule::standard())
        .map_err(|error| format!("Build smoke PCZT: {error}"))?;
    let pczt = IoFinalizer::new(
        Creator::build_from_parts(pczt_parts).ok_or("Create smoke PCZT from builder parts")?,
    )
    .finalize_io()
    .map_err(|error| format!("Finalize smoke PCZT IO: {error:?}"))?;

    let fingerprint: [u8; 32] = seed_fingerprint
        .try_into()
        .map_err(|_| "Speculos Ledger fingerprint must be 32 bytes")?;
    let derivation = transparent::pczt::Bip32Derivation::parse(
        fingerprint,
        vec![0x8000_002c, 0x8000_0085, 0x8000_0000, 0, 0],
    )
    .map_err(|error| format!("Build smoke BIP32 derivation: {error:?}"))?;
    let pczt = Updater::new(pczt)
        .update_transparent_with(|mut bundle| {
            bundle.update_input_with(0, |mut input| {
                input.set_bip32_derivation(pubkey_bytes, derivation);
                Ok(())
            })
        })
        .map_err(|error| format!("Attach smoke Ledger derivation: {error:?}"))?
        .finish();
    let bytes = pczt
        .serialize()
        .map_err(|error| format!("Serialize smoke PCZT: {error:?}"))?;
    let transparent_address = zcash_keys::encoding::encode_transparent_address(
        &WalletNetwork::Main.b58_pubkey_address_prefix(),
        &WalletNetwork::Main.b58_script_address_prefix(),
        &address,
    );
    Ok(TransparentSmokePczt {
        bytes,
        transparent_address,
        transparent_receiver: address,
    })
}

fn tex_smoke_pczts(ufvk: &str, seed_fingerprint: &[u8]) -> Result<TexSmokePczts, String> {
    let ufvk = UnifiedFullViewingKey::decode(&WalletNetwork::Main, ufvk)
        .map_err(|error| format!("Decode Speculos UFVK for TEX fixture: {error}"))?;
    let account_pubkey = ufvk
        .transparent()
        .ok_or("Speculos UFVK has no transparent account public key")?;
    let source_index = NonHardenedChildIndex::ZERO;
    let source_pubkey = account_pubkey
        .derive_address_pubkey(TransparentKeyScope::EXTERNAL, source_index)
        .map_err(|error| format!("Derive TEX source public key: {error}"))?;
    let source_address = TransparentAddress::from_pubkey(&source_pubkey);
    let ephemeral_index = NonHardenedChildIndex::ZERO;
    let ephemeral_address = account_pubkey
        .derive_ephemeral_ivk()
        .map_err(|error| format!("Derive TEX ephemeral IVK: {error}"))?
        .derive_ephemeral_address(ephemeral_index)
        .map_err(|error| format!("Derive TEX ephemeral address: {error}"))?;
    let ephemeral_pubkey = account_pubkey
        .derive_address_pubkey(TransparentKeyScope::EPHEMERAL, ephemeral_index)
        .map_err(|error| format!("Derive TEX ephemeral public key: {error}"))?;

    let fingerprint: [u8; 32] = seed_fingerprint
        .try_into()
        .map_err(|_| "Speculos Ledger fingerprint must be 32 bytes")?;
    let source_derivation = transparent::pczt::Bip32Derivation::parse(
        fingerprint,
        vec![0x8000_002c, 0x8000_0085, 0x8000_0000, 0, 0],
    )
    .map_err(|error| format!("Build TEX source derivation: {error:?}"))?;

    // Each step pays the ZIP 317 minimum fee of 10,000 zatoshis.
    let ephemeral_value = Zatoshis::const_from_u64(990_000);
    let mut first_builder = Builder::new(
        PreIronwoodMainNetwork,
        100.into(),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: None,
            ironwood_anchor: None,
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    first_builder
        .add_transparent_p2pkh_input(
            source_pubkey,
            OutPoint::new(FIXTURE_UTXO_TXID, 0),
            TxOut::new(FIXTURE_UTXO_VALUE, source_address.script().into()),
        )
        .map_err(|error| format!("Add TEX step 1 source input: {error}"))?;
    first_builder
        .add_transparent_output(&ephemeral_address, ephemeral_value)
        .map_err(|error| format!("Add TEX step 1 ephemeral output: {error}"))?;
    let PcztResult { pczt_parts, .. } = first_builder
        .build_for_pczt(OsRng, &zip317::FeeRule::standard())
        .map_err(|error| format!("Build TEX step 1 PCZT: {error}"))?;
    let step_1 = IoFinalizer::new(
        Creator::build_from_parts(pczt_parts).ok_or("Create TEX step 1 PCZT from builder parts")?,
    )
    .finalize_io()
    .map_err(|error| format!("Finalize TEX step 1 IO: {error:?}"))?;
    let step_1 = Updater::new(step_1)
        .update_transparent_with(|mut bundle| {
            bundle.update_input_with(0, |mut input| {
                input.set_bip32_derivation(source_pubkey.serialize(), source_derivation);
                Ok(())
            })
        })
        .map_err(|error| format!("Attach TEX step 1 source derivation: {error:?}"))?
        .finish();
    let effects = step_1
        .clone()
        .into_effects()
        .map_err(|error| format!("Extract TEX step 1 effects: {error:?}"))?;
    let txid_parts = effects.digest(TxIdDigester);
    let step_1_txid = to_txid(
        effects.version(),
        effects.consensus_branch_id(),
        &txid_parts,
    );

    let recipient_hash = [0x42; 20];
    let recipient = TransparentAddress::PublicKeyHash(recipient_hash);
    let tex_address = ZcashAddress::from_tex(NetworkType::Main, recipient_hash).encode();
    let mut second_builder = Builder::new(
        PreIronwoodMainNetwork,
        100.into(),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: None,
            ironwood_anchor: None,
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    second_builder
        .add_transparent_p2pkh_input(
            ephemeral_pubkey,
            OutPoint::new(*step_1_txid.as_ref(), 0),
            TxOut::new(ephemeral_value, ephemeral_address.script().into()),
        )
        .map_err(|error| format!("Add TEX step 2 ephemeral input: {error}"))?;
    second_builder
        .add_transparent_output(&recipient, Zatoshis::const_from_u64(980_000))
        .map_err(|error| format!("Add TEX step 2 recipient: {error}"))?;
    let PcztResult { pczt_parts, .. } = second_builder
        .build_for_pczt(OsRng, &zip317::FeeRule::standard())
        .map_err(|error| format!("Build TEX step 2 PCZT: {error}"))?;
    let step_2 = IoFinalizer::new(
        Creator::build_from_parts(pczt_parts).ok_or("Create TEX step 2 PCZT from builder parts")?,
    )
    .finalize_io()
    .map_err(|error| format!("Finalize TEX step 2 IO: {error:?}"))?;
    let ephemeral_derivation = transparent::pczt::Bip32Derivation::parse(
        fingerprint,
        vec![0x8000_002c, 0x8000_0085, 0x8000_0000, 2, 0],
    )
    .map_err(|error| format!("Build TEX ephemeral derivation: {error:?}"))?;
    let step_2 = Updater::new(step_2)
        .update_transparent_with(|mut bundle| {
            bundle.update_input_with(0, |mut input| {
                input.set_bip32_derivation(ephemeral_pubkey.serialize(), ephemeral_derivation);
                Ok(())
            })?;
            bundle.update_output_with(0, |mut output| {
                output.set_user_address(tex_address.clone());
                Ok(())
            })
        })
        .map_err(|error| format!("Attach TEX step 2 metadata: {error:?}"))?
        .finish();

    Ok(TexSmokePczts {
        step_1: step_1
            .serialize()
            .map_err(|error| format!("Serialize TEX step 1 PCZT: {error:?}"))?,
        step_2: step_2
            .serialize()
            .map_err(|error| format!("Serialize TEX step 2 PCZT: {error:?}"))?,
        tex_address,
    })
}

#[derive(Debug)]
struct Config {
    desktop_smoke: bool,
    prepare_fixture: bool,
    gift_card_db_path: Option<String>,
    migration_db_path: Option<String>,
    smoke: bool,
    db_path: Option<String>,
    account_uuid: Option<String>,
    pczt_path: Option<PathBuf>,
    output_path: Option<PathBuf>,
    metadata_path: Option<PathBuf>,
    network: String,
    api_url: String,
    signing_api_url: Option<String>,
    auto_approve: bool,
}

impl Config {
    fn parse(args: impl IntoIterator<Item = String>) -> Result<Self, String> {
        let mut db_path = None;
        let mut account_uuid = None;
        let mut pczt_path = None;
        let mut output_path = None;
        let mut metadata_path = None;
        let mut network = "main".to_string();
        let mut api_url = DEFAULT_API_URL.to_string();
        let mut signing_api_url = None;
        let mut auto_approve = true;
        let mut smoke = false;
        let mut desktop_smoke = false;
        let mut prepare_fixture = false;
        let mut gift_card_db_path = None;
        let mut migration_db_path = None;
        let mut args = args.into_iter();

        while let Some(arg) = args.next() {
            let value = |args: &mut dyn Iterator<Item = String>| {
                args.next()
                    .ok_or_else(|| format!("Missing value for {arg}"))
            };
            match arg.as_str() {
                "--db-path" => db_path = Some(value(&mut args)?),
                "--account-uuid" => account_uuid = Some(value(&mut args)?),
                "--pczt" => pczt_path = Some(PathBuf::from(value(&mut args)?)),
                "--output" => output_path = Some(PathBuf::from(value(&mut args)?)),
                "--metadata" => metadata_path = Some(PathBuf::from(value(&mut args)?)),
                "--gift-card-db" => gift_card_db_path = Some(value(&mut args)?),
                "--migration-db" => migration_db_path = Some(value(&mut args)?),
                "--network" => network = value(&mut args)?,
                "--api-url" => api_url = value(&mut args)?,
                "--signing-api-url" => signing_api_url = Some(value(&mut args)?),
                "--manual-review" => auto_approve = false,
                "smoke" => smoke = true,
                "desktop-smoke" => desktop_smoke = true,
                "prepare-fixture" => prepare_fixture = true,
                _ => return Err(format!("Unknown argument: {arg}\n\n{}", usage())),
            }
        }

        if prepare_fixture {
            if db_path.is_none() || pczt_path.is_none() || metadata_path.is_none() {
                return Err(usage());
            }
        } else if !smoke
            && !desktop_smoke
            && (db_path.is_none() || account_uuid.is_none() || pczt_path.is_none())
        {
            return Err(usage());
        }
        Ok(Self {
            desktop_smoke,
            prepare_fixture,
            gift_card_db_path,
            migration_db_path,
            smoke,
            db_path,
            account_uuid,
            pczt_path,
            output_path,
            metadata_path,
            network,
            api_url,
            signing_api_url,
            auto_approve,
        })
    }
}

fn usage() -> String {
    let prepare = "Usage:\n  ledger_zcash_speculos_poc desktop-smoke --api-url <ufvk-speculos-api> --signing-api-url <signing-speculos-api> [--output <signed-pczt>] [--manual-review]\n\n  ledger_zcash_speculos_poc prepare-fixture --db-path <wallet-db> --pczt <unsigned-pczt> --metadata <fixture-json> [--api-url http://127.0.0.1:5000] [--gift-card-db <isolated-gift-wallet-db>] [--migration-db <isolated-orchard-wallet-db>] [--manual-review]\n\nDesktop-smoke exercises the production macOS Ledger transport selected by the VIZOR_LEDGER_SPECULOS_* environment variables. Prepare-fixture exports account 0, writes a persistent test database plus unsigned transparent PCZT, and records their paths and account metadata as JSON. Both modes require Ledger Zcash 3.9.3 or newer.";
    format!("{prepare}\n\n{}", format!(
        "Usage:\n  ledger_zcash_speculos_poc smoke --signing-api-url <speculos-api> [--api-url {DEFAULT_API_URL}] [--output <signed-pczt>] [--manual-review]\n\n  ledger_zcash_speculos_poc \\\n  --db-path <wallet-db> --account-uuid <ledger-account-uuid> --pczt <unsigned-pczt> \\\n  [--output <signed-pczt>] [--network main] [--api-url {DEFAULT_API_URL}] [--manual-review]\n\n\
Smoke mode exports account 0 from Speculos, imports it into a temporary mainnet DB,\n\
builds a transparent PCZT for that key, and exercises Vizor plan, transport, and finalize.\n\
The signing API may use the same instance as UFVK export. Both must use the same seed.\n\
Raw harness exports wait for the device status screen before the next APDU.\n\n\
For file mode, the wallet database must contain the selected Ledger account imported\n\
from the same Speculos seed. Start Zcash 3.9.3 or newer with its REST API exposed, then run:\n\
  cargo run --example ledger_zcash_speculos_poc -- <arguments>\n\n\
By default the harness navigates Nano S+/Nano X review screens with the Speculos\n\
/events and /button APIs. Pass --manual-review to use the Speculos UI instead."
    ))
}

#[derive(Clone)]
struct SpeculosClient {
    host: String,
    port: u16,
    base_path: String,
}

impl SpeculosClient {
    fn new(api_url: &str) -> Result<Self, String> {
        let url =
            Url::parse(api_url).map_err(|error| format!("Invalid Speculos API URL: {error}"))?;
        if url.scheme() != "http" {
            return Err("Speculos API URL must use http".into());
        }
        if url.query().is_some() || url.fragment().is_some() {
            return Err("Speculos API URL must not contain a query or fragment".into());
        }
        let host = url
            .host_str()
            .ok_or("Speculos API URL is missing a host")?
            .to_string();
        let port = url
            .port_or_known_default()
            .ok_or("Speculos API URL is missing a port")?;
        let base_path = url.path().trim_end_matches('/').to_string();
        Ok(Self {
            host,
            port,
            base_path,
        })
    }

    fn exchange_apdu(&self, command: &LedgerApduCommand) -> Result<Vec<u8>, String> {
        let data = serialize_apdu(command)?;
        let response = self.request_json(
            "POST",
            "/apdu",
            Some(&json!({ "data": hex::encode(data) })),
            APDU_TIMEOUT,
        )?;
        let data = response
            .get("data")
            .and_then(Value::as_str)
            .ok_or("Speculos /apdu response is missing string field 'data'")?;
        hex::decode(data).map_err(|error| format!("Decode Speculos APDU response: {error}"))
    }

    fn require_supported_zcash_app(&self) -> Result<(), String> {
        let (name, version) = self.app_and_version()?;
        require_supported_zcash_app(&name, &version)
    }

    fn app_and_version(&self) -> Result<(String, String), String> {
        let response = self.exchange_apdu(&LedgerApduCommand {
            cla: BOLOS_CLA,
            ins: GET_APP_AND_VERSION,
            p1: 0,
            p2: 0,
            data: vec![],
        })?;
        let status = response_status(&response)?;
        if status != 0x9000 {
            return Err(format!(
                "Ledger get-app-and-version failed with status {status:#06x}"
            ));
        }
        let payload = &response[..response.len() - 2];
        decode_app_and_version_response(payload)
    }

    fn current_screen_text(&self) -> Result<String, String> {
        let response =
            self.request_json("GET", "/events?currentscreenonly=true", None, API_TIMEOUT)?;
        let events = response
            .get("events")
            .and_then(Value::as_array)
            .ok_or("Speculos /events response is missing array field 'events'")?;
        Ok(events
            .iter()
            .filter_map(|event| event.get("text").and_then(Value::as_str))
            .collect::<Vec<_>>()
            .join(" "))
    }

    fn press_button(&self, button: &str) -> Result<(), String> {
        self.request_json(
            "POST",
            &format!("/button/{button}"),
            Some(&json!({ "action": "press-and-release" })),
            API_TIMEOUT,
        )?;
        Ok(())
    }

    fn request_json(
        &self,
        method: &str,
        path: &str,
        body: Option<&Value>,
        timeout: Duration,
    ) -> Result<Value, String> {
        let body = body.map(Value::to_string).unwrap_or_default();
        let path = format!("{}{}", self.base_path, path);
        let mut stream = TcpStream::connect((self.host.as_str(), self.port))
            .map_err(|error| format!("Connect to Speculos API: {error}"))?;
        stream
            .set_read_timeout(Some(timeout))
            .map_err(|error| format!("Set Speculos read timeout: {error}"))?;
        stream
            .set_write_timeout(Some(API_TIMEOUT))
            .map_err(|error| format!("Set Speculos write timeout: {error}"))?;
        write!(
            stream,
            "{method} {path} HTTP/1.1\r\nHost: {}:{}\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
            self.host,
            self.port,
            body.len(),
            body
        )
        .map_err(|error| format!("Write Speculos HTTP request: {error}"))?;

        let response = read_http_response(&mut stream)?;
        parse_http_json_response(&response)
    }
}

fn decode_app_and_version_response(response: &[u8]) -> Result<(String, String), String> {
    let mut cursor = 0;
    let format = take_app_info_byte(response, &mut cursor, "format")?;
    if format != 1 {
        return Err(format!(
            "Ledger returned unsupported app-info format {format}"
        ));
    }
    let name = take_app_info_string(response, &mut cursor, "app name")?;
    let version = take_app_info_string(response, &mut cursor, "app version")?;
    if cursor < response.len() {
        let flags_len = take_app_info_byte(response, &mut cursor, "flags length")? as usize;
        if cursor.checked_add(flags_len) != Some(response.len()) {
            return Err("Ledger app-info response has malformed flags".into());
        }
    }
    Ok((name, version))
}

fn take_app_info_byte(response: &[u8], cursor: &mut usize, field: &str) -> Result<u8, String> {
    let value = response
        .get(*cursor)
        .copied()
        .ok_or_else(|| format!("Ledger app-info response is missing {field}"))?;
    *cursor += 1;
    Ok(value)
}

fn take_app_info_string(
    response: &[u8],
    cursor: &mut usize,
    field: &str,
) -> Result<String, String> {
    let length = take_app_info_byte(response, cursor, &format!("{field} length"))? as usize;
    let end = cursor
        .checked_add(length)
        .ok_or_else(|| format!("Ledger {field} length overflowed"))?;
    let bytes = response
        .get(*cursor..end)
        .ok_or_else(|| format!("Ledger app-info response truncated {field}"))?;
    *cursor = end;
    std::str::from_utf8(bytes)
        .map(str::to_owned)
        .map_err(|_| format!("Ledger {field} is not valid UTF-8"))
}

fn require_supported_zcash_app(name: &str, version: &str) -> Result<(), String> {
    if name != "Zcash" {
        return Err(format!(
            "Open Ledger Zcash app 3.9.3 or newer; found {name} {version}"
        ));
    }
    let parsed = parse_app_version(version).ok_or_else(|| {
        format!("Ledger Zcash app version {version:?} is invalid; use 3.9.3 or newer")
    })?;
    if parsed < MINIMUM_ZCASH_APP_VERSION {
        return Err(format!(
            "Ledger Zcash app {version} is unsupported; use 3.9.3 or newer"
        ));
    }
    Ok(())
}

/// The canary's support by default. VIZOR_LEDGER_SMOKE_APP_POLICY applies
/// Vizor's version policy instead, to check that the serializer refuses what an
/// older app cannot sign before any PCZT APDU.
fn desktop_smoke_app_support(app_version: &str) -> Result<LedgerAppSupport, String> {
    if std::env::var_os("VIZOR_LEDGER_SMOKE_APP_POLICY").is_none() {
        return Ok(CANARY_APP_SUPPORT);
    }
    parse_app_version(app_version)
        .map(app_support_for_version)
        .ok_or_else(|| format!("Ledger Zcash app version {app_version:?} is invalid"))
}

/// Mirrors `ledgerAppSupport` in `lib/src/features/ledger/ledger_capability.dart`.
fn app_support_for_version(version: (u64, u64, u64)) -> LedgerAppSupport {
    LedgerAppSupport {
        memo_hash: version >= (3, 9, 4),
        nu7_branch: version >= (3, 10, 0),
        orchard_to_ironwood: version >= (3, 10, 0),
        user_address: version >= (3, 11, 0),
        nu8_branch: version >= (3, 12, 0),
    }
}

fn parse_app_version(version: &str) -> Option<(u64, u64, u64)> {
    let mut parts = version.trim().split('.');
    let parsed = (
        parts.next()?.parse().ok()?,
        parts.next()?.parse().ok()?,
        parts.next()?.parse().ok()?,
    );
    parts.next().is_none().then_some(parsed)
}

struct ApprovalWorker {
    done: Arc<AtomicBool>,
    handle: thread::JoinHandle<Result<bool, String>>,
}

impl ApprovalWorker {
    fn start(client: SpeculosClient) -> Self {
        let done = Arc::new(AtomicBool::new(false));
        let worker_done = Arc::clone(&done);
        let handle = thread::spawn(move || automate_approval(&client, &worker_done));
        Self { done, handle }
    }

    fn finish(self) -> Result<bool, String> {
        self.done.store(true, Ordering::SeqCst);
        self.handle
            .join()
            .map_err(|_| "Speculos approval worker panicked".to_string())?
    }
}

fn automate_approval(client: &SpeculosClient, done: &AtomicBool) -> Result<bool, String> {
    let mut review_started = false;
    while !done.load(Ordering::SeqCst) {
        let screen = client.current_screen_text()?;
        let normalized = screen.to_ascii_lowercase();
        if normalized.contains("review")
            || normalized.contains("export")
            || normalized.contains("viewing key")
        {
            review_started = true;
        }
        if review_started {
            if normalized.contains("approve")
                || normalized.contains("accept")
                || normalized.contains("confirm")
                || normalized.contains("sign transaction")
            {
                client.press_button("both")?;
                return Ok(true);
            }
            client.press_button(if normalized.contains("cancel") {
                "left"
            } else {
                "right"
            })?;
        }
        thread::sleep(Duration::from_millis(150));
    }
    Ok(false)
}

fn serialize_apdu(command: &LedgerApduCommand) -> Result<Vec<u8>, String> {
    let len = u8::try_from(command.data.len()).map_err(|_| {
        format!(
            "Ledger APDU payload exceeds 255 bytes: {}",
            command.data.len()
        )
    })?;
    let mut bytes = Vec::with_capacity(command.data.len() + 5);
    bytes.extend_from_slice(&[command.cla, command.ins, command.p1, command.p2, len]);
    bytes.extend_from_slice(&command.data);
    Ok(bytes)
}

fn response_status(response: &[u8]) -> Result<u16, String> {
    if response.len() < 2 {
        return Err("Speculos APDU response is too short to contain a status word".into());
    }
    Ok(u16::from_be_bytes([
        response[response.len() - 2],
        response[response.len() - 1],
    ]))
}

fn parse_http_json_response(response: &[u8]) -> Result<Value, String> {
    let separator = response
        .windows(4)
        .position(|window| window == b"\r\n\r\n")
        .ok_or("Speculos HTTP response is missing a header terminator")?;
    let headers = std::str::from_utf8(&response[..separator])
        .map_err(|_| "Speculos HTTP response headers are not UTF-8")?;
    let status = headers
        .lines()
        .next()
        .and_then(|line| line.split_whitespace().nth(1))
        .and_then(|value| value.parse::<u16>().ok())
        .ok_or("Speculos HTTP response has an invalid status line")?;
    let raw_body = &response[separator + 4..];
    let chunked = headers.lines().any(|line| {
        line.to_ascii_lowercase()
            .starts_with("transfer-encoding: chunked")
    });
    let decoded_body = chunked.then(|| decode_chunked_body(raw_body)).transpose()?;
    let body = decoded_body.as_deref().unwrap_or(raw_body);
    if !(200..300).contains(&status) {
        return Err(format!(
            "Speculos API returned HTTP {status}: {}",
            String::from_utf8_lossy(body).trim()
        ));
    }
    if body.is_empty() {
        return Ok(Value::Null);
    }
    serde_json::from_slice(body).map_err(|error| format!("Decode Speculos JSON response: {error}"))
}

fn read_http_response(stream: &mut TcpStream) -> Result<Vec<u8>, String> {
    let mut response = Vec::new();
    let mut buffer = [0u8; 8192];
    loop {
        let read = stream
            .read(&mut buffer)
            .map_err(|error| format!("Read Speculos HTTP response: {error}"))?;
        if read == 0 {
            if response.is_empty() {
                return Err("Speculos HTTP response ended before headers".into());
            }
            return Ok(response);
        }
        response.extend_from_slice(&buffer[..read]);
        if http_response_complete(&response)? {
            return Ok(response);
        }
    }
}

fn http_response_complete(response: &[u8]) -> Result<bool, String> {
    let Some(separator) = response.windows(4).position(|window| window == b"\r\n\r\n") else {
        return Ok(false);
    };
    let headers = std::str::from_utf8(&response[..separator])
        .map_err(|_| "Speculos HTTP response headers are not UTF-8")?;
    let body = &response[separator + 4..];
    if headers.lines().any(|line| {
        line.to_ascii_lowercase()
            .starts_with("transfer-encoding: chunked")
    }) {
        return chunked_body_complete(body);
    }
    if let Some(length) = headers.lines().find_map(|line| {
        let (name, value) = line.split_once(':')?;
        name.eq_ignore_ascii_case("content-length")
            .then(|| value.trim().parse::<usize>().ok())
            .flatten()
    }) {
        return Ok(body.len() >= length);
    }
    Ok(false)
}

fn chunked_body_complete(mut body: &[u8]) -> Result<bool, String> {
    loop {
        let Some(line_end) = body.windows(2).position(|window| window == b"\r\n") else {
            return Ok(false);
        };
        let size_text = std::str::from_utf8(&body[..line_end])
            .map_err(|_| "Speculos chunk size is not UTF-8")?;
        let size = usize::from_str_radix(size_text.split(';').next().unwrap_or_default(), 16)
            .map_err(|_| "Speculos chunk size is not hexadecimal")?;
        body = &body[line_end + 2..];
        if size == 0 {
            return Ok(body.len() >= 2 && &body[..2] == b"\r\n");
        }
        if body.len() < size + 2 {
            return Ok(false);
        }
        if &body[size..size + 2] != b"\r\n" {
            return Err("Speculos chunked response has an invalid chunk terminator".into());
        }
        body = &body[size + 2..];
    }
}

fn decode_chunked_body(mut body: &[u8]) -> Result<Vec<u8>, String> {
    let mut decoded = Vec::new();
    loop {
        let line_end = body
            .windows(2)
            .position(|window| window == b"\r\n")
            .ok_or("Speculos chunked response is missing a size terminator")?;
        let size_text = std::str::from_utf8(&body[..line_end])
            .map_err(|_| "Speculos chunk size is not UTF-8")?;
        let size = usize::from_str_radix(size_text.split(';').next().unwrap_or_default(), 16)
            .map_err(|_| "Speculos chunk size is not hexadecimal")?;
        body = &body[line_end + 2..];
        if size == 0 {
            return Ok(decoded);
        }
        if body.len() < size + 2 || &body[size..size + 2] != b"\r\n" {
            return Err("Speculos chunked response ended mid-chunk".into());
        }
        decoded.extend_from_slice(&body[..size]);
        body = &body[size + 2..];
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Signs one transparent-input fixture PCZT with a locally held key, as
    /// the Ledger would, and extracts the broadcastable transaction.
    fn sign_fixture_step(
        bytes: &[u8],
        key: &secp256k1::SecretKey,
    ) -> zcash_primitives::transaction::Transaction {
        use pczt::roles::{
            signer::Signer, spend_finalizer::SpendFinalizer, tx_extractor::TransactionExtractor,
        };
        let mut signer = Signer::new(pczt::Pczt::parse(bytes).unwrap()).unwrap();
        signer.sign_transparent(0, key).unwrap();
        let finalized = SpendFinalizer::new(signer.finish())
            .finalize_spends()
            .unwrap();
        TransactionExtractor::new(finalized).extract().unwrap()
    }

    /// The TEX scenario broadcasts both legs through the hardware authority,
    /// which withholds inputs the wallet does not hold even in Public mode.
    /// Step 1 must spend the fixture wallet's UTXO, and step 2 the chained
    /// ephemeral output of step 1.
    #[test]
    fn tex_fixture_legs_pass_the_public_broadcast_authority() {
        use zcash_client_backend::data_api::wallet::TargetHeight;
        use zcash_keys::keys::UnifiedSpendingKey;

        let dir = tempfile::tempdir().unwrap();
        let db_path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
        let usk =
            UnifiedSpendingKey::from_seed(&WalletNetwork::Main, &[7; 32], zip32::AccountId::ZERO)
                .unwrap();
        let ufvk = usk
            .to_unified_full_viewing_key()
            .encode(&WalletNetwork::Main)
            .unwrap();
        let fingerprint = [9; 32];
        prepare_fixture_wallet(&db_path, "main", &ufvk, &fingerprint, 0).unwrap();

        let tex = tex_smoke_pczts(&ufvk, &fingerprint).unwrap();
        let key = |scope| {
            usk.transparent()
                .derive_secret_key(scope, NonHardenedChildIndex::ZERO)
                .unwrap()
        };
        let step_1 = sign_fixture_step(&tex.step_1, &key(TransparentKeyScope::EXTERNAL));
        let step_2 = sign_fixture_step(&tex.step_2, &key(TransparentKeyScope::EPHEMERAL));

        let db = WalletDb::for_path(&db_path, WalletNetwork::Main, SystemClock, OsRng)
            .unwrap()
            .with_transparent_ledger_mode(TransparentLedgerMode::Public);
        // The scenario's lightwalletd reports tip 1, so broadcasts target 2.
        let target = TargetHeight::from(BlockHeight::from_u32(2));
        db.check_transparent_transaction_inputs(&step_1, &[], target)
            .unwrap();
        db.check_transparent_transaction_inputs(&step_2, &[&step_1], target)
            .unwrap();
    }

    #[test]
    fn serializes_short_apdu_like_ledger_transport() {
        let command = LedgerApduCommand {
            cla: 0xe0,
            ins: 0x58,
            p1: 0x80,
            p2: 0x01,
            data: vec![0xaa, 0xbb],
        };
        assert_eq!(
            serialize_apdu(&command).unwrap(),
            vec![0xe0, 0x58, 0x80, 0x01, 0x02, 0xaa, 0xbb]
        );
    }

    #[test]
    fn parses_status_bearing_speculos_response() {
        let response =
            b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{\"data\":\"01029000\"}";
        let body = parse_http_json_response(response).unwrap();
        let bytes = hex::decode(body["data"].as_str().unwrap()).unwrap();
        assert_eq!(response_status(&bytes).unwrap(), 0x9000);
    }

    #[test]
    fn enforces_the_supported_zcash_app_version() {
        assert!(require_supported_zcash_app("Zcash", "3.9.3").is_ok());
        assert!(require_supported_zcash_app("Zcash", "3.10.0").is_ok());
        assert!(require_supported_zcash_app("Zcash", "4.0.0").is_ok());
        assert!(require_supported_zcash_app("Zcash", "3.9.2")
            .unwrap_err()
            .contains("3.9.3 or newer"));
        assert!(require_supported_zcash_app("Zcash", "unknown")
            .unwrap_err()
            .contains("version \"unknown\" is invalid"));
        assert!(require_supported_zcash_app("BOLOS", "1.0.0")
            .unwrap_err()
            .contains("Open Ledger Zcash app"));
    }

    #[test]
    fn version_policy_matches_the_flutter_table() {
        let support = |version| app_support_for_version(parse_app_version(version).unwrap());
        assert!(!support("3.9.3").memo_hash);
        assert!(support("3.9.4").memo_hash && !support("3.9.4").nu7_branch);
        assert!(support("3.10.0").nu7_branch && support("3.10.0").orchard_to_ironwood);
        assert!(!support("3.11.3").nu8_branch);
        assert!(!support("3.10.0").user_address);
        assert!(support("3.11.0").user_address);
        assert_eq!(
            support("3.12.0"),
            LedgerAppSupport {
                user_address: true,
                ..CANARY_APP_SUPPORT
            }
        );
    }

    #[test]
    fn decodes_the_transport_app_info_shape() {
        let response = hex::decode("01055a6361736805332e392e330102").unwrap();
        assert_eq!(
            decode_app_and_version_response(&response).unwrap(),
            ("Zcash".into(), "3.9.3".into())
        );
    }

    #[test]
    fn parses_chunked_speculos_response() {
        let response = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n14\r\n{\"data\": \"01029000\"}\r\n0\r\n\r\n";
        let body = parse_http_json_response(response).unwrap();
        assert_eq!(body["data"], "01029000");
        assert!(http_response_complete(response).unwrap());
    }

    #[test]
    fn rejects_non_success_http_response() {
        let response = b"HTTP/1.1 500 Error\r\n\r\nnot ready";
        assert!(parse_http_json_response(response)
            .unwrap_err()
            .contains("HTTP 500"));
    }

    #[test]
    fn parses_fixture_preparation_paths() {
        let config = Config::parse([
            "prepare-fixture".into(),
            "--db-path".into(),
            "/tmp/ledger-wallet.db".into(),
            "--pczt".into(),
            "/tmp/ledger-unsigned.pczt".into(),
            "--metadata".into(),
            "/tmp/ledger-fixture.json".into(),
        ])
        .unwrap();

        assert!(config.prepare_fixture);
        assert_eq!(config.db_path.as_deref(), Some("/tmp/ledger-wallet.db"));
        assert_eq!(
            config.pczt_path.as_deref(),
            Some(std::path::Path::new("/tmp/ledger-unsigned.pczt"))
        );
        assert_eq!(
            config.metadata_path.as_deref(),
            Some(std::path::Path::new("/tmp/ledger-fixture.json"))
        );
    }

    #[test]
    fn fixture_preparation_requires_metadata_path() {
        let error = Config::parse([
            "prepare-fixture".into(),
            "--db-path".into(),
            "/tmp/ledger-wallet.db".into(),
            "--pczt".into(),
            "/tmp/ledger-unsigned.pczt".into(),
        ])
        .unwrap_err();

        assert!(error.contains("--metadata"));
    }

    #[test]
    fn parses_desktop_smoke_without_file_fixture_arguments() {
        let config = Config::parse([
            "desktop-smoke".into(),
            "--api-url".into(),
            "http://127.0.0.1:5004".into(),
            "--signing-api-url".into(),
            "http://127.0.0.1:5005".into(),
        ])
        .unwrap();

        assert!(config.desktop_smoke);
        assert_eq!(config.account_uuid, None);
        assert_eq!(config.pczt_path, None);
    }

    #[test]
    fn pre_ironwood_fixture_stays_on_the_supported_v5_consensus_branch() {
        assert_eq!(
            zcash_protocol::consensus::BranchId::for_height(
                &PreIronwoodMainNetwork,
                BlockHeight::from_u32(100),
            ),
            zcash_protocol::consensus::BranchId::Nu6_2,
        );
    }
}
