//! Protocol budgets follow the pinned Vault SDK.
use super::round_application::RoundApplicationError;
use vizor_vault_protocol::signing_limits::ORDINARY_RESPONSE;
pub use vizor_vault_protocol::signing_limits::{MEMBERS, RESPONSE_FRAGMENT_BYTES};

pub const RESPONSE_BYTES: usize = ORDINARY_RESPONSE.bytes;
pub const RESPONSE_FRAMES: usize = ORDINARY_RESPONSE.frames;

// Wallet-local memory for retained originals, independent of wire admission.
pub(super) const STATE_BYTES: usize = 8 * 1024 * 1024;

pub fn check_response_capacity(bytes: usize, frames: usize) -> Result<(), RoundApplicationError> {
    if bytes > RESPONSE_BYTES || frames > RESPONSE_FRAMES {
        return Err(RoundApplicationError::Bounds);
    }
    Ok(())
}
