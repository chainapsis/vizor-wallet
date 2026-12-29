//! Moves Quantum-Safe and transparent coins to the account's shielded balance after NU9. Nodes
//! then take new shielded notes only from a JoinSplit, so the wallet library builds a payment
//! that spends the coins into one. It can only pay the account's own new keys.
//!
//! Every call that builds such a payment is here.

use std::{cmp::Reverse, collections::BTreeMap, thread::sleep, time::Duration};

use secp256k1::{ecdsa::sign_with_noncedata, Message, PublicKey, SecretKey};
use secrecy::ExposeSecret;
use transparent::{
    address::{Script, TransparentAddress},
    pczt as legacy,
    pq::{output::SIGNING_CONTEXT, single_key},
    sighash::SIGHASH_ALL,
};
use zakura_pq_keys::{PqSignRequest, PqSigner, SeedPqSigner};
use zcash_client_backend::{
    data_api::OutputLockStore,
    pq_shielded::{
        create_with_signer, propose_mixed, Error as LibraryError, Funding, IronwoodPayment,
        IronwoodReceiver, SpendingKeys,
    },
    pq_transparent::payment::{spent_key_change, SelectedCoin},
    recovery::zakura_recovery_tree::{Pool, TreeState},
};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_primitives::transaction::{
    pq::{pczt as section, pq_input_size, single_key_script_sig, single_key_script_sig_len},
    sighash::SignableInput,
    v7::ironwood_joinsplit::Effects,
};
use zcash_protocol::TxId;
use zcash_script::script::Code;

use super::{
    super::{
        bonsai::{self, Inputs},
        send::{self, send_proposal_lock_expiry},
    },
    transfer::{spending_keys, Trees, What, TREE_ATTEMPTS},
    *,
};
use crate::wallet::{network::enter_pq_network, sync_engine::open_lwd_transport};

/// Bytes left for everything but the coins. The largest payment without any had 73,392.
const PAYMENT_BYTES: usize = 80_000;

/// The length of a P2PKH script with the longest signature that a wallet makes. The fee
/// counts it, so [`sign_legacy`] always makes one this long.
const LEGACY_SCRIPT: usize = 107;

/// The smallest change that nodes relay to a Quantum-Safe or a transparent address.
const SMALLEST_CHANGE: u64 = 57;

/// The fee of one action in zatoshi, for deciding which coins are worth their cost.
const ACTION_FEE: u64 = 400;

const NOT_ENOUGH: &str = "Not enough Quantum-Safe or transparent funds";

const ONLY_COINS: &str = "Only Quantum-Safe and transparent coins can be shielded";

/// The coins that one payment shields, and what the user reviewed.
#[derive(Clone)]
pub(super) struct Shielding {
    pub(super) coins: Inputs,
    /// Goes back to a spent key.
    change: u64,
    /// What the shielded balance gets.
    amount: u64,
    fee: u64,
}

/// A reserved [`Shielding`], with the address of the account that the user reviewed.
#[derive(Clone)]
pub(super) struct Reviewed {
    pub(super) shielding: Shielding,
    to: String,
}

/// Which of the account's coins a payment may spend.
#[derive(Clone, Copy)]
pub(in super::super) struct Sources {
    pub(in super::super) quantum_safe: bool,
    pub(in super::super) transparent: bool,
}

impl Shielding {
    /// Picks from `coins` what shields `amount`, or all that one payment can shield for `None`.
    /// Change too small to relay is shielded too.
    fn choose(
        network: WalletNetwork,
        any_recipient: orchard::Address,
        mut coins: Inputs,
        amount: Option<u64>,
    ) -> Result<Self, WalletFailure> {
        coins.take_only(&worthwhile(&coins.selected)?);
        let all = coins.clone();
        let made = Self::choose_from(network, any_recipient, coins, amount)?;
        if made.change == 0 || !made.coins.funding.iter().any(|tx| tx.is_coinbase()) {
            return Ok(made);
        }
        // Coinbase coins can't have transparent change.
        let mut others = all;
        let spendable = others.funding.iter().enumerate();
        let spendable: Vec<usize> = spendable
            .filter(|(_, tx)| !tx.is_coinbase())
            .map(|(index, _)| index)
            .collect();
        others.take_only(&spendable);
        Self::choose_from(network, any_recipient, others, amount)
    }

