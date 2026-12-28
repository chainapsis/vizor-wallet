//! Pure resource and phase-budget calculations for QR transport.
//!
//! This module does not select a camera profile. Callers supply a profile that
//! has been accepted from physical-device measurements. The calculations keep
//! transport bytes separate from proved PCZT bytes and keep scan time separate
//! from the human review phase.

use std::time::Duration;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct QrTransportProfile {
    pub fragment_data_bytes: usize,
    pub frame_interval: Duration,
    pub max_source_parts: usize,
    pub max_transport_bytes: usize,
    pub max_frame_bytes: usize,
    /// Conservative byte-mode capacity for the selected QR error-correction level.
    pub max_renderable_qr_bytes: usize,
    pub max_unique_fragments: usize,
    pub max_ingest_attempts: usize,
    pub max_cumulative_fragment_bytes: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct QrTransportShape {
    pub envelope_bytes: usize,
    pub primary_parts: usize,
    pub primary_cycle: Duration,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PhaseBudgetPolicy {
    /// Number of complete display cycles reserved for scan recovery.
    pub scan_cycles: u32,
    /// Fixed allowance for camera startup and acquiring the first frame.
    pub scan_grace: Duration,
    /// Upper bound applied after the size-derived scan calculation.
    pub max_scan: Duration,
    /// Visible review time, started only after request validation completes.
    pub review: Duration,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PhaseBudget {
    pub scan: Duration,
    pub review: Duration,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ResourcePolicyError {
    EmptyPayload,
    EmptyFragment,
    InvalidTransportProfile,
    SourcePartLimit {
        required: usize,
        maximum: usize,
    },
    TransportByteLimit {
        required: usize,
        maximum: usize,
    },
    FrameSizeLimit {
        required: usize,
        maximum: usize,
    },
    RenderableQrLimit {
        required: usize,
        maximum: usize,
    },
    UniqueFragmentLimit {
        required: usize,
        maximum: usize,
    },
    IngestAttemptLimit {
        required: usize,
        maximum: usize,
    },
    CumulativeFragmentByteLimit {
        required: usize,
        maximum: usize,
    },
    InvalidPhasePolicy,
    InsufficientScanBudget {
        required: Duration,
        maximum: Duration,
    },
    DurationOverflow,
}

impl QrTransportProfile {
    pub fn shape(self, envelope_bytes: usize) -> Result<QrTransportShape, ResourcePolicyError> {
        if envelope_bytes == 0 {
            return Err(ResourcePolicyError::EmptyPayload);
        }
        if self.frame_interval.is_zero() {
            return Err(ResourcePolicyError::InvalidTransportProfile);
        }
        if envelope_bytes > self.max_transport_bytes {
            return Err(ResourcePolicyError::TransportByteLimit {
                required: envelope_bytes,
                maximum: self.max_transport_bytes,
            });
        }
        // GF(2^16) shards contain complete two-byte words.
        let width = self.fragment_data_bytes & !1;
        if width == 0 {
            return Err(ResourcePolicyError::EmptyFragment);
        }
        let primary_parts = envelope_bytes.div_ceil(width);
        if primary_parts > self.max_source_parts {
            return Err(ResourcePolicyError::SourcePartLimit {
                required: primary_parts,
                maximum: self.max_source_parts,
            });
        }
        let primary_parts_for_duration =
            u32::try_from(primary_parts).map_err(|_| ResourcePolicyError::DurationOverflow)?;
        let primary_cycle = self
            .frame_interval
            .checked_mul(primary_parts_for_duration)
            .ok_or(ResourcePolicyError::DurationOverflow)?;
        Ok(QrTransportShape {
            envelope_bytes,
            primary_parts,
            primary_cycle,
        })
    }

    pub fn check_frame_size(self, bytes: usize) -> Result<(), ResourcePolicyError> {
        if bytes > self.max_frame_bytes {
            return Err(ResourcePolicyError::FrameSizeLimit {
                required: bytes,
                maximum: self.max_frame_bytes,
            });
        }
        Ok(())
    }

    pub fn check_renderable_qr_size(self, bytes: usize) -> Result<(), ResourcePolicyError> {
        self.check_frame_size(bytes)?;
        if bytes > self.max_renderable_qr_bytes {
            return Err(ResourcePolicyError::RenderableQrLimit {
                required: bytes,
                maximum: self.max_renderable_qr_bytes,
            });
        }
        Ok(())
    }

    pub fn check_ingest(
        self,
        unique_fragments: usize,
        attempts: usize,
        cumulative_fragment_bytes: usize,
    ) -> Result<(), ResourcePolicyError> {
        if unique_fragments > self.max_unique_fragments {
            return Err(ResourcePolicyError::UniqueFragmentLimit {
                required: unique_fragments,
                maximum: self.max_unique_fragments,
            });
        }
        if attempts > self.max_ingest_attempts {
            return Err(ResourcePolicyError::IngestAttemptLimit {
                required: attempts,
                maximum: self.max_ingest_attempts,
            });
        }
        if cumulative_fragment_bytes > self.max_cumulative_fragment_bytes {
            return Err(ResourcePolicyError::CumulativeFragmentByteLimit {
                required: cumulative_fragment_bytes,
                maximum: self.max_cumulative_fragment_bytes,
            });
        }
        Ok(())
    }
}

impl PhaseBudgetPolicy {
    pub fn budget(self, shape: QrTransportShape) -> Result<PhaseBudget, ResourcePolicyError> {
        if self.scan_cycles == 0 || self.max_scan.is_zero() || self.review.is_zero() {
            return Err(ResourcePolicyError::InvalidPhasePolicy);
        }
        let minimum_scan = shape
            .primary_cycle
            .checked_add(self.scan_grace)
            .ok_or(ResourcePolicyError::DurationOverflow)?;
        if self.max_scan < minimum_scan {
            return Err(ResourcePolicyError::InsufficientScanBudget {
                required: minimum_scan,
                maximum: self.max_scan,
            });
        }
        let scan_cycles = shape
            .primary_cycle
            .checked_mul(self.scan_cycles)
            .ok_or(ResourcePolicyError::DurationOverflow)?;
        let requested_scan = scan_cycles
            .checked_add(self.scan_grace)
            .ok_or(ResourcePolicyError::DurationOverflow)?;
        Ok(PhaseBudget {
            scan: requested_scan.min(self.max_scan),
            review: self.review,
        })
    }
}
