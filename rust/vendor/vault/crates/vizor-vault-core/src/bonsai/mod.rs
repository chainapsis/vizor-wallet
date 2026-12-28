//! Review and signing of one experimental post-quantum transparent transaction, and
//! export of the public keys and the address a wallet receives at.
//!
//! A transaction spends a few post-quantum coins, or spends ordinary transparent coins
//! of the account to its own post-quantum key or to another wallet's post-quantum
//! address. Spent post-quantum coins can also move to the account's own transparent or
//! shielded balance, or pay another wallet's Ironwood receiver.
//!
//! Review and signing use the selected account's network and require the request,
//! transaction and account key origins to agree with it.
//!
//! Review and signing run the same checks over the same request bytes. A review
//! commits to the whole request; signing recomputes it and refuses any difference.
//!
//! Review has no seed, so it cannot prove that a post-quantum key belongs to this
//! account. It reports such claims as claims. Signing proves every one of them
//! before it signs, so no signature exists for a review that showed a false claim.

mod keys;
mod move_in;
pub(crate) mod round;
pub use round::sign_coin_member;
mod preflight;
mod shielding;
mod transparent_key;

#[cfg(test)]
mod signature_tests;

pub use keys::{account_keys, prepare_receive_address, receive_address};
pub(crate) use preflight::round_payment;
pub(crate) use shielding::ACTIONS as SHIELDING_ACTIONS;

use crate::consensus_parameters::network_parameters;
use pczt::v3::Pczt;
use secrecy::SecretVec;

use transparent::{
    address::{Script, TransparentAddress},
    pq::{ParameterSet, single_key},
};
use vizor_vault_protocol::{AccountCommitment, ActionSignature, NetworkId, PoolId};
use zakura_pq_keys::{
    PqKeyIndex, PqKeyOrigin, PqKeyPolicy, PqKeyScope, PqSignRequest, PqSigner as _, SeedPqSigner,
};
use zcash_address::{
    ToAddress as _, ZcashAddress,
    unified::{PqReceiver, PqScheme, pq_lookup},
};
use zcash_primitives::transaction::{
    fees::{FeeRule as _, transparent::InputSize, zip317::FeeRule},
    pq::{
        pczt::{KeyOrigin, Output as PqOutput, ParseError},
        pq_input_size, single_key_script_sig_len,
    },
    v7::PqTxOut,
};
use zcash_protocol::consensus::{
    BlockHeight, Network, NetworkConstants, NetworkUpgrade, Parameters,
};
use zeroize::{Zeroize as _, Zeroizing};
#[cfg(test)]
use zip32::AccountId;

/// The ZIP that defines the single-key tree this account's keys derive in.
const ZIP_333: u32 = 333;

/// Why a request was refused. Carries no request data.
#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
pub enum PqError {
    #[error("the request contains a memo that cannot be reviewed")]
    UnreviewableMemo,
    #[error("the request or transaction is for another network")]
    WrongNetwork,
    #[error("the request is for another account")]
    WrongAccount,
    #[error("the request is malformed")]
    Malformed,
    #[error("the request exceeds a resource limit")]
    ResourceLimit,
    #[error("the request contains something this signer does not review")]
    Unsupported,
    #[error("a request must spend one to sixteen post-quantum coins or only ordinary coins")]
    InputCount,
    #[error("the spent outpoint is null or duplicated")]
    Outpoint,

    #[error("a key origin is missing or foreign")]
    KeyOrigin,
    #[error("a claimed key does not own its coin")]
    NotOwned,
    #[error("the amounts are invalid")]
    Amounts,
    #[error("the expiry height is out of range")]
    ExpiryOutOfRange,
    #[error("the transaction expires before NU8 can be active")]
    ExpiresBeforeActivation,
    #[error("the request differs from the approved review")]
    ReviewChanged,
    #[error("signing failed")]
    Signing,
}

