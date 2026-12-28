//! Version 7 payment members funded by Ironwood notes, ordinary transparent
//! coins or Quantum-Safe coins, encoded as ZIP 374 PCZT version 3.
//!
//! The member keeps the ordinary review schema. Its spends, Ironwood outputs, fee and
//! signature locations are checked as for a version 5 or 6 member. Each Quantum-Safe
//! output is a transparent-pool output with its own address and receiver kinds. One
//! that names this account's receiving key is shown as a claimed own payment that
//! still counts as leaving: review has no seed, so only signing can prove the key.
//!
//! Every version 7 signature signs its own digest. The review binds the transaction
//! effects, every coin digest and any Ironwood binding digest.

use orchard::{Address, Note, keys::Scope, note::ExtractedNoteCommitment, value::NoteValue};
use pczt::v3::Pczt as V3Pczt;
use zcash_primitives::transaction::{
    Authorization, TransactionData, TxVersion,
    sighash::V7SignatureHashes,
    txid::{TxIdDigester, to_txid},
    v7::{ShieldedBundleType, V7Fields},
};
use zcash_protocol::{
    consensus::{BranchId, NetworkUpgrade, Parameters as _},
    constants::{V7_TX_VERSION, V7_VERSION_GROUP_ID},
    value::ZatBalance,
};

use super::*;
use crate::bonsai::{self, PqAccount, PqError, PqOwnKeyClaim};

#[path = "v7/coins.rs"]
mod coins;
struct MemberFacts {
    effect_hash: [u8; 32],
    shielded_sighash: [u8; 32],
    inputs: Vec<SpendInput>,
    transparent_inputs: Vec<ReviewedTransparentInput>,
    quantum_safe_inputs: Vec<QuantumSafeInput>,
    outputs: Vec<SpendOutput>,
    input_dependencies: Vec<VerifiedShieldedInputFact>,
    output_dependencies: Vec<VerifiedShieldedOutputFact>,
    transparent_outputs: Vec<ReviewedTransparentOutput>,
    pq_claims: Vec<PqOwnKeyClaim>,
    required: Vec<SignatureLocation>,
    input_zat: u64,
    ironwood_output_zat: u64,
    pq_output_zat: u64,
    opaque_zero_outputs: u32,
    action_count: usize,
    change_index_unusual: bool,
}
const PCZT_VERSION_3: [u8; 4] = 3u32.to_le_bytes();
/// Spends, outputs and cross-address transfers enabled, as upstream builds Ironwood.
const IRONWOOD_FLAGS: u8 = 0b0000_0111;

/// Whether the exact request bytes are a ZIP 374 PCZT version 3.
pub(crate) fn is_v3(bytes: &[u8]) -> bool {
    bytes.len() >= 8 && &bytes[..4] == b"PCZT" && bytes[4..8] == PCZT_VERSION_3
}

/// The allocation-bounded structural pass that must precede the upstream parser,
/// before the network is known: either network's coin type. A shape this pass
/// refuses is invalid input, not a newer encoding.
pub(crate) fn preflight_any_network(
    bytes: &[u8],
    max_bytes: usize,
) -> Result<SupportedBranchId, crate::Error> {
    if bytes.len() > max_bytes {
        return Err(crate::Error::PcztTooLarge);
    }
    let walk = |network| {
        bonsai::round_payment(
            bytes,
            crate::coin_type(network),
            PROVISIONAL_MAX_ACTIONS_PER_POOL,
        )
    };
    match walk(NetworkId::Mainnet) {
        Err(PqError::WrongNetwork) => walk(NetworkId::Testnet),
        result => result,
    }
    .map(|preflight| SupportedBranchId(preflight.consensus_branch_id))
    .map_err(|error| match error {
        PqError::ResourceLimit => crate::Error::CollectionTooLarge,
        _ => crate::Error::Preflight("version 3 PCZT".to_owned()),
    })
}

/// The consensus branch a version 3 PCZT declares, before any other check.
pub(crate) struct SupportedBranchId(pub(crate) u32);

/// The transaction without proofs or signatures: what every v7 signature commits to.
struct Effects;

impl Authorization for Effects {
    type TransparentAuth = transparent::bundle::EffectsOnly;
    type SaplingAuth = sapling::bundle::EffectsOnly;
    type OrchardAuth = orchard::bundle::EffectsOnly;
}

fn pq_error(error: PqError) -> SpendError {
    match error {
        PqError::UnreviewableMemo => SpendError::UnreviewableMemo,
        PqError::WrongNetwork => SpendError::NetworkMismatch,
        PqError::ReviewChanged => SpendError::ReviewBinding,
        PqError::WrongAccount => SpendError::AccountMismatch,
        PqError::ResourceLimit => SpendError::ResourceCollections,
        PqError::Amounts => SpendError::InvalidBalance,
        PqError::ExpiryOutOfRange => SpendError::ExpiryOutOfRange,
        PqError::ExpiresBeforeActivation => SpendError::ConsensusBranchExpiry,
        PqError::KeyOrigin | PqError::NotOwned => {
            SpendError::InvalidAddress("Quantum-Safe key origin".to_owned())
        }
        PqError::Malformed => SpendError::Parse("version 3 PCZT".to_owned()),
        _ => SpendError::UnsupportedShape("version 7 payment"),
    }
}

fn invalid(what: &str) -> SpendError {
    SpendError::InvalidCommitment(format!("version 7 {what}"))
}

/// Everything a version 7 member adds to the shared review.
pub(super) struct V7Analysis {
    pub(super) pczt: V3Pczt,
    pub(super) review: SpendReview,
    pub(super) facts: VerifiedSpendFacts,
    pub(super) pq_claims: Vec<PqOwnKeyClaim>,
}

