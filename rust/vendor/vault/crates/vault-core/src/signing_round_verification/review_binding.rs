//! Canonical independent review preimage. The shared encoder measures before
//! allocation and clears the exact-sized, bounded preimage on every exit.
use super::*;
use sha2::{Digest, Sha256};
use vault_protocol::protobuf;

pub(super) fn independent_review_binding(
    request: &SigningRoundRequest,
    members: &[(u32, SigningMemberRef<'_>)],
    review: &SigningRoundReview,
    bound: usize,
) -> Result<SigningRoundReviewBinding, SigningRoundPrepareError> {
    let bytes = encode_review(request, members, review, bound)
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    let hash = Sha256::new()
        .chain_update(vault_protocol::hash_domains::INDEPENDENT_REVIEW)
        .chain_update(bytes.as_slice())
        .finalize();
    Ok(SigningRoundReviewBinding(hash.into()))
}

fn encode_review(
    request: &SigningRoundRequest,
    members: &[(u32, SigningMemberRef<'_>)],
    review: &SigningRoundReview,
    bound: usize,
) -> Result<zeroize::Zeroizing<Vec<u8>>, vault_protocol::Error> {
    protobuf::encode(bound, |w| {
        w.bytes(1, request.round_digest().as_bytes())?;
        w.uint(
            2,
            match review.purpose() {
                SigningPurpose::Payment => 1,
                SigningPurpose::VotingDelegation => 2,
            },
        )?;
        for ((ordinal, member), child) in members.iter().zip(request.children()) {
            let hash = match member {
                SigningMemberRef::Payment(m) => m.review_hash(),
                SigningMemberRef::VotingDelegation(m) => m.review_hash(),
            };
            w.nested(3, |w| {
                w.uint(1, (*ordinal).into())?;
                w.bytes(2, child.request().request_id.as_bytes())?;
                w.bytes(3, child.request().request_digest.as_bytes())?;
                w.bytes(4, hash.as_bytes())
            })?;
        }
        if let Some(v) = &review.voting {
            w.nested(5, |w| {
                w.bytes(1, &v.round_id)?;
                w.bytes(2, v.round_name.as_bytes())?;
                w.uint(3, v.snapshot_height.into())?;
                w.bytes(4, v.hotkey_address.as_bytes())?;
                w.bytes(5, &v.hotkey_receiver)?;
                w.uint(6, v.raw_amount_zat)?;
                w.uint(7, v.delegated_amount_zat)?;
                w.uint(8, v.ballot_count)
            })
        } else {
            w.nested(4, |w| {
                w.uint(1, review.fee_zat)?;
                w.uint(2, review.fee_above_standard.into())?;
                w.uint(3, review.change_index_unusual.into())?;
                w.uint(4, review.total_leaving_zat)?;
                for p in &review.pools {
                    let net = zeroize::Zeroizing::new(p.net_zat.to_string());
                    w.nested(5, |w| {
                        w.uint(1, p.pool as u64)?;
                        w.uint(2, p.input_zat)?;
                        w.uint(3, p.owned_output_zat)?;
                        w.uint(4, p.external_output_zat)?;
                        w.bytes(5, net.as_bytes())
                    })?;
                }
                for i in &review.verified_intermediates {
                    w.nested(6, |w| {
                        w.uint(1, i.parent_ordinal.into())?;
                        w.uint(2, i.pool as u64)?;
                        w.uint(3, i.action_index.into())?;
                        w.uint(4, i.value_zat)
                    })?;
                }
                for m in &review.member_change_index_reviews {
                    w.nested(7, |w| {
                        w.uint(1, m.ordinal.into())?;
                        w.uint(2, m.unusual.into())
                    })?;
                }
                Ok(())
            })
        }
    })
}

#[cfg(test)]
pub(super) fn test_preimage(
    request: &SigningRoundRequest,
    members: &[(u32, SigningMemberRef<'_>)],
    review: &SigningRoundReview,
) -> Vec<u8> {
    let mut bytes = encode_review(
        request,
        members,
        review,
        vault_protocol::signing_limits::ACCOUNTED_REVIEW_BYTES,
    )
    .unwrap();
    std::mem::take(&mut *bytes)
}
