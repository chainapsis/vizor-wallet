//! Closed-codec QR transport. Completion here is structural, never authorization.

use std::{sync::Mutex, time::Instant};

use vizor_vault_protocol::{
    signing_round::{SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus},
    MessageKind,
};
use zeroize::Zeroizing;

use crate::wallet::vault::qr_transport::VaultRequestQrProfile;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VaultRoundTransportError {
    InvalidRequest,
    RequestTooLarge,
    InvalidResponse,
    UnsupportedRequest,
    Closed,
}

/// Received bytes still require the selected native owner's full acceptance.
pub struct VaultRoundResponseProgress {
    pub unique_fragments: u32,
    pub expected_fragments: u32,
    pub response: Option<Vec<u8>>,
    /// A proof-key response is retained by this native transport, never returned as bytes.
    pub native_receipt: bool,
}

/// Original frames come first, followed by repair frames for autoplay.
pub struct VaultRequestPlayback {
    pub frame_count: u32,
    pub cycle_length: u32,
    pub low_density_frame_count: u32,
    pub low_density_cycle_length: u32,
}

struct Transport {
    low_density: Option<(vizor_vault_protocol::QrFrameEncoder, usize)>,
    encoder: vizor_vault_protocol::QrFrameEncoder,
    cycle_len: usize,
    cursor: usize,
    decoder: SigningRoundResponseReassembler,
    epoch: Instant,
    received: bool,
    sapling_response: Option<Zeroizing<Vec<u8>>>,
}

/// One isolated transport per exported canonical round. No global QR decoder.
#[flutter_rust_bridge::frb(opaque)]
pub struct VaultRoundTransport {
    inner: Mutex<Option<Transport>>,
}

pub fn vault_round_transport(
    request: Vec<u8>,
    qr_profile: VaultRequestQrProfile,
) -> Result<VaultRoundTransport, VaultRoundTransportError> {
    round_transport(&Zeroizing::new(request), qr_profile)
}

/// Borrows the request, so a caller keeps it in its own zeroizing buffer.
pub(crate) fn round_transport(
    request: &[u8],
    qr_profile: VaultRequestQrProfile,
) -> Result<VaultRoundTransport, VaultRoundTransportError> {
    pending_round_transport(request, qr_profile, false)
}

pub(crate) fn pending_round_transport(
    request: &[u8],
    qr_profile: VaultRequestQrProfile,
    has_bonsai: bool,
) -> Result<VaultRoundTransport, VaultRoundTransportError> {
    let encoder = qr_profile
        .encoded_request(MessageKind::RoundRequest, request)
        .map_err(request_error)?;
    let cycle_len = crate::wallet::vault::qr_transport::request_cycle_length(&encoder)
        .map_err(request_error)?;
    // Reuse the exact same partition and checksum in both directions.
    // Only the number of shards in a QR changes. Never cache rendered frames.
    let low_density = if encoder.packing() > 1 {
        let low = qr_profile
            .encoded_request(MessageKind::RoundRequest, request)
            .and_then(|encoder| encoder.with_packing(1))
            .map_err(request_error)?;
        crate::wallet::vault::qr_transport::request_cycle_length(&low)
            .ok()
            .map(|len| (low, len))
    } else {
        None
    };
    // HWKS authorizations use the PQ budget and their own typed response.
    // Select the decoder from the local request before admitting any frames.
    let pending = vizor_vault_protocol::signing_round::SigningRoundRequest::decode(request)
        .map_err(request_error)?;
    let decoder = SigningRoundResponseReassembler::for_request_untimed(&pending, has_bonsai);
    Ok(VaultRoundTransport {
        inner: Mutex::new(Some(Transport {
            low_density,
            encoder,
            cycle_len,
            cursor: 0,
            decoder,
            epoch: Instant::now(),
            received: false,
            sapling_response: None,
        })),
    })
}

fn request_error(error: vizor_vault_protocol::Error) -> VaultRoundTransportError {
    if matches!(error, vizor_vault_protocol::Error::UnsupportedRequest) {
        VaultRoundTransportError::UnsupportedRequest
    } else if crate::wallet::vault::qr_transport::is_capacity_error(&error) {
        VaultRoundTransportError::RequestTooLarge
    } else {
        VaultRoundTransportError::InvalidRequest
    }
}

