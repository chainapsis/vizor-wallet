use crate::*;
use signing_round::{
    SigningRoundRequestReassembler as Receiver, SigningRoundRequestReceiveStatus as Status,
    SigningRoundResponseReassembler,
};

const REQUEST: &[u8] = include_bytes!(
    "../../../../fixtures/hash-domains-v1/native-producer-roundtrip/mainnet-ordinary/request.pb"
);
fn encoder() -> QrFrameEncoder {
    QrFrameEncoder::from_encoded_message(MessageKind::RoundRequest, REQUEST, 420).unwrap()
}

#[test]
fn single_part_piece_data_boundaries() {
    for n in [
        MAX_FRAGMENT_DATA_BYTES - 1,
        MAX_FRAGMENT_DATA_BYTES,
        MAX_FRAGMENT_DATA_BYTES + 1,
    ] {
        let result = QrFrameEncoder::from_encoded_message(MessageKind::RoundRequest, REQUEST, n);
        assert_eq!(result.is_ok(), n <= MAX_FRAGMENT_DATA_BYTES);
    }
    for piece in [0, 1] {
        assert!(
            QrFrameEncoder::from_encoded_message(MessageKind::RoundRequest, REQUEST, piece)
                .is_err()
        );
    }
}

#[test]
fn every_public_reassembler_rejects_oversize_single_part_data() {
    for kind in [
        MessageKind::Account,
        MessageKind::RoundRequest,
        MessageKind::RoundResponse,
    ] {
        let mut frame = vec![
            8, 1, 16, kind as u8, 24, 0x81, 12, 37, 0, 0, 0, 0, 40, 1, 48, 0, 58, 0x81, 12,
        ];
        frame.resize(frame.len() + MAX_FRAGMENT_DATA_BYTES + 1, 0);
        let crc = Crc::<u32>::new(&CRC_32_ISO_HDLC).checksum(&frame);
        frame.push(69);
        frame.extend_from_slice(&crc.to_le_bytes());
        let now = Duration::ZERO;
        assert!(QrReassembler::new().receive(&frame, now).is_err());
        assert!(Receiver::new().receive(&frame, now).is_err());
        assert!(
            SigningRoundResponseReassembler::new()
                .receive(&frame, now)
                .is_err()
        );
    }
}

#[test]
fn binary_octets_are_not_text_normalized() {
    let wire = encoder().next_frame().unwrap();
    assert!(wire.starts_with(&[8, 1, 16, 4]));
    assert!(wire.contains(&0) && std::str::from_utf8(&wire).is_err());
    assert!(Receiver::new().receive(&wire, Duration::ZERO).is_ok());
    for bad in [
        b"ur:vv-round-request/abcd".as_slice(),
        b"VQ:08011004",
        b"vq:08011004",
        b"",
        &[8, 1, 16],
        &[8, 2, 16, 4],
    ] {
        assert!(Receiver::new().receive(bad, Duration::ZERO).is_err());
    }
}

#[test]
fn density_changes_keep_progress_and_replace_lost_sources_with_repairs() {
    let now = Duration::ZERO;
    let mut rx = Receiver::new();
    let mut high = encoder();
    let k = high.fragment_count() * 2;
    assert_eq!(high.packing(), 2);
    let first = high.next_frame().unwrap();
    assert!(
        matches!(rx.receive(&first,now),Ok(Status::Pending{unique_fragments:2,expected_fragments}) if expected_fragments as usize==k)
    );
    let low = high.with_packing(1).unwrap();
    assert!(matches!(
        rx.receive(&low.frame_with_sequence(2).unwrap(), now),
        Ok(Status::Duplicate {
            unique_fragments: 2,
            ..
        })
    ));
    for i in (k + 1..=2 * k - 2).rev() {
        let frame = low.frame_with_sequence(i as u32).unwrap();
        let status = rx.receive(&frame, now).unwrap();
        if i == k + 1 {
            let Status::Complete(decoded) = status else {
                panic!("missing repair")
            };
            assert!(decoded.encode_sensitive().unwrap().as_slice() == REQUEST);
        } else {
            assert!(matches!(status, Status::Pending { .. }));
        }
    }
}

