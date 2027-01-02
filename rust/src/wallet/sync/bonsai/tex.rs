//! Vault payments to a ZIP 320 TEX address. A TEX recipient may only see P2PKH or
//! P2SH sources, so the Vault pays a fresh ephemeral P2PKH address of the account
//! (leg A, a Bonsai payment), and that address pays the TEX (leg B, an ordinary
//! transparent transaction expiring with A). Both legs are signed before either is
//! stored. Once the server accepts A, both legs move into the ordinary wallet, which
//! tracks, resubmits and expires B like any other send.
use super::*;
use std::collections::BTreeMap;
use transparent::{address::TransparentAddress, bundle::OutPoint};
use zcash_address::{ToAddress, ZcashAddress};
use zcash_client_backend::{
    data_api::wallet::ConfirmationsPolicy,
    fees::TransactionBalance,
    proposal::Proposal,
    wallet::{OvkPolicy, WalletTransparentOutput},
    zip321::{Payment, TransactionRequest},
};
use zcash_primitives::transaction::{
    builder::BundlePadding,
    fees::{
        transparent::InputSize,
        zip317::{P2PKH_STANDARD_INPUT_SIZE, P2PKH_STANDARD_OUTPUT_SIZE},
        FeeRule as _,
    },
    txid::{to_txid, TxIdDigester},
    Authorization, TransactionData,
};
use zcash_protocol::consensus::NetworkUpgrade;

/// The TEX half of a Vault payment.
#[derive(Clone)]
pub(super) struct Leg {
    /// The P2PKH address the TEX encodes.
    to: TransparentAddress,
    pub(super) ephemeral: TransparentAddress,
    index: NonHardenedChildIndex,
    /// What the TEX receives.
    value: Zatoshis,
    /// Leg B's fee, which leg A pays to the ephemeral address on top of `value`.
    pub(super) fee: Zatoshis,
}

/// The P2PKH address `to` encodes, when `to` is a TEX address.
pub(super) fn recipient(to: &str) -> Option<TransparentAddress> {
    match zcash_keys::address::Address::decode(&bonsai_network(), to)? {
        zcash_keys::address::Address::Tex(hash) => Some(TransparentAddress::PublicKeyHash(hash)),
        _ => None,
    }
}

/// Leg B's fee at `height`: one P2PKH input paying one P2PKH output.
pub(super) fn fee(height: BlockHeight) -> Result<Zatoshis, String> {
    let network = bonsai_network();
    send::ConservativeZip317FeeRule::for_target(&network, height)
        .fee_required(
            &network,
            height,
            [InputSize::Known(P2PKH_STANDARD_INPUT_SIZE)],
            [P2PKH_STANDARD_OUTPUT_SIZE],
            0,
            0,
            0,
            zcash_primitives::transaction::fees::IronwoodFeeInputs::default(),
        )
        .map_err(|e| format!("TEX fee: {e:?}"))
}

/// Reserves the account's next ephemeral address for leg A to pay.
pub(super) fn reserve(
    db: &mut WalletDatabase,
    id: AccountUuid,
    to: TransparentAddress,
    value: Zatoshis,
    fee: Zatoshis,
) -> Result<Leg, String> {
    use zcash_client_backend::data_api::WalletWrite;
    let (ephemeral, metadata) = db
        .reserve_next_n_ephemeral_addresses(id, 1)
        .map_err(error)?
        .pop()
        .ok_or("No ephemeral address was reserved")?;
    let index = metadata
        .source()
        .address_index()
        .ok_or("Ephemeral address index is missing")?;
    Ok(Leg {
        to,
        ephemeral,
        index,
        value,
        fee,
    })
}

/// Returns proposal `proposal`'s ephemeral address when nothing has paid it, so
/// cancelled reviews cannot exhaust the ephemeral gap limit. Call only for drafts
/// that were never signed.
pub(super) fn release(conn: &rusqlite::Connection, proposal: Uuid) -> Result<(), String> {
    conn.execute(
        "UPDATE addresses SET exposed_at_height=NULL
         WHERE key_scope=2 AND cached_transparent_receiver_address=(
             SELECT ephemeral FROM ext_vizor_bonsai_payments WHERE proposal_id=?1)
           AND NOT EXISTS(SELECT 1 FROM transparent_received_outputs o WHERE o.address_id=addresses.id)",
        [proposal],
    )
    .map_err(error)?;
    Ok(())
}