    /// [`Self::choose`] with the first of `coins`.
    fn choose_from(
        network: WalletNetwork,
        any_recipient: orchard::Address,
        mut coins: Inputs,
        amount: Option<u64>,
    ) -> Result<Self, WalletFailure> {
        // What the first `count` coins shield, and the fee.
        let price = |count: usize, change: u64| -> Result<Option<(u64, u64)>, String> {
            let payment = payment(network, any_recipient, &coins.selected[..count], change)?;
            let priced = payment.and_then(|payment| {
                let fee = payment.fee_inputs().minimum_fee()?.into_u64();
                Some((u64::try_from(i64::from(payment.balance())).ok()? - fee, fee))
            });
            Ok(priced)
        };
        let count = coins.selected.len();
        let Some(amount) = amount else {
            let (amount, fee) = price(count, 0)?.ok_or(NOT_ENOUGH)?;
            return Ok(Self {
                coins,
                change: 0,
                amount,
                fee,
            });
        };
        let mut total = 0;
        for count in 1..=count {
            total += value(&coins.selected[count - 1])?;
            if total <= amount {
                continue;
            }
            let Some((most, fee)) = price(count, 0)?.filter(|(most, _)| *most >= amount) else {
                continue;
            };
            let with_change = price(count, 1)?.and_then(|(_, fee)| {
                let change = total.checked_sub(amount)?.checked_sub(fee)?;
                (change >= SMALLEST_CHANGE).then_some((change, amount, fee))
            });
            let (change, amount, fee) = with_change.unwrap_or((0, most, fee));
            coins.take_only(&(0..count).collect::<Vec<_>>());
            return Ok(Self {
                coins,
                change,
                amount,
                fee,
            });
        }
        Err(NOT_ENOUGH.into())
    }
}

/// The value of a coin.
fn value(coin: &SelectedCoin) -> Result<u64, String> {
    match coin {
        SelectedCoin::Legacy { coin, .. } => Ok(coin.value().into_u64()),
        SelectedCoin::PqTransparent { coin, .. } => Ok(coin.value().into_u64()),
        _ => Err(ONLY_COINS.into()),
    }
}

/// Where the coins are that add more than they cost and fit in one payment. Quantum-Safe
/// coins come first, then the largest.
fn worthwhile(coins: &[SelectedCoin]) -> Result<Vec<usize>, String> {
    let mut found = Vec::new();
    for (index, coin) in coins.iter().enumerate() {
        let quantum_safe = matches!(coin, SelectedCoin::PqTransparent { .. });
        let size = pq_input_size(script_length(coin)?);
        // One action pays for 800 bytes of a Quantum-Safe coin, or 160 of a transparent one.
        let per_action = if quantum_safe { 800 } else { 160 };
        let cost = ACTION_FEE * size as u64 / per_action;
        let value = value(coin)?;
        if value > cost {
            found.push((!quantum_safe, Reverse(value), index, size));
        }
    }
    found.sort_unstable();
    let mut bytes = PAYMENT_BYTES;
    found.retain(|(.., size)| {
        bytes += size;
        bytes <= RELAY_LIMIT as usize
    });
    Ok(found.into_iter().map(|(_, _, index, _)| index).collect())
}

/// The length of the script that spends `coin`.
fn script_length(coin: &SelectedCoin) -> Result<usize, String> {
    match coin {
        SelectedCoin::Legacy { .. } => Ok(LEGACY_SCRIPT),
        SelectedCoin::PqTransparent {
            coin, public_key, ..
        } => {
            let body = single_key::body(coin.parameters(), public_key).map_err(invalid)?;
            Ok(single_key_script_sig_len(coin.parameters(), body.0.len()))
        }
        _ => Err(ONLY_COINS.into()),
    }
}

/// An error of the wallet library while it builds a payment.
fn invalid(error: impl std::fmt::Debug) -> String {
    format!("Shield coins: {error:?}")
}