pub(super) fn analyze<R: SpendRequestView>(
    policy: SpendPolicy,
    request: &R,
    account: &AccountContext,
    transparent: &TransparentAccountContext,
    scope: SpendScope,
) -> Result<V7Analysis, SpendError> {
    let bytes = request.pczt();
    let (request_id, request_digest, account_commitment) = (
        request.request_id(),
        request.request_digest(),
        request.account_commitment(),
    );
    if policy.consensus_branch != crate::SupportedConsensusBranch::Nu8 {
        // This Vault knows the branch; the version 7 payment does not belong on it.
        return Err(SpendError::UnsupportedShape("version 7 payment before NU8"));
    }
    if bytes.len() > policy.max_signer_pczt_bytes {
        return Err(SpendError::ResourceBytes("version 3 PCZT".to_owned()));
    }
    let preflight = bonsai::round_payment(
        bytes,
        crate::coin_type(policy.network),
        policy.max_actions_per_pool,
    )
    .map_err(|error| match error {
        PqError::ResourceLimit => SpendError::ResourceCollections,
        PqError::UnreviewableMemo => SpendError::UnreviewableMemo,
        PqError::WrongNetwork => SpendError::NetworkMismatch,
        _ => SpendError::Parse("version 3 PCZT".to_owned()),
    })?;
    if preflight.consensus_branch_id != u32::from(policy.consensus_branch) {
        return Err(SpendError::UnsupportedConsensusBranch);
    }
    let params = crate::consensus_parameters::network_parameters(policy.network);
    let target = params
        .activation_height(NetworkUpgrade::Nu8)
        .ok_or(SpendError::UnsupportedConsensusBranch)?;
    let mut pczt = V3Pczt::parse(bytes, &params, target).map_err(|error| match error {
        pczt::v3::Error::WrongNetwork => SpendError::NetworkMismatch,
        pczt::v3::Error::InvalidExpiryHeight => SpendError::ExpiryOutOfRange,
        pczt::v3::Error::Inactive => SpendError::ConsensusBranchExpiry,
        other => SpendError::Parse(format!("{other:?}")),
    })?;
    // One transaction has one encoding, so the parsed fields are all the bytes.
    if *Zeroizing::new(pczt.serialize()) != bytes {
        return Err(SpendError::Parse("non-canonical version 3 PCZT".to_owned()));
    }

    let global = pczt.global();
    if global.tx_version() != V7_TX_VERSION || global.version_group_id() != V7_VERSION_GROUP_ID {
        return Err(SpendError::UnsupportedTransactionVersion);
    }
    if global.coin_type() != crate::coin_type(policy.network) {
        return Err(SpendError::NetworkMismatch);
    }
    policy
        .consensus_branch
        .validate_expiry(policy.network, global.expiry_height())
        .map_err(|error| match error {
            crate::Error::ExpiryOutOfRange => SpendError::ExpiryOutOfRange,
            _ => SpendError::ConsensusBranchExpiry,
        })?;
    if global.fallback_lock_time() != Some(0) {
        return Err(SpendError::UnsupportedShape("fallback lock time"));
    }
    if global.tx_modifiable() != 0 {
        return Err(SpendError::Modifiable);
    }
    if global.zip233_amount() != 0 || !global.proprietary().is_empty() {
        return Err(SpendError::UnsupportedShape("version 7 global"));
    }
    if pczt.has_sapling_or_orchard() {
        return Err(SpendError::UnsupportedInputPool);
    }
    let pq_account = PqAccount {
        account_index: account.account_index(),
        network: policy.network,
        commitment: account.account_commitment(),
        seed_fingerprint: transparent.seed_fingerprint(),
        transparent_account: account.transparent_account_pubkey(),
        orchard_viewing_key: account.orchard_fvk.to_bytes(),
    };
    let fee_zat = pczt
        .fee()
        .map_err(|_| SpendError::InvalidBalance)?
        .into_u64();
    let coin_funded =
        !pczt.transparent().inputs().is_empty() || !pczt.pq_transparent().inputs().is_empty();
    let MemberFacts {
        effect_hash,
        shielded_sighash,
        inputs,
        transparent_inputs,
        quantum_safe_inputs,
        outputs,
        input_dependencies,
        output_dependencies,
        transparent_outputs,
        pq_claims,
        required,
        input_zat,
        ironwood_output_zat,
        pq_output_zat,
        opaque_zero_outputs,
        action_count,
        change_index_unusual,
    } = if coin_funded {
        coins::analyze(bytes, &pq_account, &mut pczt, fee_zat)?
    } else {
        // Upstream reviews a spend only with its viewing key, which the request may
        // omit. Review a private copy that states this account's.
        let filled =
            Zeroizing::new(preflight.with_viewing_key(bytes, &pq_account.orchard_viewing_key));
        let reviewed = V3Pczt::parse(&filled, &params, target)
            .map_err(|error| SpendError::Parse(format!("{error:?}")))?;
        ironwood_member(&pczt, &reviewed, account, &pq_account, policy, fee_zat)?
    };
    if required.is_empty() || input_zat == 0 {
        return Err(SpendError::InvalidBalance);
    }
    // The cheap counts first; the shape check below repeats them with the
    // totals.
    if required.len() > policy.max_required_signatures {
        return Err(SpendError::ResourceSignatures);
    }
    if action_count > policy.max_actions_per_pool {
        return Err(SpendError::ResourceActions);
    }
    if action_count > 0 && shielded_sighash == [0; 32] {
        return Err(SpendError::ReviewBinding);
    }
    let total_output = ironwood_output_zat
        .checked_add(pq_output_zat)
        .ok_or(SpendError::Overflow)?;
    ensure_money(input_zat)?;
    ensure_money(total_output)?;
    if input_zat.checked_sub(total_output) != Some(fee_zat) {
        return Err(SpendError::InvalidBalance);
    }

    // The pinned NU8 fee rule over the same verified shapes counts the logical actions
    // that the review shows, at whatever rate the library holds. The comparison uses the
    // rate of the era.
    let rule_fee =
        bonsai::conventional_round_fee(&pczt, &params, target, action_count).map_err(pq_error)?;
    let rule_rate = zcash_primitives::transaction::fees::zip317::MARGINAL_FEE.into_u64();
    let total_actions = usize::try_from(rule_fee / rule_rate).map_err(|_| SpendError::Overflow)?;
    if rule_fee % rule_rate != 0 || total_actions < action_count {
        return Err(SpendError::UnsupportedShape("version 7 fee rule"));
    }
    let conventional_fee_zat = conventional_fee(policy.consensus_branch, total_actions)?;
    // A Bonsai signature pays for its byte weight. That weight is not a
    // collection of actions and cannot drive allocations or the action bound.
    let total_actions = if quantum_safe_inputs.is_empty() {
        total_actions
    } else {
        action_count
            + quantum_safe_inputs
                .len()
                .max(pczt.transparent().outputs().len() + pczt.pq_transparent().outputs().len())
    };
    // Vault's one shape check, with the version 7 review items.
    let listed = |pool: ReviewPool, quantum_safe: bool| {
        outputs
            .iter()
            .filter(|output| {
                output.pool == pool
                    && (output.receiver_kind == ReceiverKind::QuantumSafe) == quantum_safe
            })
            .count()
    };
    policy.check_shape(&SpendShape {
        ironwood_actions: action_count,
        transparent_inputs: transparent_inputs.len(),
        transparent_outputs: listed(ReviewPool::Transparent, false),
        quantum_safe_inputs: quantum_safe_inputs.len(),
        quantum_safe_outputs: listed(ReviewPool::Transparent, true),
        transparent_actions: total_actions - action_count,
        required_signatures: required.len(),
        review_items: ReviewItemRule::Version7 {
            valued_ironwood_outputs: listed(ReviewPool::Ironwood, false),
        },
        ..SpendShape::default()
    })?;
    debug_assert_eq!(
        listed(ReviewPool::Transparent, false)
            + listed(ReviewPool::Transparent, true)
            + listed(ReviewPool::Ironwood, false),
        outputs.len()
    );
    let transparent_actions = total_actions - action_count;
    let external_payment_zat = outputs
        .iter()
        .filter(|output| {
            matches!(
                output.role,
                OutputRole::ExternalPayment
                    | OutputRole::OwnedExternalPayment
                    | OutputRole::ClaimedOwnPayment
            )
        })
        .try_fold(0u64, |sum, output| sum.checked_add(output.amount_zat))
        .ok_or(SpendError::Overflow)?;
    let external_debit_zat = outputs
        .iter()
        .filter(|output| output.role.leaves_account())
        .try_fold(fee_zat, |sum, output| sum.checked_add(output.amount_zat))
        .ok_or(SpendError::Overflow)?;

    let mut review = SpendReview {
        schema_version: SPEND_REVIEW_SCHEMA_VERSION,
        request_id: *request_id.as_bytes(),
        request_digest: *request_digest.as_bytes(),
        network: policy.network.into(),
        account_commitment: *account_commitment.as_bytes(),
        transaction_version: V7_TX_VERSION,
        consensus_branch_id: pczt.global().consensus_branch_id(),
        expiry_height: pczt.global().expiry_height(),
        scope,
        effect_hash,
        shielded_sighash,
        inputs,
        transparent_inputs,
        quantum_safe_inputs,
        outputs,
        opaque_zero_outputs: (opaque_zero_outputs != 0)
            .then_some(OpaqueZeroOutputCount {
                pool: ReviewPool::Ironwood,
                count: opaque_zero_outputs,
            })
            .into_iter()
            .collect(),
        pool_balances: vec![
            pool_balance(ReviewPool::Orchard, 0, 0),
            pool_balance(
                ReviewPool::Ironwood,
                if coin_funded { 0 } else { input_zat },
                ironwood_output_zat,
            ),
            pool_balance(
                ReviewPool::Transparent,
                if coin_funded { input_zat } else { 0 },
                pq_output_zat,
            ),
        ],
        fee_zat,
        conventional_fee_zat,
        fee_overpay_zat: fee_zat.saturating_sub(conventional_fee_zat),
        change_index_unusual,
        external_payment_zat,
        external_debit_zat,
        required_signatures: required,
        action_counts: vec![
            ActionCount {
                pool: ReviewPool::Transparent,
                actions: transparent_actions as u32,
            },
            ActionCount {
                pool: ReviewPool::Orchard,
                actions: 0,
            },
            ActionCount {
                pool: ReviewPool::Ironwood,
                actions: action_count as u32,
            },
        ],
        resource_usage: ResourceUsage {
            signer_pczt_bytes: bytes
                .len()
                .try_into()
                .map_err(|_| SpendError::ResourceBytes("length does not fit u32".to_owned()))?,
            total_actions: total_actions as u32,
            required_signatures: 0,
            review_protobuf_bytes: 0,
        },
    };
    review.resource_usage.required_signatures = review.required_signatures.len() as u32;
    let facts = VerifiedSpendFacts {
        effect_hash,
        shielded_sighash: review.shielded_sighash,
        shielded_inputs: input_dependencies,
        shielded_outputs: output_dependencies,
        transparent_inputs: review.transparent_inputs.clone(),
        transparent_outputs,
    };
    Ok(V7Analysis {
        pczt,
        review,
        facts,
        pq_claims,
    })
}