/// Builds leg B, which spends `a`'s output to the ephemeral address and pays the
/// TEX, expiring with `a`.
/// ZIP 244 commits to the effects, so Vault can use these same inputs before
/// signing A. The other signers supply the finalized transaction.
pub(super) fn payment_pczt<A: Authorization>(
    db: &mut WalletDatabase,
    id: AccountUuid,
    leg: &Leg,
    a: &TransactionData<A>,
    height: BlockHeight,
) -> Result<::pczt::Pczt, String> {
    let network = bonsai_network();
    let funded = (leg.value + leg.fee).ok_or("TEX amount overflow")?;
    let outputs = &a
        .transparent_bundle()
        .ok_or("TEX funding has no transparent output")?
        .vout;
    let mut paid = outputs
        .iter()
        .enumerate()
        .filter(|(_, out)| out.recipient_address() == Some(leg.ephemeral) && out.value() == funded);
    let (Some((index, out)), None) = (paid.next(), paid.next()) else {
        return Err("TEX funding must pay the ephemeral address exactly once".into());
    };
    let txid = to_txid(
        a.version(),
        a.consensus_branch_id(),
        &a.digest(TxIdDigester),
    );
    let input = WalletTransparentOutput::from_parts(
        OutPoint::new(*txid.as_ref(), index as u32),
        out.clone(),
        None,
        Some(()),
        Some(TransparentKeyScope::EPHEMERAL),
        None,
    )
    .ok_or("TEX funding output has an unsupported script")?;
    let TransparentAddress::PublicKeyHash(hash) = leg.to else {
        return Err("TEX recipient must be P2PKH".into());
    };
    let payment = Payment::new(
        ZcashAddress::from_tex(network.network_type(), hash),
        Some(leg.value),
        None,
        None,
        None,
        vec![],
    )
    .map_err(|e| format!("Invalid TEX payment: {e:?}"))?;
    let proposal: Proposal<_, zcash_client_sqlite::ReceivedNoteId> = Proposal::single_step(
        TransactionRequest::new(vec![payment]).map_err(|e| format!("TEX request: {e:?}"))?,
        BTreeMap::from([(0, PoolType::TRANSPARENT)]),
        vec![input],
        None,
        height,
        TransactionBalance::new(vec![], leg.fee).map_err(|_| "TEX fee overflow")?,
        send::ConservativeZip317FeeRule::for_target(&network, height),
        height.into(),
        ConfirmationsPolicy::default(),
        false,
        network.is_nu_active(NetworkUpgrade::Nu6_3, height),
    )
    .map_err(|e| format!("TEX proposal: {e}"))?;
    zcash_client_backend::data_api::wallet::create_pczt_from_proposal::<
        _,
        _,
        std::convert::Infallible,
        _,
        std::convert::Infallible,
        _,
    >(
        db,
        &network,
        id,
        OvkPolicy::Sender,
        &proposal,
        Some(a.expiry_height()),
        BundlePadding::DEFAULT,
    )
    .map_err(|e| format!("Create TEX payment: {e}"))
}

/// Leg A as signed in `pczt`. Finalizing a copy gives its txid, which signatures
/// don't change, before the signed PCZT is stored.
pub(super) fn funding(pczt: &[u8], height: BlockHeight) -> Result<Transaction, String> {
    Pczt::parse(pczt, &bonsai_network(), height)
        .and_then(Pczt::finalize)
        .and_then(|p| p.extract())
        .map_err(|e| format!("Extract TEX funding: {e:?}"))
}

