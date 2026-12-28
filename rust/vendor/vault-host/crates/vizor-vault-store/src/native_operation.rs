//! Privileged operation ownership for direct native custody adapters.
//!
//! This module does not authenticate the user. The mobile owner checks its
//! original deadline and native lifecycle, and a trusted platform adapter must
//! obtain the borrowed bytes through the approved protected key-access operation.
//! Neither this surface nor its lease is exposed through the Dart JSON bridge.

use std::collections::BTreeSet;

use vizor_vault_protocol::ReviewHash;
use vizor_vault_protocol::signing_round::{
    SigningRoundRequest, SigningRoundResponse, SigningRoundResponseItem,
};
use zeroize::Zeroize;
use zeroize::Zeroizing;

use crate::{
    native_vault::FreshVaultSigningContext, native_vault::VaultProcessViewingIdentity,
    native_vault::VaultSigningRoundFinishError, native_vault::VaultViewingIdentityBinding,
    signing_member::MemberError,
};
use vizor_vault_core::spend::SpendPolicy;

struct NativeLease([u8; 32]);

#[cfg(test)]
thread_local! {
    static NATIVE_LEASE_CLEANUP: std::cell::Cell<(usize, bool)> = const {
        std::cell::Cell::new((0, true))
    };
}

impl Drop for NativeLease {
    fn drop(&mut self) {
        self.0.zeroize();
        #[cfg(test)]
        NATIVE_LEASE_CLEANUP.with(|probe| {
            let (drops, erased) = probe.get();
            probe.set((drops + 1, erased && self.0.iter().all(|byte| *byte == 0)));
        });
    }
}

use vizor_vault_core::{
    round_validation::{
        ValidatedRound, prepare as prepare_round,
        recompute_candidate_review as compute_candidate_review,
    },
    signing_round_verification::{SigningMemberReview, SigningRoundLimits},
};
use vizor_vault_core::{
    signing_round_verification::SigningRoundPrepareError,
    signing_round_verification::SigningRoundProjectionError,
    signing_round_verification::SigningRoundResponseProjection,
    signing_round_verification::SigningRoundReview,
    signing_round_verification::SigningRoundReviewBinding,
};

#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundApprovalError {
    BindingMismatch,
    EntropyUnavailable,
}

#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundFinishError {
    LeaseMismatch,
    /// The seed does not own a Quantum-Safe key that an output claims.
    PqKeyNotOwned,
    IdentityMismatch,
    Revalidation,
    BindingMismatch,
    Signing,
    Protocol,
    ResourceLimit,
}

pub struct PreparedSigningRound {
    state: ValidatedRound,
    limits: SigningRoundLimits,
    #[cfg(test)]
    request: SigningRoundRequest,
    #[cfg(test)]
    revalidation_failure: Option<usize>,
    identity: VaultViewingIdentityBinding,
}

