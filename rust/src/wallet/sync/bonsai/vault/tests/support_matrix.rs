//! Wallet's side of the support matrix for Quantum-Safe and transparent
//! funding: each row's request through every Wallet entry point that could
//! build it, reviewed by the vendored Vault signer.

use super::*;
use crate::wallet::{
    sync::vault_send::Payment,
    vault::{
        qr_transport::VaultRequestQrProfile,
        support_matrix::{require_refusal, rows, Pipeline, Row},
    },
};
use transparent::keys::IncomingViewingKey as _;
use vizor_vault_core::spend::{OutputRole, ReceiverKind};

const FLOW: &str = "support-matrix";

fn encoded(address: zcash_keys::address::Address) -> String {
    address.to_zcash_address(&WalletNetwork::Test).to_string()
}

/// The viewing key in the account QR that `Vault::funded` imports.
fn account_ufvk() -> zcash_keys::keys::UnifiedFullViewingKey {
    let ufvk = Vault::qr(true).account().effective_watch_ufvk().unwrap();
    zcash_keys::keys::UnifiedFullViewingKey::decode(&WalletNetwork::Test, &ufvk).unwrap()
}

fn ironwood_ua(address: orchard::Address) -> String {
    zcash_keys::address::UnifiedAddress::from_receivers(Some(address), None, None, None, None)
        .unwrap()
        .to_zcash_address(WalletNetwork::Test.network_type())
        .to_string()
}

/// The address Wallet is asked to pay for the row's recipient.
fn address(row: &Row, vault: &Vault) -> String {
    use zcash_address::ToAddress;
    let ufvk = account_ufvk();
    match row.recipient.as_str() {
        "transparent" => recipient(),
        "tex" => {
            zcash_address::ZcashAddress::from_tex(WalletNetwork::Test.network_type(), [0x74; 20])
                .encode()
        }
        "quantum_safe" => quantum_safe_recipient(),
        "shielded_ua" => {
            let key =
                orchard::keys::SpendingKey::from_zip32_seed(&[9; 32], 1, zip32::AccountId::ZERO)
                    .unwrap();
            ironwood_ua(
                orchard::keys::FullViewingKey::from(&key)
                    .address_at(0u32, orchard::keys::Scope::External),
            )
        }
        "own_shielded" => ironwood_ua(
            ufvk.orchard()
                .unwrap()
                .address_at(0u32, orchard::keys::Scope::External),
        ),
        "own_transparent" => encoded(zcash_keys::address::Address::Transparent(
            ufvk.p2pkh()
                .unwrap()
                .derive_external_ivk()
                .unwrap()
                .derive_address(transparent::keys::NonHardenedChildIndex::ZERO)
                .unwrap(),
        )),
        "own_quantum_safe" => BonsaiReceiver::from_provisioned_key(
            &WalletNetwork::Test,
            &vault.public_key(),
            (TIP + 1).into(),
        )
        .unwrap()
        .address(),
        other => panic!("{}: no address for {other}", row.id),
    }
}

/// Vault's action and recipient kind for a reviewed request, derived as the
/// Vault matrix test derives them from its native review.
fn reviewed(
    review: &vizor_vault_core::signing_round_verification::PreparedCustodyFreeRound,
) -> (String, &'static str) {
    let linked = !review.review().verified_intermediates().is_empty();
    let payment = review.member_reviews().last().unwrap().1.payment().unwrap();
    let external = payment
        .outputs
        .iter()
        .find(|o| o.role == OutputRole::ExternalPayment);
    let recipient = match external.map(|o| o.receiver_kind) {
        Some(ReceiverKind::Transparent) if linked => "tex",
        Some(ReceiverKind::Transparent) => "transparent",
        Some(ReceiverKind::QuantumSafe) => "quantum_safe",
        Some(ReceiverKind::Orchard) => "shielded_ua",
        // A spent-key return carries a claim too. Keep it in the review
        // alongside a separately verified withdrawal destination.
        None if payment
            .outputs
            .iter()
            .any(|o| o.role == OutputRole::ClaimedOwnPayment) =>
        {
            "own_quantum_safe"
        }
        None if payment
            .outputs
            .iter()
            .any(|o| o.receiver_kind == ReceiverKind::Transparent) =>
        {
            "own_transparent"
        }
        None if payment
            .outputs
            .iter()
            .any(|o| o.receiver_kind == ReceiverKind::Orchard) =>
        {
            "own_shielded"
        }
        _ => panic!("unexpected recipient"),
    };
    ("payment".into(), recipient)
}

