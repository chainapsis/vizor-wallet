//! Product-neutral names for the current wire families.

use std::sync::LazyLock;

pub const PROTOCOL_NAMESPACE: &str = "vv";
/// Version and kind, each a one-byte key and a one-byte value in version 1.
pub const MAX_FRAME_HEADER_BYTES: usize = 4;

/// Type-only classification is not message validation or a signing grant.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[repr(u32)]
pub enum MessageKind {
    Unknown = 0,
    Account = 1,
    RoundRequest = 4,
    RoundResponse = 5,
    // 8 and 9 are native classification codes for refused headers.
}

static PCZT_PREFIX: LazyLock<String> = LazyLock::new(|| format!("{PROTOCOL_NAMESPACE}:"));
static ONE_TIME_IVK_KEY: LazyLock<String> =
    LazyLock::new(|| format!("{PROTOCOL_NAMESPACE}:one_time_ivk"));
static GOVERNANCE_KEY: LazyLock<String> =
    LazyLock::new(|| format!("{PROTOCOL_NAMESPACE}:governance"));

impl MessageKind {
    /// The families carried by [`crate::Message`].
    pub const ALL: [Self; 3] = [Self::Account, Self::RoundRequest, Self::RoundResponse];

    pub const fn is_request(self) -> bool {
        matches!(self, Self::RoundRequest)
    }
}

/// Classify only. The receiver must still validate the frame and the body.
pub fn frame_kind(frame: &[u8]) -> MessageKind {
    match frame {
        [8, 1, 16, 1, ..] => MessageKind::Account,
        [8, 1, 16, 4, ..] => MessageKind::RoundRequest,
        [8, 1, 16, 5, ..] => MessageKind::RoundResponse,
        _ => MessageKind::Unknown,
    }
}

/// Route malformed or unsupported binary headers away from plain addresses.
pub fn is_protocol_frame(frame: &[u8]) -> bool {
    frame.first() == Some(&8)
}

pub fn reserved_pczt_prefix() -> &'static str {
    &PCZT_PREFIX
}
pub fn one_time_ivk_key() -> &'static str {
    &ONE_TIME_IVK_KEY
}
pub fn governance_key() -> &'static str {
    &GOVERNANCE_KEY
}
