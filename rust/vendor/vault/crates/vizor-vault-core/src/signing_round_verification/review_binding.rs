//! Canonical independent review preimage. The shared encoder measures before
//! streaming to the hash. Tests can also collect the exact preimage.
use super::*;
use vizor_vault_protocol::protobuf;

pub(super) fn independent_review_binding(
    request: &SigningRoundRequest,
    members: &[(u32, SigningMemberRef<'_>)],
    review: &SigningRoundReview,
    bound: usize,
) -> Result<SigningRoundReviewBinding, SigningRoundPrepareError> {
    let hash = protobuf::sha256(
        vizor_vault_protocol::hash_domains::INDEPENDENT_REVIEW,
        bound,
        |w| write_review(w, request, members, review),
    )
    .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    Ok(SigningRoundReviewBinding(hash))
}

fn write_review(
    w: &mut protobuf::Writer<'_>,
    request: &SigningRoundRequest,
    members: &[(u32, SigningMemberRef<'_>)],
    review: &SigningRoundReview,
) -> Result<(), vizor_vault_protocol::Error> {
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
                use std::io::Write;
                let mut net = zeroize::Zeroizing::new([0u8; 40]);
                let mut remaining = &mut net[..];
                write!(remaining, "{}", p.net_zat)
                    .map_err(|_| vizor_vault_protocol::Error::ResourceLimit)?;
                let len = 40 - remaining.len();
                w.nested(5, |w| {
                    w.uint(1, p.pool as u64)?;
                    w.uint(2, p.input_zat)?;
                    w.uint(3, p.owned_output_zat)?;
                    w.uint(4, p.external_output_zat)?;
                    w.bytes(5, &net[..len])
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
}

#[cfg(test)]
pub(super) fn test_preimage(
    request: &SigningRoundRequest,
    members: &[(u32, SigningMemberRef<'_>)],
    review: &SigningRoundReview,
) -> Vec<u8> {
    let mut bytes = protobuf::encode(
        vizor_vault_protocol::signing_limits::ACCOUNTED_REVIEW_BYTES,
        |w| write_review(w, request, members, review),
    )
    .unwrap();
    std::mem::take(&mut *bytes)
}