fn alter(frame: &[u8], repair_crc: bool) -> Vec<u8> {
    let mut bytes = frame.to_vec();
    let end = bytes.len() - 5;
    bytes[end - 1] ^= 1;
    if repair_crc {
        let crc = Crc::<u32>::new(&CRC_32_ISO_HDLC).checksum(&bytes[..end]);
        bytes[end + 1..].copy_from_slice(&crc.to_le_bytes());
    }
    bytes
}

#[test]
fn reject_corruption_conflicts_and_surplus_shards_then_reset() {
    let high = encoder();
    let low = encoder().with_packing(1).unwrap();
    let now = Duration::ZERO;
    let mut rx = Receiver::new();
    let first = high.frame_with_sequence(1).unwrap();
    assert!(rx.receive(&alter(&first, false), now).is_err());
    rx.receive(&first, now).unwrap();
    assert!(matches!(
        rx.receive(&alter(&first, true), now),
        Err(Error::MixedSession)
    ));
    let k = low.fragment_count() as u32;
    // Leave two sources out but include one repair. The first source in
    // the final pair reaches K. Its companion must still be checked.
    for seq in 3..=k + 1 {
        rx.receive(&low.frame_with_sequence(seq).unwrap(), now)
            .unwrap();
    }
    assert!(matches!(
        rx.receive(&alter(&first, true), now),
        Err(Error::MixedSession)
    ));
    rx.receive(&alter(&first, true), now).unwrap();
    let n = high.fragment_count() as u32;
    for seq in 2..n {
        rx.receive(&high.frame_with_sequence(seq).unwrap(), now)
            .unwrap();
    }
    assert!(
        rx.receive(&high.frame_with_sequence(n).unwrap(), now)
            .is_err()
    );
    rx.receive(&first, now).unwrap();
    assert!(matches!(
        rx.receive(&first, SESSION_TIMEOUT),
        Err(Error::SessionTimedOut)
    ));
}

fn put_varint(out: &mut Vec<u8>, key: u8, mut n: usize) {
    out.push(key);
    while n >= 128 {
        out.push(n as u8 | 128);
        n >>= 7;
    }
    out.push(n as u8);
}

fn craft_frame(
    kind: MessageKind,
    len: usize,
    checksum: u32,
    k: usize,
    first: usize,
    payload: &[u8],
) -> Vec<u8> {
    let mut out = vec![8, 1, 16, kind as u8];
    put_varint(&mut out, 24, len);
    out.push(37);
    out.extend_from_slice(&checksum.to_le_bytes());
    put_varint(&mut out, 40, k);
    put_varint(&mut out, 48, first);
    put_varint(&mut out, 58, payload.len());
    out.extend_from_slice(payload);
    let crc = Crc::<u32>::new(&CRC_32_ISO_HDLC).checksum(&out);
    out.push(69);
    out.extend_from_slice(&crc.to_le_bytes());
    out
}

fn alter_shard(
    frame: &[u8],
    shard_size: usize,
    shard_offset: usize,
    shard_count: usize,
) -> Vec<u8> {
    let mut bytes = frame.to_vec();
    let payload_end = bytes.len() - 5;
    let payload_start = payload_end - shard_size * shard_count;
    bytes[payload_start + shard_offset * shard_size] ^= 1;
    let crc = Crc::<u32>::new(&CRC_32_ISO_HDLC).checksum(&bytes[..payload_end]);
    bytes[payload_end + 1..].copy_from_slice(&crc.to_le_bytes());
    bytes
}

