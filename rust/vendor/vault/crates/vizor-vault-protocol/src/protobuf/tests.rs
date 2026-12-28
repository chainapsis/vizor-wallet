use super::*;
use crate::{
    ActionSignature, Message, PoolId, ReviewHash, SaplingProofKeyScope, ScopedSaplingProofKey,
    signing_round::{SigningRoundRequest, SigningRoundResponse, SigningRoundResponseItem},
};
use crate::{MessageKind, pq_keys::AccountPqKeys};

const SOURCE: &[u8] = include_bytes!(
    "../../../../fixtures/hash-domains-v1/native-producer-roundtrip/mainnet-ordinary/request.pb"
);
const ACCOUNT: &[u8] = include_bytes!(
    "../../../../fixtures/hash-domains-v1/native-producer-roundtrip/mainnet-ordinary/account-export.pb"
);

fn roundtrip(kind: MessageKind, body: &[u8], pq: bool) -> usize {
    let typed = decode_pending(kind, body, pq).unwrap();
    assert!(*typed.encode_sensitive().unwrap() == body);
    body.len()
}

#[test]
fn production_shapes_preserve_the_exact_sdk_message() {
    for (kind, body) in [
        (MessageKind::Account, ACCOUNT),
        (MessageKind::RoundRequest, SOURCE),
        (
            MessageKind::RoundRequest,
            &include_bytes!(
                "../../../../fixtures/hash-domains-v1/native-immediate-producer/main-immediate-17/request.pb"
            )[..],
        ),
        (
            MessageKind::RoundResponse,
            &include_bytes!(
                "../../../../fixtures/hash-domains-v1/native-immediate-producer/main-immediate-17/response.pb"
            )[..],
        ),
    ] {
        roundtrip(kind, body, false);
    }
}

#[test]
fn account_preserves_optional_display_name_and_key_binding() {
    let Message::AccountExport(account) =
        decode_pending(MessageKind::Account, ACCOUNT, false).unwrap()
    else {
        unreachable!()
    };
    for name in [None, Some(""), Some("Synthetic")] {
        let account = account
            .clone()
            .with_display_name(name.map(str::to_owned))
            .unwrap()
            .with_pq_keys(Some(
                AccountPqKeys::new(vec![[1; 40]])
                    .unwrap()
                    .with_binding_signature([2; 64]),
            ));
        let body = Message::AccountExport(account).encode_sensitive().unwrap();
        roundtrip(MessageKind::Account, &body, false);
        let mut wire = body;
        let end = wire.len() - 67;
        wire.truncate(end);
        assert!(decode_pending(MessageKind::Account, &wire, false).is_err());
    }
}

#[test]
fn scoped_proof_keys_and_pending_pq_are_preserved() {
    let request = SigningRoundRequest::decode(SOURCE).unwrap();
    let kind = MessageKind::RoundResponse;
    for pq in [false, true] {
        let pool = if pq {
            PoolId::QuantumSafe
        } else {
            PoolId::Sapling
        };
        let keys = if pq {
            Vec::new()
        } else {
            [
                SaplingProofKeyScope::External,
                SaplingProofKeyScope::Internal,
            ]
            .into_iter()
            .map(|scope| ScopedSaplingProofKey::from_bytes(scope, &[0x37; 64]).unwrap())
            .collect()
        };
        let signatures = (0..16)
            .map(|i| ActionSignature {
                pool,
                action_index: i,
                signature: vec![0x42; pool.signature_bytes()].into_boxed_slice(),
            })
            .collect();
        let response = SigningRoundResponse::new_for_pending(
            &request,
            ReviewHash::new([0x11; 32]),
            vec![SigningRoundResponseItem::new(signatures)],
            keys,
            pq,
        )
        .unwrap();
        let body = response.encode_sensitive().unwrap();
        let length = roundtrip(kind, &body, pq);
        assert!(length < response.limit().bytes);
        assert!(SigningRoundResponse::decode_for_pending(&body, !pq).is_err());
    }
}

#[test]
fn malformed_wire_has_no_alternative_parse() {
    let kind = MessageKind::RoundRequest;
    let bytes = SOURCE;
    assert_eq!(bytes[0], 0x12);
    for len in 0..bytes.len() {
        let result = SigningRoundRequest::decode(&bytes[..len]);
        assert!(result.is_err());
    }
    for bad in [
        &[0x92, 0][..],                        // redundant varint byte
        &[0x92, 0x80, 0x80, 0x80, 0x10],       // overflow
        &[0x12, 0xff, 0xff, 0xff, 0xff, 0x0f], // oversized length
        &[0x12, 0x00, 0x12],                   // repeated singular
        &[0x10],                               // wrong wire type
        &[0x08, 0x01, 0x12],                   // unknown field
    ] {
        let bad = Zeroizing::new([bad, &bytes[1..]].concat());
        assert!(decode_pending(kind, &bad, false).is_err());
    }
    assert!(decode_pending(MessageKind::Unknown, bytes, false).is_err());
    assert!(Reader(&[8, 0]).number(1).is_err());
    assert!(Reader(&[8, 0x80, 0]).number(1).is_err());
    assert!(Reader(&[10, 0, 10, 0]).repeated(1, 1).is_err());
}

#[test]
fn unequal_packed_fields_are_not_truncated() {
    let kind = MessageKind::RoundResponse;
    let original = include_bytes!(
        "../../../../fixtures/hash-domains-v1/native-immediate-producer/main-immediate-17/response.pb"
    );
    let sample = SigningRoundResponse::decode(original).unwrap();
    for extra in [1, 2] {
        let malformed = encode(original.len() + 32, |w| {
            w.bytes(2, sample.operation_id().as_bytes())?;
            w.number(3, sample.network() as u32)?;
            w.bytes(4, sample.account_commitment().as_bytes())?;
            w.bytes(7, sample.round_digest().as_bytes())?;
            w.bytes(8, sample.aggregate_review_hash().as_bytes())?;
            w.nested(10, |w| {
                w.bytes(1, if extra == 1 { &[3, 3] } else { &[3] })?;
                w.bytes(2, if extra == 2 { &[0, 1] } else { &[0] })?;
                w.bytes(3, &[4; 64])
            })
        })
        .unwrap();
        assert!(decode_pending(kind, &malformed, false).is_err());
    }
}

#[test]
fn required_integer_codec_handles_explicit_defaults_and_u64_limits() {
    let data = encode(32, |w| {
        w.uint(1, 0)?;
        w.uint(2, u64::MAX)
    })
    .unwrap();
    let mut reader = Reader::new(&data);
    assert_eq!(reader.uint(1), Ok(0));
    assert_eq!(reader.uint(2), Ok(u64::MAX));
    reader.finish().unwrap();
    assert!(Reader::new(&[8, 128, 0]).uint(1).is_err());
    assert!(
        Reader::new(&[8, 255, 255, 255, 255, 255, 255, 255, 255, 255, 2])
            .uint(1)
            .is_err()
    );
}
