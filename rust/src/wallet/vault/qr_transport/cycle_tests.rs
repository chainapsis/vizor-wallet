use super::*;
use std::{collections::BTreeSet, time::Duration};
use vizor_vault_protocol::signing_round::{
    SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
};

#[test]
fn fixed_cycles_regenerate_primary_then_parity_and_repeat_without_new_unique_parts() {
    let request = tests::request(8192);
    for profile in [
        VaultRequestQrProfile::Mobile,
        VaultRequestQrProfile::Desktop,
    ] {
        let mut encoder = profile.round_encoder(&request).unwrap();
        let n = encoder.fragment_count();
        let expected_len =
            n + n.min(vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS - n);
        let frames = profile.round_cycle(&request).unwrap();
        assert_eq!(frames.len(), expected_len);
        assert!(frames == profile.round_cycle(&request).unwrap());
        for frame in &frames {
            assert!(frame == &encoder.next_frame().unwrap());
            assert!(frame.starts_with(&[8, 1, 16, 4]));
        }
        let once = frames.iter().map(|f| f.as_slice()).collect::<BTreeSet<_>>();
        let repeated = frames
            .iter()
            .cycle()
            .take(frames.len() * 4)
            .map(|f| f.as_slice())
            .collect::<BTreeSet<_>>();
        assert!(once == repeated);
        assert!(once.len() <= vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS);
        assert!(
            frames
                .iter()
                .map(|f| vizor_vault_protocol::frame_cost(f.len()))
                .sum::<usize>()
                <= vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_QR_COST
        );
    }
}

#[test]
fn selected_missing_primary_is_recovered_from_the_frozen_tail() {
    let request = tests::request(8192);
    for profile in [
        VaultRequestQrProfile::Mobile,
        VaultRequestQrProfile::Desktop,
    ] {
        let n = profile.round_encoder(&request).unwrap().fragment_count();
        assert!(n > 1);
        let frames = profile.round_cycle(&request).unwrap();
        let mut repaired = 0;
        for missing in 0..n {
            let mut receiver = SigningRoundRequestReassembler::new_untimed();
            for (i, frame) in frames.iter().enumerate() {
                if i == missing {
                    continue;
                }
                if let SigningRoundRequestReceiveStatus::Complete(value) = receiver
                    .receive(frame, Duration::from_millis(i as u64))
                    .unwrap()
                {
                    assert!(i >= n, "completion must use the parity tail");
                    assert_eq!(*value, request);
                    repaired += 1;
                    break;
                }
            }
        }
        assert_eq!(repaired, n);
    }
}

#[test]
fn incomplete_duplicate_subset_stays_bounded_and_attempt_exhaustion_resets() {
    let request = tests::request(8192);
    let frames = VaultRequestQrProfile::Mobile.round_cycle(&request).unwrap();
    let first = &frames[0];
    let packing = VaultRequestQrProfile::Mobile
        .round_encoder(&request)
        .unwrap()
        .packing();
    assert!(
        vizor_vault_protocol::frame_cost(first.len())
            * vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS
            <= vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_QR_COST
    );
    let mut receiver = SigningRoundRequestReassembler::new_untimed();
    for i in 0..vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS {
        let status = receiver
            .receive(first, Duration::from_millis(i as u64))
            .unwrap();
        match status {
            SigningRoundRequestReceiveStatus::Pending {
                unique_fragments, ..
            }
            | SigningRoundRequestReceiveStatus::Duplicate {
                unique_fragments, ..
            } => assert_eq!(unique_fragments, packing),
            SigningRoundRequestReceiveStatus::Complete(_) => {
                panic!("one source frame is not the whole request")
            }
        }
    }
    assert!(matches!(
        receiver.receive(
            first,
            Duration::from_millis(
                vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS as u64 + 1
            )
        ),
        Err(Error::IngestAttemptLimit)
    ));
    assert!(matches!(
        receiver
            .receive(
                first,
                Duration::from_millis(
                    vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS as u64 + 2
                )
            )
            .unwrap(),
        SigningRoundRequestReceiveStatus::Pending {
            unique_fragments,
            ..
        } if unique_fragments==packing
    ));
}

