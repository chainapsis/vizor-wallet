//! Custody-free verification for canonical signing rounds.
//!
//! This facade validates exact Compact signing requests and response
//! cryptography. It grants no native approval, signing, original-PCZT
//! application, producer-completion, or publication authority.

use zeroize::Zeroize;
mod coin_edges;
mod review_binding;
use review_binding::independent_review_binding;

use vizor_vault_protocol::{
    ActionSignature, MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES, PoolId, QrFrameEncoder, ReviewHash,
    SigningResponse,
    signing_round::{SigningRoundRequest, SigningRoundResponse, SigningRoundResponseItem},
};

struct BoundMemberResponse(SigningResponse);
impl Drop for BoundMemberResponse {
    fn drop(&mut self) {
        for signature in &mut self.0.signatures {
            signature.signature.zeroize();
        }
    }
}

pub use crate::signing_member::{SigningMemberReview, SigningPurpose};
use crate::{
    governance::prefix::validate_voting_request,
    round_validation::ValidatedMember,
    signing_account::SigningAccountContext,
    signing_member::{MemberError, SigningMemberRef},
    spend::{OutputRole, ReviewPool, SpendError, SpendPolicy, distant_transparent_address},
    transparent_inputs::TransparentOutputClassification,
    verified_graph::{
        EdgeCoordinate, GraphCheckError, OrderedValidatedMember, VerifiedGraphFacts,
        check_verified_request,
    },
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SigningRoundLimitError {
    Zero,
}

/// Explicit caller-supplied bounds for one verified round. This type has no
/// defaults and is not a product, wire, or persistence policy.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundLimits {
    pub(crate) max_members: usize,
    pub(crate) max_facts: usize,
    pub(crate) max_signatures: usize,
    pub(crate) max_review_bytes: usize,
    pub(crate) max_response_items: usize,
}

impl SigningRoundLimits {
    /// Explicit policy shared by the Vault adapter and online SDK callers.
    pub fn for_signing_request() -> Result<Self, SigningRoundLimitError> {
        use vizor_vault_protocol::signing_limits as limits;
        Self::new(
            limits::MEMBERS,
            limits::FACTS,
            limits::SIGNATURES,
            limits::ACCOUNTED_REVIEW_BYTES,
            limits::MEMBERS,
        )
    }

    pub fn max_review_bytes(&self) -> usize {
        self.max_review_bytes
    }