fn check_signing_copy(handle: u64, request: &SigningRoundRequest) {
    let original = REQUESTS.lock().unwrap()[&handle].envelope.clone();
    let qr = request.children()[0].request().pczt();
    let parse = |bytes| Pczt::parse_on_device(bytes, WalletNetwork::Test.network_type()).unwrap();
    let full = parse(&original);
    let Some(bundle) = full.ironwood_bundle().unwrap() else {
        assert!(qr == original);
        return;
    };
    let copy = parse(qr);
    let stripped = copy.ironwood_bundle().unwrap().unwrap();
    let count = bundle.actions().len();
    assert_eq!(stripped.actions().len(), count);
    if !full.pq_transparent().inputs().is_empty() {
        assert_eq!(count, 2);
        assert!(!full.spends_ironwood_notes().unwrap());
    } else {
        assert!(full.spends_ironwood_notes().unwrap());
    }
    // Vault has the viewing key of every spend it signs. Padding keeps its own.
    let signed_by_vault = (bundle.actions().iter())
        .filter(|action| action.spend().spend_auth_sig().is_none())
        .count();
    let witnesses = original.len() - qr.len() - 96 * signed_by_vault;
    assert!((1025 * count..=1029 * count).contains(&witnesses));
    for i in 0..count {
        if !full.pq_transparent().inputs().is_empty() {
            let spend = stripped.actions()[i].spend();
            assert!(spend.spend_auth_sig().is_some() && spend.fvk().is_some());
        }
        let (own, sent) = (bundle.actions()[i].spend(), stripped.actions()[i].spend());
        if own.spend_auth_sig().is_none() {
            let key = own.fvk().as_ref().unwrap().to_bytes();
            assert!(sent.fvk().is_none());
            // Neither the key nor its parts nk and rivk.
            for part in [&key[32..64], &key[64..]] {
                assert!(!qr.windows(32).any(|bytes| bytes == part));
            }
        } else {
            assert_eq!(sent.fvk(), own.fvk());
        }
        assert!(bundle.actions()[i].spend().witness().is_some());
        assert!(stripped.actions()[i].spend().witness().is_none());
        assert_eq!(
            full.ironwood_sighash(i).unwrap(),
            copy.ironwood_sighash(i).unwrap()
        );
    }
    assert!(copy.combine(full).unwrap().serialize() == original);
}