fn ironwood_member(
    pczt: &V3Pczt,
    with_key: &V3Pczt,
    account: &AccountContext,
    pq_account: &PqAccount,
    policy: SpendPolicy,
    fee_zat: u64,
) -> Result<MemberFacts, SpendError> {
    if !pczt.transparent().outputs().is_empty() || pczt.pq_transparent().outputs().is_empty() {
        return Err(SpendError::UnsupportedShape("version 7 outputs"));
    }

    // A keyless note of another account is a mismatch, not a malformed request.
    let unsigned = pczt
        .ironwood_bundle()
        .map_err(|error| invalid(&format!("bundle: {error:?}")))?;
    if unsigned.iter().flat_map(|b| b.actions()).any(|action| {
        action.spend().spend_auth_sig().is_none()
            && action
                .spend()
                .recipient()
                .is_some_and(|to| account.orchard_scope(&to).is_none())
    }) {
        return Err(SpendError::AccountMismatch);
    }

    // Upstream checks every action commitment, value, existing signature, funded
    // ciphertext and user address against the v7 effects.
    let shielded = with_key
        .review_shielded()
        .map_err(|error| invalid(&format!("review: {error:?}")))?;
    if !shielded.orchard.is_empty() {
        return Err(SpendError::UnsupportedInputPool);
    }
    let bundle = pczt
        .ironwood_bundle()
        .map_err(|error| invalid(&format!("bundle: {error:?}")))?
        .ok_or(SpendError::UnsupportedShape("version 7 without Ironwood"))?;
    let actions = bundle.actions();
    if actions.len() != shielded.ironwood.len() || actions.len() > policy.max_actions_per_pool {
        return Err(SpendError::ResourceActions);
    }
    if bundle.flag_byte() != IRONWOOD_FLAGS {
        return Err(invalid("Ironwood flags"));
    }

    let effects = effects(pczt, &bundle, fee_zat)?;
    let effect_hash: [u8; 32] =
        *to_txid(TxVersion::V7, BranchId::Nu8, &effects.digest(TxIdDigester)).as_ref();
    let digests = V7SignatureHashes::new(&effects, &[])
        .and_then(|hashes| hashes.shielded_sighashes(ShieldedBundleType::Ironwood))
        .map_err(|_| invalid("signature digests"))?;
    if digests.spend_auth().len() != actions.len() {
        return Err(invalid("signature digests"));
    }

    let fvk = &account.orchard_fvk;
    let fvk_bytes = fvk.to_bytes();
    // Before any output: to this account, the owner's change looks like an external
    // payment without its address.
    if shielded.ironwood.iter().any(|reviewed| {
        reviewed.alpha.is_some() && reviewed.spend_fvk.is_some_and(|key| key != &fvk_bytes)
    }) {
        return Err(SpendError::AccountMismatch);
    }

    let mut inputs = Vec::new();
    let mut outputs = Vec::new();
    let mut required = Vec::new();
    let mut input_dependencies = Vec::new();
    let mut output_dependencies = Vec::new();
    let mut input_zat = 0u64;
    let mut ironwood_output_zat = 0u64;
    let mut opaque_zero_outputs = 0u32;
    for (index, (action, reviewed)) in actions.iter().zip(&shielded.ironwood).enumerate() {
        let action_index = u32::try_from(index).map_err(|_| SpendError::Overflow)?;
        // Our own recomputation must agree with what upstream verified against.
        if reviewed.sighash != digests.spend_auth()[index] {
            return Err(invalid("signature digest"));
        }
        let spend_value = reviewed.spend_value.into_u64();
        let output_value = reviewed.output_value.into_u64();
        ensure_money(spend_value)?;
        ensure_money(output_value)?;
        input_zat = input_zat
            .checked_add(spend_value)
            .ok_or(SpendError::Overflow)?;
        ironwood_output_zat = ironwood_output_zat
            .checked_add(output_value)
            .ok_or(SpendError::Overflow)?;
        if crate::governance::tx1_balance(spend_value, output_value).is_some() {
            return Err(SpendError::UnsupportedShape("delegation-shaped payment"));
        }

        let spend = action.spend();
        match reviewed.alpha {
            // Upstream verified the signature against this action's digest.
            None => {
                if spend_value != 0 {
                    return Err(invalid(&format!(
                        "action {index}: owned spend already signed"
                    )));
                }
                if spend.verify_nullifier(None).is_err() || spend.verify_rk(None).is_err() {
                    return Err(invalid(&format!("action {index}: dummy identity")));
                }
                inputs.push(SpendInput {
                    pool: ReviewPool::Ironwood,
                    action_index,
                    value_zat: 0,
                    nullifier: spend.nullifier().to_bytes(),
                    randomized_key: spend.rk().into(),
                    authorization: InputAuthorization::PreauthorizedDummy,
                    address_source: AddressSource::Standard,
                });
            }
            Some(alpha) => {
                if alpha == [0; 32] {
                    return Err(invalid(&format!("action {index}: zero spend randomizer")));
                }
                // Upstream already refused a spend that leaves out a field.
                if reviewed.spend_fvk != Some(&fvk_bytes)
                    || spend.verify_nullifier(Some(fvk)).is_err()
                    || spend.verify_rk(Some(fvk)).is_err()
                {
                    return Err(SpendError::AccountMismatch);
                }
                let recipient = spend
                    .recipient()
                    .ok_or(SpendError::MissingData(MissingData::NoteData))?;
                if account.orchard_scope(&recipient).is_none() {
                    return Err(SpendError::AccountMismatch);
                }
                let note = Note::from_parts(
                    recipient,
                    NoteValue::from_raw(spend_value),
                    spend
                        .rho()
                        .ok_or(SpendError::MissingData(MissingData::NoteData))?,
                    spend
                        .rseed()
                        .ok_or(SpendError::MissingData(MissingData::NoteData))?,
                    *spend.note_version(),
                )
                .into_option()
                .ok_or_else(|| invalid(&format!("action {index}: invalid spend note")))?;
                required.push(SignatureLocation {
                    pool: ReviewPool::Ironwood,
                    action_index,
                });
                input_dependencies.push(VerifiedShieldedInputFact {
                    pool: ReviewPool::Ironwood,
                    action_index,
                    value_zat: spend_value,
                    recipient: recipient.to_raw_address_bytes(),
                    nullifier: spend.nullifier().to_bytes(),
                    note_commitment: ExtractedNoteCommitment::from(note.commitment()).to_bytes(),
                });
                inputs.push(SpendInput {
                    pool: ReviewPool::Ironwood,
                    action_index,
                    value_zat: spend_value,
                    nullifier: spend.nullifier().to_bytes(),
                    randomized_key: spend.rk().into(),
                    authorization: InputAuthorization::Required,
                    address_source: AddressSource::Standard,
                });
            }
        }

        let note_commitment = action.output().cmx().to_bytes();
        let recipient = Address::from_raw_address_bytes(&reviewed.recipient)
            .into_option()
            .ok_or_else(|| invalid(&format!("action {index}: output recipient")))?;
        let memo = reviewed
            .memo
            .as_ref()
            .map(pczt::orchard::MemoPlaintext::to_memo);
        if output_value == 0 {
            // Padding stays an opaque count, but never hides a nonempty memo.
            if memo.is_some_and(|memo| {
                memo.iter().any(|byte| *byte != 0)
                    && !matches!(classify_memo(memo), Ok(MemoKind::Empty))
            }) {
                return Err(invalid(&format!(
                    "action {index}: incomplete zero-output review"
                )));
            }
            opaque_zero_outputs = opaque_zero_outputs
                .checked_add(1)
                .ok_or(SpendError::Overflow)?;
            output_dependencies.push(VerifiedShieldedOutputFact {
                pool: ReviewPool::Ironwood,
                action_index,
                value_zat: 0,
                receiver: None,
                role: None,
                note_commitment,
            });
            continue;
        }
        let (role, address) = match account.orchard_scope(&recipient) {
            Some(Scope::External) => (
                OutputRole::OwnedExternalPayment,
                orchard_only_address(policy.network, &recipient),
            ),
            Some(Scope::Internal) => (
                OutputRole::OwnedInternal,
                orchard_only_address(policy.network, &recipient),
            ),
            None => {
                let address = reviewed
                    .user_address
                    .ok_or(SpendError::MissingData(MissingData::RecipientAddress))?;
                crate::verify_user_address(policy.network, address, &recipient)
                    .map_err(|error| invalid(&format!("action {index}: {error}")))?;
                (OutputRole::ExternalPayment, address.to_owned())
            }
        };
        let memo = memo.ok_or(SpendError::MissingData(MissingData::Memo))?;
        let memo_kind = match classify_memo(memo)
            .map_err(|error| invalid(&format!("action {index}: {error}")))?
        {
            MemoKind::Empty => SpendMemoKind::Empty,
            MemoKind::Text => SpendMemoKind::Text,
            MemoKind::Arbitrary => SpendMemoKind::Arbitrary,
        };
        let receiver = recipient.to_raw_address_bytes();
        output_dependencies.push(VerifiedShieldedOutputFact {
            pool: ReviewPool::Ironwood,
            action_index,
            value_zat: output_value,
            receiver: Some(receiver),
            role: Some(role),
            note_commitment,
        });
        outputs.push(SpendOutput {
            pool: ReviewPool::Ironwood,
            action_index,
            role,
            address_kind: classify_address_kind(policy.network, &address)
                .map_err(|error| invalid(&format!("action {index}: {error}")))?,
            receiver_kind: ReceiverKind::Orchard,
            address,
            receiver: receiver.to_vec(),
            amount_zat: output_value,
            memo: Some(memo.to_vec()),
            memo_kind,
        });
    }
    if required.is_empty() || input_zat == 0 {
        return Err(SpendError::UnsupportedShape(
            "version 7 without a funded spend",
        ));
    }
    if required.len() > policy.max_required_signatures {
        return Err(SpendError::ResourceSignatures);
    }

    let (pq_outputs, pq_claims) = bonsai::round_pq_outputs(pczt, pq_account).map_err(pq_error)?;
    let mut pq_output_zat = 0u64;
    for (index, output) in pq_outputs.into_iter().enumerate() {
        ensure_money(output.value)?;
        pq_output_zat = pq_output_zat
            .checked_add(output.value)
            .ok_or(SpendError::Overflow)?;
        outputs.push(SpendOutput {
            pool: ReviewPool::Transparent,
            action_index: u32::try_from(index).map_err(|_| SpendError::Overflow)?,
            role: if output.claimed_own_key {
                OutputRole::ClaimedOwnPayment
            } else {
                OutputRole::ExternalPayment
            },
            address_kind: AddressKind::QuantumSafe,
            receiver_kind: ReceiverKind::QuantumSafe,
            address: output.address,
            receiver: output.commitment.to_vec(),
            amount_zat: output.value,
            memo: None,
            memo_kind: SpendMemoKind::None,
        });
    }

    Ok(MemberFacts {
        effect_hash,
        shielded_sighash: digests.binding(),
        inputs,
        transparent_inputs: vec![],
        quantum_safe_inputs: vec![],
        outputs,
        input_dependencies,
        output_dependencies,
        transparent_outputs: vec![],
        pq_claims,
        required,
        input_zat,
        ironwood_output_zat,
        pq_output_zat,
        opaque_zero_outputs,
        action_count: actions.len(),
        change_index_unusual: false,
    })
}

