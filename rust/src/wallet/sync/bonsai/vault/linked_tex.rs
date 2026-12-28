//! Encode the shared TEX payment for a single linked Vault approval.
use super::*;
use transparent::pczt::{Bundle, ParseError};
use zcash_primitives::transaction::{builder::PcztParts, v7::V7Fields, Authorization, TxVersion};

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
        parent.pq_transparent().extract_effects(),
    )
    .map_err(|_| "Invalid TEX parent")?;
    let payment = tex::payment_pczt(db, id, leg, &tx, height)?;
    // Vault requires a v3 envelope. Move the wallet's transparent bundle
    // across unchanged except for wallet-local recipient metadata.
    let payment = ::pczt::roles::redactor::Redactor::new(payment)
        .redact_transparent_with(|mut b| b.redact_outputs(|mut o| o.clear_proprietary()))
        .finish();
    let mut transparent = None;
    ::pczt::roles::low_level_signer::Signer::new(payment)
        .sign_transparent_with::<ParseError, _>(|_, bundle, _| {
            transparent = Some(std::mem::replace(bundle, Bundle::parse(vec![], vec![])?));
            Ok(())
        })
        .map_err(|e| format!("Invalid TEX bundle: {e:?}"))?;
    Pczt::from_parts(
        PcztParts {
            params: bonsai_network(),
            version: TxVersion::V7,
            consensus_branch_id: BranchId::Nu8,
            lock_time: 0,
            expiry_height: parent.expiry_height(),
            fee: leg.fee,
            zip233_amount: Zatoshis::ZERO,
            transparent,
            sapling: None,
            orchard: None,
            ironwood: None,
            pq_transparent: None,
        },
        height,
    )
    .map(|p| p.serialize())
    .map_err(|e| format!("Invalid TEX child: {e:?}"))
}
