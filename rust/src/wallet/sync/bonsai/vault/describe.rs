//! Ownership proofs for the Wallet builder's three single-recipient v7 shapes.
use super::*;
use crate::wallet::sync::vault_send::transparent_keys::{self, OwnKey};
use std::collections::BTreeMap;
use transparent::{
    address::Script,
    pczt::{Bundle, Input, Output, ParseError},
};
use zcash_primitives::transaction::{builder::PcztParts, TxVersion};

/// Reconstruct the fixed receiver from the account QR's provisioned key.
/// A cached display address is never authority to claim an output.
pub(in crate::wallet::sync::bonsai) fn receiving_key(
    path: &str,
    id: AccountUuid,
) -> Result<PqPublicKeyRecord, String> {
    let key = open_readonly_conn(path)?
        .query_row(
            "SELECT public_key FROM pq_transparent_keys WHERE scope=0 AND key_index=0
         AND account_id=(SELECT id FROM accounts WHERE uuid=?1)",
            [id.expose_uuid()],
            |r| r.get(0),
        )
        .optional()
        .map_err(error)?
        .ok_or("Quantum-Safe receiving key unavailable")?;
    key_record(bonsai_network(), 0, key)
}

pub(in crate::wallet::sync::bonsai) fn describe(
    path: &str,
    db: &WalletDatabase,
    id: AccountUuid,
    height: BlockHeight,
    recipient: &Destination,
    source: &Inputs,
    mut pczt: Pczt,
) -> Result<Pczt, String> {
    if matches!(recipient, Destination::Ironwood { .. }) {
        if !source.legacy.is_empty()
            || pczt
                .spends_ironwood_notes()
                .map_err(|_| "Invalid Vault shield")?
        {
            return Err("Unsupported Vault shield".into());
        }
        pczt.finalize_io()
            .map_err(|e| format!("Finalize Vault shield: {e:?}"))?;
        return Ok(pczt);
    }
    let mut pq = pczt.pq_transparent().clone();
    let mut own_output = None;
    match recipient {
        Destination::PqTransparent(receiver) => {
            let key = receiving_key(path, id)?;
            let own = BonsaiReceiver::from_provisioned_key(&bonsai_network(), &key, height)
                .map_err(|_| "Invalid Vault receiver")?;
            if own.commitment() == receiver.commitment() {
                // The SDK appends spent-key change after the payment. Leave
                // its origin intact even when both pay the same public key.
                let output = pq
                    .outputs_mut()
                    .first_mut()
                    .ok_or("Missing Vault payment")?;
                if output.txout().commitment() != receiver.commitment() {
                    return Err("Vault recipient changed".into());
                }
                output
                    .set_key_origin(&key.public_key, key_origin(db, id, &key)?)
                    .map_err(|_| "Invalid Vault origin")?;
            } else if shielded::owned(path, db, id, recipient)? {
                return Err("Expected the fixed Quantum-Safe receiving key".into());
            } else if source.legacy.is_empty() {
                return Ok(pczt);
            }
        }
        Destination::Legacy { address, .. } => {
            own_output = transparent_keys::own_key(db, bonsai_network(), id, address)?;
            if own_output.is_none() {
                return Ok(pczt);
            }
        }
        Destination::Ironwood { .. } => unreachable!(),
    }
    let keys = source
        .legacy
        .iter()
        .map(|&(scope, child)| transparent_keys::derive(db, bonsai_network(), id, scope, child))
        .collect::<Result<Vec<OwnKey>, _>>()?;
    // The SDK exposes immutable bundles after propose. Rebuild only the
    // public-only shape, before any signature, retaining the original fee.
    if pczt.has_shielded_activity()
        || pczt.lock_time().ok() != Some(0)
        || pczt.zip233_amount().ok() != Some(Zatoshis::ZERO)
    {
        return Err("Unsupported Vault payment".into());
    }
    const SIGHASH_ALL: u8 = 1;
    let invalid = |e: ParseError| format!("Invalid proposal: {e:?}");
    let bundle = pczt.transparent();
    if bundle.inputs().len() != keys.len() || (own_output.is_some() && bundle.outputs().len() != 1)
    {
        return Err("Invalid Vault payment shape".into());
    }
    let mut own_output = own_output.into_iter();

    let inputs = bundle
        .inputs()
        .iter()
        .zip(keys)
        .map(|(input, (key, derivation))| {
            Input::parse(
                *input.prevout_txid().as_ref(),
                *input.prevout_index(),
                *input.sequence(),
                None,
                None,
                None,
                input.value().into_u64(),
                Script::from(input.script_pubkey()).0 .0,
                None,
                BTreeMap::new(),
                SIGHASH_ALL,
                BTreeMap::from([(key, derivation)]),
                BTreeMap::new(),
                BTreeMap::new(),
                BTreeMap::new(),
                BTreeMap::new(),
                BTreeMap::new(),
            )
            .map_err(invalid)
        })
        .collect::<Result<Vec<_>, _>>()?;
    let outputs = bundle
        .outputs()
        .iter()
        .map(|output| {
            Output::parse(
                output.value().into_u64(),
                Script::from(output.script_pubkey()).0 .0,
                None,
                own_output.next().into_iter().collect(),
                output.user_address().clone(),
                BTreeMap::new(),
            )
            .map_err(invalid)
        })
        .collect::<Result<Vec<_>, _>>()?;
    Pczt::from_parts(
        PcztParts {
            params: bonsai_network(),
            version: TxVersion::V7,
            consensus_branch_id: BranchId::Nu8,
            lock_time: 0,
            expiry_height: pczt.expiry_height(),
            fee: pczt.fee().map_err(|_| "Invalid Vault fee")?,
            zip233_amount: Zatoshis::ZERO,
            transparent: Some(Bundle::parse(inputs, outputs).map_err(invalid)?),
            sapling: None,
            orchard: None,
            ironwood: None,
            pq_transparent: Some(pq),
        },
        height,
    )
    .map_err(|e| format!("Invalid proposal: {e:?}"))
}