impl VaultRoundTransport {
    pub fn next_request_frame(&self) -> Result<Vec<u8>, VaultRoundTransportError> {
        let mut guard = self
            .inner
            .lock()
            .map_err(|_| VaultRoundTransportError::Closed)?;
        let inner = guard.as_mut().ok_or(VaultRoundTransportError::Closed)?;
        if inner.received {
            return Err(VaultRoundTransportError::Closed);
        }
        let mut frame = inner
            .encoder
            .frame_with_sequence((inner.cursor + 1) as u32)
            .map_err(request_error)?;
        inner.cursor = (inner.cursor + 1) % inner.cycle_len;
        Ok(std::mem::take(&mut *frame))
    }

    pub fn request_playback(&self) -> Result<VaultRequestPlayback, VaultRoundTransportError> {
        let guard = self
            .inner
            .lock()
            .map_err(|_| VaultRoundTransportError::Closed)?;
        let state = guard
            .as_ref()
            .filter(|s| !s.received)
            .ok_or(VaultRoundTransportError::Closed)?;
        let (low_density_frame_count, low_density_cycle_length) =
            state.low_density.as_ref().map_or((0, 0), |(low, length)| {
                (low.fragment_count() as u32, *length as u32)
            });
        Ok(VaultRequestPlayback {
            frame_count: state.encoder.fragment_count() as u32,
            cycle_length: state.cycle_len as u32,
            low_density_frame_count,
            low_density_cycle_length,
        })
    }

    /// Zero-based random access without advancing the sequential reader or
    /// replacing the response decoder, its clock or the round owner.
    pub fn request_frame(
        &self,
        index: u32,
        low_density: bool,
    ) -> Result<Vec<u8>, VaultRoundTransportError> {
        let guard = self
            .inner
            .lock()
            .map_err(|_| VaultRoundTransportError::Closed)?;
        let state = guard
            .as_ref()
            .filter(|s| !s.received)
            .ok_or(VaultRoundTransportError::Closed)?;
        let (encoder, length) = if low_density {
            let (low, length) = state
                .low_density
                .as_ref()
                .ok_or(VaultRoundTransportError::InvalidRequest)?;
            (low, *length)
        } else {
            (&state.encoder, state.cycle_len)
        };
        if index as usize >= length {
            return Err(VaultRoundTransportError::InvalidRequest);
        }
        let mut frame = encoder
            .frame_with_sequence(index + 1)
            .map_err(request_error)?;
        Ok(std::mem::take(&mut *frame))
    }

    pub fn receive_response_frame(
        &self,
        frame: Vec<u8>,
    ) -> Result<VaultRoundResponseProgress, VaultRoundTransportError> {
        self.receive_response_frame_with(frame, Instant::now)
    }

