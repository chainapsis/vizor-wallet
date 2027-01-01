//! Make a disposable, signed Vizor config for the active round on the private NU9 fork.
//! The launcher fetches these public responses over a host-verified SSH tunnel.
use anyhow::{ensure, Context, Result};
use base64::{engine::general_purpose::STANDARD as BASE64, Engine};
use ed25519_consensus::SigningKey;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{env, fs, path::PathBuf};
use zcash_voting::{
    config::{resolve_dynamic_voting_config, resolve_static_voting_config, PirLayout},
    round_auth::RoundAuthPayloadV2,
};

fn bytes(field: &Value) -> Result<[u8; 32]> {
    BASE64
        .decode(field.as_str().context("missing round field")?)?
        .try_into()
        .map_err(|_| anyhow::anyhow!("expected a 32-byte round field"))
}

fn main() -> Result<()> {
    let dir = PathBuf::from(
        env::args_os()
            .nth(1)
            .context("expected a config directory")?,
    );
    let read =
        |name: &str| -> Result<Value> { Ok(serde_json::from_slice(&fs::read(dir.join(name))?)?) };
    let commit = read("commit.json")?;
    let header = &commit["result"]["signed_header"]["header"];
    let anchor: Value =
        serde_json::from_str(include_str!("../../scripts/nu9-devnet/vote-chain.json"))?;
    ensure!(
        header["chain_id"] == anchor["chain_id"]
            && header["validators_hash"] == anchor["validator_set_hash"],
        "unexpected voting chain or validator set"
    );

    let active = read("active.json")?;
    let round = &active["round"];
    ensure!(round.is_object(), "no active voting round");
    let root = read("root.json")?;
    let id = bytes(&round["vote_round_id"])?;
    let ea = bytes(&round["ea_pk"])?;
    let height = round["snapshot_height"]
        .as_u64()
        .context("missing snapshot height")?;
    ensure!(
        root["zcash_network"] == "test"
            && root["nullifier_pool"] == "ironwood"
            && root["height"] == height
            && root["circuit_root"] == hex::encode(bytes(&round["nullifier_imt_root"])?),
        "PIR does not serve the active round's Testnet Ironwood snapshot"
    );
    let layout: PirLayout = serde_json::from_value(root["pir_layout"].clone())?;

    // The test signer exists only for this launch. Only public data reaches disk.
    let key = SigningKey::new(rand::rngs::OsRng);
    let signature = key.sign(&RoundAuthPayloadV2::new(id, ea, layout).to_bytes());
    let static_bytes = serde_json::to_vec(&json!({
        "static_config_version": 1,
        "dynamic_config_url": "https://config.vizor-vote.invalid/dynamic-voting-config.json",
        "trusted_keys": [{"key_id":"nu9", "alg":"ed25519", "pubkey": BASE64.encode(key.verification_key().to_bytes())}]
    }))?;
    let dynamic = serde_json::to_vec(&json!({
        "config_version": 1,
        "vote_servers": [{"url":"https://vote.vizor-vote.invalid","label":"NU9 devnet"}],
        "pir_endpoints": [{"url":"https://pir.vizor-vote.invalid","label":"NU9 Ironwood"}],
        "pir_layout": layout,
        "supported_versions":{"pir":["v0"],"vote_protocol":"v0","tally":"v0","vote_server":"v1"},
        "rounds": {(hex::encode(id)): {
            "auth_version":2, "ea_pk":BASE64.encode(ea),
            "signatures":[{"key_id":"nu9","alg":"ed25519","sig":BASE64.encode(signature.to_bytes())}]
        }}
    }))?;
    let source = format!(
        "https://config.vizor-vote.invalid/static-voting-config.json?checksum=sha256:{:x}",
        Sha256::digest(&static_bytes)
    );
    let trusted = resolve_static_voting_config(&source, &static_bytes)?;
    let resolved = resolve_dynamic_voting_config(trusted, &dynamic, Default::default())?;
    ensure!(
        resolved.authenticated_rounds.len() == 1,
        "round authentication failed"
    );
    fs::write(dir.join("static-voting-config.json"), static_bytes)?;
    fs::write(dir.join("dynamic-voting-config.json"), dynamic)?;
    eprintln!("Verified NU9 voting snapshot at height {height}");
    println!("{source}");
    Ok(())
}
