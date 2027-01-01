//! Cross-pool requests share the existing proposal lifecycle and durable SDK outbox.
use super::super::key_switch;
use super::*;
use orchard::keys::{FullViewingKey, Scope};
use zcash_client_backend::data_api::{MaxSpendMode, TargetValue};
use zcash_protocol::ShieldedPool;

pub(in super::super) fn fvk(
    db: &WalletDatabase,
    id: AccountUuid,
) -> Result<FullViewingKey, String> {
    db.get_account(id)
        .map_err(error)?
        .and_then(|a| a.ufvk().and_then(|k| k.orchard()).cloned())
        .ok_or("The account has no Ironwood viewing key".into())
}

pub(super) fn destination(
    db: &WalletDatabase,
    id: AccountUuid,
    to: &str,
    height: BlockHeight,
) -> Result<Destination, String> {
    if let Some(d) = Destination::from_payment_address(&bonsai_network(), height, to)
        .map_err(|e| format!("Unsupported recipient: {e:?}"))?
    {
        return Ok(d);
    }
    match zcash_keys::address::Address::decode(&bonsai_network(), to) {
        Some(zcash_keys::address::Address::Unified(a))
            if a.expiry_height().is_none() && a.expiry_time().is_none() =>
        {
            let address = a
                .orchard()
                .copied()
                .ok_or("This path requires an Ironwood receiver")?;
            let account = db
                .get_account(id)
                .map_err(error)?
                .ok_or("Account not found")?;
            let key = account
                .ufvk()
                .and_then(|k| k.orchard())
                .ok_or("The account has no Ironwood viewing key")?;
            Ok(Destination::Ironwood {
                network: bonsai_network().network_type(),
                address,
                ovk: Some(key.to_ovk(Scope::External)),
                // As typed. Encoding `a` again can yield another string.
                user_address: Some(to.parse().map_err(|e| format!("Invalid address: {e}"))?),
            })
        }
        _ => Err("Unsupported cross-pool recipient".into()),
    }
}

pub(super) fn owned(
    path: &str,
    db: &WalletDatabase,
    id: AccountUuid,
    d: &Destination,
) -> Result<bool, String> {
    Ok(match d {
        Destination::Ironwood {address,..}=>fvk(db,id)?.scope_for_address(address).is_some(),
        Destination::Legacy{address,..}=>db.get_transparent_receivers(id,true,true).map_err(error)?.contains_key(address),
        Destination::PqTransparent(r)=>open_readonly_conn(path)?.query_row("SELECT EXISTS(SELECT 1 FROM pq_transparent_keys k JOIN accounts a ON a.id=k.account_id WHERE a.uuid=?1 AND k.scope=0 AND k.commitment=?2)",params![id.expose_uuid(),r.commitment().as_slice()],|r|r.get(0)).map_err(error)?,
    })
}

pub(super) fn pool(d: &Destination) -> &'static str {
    match d {
        Destination::Ironwood { .. } => "ironwood",
        Destination::PqTransparent(_) => "quantum_safe",
        Destination::Legacy { .. } => "transparent",
    }
}

/// The ZIP 317 revision 3 fee rule for every Quantum-Safe payment on every
/// network. Zakura 1.10.0 relays and mines it, and it charges one action per
/// 800 PQ input bytes from the built transaction, so one rule serves every
/// selection of coins.
pub(super) fn rule(height: BlockHeight) -> Result<FeeRule, String> {
    Ok(FeeRule::standard().with_marginal_fee(
        Zatoshis::from_u64(crate::wallet::fees::marginal_fee(&bonsai_network(), height))
            .map_err(error)?,
    ))
}

pub(super) fn tip(
    path: &str,
    id: AccountUuid,
) -> Result<zcash_client_backend::proto::service::BlockId, String> {
    open_readonly_conn(path)?.query_row("SELECT p.target_height,p.target_hash FROM pq_transparent_accounts p JOIN accounts a ON a.id=p.account_id WHERE a.uuid=?1",[id.expose_uuid()],|r|Ok(zcash_client_backend::proto::service::BlockId{height:r.get(0)?,hash:r.get(1)?})).map_err(error)
}