/// The payment of `coins` to `recipient`, less `change`, which goes back to a spent key.
/// `None` if they don't cover the fee.
fn payment(
    network: WalletNetwork,
    recipient: orchard::Address,
    coins: &[SelectedCoin],
    change: u64,
) -> Result<Option<IronwoodPayment>, String> {
    let network = network.network_type();
    let (mut inputs, mut outputs) = (vec![], vec![]);
    let (mut pq_inputs, mut pq_outputs) = (vec![], vec![]);
    let (mut lengths, mut pq_lengths) = (vec![], vec![]);
    for coin in coins {
        let length = script_length(coin)?;
        match coin {
            SelectedCoin::Legacy { outpoint, coin, .. } => {
                lengths.push(length);
                let input = legacy::Input::parse(
                    *outpoint.hash(),
                    outpoint.n(),
                    None,
                    None,
                    None,
                    None,
                    coin.value().into_u64(),
                    coin.script_pubkey().0 .0.clone(),
                    None,
                    BTreeMap::new(),
                    SIGHASH_ALL,
                    BTreeMap::new(),
                    BTreeMap::new(),
                    BTreeMap::new(),
                    BTreeMap::new(),
                    BTreeMap::new(),
                    BTreeMap::new(),
                );
                inputs.push(input.map_err(invalid)?);
            }
            SelectedCoin::PqTransparent {
                outpoint,
                coin,
                public_key,
                origin,
            } => {
                pq_lengths.push(length);
                let body = single_key::body(coin.parameters(), public_key).map_err(invalid)?;
                let input = section::Input::parse(
                    *outpoint.hash(),
                    outpoint.n(),
                    None,
                    None,
                    None,
                    None,
                    coin.value().into_u64(),
                    coin.format(),
                    coin.scheme(),
                    *coin.commitment(),
                    Some(body.0),
                    BTreeMap::new(),
                    BTreeMap::from([(public_key.to_vec(), origin.clone())]),
                    BTreeMap::new(),
                );
                pq_inputs.push(input.map_err(invalid)?);
            }
            _ => return Err(ONLY_COINS.into()),
        }
    }
    if change > 0 {
        let first = coins.first().ok_or(ONLY_COINS)?;
        match (spent_key_change(network, coins).map_err(invalid)?, first) {
            (Some((to, _)), SelectedCoin::PqTransparent { coin, .. }) => {
                let output = section::Output::parse(
                    change,
                    coin.format(),
                    coin.scheme(),
                    *to.commitment(),
                    None,
                    BTreeMap::new(),
                    None,
                    BTreeMap::new(),
                );
                pq_outputs.push(output.map_err(invalid)?);
            }
            (None, SelectedCoin::Legacy { public_key, .. }) => {
                let to = Script::from(TransparentAddress::from_pubkey(public_key).script());
                let (path, other) = (BTreeMap::new(), BTreeMap::new());
                let output = legacy::Output::parse(change, to.0 .0, None, path, None, other);
                outputs.push(output.map_err(invalid)?);
            }
            _ => return Err(ONLY_COINS.into()),
        }
    }
    lengths.append(&mut pq_lengths);
    let coins = legacy::Bundle::parse(inputs, outputs).map_err(invalid)?;
    let pq_coins = section::Bundle::parse(pq_inputs, pq_outputs).map_err(invalid)?;
    let only = Funding::CoinsOnly;
    match IronwoodPayment::new(network, recipient, only, coins, pq_coins, lengths) {
        Ok(payment) => Ok(Some(payment)),
        Err(::pczt::v3::Error::InvalidAmounts) => Ok(None),
        Err(e) => Err(invalid(e)),
    }
}

/// What a software account makes a payment with: its wallet's seed and its place there.
pub(super) struct Keys {
    pub(super) network: WalletNetwork,
    pub(super) seed: SecretVec<u8>,
    pub(super) index: zip32::AccountId,
}

impl Keys {
    /// The scripts that spend `coins` in a block at `height`, transparent ones first.
    fn sign(
        &self,
        payment: &IronwoodPayment,
        effects: &Effects,
        coins: &Inputs,
        height: BlockHeight,
    ) -> Result<Vec<Script>, String> {
        let keys =
            UnifiedSpendingKey::from_seed(&self.network, self.seed.expose_secret(), self.index)
                .map_err(|e| format!("Derive the account's keys: {e:?}"))?;
        let mut signer =
            SeedPqSigner::new(&self.seed, &self.network, height).map_err(|e| e.to_string())?;
        let hashes = effects.signature_hashes().map_err(invalid)?;
        let mut scripts = Vec::new();
        let transparent = payment.transparent().inputs().iter().zip(&coins.legacy);
        for (index, (input, (scope, child))) in transparent.enumerate() {
            let digest = input
                .with_signable_input(index, |input| {
                    hashes.signature_hash(&SignableInput::Transparent(input))
                })
                .map_err(invalid)?;
            let key = (keys.transparent())
                .derive_secret_key(*scope, *child)
                .map_err(|e| e.to_string())?;
            scripts.push(sign_legacy(*digest.as_ref(), &key));
        }
        let quantum_safe = coins.selected.iter().filter_map(|coin| match coin {
            SelectedCoin::PqTransparent {
                coin, public_key, ..
            } => Some((coin, public_key)),
            _ => None,
        });
        for (index, ((coin, public_key), key)) in quantum_safe.zip(&coins.pq_keys).enumerate() {
            let digest = hashes.pq_signature_hash(index).map_err(invalid)?;
            let request = PqSignRequest {
                origin: key.origin,
                message: digest.as_ref().to_vec(),
                ctx: SIGNING_CONTEXT.into(),
            };
            let signed = (signer.sign(&[request])).map_err(|e| e.to_string())?;
            let signature = signed.into_iter().next().ok_or("Missing signature")?;
            let body = single_key::body(coin.parameters(), public_key).map_err(invalid)?;
            scripts.push(single_key_script_sig(&signature.0, &body.0));
        }
        Ok(scripts)
    }
}

