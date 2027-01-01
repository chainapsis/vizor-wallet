//! Checks what the mock lightwalletd received after `VaultPayment::broadcast`.
//! Broadcast itself extracts each transaction with its verifying keys; this
//! re-reads the submitted bytes and checks them against the same keys and the
//! txids Wallet prepared before signing.
use zcash_primitives::transaction::{Transaction, TxId, TxVersion};
use zcash_protocol::consensus::BranchId;

/// The Sapling params the regtest runner uses: `SAPLING_PARAMS_DIR`, or
/// `~/.zcash-params`.
pub(super) fn sapling_params() -> Option<(String, String)> {
    let dir = std::env::var("SAPLING_PARAMS_DIR")
        .map(std::path::PathBuf::from)
        .or_else(|_| std::env::var("HOME").map(|h| std::path::Path::new(&h).join(".zcash-params")))
        .ok()?;
    let spend = dir.join("sapling-spend.params");
    let output = dir.join("sapling-output.params");
    (spend.is_file() && output.is_file()).then(|| {
        (
            spend.to_str().unwrap().to_owned(),
            output.to_str().unwrap().to_owned(),
        )
    })
}

/// Checks one submitted transaction and returns its txid.
///
/// - It parses as a consensus transaction and re-serializes to the same bytes.
/// - Every Orchard and Ironwood proof verifies with the key the broadcast
///   path extracts with.
/// - A Sapling bundle's proofs and signatures verify with the broadcast
///   path's Sapling keys, loaded from the same params.
/// - Where the shielded signature digest needs no spent outputs (before v7,
///   with no transparent inputs, ZIP 244 makes it the txid digest), every
///   spend authorization and binding signature verifies against it.
/// - Every transparent and Quantum-Safe input carries a signature script.
///
/// Signatures whose digest commits to spent outputs (v7, or transparent
/// inputs) were checked by extraction before broadcast; this does not repeat
/// them.
pub(super) fn sent(raw: &[u8], sapling: Option<&(String, String)>) -> TxId {
    let tx = Transaction::read(raw, BranchId::Nu8).expect("a consensus transaction");
    let mut written = vec![];
    tx.write(&mut written).unwrap();
    assert!(
        written == raw,
        "the transaction re-serializes to the sent bytes"
    );
    let txid = tx.txid();
    let transparent_inputs = tx
        .transparent_bundle()
        .is_some_and(|bundle| !bundle.vin.is_empty());
    let digest_is_txid = tx.version() != TxVersion::V7 && !transparent_inputs;
    let vk =
        crate::wallet::sync::broadcast_orchard_verifying_key(u32::from(tx.consensus_branch_id()));
    for bundle in [tx.orchard_bundle(), tx.ironwood_bundle()]
        .into_iter()
        .flatten()
    {
        bundle.verify_proof(&vk).expect("Orchard-circuit proof");
        if digest_is_txid {
            let sighash: &[u8] = txid.as_ref();
            for action in bundle.actions() {
                action
                    .rk()
                    .verify(sighash, action.authorization())
                    .expect("spend authorization signature");
            }
            bundle
                .binding_validating_key()
                .verify(sighash, bundle.authorization().binding_signature())
                .expect("binding signature");
        }
    }
    if let Some(bundle) = tx.sapling_bundle() {
        let (spend, output) = sapling.expect("a Sapling bundle needs the Sapling params");
        let (spend_vk, output_vk) =
            crate::wallet::sync::broadcast_sapling_verifying_keys(spend, output);
        assert!(
            digest_is_txid,
            "Sapling is checked here only without spent-output digests"
        );
        let mut validator = sapling_crypto::BatchValidator::new();
        assert!(validator.check_bundle(bundle.clone(), *txid.as_ref()));
        assert!(
            validator.validate(&spend_vk, &output_vk, voting_crypto_deps::rand::rngs::OsRng),
            "Sapling proofs and signatures"
        );
    }
    if let Some(bundle) = tx.transparent_bundle() {
        for input in &bundle.vin {
            assert!(!input.script_sig().0 .0.is_empty(), "transparent signature");
        }
    }
    if let Some(pq) = tx.pq_parts() {
        for input in pq.inputs() {
            assert!(
                !input.script_sig().0 .0.is_empty(),
                "Quantum-Safe signature"
            );
        }
    }
    txid
}

/// Checks every submitted transaction, and that they are exactly `expected`,
/// in broadcast order.
pub(super) fn all_sent(
    sent_raw: &[Vec<u8>],
    expected: &[String],
    sapling: Option<&(String, String)>,
) {
    let txids: Vec<String> = sent_raw
        .iter()
        .map(|raw| sent(raw, sapling).to_string())
        .collect();
    assert_eq!(txids, expected);
}
