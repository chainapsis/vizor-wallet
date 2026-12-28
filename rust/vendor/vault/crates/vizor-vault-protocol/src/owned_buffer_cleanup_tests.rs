use super::*;
use zeroize::Zeroizing;

fn reset(stats: &'static std::thread::LocalKey<std::cell::Cell<SensitiveCleanupStats>>) {
    stats.with(|value| value.set(SensitiveCleanupStats::default()));
}

fn stats(
    stats: &'static std::thread::LocalKey<std::cell::Cell<SensitiveCleanupStats>>,
) -> SensitiveCleanupStats {
    stats.with(std::cell::Cell::get)
}

fn signature(action_index: u32, fill: u8) -> ActionSignature {
    ActionSignature {
        pool: PoolId::Orchard,
        action_index,
        signature: [fill; 64].into(),
    }
}

fn signing_response(signatures: Vec<ActionSignature>) -> SigningResponse {
    SigningResponse::new(
        RequestId([0x11; 32]),
        AccountCommitment([0x12; 32]),
        RequestDigest([0x13; 32]),
        ReviewHash([0x14; 32]),
        signatures,
    )
    .unwrap()
}

pub(super) fn round_request(request: SigningRequest) -> Message {
    use crate::logical_manifest::LogicalOperationId;
    use crate::signing_round::{SigningRoundRequest, SigningRoundRequestChild};
    let operation_id = LogicalOperationId::new([5; 32]);
    Message::SigningRoundRequest(Box::new(
        SigningRoundRequest::new(
            operation_id,
            request.network,
            request.account_commitment,
            vec![SigningRoundRequestChild::new(0, request)],
        )
        .unwrap(),
    ))
}
pub(super) fn round_response(signatures: Vec<ActionSignature>) -> Message {
    use crate::signing_round::{SigningRoundResponse, SigningRoundResponseItem};
    let Message::SigningRoundRequest(request) = round_request(
        SigningRequest::new(
            RequestId([1; 32]),
            NetworkId::Testnet,
            AccountCommitment([2; 32]),
            vec![3; 32],
        )
        .unwrap(),
    ) else {
        unreachable!()
    };
    Message::SigningRoundResponse(Box::new(
        SigningRoundResponse::new(
            &request,
            ReviewHash([4; 32]),
            vec![SigningRoundResponseItem::new(signatures)],
        )
        .unwrap(),
    ))
}

fn decode(kind: MessageKind, wire: &[u8]) -> Result<Message, Error> {
    Message::decode_for_kind(kind, wire)
}

fn assert_all_truncations_are_rejected(kind: MessageKind, wire: &[u8]) {
    for end in 0..wire.len() {
        assert!(decode(kind, &wire[..end]).is_err(), "offset {end}");
    }
}

fn assert_all_truncations_clear_signatures(kind: MessageKind, wire: &[u8]) {
    for end in 0..wire.len() {
        reset(&ACTION_SIGNATURE_DROPS);
        assert!(decode(kind, &wire[..end]).is_err(), "offset {end}");
        let cleanup = stats(&ACTION_SIGNATURE_DROPS);
        assert_eq!(cleanup.observed, cleanup.cleared, "offset {end}");
    }
}

#[test]
fn current_pczt_leaves_are_zeroizing_cloneable_and_movable() {
    let request = SigningRequest::new(
        RequestId([0x30; 32]),
        NetworkId::Testnet,
        AccountCommitment([0x21; 32]),
        vec![0x30; 31],
    )
    .unwrap();
    let request_copy = request.clone();
    assert_eq!(request, request_copy);
    let owners = [
        Zeroizing::new(request.into_pczt()),
        Zeroizing::new(request_copy.into_pczt()),
    ];
    assert_eq!(owners[0].as_slice(), &[0x30; 31]);
    assert_eq!(owners[1].as_slice(), &[0x30; 31]);
}

#[test]
fn account_export_clears_owned_ufvk_on_constructor_and_decode_failures() {
    reset(&UFVK_TEMP_CLEANUPS);
    assert!(matches!(
        AccountExport::new(
            NetworkId::Testnet,
            0,
            SeedFingerprint([0x51; 32]),
            "owned-sensitive-ufvké".to_owned(),
        ),
        Err(Error::InvalidCanonicalUfvk)
    ));
    assert_eq!(
        stats(&UFVK_TEMP_CLEANUPS),
        SensitiveCleanupStats {
            observed: 1,
            cleared: 1,
        }
    );

    let account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([0x52; 32]),
        "owned-sensitive-ufvk".to_owned(),
    )
    .unwrap();
    let mut wire = Message::AccountExport(account).encode().unwrap();
    *wire.last_mut().unwrap() ^= 1;
    reset(&UFVK_TEMP_CLEANUPS);
    assert!(matches!(
        decode(MessageKind::Account, &wire),
        Err(Error::AccountCommitmentMismatch)
    ));
    assert_eq!(
        stats(&UFVK_TEMP_CLEANUPS),
        SensitiveCleanupStats {
            observed: 1,
            cleared: 1,
        }
    );
}

