//! Provision Vault public keys from the account QR without access to signing secrets.
use super::*;
pub(super) mod describe;
pub(super) mod linked_tex;
pub(super) mod round;
use crate::wallet::failure::{FailureCode, WalletFailure};
use rand::{rngs::OsRng, RngCore};
use std::ops::Range;
use vizor_vault_protocol::{
    signing_round::SigningRoundRequest, ActionSignature, PoolId, RequestId,
};
use zakura_pq_keys::{
    PqKeyOrigin, PqKeyScope, PqProvisioningSigner, PqPublicKeyRecord, PqSignature,
    PqSignerCapabilities,
};
use zcash_primitives::transaction::{Authorized, TransactionData};
use zcash_protocol::consensus::BranchId;
use zip32::fingerprint::SeedFingerprint;
/// Keys from the account QR. The SDK checks their seed, range and origins against the
/// account before it stores them.
struct SharedKeys {
    network: WalletNetwork,
    seed: SeedFingerprint,
    keys: Vec<PqPublicKeyRecord>,
}

impl PqSigner for SharedKeys {
    type Error = String;

    fn capabilities(&self) -> PqSignerCapabilities {
        let policy = PqKeyPolicy::first_slice();
        PqSignerCapabilities {
            network: self.network.network_type(),
            schemes: vec![policy.scheme],
            profiles: vec![policy.profile],
            max_keygen_batch: None,
            max_sign_batch: None,
        }
    }

    fn keygen_public(
        &mut self,
        account: zip32::AccountId,
        policy: PqKeyPolicy,
        range: Range<PqKeyIndex>,
    ) -> Result<Vec<PqPublicKeyRecord>, String> {
        // Field 23 fixes the policy and starting index. The containing account
        // supplies the network and ZIP 32 account. Only external keys are shared.
        let indices = range.start.index()..range.end.index();
        if indices != (0..u32::from(vizor_vault_protocol::pq_keys::ACCOUNT_QR_PQ_KEYS))
            || indices.len() != self.keys.len()
            || account != zip32::AccountId::ZERO
            || policy != PqKeyPolicy::first_slice()
            || indices.zip(&self.keys).any(|(i, key)| {
                let origin = &key.origin;
                origin.network != self.network.network_type()
                    || origin.account != account
                    || origin.policy != policy
                    || origin.scope != PqKeyScope::External
                    || origin.index.index() != i
            })
        {
            return Err("Vault public key origin does not match the requested range".into());
        }
        Ok(self.keys.clone())
    }

    fn sign(&mut self, _: &[PqSignRequest]) -> Result<Vec<PqSignature>, String> {
        Err("Vizor Vault signs Quantum-Safe payments by QR".into())
    }
}

impl PqProvisioningSigner for SharedKeys {
    fn provision_keys(
        &mut self,
        account: zip32::AccountId,
        policy: PqKeyPolicy,
        indices: Range<PqKeyIndex>,
    ) -> Result<(SeedFingerprint, Vec<PqPublicKeyRecord>), String> {
        Ok((self.seed, self.keygen_public(account, policy, indices)?))
    }
}

fn key_record(
    network: WalletNetwork,
    index: u32,
    public_key: [u8; 40],
) -> Result<PqPublicKeyRecord, String> {
    Ok(PqPublicKeyRecord {
        public_key,
        origin: PqKeyOrigin {
            network: network.network_type(),
            account: zip32::AccountId::ZERO,
            policy: PqKeyPolicy::first_slice(),
            scope: PqKeyScope::External,
            index: PqKeyIndex::new(index).ok_or("Invalid key index")?,
        },
    })
}

fn seed_fingerprint(db: &WalletDatabase, id: AccountUuid) -> Result<SeedFingerprint, String> {
    let account = db
        .get_account(id)
        .map_err(error)?
        .ok_or("Account not found")?;
    let derivation = account.source().key_derivation();
    Ok(*derivation.ok_or("Missing derivation")?.seed_fingerprint())
}