impl PreparedSigningRound {
    pub fn review(&self) -> &SigningRoundReview {
        self.state.review()
    }
    pub fn member_reviews(&self) -> impl ExactSizeIterator<Item = (u32, SigningMemberReview<'_>)> {
        self.state.member_reviews()
    }
    pub fn member_reviews_with_hashes(
        &self,
    ) -> impl ExactSizeIterator<Item = (u32, SigningMemberReview<'_>, ReviewHash)> + '_ {
        self.state
            .member_reviews()
            .zip(self.state.member_review_hashes())
            .map(|((ordinal, review), (_, hash))| (ordinal, review, hash))
    }
    pub fn response_projection(
        &self,
        fragment_data_bytes: usize,
    ) -> Result<SigningRoundResponseProjection, SigningRoundProjectionError> {
        self.state.response_projection(fragment_data_bytes)
    }

    /// Encodes exact validator-produced current-member reviews for the native
    /// review owner. The custody-free facade exposes only structured borrows.
    pub fn encode_member_review_payload(
        &self,
    ) -> Result<Zeroizing<Vec<u8>>, SigningRoundProjectionError> {
        use SigningRoundProjectionError::ResourceLimit;
        let count = self.state.members().len();
        let mut reviews = Vec::new();
        reviews
            .try_reserve_exact(count)
            .map_err(|_| ResourceLimit)?;
        // Keep each canonical review in a zeroizing owner, including on
        // failure, and size the complete envelope before writing any bytes.
        let mut size = 9usize;
        for (ordinal, member) in self.state.members() {
            let review = Zeroizing::new(
                member
                    .canonical_review_bytes()
                    .map_err(|_| SigningRoundProjectionError::Protocol)?,
            );
            size = size
                .checked_add(9)
                .and_then(|n| n.checked_add(review.len()))
                .filter(|n| *n <= self.limits.max_review_bytes())
                .ok_or(ResourceLimit)?;
            reviews.push((ordinal, member, review));
        }
        if size > self.limits.max_review_bytes() {
            return Err(ResourceLimit);
        }
        let mut encoded = Zeroizing::new(Vec::new());
        encoded.try_reserve_exact(size).map_err(|_| ResourceLimit)?;
        #[cfg(test)]
        let initial_capacity = encoded.capacity();
        encoded.extend_from_slice(b"SRVW\x02");
        encoded.extend_from_slice(
            &u32::try_from(count)
                .map_err(|_| ResourceLimit)?
                .to_be_bytes(),
        );
        for (ordinal, member, review) in reviews {
            encoded.extend_from_slice(&ordinal.to_be_bytes());
            encoded.push(match member.purpose() {
                vizor_vault_core::signing_round_verification::SigningPurpose::Payment => 0,
                vizor_vault_core::signing_round_verification::SigningPurpose::VotingDelegation => 1,
            });
            encoded.extend_from_slice(
                &u32::try_from(review.len())
                    .map_err(|_| SigningRoundProjectionError::ResourceLimit)?
                    .to_be_bytes(),
            );
            encoded.extend_from_slice(&review);
            #[cfg(test)]
            assert_eq!(encoded.capacity(), initial_capacity);
        }
        debug_assert_eq!(encoded.len(), size);
        Ok(encoded)
    }

    pub fn approve(
        self,
        observed: SigningRoundReviewBinding,
    ) -> Result<NativeSigningRoundOperation, SigningRoundApprovalError> {
        if observed != self.state.review().binding() {
            return Err(SigningRoundApprovalError::BindingMismatch);
        }
        let mut lease = NativeLease([0; 32]);
        for _ in 0..3 {
            getrandom::fill(&mut lease.0)
                .map_err(|_| SigningRoundApprovalError::EntropyUnavailable)?;
            if lease.0 != [0; 32] {
                return Ok(NativeSigningRoundOperation {
                    prepared: self,
                    lease,
                });
            }
        }
        Err(SigningRoundApprovalError::EntropyUnavailable)
    }
}

/// One approved native signing round. Completion remains behind
/// [`crate::native_vault::VaultMaterial`], which supplies freshly retrieved
/// selected material.
///
/// ```compile_fail
/// fn cannot_finish_with_host_seed(
///     operation: vizor_vault_store::native_operation::NativeSigningRoundOperation,
///     lease: &[u8; 32],
///     identity: &vizor_vault_store::native_vault::VaultProcessViewingIdentity,
///     seed: &[u8],
/// ) {
///     let _ = operation.finish(lease, identity, seed);
/// }
/// ```
pub struct NativeSigningRoundOperation {
    prepared: PreparedSigningRound,
    lease: NativeLease,
}

impl NativeSigningRoundOperation {
    pub fn lease_bytes(&self) -> &[u8; 32] {
        &self.lease.0
    }

    pub fn into_prepared(self) -> PreparedSigningRound {
        self.prepared
    }

    pub(crate) fn matches_lease(&self, candidate: &[u8; 32]) -> bool {
        self.lease.0 == *candidate
    }