/// Read-only note selection and witnesses. No keys, input locks, or change are issued.
fn ironwood_coins(
    db: &mut WalletDatabase,
    id: AccountUuid,
    height: BlockHeight,
) -> Result<(Vec<SelectedCoin>, Change), String> {
    let policy = crate::wallet::confirmations_policy();
    let fvk = fvk(db, id)?;
    let notes = db
        .select_spendable_notes(
            id,
            TargetValue::AllFunds(MaxSpendMode::MaxSpendable),
            &[ShieldedPool::Ironwood],
            height.into(),
            policy,
            &[],
            LockFilter::Policy(&LockedInputPolicy::Exclude),
        )
        .map_err(error)?;
    let (_, anchor) = db
        .get_target_and_anchor_heights(policy.trusted())
        .map_err(error)?
        .ok_or("Sync Ironwood before sending")?;
    let mut selected = notes
        .ironwood()
        .iter()
        .filter(|n| n.one_time_key_id().is_none())
        .collect::<Vec<_>>();
    selected.sort_by_key(|n| std::cmp::Reverse(n.note().value().inner()));
    selected.truncate(
        zcash_protocol::consensus::NU8_ORCHARD_PROTOCOL_BLOCK_ACTION_LIMIT
            .min(zcash_protocol::consensus::NU8_GLOBAL_SHIELDED_BUDGET),
    );
    let mut coins = vec![];
    for n in selected {
        let path = db
            .with_ironwood_tree_mut(|tree| {
                tree.witness_at_checkpoint_id(n.note_commitment_tree_position(), &anchor)
            })
            .map_err(error)?
            .flatten()
            .ok_or("Ironwood witness is unavailable")?;
        coins.push(SelectedCoin::Ironwood {
            note: *n.note(),
            path: path.into(),
            fvk: fvk.clone(),
        });
    }
    Ok((
        coins,
        Change::Ironwood {
            network: bonsai_network().network_type(),
            address: fvk.address_at(0u32, Scope::Internal),
            ovk: Some(fvk.to_ovk(Scope::Internal)),
        },
    ))
}

pub(crate) fn quote(
    path: &str,
    uuid: &str,
    to: &str,
    amount: Option<u64>,
) -> Result<(u64, u64), WalletFailure> {
    price(path, uuid, to, amount, MaxScope::Signable)
}

pub(super) fn quote_vault_max(
    path: &str,
    uuid: &str,
    to: &str,
) -> Result<(u64, u64), WalletFailure> {
    price(path, uuid, to, None, MaxScope::Vault)
}

/// The amount and the fee of a payment, or of the largest one for `None`. From NU9 on the
/// account's new keys make it, since nodes no longer take the Ironwood actions of this module.
fn price(
    path: &str,
    uuid: &str,
    to: &str,
    amount: Option<u64>,
    max_scope: MaxScope,
) -> Result<(u64, u64), WalletFailure> {
    let network = bonsai_network();
    if key_switch::pays_from_new_keys(path, network)? {
        let id = keys::parse_account_uuid(uuid)?;
        let Some(amount) = amount else {
            let most = key_switch::estimate_largest_payment(path, network, id, to)?;
            return Ok((most.amount_zatoshi, most.fee_zatoshi));
        };
        let payment = key_switch::NotePayment::to(to, amount)?;
        let fee = key_switch::estimate_payment_fee(path, network, id, payment)?;
        return Ok((amount, fee));
    }
    let (_, q) = quote_payment(path, uuid, to, amount, max_scope)?;
    Ok((q.recipient_value.into_u64(), q.fee.into_u64()))
}