    fn receive_response_frame_with(
        &self,
        frame: Vec<u8>,
        clock: impl FnOnce() -> Instant,
    ) -> Result<VaultRoundResponseProgress, VaultRoundTransportError> {
        let frame = Zeroizing::new(frame);
        let mut guard = self
            .inner
            .lock()
            .map_err(|_| VaultRoundTransportError::Closed)?;
        let inner = guard.as_mut().ok_or(VaultRoundTransportError::Closed)?;
        if inner.received {
            return Err(VaultRoundTransportError::Closed);
        }
        let Some(elapsed) = clock().checked_duration_since(inner.epoch) else {
            guard.take();
            return Err(VaultRoundTransportError::InvalidResponse);
        };
        let family = MessageKind::RoundResponse;
        let status = inner
            .decoder
            .receive(&frame, elapsed)
            .map_err(|error| match error {
                vizor_vault_protocol::Error::UnsupportedRequest => {
                    // Known wrong QR types and foreign protocols keep the
                    // existing rescan path. Only an unknown SDK-namespace type
                    // (or a decoder refusal within this response family)
                    // indicates an unsupported protocol request.
                    let kind = vizor_vault_protocol::frame_kind(&frame);
                    if kind == family
                        || crate::wallet::vault::qr_transport::is_unknown_protocol_frame(&frame)
                    {
                        VaultRoundTransportError::UnsupportedRequest
                    } else {
                        VaultRoundTransportError::InvalidResponse
                    }
                }
                _ => VaultRoundTransportError::InvalidResponse,
            })?;
        match status {
            SigningRoundResponseReceiveStatus::Pending {
                unique_fragments,
                expected_fragments,
            }
            | SigningRoundResponseReceiveStatus::Duplicate {
                unique_fragments,
                expected_fragments,
            } => Ok(VaultRoundResponseProgress {
                unique_fragments: u32::try_from(unique_fragments)
                    .map_err(|_| VaultRoundTransportError::InvalidResponse)?,
                expected_fragments,
                response: None,
                native_receipt: false,
            }),
            SigningRoundResponseReceiveStatus::Complete(response) => {
                let bytes = response
                    .encode_sensitive()
                    .map_err(|_| VaultRoundTransportError::InvalidResponse)?;
                inner.received = true;
                if !response.sapling_proof_keys().is_empty() {
                    inner.sapling_response = Some(bytes);
                    return Ok(VaultRoundResponseProgress {
                        unique_fragments: 0,
                        expected_fragments: 0,
                        response: None,
                        native_receipt: true,
                    });
                }
                Ok(VaultRoundResponseProgress {
                    unique_fragments: 0,
                    expected_fragments: 0,
                    response: Some(bytes.to_vec()),
                    native_receipt: false,
                })
            }
        }
    }

    pub(crate) fn take_sapling_response(
        &self,
    ) -> Result<Zeroizing<Vec<u8>>, VaultRoundTransportError> {
        self.inner
            .lock()
            .map_err(|_| VaultRoundTransportError::Closed)?
            .as_mut()
            .ok_or(VaultRoundTransportError::Closed)?
            .sapling_response
            .take()
            .ok_or(VaultRoundTransportError::InvalidResponse)
    }