/// The P2PKH script that signs `digest` with `key`. About half of all signatures are a byte or
/// more shorter than [`LEGACY_SCRIPT`] allows for, so this takes the first that isn't.
fn sign_legacy(digest: [u8; 32], key: &SecretKey) -> Script {
    let public_key = PublicKey::from_secret_key(key).serialize();
    let mut attempt = 0u32;
    loop {
        let mut nonce = [0; 32];
        nonce[..4].copy_from_slice(&attempt.to_le_bytes());
        let signature = sign_with_noncedata(Message::from_digest(digest), key, &nonce);
        let signature = signature.serialize_der();
        let mut script = vec![signature.len() as u8 + 1];
        script.extend_from_slice(&signature);
        script.extend([SIGHASH_ALL, public_key.len() as u8]);
        script.extend(public_key);
        if script.len() == LEGACY_SCRIPT {
            return Script(Code(script));
        }
        attempt += 1;
    }
}

/// Makes and stores the payment that `choose` returns, on the wallet's newest block. The
/// library accepts only that block, so this starts again if another one arrives first.
async fn make(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account: AccountUuid,
    keys: Keys,
    prompt: Option<ironwood::Prompt>,
    mut choose: impl FnMut(&mut WalletDatabase) -> Result<Shielding, WalletFailure> + Send + 'static,
) -> Result<(TxId, Shielding), WalletFailure> {
    let channel = open_lwd_transport(lightwalletd_url)
        .await
        .map_err(|e| format!("Connect to the note tree server: {e}"))?;
    let db_path = db_path.to_owned();
    let made = tokio::task::spawn_blocking(move || {
        let _network = enter_pq_network(network);
        let mut db = open_wallet_db(&db_path, network)?;
        let trees = Trees::new(network, channel);
        let mut attempt = 1;
        loop {
            // It has its own retries. Another one here would ask a user who declined again.
            let tree = trees.newest(&mut db, Pool::Ironwood, prompt.as_ref())?;
            let made = make_now(&mut db, network, account, &tree, &keys, &mut choose);
            if made.is_ok() || attempt == TREE_ATTEMPTS {
                return made;
            }
            attempt += 1;
            sleep(Duration::from_secs(1));
        }
    });
    made.await.map_err(|e| format!("Make the proofs: {e}"))?
}

/// One attempt of [`make`].
fn make_now(
    db: &mut WalletDatabase,
    network: WalletNetwork,
    account: AccountUuid,
    tree: &TreeState,
    keys: &Keys,
    choose: &mut impl FnMut(&mut WalletDatabase) -> Result<Shielding, WalletFailure>,
) -> Result<(TxId, Shielding), WalletFailure> {
    let spending = SpendingKeys::from_seed(&network, keys.seed.expose_secret(), keys.index);
    let spending = spending.ok_or("The seed has no spending keys")?;
    let new = (spending.payment_viewing_key()).ok_or("The seed has no new keys")?;
    let to = IronwoodReceiver::from_keys(&spending, 0).ok_or("The seed has no address")?;
    with_wallet_db_write_lock("key_switch.shield", || {
        let shielding = choose(db)?;
        let coins = &shielding.coins;
        db.set_switched_ironwood_key(account, &new)
            .map_err(|e| format!("Store the account's new keys: {e}"))?;
        let payment = payment(network, to.address(), &coins.selected, shielding.change)?;
        let payment = payment.ok_or(NOT_ENOUGH)?;
        let (funding, policy) = (&coins.funding, confirmations_policy());
        let proposal = propose_mixed(&*db, &network, account, to, payment, funding, policy)
            .map_err(message)?;
        let mut signing = Ok(());
        let made = create_with_signer(
            db,
            &network,
            &spending,
            &proposal,
            Some(tree),
            None,
            |payment, effects| {
                let scripts = keys.sign(payment, effects, coins, (tree.height + 1).into());
                scripts.map_err(|e| {
                    signing = Err(e);
                    LibraryError::Invalid("The coins were not signed")
                })
            },
        );
        signing?;
        Ok((made.map_err(message)?, shielding))
    })
}