/// Rebuilds the v7 effects that upstream keeps private: the Ironwood bundle, the
/// post-quantum outputs, and the value deltas that no bundle carries.
fn effects(
    pczt: &V3Pczt,
    bundle: &orchard::pczt::Bundle,
    fee_zat: u64,
) -> Result<TransactionData<Effects>, SpendError> {
    let paid = pczt
        .pq_transparent()
        .outputs()
        .iter()
        .try_fold(0u64, |sum, output| {
            sum.checked_add(output.txout().value().into_u64())
        })
        .ok_or(SpendError::Overflow)?;
    let negative = |value: u64| {
        i64::try_from(value)
            .ok()
            .and_then(|value| ZatBalance::from_i64(-value).ok())
            .ok_or(SpendError::InvalidBalance)
    };
    let mut fields = V7Fields::default();
    fields.value_deltas.transparent = negative(paid)?;
    fields.value_deltas.fee = negative(fee_zat)?;
    let effects = TransactionData::<Effects>::from_parts_v7_with_pq(
        BranchId::Nu8,
        0,
        pczt.expiry_height(),
        pczt.transparent()
            .extract_effects()
            .map_err(|_| invalid("transparent effects"))?,
        None,
        None,
        bundle
            .extract_effects()
            .map_err(|_| invalid("Ironwood effects"))?,
        fields,
        pczt.pq_transparent().extract_effects(),
    )
    .map_err(|_| invalid("effects"))?;
    effects
        .check_v7_transaction_rules()
        .map_err(|_| invalid("transaction rules"))?;
    Ok(effects)
}

