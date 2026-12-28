//! Ironwood payments and verified returns funded by post-quantum coins.

use orchard::{
    Address, Note,
    keys::{FullViewingKey, PreparedIncomingViewingKey, Scope},
    note::{ExtractedNoteCommitment, Nullifier},
    note_encryption::{CompactAction, IronwoodDomain},
};
use pczt::v3::{IronwoodOutput, Pczt};
use zcash_address::unified::{self, Encoding as _, Receiver, Revision, Uitem};
use zcash_note_encryption::{
    ENC_CIPHERTEXT_SIZE, EphemeralKeyBytes, ShieldedOutput, try_note_decryption,
};
use zcash_protocol::{
    consensus::{NetworkType, Parameters},
    memo::MemoBytes,
};

use super::{CoinOutput, PqAccount, PqError, PqOutputKind, map_parse};

/// The actions of an Ironwood bundle. Upstream pads to two.
pub(crate) const ACTIONS: usize = 2;

/// One output as the chain will show it, borrowed from the request.
#[cfg_attr(test, derive(Debug, PartialEq, Eq))]
pub(super) struct SealedNote<'a> {
    pub(super) nullifier: &'a [u8; 32],
    pub(super) cmx: &'a [u8; 32],
    pub(super) ephemeral_key: &'a [u8; 32],
    pub(super) enc_ciphertext: &'a [u8; ENC_CIPHERTEXT_SIZE],
}

impl ShieldedOutput<IronwoodDomain, ENC_CIPHERTEXT_SIZE> for SealedNote<'_> {
    fn ephemeral_key(&self) -> EphemeralKeyBytes {
        EphemeralKeyBytes(*self.ephemeral_key)
    }

    fn cmstar_bytes(&self) -> [u8; 32] {
        *self.cmx
    }

    fn enc_ciphertext(&self) -> &[u8; ENC_CIPHERTEXT_SIZE] {
        self.enc_ciphertext
    }
}

impl SealedNote<'_> {
    /// Opens the note if one of the keys can. Accepts only a version 3 note plaintext
    /// that matches the commitment and the ephemeral key.
    fn open(&self, keys: &[PreparedIncomingViewingKey]) -> Option<(Note, Address, [u8; 512])> {
        let action = CompactAction::from_parts(
            Nullifier::from_bytes(self.nullifier).into_option()?,
            ExtractedNoteCommitment::from_bytes(self.cmx).into_option()?,
            EphemeralKeyBytes(*self.ephemeral_key),
            *self.enc_ciphertext.first_chunk()?,
        );
        let domain = IronwoodDomain::for_compact_action(&action);
        keys.iter()
            .find_map(|key| try_note_decryption(&domain, key, self))
    }
}

/// Check each ciphertext against its own action, retaining the order of funded outputs.
pub(super) fn check(
    account: &PqAccount,
    pczt: &Pczt,
    notes: &[SealedNote<'_>; ACTIONS],
) -> Result<Vec<CoinOutput>, PqError> {
    if pczt.spends_ironwood_notes().map_err(map_parse)? {
        return Err(PqError::InputCount);
    }
    let key =
        FullViewingKey::from_bytes(&account.orchard_viewing_key).ok_or(PqError::WrongAccount)?;
    let keys = [Scope::External, Scope::Internal].map(|scope| key.to_ivk(scope).prepare());
    // The same verify_cv_net and verify_note_commitment checks as ordinary
    // Ironwood, plus ciphertext authentication for every funded output.
    let outputs = pczt.ironwood_outputs().map_err(map_parse)?;
    let bundle = pczt
        .ironwood_bundle()
        .map_err(map_parse)?
        .ok_or(PqError::Unsupported)?;
    if outputs.is_empty() || bundle.actions().len() != notes.len() {
        return Err(PqError::Unsupported);
    }
    let network = account.params().network_type();
    let mut funded = outputs.iter();
    let mut review = Vec::with_capacity(outputs.len());
    for (action, sealed) in bundle.actions().iter().zip(notes) {
        let value = action.output().value().ok_or(PqError::Unsupported)?.inner();
        let opened = sealed.open(&keys);
        if let Some((note, _, memo)) = &opened {
            // Even a zero-value note opened by this account must have no memo.
            if note.value().inner() != value || memo != MemoBytes::empty().as_array() {
                return Err(PqError::Unsupported);
            }
        }
        if value == 0 {
            continue;
        }
        let output = funded.next().ok_or(PqError::Unsupported)?;
        let kind = if key.scope_for_address(&output.recipient).is_some() {
            // A failed scan of our own address cannot become a payment.
            let (_, recipient, _) = opened.ok_or(PqError::Unsupported)?;
            if recipient != output.recipient {
                return Err(PqError::Unsupported);
            }
            PqOutputKind::Shielded
        } else {
            let memo = crate::spend::recover_output_memo(action)
                .map_err(|_| PqError::Unsupported)?
                .ok_or(PqError::Unsupported)?;
            if *memo != *MemoBytes::empty().as_array() {
                return Err(PqError::Unsupported);
            }
            PqOutputKind::ShieldedPayment
        };
        review.push(reviewed(output, network, kind)?);
    }
    if funded.next().is_some() {
        return Err(PqError::Unsupported);
    }
    verify_dummy_spends(pczt, &bundle)?;
    Ok(review)
}

/// Padding has its own identity, independent of the account receiving the notes.
fn verify_dummy_spends(pczt: &Pczt, bundle: &orchard::pczt::Bundle) -> Result<(), PqError> {
    for (index, action) in bundle.actions().iter().enumerate() {
        let spend = action.spend();
        spend
            .verify_nullifier(None)
            .map_err(|_| PqError::Unsupported)?;
        spend.verify_rk(None).map_err(|_| PqError::Unsupported)?;
        let signature = spend
            .spend_auth_sig()
            .as_ref()
            .ok_or(PqError::Unsupported)?;
        let sighash = pczt.ironwood_sighash(index).map_err(map_parse)?;
        spend
            .rk()
            .verify(&sighash, signature)
            .map_err(|_| PqError::Malformed)?;
    }
    Ok(())
}

fn reviewed(
    output: &IronwoodOutput,
    network: NetworkType,
    kind: PqOutputKind,
) -> Result<CoinOutput, PqError> {
    let receiver = Receiver::Orchard(output.recipient.to_raw_address_bytes());
    let address = unified::Address::try_from_items(Revision::R0, vec![Uitem::Data(receiver)])
        .map_err(|_| PqError::Unsupported)?;
    Ok(CoinOutput {
        kind,
        address: address.encode(&network),
        value: output.value.into_u64(),
        claimed_own_key: false,
        unusual_index: false,
    })
}