#[test]
fn account_packing_four_rejects_surplus_source_and_repair_conflicts() {
    let account = AccountExport::new(
        NetworkId::Mainnet,
        0,
        SeedFingerprint([0x51; 32]),
        format!("uview1{}", "a".repeat(520)),
    )
    .unwrap()
    .with_display_name(Some("Packing four boundary".to_owned()))
    .unwrap();
    let message = Message::AccountExport(account);
    let body = message.encode().unwrap();
    let high = QrFrameEncoder::for_account_multipart(&message, body.len().div_ceil(2)).unwrap();
    assert_eq!(high.packing(), 4);
    assert_eq!(high.fragment_count(), 2);
    let low = QrFrameEncoder::for_account_multipart(&message, body.len().div_ceil(2))
        .unwrap()
        .with_packing(1)
        .unwrap();
    assert_eq!(low.packing(), 1);
    assert_eq!(low.fragment_count(), 8);

    let shard_size = body.len().div_ceil(16) * 2;
    let first_packed = high.frame_with_sequence(1).unwrap();
    let repair_packed = high.frame_with_sequence(3).unwrap();
    let now = Duration::ZERO;

    // 1. Supply 7 rows (sources 4..8 and repairs 8..11) so shard 0 of the
    //    first packing-4 frame reaches k=8 while shards 1, 2, 3 are surplus.
    for surplus in 1..4 {
        let mut rx = QrReassembler::new();
        for seq in 5..=11 {
            assert!(matches!(
                rx.receive(&low.frame_with_sequence(seq).unwrap(), now),
                Ok(ReceiveStatus::Incomplete { .. })
            ));
        }
        let corrupted = alter_shard(&first_packed, shard_size, surplus, 4);
        assert!(
            matches!(rx.receive(&corrupted, now), Err(Error::MixedSession)),
            "surplus source shard {surplus} conflict was not rejected"
        );
    }

    // 2. Supply 7 source rows (1..8) so shard 8 of the packing-4 repair frame
    //    reaches k=8 while repair shards 9, 10, 11 are surplus parity checks.
    for surplus in 1..4 {
        let mut rx = QrReassembler::new();
        for seq in 2..=8 {
            assert!(matches!(
                rx.receive(&low.frame_with_sequence(seq).unwrap(), now),
                Ok(ReceiveStatus::Incomplete { .. })
            ));
        }
        let corrupted = alter_shard(&repair_packed, shard_size, surplus, 4);
        assert!(
            matches!(rx.receive(&corrupted, now), Err(Error::MixedSession)),
            "surplus repair shard {surplus} conflict was not rejected"
        );
        // Reassembler resets after MixedSession and still decodes clean frames.
        assert!(matches!(
            rx.receive(&first_packed, now),
            Ok(ReceiveStatus::Incomplete {
                unique_fragments: 4,
                expected_fragments: 8
            })
        ));
        let ReceiveStatus::Complete(decoded) = rx.receive(&repair_packed, now).unwrap() else {
            panic!("clean packing-4 repair frame did not complete")
        };
        assert_eq!(decoded.encode().unwrap(), body);
    }
}

#[test]
fn parse_rejects_non_account_packing_four_reserved_packings_and_misaligned_headers() {
    let now = Duration::ZERO;
    let len = 320usize;
    let k = 8usize;
    let size = len.div_ceil(2 * k) * 2; // 20 bytes per shard

    // Packing 4 is reserved exclusively for Account frames.
    let non_account_req = craft_frame(MessageKind::RoundRequest, len, 0, k, 0, &vec![0; size * 4]);
    assert!(matches!(
        Receiver::new().receive(&non_account_req, now),
        Err(Error::InvalidQrFrame)
    ));
    let non_account_resp =
        craft_frame(MessageKind::RoundResponse, len, 0, k, 0, &vec![0; size * 4]);
    assert!(matches!(
        SigningRoundResponseReassembler::new().receive(&non_account_resp, now),
        Err(Error::InvalidQrFrame)
    ));

    // Malformed Account packing/divisibility/range combinations must fail closed.
    for (bad_k, bad_first, payload_bytes, label) in [
        (8usize, 0usize, size * 3, "reserved packing 3"),
        (8, 0, size * 8, "reserved packing 8"),
        (6, 0, size * 4, "k not divisible by packing 4"),
        (8, 2, size * 4, "first not divisible by packing 4"),
        (
            8,
            4,
            size * 4 + 2,
            "payload bytes not a multiple of shard size",
        ),
        (8, 16, size * 4, "first at or beyond 2*k"),
        (1, 1, len, "k=1 with nonzero first"),
    ] {
        let bad_size = len.div_ceil(2 * bad_k) * 2;
        let actual_bytes = if label == "k=1 with nonzero first" {
            bad_size
        } else {
            payload_bytes
        };
        let frame = craft_frame(
            MessageKind::Account,
            len,
            0,
            bad_k,
            bad_first,
            &vec![0; actual_bytes],
        );
        assert!(
            matches!(
                QrReassembler::new().receive(&frame, now),
                Err(Error::InvalidQrFrame)
            ),
            "accepted malformed Account frame: {label}"
        );
    }
}

