//! Moves Quantum-Safe and transparent coins to a shielded address after NU9. Nodes then take new
//! shielded notes only from a JoinSplit, so the wallet library builds a payment that spends the
//! coins into one. This picks the coins that it can spend, and checks them again when it is made.

use transparent::keys::TransparentKeyScope;
use zcash_client_backend::{
    pq_shielded::{plan_shielding, CoinSigner, Shielding},
    pq_transparent::payment::{PaymentAmount, PaymentError, SelectedCoin},
};
use zcash_client_sqlite::error::{AuthorityRefusal, SqliteClientError};
use zcash_primitives::transaction::Transaction;
use zcash_protocol::TxId;

use super::{
    super::{
        bonsai::{self, Inputs},
        send,
    },
    *,
};
use crate::wallet::{failure::SignerLimit, network::enter_pq_network};

const NOT_ENOUGH: &str = "Insufficient Quantum-Safe or transparent funds";

/// Which of the account's coins a payment may spend.
#[derive(Clone, Copy)]
pub(in super::super) struct Sources {
    pub(in super::super) quantum_safe: bool,
    pub(in super::super) transparent: bool,
}

/// A move of coins to a shielded address, as the user reviews it.
struct Move {
    account: AccountUuid,
    shielding: Shielding,
    /// The payment to someone else's address, or `None` if the account's own balance gets it.
    payment: Option<Payment>,
    /// What the address gets.
    amount: u64,
}

/// The coins that shield `amount`, or the most that one transaction can shield for `None`.
fn choose(
    network: WalletNetwork,
    coins: Inputs,
    amount: Option<u64>,
    signer: CoinSigner,
) -> Result<Shielding, WalletFailure> {
    // A Keystone derives no keys for the addresses in between of a TEX payment.
    let ordinary = |scope: &TransparentKeyScope| {
        [TransparentKeyScope::EXTERNAL, TransparentKeyScope::INTERNAL].contains(scope)
    };
    let quantum_safe = coins.pq_keys.iter().map(|_| true);
    let signs = quantum_safe.chain(coins.legacy.iter().map(|(scope, _)| ordinary(scope)));
    let coins: Vec<_> = (coins.selected.into_iter().zip(coins.funding))
        .zip(signs)
        .filter(|(_, ordinary)| *ordinary || signer == CoinSigner::Software)
        .map(|(coin, _)| coin)
        .collect();
    let plan = |amount, signer| plan_shielding(network.network_type(), &coins, amount, signer);
    let amount = match amount {
        Some(amount) => PaymentAmount::Exact(Zatoshis::from_u64(amount).map_err(|_| "Bad amount")?),
        None => PaymentAmount::Max,
    };
    match plan(amount, signer) {
        Ok(shielding) => Ok(shielding),
        Err(PaymentError::InsufficientFunds) => Err(NOT_ENOUGH.into()),
        Err(PaymentError::TooLarge) => {
            let most = plan(PaymentAmount::Max, signer).map_err(invalid)?;
            let needed = plan(amount, CoinSigner::Software);
            let needed = needed.map_or(coins.len(), |plan| plan.coins().len());
            Err(too_many_coins(signer, needed, &most))
        }
        Err(error) => Err(invalid(error).into()),
    }
}

/// Why a move that needs this many coins is refused if `most` is the largest that `signer` makes.
fn too_many_coins(signer: CoinSigner, needed: usize, most: &Shielding) -> WalletFailure {
    let count = |coins: usize| u32::try_from(coins).unwrap_or(u32::MAX);
    let coins = count(most.coins().len());
    match signer {
        CoinSigner::Keystone => bonsai::limit_failure(SignerLimit {
            device: "Keystone",
            coins,
            needed: count(needed),
            sendable_zatoshi: most.amount().into_u64(),
        }),
        CoinSigner::Software => {
            format_tx_limit_exceeded_error(count(needed), coins, 0, RELAY_LIMIT, false).into()
        }
    }
}