    /// The caller has already matched the lease before deriving `context`.
    pub(crate) fn finish_with_context(
        self,
        authorized: Option<&VaultProcessViewingIdentity>,
        derive: impl FnOnce() -> Result<FreshVaultSigningContext, VaultSigningRoundFinishError>,
    ) -> Result<CompletedSigningRound, VaultSigningRoundFinishError> {
        let PreparedSigningRound {
            state,
            identity,
            limits: _,
            #[cfg(test)]
                request: _,
            #[cfg(test)]
            revalidation_failure,
        } = self.prepared;
        let (request, mut members, prepared_review, limits) = state.into_parts();
        // A single payment revalidates against its own immutable account.
        // Overlap that work with fresh custody derivation only after lease
        // acceptance. Neither seed nor spending keys enter the helper.
        let (mut context, checked) = if let Some(view) = authorized
            && view.binding() == &identity
            && matches!(members.as_slice(), [m] if m.as_payment().is_some())
            && let Some(permit) = vizor_vault_core::worker_budget::try_acquire()
        {
            let members = &mut members;
            std::thread::scope(|scope| {
                let job = std::thread::Builder::new().spawn_scoped(scope, move || {
                    let _permit = permit;
                    let member = members.pop().expect("single payment");
                    crate::signing_member::ExactPayment::check(member, view.signing_account())
                });
                let result = derive();
                let checked = job.ok().map(|job| job.join());
                result.map(|context| (context, checked))
            })?
        } else {
            (derive()?, None)
        };
        let finish = || -> Result<CompletedSigningRound, SigningRoundFinishError> {
            if &identity != context.identity().binding() {
                return Err(SigningRoundFinishError::IdentityMismatch);
            }
            let mut fresh = Vec::new();
            fresh
                .try_reserve_exact(request.children().len())
                .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
            // Complete every exact revalidation before rebuilding the review or
            // granting workers any access to prepared signing keys.
            if let Some(checked) = checked {
                fresh.push(
                    checked
                        .map_err(|_| SigningRoundFinishError::Revalidation)?
                        .and_then(|member| member.bind(&context))
                        .map_err(|error| {
                            map_member_finish_error(error, SigningRoundFinishError::Revalidation)
                        })?,
                );
            }
            ordered_members(members.len(), members, &mut fresh, |member| {
                crate::signing_member::revalidate(
                    member,
                    context.identity().signing_account(),
                    &context,
                )
                .map_err(|error| {
                    map_member_finish_error(error, SigningRoundFinishError::Revalidation)
                })
            })?;
            #[cfg(test)]
            if revalidation_failure.is_some_and(|ordinal| ordinal < fresh.len()) {
                return Err(SigningRoundFinishError::Revalidation);
            }
            #[cfg(test)]
            if SIGNING_ROUND_FINISH_RESOURCE_FAULT.with(|fault| fault.replace(false)) {
                return Err(SigningRoundFinishError::ResourceLimit);
            }
            let mut refs = Vec::new();
            refs.try_reserve_exact(fresh.len())
                .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
            for (child, member) in request.children().iter().zip(&fresh) {
                refs.push((child.ordinal(), member.as_ref()));
            }
            let review = compute_candidate_review(&request, &refs, &limits)
                .map_err(map_aggregate_finish_error)?;
            if review != prepared_review {
                return Err(SigningRoundFinishError::BindingMismatch);
            }
            let mut expected = Vec::new();
            expected
                .try_reserve_exact(fresh.len())
                .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
            for (child, member) in request.children().iter().zip(&fresh) {
                let mut coordinates = Vec::new();
                coordinates
                    .try_reserve_exact(member.as_ref().required_signatures().len())
                    .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
                for location in member.as_ref().required_signatures() {
                    coordinates.push((
                        vizor_vault_protocol::PoolId::from(location.pool),
                        location.action_index,
                    ));
                }
                expected.push((child.ordinal(), coordinates));
            }
            let has_bonsai = expected.iter().any(|(_, coords)| {
                coords
                    .iter()
                    .any(|(pool, _)| *pool == vizor_vault_protocol::PoolId::QuantumSafe)
            });
            let mut transparent_children = BTreeSet::new();
            let mut sapling_scopes = BTreeSet::new();
            for member in &fresh {
                member.collect_transparent_children(&mut transparent_children);
                member
                    .collect_sapling_scopes(&mut sapling_scopes)
                    .map_err(|error| {
                        map_member_finish_error(error, SigningRoundFinishError::Revalidation)
                    })?;
            }
            // Every claimed own Quantum-Safe key is derived from the seed before any
            // member signs. A false claim signs nothing.
            let mut pq_claims = Vec::new();
            for member in &fresh {
                member.collect_pq_own_key_claims(&mut pq_claims);
            }
            let proven = (!pq_claims.is_empty() || fresh.iter().any(|member| member.coin_funded()))
                .then(|| context.prove_pq_own_keys(&pq_claims))
                .transpose()
                .map_err(|error| match error {
                    vizor_vault_core::bonsai::PqError::NotOwned => {
                        SigningRoundFinishError::PqKeyNotOwned
                    }
                    _ => SigningRoundFinishError::Signing,
                })?;
            // Keep the results private until every child and coordinate has passed.
            let mut states = Vec::new();
            states
                .try_reserve_exact(fresh.len())
                .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
            for (ordinal, member) in fresh.into_iter().enumerate() {
                states.push(
                    member
                        .sign_coins(proven.as_ref(), &review, prepared_review.binding(), ordinal)
                        .map_err(|error| match error {
                            vizor_vault_core::bonsai::PqError::NotOwned => {
                                SigningRoundFinishError::PqKeyNotOwned
                            }
                            vizor_vault_core::bonsai::PqError::ReviewChanged => {
                                SigningRoundFinishError::BindingMismatch
                            }
                            _ => SigningRoundFinishError::Signing,
                        })?,
                );
            }
            let signing_keys = context
                .prepare_signing_keys(transparent_children, sapling_scopes)
                .map_err(|_| SigningRoundFinishError::Revalidation)?;
            let mut items = Vec::new();
            items
                .try_reserve_exact(states.len())
                .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
            sign_members(states, &signing_keys, &mut items)?;
            if items.len() != expected.len() {
                return Err(SigningRoundFinishError::BindingMismatch);
            }
            for ((_ordinal, expected), item) in expected.into_iter().zip(&items) {
                let actual = item.signatures();
                if actual.len() != expected.len()
                    || actual
                        .iter()
                        .zip(&expected)
                        .any(|(actual, expected)| (actual.pool, actual.action_index) != *expected)
                {
                    return Err(SigningRoundFinishError::BindingMismatch);
                }
            }
            let sapling_proof_keys = signing_keys
                .into_sapling_proof_keys(context.identity().signing_account().account_context())
                .map_err(|_| SigningRoundFinishError::Revalidation)?;
            let typed_response = SigningRoundResponse::new_for_pending(
                &request,
                ReviewHash::new(*review.binding().as_bytes()),
                items,
                sapling_proof_keys,
                has_bonsai,
            )
            .map_err(|_| SigningRoundFinishError::Protocol)?;
            let canonical_response = typed_response
                .encode_sensitive()
                .map_err(|_| SigningRoundFinishError::Protocol)?;
            Ok(CompletedSigningRound {
                typed_response,
                canonical_response,
            })
        };
        finish().map_err(VaultSigningRoundFinishError::Round)
    }
}

#[cfg(test)]
thread_local! {
    static SIGNING_ROUND_FINISH_RESOURCE_FAULT: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

#[cfg(test)]
fn fail_next_signing_round_finish_with_resource_limit() {
    SIGNING_ROUND_FINISH_RESOURCE_FAULT.with(|fault| fault.set(true));
}

/// A completed response without native publication authority.
///
pub struct CompletedSigningRound {
    typed_response: SigningRoundResponse,
    canonical_response: Zeroizing<Vec<u8>>,
}

pub struct CompletedSigningRoundResponse {
    typed_response: SigningRoundResponse,
    canonical_response: Zeroizing<Vec<u8>>,
}

impl CompletedSigningRoundResponse {
    pub fn response(&self) -> &SigningRoundResponse {
        &self.typed_response
    }

    pub fn canonical_response(&self) -> &[u8] {
        &self.canonical_response
    }
}

impl CompletedSigningRound {
    pub fn response(&self) -> &SigningRoundResponse {
        &self.typed_response
    }
    pub fn canonical_response(&self) -> &[u8] {
        &self.canonical_response
    }
    /// Transfers only the completed response; no continuation authority exists.
    pub fn into_response(self) -> CompletedSigningRoundResponse {
        CompletedSigningRoundResponse {
            typed_response: self.typed_response,
            canonical_response: self.canonical_response,
        }
    }

    #[cfg(feature = "test-authorization")]
    pub fn replace_response_for_test(
        mut self,
        typed_response: SigningRoundResponse,
    ) -> Result<Self, vizor_vault_protocol::Error> {
        self.canonical_response = typed_response.encode_sensitive()?;
        self.typed_response = typed_response;
        Ok(self)
    }
}

pub(crate) fn prepare_signing_request(
    identity: &VaultProcessViewingIdentity,
    policy: SpendPolicy,
    request: SigningRoundRequest,
    limits: SigningRoundLimits,
) -> Result<PreparedSigningRound, SigningRoundPrepareError> {
    #[cfg(test)]
    let test_request = request.clone();
    let state = prepare_round(identity.signing_account(), policy, request, limits)?;
    Ok(PreparedSigningRound {
        state,
        limits,
        identity: identity.binding().clone(),
        #[cfg(test)]
        request: test_request,
        #[cfg(test)]
        revalidation_failure: None,
    })
}

// All members and ownership claims have passed before dispatch. Workers borrow
// only the prepared keys. Join in request order, keeping partial results private.
fn sign_members(
    states: Vec<crate::signing_member::MemberSigningState>,
    keys: &crate::native_vault::PreparedOperationSigningKeys,
    items: &mut Vec<SigningRoundResponseItem>,
) -> Result<(), SigningRoundFinishError> {
    use crate::signing_member::MemberSigningState;
    let sign = |state| {
        let signatures = match state {
            MemberSigningState::Signed(signatures) => signatures,
            MemberSigningState::Pending(member) => {
                member
                    .sign(keys)
                    .map_err(|error| {
                        map_member_finish_error(error, SigningRoundFinishError::Signing)
                    })?
                    .signatures
            }
        };
        Ok(SigningRoundResponseItem::new(signatures))
    };
    let pending = states
        .iter()
        .filter(|state| matches!(state, MemberSigningState::Pending(_)))
        .count();
    ordered_members(pending, states, items, sign)
}

fn ordered_members<T: Send, R: Send>(
    pending: usize,
    states: Vec<T>,
    items: &mut Vec<R>,
    apply: impl Fn(T) -> Result<R, SigningRoundFinishError> + Sync,
) -> Result<(), SigningRoundFinishError> {
    let apply = &apply;
    if pending < 2 {
        for state in states {
            items.push(apply(state)?);
        }
        return Ok(());
    }
    let (mut permits, helpers) = vizor_vault_core::worker_budget::acquire_up_to(pending - 1);
    if helpers == 0 {
        for state in states {
            items.push(apply(state)?);
        }
        return Ok(());
    }
    let lanes = helpers + 1;
    std::thread::scope(|scope| {
        let width = states.len().div_ceil(lanes);
        let mut remaining = states.into_iter();
        let first: Vec<_> = remaining.by_ref().take(width).collect();
        let mut jobs = Vec::with_capacity(helpers);
        let mut slot = 0;
        while !remaining.as_slice().is_empty() {
            let batch: Vec<_> = remaining.by_ref().take(width).collect();
            let permit = permits[slot].take().expect("permit acquired per batch");
            slot += 1;
            jobs.push(
                std::thread::Builder::new()
                    .spawn_scoped(scope, move || {
                        let _permit = permit;
                        batch
                            .into_iter()
                            .map(apply)
                            .collect::<Result<Vec<_>, SigningRoundFinishError>>()
                    })
                    .map_err(|_| SigningRoundFinishError::ResourceLimit)?,
            );
        }
        for state in first {
            items.push(apply(state)?);
        }
        for job in jobs {
            items.extend(job.join().map_err(|_| SigningRoundFinishError::Signing)??);
        }
        Ok(())
    })
}

fn map_member_finish_error(
    error: MemberError,
    fallback: SigningRoundFinishError,
) -> SigningRoundFinishError {
    if error.is_resource() {
        SigningRoundFinishError::ResourceLimit
    } else {
        fallback
    }
}

fn map_aggregate_finish_error(error: SigningRoundPrepareError) -> SigningRoundFinishError {
    match error {
        SigningRoundPrepareError::ResourceLimit | SigningRoundPrepareError::Arithmetic => {
            SigningRoundFinishError::ResourceLimit
        }
        _ => SigningRoundFinishError::BindingMismatch,
    }
}

#[cfg(test)]
#[path = "native_operation/round_fixture_tests.rs"]
mod round_fixture_tests;

#[cfg(test)]
#[path = "native_operation/round_voting_tests.rs"]
mod round_voting_tests;

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn native_approval_lease_erases_its_actual_owner_on_drop() {
        let before = NATIVE_LEASE_CLEANUP.with(std::cell::Cell::get);
        drop(NativeLease([7; 32]));
        let after = NATIVE_LEASE_CLEANUP.with(std::cell::Cell::get);
        assert_eq!(after, (before.0 + 1, true));
    }
    use crate::native_vault::process_viewing_identity_from_raw_seed_for_test;
    use crate::test_support::load_fixture;
    use vizor_vault_core::signing_round_verification::SigningRoundPoolReview;
    use vizor_vault_core::{spend::SpendError, spend::SpendPolicy};
    use vizor_vault_protocol::{
        NetworkId,
        logical_manifest::LogicalOperationId,
        signing_round::{SigningRoundRequest, SigningRoundRequestChild},
    };

    fn round_limits() -> SigningRoundLimits {
        SigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 64).unwrap()
    }

