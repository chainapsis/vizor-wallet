//! Exercise ZIP 219 with the same synthetic transaction on both sides of the QR.
use super::{
    sign_host_request,
    signing::{
        payment_signer_view, policy,
        round_application::{
            prepare_original_round, OriginalMemberSnapshot, RoundApplicationError,
        },
    },
    synthetic_account_qr, synthetic_signer, AccountExport,
};
use incrementalmerkletree::{Hashable, MerklePath};
use orchard::{
    keys::Scope,
    note::{NoteVersion, RandomSeed, Rho},
    tree::MerkleHashOrchard,
};
use pczt::{
    roles::{creator::Creator, io_finalizer::IoFinalizer},
    Pczt,
};
use sapling_crypto::{value::NoteValue, Node, Note, Rseed};
use vizor_vault_core::signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError};
use vizor_vault_protocol::{
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
    NetworkId, RequestId, SigningRequest,
};
use zcash_client_backend::fees::StandardFeeRule;
use zcash_keys::keys::UnifiedFullViewingKey;
use zcash_primitives::transaction::builder::{BuildConfig, Builder, BundlePadding};
use zcash_protocol::{
    consensus::{Network, NetworkUpgrade, Parameters},
    memo::MemoBytes,
    value::Zatoshis,
};

fn witness<H: Hashable>() -> MerklePath<H, 32> {
    MerklePath::from_parts((0..32).map(|i| H::empty_root(i.into())).collect(), 0.into()).unwrap()
}

// Mirror Vault's mixed_original cases with a single synthetic leaf per pool.
// Only the mixed cases spend real Ironwood value. Otherwise IO finalization
// supplies signed zero-value receiving dummies for the Ironwood outputs.
fn original(source: &AccountExport, mixed: bool, returned: u64) -> Pczt {
    let network = Network::TestNetwork;
    let target = network.activation_height(NetworkUpgrade::Nu8).unwrap();
    let keys = UnifiedFullViewingKey::decode(&network, source.ufvk()).unwrap();
    let sapling = keys.sapling().unwrap();
    let ironwood = keys.orchard().unwrap();
    let note = Note::from_parts(
        sapling.default_address().1,
        NoteValue::from_raw(1_000_000),
        Rseed::AfterZip212([0x92; 32]),
    );
    let path = witness::<Node>();
    let rho = Rho::from_bytes(&[1; 32]).unwrap();
    let coin = orchard::Note::from_parts(
        ironwood.address_at(99u32, Scope::External),
        orchard::value::NoteValue::from_raw(1_000_000),
        rho,
        RandomSeed::from_bytes([0x93; 32], &rho).unwrap(),
        NoteVersion::V3,
    )
    .unwrap();
    let coin_path = witness::<MerkleHashOrchard>();
    let mut builder = Builder::new(
        network,
        target,
        BuildConfig::Standard {
            sapling_anchor: Some(path.root(Node::from_cmu(&note.cmu())).into()),
            orchard_anchor: None,
            ironwood_anchor: Some(if mixed {
                coin_path
                    .root(MerkleHashOrchard::from_cmx(&coin.commitment().into()))
                    .into()
            } else {
                orchard::Anchor::empty_tree()
            }),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    builder
        .add_sapling_spend::<StandardFeeRule>(sapling.fvk().clone(), note, path)
        .unwrap();
    if mixed {
        builder
            .add_ironwood_spend::<StandardFeeRule>(ironwood.clone(), coin, coin_path.into())
            .unwrap();
    }
    let inputs = if mixed { 2_000_000 } else { 1_000_000 };
    let remaining = inputs - 20_000 - returned;
    for (i, address) in [sapling.default_address().1, sapling.change_address().1]
        .into_iter()
        .enumerate()
    {
        builder
            .add_sapling_output::<StandardFeeRule>(
                None,
                address,
                Zatoshis::from_u64(if i == 0 { returned } else { 0 }).unwrap(),
                MemoBytes::empty(),
            )
            .unwrap();
        builder
            .add_ironwood_output::<StandardFeeRule>(
                None,
                ironwood.address_at(i as u32, Scope::Internal),
                Zatoshis::from_u64(if i == 0 { remaining } else { 0 }).unwrap(),
                MemoBytes::empty(),
            )
            .unwrap();
    }
    let built = builder
        .build_for_pczt(
            voting_crypto_deps::rand::rngs::OsRng,
            &StandardFeeRule::Zip317,
        )
        .unwrap();
    IoFinalizer::new(Creator::build_from_parts(built.pczt_parts).unwrap())
        .finalize_io()
        .unwrap()
}

#[test]
fn nu8_sapling_outputs_allow_only_sapling_sources_and_verified_ironwood_dummies() {
    let source = AccountExport::decode(&synthetic_account_qr(NetworkId::Testnet, false)).unwrap();
    let account = source.as_protocol_export().account_commitment;
    let signer = synthetic_signer();
    let identity = signer.process_viewing_identity().unwrap();
    for mixed in [false, true] {
        for returned in [0, 500_000] {
            let pczt = original(&source, mixed, returned);
            assert_eq!(pczt.sapling().outputs().len(), 2);
            assert_eq!(
                *pczt.sapling().value_sum(),
                1_000_000 - i128::from(returned)
            );
            let bytes = pczt.clone().serialize().unwrap();
            let originals = [OriginalMemberSnapshot::new(0, &bytes)];
            let child = SigningRequest::new(
                RequestId::new([1; 32]),
                NetworkId::Testnet,
                account,
                payment_signer_view(pczt).unwrap(),
            )
            .unwrap();
            assert_eq!(
                policy::branch(&child).unwrap(),
                vizor_vault_core::SupportedConsensusBranch::Nu8
            );
            let request = SigningRoundRequest::new(
                LogicalOperationId::new([2; 32]),
                NetworkId::Testnet,
                account,
                vec![SigningRoundRequestChild::new(0, child)],
            )
            .unwrap();
            let body = request.encode_sensitive().unwrap();
            let wallet = prepare_original_round(&source, &originals, &body);
            if mixed {
                let host = identity.prepare_signing_request(
                    policy::round(&request).unwrap(),
                    request,
                    SigningRoundLimits::for_signing_request().unwrap(),
                );
                assert_eq!(
                    host.err(),
                    Some(SigningRoundPrepareError::UnsupportedSapling)
                );
                assert_eq!(wallet.err(), Some(RoundApplicationError::Preparation));
            } else {
                let response = sign_host_request(&body);
                let staged = wallet
                    .unwrap()
                    .verify_and_stage(&source, &originals, &response)
                    .unwrap();
                assert_eq!(staged.members().len(), 1);
            }
        }
    }
}