/// Whether `network` ever activates NU9. Without it nothing here is worth opening the wallet for.
pub(in super::super) fn has_nu9(network: WalletNetwork) -> bool {
    network.activation_height(NetworkUpgrade::Nu9).is_some()
}

/// The account that shields coins to `to`, and the height of the payment: a software account
/// whose own shielded address that is, from NU9 on.
fn shields_to(
    db: &WalletDatabase,
    network: WalletNetwork,
    account_uuid: &str,
    to: &str,
) -> Result<Option<(AccountUuid, BlockHeight)>, String> {
    if target_height(db, network)?.is_none() {
        return Ok(None);
    }
    let id = parse_account_uuid(account_uuid)?;
    let account = db.get_account(id).map_err(|e| e.to_string())?;
    let account = account.ok_or("Account not found")?;
    let receiver = match Address::decode(&network, to) {
        Some(Address::Unified(address)) => address.orchard().copied(),
        _ => None,
    };
    let (None, Some(receiver)) = (signer(&account), receiver) else {
        return Ok(None);
    };
    let known = db.get_switched_ironwood_keys().map_err(|e| e.to_string())?;
    let old = account.ufvk().and_then(|keys| keys.orchard());
    let mut keys = old.into_iter().chain(known.get(&id));
    if !keys.any(|keys| keys.scope_for_address(&receiver).is_some()) {
        return Ok(None);
    }
    Ok(Some((id, bonsai::target(db)?)))
}

/// An address of the account to quote a payment for, whose fee doesn't depend on it.
fn any_address(db: &WalletDatabase, id: AccountUuid) -> Result<orchard::Address, String> {
    Ok(bonsai::shielded::fvk(db, id)?.address_at(0u32, Scope::External))
}

/// The payment that shields `amount` of the account's coins, or all for `None`, with its
/// height. `None` unless the account itself [`shields_to`] the address `to`.
fn plan_payment(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    to: &str,
    amount: Option<u64>,
    sources: Sources,
) -> Result<Option<(AccountUuid, BlockHeight, Shielding)>, WalletFailure> {
    let Some((id, target)) = shields_to(db, network, account_uuid, to)? else {
        return Ok(None);
    };
    let coins = bonsai::coins_to_shield(db_path, db, id, target, sources)?;
    let shielding = Shielding::choose(network, any_address(db, id)?, coins, amount)?;
    Ok(Some((id, target, shielding)))
}

/// What shielding `amount` of the account's coins, or all for `None`, moves to its own address
/// `to`, and the fee. `None` before NU9, for any other address, and for a hardware account.
pub(in super::super) fn quote(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    to: &str,
    amount: Option<u64>,
    sources: Sources,
) -> Result<Option<(u64, u64)>, WalletFailure> {
    if !has_nu9(network) {
        return Ok(None);
    }
    let db = open_wallet_db_for_read(db_path, network)?;
    let plan = plan_payment(&db, db_path, network, account_uuid, to, amount, sources)?;
    Ok(plan.map(|(_, _, shielding)| (shielding.amount, shielding.fee)))
}

/// Stores the payment that [`quote`] describes for `execute_proposal`. It reserves the
/// transparent coins. The Quantum-Safe ones are checked again when it is made. The caller
/// holds the wallet write lock.
pub(in super::super) fn propose(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    to: &str,
    amount: u64,
    send_flow_id: &str,
    sources: Sources,
) -> Result<Option<ProposalResult>, WalletFailure> {
    if !has_nu9(network) {
        return Ok(None);
    }
    let mut db = open_wallet_db(db_path, network)?;
    let plan = plan_payment(
        &db,
        db_path,
        network,
        account_uuid,
        to,
        Some(amount),
        sources,
    )?;
    let Some((id, target, shielding)) = plan else {
        return Ok(None);
    };
    let fee_zatoshi = shielding.fee;
    let what = What::Shield(Reviewed {
        shielding,
        to: to.to_owned(),
    });
    let transfer = Transfer::new(id, network, send_flow_id, target, what);
    Ok(Some(ProposalResult {
        proposal_id: transfer.reserve(&mut db, db_path)?,
        needs_sapling_params: false,
        fee_zatoshi,
    }))
}

