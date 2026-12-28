//! Encode the shared TEX payment for a single linked Vault approval.
use super::*;
use zcash_primitives::transaction::{v7::V7Fields, Authorization};

pub(in crate::wallet::sync::bonsai) fn child(
    db: &mut WalletDatabase,
    id: AccountUuid,
    leg: &tex::Leg,
    parent: &Pczt,
    height: BlockHeight,
) -> Result<Vec<u8>, String> {
    // The SDK keeps Pczt::effects private. Only the unshielded funding
    // transaction with a single reserved output is eligible here.
    if parent.has_shielded_activity()
        || parent.transparent().outputs().len() != 1
        || parent.lock_time().ok() != Some(0)
        || parent.zip233_amount().ok() != Some(Zatoshis::ZERO)
    {
        return Err("Invalid TEX funding".into());
    }
    struct Effects;
    impl Authorization for Effects {
        type TransparentAuth = transparent::bundle::EffectsOnly;
        type SaplingAuth = <Authorized as Authorization>::SaplingAuth;
        type OrchardAuth = <Authorized as Authorization>::OrchardAuth;
    }
    let mut fields = V7Fields::default();
    fields.value_deltas.transparent = parent.fee().map_err(|_| "Invalid parent fee")?.into();
    fields.value_deltas.fee = -fields.value_deltas.transparent;
    let tx = TransactionData::<Effects>::from_parts_v7_with_pq(
        BranchId::Nu8,
        0,
        parent.expiry_height(),
        parent
            .transparent()
            .extract_effects()
            .map_err(|_| "Invalid intermediate")?,
        None,
        None,
        None,
        fields,
        parent
            .pq_transparent()
            .extract_effects()
            .map_err(|_| "Invalid intermediate")?,
    )
    .map_err(|_| "Invalid TEX parent")?;
    let payment = tex::payment_pczt(db, id, leg, &tx, height)?;
    signer_view(payment)
}

/// The same version 5 transaction every other signer gets, reduced to what Vault needs.
pub(super) fn signer_view(payment: ::pczt::Pczt) -> Result<Vec<u8>, String> {
    if *payment.global().tx_version() != 5 {
        return Err("Expected a version 5 TEX payment".into());
    }
    let payment = ::pczt::roles::redactor::Redactor::new(payment)
        .redact_transparent_with(|mut b| b.redact_outputs(|mut o| o.clear_proprietary()))
        .finish();
    crate::wallet::vault::signing::compact_signer_view(payment)
        .map_err(|e| format!("Invalid TEX child: {e:?}"))
}

/// Supply the reviewed input key to the same signature verifier and
/// transaction extractor used for ordinary transparent spends.
pub(super) fn finalize(
    child: ::pczt::Pczt,
    key: [u8; 33],
    signature: &ActionSignature,
) -> Result<Vec<u8>, String> {
    let child = ::pczt::roles::updater::Updater::new(child)
        .update_transparent_with(|mut bundle| {
            bundle.update_input_with(0, |mut input| {
                input.set_hash160_preimage(key.to_vec());
                Ok(())
            })
        })
        .map_err(|e| format!("TEX child: {e:?}"))?
        .finish();
    let mut signer =
        ::pczt::roles::signer::Signer::new(child).map_err(|e| format!("TEX child: {e:?}"))?;
    crate::wallet::vault::signing::round_application::append_signature(&mut signer, signature)
        .map_err(|_| "Invalid Vault transparent signature")?;
    Ok(super::super::super::pczt::finalize_and_extract(signer.finish(), None)?.raw_tx)
}