/// The signing account. Review takes it from viewing data; signing from the seed.
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct PqAccount {
    pub account_index: vizor_vault_protocol::VaultAccountIndex,
    pub network: NetworkId,
    pub commitment: AccountCommitment,
    pub seed_fingerprint: [u8; 32],
    /// The BIP 44 account public key: its chain code, then its compressed key.
    pub transparent_account: [u8; 65],
    /// The raw Orchard full viewing key, which also views Ironwood.
    pub orchard_viewing_key: [u8; 96],
}

impl PqAccount {
    fn params(&self) -> Network {
        network_parameters(self.network)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum PqOutputKind {
    Transparent = 1,
    PqTransparent = 2,
    /// Returns to a transparent address that review proves ours.
    TransparentChange = 3,
    /// Becomes a shielded note that review proves ours.
    Shielded = 4,
    /// The intermediate output of A, owned by the account and spent by B.
    Ephemeral = 5,
    /// An authenticated Ironwood payment outside the selected account.
    ShieldedPayment = 6,
    /// As `Shielded`, but to one of the account's own receiving addresses.
    ShieldedReceive = 7,
}

/// One output, described only by what the transaction itself commits to.
pub struct CoinOutput {
    kind: PqOutputKind,
    address: String,
    value: u64,
    claimed_own_key: bool,
    unusual_index: bool,
}

impl CoinOutput {
    pub const fn kind(&self) -> PqOutputKind {
        self.kind
    }

    /// A transparent address, or the unified address of the single PQ or Orchard receiver.
    pub fn address(&self) -> &str {
        &self.address
    }

    pub const fn value(&self) -> u64 {
        self.value
    }

    /// Whether the host claims that this account owns the PQ output. A review cannot
    /// prove it; signing refuses the request if it is false.
    pub const fn is_claimed_own_key(&self) -> bool {
        self.claimed_own_key
    }
}

impl Drop for CoinOutput {
    fn drop(&mut self) {
        self.address.zeroize();
    }
}

fn sign_pq_coins(
    seed: &SecretVec<u8>,
    params: Network,
    coins: &[PqCoin],
) -> Result<Vec<ActionSignature>, PqError> {
    if coins.is_empty() || coins.len() > vizor_vault_protocol::signing_limits::MAX_PQ_INPUTS {
        return Err(PqError::InputCount);
    }
    let (mut permits, helpers) = crate::worker_budget::acquire_up_to(coins.len().saturating_sub(1));
    if helpers == 0 {
        return sign_chunk(seed, params, coins, 0);
    }
    // Borrow the same secret owner. All workers join before any result
    // escapes, including on spawn failure or unwind. Each chunk checks its
    // canonical signatures and keeps the absolute input order.
    let lanes = helpers + 1;
    let size = coins.len().div_ceil(lanes);
    std::thread::scope(|scope| {
        enum ChunkJob<'scope, 'a> {
            Spawned(std::thread::ScopedJoinHandle<'scope, Result<Vec<ActionSignature>, PqError>>),
            Inline(&'a [PqCoin], usize),
        }
        let mut chunks = coins.chunks(size).enumerate();
        let (_, first) = chunks.next().expect("non-empty coins");
        let mut jobs = Vec::with_capacity(helpers);
        for (i, chunk) in chunks {
            let offset = i * size;
            let permit = permits.get_mut(i - 1).and_then(Option::take);
            if let Some(permit) = permit {
                match std::thread::Builder::new().spawn_scoped(scope, move || {
                    let _permit = permit;
                    sign_chunk(seed, params, chunk, offset)
                }) {
                    Ok(handle) => jobs.push(ChunkJob::Spawned(handle)),
                    Err(_) => jobs.push(ChunkJob::Inline(chunk, offset)),
                }
            } else {
                jobs.push(ChunkJob::Inline(chunk, offset));
            }
        }
        let mut signatures = Vec::with_capacity(coins.len());
        signatures.extend(sign_chunk(seed, params, first, 0)?);
        for job in jobs {
            let part = match job {
                ChunkJob::Spawned(handle) => handle.join().map_err(|_| PqError::Signing)??,
                ChunkJob::Inline(chunk, offset) => sign_chunk(seed, params, chunk, offset)?,
            };
            signatures.extend(part);
        }
        Ok(signatures)
    })
}

// The upstream request type owns plain Vecs. Erase the message copies on
// every worker exit, including signer errors and unwinding.
struct SigningRequests(Vec<PqSignRequest>);

impl Drop for SigningRequests {
    fn drop(&mut self) {
        for request in &mut self.0 {
            request.message.zeroize();
            request.ctx.zeroize();
        }
    }
}

fn sign_chunk(
    seed: &SecretVec<u8>,
    params: Network,
    coins: &[PqCoin],
    offset: usize,
) -> Result<Vec<ActionSignature>, PqError> {
    let mut requests = SigningRequests(Vec::with_capacity(coins.len()));
    for PqCoin { key, message } in coins {
        requests.0.push(PqSignRequest {
            origin: *key,
            message: message.digest.to_vec(),
            ctx: message.context.to_vec(),
        });
    }
    let signed: Vec<_> = signer(seed, params)?
        .sign(&requests.0)
        .map_err(|_| PqError::Signing)?
        .into_iter()
        .map(|signature| Zeroizing::new(signature.0))
        .collect();
    if signed.len() != coins.len() {
        return Err(PqError::Signing);
    }
    let mut signatures = Vec::with_capacity(coins.len());
    for (index, (PqCoin { message, .. }, signature)) in (offset..).zip(coins.iter().zip(&signed)) {
        verify_signature_result(message, signature)?;
        signatures.push(ActionSignature {
            pool: PoolId::QuantumSafe,
            action_index: u32::try_from(index).map_err(|_| PqError::InputCount)?,
            signature: signature.to_vec().into(),
        });
    }
    Ok(signatures)
}

fn verify_signature_result(message: &SigningMessage, signature: &[u8]) -> Result<(), PqError> {
    // This includes verification and additionally requires the smallest qualifying counters.
    if transparent::pq::bonsai::is_canonical(
        &message.public_key,
        &message.digest,
        message.context,
        signature,
    ) {
        Ok(())
    } else {
        Err(PqError::Signing)
    }
}

fn nu8_target(params: Network) -> Result<BlockHeight, PqError> {
    params
        .activation_height(NetworkUpgrade::Nu8)
        .ok_or(PqError::Unsupported)
}

fn signer(seed: &SecretVec<u8>, params: Network) -> Result<SeedPqSigner<'_>, PqError> {
    SeedPqSigner::new(seed, &params, nu8_target(params)?).map_err(|_| PqError::Signing)
}

/// What upstream computed from the transaction's effects for one PQ input.
struct SigningMessage {
    public_key: Vec<u8>,
    digest: [u8; 32],
    context: &'static [u8],
}

/// One PQ input: the key that the host says owns it, and what that key signs.
struct PqCoin {
    key: PqKeyOrigin,
    message: SigningMessage,
}

/// What the host says about a coin: that this account's key owns it.
struct Claim {
    key: PqKeyOrigin,
    commitment: [u8; 32],
}

/// What signing needs from the kind of spend that was checked.
enum Signing {
    PqCoins(Vec<PqCoin>),
    MoveIn(Vec<move_in::Input>),
}

/// One kind of spend, checked except for its fee.
struct Spent {
    input_value: u64,
    outputs: Vec<CoinOutput>,
    claims: Vec<Claim>,
    signing: Signing,
}

/// The pinned NU8 fee rule for an ordinary round payment's verified shapes.
pub(crate) fn conventional_round_fee(
    pczt: &Pczt,
    params: &Network,
    target: BlockHeight,
    ironwood_actions: usize,
) -> Result<u64, PqError> {
    conventional_fee(pczt, *params, target, ironwood_actions)
}

/// Applies the pinned NU8 fee rule to the same verified input and output shapes.
fn conventional_fee(
    pczt: &Pczt,
    params: Network,
    target: BlockHeight,
    ironwood_actions: usize,
) -> Result<u64, PqError> {
    let pq_sizes = pczt
        .pq_transparent()
        .inputs()
        .iter()
        .map(|input| {
            let body = input.body().ok_or(PqError::Unsupported)?;
            Ok(pq_input_size(single_key_script_sig_len(
                input.coin().parameters(),
                body.len(),
            )))
        })
        .collect::<Result<Vec<_>, PqError>>()?;
    // The policy above proved every legacy input P2PKH. Use upstream's standard
    // estimate and its v7 sighash record, exactly as the transaction builder does.
    let legacy_sizes = pczt
        .transparent()
        .inputs()
        .iter()
        .map(|_| InputSize::STANDARD_P2PKH.for_legacy_spend_at(&params, target));
    let outputs = pczt
        .transparent()
        .outputs()
        .iter()
        .map(|output| 8 + Script::from(output.script_pubkey()).serialized_size())
        .chain(std::iter::repeat_n(
            PqTxOut::SERIALIZED_SIZE,
            pczt.pq_transparent().outputs().len(),
        ));
    FeeRule::standard()
        .fee_required_with_pq(
            &params,
            target,
            legacy_sizes,
            pq_sizes,
            outputs,
            0,
            0,
            0,
            ironwood_actions,
        )
        .map(|fee| fee.into_u64())
        .map_err(|_| PqError::Amounts)
}

fn checked_coins(
    account: &PqAccount,
    pczt: &mut Pczt,
    ironwood: Option<&[shielding::SealedNote<'_>; shielding::ACTIONS]>,
) -> Result<Spent, PqError> {
    let mut claims = Vec::new();
    let mut input_value = 0u64;
    for input in pczt.pq_transparent().inputs() {
        let source = *input.prevout_txid();
        if source.is_null() {
            return Err(PqError::Outpoint);
        }

        let coin = input.coin();
        // The one key that signs. Another seed's key cannot be signed for here.
        let mut origins = input.key_origins().values();
        let origin = match (origins.next(), origins.next()) {
            (Some(origin), None) => origin,
            _ => return Err(PqError::KeyOrigin),
        };
        claims.push(claim(account, origin, *coin.commitment())?);
        input_value = input_value
            .checked_add(coin.value().into_u64())
            .ok_or(PqError::Amounts)?;
    }
    let highest = claims.iter().map(|claim| claim.key.index).max();
    let (mut outputs, change) = outputs(pczt, account, highest.ok_or(PqError::InputCount)?)?;
    if let Some(notes) = ironwood {
        outputs.extend(shielding::check(account, pczt, notes)?);
    }
    // Covers the Ironwood bundle too, except what the wallet adds after signing.
    let messages = signing_messages(pczt)?;
    if messages.len() != claims.len() {
        return Err(PqError::InputCount);
    }
    let mut coins = Vec::with_capacity(claims.len());
    for (claim, message) in claims.iter().zip(messages) {
        if commitment(&message.public_key)? != claim.commitment {
            return Err(PqError::NotOwned);
        }
        let key = claim.key;
        coins.push(PqCoin { key, message });
    }
    claims.extend(change);
    Ok(Spent {
        input_value,
        outputs,
        claims,
        signing: Signing::PqCoins(coins),
    })
}

fn map_parse(error: pczt::v3::Error) -> PqError {
    use pczt::v3::Error;
    match error {
        Error::WrongNetwork => PqError::WrongNetwork,
        Error::InvalidExpiryHeight => PqError::ExpiryOutOfRange,
        Error::Inactive => PqError::ExpiresBeforeActivation,
        Error::DuplicateInput
        | Error::InvalidPq(ParseError::NullPrevout | ParseError::DuplicatePrevout(_)) => {
            PqError::Outpoint
        }
        // `claim` refuses any scope but the external one, with the same error, so the
        // parser's own scope refusal is not reached.
        Error::InvalidPq(ParseError::InvalidKeyOrigin) | Error::UnsupportedKeyScope => {
            PqError::KeyOrigin
        }
        Error::CoinbaseTransparentOutput => PqError::Unsupported,
        Error::InvalidAmounts => PqError::Amounts,
        Error::InvalidVersion
        | Error::UnsupportedLockTime
        | Error::UnsupportedBundle
        | Error::InvalidSapling
        | Error::InvalidOrchard
        | Error::InvalidUserAddress
        | Error::MissingAnchor
        | Error::InvalidLegacy
        | Error::InvalidIronwood
        | Error::InvalidIndex => PqError::Unsupported,
        Error::InvalidEncoding
        | Error::InvalidPq(_)
        | Error::EffectsMismatch
        | Error::InvalidSignature
        | Error::Unfinalized => PqError::Malformed,
    }
}

fn commitment(public_key: &[u8]) -> Result<[u8; 32], PqError> {
    single_key::commitment(ParameterSet::Bonsai, public_key).map_err(|_| PqError::Signing)
}

/// Accepts a key origin that names a key this account could derive.
fn claim(account: &PqAccount, origin: &KeyOrigin, commitment: [u8; 32]) -> Result<Claim, PqError> {
    let policy = PqKeyPolicy::first_slice();
    let network = account.params().network_type();
    let [coin_type, account_id, scope, index] = origin.path() else {
        return Err(PqError::KeyOrigin);
    };
    if *origin.seed_fingerprint() != account.seed_fingerprint
        || origin.zip_number() != ZIP_333
        || *coin_type != network.coin_type()
        || *account_id != account.account_index.value()
        || *scope != u32::from(PqKeyScope::External.code())
        || origin.scheme() != policy.scheme.code()
        || origin.mode() != policy.profile.code()
    {
        return Err(PqError::KeyOrigin);
    }
    // A key range excludes its end, so the last index cannot be derived.
    let index = PqKeyIndex::new(*index)
        .filter(|index| *index != PqKeyIndex::MAX)
        .ok_or(PqError::KeyOrigin)?;
    Ok(Claim {
        key: keys::origin(network, account.account_index, index),
        commitment,
    })
}

/// One post-quantum output of an ordinary round payment, as review shows it.
pub(crate) struct RoundPqOutput {
    pub(crate) address: String,
    pub(crate) value: u64,
    pub(crate) commitment: [u8; 32],
    /// Whether the output names one of this account's keys. Review cannot prove it.
    pub(crate) claimed_own_key: bool,
}

/// A key of this account that an ordinary round payment claims to pay. It carries no
/// authority: signing derives the key from the seed and refuses a false claim.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct PqOwnKeyClaim {
    index: u32,
    commitment: [u8; 32],
}

/// Reviews the post-quantum outputs of an ordinary round payment. An own key must be
/// the account's receiving key, exactly as for a move-in: no post-quantum coin is
/// spent, so no spent key bounds a higher index.
pub(crate) fn round_pq_outputs(
    pczt: &Pczt,
    account: &PqAccount,
) -> Result<(Vec<RoundPqOutput>, Vec<PqOwnKeyClaim>), PqError> {
    if !pczt.transparent().outputs().is_empty() || !pczt.transparent().inputs().is_empty() {
        return Err(PqError::Unsupported);
    }
    let (reviewed, claims) = outputs(pczt, account, PqKeyIndex::ZERO)?;
    if reviewed.len() != pczt.pq_transparent().outputs().len() {
        return Err(PqError::Unsupported);
    }
    let outputs = reviewed
        .iter()
        .zip(pczt.pq_transparent().outputs())
        .map(|(output, paid)| RoundPqOutput {
            address: output.address.clone(),
            value: output.value,
            commitment: *paid.txout().commitment(),
            claimed_own_key: output.claimed_own_key,
        })
        .collect();
    let claims = claims
        .into_iter()
        .map(|claim| PqOwnKeyClaim {
            index: u32::from(claim.key.index),
            commitment: claim.commitment,
        })
        .collect();
    Ok((outputs, claims))
}

/// Evidence tied to the exact borrowed seed and claims for one authorized
/// round. No seed copy, independent signing authority or cross-round cache.
pub struct ProvenPqOwnKeys<'a> {
    seed: &'a [u8],
    account: PqAccount,
    claims: &'a [PqOwnKeyClaim],
}

impl<'a> ProvenPqOwnKeys<'a> {
    pub fn prove(
        seed: &'a [u8],
        account: PqAccount,
        claims: &'a [PqOwnKeyClaim],
    ) -> Result<Self, PqError> {
        prove_own_keys(seed, &account, claims)?;
        Ok(Self {
            seed,
            account,
            claims,
        })
    }
}

/// Derives every claimed key from the seed and refuses any claim that it does not own.
pub fn prove_own_keys(
    seed: &[u8],
    account: &PqAccount,
    claims: &[PqOwnKeyClaim],
) -> Result<(), PqError> {
    if claims.is_empty() {
        return Ok(());
    }
    let network = account.params().network_type();
    let claims = claims
        .iter()
        .map(|claim| {
            let index = PqKeyIndex::new(claim.index).ok_or(PqError::KeyOrigin)?;
            Ok(Claim {
                key: keys::origin(network, account.account_index, index),
                commitment: claim.commitment,
            })
        })
        .collect::<Result<Vec<_>, PqError>>()?;
    let seed = SecretVec::new(seed.to_vec());
    prove_ownership(&seed, account, &claims)
}

/// Re-derives the key each claim names. Only that proves ownership.
fn prove_ownership(
    seed: &SecretVec<u8>,
    account: &PqAccount,
    claims: &[Claim],
) -> Result<(), PqError> {
    let own = keys::OwnSeed::new(seed, account)?;
    let mut proven: Vec<(PqKeyIndex, [u8; 32])> = Vec::new();
    for Claim {
        key,
        commitment: claimed,
    } in claims
    {
        let owned = match proven.iter().find(|(index, _)| *index == key.index) {
            Some((_, owned)) => *owned,
            None => {
                let owned = own.commitment(key.index)?;
                proven.push((key.index, owned));
                owned
            }
        };
        if owned != *claimed {
            return Err(PqError::NotOwned);
        }
    }
    Ok(())
}

fn outputs(
    pczt: &Pczt,
    account: &PqAccount,
    highest_spent: PqKeyIndex,
) -> Result<(Vec<CoinOutput>, Vec<Claim>), PqError> {
    let network = account.params().network_type();
    let (mut reviewed, mut change) = (Vec::new(), Vec::new());
    for output in pczt.transparent().outputs() {
        let receiver = TransparentAddress::from_script_pubkey(output.script_pubkey())
            .ok_or(PqError::Unsupported)?;
        let address = match output.user_address() {
            Some(entered) => {
                use zcash_keys::address::Address;
                crate::validate_review_address_input(entered).map_err(|_| PqError::Unsupported)?;
                let parsed =
                    ZcashAddress::try_from_encoded(entered).map_err(|_| PqError::Unsupported)?;
                if parsed.encode() != *entered {
                    return Err(PqError::Unsupported);
                }
                match Address::decode(&account.params(), entered) {
                    Some(Address::Transparent(t)) if t == receiver => (),
                    Some(Address::Unified(ua)) if ua.transparent() == Some(&receiver) => (),
                    _ => return Err(PqError::Unsupported),
                }
                entered.clone()
            }
            None => match receiver {
                TransparentAddress::PublicKeyHash(hash) => {
                    ZcashAddress::from_transparent_p2pkh(network, hash)
                }
                TransparentAddress::ScriptHash(hash) => {
                    ZcashAddress::from_transparent_p2sh(network, hash)
                }
            }
            .encode(),
        };
        // Without a path it is a recipient. With one, the account's key must prove it.
        let own_key = if output.bip32_derivation().is_empty() {
            None
        } else {
            let script = Script::from(output.script_pubkey());
            Some(transparent_key::prove(
                account,
                output.bip32_derivation(),
                &script,
            )?)
        };
        reviewed.push(CoinOutput {
            kind: match own_key {
                Some(_) => PqOutputKind::TransparentChange,
                None => PqOutputKind::Transparent,
            },
            address,
            value: output.value().into_u64(),
            claimed_own_key: false,
            unusual_index: own_key.is_some_and(|key| key.unusual_index()),
        });
    }
    for output in pczt.pq_transparent().outputs() {
        let paid = output.txout();
        let ParameterSet::Bonsai = paid.parameters();
        let own = own_key(account, output)?;
        let claimed = own.is_some();
        if let Some(claim) = own {
            // A signed payment to an own PQ address can use no key index higher
            // than the highest one spent: restore watches barely past paid keys.
            if claim.key.index > highest_spent {
                return Err(PqError::KeyOrigin);
            }
            change.push(claim);
        }
        reviewed.push(CoinOutput {
            kind: PqOutputKind::PqTransparent,
            address: pq_lookup::encode(
                network,
                PqReceiver::new(PqScheme::Bonsai, *paid.commitment()),
            ),
            value: paid.value().into_u64(),
            claimed_own_key: claimed,
            unusual_index: false,
        });
    }
    if reviewed.iter().any(|output| output.value == 0) {
        return Err(PqError::Amounts);
    }
    Ok((reviewed, change))
}

/// The origin an output gives for one of this account's keys, if any. ZIP 374 tells a
/// signer to ignore origins it cannot derive from, so another seed's or another ZIP's are
/// skipped. Ours must name the very key the output pays; signing then derives it.
fn own_key(account: &PqAccount, output: &PqOutput) -> Result<Option<Claim>, PqError> {
    let mut own = None;
    for (public_key, origin) in output.key_origins() {
        if *origin.seed_fingerprint() != account.seed_fingerprint || origin.zip_number() != ZIP_333
        {
            continue;
        }
        if own.is_some() || !output.is_single_key_output_of(public_key) {
            return Err(PqError::KeyOrigin);
        }
        own = Some(claim(account, origin, *output.txout().commitment())?);
    }
    Ok(own)
}

/// Upstream computes each input's digest from the transaction's effects, which commit to
/// every spent coin. Declining to sign inside the callback keeps the signature out of
/// the PCZT.
fn signing_messages(pczt: &mut Pczt) -> Result<Vec<SigningMessage>, PqError> {
    let mut messages = Vec::new();
    pczt.sign_bonsai(|request| {
        if request.pq_input() != messages.len() {
            return Err(PqError::Malformed);
        }
        messages.push(SigningMessage {
            public_key: request.public_key().to_vec(),
            digest: *request.digest(),
            context: request.signing_context(),
        });
        Ok(None)
    })
    .map_err(|_| PqError::Malformed)?;
    Ok(messages)
}

#[cfg(test)]
mod upstream_vectors {
    use zakura_pq_keys::PqProvisioningSigner as _;

    use super::*;

    /// Index, public key and commitment for account 0 of the public seed 00..1f, from the
    /// wallet recovery vectors at zakura-core/wallet-libraries baf6b11f
    /// (`librustzcash/zcash_client_backend/src/pq_transparent/bonsai_recovery_vectors.txt`,
    /// regular Bonsai). The rc.3 signer preserves these keys; Testnet and Regtest
    /// share them.
    const VECTORS: [(u32, &str, &str); 2] = [
        (
            0,
            "59affd5a6017040de78affbbbfbf0fa6e7e348b33d674ce52ac5d1bc5f75a3daf42b8dcaca7763e6",
            "6ae42241229eec55adbbbad833c7fbd1fb71a817f43fb4da53b4f38231eb701f",
        ),
        (
            3,
            "a3aac3f4eee00489d1969dbb654bbdfb03e302f1e626092754c83db6bbb3a411f8c7e834b864d7b2",
            "72c62c56ddb4f41fe367208521b234aca233494ad1df7888b2fc005491e68c99",
        ),
    ];

    fn hex(bytes: &[u8]) -> String {
        bytes.iter().map(|byte| format!("{byte:02x}")).collect()
    }

    #[test]
    fn keys_and_commitments_match_the_wallet_recovery_vectors() {
        let seed = SecretVec::new((0..32).collect());
        for (index, public_key, key_commitment) in VECTORS {
            let range = PqKeyIndex::new(index).unwrap()..PqKeyIndex::new(index + 1).unwrap();
            let (_, keys) = signer(&seed, network_parameters(NetworkId::Testnet))
                .unwrap()
                .provision_keys(AccountId::ZERO, PqKeyPolicy::first_slice(), range)
                .unwrap();
            assert_eq!(hex(&keys[0].public_key), public_key);
            assert_eq!(
                hex(&commitment(&keys[0].public_key).unwrap()),
                key_commitment
            );
        }
    }
}
