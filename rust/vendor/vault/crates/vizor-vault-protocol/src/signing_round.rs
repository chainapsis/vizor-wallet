//! Independent, bounded request and response codecs for one signing approval.
//! Decoding proves canonical shape and hash binding, never transaction validity
//! or signing authority. No manifest or cross-request state is accepted.
use crate::{
    AccountCommitment, ActionSignature, BoundedQrReassembler, BoundedReceiveStatus, Error,
    MessageKind, NetworkId, PoolId, ReviewHash, ScopedSaplingProofKey, SigningRequest,
    logical_manifest::LogicalOperationId, protobuf, signing_limits, validate_action_signatures,
};
use std::time::Duration;
use zeroize::{Zeroize, Zeroizing};

/// Bounded transport progress for one closed-codec signing-round request.
#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundRequestReceiveStatus {
    Pending {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Duplicate {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Complete(Box<SigningRoundRequest>),
}

/// Reassembles only the typed signing-round request family.
/// Any error clears the pending session.
pub struct SigningRoundRequestReassembler {
    inner: BoundedQrReassembler,
}

impl Default for SigningRoundRequestReassembler {
    fn default() -> Self {
        Self::new()
    }
}

impl SigningRoundRequestReassembler {
    /// Creates a reassembler with the canonical 120-second timeout.
    pub fn new() -> Self {
        Self {
            inner: BoundedQrReassembler::new(
                crate::ReassemblyLifetime::Timed,
                MessageKind::RoundRequest.admission(),
            )
            .with_family(crate::MessageKind::RoundRequest),
        }
    }

    /// Creates a reassembler whose session does not expire with elapsed time.
    ///
    /// Clock-regression and resource-limit checks remain active.
    pub fn new_untimed() -> Self {
        Self {
            inner: BoundedQrReassembler::new(
                crate::ReassemblyLifetime::Untimed,
                MessageKind::RoundRequest.admission(),
            )
            .with_family(crate::MessageKind::RoundRequest),
        }
    }

    pub fn reset(&mut self) {
        self.inner.reset();
    }

    /// Cancels the pending session and discards all accumulated state.
    pub fn cancel(&mut self) {
        self.reset();
    }

    pub fn receive(
        &mut self,
        fragment: &[u8],
        now: Duration,
    ) -> Result<SigningRoundRequestReceiveStatus, Error> {
        self.inner
            .receive(fragment, now, |bytes| {
                match protobuf::decode_frame(MessageKind::RoundRequest, bytes)? {
                    crate::Message::SigningRoundRequest(request) => Ok(request),
                    _ => Err(Error::InvalidProtobuf),
                }
            })
            .map(|status| match status {
                BoundedReceiveStatus::Incomplete {
                    unique_fragments,
                    expected_fragments,
                } => SigningRoundRequestReceiveStatus::Pending {
                    unique_fragments,
                    expected_fragments,
                },
                BoundedReceiveStatus::Duplicate {
                    unique_fragments,
                    expected_fragments,
                } => SigningRoundRequestReceiveStatus::Duplicate {
                    unique_fragments,
                    expected_fragments,
                },
                BoundedReceiveStatus::Complete(request) => {
                    SigningRoundRequestReceiveStatus::Complete(request)
                }
            })
    }
}

/// Bounded transport progress for one closed-codec signing-round response.
#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundResponseReceiveStatus {
    Pending {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Duplicate {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Complete(Box<SigningRoundResponse>),
}

/// Reassembles only closed-codec [`SigningRoundResponse`] values.
///
/// This shares the global transport's byte, fragment, attempt, duplicate and
/// timeout limits using the same typed [`crate::Message`] dispatch. Any error clears the pending session. Callers must pass
/// nondecreasing elapsed time measured from one monotonic epoch for the
/// lifetime of a pending session. The inherited guard rejects any receive time
/// before the preceding receive time.
///
/// Completion proves only canonical structural decoding. It does not verify
/// signatures, PCZT facts, request/review bindings or Wallet checkpoints. It also
/// does not prove erasure of the inherited receive decoder, allocator, camera,
/// or operating-system copies.
pub struct SigningRoundResponseReassembler {
    inner: BoundedQrReassembler,
}

impl Default for SigningRoundResponseReassembler {
    fn default() -> Self {
        Self::new()
    }
}

impl SigningRoundResponseReassembler {
    /// Select from the locally verified pending request before receiving any frame.
    pub fn for_pending_untimed(has_bonsai: bool) -> Self {
        let mut value = Self::new_untimed();
        value.inner.pending_bonsai = has_bonsai;
        value
    }
    /// Creates a reassembler with the canonical 120-second timeout.
    pub fn new() -> Self {
        Self {
            inner: BoundedQrReassembler::new(
                crate::ReassemblyLifetime::Timed,
                crate::ROUND_RESPONSE_TRANSPORT,
            )
            .with_family(crate::MessageKind::RoundResponse),
        }
    }

    /// Creates a reassembler whose session does not expire with elapsed time.
    ///
    /// Clock-regression and resource-limit checks remain active.
    pub fn new_untimed() -> Self {
        Self {
            inner: BoundedQrReassembler::new(
                crate::ReassemblyLifetime::Untimed,
                crate::ROUND_RESPONSE_TRANSPORT,
            )
            .with_family(crate::MessageKind::RoundResponse),
        }
    }

    pub fn reset(&mut self) {
        self.inner.reset();
    }

    /// Cancels the pending session and discards all accumulated state.
    pub fn cancel(&mut self) {
        self.reset();
    }

    pub fn receive(
        &mut self,
        fragment: &[u8],
        now: Duration,
    ) -> Result<SigningRoundResponseReceiveStatus, Error> {
        let has_bonsai = self.inner.pending_bonsai;
        self.inner
            .receive(fragment, now, |bytes| {
                SigningRoundResponse::decode_for_pending(&bytes, has_bonsai)
            })
            .map(|status| match status {
                BoundedReceiveStatus::Incomplete {
                    unique_fragments,
                    expected_fragments,
                } => SigningRoundResponseReceiveStatus::Pending {
                    unique_fragments,
                    expected_fragments,
                },
                BoundedReceiveStatus::Duplicate {
                    unique_fragments,
                    expected_fragments,
                } => SigningRoundResponseReceiveStatus::Duplicate {
                    unique_fragments,
                    expected_fragments,
                },
                BoundedReceiveStatus::Complete(response) => {
                    SigningRoundResponseReceiveStatus::Complete(Box::new(response))
                }
            })
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub struct SigningRoundDigest([u8; 32]);

// Correlatable digests stay out of diagnostic output.
impl std::fmt::Debug for SigningRoundDigest {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_tuple("SigningRoundDigest").finish_non_exhaustive()
    }
}

impl SigningRoundDigest {
    pub const fn new(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }

    pub const fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SigningRoundRequestChild {
    pub(crate) ordinal: u32,
    pub(crate) request: SigningRequest,
}
impl SigningRoundRequestChild {
    pub const fn new(ordinal: u32, request: SigningRequest) -> Self {
        Self { ordinal, request }
    }
    pub const fn ordinal(&self) -> u32 {
        self.ordinal
    }
    pub const fn request(&self) -> &SigningRequest {
        &self.request
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SigningRoundRequest {
    pub(crate) operation_id: LogicalOperationId,
    pub(crate) network: NetworkId,
    pub(crate) account_commitment: AccountCommitment,
    pub(crate) children: Vec<SigningRoundRequestChild>,
    pub(crate) round_digest: SigningRoundDigest,
}
impl SigningRoundRequest {
    pub fn new(
        operation_id: LogicalOperationId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        children: Vec<SigningRoundRequestChild>,
    ) -> Result<Self, Error> {
        validate_request_shape(network, account_commitment, &children)?;
        let round_digest =
            compute_request_digest(operation_id, network, account_commitment, &children)?;
        let value = Self {
            operation_id,
            network,
            account_commitment,
            children,
            round_digest,
        };
        value.checked_body_len()?;
        Ok(value)
    }
    pub fn decode(bytes: &[u8]) -> Result<Self, Error> {
        match crate::Message::decode_for_kind(crate::MessageKind::RoundRequest, bytes)? {
            crate::Message::SigningRoundRequest(value) => Ok(*value),
            _ => Err(Error::InvalidProtobuf),
        }
    }
    pub fn encode(&self) -> Result<Vec<u8>, Error> {
        Ok(std::mem::take(&mut *self.encode_sensitive()?))
    }
    pub fn encode_sensitive(&self) -> Result<Zeroizing<Vec<u8>>, Error> {
        self.validate_for_encode()?;
        protobuf::encode(crate::MAX_SIGNING_ENVELOPE_BYTES, |w| {
            protobuf::request(w, self)
        })
    }
    pub(super) fn validate_for_encode(&self) -> Result<(), Error> {
        validate_request_shape(self.network, self.account_commitment, &self.children)?;
        if compute_request_digest(
            self.operation_id,
            self.network,
            self.account_commitment,
            &self.children,
        )? != self.round_digest
        {
            return Err(invalid("request digest"));
        }
        Ok(())
    }
    // Construction has already validated the children and computed the digest.
    // Count the actual message without allocating a second copy of every PCZT.
    fn checked_body_len(&self) -> Result<usize, Error> {
        let len = protobuf::encoded_len(|w| protobuf::request(w, self))?;
        if len > MessageKind::RoundRequest.admission().envelope_bytes {
            return Err(Error::EnvelopeTooLarge(len));
        }
        Ok(len)
    }
    pub const fn operation_id(&self) -> LogicalOperationId {
        self.operation_id
    }
    pub const fn network(&self) -> NetworkId {
        self.network
    }
    pub const fn account_commitment(&self) -> AccountCommitment {
        self.account_commitment
    }
    pub fn children(&self) -> &[SigningRoundRequestChild] {
        &self.children
    }
    pub const fn round_digest(&self) -> SigningRoundDigest {
        self.round_digest
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SigningRoundResponseItem {
    pub(crate) signatures: Vec<ActionSignature>,
}

impl SigningRoundResponseItem {
    pub const fn new(signatures: Vec<ActionSignature>) -> Self {
        Self { signatures }
    }

    pub fn signatures(&self) -> &[ActionSignature] {
        &self.signatures
    }
}

impl Drop for SigningRoundResponseItem {
    fn drop(&mut self) {
        for signature in &mut self.signatures {
            signature.signature.zeroize();
        }
        #[cfg(test)]
        RESPONSE_ITEM_DROPS.with(|count| count.set(count.get() + 1));
    }
}

#[derive(PartialEq, Eq)]
pub struct SigningRoundResponse {
    // Local admission state only. Never read this bit from the wire.
    pub(crate) pending_bonsai: bool,
    pub(crate) operation_id: LogicalOperationId,
    pub(crate) network: NetworkId,
    pub(crate) account_commitment: AccountCommitment,
    pub(crate) round_digest: SigningRoundDigest,
    pub(crate) aggregate_review_hash: ReviewHash,
    pub(crate) children: Vec<SigningRoundResponseItem>,
    pub(crate) sapling_proof_keys: Vec<ScopedSaplingProofKey>,
}
impl std::fmt::Debug for SigningRoundResponse {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SigningRoundResponse")
            .finish_non_exhaustive()
    }
}
impl SigningRoundResponse {
    pub fn limit(&self) -> crate::ResponseLimit {
        if self.pending_bonsai {
            signing_limits::PQ_RESPONSE
        } else {
            signing_limits::ORDINARY_RESPONSE
        }
    }
    pub fn new(
        request: &SigningRoundRequest,
        aggregate_review_hash: ReviewHash,
        children: Vec<SigningRoundResponseItem>,
    ) -> Result<Self, Error> {
        Self::new_with_sapling_proof_keys(request, aggregate_review_hash, children, Vec::new())
    }
    pub fn new_with_sapling_proof_keys(
        request: &SigningRoundRequest,
        aggregate_review_hash: ReviewHash,
        children: Vec<SigningRoundResponseItem>,
        sapling_proof_keys: Vec<ScopedSaplingProofKey>,
    ) -> Result<Self, Error> {
        Self::new_for_pending(
            request,
            aggregate_review_hash,
            children,
            sapling_proof_keys,
            false,
        )
    }
    /// Select the budget from verified input requirements before building a response.
    pub fn new_for_pending(
        request: &SigningRoundRequest,
        aggregate_review_hash: ReviewHash,
        children: Vec<SigningRoundResponseItem>,
        sapling_proof_keys: Vec<ScopedSaplingProofKey>,
        has_bonsai: bool,
    ) -> Result<Self, Error> {
        let value = Self {
            pending_bonsai: has_bonsai,
            operation_id: request.operation_id,
            network: request.network,
            account_commitment: request.account_commitment,
            round_digest: request.round_digest,
            aggregate_review_hash,
            children,
            sapling_proof_keys,
        };
        validate_response_shape(&value)?;
        value.validate_request_metadata(request)?;
        value.checked_body_len()?;
        Ok(value)
    }
    pub fn decode(bytes: &[u8]) -> Result<Self, Error> {
        Self::decode_for_pending(bytes, false)
    }
    /// Set has_bonsai only for a locally verified request requiring Bonsai signatures.
    pub fn decode_for_pending(bytes: &[u8], has_bonsai: bool) -> Result<Self, Error> {
        match protobuf::decode_pending(crate::MessageKind::RoundResponse, bytes, has_bonsai)? {
            crate::Message::SigningRoundResponse(value) => Ok(*value),
            _ => Err(Error::InvalidProtobuf),
        }
    }
    pub fn encode(&self) -> Result<Vec<u8>, Error> {
        if !self.sapling_proof_keys.is_empty() {
            return Err(invalid("sensitive response requires zeroizing encoding"));
        }
        Ok(std::mem::take(&mut *self.encode_sensitive()?))
    }
    pub fn encode_sensitive(&self) -> Result<Zeroizing<Vec<u8>>, Error> {
        validate_response_shape(self)?;
        protobuf::encode(self.limit().bytes, |w| protobuf::response(w, self))
    }
    fn checked_body_len(&self) -> Result<usize, Error> {
        let len = protobuf::encoded_len(|w| protobuf::response(w, self))?;
        if len > self.limit().bytes {
            return Err(Error::EnvelopeTooLarge(len));
        }
        Ok(len)
    }
    pub fn verify_binding(
        &self,
        request: &SigningRoundRequest,
        review: ReviewHash,
    ) -> Result<(), Error> {
        self.validate_request_metadata(request)?;
        if self.aggregate_review_hash != review {
            return Err(invalid("review binding"));
        }
        Ok(())
    }
    fn validate_request_metadata(&self, request: &SigningRoundRequest) -> Result<(), Error> {
        if self.operation_id != request.operation_id
            || self.network != request.network
            || self.account_commitment != request.account_commitment
            || self.round_digest != request.round_digest
            || self.children.len() != request.children.len()
        {
            return Err(invalid("response binding"));
        }
        Ok(())
    }
    pub const fn operation_id(&self) -> LogicalOperationId {
        self.operation_id
    }
    pub const fn network(&self) -> NetworkId {
        self.network
    }
    pub const fn account_commitment(&self) -> AccountCommitment {
        self.account_commitment
    }
    pub const fn round_digest(&self) -> SigningRoundDigest {
        self.round_digest
    }
    pub const fn aggregate_review_hash(&self) -> ReviewHash {
        self.aggregate_review_hash
    }
    pub fn children(&self) -> &[SigningRoundResponseItem] {
        &self.children
    }
    pub fn sapling_proof_keys(&self) -> &[ScopedSaplingProofKey] {
        &self.sapling_proof_keys
    }
}
fn validate_request_shape(
    network: NetworkId,
    account: AccountCommitment,
    children: &[SigningRoundRequestChild],
) -> Result<(), Error> {
    if children.is_empty() || children.len() > signing_limits::MEMBERS {
        return Err(invalid("request member count"));
    }
    let mut total = 0usize;
    for (ordinal, child) in children.iter().enumerate() {
        if child.ordinal as usize != ordinal {
            return Err(invalid("child order"));
        }
        if child.request.network != network || child.request.account_commitment != account {
            return Err(invalid("child request binding"));
        }
        child.request.verify_digest()?;
        total = total
            .checked_add(child.request.pczt().len())
            .ok_or(Error::ResourceLimit)?;
        if total > crate::MAX_SIGNING_TOTAL_PCZT_BYTES {
            return Err(Error::ResourceLimit);
        }
        // At most 64 members. Compare in place without allocating two sets.
        if children[..ordinal].iter().any(|prior| {
            prior.request.request_id == child.request.request_id
                || prior.request.request_digest == child.request.request_digest
        }) {
            return Err(invalid("duplicate child request"));
        }
    }
    Ok(())
}
fn compute_request_digest(
    operation_id: LogicalOperationId,
    network: NetworkId,
    account: AccountCommitment,
    children: &[SigningRoundRequestChild],
) -> Result<SigningRoundDigest, Error> {
    let hash = protobuf::hash(
        crate::hash_domains::INDEPENDENT_REQUEST,
        crate::MAX_SIGNING_ENVELOPE_BYTES,
        |w| {
            w.bytes(1, operation_id.as_bytes())?;
            w.number(2, network as u32)?;
            w.bytes(3, account.as_bytes())?;
            for child in children {
                w.nested(4, |w| {
                    w.number(1, child.ordinal)?;
                    w.bytes(2, child.request.request_id.as_bytes())?;
                    w.bytes(3, child.request.request_digest.as_bytes())
                })?;
            }
            Ok(())
        },
    )?;
    Ok(SigningRoundDigest::new(hash))
}
fn invalid(reason: &'static str) -> Error {
    Error::InvalidSigningRound(reason)
}
#[cfg(test)]
std::thread_local! { static RESPONSE_ITEM_DROPS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) }; }
pub(crate) fn validate_response_shape(value: &SigningRoundResponse) -> Result<(), Error> {
    if value.children.is_empty() {
        return Err(invalid("empty round"));
    }
    if value.children.len() > signing_limits::MEMBERS {
        return Err(invalid("too many round members"));
    }
    let mut signature_count = 0usize;
    let pq_count = value
        .children
        .iter()
        .flat_map(|c| c.signatures())
        .filter(|s| s.pool == PoolId::QuantumSafe)
        .count();
    if pq_count > signing_limits::MAX_PQ_INPUTS {
        return Err(Error::ActionSignatureCount(pq_count));
    }
    if (pq_count != 0) != value.pending_bonsai {
        return Err(invalid("unexpected Bonsai signature requirement"));
    }
    let mut has_sapling = false;
    for child in &value.children {
        validate_action_signatures(&child.signatures)?;
        has_sapling |= child
            .signatures
            .iter()
            .any(|signature| signature.pool == PoolId::Sapling);
        signature_count = signature_count
            .checked_add(child.signatures.len())
            .ok_or(Error::ActionSignatureCount(usize::MAX))?;
        if signature_count > signing_limits::SIGNATURES {
            return Err(Error::ActionSignatureCount(signature_count));
        }
    }
    if has_sapling != !value.sapling_proof_keys.is_empty() || value.sapling_proof_keys.len() > 2 {
        return Err(invalid("Sapling proof-key presence"));
    }
    if value
        .sapling_proof_keys
        .windows(2)
        .any(|pair| pair[0].scope() >= pair[1].scope())
    {
        return Err(invalid("Sapling proof-key order"));
    }
    Ok(())
}

#[cfg(test)]
mod constructor_cleanup_tests {
    use super::*;
    #[test]
    fn rejected_sapling_constructor_drops_both_sensitive_response_items() {
        let account = AccountCommitment::new([0x22; 32]);
        let children = (0..2)
            .map(|i| {
                SigningRoundRequestChild::new(
                    i,
                    SigningRequest::new(
                        crate::RequestId::new([i as u8 + 1; 32]),
                        NetworkId::Testnet,
                        account,
                        vec![i as u8 + 1; 3],
                    )
                    .unwrap(),
                )
            })
            .collect();
        let request = SigningRoundRequest::new(
            LogicalOperationId::new([0x33; 32]),
            NetworkId::Testnet,
            account,
            children,
        )
        .unwrap();
        let items = [PoolId::Sapling, PoolId::Ironwood]
            .into_iter()
            .map(|pool| {
                SigningRoundResponseItem::new(vec![ActionSignature {
                    pool,
                    action_index: 0,
                    signature: [0x55; 64].into(),
                }])
            })
            .collect();
        RESPONSE_ITEM_DROPS.with(|count| count.set(0));
        assert!(SigningRoundResponse::new(&request, ReviewHash::new([0x66; 32]), items).is_err());
        RESPONSE_ITEM_DROPS.with(|count| assert_eq!(count.get(), 2));
    }
}