#[test]
fn duplicate_frame_budget_is_accounted_before_deduplication() {
    // A larger test codec fragment exhausts cost before attempts. Production
    // profiles remain 420/882 bytes; this tests the synchronized receiver.
    let request = super::tests::request(4000);
    let frames = freeze_cycle(
        QrFrameEncoder::for_signing_round_request(
            &request,
            vizor_vault_protocol::MAX_FRAGMENT_DATA_BYTES,
        )
        .unwrap(),
        CycleLimits::SIGNING_ROUND,
    )
    .unwrap();
    let first = &frames[0];
    let allowed = vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_QR_COST
        / vizor_vault_protocol::frame_cost(first.len());
    assert!(allowed < vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS);
    let mut receiver = SigningRoundRequestReassembler::new_untimed();
    for i in 0..allowed {
        receiver
            .receive(first, Duration::from_millis(i as u64))
            .unwrap();
    }
    assert!(matches!(
        receiver.receive(first, Duration::from_millis(allowed as u64 + 1)),
        Err(Error::CumulativeByteLimit)
    ));
}

/// QR byte-mode capacities for versions 24 and 17 at correction M.
/// https://www.qrcode.com/en/about/version.html
#[test]
fn frames_fit_the_densest_code_each_screen_shows() {
    for (profile, bytes) in [
        (VaultRequestQrProfile::Desktop, 911),
        (VaultRequestQrProfile::Mobile, 504),
    ] {
        for size in [1, 1000, 8192, tests::capacity(profile)] {
            let frames = profile.round_cycle(&tests::request(size)).unwrap();
            let longest = frames.iter().map(|frame| frame.len()).max().unwrap();
            assert!(longest <= bytes, "{profile:?} {size}: {longest}");
        }
    }
}

#[test]
fn single_round_freezes_one_frame_and_matches_the_current_codec() {
    let request = tests::request(1);
    let frames = VaultRequestQrProfile::Desktop
        .round_cycle(&request)
        .unwrap();
    let mut encoder = VaultRequestQrProfile::Desktop
        .round_encoder(&request)
        .unwrap();
    assert_eq!(encoder.fragment_count(), 1);
    assert_eq!(frames.len(), 1);
    assert!(frames[0] == encoder.next_frame().unwrap());
    assert!(
        frames
            == VaultRequestQrProfile::Desktop
                .round_cycle(&request)
                .unwrap()
    );
}

#[test]
fn cycle_budget_boundaries_are_checked_before_or_during_fixed_allocation() {
    let limits = CycleLimits {
        source: 2,
        unique: 4,
        sequence: 4,
        attempts: 4,
        frame_bytes: 2,
        cost_limit: 28,
    };
    assert_eq!(
        freeze_parts(2, || Ok(Zeroizing::new(vec![0; 2])), limits)
            .unwrap()
            .len(),
        4
    );
    for (count, bound) in [
        (0, limits),
        (3, limits),
        (
            2,
            CycleLimits {
                unique: 1,
                ..limits
            },
        ),
        (
            2,
            CycleLimits {
                sequence: 3,
                ..limits
            },
        ),
        (
            2,
            CycleLimits {
                attempts: 3,
                ..limits
            },
        ),
    ] {
        let mut calls = 0;
        let error = freeze_parts(
            count,
            || {
                calls += 1;
                Ok(Zeroizing::new(vec![0; 1]))
            },
            bound,
        )
        .unwrap_err();
        assert!(is_capacity_error(&error));
        assert_eq!(calls, 0);
    }
    assert!(matches!(
        freeze_parts(2, || Ok(Zeroizing::new(vec![0; 4])), limits),
        Err(Error::QrFrameTooLarge(4))
    ));
    assert!(matches!(
        freeze_parts(
            2,
            || Ok(Zeroizing::new(vec![0; 2])),
            CycleLimits {
                cost_limit: 27,
                ..limits
            }
        ),
        Err(Error::CumulativeByteLimit)
    ));
    assert_eq!(
        freeze_parts(
            1,
            || Ok(Zeroizing::new(vec![0; 1])),
            CycleLimits {
                unique: 1,
                sequence: 1,
                attempts: 1,
                ..limits
            }
        )
        .unwrap()
        .len(),
        1
    );
    assert!(!is_capacity_error(&Error::InvalidQrFrame));
}

#[test]
fn request_sender_rejects_other_families() {
    let request = tests::request(8192).encode().unwrap();
    for kind in vizor_vault_protocol::MessageKind::ALL {
        if kind != vizor_vault_protocol::MessageKind::RoundRequest {
            assert!(matches!(
                VaultRequestQrProfile::Mobile.encoded_request(kind, &request),
                Err(Error::UnsupportedRequest)
            ));
        }
    }
}

#[test]
fn signing_request_rejects_unknown_fields() {
    let mut request = tests::request(8192).encode().unwrap();
    request.extend_from_slice(&[0xaa, 0x01, 0x00]); // Unknown field 21.
    assert!(SigningRoundRequest::decode(&request).is_err());
}