    fn fixture_round(
        name: &str,
        nodes: usize,
        edges: usize,
    ) -> (crate::test_support::LoadedFixture, SigningRoundRequest) {
        let fixture = load_fixture(name, nodes, edges);
        let children = fixture
            .requests
            .iter()
            .enumerate()
            .map(|(ordinal, request)| {
                SigningRoundRequestChild::new(ordinal as u32, request.clone())
            })
            .collect::<Vec<_>>();
        let first = &fixture.requests[0];
        let request = SigningRoundRequest::new(
            fixture.operation_id,
            first.network,
            first.account_commitment,
            children,
        )
        .unwrap();
        (fixture, request)
    }

    fn partition_request(
        fixture: &crate::test_support::LoadedFixture,
        start: usize,
        end: usize,
    ) -> SigningRoundRequest {
        let first = &fixture.requests[start];
        let mut id = *fixture.operation_id.as_bytes();
        id[0] ^= start as u8;
        SigningRoundRequest::new(
            LogicalOperationId::new(id),
            first.network,
            first.account_commitment,
            fixture.requests[start..end]
                .iter()
                .enumerate()
                .map(|(ordinal, r)| SigningRoundRequestChild::new(ordinal as u32, r.clone()))
                .collect(),
        )
        .unwrap()
    }

