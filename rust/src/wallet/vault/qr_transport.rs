//! Request-only QR profiles. Planning and emission share the exact codec.

use vizor_vault_protocol::{signing_round::SigningRoundRequest, Error, QrFrameEncoder};
#[cfg(test)]
use zeroize::Zeroizing;

/// Presentation classification only. This never admits or decodes a message.
pub(crate) fn is_unknown_protocol_frame(frame: &[u8]) -> bool {
    vizor_vault_protocol::is_protocol_frame(frame)
        && vizor_vault_protocol::frame_kind(frame) == vizor_vault_protocol::MessageKind::Unknown
}

/// Selected explicitly when a presentation admits a native signing owner.
/// This is not a wire field, signer policy or process-wide setting.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VaultRequestQrProfile {
    Desktop,
    Mobile,
}

impl VaultRequestQrProfile {
    #[cfg(test)]
    pub fn round_cycle(
        self,
        request: &SigningRoundRequest,
    ) -> Result<Vec<Zeroizing<Vec<u8>>>, Error> {
        freeze_cycle(self.round_encoder(request)?, CycleLimits::SIGNING_ROUND)
    }

    pub(crate) fn encoded_request(
        self,
        kind: vizor_vault_protocol::MessageKind,
        body: &[u8],
    ) -> Result<QrFrameEncoder, Error> {
        if kind != vizor_vault_protocol::MessageKind::RoundRequest {
            return Err(Error::UnsupportedRequest);
        }
        QrFrameEncoder::from_encoded_message(kind, body, self.fragment_bytes())
    }

    // Leave room for the envelope and even-sized GF(2^16) shards in QR
    // byte mode at level M on the mobile and desktop display surfaces.
    fn fragment_bytes(self) -> usize {
        match self {
            Self::Desktop => 882,
            Self::Mobile => 420,
        }
    }

    pub(crate) fn check_request(self, request: &SigningRoundRequest) -> Result<(), Error> {
        request_cycle_length(&self.round_encoder(request)?).map(|_| ())
    }

    pub fn round_encoder(
        self,
        request: &SigningRoundRequest,
    ) -> Result<QrFrameEncoder, vizor_vault_protocol::Error> {
        QrFrameEncoder::for_signing_round_request(request, self.fragment_bytes())
    }
}

/// Capacity failures remain distinct from malformed request/codec errors.
pub(crate) fn is_capacity_error(error: &Error) -> bool {
    matches!(
        error,
        Error::FragmentCountLimit(_)
            | Error::SequenceNumberLimit(_)
            | Error::UniqueFragmentLimit
            | Error::IngestAttemptLimit
            | Error::CumulativeByteLimit
            | Error::QrFrameTooLarge(_)
    )
}

#[derive(Clone, Copy)]
struct CycleLimits {
    source: usize,
    unique: usize,
    sequence: usize,
    attempts: usize,
    frame_bytes: usize,
    cost_limit: usize,
}
impl CycleLimits {
    const SIGNING_ROUND: Self = Self {
        source: vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as usize,
        unique: vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS,
        attempts: vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS,
        cost_limit: vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_QR_COST,
        ..Self::STANDARD
    };
    const STANDARD: Self = Self {
        source: vizor_vault_protocol::MAX_FRAGMENT_COUNT as usize,
        unique: vizor_vault_protocol::MAX_UNIQUE_FRAGMENTS,
        sequence: vizor_vault_protocol::MAX_SEQUENCE_NUMBER as usize,
        attempts: vizor_vault_protocol::MAX_INGEST_ATTEMPTS,
        frame_bytes: vizor_vault_protocol::MAX_QR_FRAME_BYTES,
        cost_limit: vizor_vault_protocol::MAX_CUMULATIVE_QR_COST,
    };
}