/// Returns the number of notes and the best payment they fund, largest notes first.
fn quote_payment(
    path: &str,
    uuid: &str,
    to: &str,
    amount: Option<u64>,
    max_scope: MaxScope,
) -> Result<(usize, QuotedPayment), WalletFailure> {
    let id = keys::parse_account_uuid(uuid)?;
    let mut db = crate::wallet::db::open_wallet_db_readonly_with_timeout(
        path,
        bonsai_network(),
        READ_DB_BUSY_TIMEOUT,
    )?;
    let height = target(&db)?;
    let recipient = destination(&db, id, to, height)?;
    if !matches!(recipient, Destination::PqTransparent(_)) {
        return Err("Ironwood funding requires a Quantum-Safe recipient".into());
    }
    // Only Ironwood notes fund this quote. Proposals still require a current
    // PQ index before checking ownership and reserving any inputs.
    if keys::get_verified_vault_signing_account(path, bonsai_network(), uuid)?.is_none() {
        account(&db, id)?;
    }
    let (coins, change) = ironwood_coins(&mut db, id, height)?;
    let device = Device::of(&db, id)?;
    let fee = rule(height)?;
    let amount = amount
        .map(Zatoshis::from_u64)
        .transpose()
        .map_err(error)?
        .map_or(PaymentAmount::Max, PaymentAmount::Exact);
    let select = |amount| -> Result<_, WalletFailure> {
        let mut best: Option<(usize, QuotedPayment)> = None;
        for count in 1..=coins.len() {
            let q = match payment::propose(
                &bonsai_network(),
                height,
                &coins[..count],
                &recipient,
                amount,
                Some(&change),
                &fee,
            ) {
                Ok(q) => q,
                Err(payment::PaymentError::InsufficientFunds) => continue,
                Err(e) => return Err(format!("Ironwood quote failed: {e:?}").into()),
            };
            if matches!(amount, PaymentAmount::Exact(_)) {
                return Ok((count, q));
            }
            if let Some(device) = device.filter(|d| !d.signs(&q.pczt, true)) {
                if max_scope == MaxScope::Vault {
                    if let Some((limit, max)) = best {
                        return Err(signer_limit(device, limit, coins.len(), &max));
                    }
                }
                break;
            }
            if best
                .as_ref()
                .is_none_or(|(_, prev)| q.recipient_value > prev.recipient_value)
            {
                best = Some((count, q));
            }
        }
        best.ok_or_else(|| "Not enough spendable Ironwood funds".into())
    };
    let (count, q) = select(amount)?;
    if let Some(device) =
        device.filter(|d| matches!(amount, PaymentAmount::Exact(_)) && !d.signs(&q.pczt, false))
    {
        let (limit, max) = select(PaymentAmount::Max)?;
        return Err(signer_limit(device, limit, count, &max));
    }
    Ok((count, q))
}

pub(crate) fn propose(
    path: &str,
    uuid: &str,
    to: &str,
    amount: u64,
    flow: &str,
) -> Result<send::ProposalResult, WalletFailure> {
    let network = bonsai_network();
    if key_switch::pays_from_new_keys(path, network)? {
        let id = keys::parse_account_uuid(uuid)?;
        let payment = key_switch::NotePayment::to(to, amount)?;
        return key_switch::propose_payment(path, network, id, flow, payment);
    }
    with_wallet_db_write_lock("bonsai.ironwood.propose", || {
        proposal_locks::require_active_session()?;
        if flow.trim().is_empty() {
            return Err("Signing flow ID must not be empty".into());
        }
        schema(path)?;
        let id = keys::parse_account_uuid(uuid)?;
        let mut db = open_wallet_db_for_read(path, bonsai_network())?;
        let signer = db
            .get_account(id)
            .map_err(error)?
            .and_then(|a| keys::hardware_signer_kind(a.source()));
        signer_capability::require(signer, SignerCapability::ShieldedToQuantumSafe)?;
        if signer == Some(keys::HardwareSignerKind::Vault) {
            vault::require_vault(path, bonsai_network(), id)?;
        } else {
            account(&db, id)?;
        }
        let height = target(&db)?;
        require_index(path, id, height)?;
        let recipient = destination(&db, id, to, height)?;
        let owned = owned(path, &db, id, &recipient)?;
        let (durable, q) = db
            .propose_ironwood_payment(
                id,
                &tip(path, id)?,
                &recipient,
                PaymentAmount::Exact(Zatoshis::from_u64(amount).map_err(error)?),
                crate::wallet::confirmations_policy(),
                &rule(height)?,
            )
            .map_err(error)?;
        register(path, uuid, to, flow, durable, q, "ironwood", owned)
    })
}