#[test]
fn action_signatures_clear_on_success_constructor_failure_and_partial_decode() {
    reset(&ACTION_SIGNATURE_DROPS);
    let response = signing_response(vec![signature(0, 0x71)]);
    let response_copy = response.clone();
    drop((response, response_copy));
    assert_eq!(
        stats(&ACTION_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: 2,
            cleared: 2,
        }
    );

    reset(&ACTION_SIGNATURE_DROPS);
    assert!(matches!(
        SigningResponse::new(
            RequestId([0x72; 32]),
            AccountCommitment([0x73; 32]),
            RequestDigest([0x74; 32]),
            ReviewHash([0x75; 32]),
            vec![signature(0, 0x76), signature(0, 0x77)],
        ),
        Err(Error::DuplicateActionSignature { .. })
    ));
    assert_eq!(
        stats(&ACTION_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: 2,
            cleared: 2,
        }
    );

    let wire = round_response(vec![signature(0, 0x78), signature(1, 0x79)])
        .encode()
        .unwrap();
    reset(&ACTION_SIGNATURE_DROPS);
    assert!(decode(MessageKind::RoundResponse, &wire[..wire.len() - 1]).is_err());
    let cleanup = stats(&ACTION_SIGNATURE_DROPS);
    assert_eq!(cleanup.observed, cleanup.cleared);
}

#[test]
fn late_noncanonical_signature_order_clears_every_decoded_signature() {
    let mut wire = round_response(vec![signature(0, 0x7a), signature(1, 0x7b)])
        .encode()
        .unwrap();
    let offset = wire
        .windows(4)
        .position(|value| value == [18, 2, 0, 1])
        .unwrap();
    wire.swap(offset + 2, offset + 3);
    reset(&ACTION_SIGNATURE_DROPS);
    assert_eq!(
        decode(MessageKind::RoundResponse, &wire),
        Err(Error::NonCanonicalActionOrder)
    );
    assert_eq!(
        stats(&ACTION_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: 2,
            cleared: 2,
        }
    );
}

#[test]
fn signing_round_parent_cleanup_keeps_signature_leaf_cleanup() {
    reset(&ACTION_SIGNATURE_DROPS);
    drop(crate::signing_round::SigningRoundResponseItem::new(
        (signing_response(vec![signature(0, 0x81)])).signatures,
    ));
    assert_eq!(
        stats(&ACTION_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: 1,
            cleared: 1,
        }
    );
}

#[test]
fn current_request_decoders_reject_every_truncation_offset() {
    let signing = round_request(
        SigningRequest::new(
            RequestId([0x82; 32]),
            NetworkId::Testnet,
            AccountCommitment([0x21; 32]),
            vec![0x82; 32],
        )
        .unwrap(),
    )
    .encode()
    .unwrap();
    assert_all_truncations_are_rejected(MessageKind::RoundRequest, &signing);
}

#[test]
fn signature_count_rejections_clear_every_owned_signature() {
    reset(&ACTION_SIGNATURE_DROPS);
    assert!(matches!(
        SigningResponse::new(
            RequestId([0x91; 32]),
            AccountCommitment([0x92; 32]),
            RequestDigest([0x93; 32]),
            ReviewHash([0x94; 32]),
            Vec::new(),
        ),
        Err(Error::ActionSignatureCount(0))
    ));
    let signatures = (0..=MAX_ACTION_SIGNATURES)
        .map(|index| signature(index as u32, 0x95))
        .collect();
    assert!(matches!(
        SigningResponse::new(
            RequestId([0x96; 32]),
            AccountCommitment([0x97; 32]),
            RequestDigest([0x98; 32]),
            ReviewHash([0x99; 32]),
            signatures,
        ),
        Err(Error::ActionSignatureCount(count)) if count == MAX_ACTION_SIGNATURES + 1
    ));
    assert_eq!(
        stats(&ACTION_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: MAX_ACTION_SIGNATURES + 1,
            cleared: MAX_ACTION_SIGNATURES + 1,
        }
    );
}

#[test]
fn response_decoders_clear_completed_signatures_at_all_truncation_offsets() {
    let signing = round_response(vec![signature(0, 0xb1), signature(1, 0xb2)])
        .encode()
        .unwrap();
    assert_all_truncations_clear_signatures(MessageKind::RoundResponse, &signing);
}

