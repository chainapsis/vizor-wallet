//! One owned account receiver. Signing uses its separate typed SDK transport.
use std::time::Duration;

use vizor_vault_protocol::{Message, MessageKind, QrReassembler, ReceiveStatus};

use super::{AccountExport, Error};

#[derive(Debug, PartialEq, Eq)]
pub enum ScanStatus {
    Pending {
        unique_parts: usize,
        source_parts: u32,
    },
    Duplicate {
        unique_parts: usize,
        source_parts: u32,
    },
    Complete(AccountExport),
}

/// Partial reception, including density changes, stays under this owner and
/// the SDK's carried budgets. Completion, failure or cancellation retires it.
pub struct AccountQrDecoder {
    decoder: QrReassembler,
    last_observed_at: Duration,
    closed: bool,
}

impl AccountQrDecoder {
    pub fn new(now: Duration) -> Self {
        Self {
            decoder: QrReassembler::new_untimed_for(MessageKind::Account),
            last_observed_at: now,
            closed: false,
        }
    }

    pub fn cancel(&mut self) {
        self.decoder.cancel();
        self.closed = true;
    }

    pub fn receive(&mut self, frame: &[u8], now: Duration) -> Result<ScanStatus, Error> {
        if self.closed {
            return Err(Error::Closed);
        }
        let result = self.receive_inner(frame, now);
        if result.is_err() || matches!(result, Ok(ScanStatus::Complete(_))) {
            self.cancel();
        }
        result
    }

    fn receive_inner(&mut self, frame: &[u8], now: Duration) -> Result<ScanStatus, Error> {
        if now < self.last_observed_at {
            return Err(Error::ClockWentBackwards);
        }
        self.last_observed_at = now;
        if frame.is_empty() || frame.len() > vizor_vault_protocol::MAX_QR_FRAME_BYTES {
            return Err(Error::SizeLimit);
        }
        if super::qr_transport::is_unknown_protocol_frame(frame) {
            return Err(Error::UnsupportedRequest);
        }
        if vizor_vault_protocol::frame_kind(frame) != MessageKind::Account {
            return Err(Error::FrameKind);
        }
        match self.decoder.receive(frame, now).map_err(receive_error)? {
            ReceiveStatus::Incomplete {
                unique_fragments,
                expected_fragments,
            } => Ok(ScanStatus::Pending {
                unique_parts: unique_fragments,
                source_parts: expected_fragments,
            }),
            ReceiveStatus::Duplicate {
                unique_fragments,
                expected_fragments,
            } => Ok(ScanStatus::Duplicate {
                unique_parts: unique_fragments,
                source_parts: expected_fragments,
            }),
            ReceiveStatus::Complete(message @ Message::AccountExport(_)) => {
                let bytes = message.encode_zeroizing().map_err(receive_error)?;
                // Keep Companion's canonical UFVK/account admission in addition
                // to structural SDK decoding. Network admission stays in session.
                AccountExport::decode(&bytes).map(ScanStatus::Complete)
            }
            ReceiveStatus::Complete(_) => Err(Error::FrameKind),
        }
    }
}

fn receive_error(error: vizor_vault_protocol::Error) -> Error {
    match error {
        vizor_vault_protocol::Error::UnsupportedRequest => Error::UnsupportedRequest,
        vizor_vault_protocol::Error::ClockWentBackwards => Error::ClockWentBackwards,
        vizor_vault_protocol::Error::MixedSession => Error::MixedSession,
        vizor_vault_protocol::Error::InvalidProtobuf => Error::InvalidProtobuf,
        vizor_vault_protocol::Error::ResourceLimit
        | vizor_vault_protocol::Error::ClaimedMessageLength(_)
        | vizor_vault_protocol::Error::FragmentCountLimit(_)
        | vizor_vault_protocol::Error::FragmentDataLimit(_)
        | vizor_vault_protocol::Error::SequenceNumberLimit(_)
        | vizor_vault_protocol::Error::UniqueFragmentLimit
        | vizor_vault_protocol::Error::IngestAttemptLimit
        | vizor_vault_protocol::Error::CumulativeByteLimit => Error::ResourceLimit,
        _ => Error::InvalidQrFrame,
    }
}