/// Gives the library keys it now watches, if the Vault already shared them.
pub(crate) fn provision_shared(
    path: &str,
    network: WalletNetwork,
    db: &mut WalletDatabase,
    id: AccountUuid,
    range: Range<PqKeyIndex>,
) -> Result<bool, String> {
    with_wallet_db_write_lock("bonsai.vault_keys", || {
        proposal_locks::require_active_session()?;
        let source = require_vault(path, network, id)?.export;
        let seed = seed_fingerprint(db, id)?;
        if source.network() != network
            || source.account_index() != 0
            || source.seed_fingerprint() != &seed.to_bytes()
        {
            return Err("Vault account derivation changed".into());
        }
        let conn = open_readonly_conn(path)?;
        let shared: bool = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM sqlite_master
             WHERE type='table' AND name='ext_vizor_bonsai_vault_keys')",
                [],
                |r| r.get(0),
            )
            .map_err(error)?;
        if !shared {
            return Ok(false);
        }
        let mut keys = vec![];
        for index in range.start.index()..range.end.index() {
            let public_key: Option<([u8; 32], [u8; 40])> = conn
                .query_row(
                    "SELECT account_commitment,public_key FROM ext_vizor_bonsai_vault_keys
                 WHERE account_uuid=?1 AND key_index=?2",
                    params![id.expose_uuid(), index],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .optional()
                .map_err(error)?;
            let Some((owner, public_key)) = public_key else {
                return Ok(false);
            };
            if &owner != source.commitment() {
                return Err("Vault key belongs to another account".into());
            }
            keys.push(key_record(network, index, public_key)?);
        }
        let mut signer = SharedKeys {
            network,
            seed,
            keys,
        };
        db.provision_pq_transparent_keys(id, &mut signer, range)
            .map_err(error)?;
        Ok(true)
    })
}

pub(super) fn require_vault(
    path: &str,
    network: WalletNetwork,
    id: AccountUuid,
) -> Result<keys::VaultSigningAccount, String> {
    keys::get_verified_vault_signing_account(path, network, &id.expose_uuid().to_string())?
        .ok_or_else(|| "Expected a verified Vizor Vault account".into())
}

const NOT_ENOUGH: &str = "Not enough Quantum-Safe funds";

/// The most Quantum-Safe coins one payment spends.
const MAX_COINS: usize = vizor_vault_protocol::signing_limits::MAX_PQ_INPUTS;

/// The dedicated conversion entry points use the same plan and owner as Send.
pub(super) fn propose_move(
    path: &str,
    uuid: &str,
    flow: &str,
    to: String,
    funding: Funding,
) -> Result<(send::ProposalResult, u64, String), String> {
    let (quote, handle, _) =
        plan(path, uuid, &to, None, Some(flow), funding, MaxScope::Vault).map_err(|e| e.message)?;
    Ok((
        send::ProposalResult {
            proposal_id: handle.ok_or("Missing Vault proposal")?,
            needs_sapling_params: false,
            fee_zatoshi: quote.fee.into_u64(),
        },
        quote.recipient_value.into_u64(),
        to,
    ))
}

fn request_id() -> RequestId {
    let mut id = [0; 32];
    OsRng.fill_bytes(&mut id);
    RequestId::new(id)
}