/// No frame list is retained. All shards have equal length and the only
/// variable-sized field within one cycle is its increasing start index.
/// The final sequence bounds every frame including the parity half.
pub(crate) fn request_cycle_length(encoder: &QrFrameEncoder) -> Result<usize, Error> {
    let limits = CycleLimits::SIGNING_ROUND;
    let count = encoder.fragment_count();
    let total = cycle_slots(count, limits)?;
    let last = encoder.frame_with_sequence(total as u32)?;
    if last.len() > limits.frame_bytes {
        return Err(Error::QrFrameTooLarge(last.len()));
    }
    if vizor_vault_protocol::frame_cost(last.len()) > limits.cost_limit / total {
        return Err(Error::CumulativeByteLimit);
    }
    Ok(total)
}

#[cfg(test)]
fn freeze_cycle(
    mut encoder: QrFrameEncoder,
    limits: CycleLimits,
) -> Result<Vec<Zeroizing<Vec<u8>>>, Error> {
    let count = encoder.fragment_count();
    freeze_parts(count, || encoder.next_frame(), limits)
}

fn cycle_slots(count: usize, limits: CycleLimits) -> Result<usize, Error> {
    if count == 0 || count > limits.source {
        return Err(Error::FragmentCountLimit(
            u32::try_from(count).unwrap_or(u32::MAX),
        ));
    }
    let spare = limits
        .unique
        .checked_sub(count)
        .ok_or(Error::UniqueFragmentLimit)?;
    let mixed = if count == 1 { 0 } else { count.min(spare) };
    let total = count.checked_add(mixed).ok_or(Error::UniqueFragmentLimit)?;
    if total > limits.sequence {
        return Err(Error::SequenceNumberLimit(
            u32::try_from(total).unwrap_or(u32::MAX),
        ));
    }
    if total > limits.attempts {
        return Err(Error::IngestAttemptLimit);
    }
    Ok(total)
}

#[cfg(test)]
fn freeze_parts(
    count: usize,
    mut next: impl FnMut() -> Result<Zeroizing<Vec<u8>>, Error>,
    limits: CycleLimits,
) -> Result<Vec<Zeroizing<Vec<u8>>>, Error> {
    let total = cycle_slots(count, limits)?;
    let mut frames = Vec::with_capacity(total);
    let mut cost = 0usize;
    for _ in 0..total {
        let frame = next()?;
        if frame.len() > limits.frame_bytes {
            return Err(Error::QrFrameTooLarge(frame.len()));
        }
        cost = cost
            .checked_add(vizor_vault_protocol::frame_cost(frame.len()))
            .ok_or(Error::CumulativeByteLimit)?;
        if cost > limits.cost_limit {
            return Err(Error::CumulativeByteLimit);
        }
        frames.push(frame);
    }
    Ok(frames)
}

#[cfg(test)]
mod cycle_tests;

