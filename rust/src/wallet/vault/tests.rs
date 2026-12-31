use super::{AccountExport, AccountQrDecoder, Error, ScanStatus};
use crate::wallet::network::WalletNetwork;
use prost::Message as _;
use std::time::Duration;
use vizor_vault_protocol::{MessageKind, NetworkId};

pub(super) const TESTNET_ACCOUNT: &[u8] =
    include_bytes!("fixtures/sapling-viewing-account/testnet-account.pb");
const ACCOUNTS: [(WalletNetwork, &[u8]); 2] = [
    (WalletNetwork::Test, TESTNET_ACCOUNT),
    (
        WalletNetwork::Main,
        include_bytes!("fixtures/sapling-viewing-account/mainnet-account.pb"),
    ),
];

fn source() -> AccountExport {
    AccountExport::decode(TESTNET_ACCOUNT).unwrap()
}

// Independent serializer for malformed account cases. The fixture accounts
// use only the required fields of vizor-vault-protocol's Account message.
#[derive(Clone, prost::Message)]
#[prost(skip_debug)]
struct AccountFields {
    #[prost(uint32, tag = "2")]
    network: u32,
    #[prost(uint32, tag = "3")]
    index: u32,
    #[prost(bytes = "vec", tag = "4")]
    fingerprint: Vec<u8>,
    #[prost(string, tag = "5")]
    ufvk: String,
    #[prost(bytes = "vec", tag = "6")]
    commitment: Vec<u8>,
}

#[test]
fn current_account_protobuf_admits_the_same_native_identity() {
    for (network, bytes) in ACCOUNTS {
        let account = AccountExport::decode(bytes).unwrap();
        assert!(account.encode_zeroizing().unwrap().as_slice() == bytes);
        assert_eq!(account.validate_identity(network), Ok(()));
        let admitted = account.clone().admit(network).unwrap();
        let signing = admitted.account().signing_account_context().unwrap();
        let transparent = signing.transparent_context();
        let viewing =
            zcash_keys::keys::UnifiedFullViewingKey::decode(&network, account.ufvk()).unwrap();
        assert_eq!(transparent.seed_fingerprint(), *account.seed_fingerprint());
        assert_eq!(
            transparent.account_commitment().as_bytes(),
            account.commitment()
        );
        assert_eq!(
            transparent.serialized_account_pubkey().as_slice(),
            viewing.p2pkh().unwrap().serialize()
        );
        assert_eq!(
            AccountExport::decode(&account.encode_zeroizing().unwrap()).unwrap(),
            account
        );
    }
}

#[test]
fn account_network_scope_fingerprint_and_semantic_id_are_checked() {
    let account = source();
    let fields = AccountFields::decode(TESTNET_ACCOUNT).unwrap();
    assert!(fields.encode_to_vec() == TESTNET_ACCOUNT);
    for network in [0, 1, 3] {
        let changed = AccountFields {
            network,
            ..fields.clone()
        };
        assert!(AccountExport::decode(&changed.encode_to_vec()).is_err());
    }
    for len in [0, 31, 33] {
        let changed = AccountFields {
            fingerprint: vec![0; len],
            ..fields.clone()
        };
        assert!(AccountExport::decode(&changed.encode_to_vec()).is_err());
    }
    let mut wrong = fields.clone();
    wrong.commitment[0] ^= 1;
    assert!(AccountExport::decode(&wrong.encode_to_vec()).is_err());
    let commitment =
        super::account::compute_commitment(WalletNetwork::Test, 1, account.ufvk()).unwrap();
    let changed = AccountFields {
        index: 1,
        commitment: commitment.to_vec(),
        ..fields
    };
    assert!(AccountExport::decode(&changed.encode_to_vec()).is_err());
}

#[test]
fn account_protobuf_requires_the_complete_canonical_message() {
    for len in 0..TESTNET_ACCOUNT.len() {
        assert!(AccountExport::decode(&TESTNET_ACCOUNT[..len]).is_err());
    }
    let mut nonminimal = TESTNET_ACCOUNT.to_vec();
    nonminimal.splice(1..2, [0x82, 0x00]);
    assert!(AccountExport::decode(&nonminimal).is_err());
    let mut explicit_zero = TESTNET_ACCOUNT.to_vec();
    explicit_zero.splice(2..2, [0x18, 0x00]);
    assert!(AccountExport::decode(&explicit_zero).is_err());
    for extra in [
        &[0][..],
        &[0x10, 2],
        &[0xb0, 1, 1],
        &[0xfa, 1, 0],
        &[0xaa, 1, 0xff, 0xff, 0x7f],
    ] {
        let mut trailing = TESTNET_ACCOUNT.to_vec();
        trailing.extend_from_slice(extra);
        assert!(AccountExport::decode(&trailing).is_err());
    }
    assert_eq!(
        AccountExport::decode(&vec![0; vizor_vault_protocol::MAX_ACCOUNT_BODY_BYTES + 1]),
        Err(Error::SizeLimit)
    );
}