/// Leg B's PCZT as `payment_pczt` builds it, serialized.
#[cfg(feature = "bonsai-hardware")]
pub(super) fn payment_bytes(
    path: &str,
    id: AccountUuid,
    leg: &Leg,
    a: &Transaction,
    height: BlockHeight,
) -> Result<Vec<u8>, String> {
    let mut db = open_wallet_db_for_read(path, bonsai_network())?;
    payment_pczt(&mut db, id, leg, a, height)?
        .serialize()
        .map_err(|e| format!("Serialize TEX payment: {e:?}"))
}

/// Leg B's bytes from the signed PCZT a Ledger returned for [`payment_bytes`].
#[cfg(feature = "bonsai-hardware")]
pub(super) fn signed_payment(signed: Vec<u8>) -> Result<Vec<u8>, String> {
    let pczt = ::pczt::Pczt::parse(&signed).map_err(|e| format!("Invalid TEX payment: {e:?}"))?;
    Ok(super::super::pczt::finalize_and_extract(pczt, None)?.raw_tx)
}

/// Signs leg B with the account's ephemeral key and returns its bytes.
pub(super) fn sign(
    pczt: ::pczt::Pczt,
    usk: &UnifiedSpendingKey,
    leg: &Leg,
) -> Result<Vec<u8>, String> {
    let sk = usk
        .transparent()
        .derive_secret_key(TransparentKeyScope::EPHEMERAL, leg.index)
        .map_err(error)?;
    let mut signer =
        ::pczt::roles::signer::Signer::new(pczt).map_err(|e| format!("TEX signer: {e:?}"))?;
    signer
        .sign_transparent(0, &sk)
        .map_err(|e| format!("TEX signing failed: {e:?}"))?;
    Ok(super::super::pczt::finalize_and_extract(signer.finish(), None)?.raw_tx)
}

fn read(raw: &[u8]) -> Result<Transaction, String> {
    Transaction::read(raw, zcash_protocol::consensus::BranchId::Nu8).map_err(error)
}