/// An error of the wallet library while it picks coins.
fn invalid(error: PaymentError) -> String {
    format!("Shield coins: {error:?}")
}

/// Who signs for the coins of `owner`, or `None` if its hardware wallet can't yet.
fn coin_signer(owner: &zcash_client_sqlite::wallet::Account) -> Option<CoinSigner> {
    match signer(owner) {
        None => Some(CoinSigner::Software),
        Some(HardwareSignerKind::Keystone) => Some(CoinSigner::Keystone),
        Some(_) => None,
    }
}

/// The account with this `id` and who signs for its coins, if that is the wallet or a Keystone and
/// NU9 is active.
fn shielding_account(
    db: &WalletDatabase,
    network: WalletNetwork,
    id: AccountUuid,
) -> Result<Option<(zcash_client_sqlite::wallet::Account, CoinSigner)>, String> {
    if target_height(db, network)?.is_none() {
        return Ok(None);
    }
    let owner = db.get_account(id).map_err(|e| e.to_string())?;
    let owner = owner.ok_or("Account not found")?;
    Ok(coin_signer(&owner).map(|signer| (owner, signer)))
}

/// The move of `amount` of the account's coins to `to`, or of all that one transaction takes for
/// `None`. `None` before NU9, for an address without a shielded receiver, and for a hardware
/// wallet other than a Keystone.
#[allow(clippy::too_many_arguments)]
fn plan(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    to: &str,
    amount: Option<u64>,
    sources: Sources,
) -> Result<Option<(Move, CoinSigner)>, WalletFailure> {
    let id = parse_account_uuid(account_uuid)?;
    let Some((owner, signer)) = shielding_account(db, network, id)? else {
        return Ok(None);
    };
    let Some(Address::Unified(address)) = Address::decode(&network, to) else {
        return Ok(None);
    };
    if hybrid_network(network, &address)?.is_some() {
        return Err(WalletFailure::coded(
            FailureCode::PqShieldedNeedsShieldedFunds,
            "These funds can't pay a PQ shielded address, only funds that are shielded already",
        ));
    }
    let Some(receiver) = address.orchard() else {
        return Ok(None);
    };
    let known = db.get_switched_ironwood_keys().map_err(|e| e.to_string())?;
    let old = owner.ufvk().and_then(|keys| keys.orchard());
    let mut keys = old.into_iter().chain(known.get(&id));
    let own = keys.any(|keys| keys.scope_for_address(receiver).is_some());

    let coins = bonsai::coins_to_shield(db_path, db, id, bonsai::target(db)?, sources)?;
    let shielding = choose(network, coins, amount, signer)?;
    // Change that isn't worth spending goes along to the account's own balance.
    let most = shielding.amount();
    let (payment, amount) = if own {
        (None, most)
    } else {
        let amount = match amount {
            Some(amount) => Zatoshis::from_u64(amount).map_err(|_| "Bad amount")?,
            None => most,
        };
        let to = to.parse().map_err(|e| format!("Bad address: {e}"))?;
        (Some(Payment::without_memo(to, amount)), amount)
    };
    let planned = Move {
        account: id,
        shielding,
        payment,
        amount: amount.into_u64(),
    };
    Ok(Some((planned, signer)))
}

/// What `to` gets of `amount` from the account's coins, or of the most that one transaction can
/// move for `None`, and the fee. With `whole` it is an error if a device signs for fewer coins
/// than that would take. `None` where [`plan`] is.
#[allow(clippy::too_many_arguments)]
pub(in super::super) fn quote(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    to: &str,
    amount: Option<u64>,
    sources: Sources,
    whole: bool,
) -> Result<Option<(u64, u64)>, WalletFailure> {
    if !has_nu9(network) {
        return Ok(None);
    }
    let db = open_wallet_db_for_read(db_path, network)?;
    let planned = plan(&db, db_path, network, account_uuid, to, amount, sources)?;
    let Some((
        Move {
            account,
            shielding,
            amount: gets,
            ..
        },
        signer,
    )) = planned
    else {
        return Ok(None);
    };
    if whole && amount.is_none() && signer == CoinSigner::Keystone {
        let coins = bonsai::coins_to_shield(db_path, &db, account, bonsai::target(&db)?, sources)?;
        let all = choose(network, coins, None, CoinSigner::Software)?;
        if all.amount() > shielding.amount() {
            return Err(too_many_coins(signer, all.coins().len(), &shielding));
        }
    }
    Ok(Some((gets, shielding.fee().into_u64())))
}

