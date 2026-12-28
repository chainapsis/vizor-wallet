use crate::spend::validate_fixture_member;
use serde_json::Value;
use sha2::{Digest as _, Sha256};
use std::{
    fs,
    path::{Path, PathBuf},
};
use vizor_vault_core::{
    AccountContext, NetworkId,
    spend::{ReviewPool, SpendPolicy, SpendScope, ValidatedSpend},
};
use vizor_vault_protocol::{Message, MessageKind, PoolId, logical_manifest::LogicalOperationId};

pub(crate) struct LoadedFixture {
    pub(crate) validated: Vec<ValidatedSpend>,
    pub(crate) operation_id: LogicalOperationId,
    pub(crate) requests: Vec<vizor_vault_protocol::SigningRequest>,
}
fn pool_id(pool: ReviewPool) -> PoolId {
    match pool {
        ReviewPool::Transparent => PoolId::Transparent,
        ReviewPool::Orchard => PoolId::Orchard,
        ReviewPool::Ironwood => PoolId::Ironwood,
        ReviewPool::Sapling => PoolId::Sapling,
        ReviewPool::QuantumSafe => PoolId::QuantumSafe,
    }
}
fn fixture_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/approved-schedule-producer")
}

fn hex_sha256(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

fn read_verified(root: &Path, entry: &Value) -> Vec<u8> {
    let path = entry["path"].as_str().expect("fixture path");
    let bytes = fs::read(root.join(path)).expect("fixture file");
    assert_eq!(entry["bytes"].as_u64(), Some(bytes.len() as u64));
    assert_eq!(entry["sha256"].as_str(), Some(hex_sha256(&bytes).as_str()));
    bytes
}

fn pool_key(pool: PoolId) -> u8 {
    pool as u8
}

pub(crate) fn derive_edges(
    validated: &[&ValidatedSpend],
) -> Vec<(u32, PoolId, u32, u32, PoolId, u32)> {
    let mut edges = Vec::new();
    for (child_ordinal, child) in validated.iter().enumerate() {
        for input in child.verified_facts().shielded_inputs() {
            let input_pool = pool_id(input.pool());
            for (parent_ordinal, parent) in validated[..child_ordinal].iter().enumerate() {
                for output in parent.verified_facts().shielded_outputs() {
                    if pool_id(output.pool()) == input_pool
                        && output.note_commitment() == input.note_commitment()
                    {
                        edges.push((
                            parent_ordinal as u32,
                            input_pool,
                            output.action_index(),
                            child_ordinal as u32,
                            input_pool,
                            input.action_index(),
                        ));
                    }
                }
            }
        }
        for input in child.verified_facts().transparent_inputs() {
            for (parent_ordinal, parent) in validated[..child_ordinal].iter().enumerate() {
                for output in parent.verified_facts().transparent_outputs() {
                    if parent.verified_facts().effect_hash() == &input.prevout_txid
                        && output.action_index == input.prevout_index
                    {
                        edges.push((
                            parent_ordinal as u32,
                            PoolId::Transparent,
                            output.action_index,
                            child_ordinal as u32,
                            PoolId::Transparent,
                            input.action_index,
                        ));
                    }
                }
            }
        }
    }
    edges.sort_by_key(|edge| {
        (
            edge.0,
            pool_key(edge.1),
            edge.2,
            edge.3,
            pool_key(edge.4),
            edge.5,
        )
    });
    edges
}

pub(crate) fn load_fixture(
    name: &str,
    expected_nodes: usize,
    expected_edges: usize,
) -> LoadedFixture {
    let approved_root = fixture_root();
    let index_bytes = fs::read(approved_root.join("INDEX.json")).unwrap();
    let index: Value = serde_json::from_slice(&index_bytes).unwrap();
    assert_eq!(
        index["schema"].as_str(),
        Some("vizor.producer-approved-schedule.index.v1")
    );
    let index_entry = index["fixtures"]
        .as_array()
        .unwrap()
        .iter()
        .find(|entry| entry["fixture"].as_str() == Some(name))
        .unwrap();
    let root = approved_root.join(name);
    let manifest_bytes = read_verified(&root, &index_entry["manifest"]);
    let fixture: Value = serde_json::from_slice(&manifest_bytes).unwrap();
    assert_eq!(
        fixture["schema"].as_str(),
        Some("vizor.producer-approved-schedule.fixture.v1")
    );
    assert_eq!(fixture["network"].as_str(), Some("testnet"));
    assert_eq!(fixture["node_count"].as_u64(), Some(expected_nodes as u64));
    assert_eq!(fixture["source"], index["source"]);

    let account_bytes = read_verified(&root, &fixture["account_export"]);
    let Message::AccountExport(export) =
        Message::decode_for_kind(MessageKind::Account, &account_bytes).unwrap()
    else {
        panic!("account export");
    };
    assert!(AccountContext::from_account_export(&export).is_ok());
    let account = AccountContext::from_account_export(&export).unwrap();
    assert_eq!(account.network(), NetworkId::Testnet);
    assert_eq!(account.account_commitment(), export.account_commitment);

    let nodes = fixture["nodes"].as_array().unwrap();
    assert_eq!(nodes.len(), expected_nodes);
    let mut validated = Vec::with_capacity(nodes.len());
    let mut requests = Vec::with_capacity(nodes.len());
    for (index, node) in nodes.iter().enumerate() {
        assert_eq!(node["local_pczt_index"].as_u64(), Some(index as u64));
        let request_bytes = read_verified(&root, &node["single_request"]);
        let compact = read_verified(&root, &node["compact"]);
        let _original = read_verified(&root, &node["original"]);
        let _resolved = read_verified(&root, &node["resolved"]);
        let round =
            vizor_vault_protocol::signing_round::SigningRoundRequest::decode(&request_bytes)
                .unwrap();
        assert_eq!(round.children().len(), 1);
        let request = round.children()[0].request().clone();
        assert!(request.pczt() == compact);
        assert_eq!(request.account_commitment, export.account_commitment);
        validated.push(
            validate_fixture_member(
                SpendPolicy::provisional(NetworkId::Testnet),
                &request,
                &account,
                SpendScope::Single,
            )
            .unwrap(),
        );
        requests.push(request);
    }

    let edges = derive_edges(&validated.iter().collect::<Vec<_>>());
    assert_eq!(edges.len(), expected_edges);
    LoadedFixture {
        validated,
        operation_id: LogicalOperationId::new(Sha256::digest(&manifest_bytes).into()),
        requests,
    }
}

pub(crate) use crate::transparent_inputs::with_public_fixture_transparent_input;

pub(crate) use crate::transparent_inputs::with_public_fixture_internal_change_output;

pub(crate) fn different_round_request(
    request: &vizor_vault_protocol::signing_round::SigningRoundRequest,
) -> vizor_vault_protocol::signing_round::SigningRoundRequest {
    vizor_vault_protocol::signing_round::SigningRoundRequest::new(
        LogicalOperationId::new([0x97; 32]),
        request.network(),
        request.account_commitment(),
        request.children().to_vec(),
    )
    .unwrap()
}
