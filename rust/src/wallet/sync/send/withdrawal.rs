//! A self-transfer of all eligible funds to one reserved external child.
use super::*;
use crate::api::sync::TransparentWithdrawalReview;
use crate::wallet::withdrawal_addresses;
use zcash_client_backend::data_api::wallet::input_selection::NonEmptyBTreeSet;

/// The block through which the destination's history was checked.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct CheckedWithdrawalBlock {
    pub(crate) height: BlockHeight,
    pub(crate) hash: BlockHash,
}

pub(crate) struct ReviewedWithdrawal {
    pub reservation: withdrawal_addresses::Reservation,
    pub block: CheckedWithdrawalBlock,
}

impl CheckedWithdrawalBlock {
    /// A confirmed block commits to all preceding address history. Require the
    /// same block at signing without repeating discovery with secrets in memory.
    pub(super) async fn require_live(
        &self,
        url: &str,
        network: WalletNetwork,
    ) -> Result<(), String> {
        let scope = sync_engine::TipRequestScope::capture();
        let mut client = sync_engine::open_lwd_channel(url)
            .await
            .map_err(|e| e.to_string())?;
        let tip =
            sync_engine::get_latest_block_recorded(&mut client, url, network, scope, || false)
                .await
                .map_err(|e| e.to_string())?;
        if tip.height != u64::from(u32::from(self.height)) {
            return Err("Chain tip changed since withdrawal review. Review again.".into());
        }
        let hash = if tip.hash.is_empty() {
            sync_engine::get_compact_block_hash(&mut client, tip.height)
                .await
                .map_err(|e| e.to_string())?
        } else {
            BlockHash::try_from_slice(&tip.hash).ok_or("Invalid live tip hash")?
        };
        scope.ensure_current(|| false).map_err(|e| e.to_string())?;
        self.require_match(Some(self.height), Some((self.height, hash)))
    }

    /// Called under the wallet write lock before saving or signing a proposal.
    pub(crate) fn require_current(&self, db: &WalletDatabase) -> Result<(), String> {
        let tip = db.chain_height().map_err(|e| e.to_string())?;
        let scanned = db.block_fully_scanned().map_err(|e| e.to_string())?;
        self.require_match(tip, scanned.map(|b| (b.block_height(), b.block_hash())))
    }

    fn require_match(
        &self,
        tip: Option<BlockHeight>,
        scanned: Option<(BlockHeight, BlockHash)>,
    ) -> Result<(), String> {
        if tip == Some(self.height) && scanned == Some((self.height, self.hash)) {
            Ok(())
        } else {
            Err("Wallet chain changed during the withdrawal history check. Review again.".into())
        }
    }
}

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
    let (reservation, checked_block) = loop {
        let reservation = withdrawal_addresses::reserve(db_path, account)?;
        if let Some(block) = crate::api::wallet::verify_withdrawal_address(
            db_path,
            network,
            account,
            &reservation.address,
            url,
        )
        .await?
        {
            break (reservation, block);
        }
    };
    let address = reservation.address.clone();
    with_wallet_db_write_lock("withdrawal.propose", || {
        super::super::proposal_locks::require_active_session()?;
        withdrawal_addresses::check_local(db_path, account, &address)?;
        let mut db = open_wallet_db(db_path, network)?;
        checked_block.require_current(&db)?;
        let checked_height = u64::from(u32::from(checked_block.height));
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
        let saved = store_send_proposal(
            &mut db,
            db_path,
            network,
            id,
            flow,
            proposal,
            version,
            StoredOvkPolicy::Sender,
            Some(ReviewedWithdrawal {
                reservation,
                block: checked_block,
            }),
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
    let inputs: Vec<_> = outputs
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
    let sapling = notes.sapling().len();
    let actions = |count| {
        orchard::builder::BundleType::DEFAULT
            .num_actions(
                orchard::bundle::BundleVersion::ironwood_v3().default_flags(),
                count,
                0,
            )
            .map_err(|e| e.to_string())
    };
    check_size(
        inputs.len(),
        sapling,
        sapling_crypto::builder::BundleType::DEFAULT.num_outputs(sapling, 0)?,
        actions(notes.orchard().len())?,
        actions(notes.ironwood().len())?,
    )?;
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

/// Conservative signed wire size for this one-output P2PKH proposal.
/// Reserve the same 10% block-space budget as the backend's default input selector.
fn check_size(
    transparent: usize,
    sapling_spends: usize,
    sapling_outputs: usize,
    orchard: usize,
    ironwood: usize,
) -> Result<(), String> {
    use zcash_primitives::transaction::components::orchard::ACTION_SIZE;
    const BUDGET: usize = zcash_protocol::constants::MAX_BLOCK_BYTES / 10;
    // 512 bytes cover the header, CompactSize counts, the transparent output,
    // shared anchors, balances and binding signatures of all three shielded pools.
    // Sapling's 384-byte spend includes the anchor even when it is shared.
    let mut bytes = 512u128
        + (transparent as u128) * P2PKH_STANDARD_INPUT_SIZE as u128
        + (sapling_spends as u128) * 384
        + (sapling_outputs as u128) * 948;
    for n in [orchard, ironwood] {
        if n > BUDGET {
            return Err("All spendable funds cannot be included in one withdrawal".into());
        }
        if n > 0 {
            bytes += (n as u128) * (ACTION_SIZE + 64) as u128
                + ::orchard::Proof::expected_proof_size(n) as u128;
        }
    }
    if bytes > BUDGET as u128 {
        Err("All spendable funds cannot be included in one withdrawal".into())
    } else {
        Ok(())
    }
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

#[cfg(test)]
mod checked_block_tests {
    use super::*;

    #[test]
    fn transparent_withdrawal_requires_the_same_fully_scanned_block_at_construction() {
        let height = BlockHeight::from_u32(100);
        let block = CheckedWithdrawalBlock {
            height,
            hash: BlockHash([1; 32]),
        };
        let scanned = Some((height, block.hash));
        assert!(block.require_match(Some(height), scanned).is_ok());
        assert!(block
            .require_match(Some(height), Some((height, BlockHash([2; 32]))))
            .is_err());
        assert!(block.require_match(Some(height + 1), scanned).is_err());
        assert!(block.require_match(Some(height), None).is_err());
    }
    #[test]
    fn withdrawal_budget_counts_transparent_and_shielded_bytes_together() {
        let limit =
            (zcash_protocol::constants::MAX_BLOCK_BYTES / 10 - 512) / P2PKH_STANDARD_INPUT_SIZE;
        assert!(check_size(limit, 0, 0, 0, 0).is_ok());
        assert!(check_size(limit + 1, 0, 0, 0, 0).is_err());
        assert!(check_size(limit, 1, 2, 0, 0).is_err());
        assert!(check_size(limit, 0, 0, 2, 0).is_err());
        assert!(check_size(limit, 0, 0, 0, 2).is_err());
    }
}