#[derive(Clone, Copy)]
pub enum RequestQrCheck {
    Qr(VaultRequestQrProfile),
}
impl RequestQrCheck {
    pub fn check_round(
        self,
        request: &SigningRoundRequest,
    ) -> Result<(), vizor_vault_protocol::Error> {
        match self {
            Self::Qr(profile) => profile.check_request(request),
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    /// Feed the signer's actual response through the same decoder as the scanner.
    pub(crate) fn receive_reply(
        transport: &crate::api::vault_batch::VaultRoundTransport,
        mut encoder: QrFrameEncoder,
    ) -> Zeroizing<Vec<u8>> {
        for _ in 0..encoder.fragment_count() {
            let progress = transport
                .receive_response_frame(encoder.next_frame().unwrap().to_vec())
                .unwrap();
            if progress.native_receipt {
                assert!(progress.response.is_none());
                return transport.take_sapling_response().unwrap();
            }
            if let Some(bytes) = progress.response {
                return Zeroizing::new(bytes);
            }
        }
        panic!("response incomplete after all primary frames");
    }

    #[test]
    fn unknown_owned_types_are_distinct_from_known_foreign_and_malformed_types() {
        for frame in [[8, 2, 16, 1], [8, 1, 16, 127]] {
            assert!(is_unknown_protocol_frame(&frame));
        }
        for frame in [[8, 1, 16, 1], [8, 1, 16, 4], [8, 1, 16, 5], [0xff; 4]] {
            assert!(!is_unknown_protocol_frame(&frame));
        }
    }
    use vizor_vault_protocol::{
        logical_manifest::LogicalOperationId, signing_round::SigningRoundRequestChild, RequestId,
        SigningRequest,
    };

    pub(crate) fn request(size: usize) -> SigningRoundRequest {
        let network = vizor_vault_protocol::NetworkId::Testnet;
        let account = vizor_vault_protocol::AccountCommitment::new([3; 32]);
        let child =
            SigningRequest::new(RequestId::new([1; 32]), network, account, vec![0x42; size])
                .unwrap();
        SigningRoundRequest::new(
            LogicalOperationId::new([2; 32]),
            network,
            account,
            vec![SigningRoundRequestChild::new(0, child)],
        )
        .unwrap()
    }

    pub(crate) fn capacity(profile: VaultRequestQrProfile) -> usize {
        let (mut lo, mut hi) = (1, vizor_vault_protocol::MAX_PCZT_BYTES);
        if profile.round_encoder(&request(hi)).is_ok() {
            return hi;
        }
        while lo + 1 < hi {
            let mid = lo + (hi - lo) / 2;
            if profile.round_encoder(&request(mid)).is_ok() {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        lo
    }

    #[test]
    fn closed_round_profiles_enforce_their_own_codec_boundary() {
        use VaultRequestQrProfile::{Desktop, Mobile};

        // Two children are necessary to reach either envelope boundary.
        let pair = |total: usize| {
            let network = vizor_vault_protocol::NetworkId::Testnet;
            let account = vizor_vault_protocol::AccountCommitment::new([3; 32]);
            let children = [total / 2, total - total / 2]
                .into_iter()
                .enumerate()
                .map(|(i, size)| {
                    let child = SigningRequest::new(
                        RequestId::new([i as u8; 32]),
                        network,
                        account,
                        vec![0x42; size],
                    )
                    .unwrap();
                    SigningRoundRequestChild::new(i as u32, child)
                })
                .collect();
            SigningRoundRequest::new(LogicalOperationId::new([2; 32]), network, account, children)
        };
        let narrow = pair(256 * 420 - 1024).unwrap();
        let length = Mobile.round_encoder(&narrow).unwrap().fragment_count();
        assert!((253..=256).contains(&length));
        assert_eq!(Mobile.round_cycle(&narrow).unwrap().len(), 2 * length);
        assert!(matches!(
            Mobile.round_encoder(&pair(256 * 420 + 1).unwrap()),
            Err(Error::FragmentCountLimit(_))
        ));
        let wide = pair(vizor_vault_protocol::MAX_SIGNING_TOTAL_PCZT_BYTES - 1024).unwrap();
        let count = Desktop.round_encoder(&wide).unwrap().fragment_count();
        assert_eq!(Desktop.round_cycle(&wide).unwrap().len(), 2 * count);
        assert!(matches!(
            pair(vizor_vault_protocol::MAX_SIGNING_TOTAL_PCZT_BYTES + 1),
            Err(Error::ResourceLimit)
        ));
    }

    /// Mobile carries every one-member request, a Quantum-Safe payment's
    /// included, so a 882-byte Mobile profile is never needed for one: a
    /// signer PCZT at Vault's limit fits, and the SDK refuses a larger one
    /// before any profile is chosen. Two members beyond Mobile's envelope
    /// meet its fragment limit instead
    /// (`closed_round_profiles_enforce_their_own_codec_boundary`), a capacity
    /// error the app shows as `vault_request_too_large`, never sent wider.
    #[test]
    fn mobile_carries_every_one_member_request() {
        use VaultRequestQrProfile::Mobile;

        assert_eq!(capacity(Mobile), vizor_vault_protocol::MAX_PCZT_BYTES);
        assert!(Mobile
            .round_cycle(&request(vizor_vault_protocol::MAX_PCZT_BYTES))
            .is_ok());
        let network = vizor_vault_protocol::NetworkId::Testnet;
        assert!(SigningRequest::new(
            RequestId::new([1; 32]),
            network,
            vizor_vault_protocol::AccountCommitment::new([3; 32]),
            vec![0x42; vizor_vault_protocol::MAX_PCZT_BYTES + 1],
        )
        .is_err());
    }
}