#[test]
fn sdk_single_source_account_qr_completes_one_terminal_native_scan() {
    let account = source();
    let message = vizor_vault_protocol::Message::AccountExport(account.as_protocol_export());
    let mut encoder = vizor_vault_protocol::QrFrameEncoder::new(&message, 400).unwrap();
    assert_eq!(encoder.fragment_count(), 1);
    let frame = encoder.next_frame().unwrap();
    let mut decoder = AccountQrDecoder::new(Duration::ZERO);
    assert_eq!(
        decoder.receive(&frame, Duration::from_secs(3600)),
        Ok(ScanStatus::Complete(account))
    );
    assert_eq!(
        decoder.receive(&frame, Duration::from_secs(3601)),
        Err(Error::Closed)
    );
}

#[test]
fn account_type_is_checked_before_opening_any_body_and_failure_retires_scan() {
    for family in MessageKind::ALL
        .into_iter()
        .filter(|family| *family != MessageKind::Account)
    {
        let frame = [8, 1, 16, family as u8];
        let mut decoder = AccountQrDecoder::new(Duration::ZERO);
        assert_eq!(
            decoder.receive(&frame, Duration::ZERO),
            Err(Error::FrameKind)
        );
        assert_eq!(decoder.receive(&frame, Duration::ZERO), Err(Error::Closed));
    }
    for frame in [&[0xff][..], &[1, 2, 3]] {
        assert_eq!(
            AccountQrDecoder::new(Duration::ZERO).receive(frame, Duration::ZERO),
            Err(Error::FrameKind)
        );
    }
}

#[test]
fn unknown_owned_account_kind_requires_update_and_retires_scan() {
    let frame = vec![8, 1, 16, 127];
    let mut decoder = AccountQrDecoder::new(Duration::ZERO);
    assert_eq!(
        decoder.receive(&frame, Duration::ZERO),
        Err(Error::UnsupportedRequest)
    );
    assert_eq!(decoder.receive(&frame, Duration::ZERO), Err(Error::Closed));
}

#[test]
fn malformed_multi_source_frames_fail_closed() {
    let cycles = account_density_cycles(&source().encode_zeroizing().unwrap());
    let first = &cycles[1][0];
    let bytes = first;
    for index in [4, 10, bytes.len() - 1] {
        let mut corrupt = bytes.clone();
        corrupt[index] ^= 1;
        let invalid = corrupt;
        let mut decoder = AccountQrDecoder::new(Duration::ZERO);
        assert!(decoder.receive(&invalid, Duration::ZERO).is_err());
        assert_eq!(decoder.receive(first, Duration::ZERO), Err(Error::Closed));
    }
    assert_eq!(
        AccountQrDecoder::new(Duration::ZERO).receive(
            &vec![0; vizor_vault_protocol::MAX_QR_FRAME_BYTES + 1],
            Duration::ZERO
        ),
        Err(Error::SizeLimit)
    );
}

#[test]
fn clock_rollback_and_cancellation_do_not_affect_a_replacement_scan() {
    let account = source();
    let frame = account_frame(&account.encode_zeroizing().unwrap());
    let mut old = AccountQrDecoder::new(Duration::from_secs(1));
    assert_eq!(
        old.receive(&frame, Duration::ZERO),
        Err(Error::ClockWentBackwards)
    );
    let mut cancelled = AccountQrDecoder::new(Duration::ZERO);
    cancelled.cancel();
    assert_eq!(
        cancelled.receive(&frame, Duration::ZERO),
        Err(Error::Closed)
    );
    let mut replacement = AccountQrDecoder::new(Duration::ZERO);
    assert_eq!(
        replacement.receive(&frame, Duration::from_secs(7200)),
        Ok(ScanStatus::Complete(account))
    );
}

#[test]
fn account_admission_requires_exactly_the_supported_viewing_key_components() {
    use zcash_address::unified::{Encoding, Fvk};
    use zcash_keys::keys::UnifiedFullViewingKey;
    use zcash_protocol::consensus::Parameters;

    let source = source();
    let full = UnifiedFullViewingKey::decode(&WalletNetwork::Test, source.ufvk()).unwrap();
    let orchard = Fvk::Orchard(full.orchard().unwrap().to_bytes());
    let sapling = Fvk::Sapling(full.sapling().unwrap().to_bytes());
    let transparent = Fvk::P2pkh(full.p2pkh().unwrap().serialize().try_into().unwrap());
    let extra = Fvk::Unknown {
        typecode: 0xff,
        data: vec![42; 32],
    };
    // The wire commitment is recomputed for each profile. Neither a missing
    // Sapling component nor an additional component is a Wallet account.
    for items in [
        vec![orchard.clone(), transparent.clone()],
        vec![orchard, sapling, transparent, extra],
    ] {
        let ufvk = crate::wallet::keys::test_legacy_ufvk(items)
            .unwrap()
            .encode(&WalletNetwork::Test.network_type());
        let export = vizor_vault_protocol::AccountExport::new(
            vizor_vault_protocol::NetworkId::Testnet,
            0,
            vizor_vault_protocol::SeedFingerprint::new(*source.seed_fingerprint()),
            ufvk,
        )
        .unwrap();
        let bytes = vizor_vault_protocol::Message::AccountExport(export)
            .encode_zeroizing()
            .unwrap();
        assert!(
            vizor_vault_protocol::Message::decode_for_kind(MessageKind::Account, &bytes).is_ok()
        );
        assert_eq!(AccountExport::decode(&bytes), Err(Error::InvalidViewingKey));
        let frame = account_frame(&bytes);
        let mut decoder = AccountQrDecoder::new(Duration::ZERO);
        assert_eq!(
            decoder.receive(&frame, Duration::ZERO),
            Err(Error::InvalidViewingKey)
        );
        assert_eq!(decoder.receive(&frame, Duration::ZERO), Err(Error::Closed));
    }
}