    /// Drops this round's encoder and pending response, without touching its owner.
    pub fn cancel(&self) -> Result<(), VaultRoundTransportError> {
        self.inner
            .lock()
            .map_err(|_| VaultRoundTransportError::Closed)?
            .take();
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;
    use vizor_vault_protocol::signing_round::{
        SigningRoundRequest, SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
        SigningRoundResponse,
    };
    use vizor_vault_protocol::QrFrameEncoder;

    const REQUEST: &[u8] = include_bytes!("../wallet/vault/fixtures/independent/request.pb");
    const RESPONSE: &[u8] = include_bytes!("../wallet/vault/fixtures/independent/response.pb");
    // Exercise the 65-frame boundary deterministically, independent of the
    // variable proof length in the separate real signer and broadcast suite.
    #[test]
    #[ignore = "temporary public widget input for vault-e2e/run.sh --ffi"]
    fn export_nu9_widget_frames() {
        use vizor_vault_protocol::{
            logical_manifest::LogicalOperationId,
            signing_round::{SigningRoundRequestChild, SigningRoundResponseItem},
            AccountCommitment, NetworkId, RequestFormat, RequestId, ReviewHash, SigningRequest,
        };
        let account = AccountCommitment::new([1; 32]);
        let child = SigningRequest::with_format(
            RequestId::new([2; 32]),
            NetworkId::Testnet,
            account,
            RequestFormat::HwksKeySwitch,
            include_bytes!("../wallet/vault/fixtures/pay-and-upgrade.hwks").to_vec(),
        )
        .unwrap();
        let request = SigningRoundRequest::new(
            LogicalOperationId::new([3; 32]),
            NetworkId::Testnet,
            account,
            vec![SigningRoundRequestChild::new(0, child)],
        )
        .unwrap();
        let response = SigningRoundResponse::new(
            &request,
            ReviewHash::new([4; 32]),
            vec![SigningRoundResponseItem::key_switch(vec![5; 57_000]).unwrap()],
        )
        .unwrap();
        let mut encoder = QrFrameEncoder::for_signing_round_response(&response, 882).unwrap();
        assert_eq!(encoder.fragment_count(), 65);
        let frames: Vec<_> = (0..65)
            .map(|_| encoder.next_frame().unwrap().to_vec())
            .collect();
        let data = serde_json::json!({
            "request": request.encode().unwrap(),
            "frames": frames,
            "responseLength": response.encode_sensitive().unwrap().len(),
        });
        std::fs::write(
            std::env::var_os("VIZOR_NU9_WIDGET_INPUT").unwrap(),
            serde_json::to_vec(&data).unwrap(),
        )
        .unwrap();
    }

    #[test]
    fn exported_request_uses_each_captured_profile_and_exact_canonical_bytes() {
        let mut counts = Vec::new();
        for profile in [
            VaultRequestQrProfile::Mobile,
            VaultRequestQrProfile::Desktop,
        ] {
            let session = vault_round_transport(REQUEST.to_vec(), profile).unwrap();
            let mut expected = profile
                .round_encoder(&SigningRoundRequest::decode(REQUEST).unwrap())
                .unwrap();
            let count = expected.fragment_count();
            counts.push(count);
            let mut decoder = SigningRoundRequestReassembler::new();
            let mut frames = Vec::new();
            for i in 0..count {
                let frame = session.next_request_frame().unwrap();
                assert!(frame == *expected.next_frame().unwrap());
                assert!(frame.starts_with(&[8, 1, 16, 4]));
                let status = decoder
                    .receive(&frame, Duration::from_millis(i as u64))
                    .unwrap();
                frames.push(frame);
                if i + 1 == count {
                    let SigningRoundRequestReceiveStatus::Complete(request) = status else {
                        panic!("request incomplete")
                    };
                    assert_eq!(request.encode().unwrap(), REQUEST);
                }
            }
            // Finish the fixed mixed tail before starting another cycle.
            let cycle_len = session.inner.lock().unwrap().as_ref().unwrap().cycle_len;
            for _ in count..cycle_len {
                frames.push(session.next_request_frame().unwrap());
            }
            for _ in 0..3 {
                for frame in &frames {
                    assert!(&session.next_request_frame().unwrap() == frame);
                }
            }
            session.cancel().unwrap();
        }
        assert!(counts[0] > counts[1]);
    }

    #[test]
    fn indexed_playback_can_switch_back_mid_request_and_rejects_invalid_indices() {
        let session =
            vault_round_transport(REQUEST.to_vec(), VaultRequestQrProfile::Desktop).unwrap();
        let playback = session.request_playback().unwrap();
        assert_eq!((playback.frame_count, playback.cycle_length), (2, 4));
        assert_eq!(
            (
                playback.low_density_frame_count,
                playback.low_density_cycle_length
            ),
            (4, 8)
        );
        let mut rx = SigningRoundRequestReassembler::new_untimed();
        for (index, low) in [(0, true), (1, true), (1, false)] {
            let frame = session.request_frame(index, low).unwrap();
            let status = rx.receive(&frame, Duration::ZERO).unwrap();
            if !low {
                assert!(
                    matches!(status, SigningRoundRequestReceiveStatus::Complete(value) if value.encode().unwrap() == REQUEST)
                );
            }
        }
        for index in 0..playback.cycle_length {
            assert_eq!(
                session.next_request_frame().unwrap(),
                session.request_frame(index, false).unwrap()
            );
        }
        for (index, low) in [(4, false), (8, true), (u32::MAX, true)] {
            assert_eq!(
                session.request_frame(index, low),
                Err(VaultRoundTransportError::InvalidRequest)
            );
        }
        session.cancel().unwrap();
        assert_eq!(
            session.request_frame(0, true),
            Err(VaultRoundTransportError::Closed)
        );
        assert!(matches!(
            session.request_playback(),
            Err(VaultRoundTransportError::Closed)
        ));
    }

    #[test]
    fn lowering_density_keeps_the_next_shard_and_response_owner() {
        let session =
            vault_round_transport(REQUEST.to_vec(), VaultRequestQrProfile::Mobile).unwrap();
        let mut rx = SigningRoundRequestReassembler::new_untimed();
        let first = session.next_request_frame().unwrap();
        let SigningRoundRequestReceiveStatus::Pending {
            unique_fragments,
            expected_fragments,
        } = rx.receive(&first, Duration::ZERO).unwrap()
        else {
            panic!("missing first shards")
        };
        assert_eq!(unique_fragments, 2);
        let playback = session.request_playback().unwrap();
        assert_eq!(playback.low_density_frame_count, expected_fragments as u32);
        assert_eq!(playback.frame_count * 2, playback.low_density_frame_count);
        for received in 3..=expected_fragments {
            let next = session.request_frame(received as u32 - 1, true).unwrap();
            assert!(next.len() < first.len());
            match rx.receive(&next, Duration::ZERO).unwrap() {
                SigningRoundRequestReceiveStatus::Pending {
                    unique_fragments, ..
                } => assert_eq!(unique_fragments as u32, received),
                SigningRoundRequestReceiveStatus::Complete(value) => {
                    assert_eq!(received, expected_fragments);
                    assert!(value.encode().unwrap() == REQUEST);
                    return;
                }
                _ => panic!("density change replayed a shard"),
            }
        }
        panic!("request incomplete");
    }

    #[test]
    fn response_completion_returns_canonical_bytes_once_and_cancel_is_terminal() {
        let session =
            vault_round_transport(REQUEST.to_vec(), VaultRequestQrProfile::Mobile).unwrap();
        let response = SigningRoundResponse::decode(RESPONSE).unwrap();
        let mut encoder = QrFrameEncoder::for_signing_round_response(&response, 200).unwrap();
        let mut complete = None;
        for _ in 0..encoder.fragment_count() {
            let progress = session
                .receive_response_frame(encoder.next_frame().unwrap().to_vec())
                .unwrap();
            if let Some(bytes) = progress.response {
                complete = Some(bytes);
            }
        }
        assert_eq!(complete.unwrap(), RESPONSE);
        assert!(matches!(
            session.receive_response_frame(vec![0xff]),
            Err(VaultRoundTransportError::Closed)
        ));
        assert_eq!(
            session.next_request_frame(),
            Err(VaultRoundTransportError::Closed)
        );
        session.cancel().unwrap();
        session.cancel().unwrap();
        assert_eq!(
            session.next_request_frame(),
            Err(VaultRoundTransportError::Closed)
        );
    }

    #[test]
    fn repair_frames_stand_in_for_a_missed_frame() {
        let response = SigningRoundResponse::decode(RESPONSE).unwrap();
        let mut encoder = QrFrameEncoder::for_signing_round_response(&response, 32).unwrap();
        let count = encoder.fragment_count();
        assert!(count > 4);
        let frames = (0..2 * count)
            .map(|_| encoder.next_frame().unwrap().to_vec())
            .collect::<Vec<_>>();
        let mut repaired = 0;
        for missed in 0..count {
            let session =
                vault_round_transport(REQUEST.to_vec(), VaultRequestQrProfile::Mobile).unwrap();
            // Two passes with repair frames, and the missed frame again at the end.
            for (i, frame) in frames.iter().chain([&frames[missed]]).enumerate() {
                if i == missed {
                    continue;
                }
                let progress = session.receive_response_frame(frame.clone()).unwrap();
                if let Some(response) = progress.response {
                    assert_eq!(response, RESPONSE);
                    if i < frames.len() {
                        repaired += 1;
                    }
                    break;
                }
                assert_eq!(
                    progress.expected_fragments as usize,
                    count * encoder.packing()
                );
                assert!(i < frames.len(), "the missed frame completes the response");
            }
        }
        assert_eq!(repaired, count);
    }

    #[test]
    fn delayed_multipart_response_completes_without_replacing_its_transport() {
        let session =
            vault_round_transport(REQUEST.to_vec(), VaultRequestQrProfile::Mobile).unwrap();
        let epoch = session.inner.lock().unwrap().as_ref().unwrap().epoch;
        let response = SigningRoundResponse::decode(RESPONSE).unwrap();
        let mut encoder = QrFrameEncoder::for_signing_round_response(&response, 200).unwrap();
        let count = encoder.fragment_count();
        assert!(count > 1);
        let mut complete = None;
        for index in 0..count {
            let progress = session
                .receive_response_frame_with(encoder.next_frame().unwrap().to_vec(), || {
                    epoch + Duration::from_secs(3600 * (index as u64 + 1))
                })
                .unwrap();
            if index + 1 < count {
                assert!(progress.response.is_none());
            }
            complete = progress.response.or(complete);
            assert_eq!(session.inner.lock().unwrap().as_ref().unwrap().epoch, epoch);
        }
        assert_eq!(complete.unwrap(), RESPONSE);
        assert!(matches!(
            session.receive_response_frame(vec![0xff]),
            Err(VaultRoundTransportError::Closed)
        ));
    }

    #[test]
    fn untimed_response_still_rejects_elapsed_clock_rollback() {
        let session =
            vault_round_transport(REQUEST.to_vec(), VaultRequestQrProfile::Mobile).unwrap();
        let epoch = session.inner.lock().unwrap().as_ref().unwrap().epoch;
        let response = SigningRoundResponse::decode(RESPONSE).unwrap();
        let mut encoder = QrFrameEncoder::for_signing_round_response(&response, 200).unwrap();
        assert!(encoder.fragment_count() > 1);
        let first = encoder.next_frame().unwrap().to_vec();
        assert!(session
            .receive_response_frame_with(first.clone(), || epoch + Duration::from_secs(3600))
            .unwrap()
            .response
            .is_none());
        assert!(matches!(
            session.receive_response_frame_with(first, || epoch + Duration::from_secs(3599)),
            Err(VaultRoundTransportError::InvalidResponse)
        ));
        assert_eq!(session.inner.lock().unwrap().as_ref().unwrap().epoch, epoch);
        session.cancel().unwrap();
        assert!(session.inner.lock().unwrap().is_none());
    }

    #[test]
    fn malformed_response_resets_for_the_same_request_without_acceptance() {
        let session =
            vault_round_transport(REQUEST.to_vec(), VaultRequestQrProfile::Mobile).unwrap();
        assert!(matches!(
            session.receive_response_frame(vec![0xff]),
            Err(VaultRoundTransportError::InvalidResponse)
        ));
        let response = SigningRoundResponse::decode(RESPONSE).unwrap();
        let mut encoder = QrFrameEncoder::for_signing_round_response(&response, 200).unwrap();
        let mut actual = None;
        for _ in 0..encoder.fragment_count() {
            actual = session
                .receive_response_frame(encoder.next_frame().unwrap().to_vec())
                .unwrap()
                .response
                .or(actual);
        }
        assert_eq!(actual.unwrap(), RESPONSE);
    }

    #[test]
    fn request_admission_rejects_empty_oversized_and_response_envelopes() {
        for bytes in [
            vec![],
            vec![0; vizor_vault_protocol::MAX_SIGNING_ENVELOPE_BYTES + 1],
            RESPONSE.to_vec(),
        ] {
            assert!(matches!(
                vault_round_transport(bytes, VaultRequestQrProfile::Mobile),
                Err(VaultRoundTransportError::InvalidRequest)
            ));
        }
    }

    #[test]
    fn request_repeats_exact_frozen_primary_and_parity_cycles() {
        let session =
            vault_round_transport(REQUEST.to_vec(), VaultRequestQrProfile::Mobile).unwrap();
        let count = session.inner.lock().unwrap().as_ref().unwrap().cycle_len;
        assert!(count > 1);
        let primary = (0..count)
            .map(|_| session.next_request_frame().unwrap())
            .collect::<Vec<_>>();
        for _ in 0..3 {
            let repeated = (0..count)
                .map(|_| session.next_request_frame().unwrap())
                .collect::<Vec<_>>();
            assert!(repeated == primary);
        }
        session.cancel().unwrap();
        assert!(session.inner.lock().unwrap().is_none());
    }
}