    pub fn new(
        max_members: usize,
        max_facts: usize,
        max_signatures: usize,
        max_review_bytes: usize,
        max_response_items: usize,
    ) -> Result<Self, SigningRoundLimitError> {
        if [
            max_members,
            max_facts,
            max_signatures,
            max_review_bytes,
            max_response_items,
        ]
        .contains(&0)
        {
            return Err(SigningRoundLimitError::Zero);
        }
        Ok(Self {
            max_members,
            max_facts,
            max_signatures,
            max_review_bytes,
            max_response_items,
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundReviewBinding(pub(crate) [u8; 32]);

impl SigningRoundReviewBinding {
    pub const fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundPoolReview {
    pool: PoolId,
    input_zat: u64,
    owned_output_zat: u64,
    external_output_zat: u64,
    net_zat: i128,
}

impl SigningRoundPoolReview {
    pub const fn pool(&self) -> PoolId {
        self.pool
    }
    pub const fn input_zat(&self) -> u64 {
        self.input_zat
    }
    pub const fn owned_output_zat(&self) -> u64 {
        self.owned_output_zat
    }
    pub const fn external_output_zat(&self) -> u64 {
        self.external_output_zat
    }
    pub const fn net_zat(&self) -> i128 {
        self.net_zat
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundVerifiedIntermediate {
    parent_ordinal: u32,
    pool: PoolId,
    action_index: u32,
    value_zat: u64,
}

impl SigningRoundVerifiedIntermediate {
    /// A two-leg payment has exactly one possible parent, at ordinal zero.
    pub fn linked_transparent(
        parent: &crate::transparent_inputs::TransparentDependency<'_>,
        txid: [u8; 32],
        index: u32,
        value_zat: u64,
        pubkey: &[u8; 33],
    ) -> Option<Self> {
        parent
            .spent_by(txid, index, value_zat, pubkey)
            .then_some(Self {
                parent_ordinal: 0,
                pool: PoolId::Transparent,
                action_index: parent.index,
                value_zat,
            })
    }

    pub const fn parent_ordinal(&self) -> u32 {
        self.parent_ordinal
    }
    pub const fn pool(&self) -> PoolId {
        self.pool
    }
    pub const fn action_index(&self) -> u32 {
        self.action_index
    }
    pub const fn value_zat(&self) -> u64 {
        self.value_zat
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct SigningRoundReview {
    // Populated only after graph checks and Hreview construction. These hashes
    // are already part of Hreview and are never serialized a second time.
    payment_hashes: Vec<ReviewHash>,
    pub(crate) binding: SigningRoundReviewBinding,
    pools: Vec<SigningRoundPoolReview>,
    verified_intermediates: Vec<SigningRoundVerifiedIntermediate>,
    member_change_index_reviews: Vec<SigningRoundMemberChangeIndexReview>,
    fee_zat: u64,
    fee_above_standard: bool,
    change_index_unusual: bool,
    total_leaving_zat: u64,
    voting: Option<SigningRoundVotingReview>,
}

/// Graph-context review fact for one payment member.
///
/// Unlike the member's transaction-local review candidate, this flag is false
/// when the unusual Internal-scope output is consumed anywhere in the verified
/// current request.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundMemberChangeIndexReview {
    ordinal: u32,
    unusual: bool,
}

impl SigningRoundMemberChangeIndexReview {
    /// Constructs a frozen projection fact. Production instances are created
    /// by `aggregate_review`; this constructor also lets strict adapter tests
    /// exercise the exact cross-crate DTO without fabricating graph state.
    pub const fn new(ordinal: u32, unusual: bool) -> Self {
        Self { ordinal, unusual }
    }

    pub const fn ordinal(&self) -> u32 {
        self.ordinal
    }

    pub const fn unusual(&self) -> bool {
        self.unusual
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct SigningRoundVotingReview {
    pub round_id: [u8; 32],
    pub round_name: String,
    pub snapshot_height: u32,
    pub hotkey_address: String,
    pub hotkey_receiver: [u8; 43],
    pub raw_amount_zat: u64,
    pub delegated_amount_zat: u64,
    pub ballot_count: u64,
}

/// One member hash from a graph-checked round, matched to the observed approval.
pub struct ApprovedPaymentMember(pub(crate) ReviewHash);

impl SigningRoundReview {
    pub fn approved_payment_member(
        &self,
        approved: SigningRoundReviewBinding,
        ordinal: usize,
    ) -> Result<ApprovedPaymentMember, crate::bonsai::PqError> {
        if self.binding != approved {
            return Err(crate::bonsai::PqError::ReviewChanged);
        }
        self.payment_hashes
            .get(ordinal)
            .copied()
            .map(ApprovedPaymentMember)
            .ok_or(crate::bonsai::PqError::ReviewChanged)
    }

    pub fn purpose(&self) -> SigningPurpose {
        if self.voting.is_some() {
            SigningPurpose::VotingDelegation
        } else {
            SigningPurpose::Payment
        }
    }
    pub fn voting_delegation(&self) -> Option<&SigningRoundVotingReview> {
        self.voting.as_ref()
    }
    pub const fn binding(&self) -> SigningRoundReviewBinding {
        self.binding
    }
    pub fn pools(&self) -> &[SigningRoundPoolReview] {
        &self.pools
    }
    pub fn verified_intermediates(&self) -> &[SigningRoundVerifiedIntermediate] {
        &self.verified_intermediates
    }
    pub fn member_change_index_reviews(&self) -> &[SigningRoundMemberChangeIndexReview] {
        &self.member_change_index_reviews
    }
    pub const fn fee_zat(&self) -> u64 {
        self.fee_zat
    }
    pub const fn fee_above_standard(&self) -> bool {
        self.fee_above_standard
    }
    pub const fn change_index_unusual(&self) -> bool {
        self.change_index_unusual
    }
    pub const fn total_leaving_zat(&self) -> u64 {
        self.total_leaving_zat
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundPrepareError {
    /// The request is for another account, or uses its funds or keys.
    Binding,
    /// A transaction in the request is incomplete or invalid.
    InvalidTransaction(crate::spend::SpendError),
    MixedPurpose,
    /// A voting delegation is invalid, or a member cannot be told apart as a payment
    /// or a delegation.
    Validation,
    UnsupportedConsensusBranch,
    ConsensusBranchExpiry,
    ExpiryOutOfRange,
    NetworkMismatch,
    UnsupportedSapling,
    ExternalSaplingRecipient,
    SaplingNewFunds,
    OrchardInflow,
    Graph,
    Conservation,
    ResourceLimit,
    Arithmetic,
}

#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundProjectionError {
    ResourceLimit,
    Protocol,
}

#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundVerificationError {
    Protocol,
    Binding,
    Coordinates,
    Signature,
    ResourceLimit,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundResponseProjection {
    limit: vizor_vault_protocol::ResponseLimit,
    canonical_bytes: usize,
    fragment_count: usize,
}

impl SigningRoundResponseProjection {
    pub const fn limit(&self) -> vizor_vault_protocol::ResponseLimit {
        self.limit
    }
    pub const fn canonical_bytes(&self) -> usize {
        self.canonical_bytes
    }
    pub const fn fragment_count(&self) -> usize {
        self.fragment_count
    }
}

pub(crate) struct PreparedRoundState {
    pub(crate) request: SigningRoundRequest,
    pub(crate) members: Vec<ValidatedMember>,
    pub(crate) review: SigningRoundReview,
    pub(crate) limits: SigningRoundLimits,
}

/// Exact validated Compact request state without signing authority.
pub struct PreparedCustodyFreeRound {
    pub(crate) state: PreparedRoundState,
}

impl PreparedCustodyFreeRound {
    /// Choose response admission from the verified pending members before scanning.
    pub fn requires_bonsai(&self) -> bool {
        self.state.requires_bonsai()
    }

    pub fn review(&self) -> &SigningRoundReview {
        &self.state.review
    }
    pub fn member_reviews(&self) -> impl ExactSizeIterator<Item = (u32, SigningMemberReview<'_>)> {
        self.state.member_reviews()
    }
    /// Returns the already-validated member review hashes in canonical member
    /// order. These request-bound facts carry no signing or publication
    /// authority.
    pub fn member_review_hashes(&self) -> impl ExactSizeIterator<Item = (u32, ReviewHash)> + '_ {
        self.state
            .members
            .iter()
            .zip(self.state.request.children())
            .map(|(member, child)| (child.ordinal(), *member.review_hash()))
    }
    pub fn response_projection(
        &self,
        fragment_data_bytes: usize,
    ) -> Result<SigningRoundResponseProjection, SigningRoundProjectionError> {
        self.state.response_projection(fragment_data_bytes)
    }
    pub fn verify_response(
        self,
        canonical_response: &[u8],
    ) -> Result<VerifiedCustodyFreeRound, SigningRoundVerificationError> {
        self.state.verify_response(canonical_response)
    }
}

/// A response verified for the exact retained Compact request and graph state.
/// This is not producer-original completion or native publication authority.
pub struct VerifiedCustodyFreeRound {
    response: SigningRoundResponse,
}

impl VerifiedCustodyFreeRound {
    pub fn response(&self) -> &SigningRoundResponse {
        &self.response
    }
    pub fn into_response(self) -> SigningRoundResponse {
        self.response
    }
}

/// Validates one independent request, with no prior or future signing state.
pub fn prepare_request(
    context: &SigningAccountContext,
    policy: SpendPolicy,
    request: SigningRoundRequest,
    limits: SigningRoundLimits,
) -> Result<PreparedCustodyFreeRound, SigningRoundPrepareError> {
    prepare_round(context, policy, request, limits, true)
        .map(|state| PreparedCustodyFreeRound { state })
}

pub(crate) fn prepare_round(
    context: &SigningAccountContext,
    policy: SpendPolicy,
    request: SigningRoundRequest,
    limits: SigningRoundLimits,
    custody_free: bool,
) -> Result<PreparedRoundState, SigningRoundPrepareError> {
    if request.network() != policy.network || request.network() != context.account_export().network
    {
        return Err(SigningRoundPrepareError::NetworkMismatch);
    }
    if request.account_commitment() != context.account_export().account_commitment {
        return Err(SigningRoundPrepareError::Binding);
    }
    if request.children().len() > limits.max_members
        || request.children().len() > limits.max_response_items
    {
        return Err(SigningRoundPrepareError::ResourceLimit);
    }
    let mut members = Vec::new();
    members
        .try_reserve_exact(request.children().len())
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    // Keep at most one resolved legacy PCZT, never in the signing owner.
    // A multi-member request must not multiply the retained memory budget.
    if let [child] = request.children()
        && custody_free
    {
        members.push(
            ValidatedMember::validate_for(
                context,
                policy,
                child.request(),
                crate::spend::ValidationTarget::Response,
            )
            .map_err(map_member_prepare_error)?,
        );
    } else {
        // At most two members in flight, each with at most three action
        // helpers. Keep large members serial to bound concurrent scratch.
        // Join before inspecting errors so wire order always wins.
        let validate = |child: &vizor_vault_protocol::signing_round::SigningRoundRequestChild| {
            ValidatedMember::validate(context, policy, child.request())
                .map_err(map_member_prepare_error)
        };
        for pair in request.children().chunks(2) {
            if let [first, second] = pair
                && pair
                    .iter()
                    .all(|child| child.request().pczt().len() <= 2048)
                && let Some(permit) = crate::worker_budget::try_acquire()
            {
                let (a, b) = std::thread::scope(|scope| {
                    let job = std::thread::Builder::new().spawn_scoped(scope, move || {
                        let _permit = permit;
                        validate(second)
                    });
                    let a = validate(first);
                    let b = match job {
                        Ok(job) => job
                            .join()
                            .unwrap_or(Err(SigningRoundPrepareError::Validation)),
                        Err(_) => validate(second),
                    };
                    (a, b)
                });
                members.push(a?);
                members.push(b?);
            } else {
                for child in pair {
                    members.push(validate(child)?);
                }
            }
        }
    }
    let fact_count = members
        .iter()
        .try_fold(0usize, |sum, member| sum.checked_add(member.fact_count()?))
        .ok_or(SigningRoundPrepareError::Arithmetic)?;
    let signature_count = members
        .iter()
        .try_fold(0usize, |sum, member| {
            sum.checked_add(member.required_signatures().len())
        })
        .ok_or(SigningRoundPrepareError::Arithmetic)?;
    if fact_count > limits.max_facts || !signature_count_fits(signature_count, &limits) {
        return Err(SigningRoundPrepareError::ResourceLimit);
    }
    if member_resource_bytes(&members)? > limits.max_review_bytes {
        return Err(SigningRoundPrepareError::ResourceLimit);
    }
    let review = if let ([child], [member]) = (request.children(), members.as_slice()) {
        compute_candidate_review(
            &request,
            &[(child.ordinal(), SigningMemberRef::from(member))],
            &limits,
        )?
    } else {
        let mut refs = Vec::new();
        refs.try_reserve_exact(members.len())
            .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
        for (child, validated) in request.children().iter().zip(&members) {
            refs.push((child.ordinal(), SigningMemberRef::from(validated)));
        }
        compute_candidate_review(&request, &refs, &limits)?
    };
    Ok(PreparedRoundState {
        request,
        members,
        review,
        limits,
    })
}

fn signature_count_fits(signature_count: usize, limits: &SigningRoundLimits) -> bool {
    signature_count <= limits.max_signatures
        && signature_count <= MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES
}

impl PreparedRoundState {
    pub(crate) fn member_reviews(
        &self,
    ) -> impl ExactSizeIterator<Item = (u32, SigningMemberReview<'_>)> {
        self.members
            .iter()
            .zip(self.request.children())
            .map(|(member, child)| (child.ordinal(), member.review()))
    }

    fn requires_bonsai(&self) -> bool {
        self.members.iter().any(|member| {
            member
                .required_signatures()
                .iter()
                .any(|location| PoolId::from(location.pool) == PoolId::QuantumSafe)
        })
    }

    pub(crate) fn response_projection(
        &self,
        fragment_data_bytes: usize,
    ) -> Result<SigningRoundResponseProjection, SigningRoundProjectionError> {
        let mut items = Vec::new();
        items
            .try_reserve_exact(self.members.len())
            .map_err(|_| SigningRoundProjectionError::ResourceLimit)?;
        for member in &self.members {
            let mut signatures = Vec::new();
            signatures
                .try_reserve_exact(member.required_signatures().len())
                .map_err(|_| SigningRoundProjectionError::ResourceLimit)?;
            for location in member.required_signatures() {
                signatures.push(ActionSignature {
                    pool: location.pool.into(),
                    action_index: location.action_index,
                    signature: vec![0; PoolId::from(location.pool).signature_bytes()]
                        .into_boxed_slice(),
                });
            }
            items.push(SigningRoundResponseItem::new(signatures));
        }
        let mut scopes = std::collections::BTreeSet::new();
        for member in &self.members {
            scopes.extend(
                member
                    .sapling_scopes()
                    .map_err(|_| SigningRoundProjectionError::Protocol)?,
            );
        }
        // Nonsecret fixed-length placeholders only. Projection reads no seed
        // or nsk, and grants no signing/key authority.
        let keys = scopes
            .into_iter()
            .map(|scope| vizor_vault_protocol::ScopedSaplingProofKey::from_bytes(scope, &[0; 64]))
            .collect::<Result<Vec<_>, _>>()
            .map_err(|_| SigningRoundProjectionError::Protocol)?;
        let response = SigningRoundResponse::new_for_pending(
            &self.request,
            ReviewHash::new(*self.review.binding.as_bytes()),
            items,
            keys,
            self.requires_bonsai(),
        )
        .map_err(|_| SigningRoundProjectionError::Protocol)?;
        let canonical_bytes = response
            .encode_sensitive()
            .map_err(|_| SigningRoundProjectionError::Protocol)?
            .len();
        let encoder = QrFrameEncoder::for_signing_round_response(&response, fragment_data_bytes)
            .map_err(|_| SigningRoundProjectionError::Protocol)?;
        Ok(SigningRoundResponseProjection {
            limit: response.limit(),
            canonical_bytes,
            fragment_count: encoder.fragment_count(),
        })
    }

    fn verify_response(
        mut self,
        canonical_response: &[u8],
    ) -> Result<VerifiedCustodyFreeRound, SigningRoundVerificationError> {
        let response =
            SigningRoundResponse::decode_for_pending(canonical_response, self.requires_bonsai())
                .map_err(|_| SigningRoundVerificationError::Protocol)?;
        response
            .verify_binding(
                &self.request,
                ReviewHash::new(*self.review.binding.as_bytes()),
            )
            .map_err(|_| SigningRoundVerificationError::Binding)?;
        if response.children().len() != self.members.len() {
            return Err(SigningRoundVerificationError::Coordinates);
        }
        let mut scopes = std::collections::BTreeSet::new();
        for member in &self.members {
            scopes.extend(
                member
                    .sapling_scopes()
                    .map_err(|_| SigningRoundVerificationError::Binding)?,
            );
        }
        if scopes
            .into_iter()
            .ne(response.sapling_proof_keys().iter().map(|key| key.scope()))
        {
            return Err(SigningRoundVerificationError::Binding);
        }
        for member in &self.members {
            member
                .verify_sapling_proof_keys(response.sapling_proof_keys())
                .map_err(|_| SigningRoundVerificationError::Binding)?;
        }
        for ((item, member), child) in response
            .children()
            .iter()
            .zip(&mut self.members)
            .zip(self.request.children())
        {
            let request = child.request();
            let member_response = BoundMemberResponse(
                SigningResponse::new(
                    request.request_id,
                    request.account_commitment,
                    request.request_digest,
                    *member.review_hash(),
                    item.signatures().to_vec(),
                )
                .map_err(|_| SigningRoundVerificationError::Coordinates)?,
            );
            member.verify_response(&member_response.0).map_err(|error| match error {
                MemberError::Spend(SpendError::ReviewBinding | SpendError::MissingSignature { .. })
                | MemberError::Voting(crate::governance::GovernanceValidationError::Request) => SigningRoundVerificationError::Coordinates,
                MemberError::Spend(SpendError::Overflow) => SigningRoundVerificationError::ResourceLimit,
                error if error.is_resource() => SigningRoundVerificationError::ResourceLimit,
                _ => SigningRoundVerificationError::Signature,
            })?;
        }
        Ok(VerifiedCustodyFreeRound { response })
    }
}

pub(crate) fn member_resource_bytes(
    members: &[ValidatedMember],
) -> Result<usize, SigningRoundPrepareError> {
    members
        .iter()
        .try_fold(0usize, |total, member| {
            total.checked_add(member.resource_bytes()?)
        })
        .ok_or(SigningRoundPrepareError::Arithmetic)
}

pub(crate) fn map_member_prepare_error(error: MemberError) -> SigningRoundPrepareError {
    use crate::spend::SpendError;
    match error {
        MemberError::Spend(SpendError::UnsupportedConsensusBranch) => {
            SigningRoundPrepareError::UnsupportedConsensusBranch
        }
        MemberError::Spend(SpendError::ConsensusBranchExpiry) => {
            SigningRoundPrepareError::ConsensusBranchExpiry
        }
        MemberError::Spend(SpendError::ExpiryOutOfRange) => {
            SigningRoundPrepareError::ExpiryOutOfRange
        }
        MemberError::Spend(SpendError::NetworkMismatch) => {
            SigningRoundPrepareError::NetworkMismatch
        }
        MemberError::Spend(SpendError::SaplingExternalRecipient) => {
            SigningRoundPrepareError::ExternalSaplingRecipient
        }
        MemberError::Spend(SpendError::SaplingNewFunds) => {
            SigningRoundPrepareError::SaplingNewFunds
        }
        MemberError::Spend(SpendError::UnsupportedSapling) => {
            SigningRoundPrepareError::UnsupportedSapling
        }
        MemberError::Spend(SpendError::OrchardInflow) => SigningRoundPrepareError::OrchardInflow,
        MemberError::Spend(
            SpendError::AccountMismatch | SpendError::SeedMismatch | SpendError::ReviewBinding,
        )
        | MemberError::Voting(crate::governance::GovernanceValidationError::Account) => {
            SigningRoundPrepareError::Binding
        }
        error if error.is_resource() => SigningRoundPrepareError::ResourceLimit,
        MemberError::Spend(error) => SigningRoundPrepareError::InvalidTransaction(error),
        MemberError::Voting(_) => SigningRoundPrepareError::Validation,
    }
}

/// Recomputes only the current verified members and graph, never host edges.
pub(crate) fn compute_candidate_review(
    request: &SigningRoundRequest,
    members: &[(u32, SigningMemberRef<'_>)],
    limits: &SigningRoundLimits,
) -> Result<SigningRoundReview, SigningRoundPrepareError> {
    if members.len() != request.children().len()
        || members.len() > limits.max_members
        || members.len() > limits.max_response_items
    {
        return Err(SigningRoundPrepareError::ResourceLimit);
    }
    let first = members.first().ok_or(SigningRoundPrepareError::Binding)?;
    let binding_budget = current_review_budget(members, limits)?;
    let mut review = match first.1 {
        SigningMemberRef::Payment(_) => {
            let single;
            let mut multiple = Vec::new();
            let refs = if let [(ordinal, SigningMemberRef::Payment(validated))] = members {
                single = [OrderedValidatedMember {
                    ordinal: *ordinal,
                    validated,
                }];
                single.as_slice()
            } else {
                multiple
                    .try_reserve_exact(members.len())
                    .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
                for (ordinal, member) in members {
                    let SigningMemberRef::Payment(validated) = member else {
                        return Err(SigningRoundPrepareError::MixedPurpose);
                    };
                    multiple.push(OrderedValidatedMember {
                        ordinal: *ordinal,
                        validated,
                    });
                }
                multiple.as_slice()
            };
            let (graph, edges) =
                check_verified_request(request, refs, limits.max_facts).map_err(|e| match e {
                    GraphCheckError::GrowthOverflow => SigningRoundPrepareError::ResourceLimit,
                    _ => SigningRoundPrepareError::Graph,
                })?;
            coin_edges::check(refs, &edges)?;
            aggregate_review(&graph, &edges, refs)?
        }
        SigningMemberRef::VotingDelegation(_) => {
            let mut refs = Vec::new();
            refs.try_reserve_exact(members.len())
                .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
            for (ordinal, member) in members {
                let SigningMemberRef::VotingDelegation(validated) = member else {
                    return Err(SigningRoundPrepareError::MixedPurpose);
                };
                refs.push((*ordinal, *validated));
            }
            validate_voting_request(request, &refs, limits)?;
            let mut raw_amount_zat = 0;
            let mut delegated_amount_zat = 0;
            let mut ballot_count = 0u64;
            for (_, member) in &refs {
                raw_amount_zat = add_money(raw_amount_zat, member.review().raw_amount_zat)?;
                delegated_amount_zat =
                    add_money(delegated_amount_zat, member.review().delegated_amount_zat)?;
                ballot_count = ballot_count
                    .checked_add(member.review().ballot_count)
                    .filter(|v| *v <= vizor_vault_protocol::signing_limits::MAX_VOTING_BALLOTS)
                    .ok_or(SigningRoundPrepareError::Arithmetic)?;
            }
            let first = refs[0].1.review();
            SigningRoundReview {
                binding: SigningRoundReviewBinding([0; 32]),
                payment_hashes: Vec::new(),
                pools: Vec::new(),
                verified_intermediates: Vec::new(),
                member_change_index_reviews: Vec::new(),
                fee_zat: 0,
                fee_above_standard: false,
                change_index_unusual: false,
                total_leaving_zat: 0,
                voting: Some(SigningRoundVotingReview {
                    round_id: first.round_id,
                    round_name: first.round_name.clone(),
                    snapshot_height: first.snapshot_height,
                    hotkey_address: first.hotkey_address.clone(),
                    hotkey_receiver: first.hotkey_receiver,
                    raw_amount_zat,
                    delegated_amount_zat,
                    ballot_count,
                }),
            }
        }
    };
    review.binding = independent_review_binding(request, members, &review, binding_budget)?;
    if review.voting.is_none() {
        review
            .payment_hashes
            .try_reserve_exact(members.len())
            .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
        for (_, member) in members {
            let SigningMemberRef::Payment(payment) = member else {
                return Err(SigningRoundPrepareError::MixedPurpose);
            };
            review.payment_hashes.push(*payment.review_hash());
        }
    }
    Ok(review)
}

/// Charge verified member bytes together with the current graph's checked
/// allocation ceiling before cloning facts. There is no prefix allocation.
fn current_review_budget(
    members: &[(u32, SigningMemberRef<'_>)],
    limits: &SigningRoundLimits,
) -> Result<usize, SigningRoundPrepareError> {
    use crate::verified_graph::{
        OutputCoordinate, RetainedShieldedInput, RetainedShieldedOutput, RetainedTransparentInput,
        RetainedTransparentOutput,
    };
    use std::mem::size_of;
    let mut total_bytes = 0usize;
    let mut total_facts = 0usize;
    let mut total_signatures = 0usize;
    let mut bonsai = 0usize;
    for (_, member) in members {
        let (facts, bytes, signatures) = match member {
            SigningMemberRef::Payment(m) => {
                let f = m.verified_facts();
                bonsai += m.review().quantum_safe_inputs.len();
                if bonsai > vizor_vault_protocol::signing_limits::MAX_PQ_INPUTS {
                    return Err(SigningRoundPrepareError::ResourceLimit);
                }
                let counts = [
                    f.shielded_inputs().len(),
                    f.shielded_outputs().len(),
                    f.transparent_inputs().len(),
                    m.review().quantum_safe_inputs.len(),
                    f.transparent_outputs().len(),
                ];
                let sizes = [
                    size_of::<RetainedShieldedInput>(),
                    size_of::<RetainedShieldedOutput>(),
                    size_of::<RetainedTransparentInput>(),
                    size_of::<crate::spend::QuantumSafeInput>(),
                    size_of::<RetainedTransparentOutput>(),
                ];
                let count = counts
                    .iter()
                    .try_fold(0usize, |n, c| n.checked_add(*c))
                    .ok_or(SigningRoundPrepareError::Arithmetic)?;
                let storage = counts
                    .into_iter()
                    .zip(sizes)
                    .try_fold(0usize, |n, (c, s)| n.checked_add(c.checked_mul(s)?))
                    .and_then(|n| {
                        n.checked_add(
                            (f.shielded_inputs().len() + f.transparent_inputs().len())
                                .checked_mul(
                                    size_of::<EdgeCoordinate>()
                                        + size_of::<OutputCoordinate>()
                                        + size_of::<SigningRoundVerifiedIntermediate>(),
                                )?,
                        )
                    })
                    .ok_or(SigningRoundPrepareError::Arithmetic)?;
                let scripts = f
                    .transparent_outputs()
                    .iter()
                    .try_fold(0usize, |n, o| n.checked_add(o.script_pubkey.len()))
                    .ok_or(SigningRoundPrepareError::Arithmetic)?;
                let bytes = storage
                    .checked_add(
                        scripts
                            .checked_mul(2)
                            .ok_or(SigningRoundPrepareError::Arithmetic)?,
                    )
                    .and_then(|n| {
                        n.checked_add(m.review().resource_usage.review_protobuf_bytes as usize)
                    })
                    .ok_or(SigningRoundPrepareError::Arithmetic)?;
                (count, bytes, m.required_signatures().len())
            }
            SigningMemberRef::VotingDelegation(m) => {
                let bytes = m
                    .context_bytes()
                    .checked_add(m.review_bytes())
                    .and_then(|n| n.checked_add((crate::governance::NOTE_SLOTS + 1) * 64))
                    .ok_or(SigningRoundPrepareError::Arithmetic)?;
                (
                    crate::governance::NOTE_SLOTS + 3,
                    bytes,
                    m.required_signatures().len(),
                )
            }
        };
        total_facts = total_facts
            .checked_add(facts)
            .ok_or(SigningRoundPrepareError::Arithmetic)?;
        total_signatures = total_signatures
            .checked_add(signatures)
            .ok_or(SigningRoundPrepareError::Arithmetic)?;
        total_bytes = total_bytes
            .checked_add(bytes)
            .and_then(|n| n.checked_add(164))
            .and_then(|n| n.checked_add(signatures.checked_mul(5)?))
            .ok_or(SigningRoundPrepareError::Arithmetic)?;
    }
    if total_facts > limits.max_facts || !signature_count_fits(total_signatures, limits) {
        return Err(SigningRoundPrepareError::ResourceLimit);
    }
    limits
        .max_review_bytes
        .checked_sub(total_bytes)
        .ok_or(SigningRoundPrepareError::ResourceLimit)
}

/// Adds two amounts that a round review shows. Each must stay within MAX_MONEY, as the
/// voting totals do and every platform requires of what it displays; this bounds the
/// display, it is no consensus rule.
fn add_money(total: u64, value: u64) -> Result<u64, SigningRoundPrepareError> {
    total
        .checked_add(value)
        .filter(|sum| *sum <= crate::governance::MAX_MONEY)
        .ok_or(SigningRoundPrepareError::Arithmetic)
}

fn aggregate_review(
    graph: &VerifiedGraphFacts,
    edges: &[EdgeCoordinate],
    members: &[OrderedValidatedMember<'_>],
) -> Result<SigningRoundReview, SigningRoundPrepareError> {
    let mut inputs = [0u64; 4];
    let mut owned = [0u64; 4];
    let mut external = [0u64; 4];
    let mut fee = 0u64;
    let mut fee_above_standard = false;
    let mut change_index_unusual = false;
    let mut member_change_index_reviews = Vec::new();
    member_change_index_reviews
        .try_reserve_exact(members.len())
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    let current_child_edges = edges.iter();
    for member in members {
        let mut member_change_index_unusual = false;
        fee = add_money(fee, member.validated.review().fee_zat)?;
        fee_above_standard |= member.validated.review().fee_above_standard();
        let facts = member.validated.verified_facts();
        for input in facts.shielded_inputs() {
            let index = pool_index(input.pool().into())?;
            inputs[index] = add_money(inputs[index], input.value_zat())?;
        }
        for input in &member.validated.review().quantum_safe_inputs {
            let index = pool_index(PoolId::Transparent)?;
            inputs[index] = add_money(inputs[index], input.value_zat)?;
        }
        for input in facts.transparent_inputs() {
            let index = pool_index(PoolId::Transparent)?;
            inputs[index] = add_money(inputs[index], input.value_zat)?;
        }
        for output in facts.shielded_outputs() {
            let index = pool_index(output.pool().into())?;
            match output.role() {
                Some(OutputRole::ExternalPayment | OutputRole::ClaimedOwnPayment) => {
                    external[index] = add_money(external[index], output.value_zat())?
                }
                Some(OutputRole::OwnedExternalPayment | OutputRole::OwnedInternal) => {
                    owned[index] = add_money(owned[index], output.value_zat())?
                }
                None => {}
            }
        }
        for output in facts.transparent_outputs() {
            let index = pool_index(PoolId::Transparent)?;
            let link = link_of(members, edges, member.ordinal, output);
            let classification = linked_classification(output, link);
            match classification {
                TransparentOutputClassification::External => {
                    external[index] = add_money(external[index], output.value_zat)?
                }
                TransparentOutputClassification::OwnedExternal { .. }
                | TransparentOutputClassification::VerifiedChange { .. } => {
                    owned[index] = add_money(owned[index], output.value_zat)?
                }
            }
            let passed_on = link.is_some_and(|link| link.pays_only_others);
            if terminal_transparent_change_index_unusual(&classification, passed_on) {
                member_change_index_unusual = true;
                change_index_unusual = true;
            }
        }
        // Quantum-Safe outputs are transparent-pool value that no member of a round
        // can spend, so they carry no dependency fact. Each counts as leaving.
        for output in member
            .validated
            .review()
            .outputs
            .iter()
            .filter(|output| output.receiver_kind == crate::spend::ReceiverKind::QuantumSafe)
        {
            let index = pool_index(PoolId::Transparent)?;
            external[index] = add_money(external[index], output.amount_zat)?;
        }
        member_change_index_reviews.push(SigningRoundMemberChangeIndexReview {
            ordinal: member.ordinal,
            unusual: member_change_index_unusual,
        });
    }
    let pools_ids: &[PoolId] = if members.iter().any(|member| {
        member
            .validated
            .review()
            .inputs
            .iter()
            .any(|input| input.pool == ReviewPool::Sapling)
    }) {
        &[
            PoolId::Transparent,
            PoolId::Sapling,
            PoolId::Orchard,
            PoolId::Ironwood,
        ]
    } else {
        &[PoolId::Transparent, PoolId::Orchard, PoolId::Ironwood]
    };
    let mut pools = Vec::new();
    pools
        .try_reserve_exact(pools_ids.len())
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    let mut signed_sum = 0i128;
    let mut external_sum = 0u64;
    for &pool in pools_ids {
        let index = pool_index(pool)?;
        let net = i128::from(inputs[index]) - i128::from(owned[index]);
        signed_sum = signed_sum
            .checked_add(net)
            .ok_or(SigningRoundPrepareError::Arithmetic)?;
        external_sum = add_money(external_sum, external[index])?;
        pools.push(SigningRoundPoolReview {
            pool,
            input_zat: inputs[index],
            owned_output_zat: owned[index],
            external_output_zat: external[index],
            net_zat: net,
        });
    }
    let total_leaving = add_money(external_sum, fee)?;
    if signed_sum != i128::from(total_leaving) {
        return Err(SigningRoundPrepareError::Conservation);
    }
    let mut verified_intermediates = Vec::new();
    verified_intermediates
        .try_reserve_exact(current_child_edges.clone().count())
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    for edge in current_child_edges {
        let pool =
            PoolId::try_from(edge.parent_pool).map_err(|_| SigningRoundPrepareError::Graph)?;
        let value_zat = if pool == PoolId::Transparent {
            graph
                .transparent_outputs
                .iter()
                .find(|output| {
                    output.ordinal == edge.parent_ordinal
                        && output.fact.action_index == edge.parent_output_index
                })
                .map(|output| output.fact.value_zat)
        } else {
            graph
                .shielded_outputs
                .iter()
                .find(|output| {
                    output.ordinal == edge.parent_ordinal
                        && output.pool == pool
                        && output.action_index == edge.parent_output_index
                })
                .map(|output| output.value_zat)
        }
        .ok_or(SigningRoundPrepareError::Graph)?;
        verified_intermediates.push(SigningRoundVerifiedIntermediate {
            parent_ordinal: edge.parent_ordinal,
            pool,
            action_index: edge.parent_output_index,
            value_zat,
        });
    }
    Ok(SigningRoundReview {
        binding: SigningRoundReviewBinding([0; 32]),
        payment_hashes: Vec::new(),
        pools,
        verified_intermediates,
        member_change_index_reviews,
        fee_zat: fee,
        fee_above_standard,
        change_index_unusual,
        total_leaving_zat: total_leaving,
        voting: None,
    })
}

fn terminal_transparent_change_index_unusual(
    classification: &TransparentOutputClassification,
    passed_on: bool,
) -> bool {
    !passed_on && distant_transparent_address(classification)
}

/// How this request spends an ordinary output of one of its transactions.
#[derive(Clone, Copy)]
struct Link<'a> {
    /// Proves the key of the output, which the request may leave out.
    input: &'a crate::transparent_inputs::ReviewedTransparentInput,
    /// The spending transaction takes nothing else and pays only others. The wallet gets a
    /// signature for each transaction and need not send this one, but then nothing is
    /// hidden either: the review counts the whole amount as leaving.
    pays_only_others: bool,
}

fn link_of<'a>(
    members: &[OrderedValidatedMember<'a>],
    edges: &[EdgeCoordinate],
    ordinal: u32,
    output: &crate::transparent_inputs::ReviewedTransparentOutput,
) -> Option<Link<'a>> {
    let edge = edges.iter().find(|edge| {
        edge.parent_ordinal == ordinal
            && edge.parent_pool == PoolId::Transparent as u8
            && edge.parent_output_index == output.action_index
    })?;
    let child = members.iter().find(|m| m.ordinal == edge.child_ordinal)?;
    let review = child.validated.review();
    Some(Link {
        input: review
            .transparent_inputs
            .iter()
            .find(|input| input.action_index == edge.child_input_index)?,
        pays_only_others: review.required_signatures.len() == 1
            && review
                .outputs
                .iter()
                .all(|output| output.role == OutputRole::ExternalPayment)
            // What the request spends again is the account's own, whatever its role says.
            && edges.iter().all(|e| e.parent_ordinal != child.ordinal),
    })
}

/// The output with its key, taken from the link where the request leaves it out.
fn linked_classification(
    output: &crate::transparent_inputs::ReviewedTransparentOutput,
    link: Option<Link<'_>>,
) -> TransparentOutputClassification {
    use crate::transparent_inputs::TransparentInputScope;
    if let (TransparentOutputClassification::External, Some(Link { input, .. })) =
        (&output.classification, link)
    {
        let (pubkey, child_index) = (input.pubkey, input.child_index);
        match input.scope {
            TransparentInputScope::External => TransparentOutputClassification::OwnedExternal {
                pubkey,
                child_index,
            },
            scope => TransparentOutputClassification::VerifiedChange {
                pubkey,
                scope,
                child_index,
            },
        }
    } else {
        output.classification.clone()
    }
}

fn pool_index(pool: PoolId) -> Result<usize, SigningRoundPrepareError> {
    match pool {
        PoolId::Transparent => Ok(0),
        PoolId::Sapling => Ok(1),
        PoolId::Orchard => Ok(2),
        PoolId::Ironwood => Ok(3),
        PoolId::QuantumSafe => Err(SigningRoundPrepareError::Graph),
    }
}

#[cfg(test)]
mod budget_tests {
    use super::*;

    fn internal_change(child_index: u32) -> crate::transparent_inputs::ReviewedTransparentOutput {
        crate::transparent_inputs::ReviewedTransparentOutput {
            action_index: 0,
            value_zat: 1,
            script_pubkey: vec![0x51],
            classification: TransparentOutputClassification::VerifiedChange {
                pubkey: [0x02; 33],
                scope: crate::transparent_inputs::TransparentInputScope::Internal,
                child_index,
            },
        }
    }

    fn limits(max_signatures: usize) -> SigningRoundLimits {
        SigningRoundLimits::new(40, 1, max_signatures, 1, 40).unwrap()
    }

    #[test]
    fn signature_count_obeys_caller_and_protocol_limits() {
        let cap = MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES;
        assert!(signature_count_fits(cap - 1, &limits(cap)));
        assert!(signature_count_fits(cap, &limits(cap)));
        assert!(!signature_count_fits(cap + 1, &limits(cap + 1)));
        assert!(signature_count_fits(cap - 1, &limits(cap - 1)));
        assert!(!signature_count_fits(cap, &limits(cap - 1)));
    }

    #[test]
    fn payment_only_link_suppresses_a_distant_address_warning() {
        let output = internal_change(1_001);
        assert!(terminal_transparent_change_index_unusual(
            &output.classification,
            false
        ));
        assert!(!terminal_transparent_change_index_unusual(
            &output.classification,
            true
        ));
    }
}

#[cfg(test)]
mod producer_tests;

#[cfg(test)]
mod member_error_mapping_tests {
    use super::*;
    #[test]
    fn an_unsupported_consensus_branch_keeps_its_own_preparation_error() {
        assert_eq!(
            map_member_prepare_error(MemberError::Spend(SpendError::UnsupportedConsensusBranch)),
            SigningRoundPrepareError::UnsupportedConsensusBranch
        );
    }
    #[test]
    fn member_resource_errors_keep_resource_classification() {
        for error in [
            SpendError::ResourceBytes("bounded synthetic test".into()),
            SpendError::ResourceCollections,
            SpendError::ResourceActions,
            SpendError::ResourceSignatures,
            SpendError::ResourceReviewItems,
            SpendError::ResourceReviewBytes,
            SpendError::ResourceAddress,
        ] {
            assert_eq!(
                map_member_prepare_error(MemberError::Spend(error)),
                SigningRoundPrepareError::ResourceLimit
            );
        }
        assert_eq!(
            map_member_prepare_error(MemberError::Voting(
                crate::governance::GovernanceValidationError::Resource
            )),
            SigningRoundPrepareError::ResourceLimit
        );
    }
}