/// Reserves the move that [`quote`] describes, for `execute_proposal` or a Keystone. Only
/// transparent coins can be reserved, the others are checked when it is made. The caller holds the
/// wallet write lock.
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
    let amount = Some(amount);
    let Some((planned, _)) = plan(&db, db_path, network, account_uuid, to, amount, sources)? else {
        return Ok(None);
    };
    reserve(&mut db, db_path, network, planned, send_flow_id, Some(to)).map(Some)
}

/// Reserves `planned`, which Activity shows as a withdrawal to `to` if it spends Quantum-Safe
/// coins.
fn reserve(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    planned: Move,
    send_flow_id: &str,
    to: Option<&str>,
) -> Result<ProposalResult, WalletFailure> {
    let account = planned.account;
    let known = db.get_switched_ironwood_keys().map_err(|e| e.to_string())?;
    if !known.contains_key(&account) {
        return Err(new_keys_missing(db, account)?);
    }
    let policy = confirmations_policy();
    let shielding = &planned.shielding;
    let proposal = shielding.propose(&*db, &network, account, planned.payment, policy);
    let target = target_height(db, network)?.ok_or("The network is not at NU9")?;
    let what = What::Library(proposal.map_err(message)?);
    let mut transfer = Transfer::new(account, network, send_flow_id, target, what);
    let quantum_safe = |coin: &SelectedCoin| matches!(coin, SelectedCoin::PqTransparent { .. });
    if shielding.coins().iter().any(|(coin, _)| quantum_safe(coin)) {
        transfer.withdraws = to.map(|to| (to.to_owned(), planned.amount));
    }
    Ok(ProposalResult {
        proposal_id: transfer.reserve(db, db_path)?,
        needs_sapling_params: false,
        fee_zatoshi: planned.shielding.fee().into_u64(),
    })
}

/// Why the account can't shield anything while the wallet lacks its new keys. A software account
/// gets them from its seed with the next sync, and a Keystone shows them in its connect code.
fn new_keys_missing(db: &WalletDatabase, account: AccountUuid) -> Result<WalletFailure, String> {
    let owner = db.get_account(account).map_err(|e| e.to_string())?;
    Ok(match owner.as_ref().and_then(signer) {
        None => MUST_SYNC.into(),
        Some(_) => WalletFailure::coded(
            FailureCode::KeystoneNewKeysMissing,
            "Scan the new keys of this account from its Keystone first",
        ),
    })
}

/// Checks that the wallet can still spend the coins of `proposal`, which `transaction` spends. If
/// it says [`MUST_SYNC`], try again after the wallet scanned the newest block. Storing the
/// transaction checks only its notes. The caller holds the wallet write lock.
pub(super) fn check_coins(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    proposal: &Proposal<AccountUuid>,
    transaction: &Transaction,
) -> Result<(), String> {
    let Some(coins) = proposal.terms().coins() else {
        return Ok(());
    };
    let target = target_height(db, network)?.ok_or(PLAN_CHANGED)?;
    if !coins.transparent().inputs().is_empty() {
        match db.check_transparent_transaction_inputs(transaction, &[], target.into()) {
            Ok(_) => {}
            Err(SqliteClientError::TransparentAuthorityUnavailable(
                AuthorityRefusal::Pending { .. },
            )) => return Err(MUST_SYNC.into()),
            Err(e) => {
                log::warn!("shield: a transparent coin can't be spent any more: {e}");
                return Err(PLAN_CHANGED.into());
            }
        }
    }
    if coins.pq_transparent().inputs().is_empty() {
        return Ok(());
    }
    let _network = enter_pq_network(network);
    let sources = Sources {
        quantum_safe: true,
        transparent: false,
    };
    let now = match bonsai::coins_to_shield(db_path, db, account, target, sources) {
        Err(e) if e == bonsai::SYNC_REQUIRED => return Err(MUST_SYNC.into()),
        now => now?,
    };
    let left = |hash: &[u8; 32], index: u32| {
        now.selected.iter().any(|coin| {
            matches!(coin, SelectedCoin::PqTransparent { outpoint, .. }
                if (outpoint.hash(), outpoint.n()) == (hash, index))
        })
    };
    let inputs = coins.pq_transparent().inputs();
    if !(inputs.iter()).all(|coin| left(coin.prevout_txid().as_ref(), coin.prevout_index())) {
        return Err(PLAN_CHANGED.into());
    }
    Ok(())
}