/// Submits proposal `proposal`'s leg B through `client`, then records both legs
/// unmined in the ordinary wallet, unless it already holds B. Call once the server
/// has accepted leg A. Returns the server's refusal, if any. A refused
/// B is still recorded, as for ordinary sends: the wallet resubmits it until it
/// expires. With no `client`, as past expiry, B is recorded unsent: an earlier
/// submission may still have mined it, which `reconcile_mined` finds out.
pub(super) async fn hand_off(
    path: &str,
    client: Option<&mut zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<tonic::transport::Channel>>,
    proposal: Uuid,
) -> Result<Option<String>, String> {
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
    let (a, b): (Vec<u8>, Vec<u8>) = conn
        .query_row(
            "SELECT p.signed_tx,m.payment_tx FROM ext_vizor_bonsai_payments m
             JOIN pq_transparent_proposals p ON p.id=m.proposal_id WHERE m.proposal_id=?1",
            [proposal],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .map_err(error)?;
    drop(conn);
    let (a, b_raw) = (read(&a)?, b);
    let b = read(&b_raw)?;
    let refusal = match client {
        Some(client) => {
            // A may have been submitted much earlier or on a different route.
            // Leave B with the signed proposal for the next refresh if this
            // channel cannot relay it. Past expiry the no-client path still
            // reconciles mined pairs without broadcasting.
            let payment =
                crate::wallet::sync_engine::fresh_payment_target(client, bonsai_network())
                    .await
                    .map_err(error)?;
            check_payment_window(b.transaction_branch(), b.expiry_height(), &payment)
                .map_err(|e| e.message)?;
            proposal_locks::require_active_session()?;
            match crate::wallet::sync_engine::send_transaction_with_status(client, &b_raw).await {
                Ok(response) => super::super::broadcast::send_response_rejection_error(&response),
                Err(e) => Some(e.to_string()),
            }
        }
        None => None,
    };
    with_wallet_db_write_lock("bonsai.tex_hand_off", || {
        let mut db = open_wallet_db_for_read(path, bonsai_network())?;
        if db.get_transaction(b.txid()).map_err(error)?.is_some() {
            return Ok(());
        }
        db.transactionally(|db| {
            for tx in [&a, &b] {
                zcash_client_backend::data_api::wallet::decrypt_and_store_transaction(
                    &bonsai_network(),
                    db,
                    tx,
                    None,
                )?;
                // Without this record, private status fails the sync while a leg is unmined.
                super::super::pczt::record_creation_of_fallback_round(db, &bonsai_network(), tx)?;
            }
            Ok::<_, zcash_client_sqlite::error::SqliteClientError>(())
        })
        .map_err(error)
    })?;
    Ok(refusal)
}

/// Hands off account `id`'s TEX payments whose leg A the server accepted or mined
/// but whose leg B the ordinary wallet doesn't hold yet. Past expiry, B can't be
/// sent, so a mined A is recorded with B unsent and left to `reconcile_mined`.
pub(super) async fn hand_off_pending(
    path: &str,
    client: &mut zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<tonic::transport::Channel>,
    url: &str,
    id: AccountUuid,
    tip: BlockHeight,
) -> Result<(), String> {
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
    let pending = conn
        .prepare(
            "SELECT proposal_id, expired FROM (
               SELECT m.proposal_id, m.txid, m.submitted,
                      p.expiry_height>0 AND p.expiry_height<=?2 AS expired, x.mined_height AS mined
               FROM ext_vizor_bonsai_payments m
               JOIN pq_transparent_proposals p ON p.id=m.proposal_id
               LEFT JOIN pq_transparent_transactions x ON x.txid=unhex(m.txid) AND x.mined_height>0
               WHERE m.account_uuid=?1 AND m.payment_tx IS NOT NULL AND p.signed_tx IS NOT NULL
                 AND NOT EXISTS(SELECT 1 FROM transactions t WHERE t.txid=unhex(m.payment_txid))) pending
             WHERE CASE WHEN expired THEN mined IS NOT NULL
                 AND NOT EXISTS(SELECT 1 FROM transactions t WHERE t.txid=unhex(pending.txid))
               ELSE submitted=1 OR mined IS NOT NULL END",
        )
        .map_err(error)?
        .query_map(params![id.expose_uuid(), u32::from(tip)], |r| {
            Ok((r.get::<_, Uuid>(0)?, r.get::<_, bool>(1)?))
        })
        .map_err(error)?
        .collect::<Result<Vec<_>, _>>()
        .map_err(error)?;
    for (proposal, expired) in pending {
        // Like other resubmissions, so the payment can't be linked to the sync's traffic.
        let mut isolated = None;
        if !expired && crate::network_privacy::is_tor_desired() {
            match crate::wallet::sync_engine::open_isolated_lwd_channel(url).await {
                Ok(channel) => isolated = Some(channel),
                Err(e) => {
                    log::warn!("Quantum-Safe: TEX payment not handed off: {e}");
                    continue;
                }
            }
        }
        let channel = match (expired, isolated.as_mut()) {
            (true, _) => None,
            (false, Some(isolated)) => Some(isolated),
            (false, None) => Some(&mut *client),
        };
        if let Err(e) = hand_off(path, channel, proposal).await {
            log::warn!("Quantum-Safe: TEX payment not handed off: {e}");
        }
    }
    reconcile_mined(path, client, id, tip).await
}