pub(super) fn account_frame(bytes: &[u8]) -> zeroize::Zeroizing<Vec<u8>> {
    let message =
        vizor_vault_protocol::Message::decode_for_kind(MessageKind::Account, bytes).unwrap();
    vizor_vault_protocol::QrFrameEncoder::for_account(&message)
        .unwrap()
        .next_frame()
        .unwrap()
}

fn account_density_cycles(bytes: &[u8]) -> Vec<Vec<zeroize::Zeroizing<Vec<u8>>>> {
    let message =
        vizor_vault_protocol::Message::decode_for_kind(MessageKind::Account, bytes).unwrap();
    [1, 2, 4, 8]
        .into_iter()
        .map(|parts| {
            let mut encoder = if parts == 1 {
                vizor_vault_protocol::QrFrameEncoder::for_account(&message).unwrap()
            } else {
                vizor_vault_protocol::QrFrameEncoder::for_account_multipart(
                    &message,
                    bytes.len().div_ceil(parts),
                )
                .unwrap()
            };
            assert_eq!(encoder.fragment_count(), parts);
            (0..parts).map(|_| encoder.next_frame().unwrap()).collect()
        })
        .collect()
}

#[test]
fn public_account_densities_complete_and_switch_at_every_partial_position() {
    for (_, bytes) in ACCOUNTS {
        let cycles = account_density_cycles(bytes);
        assert!(cycles[0][0] == account_frame(bytes));
        for first in &cycles[1..] {
            for k in 0..first.len() {
                for next in &cycles[1..] {
                    let mut decoder = AccountQrDecoder::new(Duration::ZERO);
                    let mut seen = 0;
                    let mut complete = false;
                    for frame in first[..k].iter().chain(next) {
                        match decoder.receive(frame, Duration::ZERO).unwrap() {
                            ScanStatus::Complete(account) => {
                                assert!(account.encode_zeroizing().unwrap().as_slice() == bytes);
                                assert_eq!(
                                    decoder.receive(frame, Duration::ZERO),
                                    Err(Error::Closed)
                                );
                                complete = true;
                                break;
                            }
                            ScanStatus::Pending {
                                unique_parts,
                                source_parts,
                            } => {
                                assert_eq!(source_parts, 8);
                                assert!(unique_parts > seen);
                                seen = unique_parts;
                            }
                            ScanStatus::Duplicate {
                                unique_parts,
                                source_parts,
                            } => {
                                assert_eq!((unique_parts, source_parts), (seen, 8));
                            }
                        }
                    }
                    assert!(complete);
                }
            }
        }
    }
}

#[test]
fn account_density_changes_do_not_replace_clock_or_attempt_budget() {
    let cycles = account_density_cycles(TESTNET_ACCOUNT);
    let mut decoder = AccountQrDecoder::new(Duration::ZERO);
    decoder
        .receive(&cycles[1][0], Duration::from_secs(3600))
        .unwrap();
    decoder
        .receive(&cycles[2][0], Duration::from_secs(3601))
        .unwrap();
    assert_eq!(
        decoder.receive(&cycles[1][0], Duration::from_secs(3600)),
        Err(Error::ClockWentBackwards)
    );
    assert_eq!(
        decoder.receive(&cycles[1][0], Duration::from_secs(3602)),
        Err(Error::Closed)
    );
    let mut decoder = AccountQrDecoder::new(Duration::ZERO);
    // Two short primary frames stay below the byte budget; only two unique
    // fragments are charged even though both are revisited many times.
    for i in 0..vizor_vault_protocol::MAX_INGEST_ATTEMPTS {
        assert!(matches!(
            decoder.receive(&cycles[1 + i % 2][0], Duration::ZERO),
            Ok(ScanStatus::Pending { .. } | ScanStatus::Duplicate { .. })
        ));
    }
    assert_eq!(
        decoder.receive(&cycles[1][0], Duration::ZERO),
        Err(Error::ResourceLimit)
    );
    assert_eq!(
        decoder.receive(&cycles[1][0], Duration::ZERO),
        Err(Error::Closed)
    );
}

#[test]
fn public_account_information_survives_every_density() {
    for (_, original) in ACCOUNTS {
        let vizor_vault_protocol::Message::AccountExport(account) =
            vizor_vault_protocol::Message::decode_for_kind(MessageKind::Account, original).unwrap()
        else {
            panic!("account fixture")
        };
        let message = vizor_vault_protocol::Message::AccountExport(
            account
                .with_display_name(Some("Public density fixture".into()))
                .unwrap(),
        );
        let bytes = message.encode_zeroizing().unwrap();
        for cycle in account_density_cycles(&bytes) {
            let mut decoder = AccountQrDecoder::new(Duration::ZERO);
            let mut complete = None;
            for frame in cycle {
                if let ScanStatus::Complete(account) =
                    decoder.receive(&frame, Duration::ZERO).unwrap()
                {
                    complete = Some(account);
                }
            }
            let account = complete.unwrap();
            assert!(account.encode_zeroizing().unwrap() == bytes);
            assert_eq!(account.display_name(), Some("Public density fixture"));
        }
    }
}

