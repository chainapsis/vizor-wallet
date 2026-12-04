//! A self-transfer of all eligible funds to one reserved external child.
use super::*;
use crate::api::sync::TransparentWithdrawalReview;
use crate::wallet::withdrawal_addresses;
use zcash_client_backend::data_api::wallet::input_selection::NonEmptyBTreeSet;

pub(crate) async fn prepare(
    db_path: &str,
    network: WalletNetwork,
    account: &str,
    flow: &str,
    url: &str,
) -> Result<TransparentWithdrawalReview, String> {
    if flow.is_empty() {
        return Err("Send flow id is required".into());
    }
    super::super::proposal_locks::require_active_session()?;
    let id = parse_account_uuid(account)?;
    let db = open_wallet_db_for_read(db_path, network)?;
    let source = db
        .get_account(id)
        .map_err(|e| e.to_string())?
        .ok_or("Account not found")?;
    if crate::wallet::keys::hardware_signer_kind(source.source()).is_some() {
        return Err("Withdrawal has not been qualified for this hardware signer".into());
    }
    drop(db);
    let (address, checked_height) = loop {
        let address = withdrawal_addresses::candidate(db_path, account)?;
        let (height, used) =
            crate::api::wallet::withdrawal_history(db_path, network, &address, url).await?;
        if !used {
            break (address, height);
        }
        with_wallet_db_write_lock("withdrawal.used_address", || {
            withdrawal_addresses::reserve_checked(db_path, account, &address)
        })?;
    };
    with_wallet_db_write_lock("withdrawal.propose", || {
        super::super::proposal_locks::require_active_session()?;
        let mut db = open_wallet_db(db_path, network)?;
        let balance = super::super::get_wallet_balance(db_path, network, account)?;
        if balance.availability != super::super::WalletBalanceAvailability::Available
            || balance.transparent_authority != super::super::TransparentBalanceAuthority::Current
        {
            return Err(TRANSPARENT_RECOVERY_INCOMPLETE.into());
        }
        let proposal = build(
            &db,
            db_path,
            network,
            account,
            &address,
            &LockedInputPolicy::Exclude,
        )?;
        if u64::from(u32::from(BlockHeight::from(proposal.min_target_height())))
            != checked_height + 1
        {
            return Err("Chain tip changed during withdrawal review".into());
        }
        let transparent = proposal
            .steps()
            .first()
            .transparent_inputs()
            .iter()
            .try_fold(0u64, |sum, input| sum.checked_add(input.value().into()))
            .ok_or("Withdrawal total overflow")?;
        let estimate = summarize_send_max_proposal(&proposal)?;
        let shielded = estimate.amount_zatoshi + estimate.fee_zatoshi - transparent;
        if transparent != balance.transparent
            || shielded != balance.sapling + balance.orchard + balance.ironwood
        {
            return Err("All spendable funds cannot be included in one withdrawal".into());
        }
        let version = proposed_tx_version_for_wallet_db(&db, network, "withdrawing")?;
        withdrawal_addresses::reserve_checked(db_path, account, &address)?;
        let saved = store_send_proposal(
            &mut db,
            db_path,
            network,
            id,
            flow,
            proposal,
            version,
            StoredOvkPolicy::Sender,
            Some(address.clone()),
        )?;
        Ok(TransparentWithdrawalReview {
            account_uuid: account.into(),
            address,
            checked_height,
            proposal_id: saved.proposal_id,
            needs_sapling_params: saved.needs_sapling_params,
            shielded_zatoshi: shielded,
            transparent_zatoshi: transparent,
            fee_zatoshi: saved.fee_zatoshi,
            amount_zatoshi: estimate.amount_zatoshi,
            locked_zatoshi: balance.transparent_locked
                + balance.sapling_locked
                + balance.orchard_locked
                + balance.ironwood_locked,
            pending_zatoshi: balance.transparent_pending
                + balance.sapling_pending
                + balance.orchard_pending
                + balance.ironwood_pending,
        })
    })
}

fn build(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: &str,
    address: &str,
    policy: &LockedInputPolicy,
) -> Result<Proposal<WalletFeeRule, ReceivedNoteId>, String> {
    let id = parse_account_uuid(account)?;
    if super::super::migration::migration_reserves_orchard_inputs(db_path, account, network)?
        || !super::super::migration::locked_migration_note_refs(db_path, account)?.is_empty()
    {
        return Err("Finish the active migration before withdrawing".into());
    }
    let confirmations = confirmations_policy();
    let (target, anchor) = db
        .get_target_and_anchor_heights(confirmations.trusted())
        .map_err(|e| e.to_string())?
        .ok_or("Wallet must sync before withdrawing")?;
    let notes = db
        .select_spendable_notes(
            id,
            TargetValue::AllFunds(MaxSpendMode::MaxSpendable),
            &ordinary_send_spend_pools(false),
            target,
            confirmations,
            &[],
            LockFilter::Policy(policy),
        )
        .map_err(|e| e.to_string())?;
    let receivers = db
        .get_transparent_receivers(id, true, true)
        .map_err(|e| e.to_string())?;
    let outputs = db
        .get_spendable_transparent_outputs_for_addresses(
            &receivers.keys().copied().collect::<Vec<_>>(),
            target,
            confirmations,
            CoinbaseFilter::NonCoinbaseOnly,
            LockFilter::Policy(policy),
        )
        .map_err(|e| e.to_string())?;
    let inputs = outputs
        .into_iter()
        .map(|input| {
            if input.recipient_account() != Some(&id)
                || !matches!(
                    input.recipient_address(),
                    TransparentAddress::PublicKeyHash(_)
                )
                || input.recipient_key_scope() == Some(TransparentKeyScope::EPHEMERAL)
            {
                return Err("Withdrawal contains an unsupported transparent input");
            }
            WalletTransparentOutput::from_parts(
                input.outpoint().clone(),
                input.txout().clone(),
                input.mined_height(),
                Some(()),
                input.recipient_key_scope(),
                None,
            )
            .ok_or("Invalid transparent input")
        })
        .collect::<Result<_, _>>()?;
    let proposal = build_transparent_recipient_max_from_inputs(
        network,
        target,
        anchor,
        address.parse().map_err(|_| "Invalid withdrawal address")?,
        None,
        notes,
        inputs,
        ConservativeZip317FeeRule::for_target(&network, target.into()),
    )?;
    proposal
        .validate_shielded_budget(&network)
        .map_err(|e| e.to_string())?;
    Ok(proposal)
}

pub(super) fn revalidate(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    stored: &StoredProposal,
    address: &str,
    owner: LockOwner,
) -> Result<(), String> {
    let account = stored.account_id.expose_uuid().to_string();
    if crate::api::sync::active_sync_account().is_some_and(|active| active != account) {
        return Err("Withdrawal account changed. Review a new withdrawal.".into());
    }
    withdrawal_addresses::check_local(db_path, &account, address)?;
    let policy = LockedInputPolicy::PreferLocked(NonEmptyBTreeSet::singleton(owner));
    let proposal = build(db, db_path, network, &account, address, &policy)?;
    let old = summarize_send_max_proposal(&stored.proposal)?;
    let new = summarize_send_max_proposal(&proposal)?;
    let previous: BTreeSet<_> = proposal_input_refs(&stored.proposal).into_iter().collect();
    let current: BTreeSet<_> = proposal_input_refs(&proposal).into_iter().collect();
    if previous != current
        || old.fee_zatoshi != new.fee_zatoshi
        || old.amount_zatoshi != new.amount_zatoshi
    {
        return Err("Withdrawal inputs or fee changed. Review a new withdrawal.".into());
    }
    Ok(())
}
