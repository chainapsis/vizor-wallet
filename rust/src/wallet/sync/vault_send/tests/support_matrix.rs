//! Wallet's side of the support matrix for Orchard-protocol and Sapling
//! funding: each row's send through `propose_send` and `Payment::prepare`,
//! signed and revalidated with the vendored Vault signer.

use super::*;
use crate::wallet::vault::support_matrix::{require_refusal, rows, Pipeline, Row};
use transparent::keys::IncomingViewingKey as _;
use vizor_vault_core::spend::{OutputRole, ReviewPool};
use zcash_protocol::consensus::Parameters as _;

fn pool(pool: ReviewPool) -> &'static str {
    match pool {
        ReviewPool::QuantumSafe => "quantum_safe",
        ReviewPool::Transparent => "transparent",
        ReviewPool::Sapling => "sapling",
        ReviewPool::Orchard => "orchard",
        ReviewPool::Ironwood => "ironwood",
    }
}

fn ua(address: orchard::Address, n: WalletNetwork) -> String {
    zcash_keys::address::UnifiedAddress::from_receivers(Some(address), None, None, None, None)
        .unwrap()
        .to_zcash_address(n.network_type())
        .to_string()
}

/// The address Wallet is asked to pay for the row's recipient and pool. A
/// unified address names an Orchard receiver; the pool Wallet pays it in is
/// what the review shows.
pub(super) fn address(row: &Row, source: &AccountExport, n: WalletNetwork) -> String {
    use zcash_address::ToAddress;
    let ufvk = zcash_keys::keys::UnifiedFullViewingKey::decode(
        &n,
        &source.effective_watch_ufvk().unwrap(),
    )
    .unwrap();
    let encoded = |address: zcash_keys::address::Address| address.to_zcash_address(&n).to_string();
    match (row.recipient.as_str(), row.output_pool.as_deref()) {
        ("transparent", _) => encoded(zcash_keys::address::Address::Transparent(
            transparent::address::TransparentAddress::PublicKeyHash([7; 20]),
        )),
        ("tex", _) => zcash_address::ZcashAddress::from_tex(n.network_type(), [7; 20]).encode(),
        ("shielded_ua", _) => {
            let key =
                orchard::keys::SpendingKey::from_zip32_seed(&[9; 32], 1, zip32::AccountId::ZERO)
                    .unwrap();
            ua(
                orchard::keys::FullViewingKey::from(&key)
                    .address_at(0u32, orchard::keys::Scope::External),
                n,
            )
        }
        ("own_shielded", Some("sapling")) => encoded(zcash_keys::address::Address::Sapling(
            Box::new(ufvk.sapling().unwrap().default_address().1),
        )),
        ("own_shielded", _) => ua(
            ufvk.orchard()
                .unwrap()
                .address_at(0u32, orchard::keys::Scope::External),
            n,
        ),
        ("own_transparent", _) => encoded(zcash_keys::address::Address::Transparent(
            ufvk.p2pkh()
                .unwrap()
                .derive_external_ivk()
                .unwrap()
                .derive_address(transparent::keys::NonHardenedChildIndex::ZERO)
                .unwrap(),
        )),
        // Vault refuses Sapling funding to any Quantum-Safe output, so an
        // unprovisioned account pays another wallet's key for both rows.
        ("quantum_safe" | "own_quantum_safe", _) => {
            zcash_client_backend::pq_transparent::PqTransparentReceiver::from_commitment(
                n.network_type(),
                zcash_address::unified::PqScheme::Bonsai,
                [0x74; 32],
            )
            .address()
        }
        (other, _) => panic!("{}: no address for {other}", row.id),
    }
}

/// The recipient kind and pool Vault's review shows for Wallet's request,
/// derived as the Vault matrix test derives them from its native review.
fn reviewed(
    review: &vizor_vault_core::spend::SpendReview,
    linked: bool,
) -> (&'static str, &'static str) {
    let paid = |role| {
        review
            .outputs
            .iter()
            .filter(|output| output.role == role && output.amount_zat > 0)
            .map(|output| pool(output.pool))
            .collect::<std::collections::BTreeSet<_>>()
    };
    let one = |pools: std::collections::BTreeSet<&'static str>| {
        assert_eq!(pools.len(), 1, "one paid pool: {pools:?}");
        pools.into_iter().next().unwrap()
    };
    let external = paid(OutputRole::ExternalPayment);
    if !external.is_empty() {
        let paid = one(external);
        let kind = match paid {
            "transparent" if linked => "tex",
            "transparent" => "transparent",
            "sapling" => "sapling_address",
            _ => "shielded_ua",
        };
        return (kind, paid);
    }
    let owned = match paid(OutputRole::OwnedExternalPayment) {
        owned if owned.is_empty() => paid(OutputRole::OwnedInternal),
        owned => owned,
    };
    let paid = one(owned);
    (
        if paid == "transparent" {
            "own_transparent"
        } else {
            "own_shielded"
        },
        paid,
    )
}