#[test]
fn native_snapshot_rejects_truncation_noncanonical_data_and_cross_transport_use() {
    let account = source();
    let bytes = account.encode_native_identity();
    assert_eq!(
        AccountExport::decode_native_identity(&bytes).unwrap(),
        account
    );
    assert!(AccountExport::decode(&bytes).is_err());
    for length in 0..bytes.len() {
        assert!(AccountExport::decode_native_identity(&bytes[..length]).is_err());
    }
    // Truncated tag, duplicate network, explicit default index and unknown field.
    for suffix in [&[0][..], &[8, 2], &[16, 0], &[40, 1]] {
        let mut trailing = bytes.clone();
        trailing.extend_from_slice(suffix);
        assert!(AccountExport::decode_native_identity(&trailing).is_err());
    }
    let mut noncanonical = bytes.clone();
    noncanonical.splice(1..2, [0x82, 0x00]);
    assert!(AccountExport::decode_native_identity(&noncanonical).is_err());
    assert!(AccountExport::decode_native_identity(&account.encode_zeroizing().unwrap()).is_err());
}

#[test]
fn account_qr_quantum_safe_keys_survive_decode_and_encode() {
    let bytes = super::synthetic_account_qr(NetworkId::Testnet, true);
    let decoded = AccountExport::decode(&bytes).unwrap();
    assert_eq!(vizor_vault_protocol::pq_keys::MAX_PQ_KEYS, 10);
    assert_eq!(decoded.pq_keys().unwrap().len(), 1);
    let plain =
        AccountExport::decode(&super::synthetic_account_qr(NetworkId::Testnet, false)).unwrap();
    assert_eq!(decoded, plain);
    assert_eq!(plain.pq_keys(), None);
    for cycle in account_density_cycles(&bytes) {
        let mut decoder = AccountQrDecoder::new(Duration::ZERO);
        let mut complete = None;
        for frame in cycle {
            if let ScanStatus::Complete(account) = decoder.receive(&frame, Duration::ZERO).unwrap()
            {
                complete = Some(account);
            }
        }
        assert!(complete.unwrap().encode_zeroizing().unwrap().as_slice() == bytes);
    }
}

#[test]
fn connect_rejects_extended_key_windows_even_when_the_wire_format_allows_them() {
    use vizor_vault_protocol::pq_keys::{AccountPqKeys, MAX_PQ_KEYS};
    let account = super::synthetic_signer().account_export().unwrap();
    for count in [2, MAX_PQ_KEYS] {
        let keys = AccountPqKeys::new(vec![[1; 40]; count])
            .unwrap()
            .with_binding_signature([0; 64]);
        let bytes =
            vizor_vault_protocol::Message::AccountExport(account.clone().with_pq_keys(Some(keys)))
                .encode_zeroizing()
                .unwrap();
        assert_eq!(
            AccountExport::decode(&bytes),
            Err(Error::UnsupportedRequest)
        );
    }
}

// Pre-NU9 wire layout for the tests of fields 23 and 24 in isolation.
fn legacy_account_qr(network: NetworkId, public: bool) -> Vec<u8> {
    let signer = super::synthetic_signer_for(network);
    let identity = signer.process_viewing_identity().unwrap();
    let mut export = identity.account_export().unwrap();
    export.shielded_pq_keys = None;
    export.pq_keys = public.then(|| signer.pq_account_keys(None, &identity).unwrap());
    vizor_vault_protocol::Message::AccountExport(export)
        .encode_zeroizing()
        .unwrap()
        .to_vec()
}

#[test]
fn unsigned_or_transplanted_quantum_safe_keys_are_rejected() {
    let bytes = legacy_account_qr(NetworkId::Testnet, true);
    let account = AccountExport::decode(&bytes).unwrap().as_protocol_export();
    let keys = account.pq_keys.clone().unwrap();
    // Field 24 is a two-byte tag, a one-byte length and a compact signature.
    let end = bytes.len() - 67;
    assert!(bytes[end..end + 3] == [0xc2, 1, 64]);
    assert!(AccountExport::decode(&bytes[..end]).is_err());

    let other = super::synthetic_signer_for(NetworkId::Mainnet)
        .account_export()
        .unwrap();
    let transplanted = vizor_vault_protocol::Message::AccountExport(other.with_pq_keys(Some(keys)))
        .encode_zeroizing()
        .unwrap();
    assert_eq!(
        AccountExport::decode(&transplanted),
        Err(Error::CommitmentMismatch)
    );
    let mut corrupt = bytes;
    *corrupt.last_mut().unwrap() ^= 1;
    assert_eq!(
        AccountExport::decode(&corrupt),
        Err(Error::CommitmentMismatch)
    );
}