/// Keeps the coins that pay this quote. An exact payment spends the smallest coin that
/// covers it, then tries larger prefixes in descending value order. Max chooses the
/// best net amount after fees within the input limit for that signature family.
pub(super) fn select_coins(
    source: &mut Inputs,
    amount: Option<Zatoshis>,
    quote: impl Fn(&[SelectedCoin], PaymentAmount) -> Result<QuotedPayment, payment::PaymentError>,
) -> Result<QuotedPayment, WalletFailure> {
    let insufficient = if source.legacy.is_empty() {
        NOT_ENOUGH
    } else {
        "Not enough transparent funds"
    };
    let attempt = |coins: &[SelectedCoin], amount| match quote(coins, amount) {
        Ok(quoted) => Ok(Some(quoted)),
        Err(payment::PaymentError::InsufficientFunds) => Ok(None),
        Err(e) => Err(format!("Quantum-Safe payment: {e:?}")),
    };
    let limit = if source.legacy.is_empty() {
        source.largest_pq_first();
        MAX_COINS
    } else {
        let limit = vizor_vault_protocol::signing_limits::MAX_PQ_TRANSPARENT_INPUTS;
        conversion::largest_legacy(source, limit);
        limit
    };
    let most = source.selected.len().min(limit);
    let signable_max = || -> Result<_, WalletFailure> {
        let mut best: Option<(QuotedPayment, usize)> = None;
        for count in 1..=most {
            let Some(quoted) = attempt(&source.selected[..count], PaymentAmount::Max)? else {
                continue;
            };
            if best
                .as_ref()
                .is_none_or(|(best, _)| quoted.recipient_value > best.recipient_value)
            {
                best = Some((quoted, count));
            }
        }
        best.ok_or_else(|| insufficient.into())
    };
    let Some(value) = amount else {
        let (quoted, count) = signable_max()?;
        source.truncate(count);
        return Ok(quoted);
    };
    let exact = PaymentAmount::Exact(value);
    for i in (0..source.selected.len()).rev() {
        if let Some(quoted) = attempt(&source.selected[i..=i], exact)? {
            source.keep(i);
            return Ok(quoted);
        }
    }
    // Keep pricing past the signing limit only to find the first prefix
    // that covers the payment. Legacy inputs were already capped above.
    for count in 2..=source.selected.len() {
        if let Some(quoted) = attempt(&source.selected[..count], exact)? {
            if count > limit {
                let (max, _) = signable_max()?;
                return Err(signer_limit_for("Vizor Vault", limit, count, &max));
            }
            source.truncate(count);
            return Ok(quoted);
        }
    }
    Err(insufficient.into())
}

pub(super) fn checked_request(r: &Request) -> Result<&SigningRoundRequest, String> {
    let bound = r.vault.as_ref().ok_or("Expected a Vault payment")?;
    let req = bound.signing_request();
    let account = require_vault(&r.path, r.network, r.account)?;
    if req.account_commitment() != account.commitment
        || req.network() != account.export.protocol_network()
        || req.children().len() != 1 + usize::from(r.tex.is_some())
        || !bound.matches_original(&r.envelope)
    {
        return Err("This payment changed. Review it again".into());
    }
    Ok(req)
}

/// A reviewed v7 proposal has exactly one QR round. The shared request
/// store excludes duplicate preparations and software execution.
pub(crate) struct V7Round {
    handle: u64,
    request: Request,
    response: Option<zeroize::Zeroizing<Vec<u8>>>,
}

fn request_error(failure: WalletFailure) -> String {
    match failure.code {
        Some(FailureCode::RetryAfterRecovery) => "vault_request_network_unavailable".into(),
        Some(FailureCode::PaymentBranchChanged) => "vault_request_branch_changed".into(),
        Some(FailureCode::PaymentExpired) => super::super::vault_send::EXPIRED_RESPONSE.into(),
        _ => failure.message,
    }
}

impl V7Round {
    pub(crate) async fn prepare_for_signing(
        path: &str,
        url: &str,
        handle: u64,
        flow: &str,
        network: &str,
        account: &str,
    ) -> Result<Option<Self>, String> {
        proposal_locks::require_active_session()?;
        // Leave the proposal ready across the RPC. An unavailable server
        // must neither consume the review nor hold a lock during retry.
        let wallet_network = {
            let requests = REQUESTS.lock().map_err(error)?;
            let Some(r) = requests.get(&handle) else {
                return Ok(None);
            };
            Self::require_ready(r, path, flow, network, account)?;
            r.network
        };
        let payment = signing_payment_target(url, wallet_network)
            .await
            .map_err(request_error)?;
        // Recheck ownership after the await, including cancellation or
        // another signing session having taken the proposal.
        Self::claim(path, handle, flow, network, account, Some(&payment))?
            .map(Some)
            .ok_or_else(|| "Proposal not found".into())
    }