/// The request Wallet builds for a fresh funded Vault account, as Vault's
/// signer reviews it, or why Wallet refused to build it.
pub(super) async fn attempt(row: &Row) -> Result<(&'static str, &'static str), String> {
    let n = WalletNetwork::Test;
    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    let uuid = fund_account_with(path, row.funding == "sapling");
    let source = identity(path, n, &uuid)?;
    let to = address(row, &source, n);
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_broadcast_on(
        n,
        u64::from(TIP),
    )
    .await;
    let proposal_id = if row.id == "ordinary-sapling-own-ironwood" {
        super::sapling_padding::propose(path, &uuid)
    } else if row.funding == "transparent" {
        use transparent::bundle::{OutPoint, TxOut};
        use zcash_client_backend::{data_api::WalletWrite, wallet::WalletTransparentOutput};
        let mut db = open_wallet_db_for_read(path, n)?;
        let key = zcash_keys::keys::UnifiedFullViewingKey::decode(
            &n,
            &source.effective_watch_ufvk().unwrap(),
        )
        .unwrap();
        let external = key
            .p2pkh()
            .unwrap()
            .derive_external_ivk()
            .unwrap()
            .default_address()
            .0;
        db.put_received_transparent_utxo(
            &WalletTransparentOutput::from_parts(
                OutPoint::new([42; 32], 0),
                TxOut::new(
                    zcash_protocol::value::Zatoshis::const_from_u64(1_000_000),
                    external.script().into(),
                ),
                Some((TIP - 5).into()),
                None,
                None,
                None,
            )
            .unwrap(),
        )
        .unwrap();
        drop(db);
        tokio::task::block_in_place(|| {
            crate::api::sync::propose_vault_shield(
                path.into(),
                "test".into(),
                uuid.clone(),
                FLOW.into(),
            )
        })
        .map_err(|e| e.message)?
    } else {
        crate::api::sync::propose_send(
            path.into(),
            "test".into(),
            uuid.clone(),
            FLOW.into(),
            to,
            100_000,
            None,
            Some("shielded_only".into()),
        )
        .map_err(|e| e.message)?
        .proposal_id
    };
    let mut payment = Payment::prepare(
        path.into(),
        &server.url,
        "test",
        uuid,
        proposal_id,
        FLOW.into(),
        VaultRequestQrProfile::Mobile,
    )
    .await?;
    let signing = source
        .signing_account_context()
        .map_err(|e| format!("{e:?}"))?;
    let (_, rounds, originals) = payment.progress();
    for _ in 0..rounds {
        let request = payment.request()?;
        payment.accept(&sign_frames(&signing, &request))?;
    }
    let Payment::Ordinary(payment) = payment else {
        return Err("not an ordinary round payment".into());
    };
    let (members, _) = payment
        .plan
        .revalidate_accepted_with_sapling_keys(&source, &views(&payment.originals))
        .map_err(|e| format!("{e:?}"))?;
    assert_eq!(members.len() as u32, originals);
    if row.funding == "transparent" {
        let inputs = &members[0].review().transparent_inputs;
        assert_eq!(inputs.len(), 1);
        assert_eq!(
            inputs[0].scope,
            vizor_vault_core::transparent_inputs::TransparentInputScope::External
        );
    }
    let derived = reviewed(members.last().unwrap().review(), originals == 2);
    payment.cancel()?;
    Ok(derived)
}

#[tokio::test(flavor = "multi_thread")]
async fn wallet_builds_exactly_the_ordinary_rows_the_matrix_claims() {
    let rows: Vec<Row> = rows()
        .into_iter()
        .filter(|row| row.pipeline() == Pipeline::Ordinary)
        .collect();
    assert!(!rows.is_empty());
    let mut disagreements = vec![];
    for row in &rows {
        let (builds, outcome) = match row.mode.as_str() {
            "ordinary" => {
                let outcome = attempt(row).await;
                if let Err(error) = &outcome {
                    require_refusal(row, error);
                    if row.funding == "sapling" && row.vault_processes {
                        assert!(
                            error.contains("Insufficient balance (have 0,"),
                            "{}: {error}",
                            row.id
                        );
                    }
                }
                let builds = outcome.as_ref().is_ok_and(|(recipient, paid)| {
                    *recipient == row.recipient && Some(*paid) == row.output_pool.as_deref()
                });
                (builds, format!("{outcome:?}"))
            }
            "voting" => {
                crate::wallet::vault::voting::tests::attempt();
                (
                    row.review.as_deref() == Some("voting_delegation"),
                    "verified voting delegation".into(),
                )
            }
            "batch" => (false, "no Wallet builder".into()),
            other => panic!("{}: unknown mode {other}", row.id),
        };
        if builds != row.wallet_creates {
            disagreements.push(format!("{}: builds={builds}, {outcome}", row.id));
        }
    }
    // A new disagreement with Vault needs a known gap in Vault's matrix; a
    // closed gap needs its removal.
    assert!(disagreements.is_empty(), "{disagreements:#?}");
}
