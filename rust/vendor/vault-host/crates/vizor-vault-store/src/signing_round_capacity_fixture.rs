//! Public synthetic signing-round response shapes for cross-crate capacity tests.
//!
//! Available only with the existing test-authorization feature.

use vizor_vault_protocol::{
    AccountCommitment, ActionSignature, NetworkId, PoolId, RequestId, ReviewHash,
    SaplingProofKeyScope, ScopedSaplingProofKey, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_limits,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem,
    },
};

const PUBLIC_SIGNER_PCZT: &[u8] = include_bytes!(
    "../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/members/000-signer.pczt"
);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SigningRoundCapacityShape {
    LowIndices,
    HighIndices,
    WiderIndices,
    MaximumResponse,
}

pub struct SigningRoundCapacityFixture {
    pub request: SigningRoundRequest,
    pub response: SigningRoundResponse,
}

/// Builds distinct constructor-validated children with synthetic signatures:
/// forty children with 96 signatures, or the widest response the member and
/// signature caps admit.
pub fn signing_round_capacity_fixture(
    shape: SigningRoundCapacityShape,
) -> SigningRoundCapacityFixture {
    let maximum = shape == SigningRoundCapacityShape::MaximumResponse;
    let (members, signatures) = if maximum {
        (signing_limits::MEMBERS, signing_limits::SIGNATURES)
    } else {
        (40, 96)
    };

    let account = AccountCommitment::new([0x22; 32]);
    let requests = (0..members)
        .map(|ordinal| {
            let marker = u8::try_from(ordinal).expect("capacity ordinal") + 1;
            SigningRequest::new(
                RequestId::new([marker; 32]),
                NetworkId::Testnet,
                account,
                PUBLIC_SIGNER_PCZT.to_vec(),
            )
            .expect("public signer PCZT")
        })
        .collect::<Vec<_>>();
    let children = requests
        .iter()
        .enumerate()
        .map(|(ordinal, request)| {
            SigningRoundRequestChild::new(
                u32::try_from(ordinal).expect("capacity ordinal"),
                request.clone(),
            )
        })
        .collect();
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0x31; 32]),
        NetworkId::Testnet,
        account,
        children,
    )
    .expect("capacity round request");

    let items = requests
        .iter()
        .enumerate()
        .map(|(ordinal, _request)| {
            // Every member has at least two signatures, so all member lengths
            // use two-byte varints even at the maximum admitted member count.
            let count = signatures / members + usize::from(ordinal < signatures % members);
            let signatures = (0..count)
                .map(|local| {
                    let (pool, action_index) = match shape {
                        SigningRoundCapacityShape::MaximumResponse => (PoolId::Sapling, local),
                        SigningRoundCapacityShape::LowIndices => (PoolId::Orchard, local),
                        SigningRoundCapacityShape::HighIndices => (PoolId::Orchard, 128 + local),
                        SigningRoundCapacityShape::WiderIndices => (
                            PoolId::Orchard,
                            usize::try_from(u32::MAX).expect("u32 action index")
                                - (count - local - 1),
                        ),
                    };
                    ActionSignature {
                        pool,
                        action_index: u32::try_from(action_index).expect("capacity action index"),
                        signature: [0x5a; 64].into(),
                    }
                })
                .collect();
            SigningRoundResponseItem::new(signatures)
        })
        .collect();
    let keys = if maximum {
        [
            SaplingProofKeyScope::External,
            SaplingProofKeyScope::Internal,
        ]
        .into_iter()
        .map(|scope| {
            ScopedSaplingProofKey::from_bytes(scope, &[0x5b; 64]).expect("proof-key length")
        })
        .collect()
    } else {
        Vec::new()
    };
    let response = SigningRoundResponse::new_with_sapling_proof_keys(
        &request,
        ReviewHash::new([0x71; 32]),
        items,
        keys,
    )
    .expect("capacity round response");
    SigningRoundCapacityFixture { request, response }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builder_uses_distinct_constructor_validated_children() {
        let fixture = signing_round_capacity_fixture(SigningRoundCapacityShape::LowIndices);
        assert_eq!(fixture.request.children().len(), 40);
        assert_eq!(fixture.response.children().len(), 40);
        assert_eq!(
            fixture
                .response
                .children()
                .iter()
                .map(|child| child.signatures().len())
                .sum::<usize>(),
            96
        );
        let mut ids = fixture
            .request
            .children()
            .iter()
            .map(|child| *child.request().request_id.as_bytes())
            .collect::<Vec<_>>();
        ids.sort_unstable();
        ids.dedup();
        assert_eq!(ids.len(), 40);
    }
}