    fn require_ready(
        r: &Request,
        path: &str,
        flow: &str,
        network: &str,
        account: &str,
    ) -> Result<(), String> {
        if r.path != path
            || r.flow != flow
            || r.state != RequestState::Ready
            || r.network != keys::parse_network(network)?
            || r.account != keys::parse_account_uuid(account)?
            || r.vault.is_none()
        {
            return Err("Proposal owner or state mismatch".into());
        }
        Ok(())
    }

    #[cfg(test)]
    fn prepare(
        path: &str,
        handle: u64,
        flow: &str,
        network: &str,
        account: &str,
    ) -> Result<Option<Self>, String> {
        Self::claim(path, handle, flow, network, account, None)
    }

    fn claim(
        path: &str,
        handle: u64,
        flow: &str,
        network: &str,
        account: &str,
        payment: Option<&zcash_client_backend::proto::PaymentTarget>,
    ) -> Result<Option<Self>, String> {
        proposal_locks::require_active_session()?;
        let request = {
            let mut requests = REQUESTS.lock().map_err(error)?;
            let Some(r) = requests.get_mut(&handle) else {
                return Ok(None);
            };
            Self::require_ready(r, path, flow, network, account)?;
            r.state = RequestState::VaultSigning;
            r.clone()
        };
        let round = Self {
            handle,
            request,
            response: None,
        };
        if let Err(e) = round.check(None, payment) {
            discard(handle, flow)?;
            return Err(e);
        }
        Ok(Some(round))
    }

    fn check(
        &self,
        reply: Option<&[u8]>,
        payment: Option<&zcash_client_backend::proto::PaymentTarget>,
    ) -> Result<&SigningRoundRequest, String> {
        proposal_locks::require_active_session()?;
        let r = &self.request;
        let lock = stored_proposal_lock(self.handle, &r.flow)?;
        if lock.db_path != r.path || lock.network != r.network {
            return Err("Vault proposal changed".into());
        }
        if !REQUESTS
            .lock()
            .map_err(error)?
            .get(&self.handle)
            .is_some_and(|current| {
                current.state == RequestState::VaultSigning
                    && current.durable_id == r.durable_id
                    && current.path == r.path
                    && current.flow == r.flow
                    && current.account == r.account
                    && current.network == r.network
                    && current.envelope == r.envelope
                    && current.vault == r.vault
            })
        {
            return Err("Vault proposal changed".into());
        }
        let _network = crate::wallet::network::enter_pq_network(r.network);
        let db = open_wallet_db_for_read(&r.path, r.network)?;
        let height = target(&db)?;
        let mut pczt = Pczt::parse(&r.envelope, &r.network, height).map_err(|e| {
            // PCZT v3 reports both pre-activation and expiry as Inactive.
            if matches!(e, ::pczt::v3::Error::Inactive)
                && r.network
                    .is_nu_active(zcash_protocol::consensus::NetworkUpgrade::Nu8, height)
            {
                super::super::vault_send::EXPIRED_RESPONSE.to_owned()
            } else {
                format!("Invalid proposal: {e:?}")
            }
        })?;
        if let Some(payment) = payment {
            check_reviewed_payment(&pczt, payment).map_err(request_error)?;
        }
        signing_checks::inputs(&r.path, r, &pczt)?;
        let request = checked_request(r)?;
        if let Some(reply) = reply {
            apply_reply(&mut pczt, r, request, reply, height)?;
        } else {
            pczt.verify_spent_coins(&r.funding)
                .map_err(|e| format!("Invalid funding: {e:?}"))?;
        }
        Ok(request)
    }

    pub(crate) fn requires_bonsai(&self) -> Result<bool, String> {
        let r = &self.request;
        let account = require_vault(&r.path, r.network, r.account)?;
        let reviewed = round::review(&account, checked_request(r)?)?;
        // Project all signatures before showing the request. A v7 round may
        // use either the ordinary or the larger Bonsai response budget.
        let projection = reviewed
            .response_projection(vizor_vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES)
            .map_err(|_| "Vault response projection failed")?;
        if projection.canonical_bytes() > projection.limit().bytes
            || projection.fragment_count() > projection.limit().frames
        {
            return Err("vault_request_too_large".into());
        }
        Ok(reviewed.requires_bonsai())
    }