pub(super) fn register(
    path: &str,
    uuid: &str,
    to: &str,
    flow: &str,
    durable: Uuid,
    mut q: QuotedPayment,
    source: &str,
    owned: bool,
) -> Result<send::ProposalResult, WalletFailure> {
    let id = keys::parse_account_uuid(uuid)?;
    let mut draft = DraftReservation {
        path,
        stage: durable,
        durable: Some(durable),
        handle: None,
        committed: false,
    };
    let mut db = open_wallet_db_for_read(path, bonsai_network())?;
    #[cfg(feature = "bonsai-hardware")]
    if source == "ironwood" && ledger::account_index(&db, id)?.is_some() {
        let actions = q
            .pczt
            .ironwood_bundle()
            .map_err(|e| format!("{e:?}"))?
            .ok_or("Missing Ironwood bundle")?
            .actions()
            .len();
        if actions > crate::wallet::ledger::limits::MAX_SHIELDED_ACTIONS_PER_POOL {
            // Release the SDK reservation before re-quoting the same notes.
            drop(draft);
            let (limit, max) = quote_payment(path, uuid, to, None, MaxScope::Signable)?;
            return Err(signer_limit(Device::Ledger, limit, actions, &max));
        }
    }
    #[cfg(feature = "bonsai-hardware")]
    if source == "ironwood" && keystone::is_keystone(&db, id)? {
        let size = keystone::signing_sizes(&q.pczt).ok_or("Invalid Keystone proposal")?;
        if !size.fits(false) {
            // Release the SDK's reservation before quoting the same notes again.
            drop(draft);
            let (limit, max) = quote_payment(path, uuid, to, None, MaxScope::Signable)?;
            return Err(signer_limit(Device::Keystone, limit, size.coins, &max));
        }
    }
    // As for Keystone and Ledger, an amount Vault cannot sign in one round is
    // refused with the coded signer limit and the Max it can sign.
    if source == "ironwood"
        && matches!(Device::of(&db, id)?, Some(Device::VizorVault))
        && !Device::VizorVault.signs(&q.pczt, false)
    {
        let actions = q
            .pczt
            .ironwood_bundle()
            .map_err(|e| format!("{e:?}"))?
            .map_or(0, |bundle| bundle.actions().len());
        // Release the SDK's reservation before quoting the same notes again.
        drop(draft);
        let (limit, max) = quote_payment(path, uuid, to, None, MaxScope::Signable)?;
        return Err(signer_limit(Device::VizorVault, limit, actions, &max));
    }
    let vault = if source == "ironwood" {
        keys::get_verified_vault_signing_account(path, bonsai_network(), uuid)?
            .map(|account| vault::round::request(path, &db, id, &account, &mut q.pczt, owned))
            .transpose()?
    } else {
        None
    };
    let (handle, _) = super::super::reserve_proposal_inputs(
        &mut db,
        path,
        bonsai_network(),
        vec![],
        q.pczt.expiry_height(),
        flow,
    )?;
    draft.handle = Some(handle);
    let pool = if source == "quantum_safe" {
        "ironwood"
    } else {
        "quantum_safe"
    };
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
    conn.execute("INSERT INTO ext_vizor_bonsai_payments(proposal_id,account_uuid,address,value,fee,owner_process,source_pool,recipient_owned,expiry_height,recipient_pool) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10)",params![durable,id.expose_uuid(),to,q.recipient_value.into_u64(),q.fee.into_u64(),PROCESS.as_str(),source,owned,u32::from(q.pczt.expiry_height()),pool]).map_err(error)?;
    REQUESTS.lock().map_err(error)?.insert(
        handle,
        Request {
            state: RequestState::Ready,
            vault,
            network: bonsai_network(),
            path: path.into(),
            account: id,
            flow: flow.into(),
            durable_id: durable,
            envelope: q.pczt.serialize(),
            funding: vec![],
            legacy: vec![],
            pq_keys: vec![],
            change_index: None,
            legacy_change: None,
            #[cfg(feature = "bonsai-hardware")]
            shielding: None,
            tex: None,
        },
    );
    draft.committed = true;
    Ok(send::ProposalResult {
        proposal_id: handle,
        needs_sapling_params: false,
        fee_zatoshi: q.fee.into_u64(),
    })
}