impl Transfer {
    /// Makes the reserved payment `shielding` and stores it, if its coins are all still there.
    pub(super) async fn shield(
        &self,
        db_path: &str,
        lightwalletd_url: &str,
        id: u64,
        reviewed: &Reviewed,
        keys: Keys,
    ) -> Result<TxId, String> {
        let (transfer, path) = (self.clone(), db_path.to_owned());
        let Reviewed { shielding, to } = reviewed.clone();
        let network = self.network;
        let choose = move |db: &mut WalletDatabase| {
            let expiry = send_proposal_lock_expiry(&network, transfer.target_height);
            let owner = transfer.keep_reserved(db, &path, id, expiry)?;
            for coin in &shielding.coins.locks {
                db.unlock_output(coin, owner)
                    .map_err(|e| format!("Free the transparent coins: {e}"))?;
            }
            let sources = Sources {
                quantum_safe: !shielding.coins.pq_keys.is_empty(),
                transparent: !shielding.coins.legacy.is_empty(),
            };
            let target = bonsai::target(db)?;
            let now = bonsai::coins_to_shield(&path, db, transfer.account, target, sources)?;
            if !shielding.coins.are_in(&now) {
                return Err(PLAN_CHANGED.into());
            }
            Ok(shielding.clone())
        };
        let account = self.account;
        let prompt = self.confirm_public.clone();
        let made = make(
            db_path,
            lightwalletd_url,
            network,
            account,
            keys,
            prompt,
            choose,
        );
        let (txid, made) = made.await.map_err(|e| e.message)?;
        if !made.coins.pq_keys.is_empty() {
            let (amount, fee, mixed) = (made.amount, made.fee, !made.coins.legacy.is_empty());
            let recorded =
                bonsai::record_withdrawal(db_path, account, &to, amount, fee, mixed, &txid);
            if let Err(e) = recorded {
                log::warn!("shield: history shows the withdrawal once it is mined: {e}");
            }
        }
        Ok(txid)
    }
}

/// The payment that the Shield action makes of the account's transparent coins.
fn plan_transparent(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
) -> Result<Shielding, WalletFailure> {
    let target = bonsai::target(db)?;
    send::with_checked_coins(db, db_path, network, |db| {
        let coins = send::transparent_coins_to_shield(db, db_path, network, account, target)?;
        Shielding::choose(network, any_address(db, account)?, coins, None)
    })
}

/// What the Shield action moves to the account's shielded balance, and the fee. `None` before
/// NU9 and for a hardware account.
pub(in super::super) fn quote_transparent(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
) -> Result<Option<(u64, u64)>, WalletFailure> {
    if !shields_transparent(db, network, account)? {
        return Ok(None);
    }
    let shielding = plan_transparent(db, db_path, network, account)?;
    Ok(Some((shielding.amount, shielding.fee)))
}

/// Whether the Shield action needs [`shield_transparent`].
pub(in super::super) fn shields_transparent(
    db: &WalletDatabase,
    network: WalletNetwork,
    account: AccountUuid,
) -> Result<bool, String> {
    if target_height(db, network)?.is_none() {
        return Ok(false);
    }
    let owner = db.get_account(account).map_err(|e| e.to_string())?;
    Ok(owner.is_some_and(|owner| signer(&owner).is_none()))
}

/// Makes and stores the payment of the Shield action. Returns it with the amount it shields and
/// its fee.
pub(in super::super) async fn shield_transparent(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account: AccountUuid,
    seed: SecretVec<u8>,
) -> Result<(TxId, u64, u64), WalletFailure> {
    let (_, index) = spending_keys(db_path, network, account, &seed)?;
    let keys = Keys {
        network,
        seed,
        index,
    };
    let path = db_path.to_owned();
    let choose = move |db: &mut WalletDatabase| plan_transparent(db, &path, network, account);
    let (txid, made) = make(
        db_path,
        lightwalletd_url,
        network,
        account,
        keys,
        None,
        choose,
    )
    .await?;
    Ok((txid, made.amount, made.fee))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn transparent_signatures_always_have_the_length_that_the_fee_counts() {
        let key = SecretKey::from_secret_bytes([7; 32]).unwrap();
        for byte in 0..64 {
            let script = sign_legacy([byte; 32], &key);
            assert_eq!(script.0 .0.len(), LEGACY_SCRIPT);
        }
    }
}