#[test]
fn current_message_encoding_matches_bounded_and_public_writers() {
    let account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([3; 32]),
        "uviewtest1synthetic".to_owned(),
    )
    .unwrap()
    .with_display_name(Some("Vault".to_owned()))
    .unwrap();
    let account_message = Message::AccountExport(account);
    let Message::AccountExport(decoded_account) =
        decode(MessageKind::Account, &account_message.encode().unwrap()).unwrap()
    else {
        panic!("typed account decode")
    };
    assert_eq!(decoded_account.display_name.as_deref(), Some("Vault"));
    let messages = vec![
        account_message,
        round_request(
            SigningRequest::new(
                RequestId([1; 32]),
                NetworkId::Testnet,
                AccountCommitment([2; 32]),
                vec![0xa5; MAX_PCZT_BYTES],
            )
            .unwrap(),
        ),
        round_response(vec![signature(0, 0xc1)]),
    ];
    for message in messages {
        let reference = message.encode_sensitive().unwrap();
        let emit = |w: &mut protobuf::Writer<'_>| match &message {
            Message::AccountExport(a) => protobuf::account(w, a),
            Message::SigningRoundRequest(r) => protobuf::request(w, r),
            Message::SigningRoundResponse(r) => protobuf::response(w, r),
        };
        assert_eq!(protobuf::encoded_len(emit).unwrap(), reference.len());
        assert_eq!(
            message.encode_sensitive().unwrap().as_slice(),
            reference.as_slice()
        );
        assert_eq!(message.encode().unwrap().as_slice(), reference.as_slice());
        assert_eq!(decode(message.message_type(), &reference).unwrap(), message);

        let mut short = sensitive::SensitiveWriter::with_capacity(reference.len() - 1);
        assert!(emit(&mut protobuf::Writer(&mut short)).is_err());
        // A full rejected writer can retain a zeroizing prefix. Encoding failed,
        // so callers must never adopt that prefix as a complete message.
        if let Ok(prefix) = short.finish() {
            assert_eq!(prefix.len(), reference.len() - 1);
            assert_eq!(prefix.as_slice(), &reference[..reference.len() - 1]);
            assert!(decode(message.message_type(), &prefix).is_err());
        }
    }
}

#[test]
fn responses_reject_removed_software_metadata() {
    let message = round_response(vec![signature(0, 7)]);
    {
        let mut bytes = message.encode().unwrap();
        assert_eq!(decode(message.message_type(), &bytes).unwrap(), message);
        bytes.extend_from_slice(&[0xa2, 1, 3, 9, 8, 7]);
        assert!(matches!(
            decode(message.message_type(), &bytes),
            Err(Error::InvalidProtobuf)
        ));
    }
}

#[test]
fn debug_output_omits_private_payloads() {
    let signature = signature(7, 0xab);
    let rendered = format!("{signature:?}");
    assert!(rendered.contains("action_index: 7"));
    assert!(!rendered.contains("171"), "{rendered}");

    let request = SigningRequest::new(
        RequestId([1; 32]),
        NetworkId::Testnet,
        AccountCommitment([2; 32]),
        vec![35; 32],
    )
    .unwrap();
    let rendered = format!("{request:?}");
    assert!(!rendered.contains("35, 35"), "{rendered}");

    let response = signing_response(vec![signature]);
    let rendered = format!("{response:?}");
    assert!(!rendered.contains("171"), "{rendered}");
    // Request ID, account commitment, request digest and review hash bytes.
    for byte in ["17, 17", "18, 18", "19, 19", "20, 20"] {
        assert!(!rendered.contains(byte), "{rendered}");
    }
    assert!(rendered.contains("RequestId(..)"), "{rendered}");

    let rendered = format!("{:?}", round_response(vec![self::signature(0, 0xab)]));
    assert!(!rendered.contains("total_"), "{rendered}");
    assert!(!rendered.contains("33, 33"), "{rendered}");
}

#[test]
fn account_export_clears_ufvk_and_name_for_every_owner() {
    let account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([0x53; 32]),
        "owned-sensitive-ufvk".to_owned(),
    )
    .unwrap()
    .with_display_name(Some("Wallet 1".to_owned()))
    .unwrap();
    let clone = account.clone();
    reset(&ACCOUNT_EXPORT_DROPS);
    drop(clone);
    drop(account);
    assert_eq!(
        stats(&ACCOUNT_EXPORT_DROPS),
        SensitiveCleanupStats {
            observed: 2,
            cleared: 2,
        }
    );
}

#[test]
fn account_export_clears_rejected_and_replaced_display_names() {
    let account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([0x54; 32]),
        "owned-sensitive-ufvk".to_owned(),
    )
    .unwrap()
    .with_display_name(Some("Wallet 1".to_owned()))
    .unwrap();
    reset(&DISPLAY_NAME_CLEANUPS);
    let account = account
        .with_display_name(Some("Wallet 2".to_owned()))
        .unwrap();
    assert_eq!(account.display_name.as_deref(), Some("Wallet 2"));
    assert!(matches!(
        account.with_display_name(Some("x".repeat(65))),
        Err(Error::ResourceLimit)
    ));
    assert_eq!(
        stats(&DISPLAY_NAME_CLEANUPS),
        SensitiveCleanupStats {
            observed: 2,
            cleared: 2,
        }
    );
}