#[test]
fn table_free_crc_matches_iso_hdlc_at_word_boundaries() {
    let bytes: Vec<u8> = (0..=255).chain((0..=255).rev()).collect();
    let crc = Crc::<u32>::new(&CRC_32_ISO_HDLC);
    for end in 0..=bytes.len() {
        assert_eq!(super::crc32(&bytes[..end]), crc.checksum(&bytes[..end]));
    }
    let long: Vec<_> = (0..=MAX_SIGNING_ENVELOPE_BYTES)
        .map(|i| ((i * 139 + 101) ^ (i >> 5)) as u8)
        .collect();
    for end in (0..=4099)
        .step_by(7)
        .chain([2047, 2048, 2049, 8193, 131072])
    {
        assert_eq!(super::crc32(&long[..end]), crc.checksum(&long[..end]));
    }
}

#[test]
fn direct_ingest_can_restart_after_each_post_restore_failure() {
    // Call ingest directly. The public receive wrapper also resets on failure
    // and would mask a slot map left pointing into the consumed buffer.
    let family = MessageKind::RoundRequest;
    let body = [0u8; 4]; // Invalid protobuf tag 0, three bytes plus padding.
    let checksum = super::crc32(&body[..3]);
    let mut bad_repair = Zeroizing::new([0u8; 4]);
    erasure::parity(&body, 2, &mut bad_repair[..2]);
    erasure::parity(&body, 3, &mut bad_repair[2..]);
    bad_repair[3] ^= 1;

    for (crc, first, final_payload, expected) in [
        (checksum, 2, bad_repair.as_slice(), Error::MixedSession),
        (checksum, 1, &[0, 1][..], Error::InvalidQrFrame),
        (checksum ^ 1, 1, &[0, 0][..], Error::MixedSession),
        (checksum, 1, &[0, 0][..], Error::InvalidProtobuf),
    ] {
        let mut rx = BoundedQrReassembler::new(ReassemblyLifetime::Untimed, family.codec_limits());
        let start = craft_frame(family, 3, crc, 2, 0, &body[..2]);
        let finish = craft_frame(family, 3, crc, 2, first, final_payload);
        let decode = |bytes| protobuf::decode_frame(family, bytes);
        for _ in 0..2 {
            assert!(matches!(
                rx.ingest(family, &start, decode),
                Ok(BoundedReceiveStatus::Incomplete {
                    unique_fragments: 1,
                    ..
                })
            ));
            assert_eq!(
                rx.ingest(family, &finish, decode).err(),
                Some(expected.clone())
            );
            assert!(rx.metadata.is_none());
            assert_eq!((rx.rows.len(), rx.unique), (0, 0));
        }
        let clean = craft_frame(
            family,
            REQUEST.len(),
            super::crc32(REQUEST),
            3,
            0,
            &REQUEST[..REQUEST.len().div_ceil(6) * 2],
        );
        assert!(matches!(
            rx.ingest(family, &clean, decode),
            Ok(BoundedReceiveStatus::Incomplete {
                unique_fragments: 1,
                ..
            })
        ));
    }
}
