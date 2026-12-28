//! Public synthetic codec vectors for shared mobile and Wallet validation.
//! PCZT filler is structural test data, not an admissible transaction or signature.
#[path = "../../test-support/domain_vector.rs"]
mod domain_vector;
use crate::signing_round::{
    SigningRoundRequest, SigningRoundRequestChild, SigningRoundRequestReassembler,
    SigningRoundRequestReceiveStatus,
};
use crate::*;
use std::fmt::Write as _;

const FIXTURE: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../fixtures/hash-domains-v1/qr-independent-request-boundaries.tsv"
);

struct Vector {
    id: String,
    kind: String,
    size: usize,
    expected_decode: String,
    data: String,
}

fn vectors(kind: &str) -> Vec<Vector> {
    std::fs::read_to_string(FIXTURE)
        .unwrap()
        .lines()
        .filter(|line| !line.starts_with('#'))
        .map(|line| {
            let fields: Vec<_> = line.split('\t').collect();
            assert_eq!(fields.len(), 5);
            Vector {
                id: fields[0].into(),
                kind: fields[1].into(),
                size: fields[2].parse().unwrap(),
                expected_decode: fields[3].into(),
                data: fields[4].into(),
            }
        })
        .filter(|row| row.kind == kind)
        .collect()
}

fn unhex(value: &str) -> Vec<u8> {
    assert_eq!(value.len() % 2, 0);
    (0..value.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&value[i..i + 2], 16).unwrap())
        .collect()
}

fn hex(value: &[u8]) -> String {
    value.iter().map(|byte| format!("{byte:02x}")).collect()
}

fn request_bytes(sizes: &[usize]) -> Vec<u8> {
    let account = AccountCommitment::new([0x22; 32]);
    let children: Vec<_> = sizes
        .iter()
        .enumerate()
        .map(|(index, size)| {
            SigningRoundRequestChild::new(
                index as u32,
                SigningRequest::new(
                    RequestId::new({
                        let mut id = [0; 32];
                        id[..4].copy_from_slice(&(index as u32 + 1).to_be_bytes());
                        id
                    }),
                    NetworkId::Testnet,
                    account,
                    vec![(index % 255 + 1) as u8; *size],
                )
                .unwrap(),
            )
        })
        .collect();
    // Raw synthetic encoder deliberately reaches refused count/sum cases.
    protobuf::encode(MAX_SIGNING_ENVELOPE_BYTES, |w| {
        w.bytes(2, &[0x31; 32])?;
        w.number(3, 2)?;
        w.bytes(4, account.as_bytes())?;
        for child in &children {
            w.nested(9, |w| {
                w.number(1, child.ordinal())?;
                w.bytes(2, child.request().request_id.as_bytes())?;
                w.bytes(3, child.request().pczt())?;
                w.bytes(4, child.request().request_digest.as_bytes())
            })?;
        }
        Ok(())
    })
    .unwrap()
    .to_vec()
}

fn generated_fixture() -> String {
    let mut output = String::from(
        "# Public synthetic SDK boundary inputs for Protobuf QR tests.\n\
         # Columns: id, kind, size, expected decode, canonical SDK input (hex).\n",
    );
    let mut row = |id: &str, kind: &str, size: usize, expected: &str, data: String| {
        writeln!(output, "{id}\t{kind}\t{size}\t{expected}\t{data}").unwrap();
    };
    for size in [130_843, 130_844] {
        row(
            &format!("combined-pczt-{size}"),
            "combined_pczt",
            size,
            if size == 130_843 {
                "complete"
            } else {
                "resource_limit"
            },
            hex(&request_bytes(&[65_535, size - 65_535])),
        );
    }
    for count in [signing_limits::MEMBERS, signing_limits::MEMBERS + 1] {
        row(
            &format!("children-{count}"),
            "children",
            count,
            if count == signing_limits::MEMBERS {
                "complete"
            } else {
                "resource_limit"
            },
            hex(&request_bytes(&vec![1; count])),
        );
    }
    output
}

#[test]
fn shared_fixture_matches_current_codec() {
    let expected = generated_fixture();
    domain_vector::assert_vector("qr-independent-request-boundaries.tsv", expected.as_bytes());
}

#[test]
fn combined_pczt_and_child_count_boundaries() {
    for kind in ["combined_pczt", "children"] {
        let rows = vectors(kind);
        assert_eq!(rows.len(), 2);
        for row in rows {
            let bytes = unhex(&row.data);
            // The independent PCZT and count limits apply even inside the byte envelope.
            assert!(bytes.len() <= MAX_SIGNING_ENVELOPE_BYTES);
            let result = SigningRoundRequest::decode(&bytes);
            if row.expected_decode == "complete" {
                let request = result.unwrap();
                assert!(
                    request
                        .children()
                        .iter()
                        .all(|child| child.request().pczt().len() < MAX_PCZT_BYTES)
                );
                if kind == "combined_pczt" {
                    assert_eq!(
                        request
                            .children()
                            .iter()
                            .map(|child| child.request().pczt().len())
                            .sum::<usize>(),
                        row.size
                    );
                } else {
                    assert_eq!(request.children().len(), row.size);
                }
            } else {
                assert_eq!(result, Err(Error::ResourceLimit), "{}", row.id);
            }
            let encoder =
                QrFrameEncoder::from_encoded_message(MessageKind::RoundRequest, &bytes, 600);
            if row.expected_decode == "complete" {
                let mut encoder = encoder.unwrap();
                let count = encoder.fragment_count();
                let mut receiver = SigningRoundRequestReassembler::new_untimed();
                for n in 1..=count {
                    let frame = encoder.next_frame().unwrap();
                    match receiver.receive(&frame, Duration::ZERO).unwrap() {
                        SigningRoundRequestReceiveStatus::Complete(request) => {
                            assert_eq!(n, count);
                            assert!(request.encode().unwrap() == bytes);
                        }
                        _ => assert!(n < count),
                    }
                }
            } else {
                assert!(encoder.is_err());
            }
        }
    }
}

#[test]
fn single_fragment_payload_at_and_over_limit() {
    for size in [1536, 1537] {
        let body = (1300..1500)
            .map(|len| request_bytes(&[len]))
            .find(|body| body.len() == size)
            .unwrap();
        let mut encoder = QrFrameEncoder::from_encoded_message(
            MessageKind::RoundRequest,
            &body,
            MAX_FRAGMENT_DATA_BYTES,
        )
        .unwrap();
        let count = encoder.fragment_count();
        assert_eq!(count, size.div_ceil(MAX_FRAGMENT_DATA_BYTES));
        let mut receiver = SigningRoundRequestReassembler::new_untimed();
        for n in 1..=count {
            let frame = encoder.next_frame().unwrap();
            let state = receiver.receive(&frame, Duration::ZERO).unwrap();
            assert_eq!(
                matches!(state, SigningRoundRequestReceiveStatus::Complete(_)),
                n == count
            );
        }
    }
}