#[test]
fn a_malformed_quantum_safe_key_entry_refuses_the_whole_account_qr() {
    let bytes = legacy_account_qr(NetworkId::Testnet, true);
    // Field 23 carries a 44-byte PqKeys message. Zero profile and start
    // index are omitted, leaving scheme 1 and the single 40-byte key.
    let at = bytes.len() - 67 - 47;
    assert!(bytes[at..at + 7] == [0xba, 1, 44, 8, 1, 34, 40]);
    let mut wrong_scheme = bytes.clone();
    wrong_scheme[at + 4] = 2;
    assert!(AccountExport::decode(&wrong_scheme).is_err());
    for tag in [16, 24] {
        let mut malformed = bytes.clone();
        malformed[at + 2] += 2;
        malformed.splice(at + 5..at + 5, [tag, 1]);
        assert!(AccountExport::decode(&malformed).is_err());
    }
}

#[cfg(not(feature = "bonsai-regtest"))]
#[test]
fn builds_without_quantum_safe_ignore_the_account_qr_keys() {
    let qr = AccountExport::decode(&super::synthetic_account_qr(NetworkId::Testnet, true)).unwrap();
    assert_eq!(
        crate::wallet::keys::vault_quantum_safe_keys(&qr, WalletNetwork::Test),
        None
    );
}

#[test]
fn vault_preflight_matches_imported_software_only_at_the_same_account_index() {
    use crate::api::vault::find_existing_vault_account;
    use crate::wallet::keys;

    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("wallet.sqlite");
    let path = path.to_str().unwrap();
    let qr = super::synthetic_account_qr(NetworkId::Testnet, true);
    let lookup = || find_existing_vault_account(path.into(), "test".into(), qr.clone());
    assert!(lookup().is_err());
    let network = WalletNetwork::Test;
    let seed = keys::mnemonic_to_seed(&keys::mnemonic_from_entropy(&[0; 32]).unwrap()).unwrap();
    let other = keys::mnemonic_to_seed(&keys::mnemonic_from_entropy(&[1; 32]).unwrap()).unwrap();
    let height = Some(3_500_001);
    keys::init_db_and_create_account(path, network, &other, height, "First").unwrap();
    keys::add_account_at_index(path, network, "Index one", &seed, height, 1).unwrap();
    assert!(lookup().unwrap().is_none());
    let (uuid, _) = keys::add_account(path, network, "Index zero", &seed, height).unwrap();
    let found = lookup().unwrap().unwrap();
    assert_eq!(found.account_uuid, uuid);
    assert_eq!(found.hardware_signer_kind, None);
}

#[test]
fn vault_preflight_reports_the_stored_signer_for_both_qr_types() {
    use crate::api::vault as api;
    use crate::wallet::keys::{self, HardwareSignerKind};
    use zcash_address::unified::{Container, Encoding, Fvk, Ufvk};

    // Same public zero-entropy fixture as synthetic_account_qr.
    let seed = keys::mnemonic_to_seed(&keys::mnemonic_from_entropy(&[0; 32]).unwrap()).unwrap();
    let other = keys::mnemonic_to_seed(&keys::mnemonic_from_entropy(&[1; 32]).unwrap()).unwrap();
    let height = 3_500_001;
    for (network, name, id) in [
        (WalletNetwork::Main, "main", NetworkId::Mainnet),
        (WalletNetwork::Test, "test", NetworkId::Testnet),
    ] {
        let plain = super::synthetic_account_qr(id, false);
        let with_keys = super::synthetic_account_qr(id, true);
        let account = AccountExport::decode(&plain).unwrap();
        // Legacy device exports omit Sapling but match the same receiving keys.
        let (net, _, full) = Ufvk::decode(account.ufvk()).unwrap();
        let hardware = keys::test_legacy_ufvk(
            full.items()
                .into_iter()
                .filter(|item| !matches!(item, Fvk::Sapling(_)))
                .collect(),
        )
        .unwrap()
        .encode(&net);

        for signer in [
            None,
            Some(HardwareSignerKind::Keystone),
            Some(HardwareSignerKind::Ledger),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let path = dir.path().join("wallet.sqlite");
            let path = path.to_str().unwrap();
            let lookup = |qr: &[u8]| {
                api::find_existing_vault_account(path.into(), name.into(), qr.to_vec()).unwrap()
            };
            let import = || {
                api::import_vault_account(
                    path.into(),
                    name.into(),
                    "Vault".into(),
                    with_keys.clone(),
                    height,
                )
            };
            let uuid = if let Some(kind) = signer {
                keys::import_hardware_account(
                    path,
                    network,
                    "Device",
                    &hardware,
                    account.seed_fingerprint(),
                    0,
                    Some(height),
                    kind,
                )
                .unwrap()
                .0
            } else {
                keys::init_db_and_create_account(path, network, &seed, Some(height), "Software")
                    .unwrap()
                    .0
            };
            keys::add_account(path, network, "Other", &other, Some(height)).unwrap();
            for qr in [&plain, &with_keys] {
                let found = lookup(qr).unwrap();
                assert_eq!(found.account_uuid, uuid);
                assert_eq!(
                    found.hardware_signer_kind.as_deref(),
                    signer.map(|kind| kind.as_str())
                );
            }
            // Neither a direct key update nor a racing import may reclassify the account.
            assert!(api::add_vault_account_quantum_safe_keys(
                uuid.clone(),
                path.into(),
                name.into(),
                with_keys.clone()
            )
            .is_err());
            assert_eq!(
                import().err().as_deref(),
                Some("This account is already in Vizor.")
            );
            assert_eq!(
                lookup(&with_keys).unwrap().hardware_signer_kind.as_deref(),
                signer.map(|kind| kind.as_str())
            );

            keys::delete_account(path, network, &uuid).unwrap();
            assert!(lookup(&with_keys).is_none());
            let new_uuid = import().unwrap().account_uuid;
            let found = lookup(&plain).unwrap();
            assert_ne!(new_uuid, uuid);
            assert_eq!(found.account_uuid, new_uuid);
            assert_eq!(found.hardware_signer_kind.as_deref(), Some("vault"));
        }
    }
}

