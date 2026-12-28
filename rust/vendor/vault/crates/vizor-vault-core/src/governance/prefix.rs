//! Validates election identity and unique notes within the current request.
use super::{NOTE_SLOTS, ValidatedVotingDelegation};
use crate::signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError as Error};
use vizor_vault_protocol::signing_round::SigningRoundRequest;
const FACTS_PER_MEMBER: usize = NOTE_SLOTS + 3;
struct RetainedVotingMember {
    commitments: [[u8; 32]; NOTE_SLOTS + 1],
    nullifiers: [[u8; 32]; NOTE_SLOTS + 1],
    context_bytes: usize,
    review_bytes: usize,
}
impl RetainedVotingMember {
    fn new(_ordinal: u32, member: &ValidatedVotingDelegation) -> Self {
        let mut commitments = [[0; 32]; NOTE_SLOTS + 1];
        let mut nullifiers = [[0; 32]; NOTE_SLOTS + 1];
        commitments[..NOTE_SLOTS].copy_from_slice(&member.bindings().commitments);
        nullifiers[..NOTE_SLOTS].copy_from_slice(&member.bindings().nullifiers);
        (commitments[NOTE_SLOTS], nullifiers[NOTE_SLOTS]) = member.synthetic_fact();
        Self {
            commitments,
            nullifiers,
            context_bytes: member.context_bytes(),
            review_bytes: member.review_bytes(),
        }
    }
}
pub(crate) fn validate_voting_request(
    request: &SigningRoundRequest,
    current: &[(u32, &ValidatedVotingDelegation)],
    limits: &SigningRoundLimits,
) -> Result<(), Error> {
    if current.is_empty() || current.len() != request.children().len() {
        return Err(Error::Binding);
    }
    if current.len() > limits.max_members
        || current
            .len()
            .checked_mul(FACTS_PER_MEMBER)
            .ok_or(Error::Arithmetic)?
            > limits.max_facts
    {
        return Err(Error::ResourceLimit);
    }
    let reference = current[0].1.review();
    for (index, ((ordinal, member), expected)) in current.iter().zip(request.children()).enumerate()
    {
        let review = member.review();
        if *ordinal as usize != index
            || expected.ordinal() != *ordinal
            || review.round_id != reference.round_id
            || review.round_name != reference.round_name
            || review.snapshot_height != reference.snapshot_height
            || review.hotkey_address != reference.hotkey_address
            || review.hotkey_receiver != reference.hotkey_receiver
            || review.consensus_branch_id != reference.consensus_branch_id
            || member.account_commitment() != &request.account_commitment()
            || review.network != request.network().into()
            || expected.request().request_id != *member.request_id()
            || expected.request().request_digest != *member.request_digest()
        {
            return Err(Error::Binding);
        }
        let retained = RetainedVotingMember::new(*ordinal, member);
        for position in 0..retained.commitments.len() {
            if retained.commitments[..position].contains(&retained.commitments[position])
                || retained.nullifiers[..position].contains(&retained.nullifiers[position])
                || current[..index].iter().any(|(ordinal, old)| {
                    let old = RetainedVotingMember::new(*ordinal, old);
                    old.commitments.contains(&retained.commitments[position])
                        || old.nullifiers.contains(&retained.nullifiers[position])
                })
            {
                return Err(Error::Graph);
            }
        }
    }
    let retained_bytes = current
        .iter()
        .map(|(ordinal, member)| RetainedVotingMember::new(*ordinal, member))
        .try_fold(0usize, |sum, member| {
            sum.checked_add(member.context_bytes)?
                .checked_add(member.review_bytes)?
                .checked_add(std::mem::size_of::<RetainedVotingMember>())
        })
        .ok_or(Error::Arithmetic)?;
    if retained_bytes > limits.max_review_bytes {
        return Err(Error::ResourceLimit);
    }
    Ok(())
}