/// Records in the ordinary wallet the mined height of account `id`'s handed-off leg As
/// that the Vault saw mined by `tip`. The ordinary wallet can't see a PQ-funded A mine,
/// and stops asking about A and B 100 blocks past their expiry, so after a long absence
/// A's ephemeral address would never count as used, and the account would run out of
/// TEX addresses. A is recorded only with B's status known, as mined or as missing at
/// its expiry: with B unknown past expiry, the wallet would count A's output as
/// spendable. B's status comes from one public lookup; a private policy skips it, as
/// private transparent recovery records both legs.
async fn reconcile_mined(
    path: &str,
    client: &zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<tonic::transport::Channel>,
    id: AccountUuid,
    tip: BlockHeight,
) -> Result<(), String> {
    use crate::wallet::{sync_engine::enhancement, transaction_data::TransactionObservation};
    use zcash_client_backend::data_api::{
        status::{TransactionStatusRead as _, TransactionStatusWork},
        transparent_ledger::TransparentLedgerRead as _,
        TransactionStatus,
    };
    use zcash_primitives::transaction::TxId;
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
    let pairs = conn
        .prepare(
            "WITH legs AS (
               SELECT ta.txid AS a, ta.mined_height AS a_height, tb.txid AS b,
                      COALESCE(tb.expiry_height,0) AS b_expiry,
                      COALESCE(tb.mined_height IS NOT NULL OR (tb.expiry_height>0
                        AND tb.confirmed_unmined_at_height>=tb.expiry_height),0) AS known,
                      x.mined_height AS mined
               FROM ext_vizor_bonsai_payments m
               JOIN transactions ta ON ta.txid=unhex(m.txid)
               JOIN transactions tb ON tb.txid=unhex(m.payment_txid)
               JOIN pq_transparent_transactions x ON x.txid=ta.txid AND x.mined_height>0
               WHERE m.account_uuid=?1)
             SELECT a, mined, b, b_expiry, known FROM legs
             WHERE mined<=?2 AND CASE WHEN known THEN a_height IS NULL
               ELSE b_expiry>0 AND b_expiry<=?2 END",
        )
        .map_err(error)?
        .query_map(params![id.expose_uuid(), u32::from(tip)], |r| {
            Ok((
                TxId::from_bytes(r.get(0)?),
                BlockHeight::from(r.get::<_, u32>(1)?),
                TxId::from_bytes(r.get(2)?),
                BlockHeight::from(r.get::<_, u32>(3)?),
                r.get::<_, bool>(4)?,
            ))
        })
        .map_err(error)?
        .collect::<Result<Vec<_>, _>>()
        .map_err(error)?;
    if pairs.is_empty() {
        return Ok(());
    }
    let network = bonsai_network();
    let policy = enhancement::EnhancementPolicy::current(network);
    let exit = proposal_locks::is_shutting_down;
    let mut db = open_wallet_db_for_read(path, network)?;
    policy.configure_db(&mut db);
    for (a, a_mined, b, b_expiry, known) in pairs {
        // Unless B's status is known, ask about it publicly.
        let (b_status, gate) = if known {
            (None, None)
        } else {
            let work = db.transaction_status_work_for(b).map_err(error)?;
            let gate = crate::wallet::sync_engine::TransparentLookupGate::for_sync(
                policy.public_transparent_lookups(&db).map_err(error)?,
                path,
                network,
            )
            .map_err(error)?;
            if !matches!(work, TransactionStatusWork::Public(_)) || !gate.is_allowed() {
                continue;
            }
            let source =
                enhancement::status::lightwalletd_source(client.clone(), gate.clone(), &exit);
            match enhancement::status::reader(path, network, &exit, source)
                .observe(work, None)
                .await
            {
                Ok(observation) => (Some(TransactionObservation::from(observation)), Some(gate)),
                Err(e) => {
                    log::warn!("Quantum-Safe: TEX payment status not checked: {e}");
                    continue;
                }
            }
        };
        with_wallet_db_write_lock("bonsai.tex_reconcile", || {
            db.transactionally(|db| {
                let tip = db.chain_height()?;
                let b_known = match b_status {
                    None => true,
                    Some(TransactionObservation::Mined(height)) => tip >= Some(height),
                    // Missing means expired only once the wallet's tip has reached B's expiry.
                    Some(_) => tip >= Some(b_expiry),
                };
                if !b_known || tip < Some(a_mined) {
                    return Ok(());
                }
                // An answer received after a switch to private queries is dropped.
                if let Some(gate) = &gate {
                    if !gate.permits_applied(db.applied_transparent_policy()?) {
                        return Ok(());
                    }
                }
                if let Some(status) = b_status {
                    db.set_transaction_status(b, status.wallet_status())?;
                }
                db.set_transaction_status(a, TransactionStatus::Mined(a_mined))
            })
            .map_err(|e: zcash_client_sqlite::error::SqliteClientError| error(e))
        })?;
    }
    Ok(())
}