#[cfg(feature = "bonsai-regtest")]
#[test]
fn upgrade_is_bound_to_the_selected_vault_and_never_replaces_keys() {
    use crate::api::vault::{
        add_vault_account_quantum_safe_keys, import_vault_account, vault_account_quantum_safe_keys,
    };
    for (network, id) in [("main", NetworkId::Mainnet), ("test", NetworkId::Testnet)] {
        let dir = tempfile::tempdir().unwrap();
        let path = dir
            .path()
            .join("wallet.sqlite")
            .to_str()
            .unwrap()
            .to_owned();
        let account = import_vault_account(
            path.clone(),
            network.into(),
            "Synthetic".into(),
            legacy_account_qr(id, false),
            3_500_001,
        )
        .unwrap();
        let uuid = account.account_uuid;
        let qr = legacy_account_qr(id, true);
        let check = |bytes: &[u8]| {
            vault_account_quantum_safe_keys(path.clone(), network.into(), bytes.to_vec())
        };
        let add = |target, bytes: &[u8]| {
            add_vault_account_quantum_safe_keys(
                target,
                path.clone(),
                network.into(),
                bytes.to_vec(),
            )
        };

        // Keep the complete public identity and the original signature. Change
        // each receiver in turn before any key is stored.
        let decoded = AccountExport::decode(&qr).unwrap();
        for key in decoded.pq_keys().unwrap() {
            let mut changed = qr.clone();
            let start = changed.windows(key.len()).position(|w| w == key).unwrap();
            changed[start] ^= 1;
            assert_eq!(
                AccountExport::decode(&changed),
                Err(Error::CommitmentMismatch)
            );
            assert!(check(&changed).is_err());
            assert!(add(uuid.clone(), &changed).is_err());
        }
        assert_eq!(check(&qr).unwrap(), "add");
        assert!(add(uuid::Uuid::new_v4().to_string(), &qr).is_err());
        assert_eq!(check(&qr).unwrap(), "add");
        // Changing only field 4 preserves the signed keys and account, but
        // must never rewrite the stored derivation or match a different journal.
        let mut export = decoded.as_protocol_export();
        let mut hint = *decoded.seed_fingerprint();
        hint[0] ^= 1;
        export.seed_fingerprint = vizor_vault_protocol::SeedFingerprint::new(hint);
        let rescan = vizor_vault_protocol::Message::AccountExport(export)
            .encode_zeroizing()
            .unwrap();
        let changed = AccountExport::decode(&rescan).unwrap();
        assert_eq!(changed, decoded);
        assert_ne!(
            changed.encode_native_identity(),
            decoded.encode_native_identity()
        );
        assert_eq!(check(&rescan).unwrap(), "add");
        assert_eq!(add(uuid.clone(), &rescan).unwrap(), uuid);
        let matches_journal = |account: &AccountExport| {
            crate::wallet::keys::vault_account_identity_matches(
                &path,
                decoded.network(),
                &uuid,
                account.account_index(),
                account.ufvk(),
                account.seed_fingerprint(),
            )
            .unwrap()
        };
        assert!(matches_journal(&decoded));
        assert!(!matches_journal(&changed));
        assert_eq!(check(&qr).unwrap(), "same");
        assert_eq!(add(uuid.clone(), &qr).unwrap(), uuid);

        // Even an authenticated rescan cannot replace a conflicting stored key.
        let conn = rusqlite::Connection::open(&path).unwrap();
        assert_eq!(
            conn.execute(
                "UPDATE ext_vizor_bonsai_vault_keys SET public_key=zeroblob(40) WHERE key_index=0",
                []
            )
            .unwrap(),
            1
        );
        assert_eq!(check(&qr).unwrap(), "different");
        assert_eq!(add(uuid, &qr).unwrap_err(), "vault_keys_differ");
        assert_eq!(check(&qr).unwrap(), "different");
    }
}