/// The request one Wallet entry point builds for a fresh funded Vault
/// account, as Vault reviews it, or why Wallet refused to build it.
async fn attempt(row: &Row, entry: &str) -> Result<(String, &'static str), String> {
    if row.funding == "orchard" {
        return ironwood_payment(row).await;
    }
    let vault = if row.funding == "transparent" {
        Vault::with_coins(&[1_000_000])
    } else {
        Vault::funded(&[1_000_000])
    };
    let to = address(row, &vault);
    let (path, uuid) = (vault.path().to_owned(), vault.uuid.clone());
    let proposal = match entry {
        "send" | "partial" => {
            let pool = match row.funding.as_str() {
                "quantum_safe" => "quantum_safe_only",
                "transparent" => "transparent",
                other => panic!("{}: {other} funding", row.id),
            };
            // The matrix move-out and shielding samples have no change.
            // ZIP 333 external spent-key change is an own-address payment
            // and changes the Vault headline to Send (tested separately).
            let amount = if entry == "send"
                && row.funding == "quantum_safe"
                && matches!(row.recipient.as_str(), "own_transparent" | "own_shielded")
            {
                quote_vault_max(&path, &uuid, &to, pool)
                    .map_err(|e| e.message)?
                    .0
            } else {
                100_000
            };
            crate::api::sync::propose_send(
                path.clone(),
                "test".into(),
                uuid.clone(),
                FLOW.into(),
                to.clone(),
                amount,
                None,
                Some(pool.into()),
            )
            .map(|p| p.proposal_id)
            .map_err(|e| e.message)?
        }
        "shield" => {
            crate::api::sync::propose_quantum_safe_shield(
                path.clone(),
                "test".into(),
                uuid.clone(),
                FLOW.into(),
            )?
            .proposal_id
        }
        "convert" => {
            crate::api::sync::propose_quantum_safe_conversion(
                path.clone(),
                "test".into(),
                uuid.clone(),
                FLOW.into(),
                row.funding.clone(),
            )?
            .proposal_id
        }
        other => panic!("unknown entry {other}"),
    };
    let mut payment = Payment::prepare(
        path,
        "",
        "test",
        uuid,
        proposal,
        FLOW.into(),
        VaultRequestQrProfile::Mobile,
    )
    .await?;
    let bytes = payment.request()?;
    check_signing_copy(proposal, &SigningRoundRequest::decode(&bytes).unwrap());
    let review = vault.review(&bytes);
    if row.recipient == "shielded_ua" && entry == "send" {
        let outputs = &review
            .member_reviews()
            .next()
            .unwrap()
            .1
            .payment()
            .unwrap()
            .outputs;
        assert!(outputs
            .iter()
            .any(|o| o.role == OutputRole::ExternalPayment && o.address == to));
    }
    assert_eq!(payment.requires_bonsai()?, row.funding == "quantum_safe");
    let response = sign_frames(&vault, &bytes);
    if row.funding == "transparent" {
        let mut corrupt = response.to_vec();
        *corrupt.last_mut().unwrap() ^= 1;
        assert!(payment.accept(&corrupt).is_err());
    }
    assert!(payment.accept(&response)?);
    if row.id == "ordinary-transparent-quantum-safe" {
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_on(
            WalletNetwork::Test,
            u64::from(TIP),
            HASH,
        )
        .await;
        // Before the first submission the SDK rechecks the transparent UTXO
        // against the live index. The QR deliberately carries no funding tx.
        let funding = REQUESTS.lock().unwrap()[&proposal].funding.clone();
        server.set_utxos(
            funding
                .iter()
                .map(|tx| {
                    let coin = &tx.transparent_bundle().unwrap().vout[0];
                    zcash_client_backend::proto::service::GetAddressUtxosReply {
                        address: String::new(),
                        txid: tx.txid().as_ref().to_vec(),
                        index: 0,
                        script: coin.script_pubkey().0 .0.clone(),
                        value_zat: coin.value().into_u64() as i64,
                        height: u64::from(COIN_HEIGHT),
                        pq: None,
                    }
                })
                .collect(),
        );
        let result = payment
            .broadcast(&server.url, None, None)
            .await
            .map_err(|e| e.message)?;
        assert_eq!(result.status, "broadcasted", "{:?}", result.message);
        assert_eq!(server.count("/SendTransaction"), 1);
    } else {
        payment.cancel()?;
    }
    if entry == "partial" {
        let expected = if row.recipient == "own_transparent" {
            ReceiverKind::Transparent
        } else {
            ReceiverKind::Orchard
        };
        let outputs = &review
            .member_reviews()
            .next()
            .unwrap()
            .1
            .payment()
            .unwrap()
            .outputs;
        assert!(outputs.iter().any(|o| matches!(
            o.role,
            OutputRole::OwnedInternal | OutputRole::OwnedExternalPayment
        ) && o.receiver_kind == expected
            && o.amount_zat == 100_000));
        assert!(outputs
            .iter()
            .all(|o| o.role != OutputRole::ExternalPayment));
    }
    Ok(reviewed(&review))
}

#[test]
fn vault_reviews_ironwood_payment_with_change_and_multiple_external_recipients() {
    let network = WalletNetwork::Test;
    let _network = crate::wallet::network::enter_pq_network(network);
    let vault = Vault::funded(&[1_000_000]);
    let row = rows()
        .into_iter()
        .find(|row| row.id == "ordinary-quantum-safe-shielded-ua")
        .unwrap();
    assert!(row.wallet_creates && row.vault_processes);
    let to = address(&row, &vault);
    let (quote, handle, _) = plan(
        vault.path(),
        &vault.uuid,
        &to,
        Some(100_000),
        Some(FLOW),
        Funding::Pq,
        MaxScope::Signable,
    )
    .unwrap();
    let mut round = V7Round::prepare(vault.path(), handle.unwrap(), FLOW, "test", &vault.uuid)
        .unwrap()
        .unwrap();
    let body = round.request().unwrap();
    // With identical IDs, the full request is still valid, but its response
    // must not authorize the compact request.
    let compact = SigningRoundRequest::decode(&body).unwrap();
    check_signing_copy(round.handle, &compact);
    let mut replaced = round.request.clone();
    replaced.envelope = compact.children()[0].request().pczt().to_vec();
    assert!(checked_request(&replaced).is_err());
    let full = SigningRoundRequest::new(
        compact.operation_id(),
        compact.network(),
        compact.account_commitment(),
        vec![
            vizor_vault_protocol::signing_round::SigningRoundRequestChild::new(
                0,
                vizor_vault_protocol::SigningRequest::new(
                    compact.children()[0].request().request_id,
                    compact.network(),
                    compact.account_commitment(),
                    round.request.envelope.clone(),
                )
                .unwrap(),
            ),
        ],
    )
    .unwrap();
    assert!(full.round_digest() != compact.round_digest());
    let other = vault.sign(&full.encode().unwrap()).encode().unwrap();
    assert!(round.accept(&other).is_err());
    assert_eq!(round.request().unwrap(), body);
    let verified = vault.review(&body);
    assert_eq!(reviewed(&verified), ("payment".into(), "shielded_ua"));
    let review = verified
        .member_reviews()
        .next()
        .unwrap()
        .1
        .payment()
        .unwrap();
    assert_eq!(review.outputs.len(), 2);
    assert!(review
        .outputs
        .iter()
        .any(|o| o.role == OutputRole::ExternalPayment
            && o.address == to
            && o.amount_zat == 100_000));
    assert!(quote.change_value.is_positive());
    assert!(review
        .outputs
        .iter()
        .any(|o| o.role == OutputRole::ClaimedOwnPayment
            && o.amount_zat == quote.change_value.into_u64()));
    round.accept(&vault.sign(&body).encode().unwrap()).unwrap();
    round.cancel().unwrap();

    // Carve a second external Quantum-Safe payment out of spent-key change and
    // verify Vault reviews and signs both external recipients plus change.
    let request = crate::wallet::sync::bonsai::vault::review_two_external_pq_recipients(
        vault.path(),
        network,
        &vault.uuid,
        &to,
    );
    let account = require_vault(vault.path(), network, vault.id()).unwrap();
    let signed = vault.sign(&request.encode().unwrap()).encode().unwrap();
    round::review(&account, &request)
        .unwrap()
        .verify_response(&signed)
        .unwrap();
}