    fn assert_shared_prepared_equivalent(
        native: &PreparedSigningRound,
        pure: &vizor_vault_core::signing_round_verification::PreparedCustodyFreeRound,
    ) {
        assert_eq!(native.review(), pure.review());
        assert_eq!(
            native.response_projection(400).unwrap(),
            pure.response_projection(400).unwrap()
        );
        assert_eq!(
            native.member_reviews().collect::<Vec<_>>(),
            pure.member_reviews().collect::<Vec<_>>()
        );
        assert_eq!(
            native.state.member_review_hashes().collect::<Vec<_>>(),
            pure.member_review_hashes().collect::<Vec<_>>()
        );
    }

    #[test]
    fn shared_verifier_matches_native_round_zero() {
        let (_fixture, request) = fixture_round("direct-canonical", 1, 0);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        let native = identity
            .prepare_signing_request(policy, request.clone(), round_limits())
            .unwrap();
        let pure = vizor_vault_core::signing_round_verification::prepare_request(
            identity.signing_account(),
            policy,
            request,
            round_limits(),
        )
        .unwrap();
        assert_shared_prepared_equivalent(&native, &pure);
    }

    #[test]
    fn shared_verifier_matches_native_independent_partition_without_prior_response() {
        let fixture = load_fixture("consolidation", 3, 2);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        // Verify the second partition first. No previous review or response is supplied.
        for (start, end) in [(1, 3), (0, 1)] {
            let request = partition_request(&fixture, start, end);
            let native = identity
                .prepare_signing_request(policy, request.clone(), round_limits())
                .unwrap();
            let pure = vizor_vault_core::signing_round_verification::prepare_request(
                identity.signing_account(),
                policy,
                request,
                round_limits(),
            )
            .unwrap();
            assert_shared_prepared_equivalent(&native, &pure);
        }
    }