#[test]
fn shielded_pq_binding_rejects_tampering_high_s_and_wrong_domain() {
    use secp256k1::{ecdsa, Message, SecretKey};
    use sha2::{Digest, Sha256};
    use transparent::keys::{AccountPrivKey, NonHardenedChildIndex};
    let export = super::synthetic_signer().account_export().unwrap();
    let encode = |qr| {
        vizor_vault_protocol::Message::AccountExport(qr)
            .encode_zeroizing()
            .unwrap()
    };
    let bytes = encode(export.clone());
    let decoded = AccountExport::decode(&bytes).unwrap();
    assert!(decoded.encode_zeroizing().unwrap() == bytes);
    assert!(decoded.shielded_viewing_keys().unwrap().is_some());

    // Sign the same transcript with the fixture's child 0/0. Only the
    // domain's final NUL differs in the negative case.
    let seed = bip0039::Mnemonic::<bip0039::English>::from_entropy([0; 32])
        .unwrap()
        .to_seed("");
    let child = AccountPrivKey::from_seed(&WalletNetwork::Test, &seed, zip32::AccountId::ZERO)
        .unwrap()
        .derive_external_secret_key(NonHardenedChildIndex::ZERO)
        .unwrap();
    let keys = export.shielded_pq_keys.as_ref().unwrap();
    let sign = |domain: &[u8]| {
        let digest = Sha256::new()
            .chain_update(domain)
            .chain_update(export.account_commitment.as_bytes())
            .chain_update(export.seed_fingerprint.as_bytes())
            .chain_update([1, 0])
            .chain_update(keys.public_key)
            .chain_update(&keys.trapdoor_secret[..])
            .finalize();
        ecdsa::sign(Message::from_digest(digest.into()), &child).serialize_compact()
    };
    assert!(sign(b"vizor-vault/account-shielded-pq-keys/v1\0") == keys.binding_signature);
    for change in 0..6 {
        let mut altered = export.clone();
        let binding = altered.shielded_pq_keys.as_mut().unwrap();
        match change {
            0 => binding.public_key[0] ^= 1,
            1 => binding.trapdoor_secret[31] ^= 1,
            2 => binding.binding_signature[0] ^= 1,
            3 => altered.seed_fingerprint = vizor_vault_protocol::SeedFingerprint::new([9; 32]),
            4 => binding.binding_signature = sign(b"vizor-vault/account-shielded-pq-keys/v1"),
            _ => {
                let s = SecretKey::from_secret_bytes(
                    binding.binding_signature[32..].try_into().unwrap(),
                )
                .unwrap();
                binding.binding_signature[32..].copy_from_slice(&s.negate().to_secret_bytes());
            }
        }
        assert_eq!(
            AccountExport::decode(&encode(altered)),
            Err(Error::CommitmentMismatch)
        );
    }
    let mut wrong_commitment = bytes;
    let start = wrong_commitment
        .windows(32)
        .position(|w| w == decoded.commitment())
        .unwrap();
    wrong_commitment[start] ^= 1;
    assert!(AccountExport::decode(&wrong_commitment).is_err());
}

fn assert_no_shielded_keys(conn: &rusqlite::Connection) {
    for table in ["switched_ironwood_keys"] {
        if conn.table_exists(None, table).unwrap() {
            let count: u32 = conn
                .query_row(&format!("SELECT COUNT(*) FROM {table}"), [], |row| {
                    row.get(0)
                })
                .unwrap();
            assert_eq!(count, 0, "{table}");
        }
    }
}

#[test]
fn mainnet_rescan_ignores_shielded_keys_and_refuses_to_store_them() {
    use crate::api::vault;
    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    let account = vault::import_vault_account(
        path.into(),
        "main".into(),
        "Vault".into(),
        legacy_account_qr(NetworkId::Mainnet, false),
        4_800_000,
    )
    .unwrap();
    let qr = super::synthetic_account_qr(NetworkId::Mainnet, false);
    assert!(AccountExport::decode(&qr)
        .unwrap()
        .shielded_viewing_keys()
        .unwrap()
        .is_some());
    assert_eq!(
        vault::vault_account_quantum_safe_keys(path.into(), "main".into(), qr.clone()).unwrap(),
        "none"
    );
    assert_eq!(
        vault::add_vault_account_quantum_safe_keys(
            account.account_uuid,
            path.into(),
            "main".into(),
            qr
        )
        .unwrap_err(),
        "This account QR has no Quantum-Safe keys to add"
    );
    assert_no_shielded_keys(&rusqlite::Connection::open(path).unwrap());
}