    pub(crate) fn original_count(&self) -> u32 {
        1 + u32::from(self.request.tex.is_some())
    }

    pub(crate) fn request(&self) -> Result<Vec<u8>, String> {
        if self.response.is_some() {
            return Err("Vault payment already signed".into());
        }
        self.check(None, None)?.encode().map_err(error)
    }

    pub(crate) fn accept(&mut self, body: &[u8]) -> Result<(), String> {
        if self.response.is_some() {
            return Err("Vault payment already signed".into());
        }
        self.check(Some(body), None)?;
        self.response = Some(zeroize::Zeroizing::new(body.to_vec()));
        Ok(())
    }

    pub(crate) fn cancel(&self) -> Result<(), String> {
        super::super::discard_proposal(self.handle, &self.request.flow)
    }

    pub(crate) async fn broadcast(
        &self,
        url: &str,
    ) -> Result<super::super::StoreAndBroadcastPcztsResult, WalletFailure> {
        let body = self
            .response
            .as_ref()
            .ok_or("Vault payment is not fully signed")?;
        self.check(None, None)?;
        let mut claim = claim_in_state(
            &self.request.path,
            self.handle,
            &self.request.flow,
            RequestState::VaultSigning,
        )?
        .ok_or("Proposal not found")?;
        let result = claim
            .authorize_with_channel(
                url,
                BroadcastChannel::Reuse,
                move |path, r, _, _, height| {
                    let pczt = Pczt::parse(&r.envelope, &bonsai_network(), height)
                        .map_err(|e| format!("Invalid proposal: {e:?}"))?;
                    pczt.verify_spent_coins(&r.funding)
                        .map_err(|e| format!("Invalid proposal: {e:?}"))?;
                    signing_checks::inputs(path, r, &pczt)?;
                    signed_envelope(pczt, r, body, height)
                },
            )
            .await
            .map_err(|message| {
                // A failed connection or a pre-signing tip race restores the
                // reviewed Vault proposal.
                if matches!(claim.on_drop, Some(RequestState::VaultSigning)) {
                    WalletFailure::coded(FailureCode::RetryAfterRecovery, message)
                } else {
                    WalletFailure::from(message)
                }
            })?;
        Ok(super::super::StoreAndBroadcastPcztsResult {
            txids: result.txids,
            status: result.status,
            broadcasted_count: result.broadcasted_count,
            total_count: result.total_count,
            message: result.message,
            broadcast_failure_kind: result.broadcast_failure_kind,
            frozen_pool: result.frozen_pool,
            notices: result.notices,
        })
    }
}

/// Applies the Vault's signatures, one for each coin, to the wallet's own copy of the
/// payment.
fn signed_envelope(
    mut pczt: Pczt,
    request: &Request,
    body: &[u8],
    height: BlockHeight,
) -> Result<(Vec<u8>, Option<Vec<u8>>), String> {
    let child = apply_reply(&mut pczt, request, checked_request(request)?, body, height)?;
    // A Max payment spends Ironwood even when it has no nonzero change.
    if pczt
        .ironwood_bundle()
        .map_err(|e| format!("Invalid proposal: {e:?}"))?
        .is_some()
    {
        pczt.prove(super::super::pczt::ironwood_orchard_proving_key())
            .map_err(|e| format!("Ironwood proof failed: {e:?}"))?;
    }
    Ok((pczt.serialize(), child))
}