    #[test]
    fn signing_round_zero_prepares_reviews_for_raw_sdk_fixture() {
        let (_fixture, request) = fixture_round("direct-canonical", 1, 0);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let prepared = identity
            .prepare_signing_request(
                SpendPolicy::provisional(NetworkId::Testnet),
                request,
                round_limits(),
            )
            .unwrap();
        assert_eq!(
            prepared
                .member_reviews()
                .map(|(ordinal, review)| (ordinal, review.payment().expect("payment fixture")))
                .len(),
            1
        );
        assert_eq!(prepared.review().pools().len(), 3);
        assert_ne!(prepared.review().binding().as_bytes(), &[0; 32]);
    }

    #[test]
    fn signing_round_preserves_resource_classification() {
        for error in [SpendError::ResourceReviewBytes, SpendError::ResourceAddress] {
            assert_eq!(
                map_member_finish_error(
                    MemberError::Spend(error),
                    SigningRoundFinishError::Revalidation,
                ),
                SigningRoundFinishError::ResourceLimit
            );
        }
        assert_eq!(
            map_aggregate_finish_error(SigningRoundPrepareError::ResourceLimit),
            SigningRoundFinishError::ResourceLimit
        );
        assert_eq!(
            map_aggregate_finish_error(SigningRoundPrepareError::Arithmetic),
            SigningRoundFinishError::ResourceLimit
        );
        assert_eq!(
            map_member_finish_error(
                MemberError::Spend(SpendError::SeedMismatch),
                SigningRoundFinishError::Revalidation,
            ),
            SigningRoundFinishError::Revalidation
        );
    }