#[test]
fn shielded_pq_pairing_retains_the_profile_with_or_without_public_keys() {
    use crate::api::vault;
    use crate::wallet::keys;
    use zcash_client_backend::pq_shielded::SpendingKeys;
    let seed = bip0039::Mnemonic::<bip0039::English>::from_entropy([0; 32])
        .unwrap()
        .to_seed("");
    for (id, network, name) in [
        (NetworkId::Mainnet, WalletNetwork::Main, "main"),
        (NetworkId::Testnet, WalletNetwork::Test, "test"),
    ] {
        let signer = super::synthetic_signer_for(id);
        let identity = signer.process_viewing_identity().unwrap();
        let expected = SpendingKeys::from_seed(&network, &seed, zip32::AccountId::ZERO)
            .unwrap()
            .viewing_keys()
            .unwrap();
        let public_keys = signer.pq_account_keys(None, &identity).unwrap();
        for public in [None, Some(public_keys)] {
            let export = identity.account_export().unwrap().with_pq_keys(public);
            let bytes = vizor_vault_protocol::Message::AccountExport(export)
                .encode_zeroizing()
                .unwrap();
            let mut decoder = AccountQrDecoder::new(Duration::ZERO);
            let ScanStatus::Complete(scanned) = decoder
                .receive(&account_frame(&bytes), Duration::ZERO)
                .unwrap()
            else {
                panic!("incomplete Vault QR")
            };
            let draft = vault::validate_vault_account_export(
                scanned.encode_zeroizing().unwrap().to_vec(),
                name.into(),
            )
            .unwrap();
            assert!(scanned.shielded_viewing_keys().unwrap().is_some());
            assert_eq!(draft.has_shielded_keys, network == WalletNetwork::Test);
            assert!(draft.canonical_bytes == *bytes);
            let file = tempfile::NamedTempFile::new().unwrap();
            let path = file.path().to_str().unwrap();
            let account = vault::import_vault_account(
                path.into(),
                name.into(),
                "Vault".into(),
                draft.canonical_bytes,
                4_800_000,
            )
            .unwrap();
            let conn = rusqlite::Connection::open(path).unwrap();
            if network == WalletNetwork::Main {
                assert_no_shielded_keys(&conn);
                let status = if draft.quantum_safe_keys > 0 {
                    "same"
                } else {
                    "none"
                };
                assert_eq!(
                    vault::vault_account_quantum_safe_keys(
                        path.into(),
                        name.into(),
                        bytes.to_vec()
                    )
                    .unwrap(),
                    status
                );
                continue;
            }
            let id = keys::parse_account_uuid(&account.account_uuid).unwrap();
            let stored: Vec<u8> = conn
                .query_row(
                    "SELECT viewing_keys FROM switched_ironwood_keys k JOIN accounts a ON a.id=k.account_id WHERE a.uuid=?1",
                    [id.expose_uuid()],
                    |row| row.get(0),
                )
                .unwrap();
            assert!(stored == expected.to_bytes());
            assert_eq!(
                vault::vault_account_quantum_safe_keys(path.into(), name.into(), bytes.to_vec())
                    .unwrap(),
                "same"
            );
            conn.execute(
                "UPDATE switched_ironwood_keys SET viewing_keys=zeroblob(164)",
                [],
            )
            .unwrap();
            assert_eq!(
                vault::vault_account_quantum_safe_keys(path.into(), name.into(), bytes.to_vec())
                    .unwrap(),
                "different"
            );
            assert!(vault::add_vault_account_quantum_safe_keys(
                account.account_uuid,
                path.into(),
                name.into(),
                bytes.to_vec()
            )
            .is_err());
        }
    }
}

#[cfg(feature = "bonsai-regtest")]
#[test]
fn shielded_pq_upgrade_checks_the_stored_fingerprint_and_commits_both_key_sets_together() {
    use crate::api::vault;
    let network = NetworkId::Testnet;
    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    let legacy = legacy_account_qr(network, false);
    let account = vault::import_vault_account(
        path.into(),
        "test".into(),
        "Vault".into(),
        legacy.clone(),
        4_800_000,
    )
    .unwrap();
    let qr = super::synthetic_account_qr(network, true);
    let check =
        |bytes: Vec<u8>| vault::vault_account_quantum_safe_keys(path.into(), "test".into(), bytes);
    let add = || {
        vault::add_vault_account_quantum_safe_keys(
            account.account_uuid.clone(),
            path.into(),
            "test".into(),
            qr.clone(),
        )
    };
    let conn = rusqlite::Connection::open(path).unwrap();
    let original = AccountExport::decode(&legacy).unwrap();
    conn.execute_batch("UPDATE accounts SET hd_seed_fingerprint=zeroblob(32);")
        .unwrap();
    assert!(check(qr.clone()).is_err());
    assert!(add().is_err());
    conn.execute(
        "UPDATE accounts SET hd_seed_fingerprint=?1",
        [original.seed_fingerprint()],
    )
    .unwrap();
    assert_eq!(check(qr.clone()).unwrap(), "add");

    conn.execute_batch(
        "CREATE TRIGGER fail_profile BEFORE UPDATE OF viewing_keys ON switched_ironwood_keys
        BEGIN SELECT RAISE(ABORT, 'profile write failed'); END;",
    )
    .unwrap();
    assert!(add().is_err());
    assert_eq!(check(legacy_account_qr(network, true)).unwrap(), "add");
    assert_eq!(
        check(super::synthetic_account_qr(network, false)).unwrap(),
        "add_shielded"
    );
    assert_eq!(
        conn.query_row("SELECT COUNT(*) FROM switched_ironwood_keys", [], |row| row
            .get::<_, u32>(0))
            .unwrap(),
        0
    );
    conn.execute_batch("DROP TRIGGER fail_profile").unwrap();
    assert_eq!(add().unwrap(), account.account_uuid);
    assert_eq!(check(qr.clone()).unwrap(), "same");
    assert_eq!(check(legacy).unwrap(), "none");
    assert_eq!(check(qr.clone()).unwrap(), "same");
}