fn apply_reply(
    pczt: &mut Pczt,
    request: &Request,
    bound: &SigningRoundRequest,
    body: &[u8],
    height: BlockHeight,
) -> Result<Option<Vec<u8>>, String> {
    let account = require_vault(&request.path, request.network, request.account)?;
    let reviewed = round::review(&account, bound)?;
    let child_key = reviewed
        .member_reviews()
        .nth(1)
        .and_then(|(_, member)| member.payment())
        .and_then(|payment| payment.transparent_inputs.first())
        .map(|input| input.pubkey);
    let verified = reviewed
        .verify_response(body)
        .map_err(|_| "Vizor Vault's signature does not match this payment")?;
    let children = verified.response().children();
    pczt.verify_spent_coins(&request.funding)
        .map_err(|e| format!("Invalid proposal: {e:?}"))?;
    let signatures = children[0].signatures();
    match signatures.first().map(|s| s.pool) {
        Some(PoolId::Ironwood) => {
            for sig in signatures {
                pczt.apply_ironwood_signature(
                    sig.action_index as usize,
                    sig.compact().map_err(error)?,
                )
                .map_err(|_| "Invalid Ironwood signature")?;
            }
        }
        Some(PoolId::Transparent) => apply_transparent(pczt, signatures)?,
        Some(PoolId::QuantumSafe) => {
            pczt.sign_bonsai(|request| {
                let signature = signatures
                    .iter()
                    .find(|s| {
                        s.pool == PoolId::QuantumSafe
                            && s.action_index as usize == request.pq_input()
                    })
                    .ok_or("Missing signature")?;
                Ok::<_, String>(Some(signature.signature.to_vec()))
            })
            .map_err(|_| "Vizor Vault's signature does not match this payment")?;
        }
        _ => return Err("Invalid v7 signatures".into()),
    }
    let Some(second) = bound.children().get(1) else {
        return Ok(None);
    };
    let bytes = second.request().pczt();
    // Check the actual signed parent, independently of the effects ID
    // computed when building the unsigned pair.
    let parent = tex::funding(&pczt.serialize(), height)?;
    let leg = request.tex.as_ref().ok_or("Missing TEX payment")?;
    let mut db = open_wallet_db_for_read(&request.path, request.network)?;
    let child = tex::payment_pczt(&mut db, request.account, leg, &parent, height)?;
    if linked_tex::signer_view(child.clone())? != bytes {
        return Err("TEX intermediate mismatch".into());
    }
    let [signature] = children[1].signatures() else {
        return Err("Expected one TEX signature".into());
    };
    let key = child_key.ok_or("Missing Vault input path")?;
    linked_tex::finalize(child, key, signature).map(Some)
}

fn apply_transparent(pczt: &mut Pczt, transparent: &[ActionSignature]) -> Result<(), String> {
    if transparent.len() != pczt.transparent().inputs().len()
        || transparent
            .iter()
            .enumerate()
            .any(|(i, s)| s.pool != PoolId::Transparent || s.action_index as usize != i)
    {
        return Err("Invalid Vault transparent signatures".into());
    }

    let keys = pczt
        .transparent()
        .inputs()
        .iter()
        .enumerate()
        .map(|(i, input)| {
            let key = input
                .bip32_derivation()
                .keys()
                .next()
                .ok_or("Missing Vault input path")?;
            Ok((i, *key))
        })
        .collect::<Result<Vec<_>, String>>()?;
    // sign_legacy_external appends SIGHASH_ALL. Verify compact replies
    // against the Wallet digest before accepting the QR or broadcasting.
    pczt.sign_legacy_external(keys.iter().copied(), |i, digest| {
        let key = secp256k1::PublicKey::from_slice(&keys[i].1)?;
        let signature = secp256k1::ecdsa::Signature::from_compact(&transparent[i].signature)?;
        signature.verify(secp256k1::Message::from_digest(digest), &key)?;
        Ok::<_, secp256k1::Error>(signature.serialize_der().to_vec())
    })
    .map_err(|_| "Invalid Vault transparent signature".into())
}

/// Lets a test replace the payment `plan` builds before Vault's request is
/// made from it. Runs once per installed edit.
#[cfg(test)]
pub(super) fn edit_parent_for_test(pczt: Pczt, height: BlockHeight) -> Pczt {
    match tests::PARENT_EDIT.with(std::cell::Cell::take) {
        Some(edit) => edit(pczt, height),
        None => pczt,
    }
}

#[cfg(test)]
include!("vault/external_verify.rs");

#[cfg(test)]
pub(crate) mod public_funding;

#[cfg(test)]
mod tests;
