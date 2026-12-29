//! Signing only. Delegate through the round session after reloading saved signatures.
use super::{vault_batch::round_transport, vault_send::VaultRoundPlan};
use crate::wallet::vault::{
    qr_transport::VaultRequestQrProfile,
    voting::{self, VotingFailure, VotingRoundPlan},
};
use std::sync::Mutex;
use zeroize::Zeroizing;

#[flutter_rust_bridge::frb(sync)]
pub fn vault_voting_round_name_valid(name: String) -> bool {
    voting::valid_round_name(&name)
}

#[flutter_rust_bridge::frb(opaque)]
pub struct VaultVoting {
    plan: Mutex<Option<VotingRoundPlan>>,
    profile: VaultRequestQrProfile,
}

impl VaultVoting {
    pub(crate) fn new(plan: VotingRoundPlan, profile: VaultRequestQrProfile) -> Self {
        Self {
            plan: Mutex::new(Some(plan)),
            profile,
        }
    }

    pub fn request(&self) -> Result<VaultRoundPlan, VotingFailure> {
        let slot = self.plan.lock().map_err(|_| VotingFailure::Closed)?;
        let (bytes, round_number, round_count, original_count) =
            slot.as_ref().ok_or(VotingFailure::Closed)?.request()?;
        let transport =
            round_transport(bytes, self.profile).map_err(|_| VotingFailure::Capacity)?;
        Ok(VaultRoundPlan {
            round_number,
            round_count,
            original_count,
            transport,
        })
    }

    pub fn accept(&self, response: Vec<u8>) -> Result<bool, VotingFailure> {
        let response = Zeroizing::new(response);
        let mut slot = self.plan.lock().map_err(|_| VotingFailure::Closed)?;
        let complete = slot
            .as_mut()
            .ok_or(VotingFailure::Closed)?
            .accept(&response)?;
        if complete {
            slot.take();
        }
        Ok(complete)
    }

    /// Drain any in-flight write before the next attempt reloads the sidecar.
    pub fn cancel(&self) -> Result<(), VotingFailure> {
        self.plan.lock().map_err(|_| VotingFailure::Closed)?.take();
        Ok(())
    }
}