/// Every final Vault request passes the pre-export review check, a linked TEX
/// pair and an own-address payment included, not only payments to another wallet.
#[test]
fn every_vault_request_passes_review_before_export() {
    let _network = crate::wallet::network::enter_pq_network(WalletNetwork::Test);
    for recipient in ["tex", "own_quantum_safe", "own_transparent", "quantum_safe"] {
        let vault = Vault::funded(&[1_000_000]);
        let row = rows()
            .into_iter()
            .find(|row| row.funding == "quantum_safe" && row.recipient == recipient)
            .unwrap_or_else(|| panic!("no quantum_safe row for {recipient}"));
        let to = address(&row, &vault);
        let before = super::PQ_REQUEST_REVIEWS.with(|n| n.get());
        let (_, handle, _) = plan(
            vault.path(),
            &vault.uuid,
            &to,
            Some(100_000),
            Some(FLOW),
            Funding::Pq,
            MaxScope::Signable,
        )
        .unwrap_or_else(|e| panic!("{recipient}: {e:?}"));
        assert_eq!(
            super::PQ_REQUEST_REVIEWS.with(|n| n.get()),
            before + 1,
            "{recipient}: checked before export"
        );
        discard(handle.unwrap(), FLOW).unwrap();
    }
}

/// Plans a Vault payment to `recipient` whose built payment `edit` changes
/// before the request is made, and checks Wallet's pre-export check refuses
/// it with `refusal` and leaves nothing behind: no stage row, no reserved
/// ephemeral address, no request.
fn refuses_edited_request(recipient: &str, edit: fn(Pczt, BlockHeight) -> Pczt, expected: &str) {
    let _network = crate::wallet::network::enter_pq_network(WalletNetwork::Test);
    let vault = Vault::funded(&[1_000_000]);
    let row = rows()
        .into_iter()
        .find(|row| row.funding == "quantum_safe" && row.recipient == recipient)
        .unwrap_or_else(|| panic!("no quantum_safe row for {recipient}"));
    let to = address(&row, &vault);
    super::PARENT_EDIT.with(|e| e.set(Some(edit)));
    let before = super::PQ_REQUEST_REVIEWS.with(|n| n.get());
    let refusal = plan(
        vault.path(),
        &vault.uuid,
        &to,
        Some(100_000),
        Some(FLOW),
        Funding::Pq,
        MaxScope::Signable,
    )
    .err()
    .unwrap_or_else(|| panic!("{recipient}: Wallet accepted an invalid edited request"));
    assert!(
        super::PARENT_EDIT.with(|e| e.get()).is_none(),
        "{recipient}: the edit never ran"
    );
    assert_eq!(
        super::PQ_REQUEST_REVIEWS.with(|n| n.get()),
        before + 1,
        "{recipient}: refused by the pre-export check"
    );
    assert!(
        refusal.message.contains(expected),
        "{recipient}: {}",
        refusal.message
    );
    let conn = open_wallet_raw_conn_with_timeout(vault.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let rows: u32 = conn
        .query_row("SELECT COUNT(*) FROM ext_vizor_bonsai_payments", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(rows, 0, "{recipient}: stage row left behind");
    assert!(
        proposal_locks::reserved_ephemeral_addresses(vault.path())
            .unwrap()
            .is_empty(),
        "{recipient}: ephemeral address still reserved"
    );
    assert!(
        !REQUESTS
            .lock()
            .unwrap()
            .values()
            .any(|request| request.path == vault.path()),
        "{recipient}: request stored"
    );
}

/// A linked TEX pair whose funding change went to another Quantum-Safe
/// wallet pays two external recipients: the TEX and that wallet. Vault's
/// review refuses the parent first, since every parent output after the
/// bridge must be the account's own key.
#[test]
fn wallet_refuses_a_linked_tex_whose_change_left_the_wallet() {
    refuses_edited_request(
        "tex",
        |pczt, height| {
            crate::wallet::sync::bonsai::vault::foreign_change(pczt, height, &[[0x75; 32]])
        },
        "Vault refused v7 payment",
    );
}

/// Bounded multi-recipient Quantum-Safe payments pass pre-export review up to
/// `MAX_PQ_OUTPUTS` (16), while a seventeenth output is refused atomically
/// before any stage row or request is left behind.
#[test]
fn wallet_reviews_up_to_sixteen_quantum_safe_outputs_and_refuses_seventeen() {
    let _network = crate::wallet::network::enter_pq_network(WalletNetwork::Test);
    let vault = Vault::funded(&[1_000_000]);
    let to = quantum_safe_recipient();
    super::PARENT_EDIT.with(|e| {
        e.set(Some(|pczt, height| {
            let extra: Vec<_> = (0..vizor_vault_protocol::signing_limits::MAX_PQ_OUTPUTS - 2)
                .map(|i| (10_000, [0x80 + i as u8; 32]))
                .collect();
            crate::wallet::sync::bonsai::vault::split_change_with_external_pq(
                &pczt, height, &extra, true,
            )
        }))
    });
    let (_, handle, _) = plan(
        vault.path(),
        &vault.uuid,
        &to,
        Some(100_000),
        Some(FLOW),
        Funding::Pq,
        MaxScope::Signable,
    )
    .unwrap();
    let mut round = V7Round::prepare(vault.path(), handle.unwrap(), FLOW, "test", &vault.uuid)
        .unwrap()
        .unwrap();
    let body = round.request().unwrap();
    let verified = vault.review(&body);
    let review = verified
        .member_reviews()
        .next()
        .unwrap()
        .1
        .payment()
        .unwrap();
    assert_eq!(
        review.outputs.len(),
        vizor_vault_protocol::signing_limits::MAX_PQ_OUTPUTS
    );
    assert_eq!(
        review
            .outputs
            .iter()
            .filter(|o| o.role == OutputRole::ExternalPayment)
            .count(),
        vizor_vault_protocol::signing_limits::MAX_PQ_OUTPUTS - 1
    );
    round.accept(&vault.sign(&body).encode().unwrap()).unwrap();
    round.cancel().unwrap();

    refuses_edited_request(
        "own_quantum_safe",
        |pczt, height| {
            crate::wallet::sync::bonsai::vault::foreign_change(
                pczt,
                height,
                &[[0x75; 32]; vizor_vault_protocol::signing_limits::MAX_PQ_OUTPUTS],
            )
        },
        "Invalid v7 payment",
    );
}

/// Two external Quantum-Safe recipients plus spent-key change review, sign,
/// accept QR response frames, and broadcast end-to-end.
#[tokio::test(flavor = "multi_thread")]
async fn wallet_signs_and_broadcasts_two_external_quantum_safe_recipients_with_change() {
    let network = WalletNetwork::Test;
    let _network = crate::wallet::network::enter_pq_network(network);
    let vault = Vault::funded(&[1_000_000]);
    let first = quantum_safe_recipient();
    let second = BonsaiReceiver::from_commitment(
        network.network_type(),
        zcash_address::unified::PqScheme::Bonsai,
        [0x75; 32],
    )
    .address();
    super::PARENT_EDIT.with(|e| {
        e.set(Some(|pczt, height| {
            crate::wallet::sync::bonsai::vault::split_change_with_external_pq(
                &pczt,
                height,
                &[(150_000, [0x75; 32])],
                true,
            )
        }))
    });
    let (_, handle, _) = plan(
        vault.path(),
        &vault.uuid,
        &first,
        Some(100_000),
        Some(FLOW),
        Funding::Pq,
        MaxScope::Signable,
    )
    .unwrap();
    let mut payment = Payment::prepare(
        vault.path().to_owned(),
        "",
        "test",
        vault.uuid.clone(),
        handle.unwrap(),
        FLOW.into(),
        VaultRequestQrProfile::Mobile,
    )
    .await
    .unwrap();
    assert!(payment.requires_bonsai().unwrap());
    let bytes = payment.request().unwrap();
    let verified = vault.review(&bytes);
    let outputs = &verified
        .member_reviews()
        .next()
        .unwrap()
        .1
        .payment()
        .unwrap()
        .outputs;
    assert_eq!(outputs.len(), 3);
    assert!(outputs.iter().any(|o| o.role == OutputRole::ExternalPayment
        && o.address == first
        && o.amount_zat == 100_000));
    assert!(outputs.iter().any(|o| o.role == OutputRole::ExternalPayment
        && o.address == second
        && o.amount_zat == 150_000));
    assert_eq!(
        outputs
            .iter()
            .filter(|o| o.role == OutputRole::ClaimedOwnPayment)
            .count(),
        1
    );
    let response = sign_frames(&vault, &bytes);
    assert!(payment.accept(&response).unwrap());
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_on(
        network,
        u64::from(TIP),
        HASH,
    )
    .await;
    let result = payment.broadcast(&server.url, None, None).await.unwrap();
    assert_eq!(result.status, "broadcasted", "{:?}", result.message);
    assert_eq!(server.count("/SendTransaction"), 1);
}

#[test]
fn wallet_reviews_two_external_quantum_safe_recipients_with_change() {
    let network = WalletNetwork::Test;
    let _network = crate::wallet::network::enter_pq_network(network);
    let vault = Vault::funded(&[1_000_000]);
    let request = crate::wallet::sync::bonsai::vault::review_two_external_pq_recipients(
        vault.path(),
        network,
        &vault.uuid,
        &quantum_safe_recipient(),
    );
    let account = require_vault(vault.path(), network, vault.id()).unwrap();
    let signed = vault.sign(&request.encode().unwrap()).encode().unwrap();
    round::review(&account, &request)
        .unwrap()
        .verify_response(&signed)
        .unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn vault_partial_withdrawals_verify_the_destination_and_spent_key_change() {
    let _network = crate::wallet::network::enter_pq_network(WalletNetwork::Test);
    for row in rows().into_iter().filter(|row| {
        matches!(
            row.id.as_str(),
            "ordinary-quantum-safe-own-shielded" | "ordinary-quantum-safe-own-transparent"
        )
    }) {
        assert_eq!(
            attempt(&row, "partial").await.unwrap(),
            ("payment".to_owned(), "own_quantum_safe")
        );
    }
}

/// Ordinary sends go through `propose_send`; own-account moves also through
/// Wallet's dedicated shielding and conversion entry points.
fn entries(row: &Row) -> Vec<&'static str> {
    let mut entries = vec!["send"];
    match (row.funding.as_str(), row.recipient.as_str()) {
        ("quantum_safe", "own_shielded") => entries.push("shield"),
        ("transparent", "own_quantum_safe") => entries.push("convert"),
        _ => {}
    }
    entries
}

#[tokio::test(flavor = "multi_thread")]
async fn wallet_builds_exactly_the_quantum_safe_rows_the_matrix_claims() {
    let _network = crate::wallet::network::enter_pq_network(WalletNetwork::Test);
    let rows: Vec<Row> = rows()
        .into_iter()
        .filter(|row| row.pipeline() == Pipeline::QuantumSafe)
        .collect();
    assert!(!rows.is_empty());
    let mut disagreements = vec![];
    for row in &rows {
        let mut outcomes = vec![];
        for entry in entries(row) {
            let outcome = attempt(row, entry).await;
            if let Err(error) = &outcome {
                require_refusal(row, error);
            }
            outcomes.push((entry, outcome));
        }
        if outcomes.iter().any(|(_, outcome)| {
            outcome.as_ref().is_ok_and(|(review, recipient)| {
                Some(review) == row.review.as_ref() && *recipient == row.recipient
            }) != row.wallet_creates
        }) {
            disagreements.push(format!("{}: {outcomes:?}", row.id));
        }
    }
    // A new disagreement with Vault needs a known gap in Vault's matrix; a
    // closed gap needs its removal.
    assert!(disagreements.is_empty(), "{disagreements:#?}");
}

fn ironwood_account() -> (tempfile::NamedTempFile, String) {
    ironwood_account_with(&[1_000_000])
}

fn ironwood_account_with(values: &[u64]) -> (tempfile::NamedTempFile, String) {
    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    let uuid = crate::wallet::sync::vault_send::tests::fund_vault_ironwood_notes(
        path,
        TIP,
        Vault::qr(true),
        values,
    );
    let id = keys::parse_account_uuid(&uuid).unwrap();
    let mut db = open_wallet_db_for_read(path, WalletNetwork::Test).unwrap();
    assert!(provision_shared(
        path,
        WalletNetwork::Test,
        &mut db,
        id,
        PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap()
    )
    .unwrap());
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute(
        "UPDATE pq_transparent_accounts SET initial_scan_required=0,
         target_height=?1, target_hash=(SELECT hash FROM blocks WHERE height=?1)",
        [TIP],
    )
    .unwrap();
    conn.execute(
        "UPDATE pq_transparent_keys SET scanned_start=(SELECT birthday_height FROM accounts WHERE accounts.id=account_id),
         scanned_height=?1, scanned_hash=(SELECT hash FROM blocks WHERE height=?1)",
        [TIP],
    ).unwrap();
    (file, uuid)
}

async fn ironwood_payment(row: &Row) -> Result<(String, &'static str), String> {
    use vizor_vault_core::{
        signing_round_verification::{prepare_request, SigningRoundLimits},
        spend::{OutputRole, ReceiverKind},
    };
    use vizor_vault_protocol::signing_round::{
        SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
    };
    let (file, uuid) = ironwood_account();
    let path = file.path().to_str().unwrap();
    let network = WalletNetwork::Test;
    let id = keys::parse_account_uuid(&uuid)?;
    let account = require_vault(path, network, id)?;
    let to = if row.recipient == "own_quantum_safe" {
        BonsaiReceiver::from_provisioned_key(
            &network,
            &describe::receiving_key(path, id)?,
            (TIP + 1).into(),
        )
        .unwrap()
        .address()
    } else {
        quantum_safe_recipient()
    };
    assert!(shielded::quote_vault_max(path, &uuid, &to).unwrap().0 > 100_000);
    let proposal = crate::api::sync::propose_send(
        path.into(),
        "test".into(),
        uuid.clone(),
        FLOW.into(),
        to.clone(),
        100_000,
        None,
        Some("ironwood".into()),
    )
    .map_err(|e| e.message)?;
    let payment = crate::api::vault_send::prepare_vault_payment(
        path.into(),
        String::new(),
        "test".into(),
        uuid,
        proposal.proposal_id,
        FLOW.into(),
        VaultRequestQrProfile::Mobile,
        None,
    )
    .await?;
    let transport = payment.request()?.transport;
    let mut receiver = SigningRoundRequestReassembler::new_untimed();
    let round = (0..vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS)
        .find_map(|_| {
            let frame = transport.next_request_frame().unwrap();
            match receiver.receive(&frame, std::time::Duration::ZERO).unwrap() {
                SigningRoundRequestReceiveStatus::Complete(decoded) => Some(*decoded),
                _ => None,
            }
        })
        .expect("complete signing request");
    check_signing_copy(proposal.proposal_id, &round);
    let bytes = round.encode().unwrap();
    let pczt = Pczt::parse(
        round.children()[0].request().pczt(),
        &network,
        (TIP + 1).into(),
    )
    .unwrap();
    let origins = pczt.pq_transparent().outputs()[0].key_origins();
    let prepared = prepare_request(
        &account.export.signing_account_context().unwrap(),
        crate::wallet::vault::signing::policy::round(&round).unwrap(),
        round,
        SigningRoundLimits::for_signing_request().unwrap(),
    )
    .unwrap();
    let review = prepared
        .member_reviews()
        .next()
        .unwrap()
        .1
        .payment()
        .unwrap();
    let output = review
        .outputs
        .iter()
        .find(|output| output.receiver_kind == ReceiverKind::QuantumSafe)
        .unwrap();
    assert_eq!(output.address, to);
    assert_eq!(output.amount_zat, 100_000);
    let recipient = match output.role {
        OutputRole::ClaimedOwnPayment => {
            assert_eq!(origins.len(), 1);
            assert_eq!(
                external_pq_key(origins.values().next().unwrap()),
                Some((0, 0))
            );
            "own_quantum_safe"
        }
        OutputRole::ExternalPayment => {
            assert!(origins.is_empty());
            "quantum_safe"
        }
        other => panic!("unexpected role {other:?}"),
    };
    let response = crate::wallet::vault::sign_host_request(&bytes);
    assert!(payment.accept(&transport, Some(response))?);
    payment.cancel()?;
    Ok(("payment".into(), recipient))
}

#[tokio::test(flavor = "multi_thread")]
async fn vault_reviews_ironwood_to_own_and_multiple_external_quantum_safe() {
    let network = WalletNetwork::Test;
    let _network = crate::wallet::network::enter_pq_network(network);
    for recipient in ["own_quantum_safe", "quantum_safe"] {
        let row = rows()
            .into_iter()
            .find(|r| r.funding == "orchard" && r.recipient == recipient)
            .unwrap();
        assert!(row.wallet_creates && row.vault_processes);
        assert_eq!(
            attempt(&row, "send").await.unwrap(),
            ("payment".into(), recipient)
        );
    }

    // Split a real Ironwood payment before IO finalization and verify Vault
    // reviews and signs bounded multiple external Quantum-Safe recipients.
    let (file, uuid) = ironwood_account();
    let path = file.path().to_str().unwrap();
    let id = keys::parse_account_uuid(&uuid).unwrap();
    let request = crate::wallet::sync::bonsai::vault::review_two_external_ironwood_recipients(
        path, network, &uuid,
    );
    let account = require_vault(path, network, id).unwrap();
    let response = crate::wallet::vault::sign_host_request(&request.encode().unwrap());
    round::review(&account, &request)
        .unwrap()
        .verify_response(&response)
        .unwrap();
}

/// Vizor Vault signs one Ironwood round of at most `MAX_ACTIONS_PER_POOL`
/// actions. As for Keystone and Ledger, Max offers what it can sign, and a
/// larger amount is refused with the coded signer limit before review.
#[tokio::test(flavor = "multi_thread")]
async fn vault_ironwood_quotes_stay_within_one_vault_round() {
    use crate::wallet::failure::FailureCode;
    let _network = crate::wallet::network::enter_pq_network(WalletNetwork::Test);
    let round = vizor_vault_protocol::signing_limits::MAX_ACTIONS_PER_POOL;
    let notes = round + 1;
    let (file, uuid) = ironwood_account_with(&vec![1_000_000; notes]);
    let path = file.path().to_str().unwrap();
    let to = quantum_safe_recipient();
    let failure = shielded::quote_vault_max(path, &uuid, &to).unwrap_err();
    let Some(FailureCode::QuantumSafeSignerLimit(limit)) = failure.code else {
        panic!("Missing Vizor Vault suggestion: {failure:?}");
    };
    assert_eq!(limit.device, "Vizor Vault");
    assert_eq!(limit.needed as usize, notes);
    assert!(limit.coins as usize <= round);
    let (amount, fee) = shielded::quote(path, &uuid, &to, None).unwrap();
    assert_eq!(limit.sendable_zatoshi, amount);
    assert_eq!(amount + fee, u64::from(limit.coins) * 1_000_000);
    let refused = shielded::quote(path, &uuid, &to, Some(amount + 500_000)).unwrap_err();
    assert!(
        matches!(refused.code, Some(FailureCode::QuantumSafeSignerLimit(_))),
        "{refused:?}"
    );
    let Err(proposed) = shielded::propose(path, &uuid, &to, amount + 500_000, FLOW) else {
        panic!("Oversized Vault proposal accepted");
    };
    assert!(
        matches!(proposed.code, Some(FailureCode::QuantumSafeSignerLimit(_))),
        "{proposed:?}"
    );
    // The refused proposal released its notes: the signable amount still quotes.
    assert_eq!(
        shielded::quote(path, &uuid, &to, Some(amount)).unwrap(),
        (amount, fee)
    );
    // A smaller amount over the same notes adds Ironwood change and still fits.
    let less = amount - 500_000;
    assert_eq!(
        shielded::quote(path, &uuid, &to, Some(less)).unwrap().0,
        less
    );
    // Vault's own round preparation accepts the capped Max.
    let proposal = crate::api::sync::propose_send(
        path.into(),
        "test".into(),
        uuid.clone(),
        FLOW.into(),
        to.clone(),
        amount,
        None,
        Some("ironwood".into()),
    )
    .map_err(|e| e.message)
    .unwrap();
    let payment = crate::api::vault_send::prepare_vault_payment(
        path.into(),
        String::new(),
        "test".into(),
        uuid.clone(),
        proposal.proposal_id,
        FLOW.into(),
        VaultRequestQrProfile::Mobile,
        None,
    )
    .await
    .unwrap();
    assert!(payment.request().is_ok());
    payment.cancel().unwrap();
    // The own-key origin `round::request` adds still fits the round.
    let id = keys::parse_account_uuid(&uuid).unwrap();
    let own = BonsaiReceiver::from_provisioned_key(
        &WalletNetwork::Test,
        &describe::receiving_key(path, id).unwrap(),
        (TIP + 1).into(),
    )
    .unwrap()
    .address();
    let (own_max, _) = shielded::quote(path, &uuid, &own, None).unwrap();
    let proposal = crate::api::sync::propose_send(
        path.into(),
        "test".into(),
        uuid.clone(),
        FLOW.into(),
        own,
        own_max,
        None,
        Some("ironwood".into()),
    )
    .map_err(|e| e.message)
    .unwrap();
    let payment = crate::api::vault_send::prepare_vault_payment(
        path.into(),
        String::new(),
        "test".into(),
        uuid,
        proposal.proposal_id,
        FLOW.into(),
        VaultRequestQrProfile::Mobile,
        None,
    )
    .await
    .unwrap();
    assert!(payment.request().is_ok());
    payment.cancel().unwrap();
}