/// Shows the stored transaction `txid`, which moves the Quantum-Safe coins of `proposal`, as a
/// withdrawal of `amount` to `to` while it is pending.
pub(super) fn record_withdrawal(
    db_path: &str,
    account: AccountUuid,
    proposal: &Proposal<AccountUuid>,
    to: &str,
    amount: u64,
    txid: &TxId,
) -> Result<(), String> {
    let terms = proposal.terms();
    let mixed = (terms.coins()).is_some_and(|coins| !coins.transparent().inputs().is_empty());
    let own = matches!(terms.request(), Request::IronwoodPayment(payments) if payments.is_empty());
    bonsai::record_withdrawal(
        db_path,
        account,
        (to, own),
        amount,
        terms.fee(),
        mixed,
        txid,
    )
}

/// Whether `network` ever activates NU9. Without it nothing here is worth opening the wallet for.
pub(in super::super) fn has_nu9(network: WalletNetwork) -> bool {
    network.activation_height(NetworkUpgrade::Nu9).is_some()
}

/// The move that the Shield action makes of the account's transparent coins. `None` before NU9 and
/// for a hardware wallet other than a Keystone.
fn plan_transparent(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
) -> Result<Option<Move>, WalletFailure> {
    let Some((_, signer)) = shielding_account(db, network, account)? else {
        return Ok(None);
    };
    let target = bonsai::target(db)?;
    send::with_checked_coins(db, db_path, network, |db| {
        let coins = send::transparent_coins_to_shield(db, db_path, network, account, target)?;
        let shielding = choose(network, coins, None, signer)?;
        Ok(Some(Move {
            account,
            amount: shielding.amount().into_u64(),
            shielding,
            payment: None,
        }))
    })
}

/// What the Shield action moves to the account's shielded balance, and the fee. `None` where
/// [`plan_transparent`] is.
pub(in super::super) fn quote_transparent(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
) -> Result<Option<(u64, u64)>, WalletFailure> {
    let planned = plan_transparent(db, db_path, network, account)?;
    Ok(planned.map(|planned| (planned.amount, planned.shielding.fee().into_u64())))
}

/// Reserves the move of the Shield action, and returns it with the amount that it shields. `None`
/// where [`plan_transparent`] is.
pub(in super::super) fn propose_transparent(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    send_flow_id: &str,
) -> Result<Option<(ProposalResult, u64)>, WalletFailure> {
    if !has_nu9(network) {
        return Ok(None);
    }
    let account = parse_account_uuid(account_uuid)?;
    let _network = enter_pq_network(network);
    with_wallet_db_write_lock("key_switch.shield", || {
        proposal_locks::require_active_session()?;
        let mut db = open_wallet_db(db_path, network)?;
        let Some(planned) = plan_transparent(&mut db, db_path, network, account)? else {
            return Ok(None);
        };
        let amount = planned.amount;
        let reserved = reserve(&mut db, db_path, network, planned, send_flow_id, None)?;
        Ok(Some((reserved, amount)))
    })
}