pub(crate) fn shield(
    path: &str,
    uuid: &str,
    flow: &str,
) -> Result<(send::ProposalResult, u64, String), String> {
    with_wallet_db_write_lock("bonsai.self_shield", || {
        proposal_locks::require_active_session()?;
        if flow.trim().is_empty() {
            return Err("Signing flow ID must not be empty".into());
        }
        schema(path)?;
        let id = keys::parse_account_uuid(uuid)?;
        let mut db = open_wallet_db_for_read(path, bonsai_network())?;
        let vault =
            keys::get_verified_vault_signing_account(path, bonsai_network(), uuid)?.is_some();
        if !vault {
            software_account(&db, id)?;
        }
        let height = target(&db)?;
        require_index(path, id, height)?;
        let address = fvk(&db, id)?.address_at(0u32, Scope::Internal);
        let to = zcash_keys::address::UnifiedAddress::from_receivers(
            Some(address),
            None,
            None,
            None,
            None,
        )
        .ok_or("Invalid internal receiver")?
        .to_zcash_address(bonsai_network().network_type())
        .to_string();
        if vault {
            return vault::propose_move(path, uuid, flow, to, Funding::Pq);
        }
        let recipient = Destination::Ironwood {
            network: bonsai_network().network_type(),
            address,
            ovk: None,
            user_address: None,
        };
        let coins = spendable_coins(path, id, height)?;
        let selected = coins
            .iter()
            .take(zcash_client_sqlite::wallet::pq_transparent::MAX_SHIELDED_COINS)
            .map(|c| {
                Ok(SelectedCoin::PqTransparent {
                    outpoint: c.outpoint.clone(),
                    coin: c.output,
                    public_key: c.key.public_key,
                    origin: key_origin(&db, id, &c.key)?,
                })
            })
            .collect::<Result<Vec<_>, String>>()?;
        let fee_rule = rule(height)?;
        let mut best = None;
        for count in 1..=selected.len() {
            match payment::propose(
                &bonsai_network(),
                height,
                &selected[..count],
                &recipient,
                PaymentAmount::Max,
                None,
                &fee_rule,
            ) {
                Ok(q)
                    if best
                        .as_ref()
                        .is_none_or(|p: &QuotedPayment| q.recipient_value > p.recipient_value) =>
                {
                    best = Some(q)
                }
                Ok(_) | Err(payment::PaymentError::InsufficientFunds) => {}
                Err(e) => return Err(format!("Quantum-Safe shielding: {e:?}")),
            }
        }
        let q = best.ok_or("Not enough confirmed Quantum-Safe funds to shield")?;
        let amount = q.recipient_value.into_u64();
        let durable = db
            .reserve_pq_transparent_payment(id, &q.pczt)
            .map_err(error)?;
        let proposal = register(path, uuid, &to, flow, durable, q, "quantum_safe", true)?;
        if let Some(request) = REQUESTS
            .lock()
            .map_err(error)?
            .get_mut(&proposal.proposal_id)
        {
            request.funding = coins.iter().map(|c| c.funding.clone()).collect();
            request.pq_keys = coins.iter().map(|c| c.key).collect();
        }
        Ok((proposal, amount, to))
    })
}