/// Verifies one exact response against the retained version 3 request: every
/// signature must authorize its action's own digest in the original PCZT.
pub(super) fn verify_response(
    validated: &ValidatedSpend,
    response: &SigningResponse,
) -> Result<(), SpendError> {
    let params = crate::consensus_parameters::network_parameters(validated.policy.network);
    let target = params
        .activation_height(NetworkUpgrade::Nu8)
        .ok_or(SpendError::UnsupportedConsensusBranch)?;
    let mut pczt = V3Pczt::parse(&validated.exact_pczt, &params, target)
        .map_err(|error| SpendError::Parse(format!("{error:?}")))?;
    if !validated.review.quantum_safe_inputs.is_empty() {
        return bonsai::round::verify(
            &mut pczt,
            &validated.review.quantum_safe_inputs,
            &response.signatures,
        )
        .map_err(pq_error);
    }
    if !validated.review.transparent_inputs.is_empty() {
        for (input, signature) in validated
            .review
            .transparent_inputs
            .iter()
            .zip(&response.signatures)
        {
            verify_transparent_input_signature(
                input,
                &signature.compact().map_err(|_| SpendError::ReviewBinding)?,
            )
            .map_err(|_| SpendError::ReviewBinding)?;
        }
        return Ok(());
    }
    for (signature, required) in response
        .signatures
        .iter()
        .zip(&validated.review.required_signatures)
    {
        if required.pool != ReviewPool::Ironwood || signature.pool != PoolId::Ironwood {
            return Err(SpendError::ReviewBinding);
        }
        let index = usize::try_from(required.action_index).map_err(|_| SpendError::Overflow)?;
        pczt.apply_ironwood_signature(
            index,
            signature.compact().map_err(|_| SpendError::ReviewBinding)?,
        )
        .map_err(|error| SpendError::Signing(format!("{error:?}")))?;
    }
    Ok(())
}