    // The producer vectors use a public raw seed, not a native Vault backup.
    // Check each independent approval and its actual member signatures without
    // making any claim about Wallet scheduling or native key retrieval.
    #[test]
    fn private_migration_fixture_rounds_sign_and_verify_independently() {
        let seed = [0; 32];
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &seed).unwrap();
        let limits = SigningRoundLimits::for_signing_request().unwrap();
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        for (name, count, ends) in [
            ("direct-canonical", 1, &[1][..]),
            ("consolidation", 3, &[1, 3]),
            ("fanout", 15, &[1, 8, 15]),
            ("multi-stage", 61, &[2, 4, 12, 24, 36, 48, 60, 61]),
        ] {
            let mut fixture = load_fixture(name, count, count - 1);
            let mut members = std::mem::take(&mut fixture.validated).into_iter();
            let mut start = 0;
            for &end in ends {
                let request = partition_request(&fixture, start, end);
                let request = SigningRoundRequest::decode(&request.encode().unwrap()).unwrap();
                let native = identity
                    .prepare_signing_request(policy, request.clone(), limits)
                    .unwrap();
                let pure = vizor_vault_core::signing_round_verification::prepare_request(
                    identity.signing_account(),
                    policy,
                    request.clone(),
                    limits,
                )
                .unwrap();
                assert_shared_prepared_equivalent(&native, &pure);
                let binding = native.review().binding();
                let _approval = native.approve(binding).unwrap();
                let items = members
                    .by_ref()
                    .take(end - start)
                    .map(|member| {
                        let signed = crate::spend::sign_fixture_member(member, &seed).unwrap();
                        SigningRoundResponseItem::new(signed.signatures)
                    })
                    .collect();
                let response = SigningRoundResponse::new(
                    &request,
                    ReviewHash::new(*binding.as_bytes()),
                    items,
                )
                .unwrap();
                pure.verify_response(&response.encode().unwrap()).unwrap();
                start = end;
            }
            assert_eq!(start, count);
            assert!(members.next().is_none());
        }
    }

    #[test]
    fn signing_requests_keep_only_current_graph_and_local_ordinals() {
        let fixture = load_fixture("multi-stage", 61, 60);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        let mut bindings = std::collections::BTreeSet::new();
        for (start, end) in [
            (0, 2),
            (2, 4),
            (4, 12),
            (12, 24),
            (24, 36),
            (36, 48),
            (48, 60),
            (60, 61),
        ] {
            let request = partition_request(&fixture, start, end);
            let prepared = identity
                .prepare_signing_request(policy, request.clone(), round_limits())
                .unwrap();
            assert_eq!(
                prepared
                    .member_reviews()
                    .map(|(ordinal, _)| ordinal)
                    .collect::<Vec<_>>(),
                (0..(end - start) as u32).collect::<Vec<_>>()
            );
            let expected = crate::test_support::derive_edges(
                &fixture.validated[start..end].iter().collect::<Vec<_>>(),
            );
            assert_eq!(
                prepared
                    .review()
                    .verified_intermediates()
                    .iter()
                    .map(|i| (i.parent_ordinal(), i.pool(), i.action_index()))
                    .collect::<Vec<_>>(),
                expected.iter().map(|e| (e.0, e.1, e.2)).collect::<Vec<_>>()
            );
            assert_eq!(
                prepared.review().fee_zat(),
                fixture.validated[start..end]
                    .iter()
                    .map(|m| m.review().fee_zat)
                    .sum::<u64>()
            );
            assert_eq!(
                prepared
                    .review()
                    .pools()
                    .iter()
                    .map(SigningRoundPoolReview::net_zat)
                    .sum::<i128>(),
                i128::from(prepared.review().total_leaving_zat())
            );
            let binding = prepared.review().binding();
            assert!(bindings.insert(*binding.as_bytes()));
            let replay = identity
                .prepare_signing_request(policy, request, round_limits())
                .unwrap();
            assert_eq!(replay.review(), prepared.review());
        }
    }

    #[test]
    fn signing_request_rejects_known_resource_overages_before_signing() {
        let (_, request) = fixture_round("direct-canonical", 1, 0);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        // This public transaction requires only one signature, so a signature
        // bound of one is admissible. A one-byte review cannot carry Hreview.
        let too_small = SigningRoundLimits::new(1, 4096, 1, 1, 1).unwrap();
        assert!(matches!(
            identity.prepare_signing_request(
                SpendPolicy::provisional(NetworkId::Testnet),
                request,
                too_small
            ),
            Err(SigningRoundPrepareError::ResourceLimit)
        ));
    }

    // Search the actual admission boundary, independently of its internal accounting formula.
    pub(super) fn assert_review_byte_boundary(
        identity: &VaultProcessViewingIdentity,
        request: &SigningRoundRequest,
        upper: usize,
    ) {
        let policy = SpendPolicy::provisional(request.network());
        let admits = |bytes| {
            identity.prepare_signing_request(
                policy,
                request.clone(),
                SigningRoundLimits::new(64, 4096, 96, bytes, 64).unwrap(),
            )
        };
        assert!(admits(upper).is_ok());
        let (mut low, mut high) = (1, upper);
        while low < high {
            let mid = low + (high - low) / 2;
            match admits(mid) {
                Ok(_) => high = mid,
                Err(SigningRoundPrepareError::ResourceLimit) => low = mid + 1,
                Err(error) => panic!("unexpected admission classification: {error:?}"),
            }
        }
        assert!(low > 1);
        assert!(admits(low).is_ok());
        assert!(matches!(
            admits(low - 1),
            Err(SigningRoundPrepareError::ResourceLimit)
        ));
    }

    #[test]
    fn signing_round_resource_limits_accept_exact_and_reject_one_less() {
        let (_fixture, request) = fixture_round("consolidation", 3, 2);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let prepared = identity
            .prepare_signing_request(
                SpendPolicy::provisional(NetworkId::Testnet),
                request.clone(),
                round_limits(),
            )
            .unwrap();
        let (_, validated, _, _) = prepared.state.into_parts();
        let members = validated.len();
        let facts = validated
            .iter()
            .map(|member| {
                let facts = member.as_payment().unwrap().verified_facts();
                facts.shielded_inputs().len()
                    + facts.shielded_outputs().len()
                    + facts.transparent_inputs().len()
                    + facts.transparent_outputs().len()
            })
            .sum::<usize>();
        let signatures = validated
            .iter()
            .map(|member| member.required_signatures().len())
            .sum::<usize>();
        let review_bytes = 8 * 1024 * 1024;
        assert_review_byte_boundary(&identity, &request, review_bytes);
        let exact =
            || SigningRoundLimits::new(members, facts, signatures, review_bytes, members).unwrap();
        assert!(
            identity
                .prepare_signing_request(
                    SpendPolicy::provisional(NetworkId::Testnet),
                    request.clone(),
                    exact(),
                )
                .is_ok()
        );
        for limits in [
            SigningRoundLimits::new(members - 1, facts, signatures, review_bytes, members).unwrap(),
            SigningRoundLimits::new(members, facts - 1, signatures, review_bytes, members).unwrap(),
            SigningRoundLimits::new(members, facts, signatures - 1, review_bytes, members).unwrap(),
            SigningRoundLimits::new(members, facts, signatures, review_bytes, members - 1).unwrap(),
        ] {
            assert!(matches!(
                identity.prepare_signing_request(
                    SpendPolicy::provisional(NetworkId::Testnet),
                    request.clone(),
                    limits,
                ),
                Err(SigningRoundPrepareError::ResourceLimit)
            ));
        }
    }

    #[test]
    fn shared_verifier_rejects_unobserved_binding_before_signing() {
        let (_fixture, request) = fixture_round("direct-canonical", 1, 0);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let prepared = identity
            .prepare_signing_request(
                SpendPolicy::provisional(NetworkId::Testnet),
                request,
                round_limits(),
            )
            .unwrap();
        let (_, different) = fixture_round("consolidation", 3, 2);
        let wrong = identity
            .prepare_signing_request(
                SpendPolicy::provisional(NetworkId::Testnet),
                different,
                round_limits(),
            )
            .unwrap()
            .review()
            .binding();
        assert!(matches!(
            prepared.approve(wrong),
            Err(SigningRoundApprovalError::BindingMismatch)
        ));
    }
}