/// The keys of this account that a version 7 member's outputs claim. Signing must
/// prove each from the seed before any signature exists.
pub(super) fn claims(validated: &ValidatedSpend) -> &[PqOwnKeyClaim] {
    &validated.pq_claims
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::signing_account::SigningAccountContext;
    use vizor_vault_protocol::{ActionSignature, SigningRequest};
    use vizor_vault_test_host::pq_wallet::{EXPIRY_HEIGHT, Output, Payment, PqWallet, Receiver};

    const NOTE: u64 = 2_000_000;
    const PAID: u64 = 300_000;
    const OWN: u64 = 200_000;
    const FOREIGN: [u8; 32] = [5; 32];

    fn wallet() -> PqWallet {
        PqWallet::public("").unwrap()
    }

    /// Ironwood funds of the account pay another wallet's Quantum-Safe address and the
    /// account's own receiving key; the rest returns as Ironwood change.
    fn payment(wallet: &PqWallet, own: Output) -> Payment {
        Payment {
            inputs: vec![],
            coins: vec![],
            outputs: vec![
                Output {
                    to: Receiver::PqTransparent(FOREIGN),
                    value: Some(PAID),
                    origin: None,
                },
                own,
                Output {
                    to: wallet.own_shielded(zip32::Scope::Internal, 0).unwrap(),
                    value: None,
                    origin: None,
                },
            ],
            paths: vec![],
            memo: vec![],
            note: Some(NOTE),
            expiry_height: EXPIRY_HEIGHT,
        }
    }

    fn own_output(wallet: &PqWallet) -> Output {
        Output {
            to: Receiver::PqTransparent(wallet.commitment(0).unwrap()),
            value: Some(OWN),
            origin: Some(wallet.origin(0).unwrap()),
        }
    }

    fn context(wallet: &PqWallet) -> SigningAccountContext {
        let export = vizor_vault_test_host::round_fixture::account_from_seed(
            NetworkId::Testnet,
            wallet.seed(),
        )
        .unwrap();
        SigningAccountContext::from_account_export(&export).unwrap()
    }

    fn request(context: &SigningAccountContext, pczt: Vec<u8>) -> SigningRequest {
        SigningRequest::new(
            RequestId::new([4; 32]),
            NetworkId::Testnet,
            context.account_context().account_commitment(),
            pczt,
        )
        .unwrap()
    }

    fn policy() -> SpendPolicy {
        SpendPolicy::provisional_exact(NetworkId::Testnet, crate::SupportedConsensusBranch::Nu8)
    }

    /// Signs every required action as the native signer does, from the seed.
    fn sign(wallet: &PqWallet, validated: &ValidatedSpend) -> Vec<ActionSignature> {
        let signed = wallet.sign_own_ironwood(validated.pczt()).unwrap();
        validated
            .required_signatures()
            .iter()
            .map(|location| {
                let (_, signature) = signed
                    .iter()
                    .find(|(index, _)| *index == location.action_index)
                    .unwrap();
                ActionSignature {
                    pool: PoolId::Ironwood,
                    action_index: location.action_index,
                    signature: (*signature).into(),
                }
            })
            .collect()
    }

    fn response(validated: &ValidatedSpend, signatures: Vec<ActionSignature>) -> SigningResponse {
        SigningResponse::new(
            *validated.request_id(),
            validated.account_commitment(),
            *validated.request_digest(),
            *validated.review_hash(),
            signatures,
        )
        .unwrap()
    }

    #[test]
    fn an_ironwood_payment_to_quantum_safe_addresses_is_reviewed_signed_and_verified() {
        let wallet = wallet();
        let unsigned = wallet
            .build_spending_own_note(&payment(&wallet, own_output(&wallet)))
            .unwrap();
        let context = context(&wallet);
        let bytes = unsigned.pczt.clone();
        assert_eq!(
            crate::bounded::inspect_purpose(&bytes, PROVISIONAL_MAX_SIGNER_PCZT_BYTES).unwrap(),
            crate::bounded::PcztPurpose::Payment
        );
        assert_eq!(
            crate::SupportedConsensusBranch::from_pczt(&bytes, PROVISIONAL_MAX_SIGNER_PCZT_BYTES)
                .unwrap(),
            crate::SupportedConsensusBranch::Nu8
        );
        let validated = context
            .validate_member(policy(), &request(&context, bytes), SpendScope::Single)
            .unwrap();
        let review = validated.review();
        assert!(validated.is_v7());
        assert_eq!(review.transaction_version, V7_TX_VERSION);
        assert_eq!(review.fee_zat, unsigned.fee);
        assert_eq!(review.conventional_fee_zat, 5_000);
        assert!(review.fee_above_standard());

        let quantum_safe: Vec<_> = review
            .outputs
            .iter()
            .filter(|output| output.receiver_kind == ReceiverKind::QuantumSafe)
            .collect();
        assert_eq!(quantum_safe.len(), 2);
        assert_eq!(quantum_safe[0].role, OutputRole::ExternalPayment);
        assert_eq!(quantum_safe[0].receiver, FOREIGN);
        assert_eq!(quantum_safe[0].amount_zat, PAID);
        assert_eq!(quantum_safe[1].role, OutputRole::ClaimedOwnPayment);
        assert_eq!(quantum_safe[1].receiver, wallet.commitment(0).unwrap());
        assert!(quantum_safe.iter().all(|output| {
            output.pool == ReviewPool::Transparent
                && output.address_kind == AddressKind::QuantumSafe
                && output.memo.is_none()
        }));
        let change = NOTE - PAID - OWN - unsigned.fee;
        assert!(review.outputs.iter().any(|output| {
            output.pool == ReviewPool::Ironwood
                && output.role == OutputRole::OwnedInternal
                && output.amount_zat == change
        }));
        // A claimed own key cannot be proven before signing, so it counts as leaving.
        assert_eq!(review.external_debit_zat, PAID + OWN + unsigned.fee);
        assert_eq!(validated.pq_own_key_claims().len(), 1);
        assert_eq!(review.required_signatures.len(), 1);
        assert_eq!(review.required_signatures[0].pool, ReviewPool::Ironwood);

        let signatures = sign(&wallet, &validated);
        verify_spend_response(&validated, &response(&validated, signatures.clone())).unwrap();
        let mut forged = signatures;
        forged[0].signature[0] ^= 1;
        assert!(verify_spend_response(&validated, &response(&validated, forged)).is_err());

        // Revalidation of the retained bytes reproduces the approved review.
        let hash = *validated.review_hash();
        assert_eq!(*validated.revalidate_exact().unwrap().review_hash(), hash);
    }

    fn parse(bytes: &[u8]) -> V3Pczt {
        V3Pczt::parse_on_device(bytes, zcash_protocol::consensus::NetworkType::Test).unwrap()
    }

    /// Replaces the one field with these bytes.
    fn replaced(pczt: &[u8], field: &[u8], with: &[u8]) -> Vec<u8> {
        let at = pczt
            .windows(field.len())
            .position(|bytes| bytes == field)
            .unwrap();
        [&pczt[..at], with, &pczt[at + field.len()..]].concat()
    }

    #[test]
    fn a_request_without_the_viewing_key_has_the_same_review() {
        let wallet = wallet();
        let context = context(&wallet);
        let unsigned = wallet
            .build_spending_own_note(&payment(&wallet, own_output(&wallet)))
            .unwrap();
        let stated = unsigned.finalize(&unsigned.draft).unwrap();
        let omitted = wallet.without_viewing_key(&stated).unwrap();
        // Neither the key nor its parts nk and rivk are left.
        let key = wallet.orchard_viewing_key().unwrap();
        for part in [&key[32..64], &key[64..]] {
            assert!(stated.windows(32).any(|bytes| bytes == part));
            assert!(!omitted.windows(32).any(|bytes| bytes == part));
        }
        assert_eq!(stated.len() - omitted.len(), key.len());

        let review = |pczt: Vec<u8>| {
            context
                .validate_member(policy(), &request(&context, pczt), SpendScope::Single)
                .unwrap()
                .review()
                .clone()
        };
        let (mut stated, omitted) = (review(stated), review(omitted));
        assert_ne!(stated.request_digest, omitted.request_digest);
        stated.request_digest = omitted.request_digest;
        stated.resource_usage = omitted.resource_usage.clone();
        assert_eq!(stated, omitted);
    }

    #[test]
    fn a_request_without_the_viewing_key_is_bound_to_the_selected_account() {
        let wallet = wallet();
        let context = context(&wallet);
        let unsigned = wallet
            .build_spending_own_note(&payment(&wallet, own_output(&wallet)))
            .unwrap();
        let refusal = |context: &SigningAccountContext, pczt: Vec<u8>| {
            context
                .validate_member(policy(), &request(context, pczt), SpendScope::Single)
                .err()
        };
        let other = PqWallet::public("other").unwrap();
        assert_eq!(
            refusal(&self::context(&other), unsigned.pczt.clone()),
            Some(SpendError::AccountMismatch)
        );
        // A stated key of another account is never replaced by the selected one.
        let stated = unsigned.finalize(&unsigned.draft).unwrap();
        assert!(
            refusal(
                &context,
                replaced(
                    &stated,
                    &wallet.orchard_viewing_key().unwrap(),
                    &other.orchard_viewing_key().unwrap(),
                ),
            )
            .is_some()
        );

        let bundle = parse(&unsigned.pczt).ironwood_bundle().unwrap().unwrap();
        let spend = |signed: bool| {
            bundle
                .actions()
                .iter()
                .map(|action| action.spend())
                .find(|spend| spend.spend_auth_sig().is_some() == signed)
                .unwrap()
        };
        // The note, its nullifier and the randomized key must be the account's.
        let own = spend(false);
        for (name, field) in [
            ("rho", own.rho().unwrap().to_bytes()),
            ("rseed", *own.rseed().unwrap().as_bytes()),
            ("alpha", own.alpha().unwrap().to_bytes()),
        ] {
            let mut other = [0; 32];
            other[0] = 2;
            let refused = refusal(&context, replaced(&unsigned.pczt, &field, &other));
            assert!(
                matches!(&refused, Some(SpendError::InvalidCommitment(error)) if error.contains("InvalidIronwood")),
                "{name}: {refused:?}"
            );
        }

        // Padding is checked with its own key: it cannot leave the key out, and it is
        // not the account's to sign.
        let padding = spend(true);
        let key = padding.fvk().as_ref().unwrap().to_bytes();
        let signature: [u8; 64] = padding.spend_auth_sig().as_ref().unwrap().into();
        assert!(
            refusal(
                &context,
                replaced(&unsigned.pczt, &[&[1][..], &key].concat(), &[0]),
            )
            .is_some()
        );
        assert_eq!(
            refusal(
                &context,
                replaced(&unsigned.pczt, &[&[1][..], &signature].concat(), &[0]),
            ),
            Some(SpendError::AccountMismatch)
        );
    }

    #[test]
    fn a_false_own_quantum_safe_claim_reviews_but_fails_the_seed_proof() {
        let wallet = wallet();
        let other = PqWallet::public("other").unwrap();
        let mut origin = wallet.origin(0).unwrap();
        origin.public_key = other.origin(0).unwrap().public_key;
        let false_claim = Output {
            to: Receiver::PqTransparent(other.commitment(0).unwrap()),
            value: Some(OWN),
            origin: Some(origin),
        };
        let unsigned = wallet
            .build_spending_own_note(&payment(&wallet, false_claim))
            .unwrap();
        let context = context(&wallet);
        let validated = context
            .validate_member(
                policy(),
                &request(&context, unsigned.pczt),
                SpendScope::Single,
            )
            .unwrap();
        let claims = validated.pq_own_key_claims();
        assert_eq!(claims.len(), 1);
        let account = PqAccount {
            account_index: context.account_context().account_index(),
            network: NetworkId::Testnet,
            commitment: context.account_context().account_commitment(),
            seed_fingerprint: context.transparent_context().seed_fingerprint(),
            transparent_account: context.account_context().transparent_account_pubkey(),
            orchard_viewing_key: context.account_context().orchard_fvk_bytes(),
        };
        assert_eq!(
            bonsai::prove_own_keys(wallet.seed(), &account, claims),
            Err(PqError::NotOwned)
        );

        // The true claim proves.
        let unsigned = wallet
            .build_spending_own_note(&payment(&wallet, own_output(&wallet)))
            .unwrap();
        let validated = context
            .validate_member(
                policy(),
                &request(&context, unsigned.pczt),
                SpendScope::Single,
            )
            .unwrap();
        bonsai::prove_own_keys(wallet.seed(), &account, validated.pq_own_key_claims()).unwrap();
    }

    #[test]
    fn a_version_7_member_is_refused_before_nu8() {
        let wallet = wallet();
        let context = context(&wallet);
        let unsigned = wallet
            .build_spending_own_note(&payment(&wallet, own_output(&wallet)))
            .unwrap();
        let nu7 = SpendPolicy::provisional_exact(
            NetworkId::Testnet,
            crate::SupportedConsensusBranch::Nu7,
        );
        assert_eq!(
            context
                .validate_member(nu7, &request(&context, unsigned.pczt), SpendScope::Single)
                .err(),
            Some(SpendError::UnsupportedShape("version 7 payment before NU8"))
        );
    }
}

#[cfg(test)]
#[path = "v7/coin_tests.rs"]
mod coin_tests;
