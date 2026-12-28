//! Ordinary transparent coins of the account, moved to its own post-quantum key or
//! paid to another wallet's post-quantum address.
//!
//! Every input and every transparent output is proven ours from the account's public
//! key. A post-quantum output that claims to be ours must name the account's
//! receiving key, and signing proves the claim. One without a claim is an external
//! payment: review shows its full address and amount and counts it as leaving. Every
//! input signs SIGHASH_ALL, so a signature made here pays only the outputs reviewed.
//!
//! The coins come without the transactions that created them. A v7 signature commits
//! to the value and script of every ordinary coin spent and to the fee, so a request
//! that misstates one gets signatures that the network refuses.

use crate::inline_key_slot::InlineKeySlot;

use pczt::v3::Pczt;
use secp256k1::{Message, ecdsa};
use transparent::{address::Script, bundle::EffectsOnly, keys::AccountPrivKey};
use vizor_vault_protocol::{ActionSignature, PoolId};
use zakura_pq_keys::PqKeyIndex;
use zcash_primitives::transaction::{
    Authorization, Authorized, TransactionData,
    sighash::{SignableInput, V7SignatureHashes},
    v7::V7Fields,
};
use zcash_protocol::{consensus::BranchId, value::ZatBalance};

use super::{
    Claim, CoinOutput, PqAccount, PqError, PqOutputKind, Signing, Spent, outputs,
    transparent_key::{self, Key},
};

/// The only key of this account that a move-in may claim to pay. A restored wallet
/// always watches it, and might not look as far as any later one. Outputs without a
/// claim pay other wallets.
const RECEIVING_KEY: PqKeyIndex = PqKeyIndex::ZERO;

/// One ordinary coin, proven ours, and what signs it.
pub(super) struct Input {
    pub(super) key: Key,
    digest: [u8; 32],
}

impl Input {
    pub(super) fn digest(&self) -> [u8; 32] {
        self.digest
    }
}

pub(super) fn checked_inputs(account: &PqAccount, pczt: &Pczt) -> Result<Spent, PqError> {
    let keys = keys(account, pczt)?;
    let input_value = pczt
        .transparent()
        .inputs()
        .iter()
        .try_fold(0u64, |sum, input| sum.checked_add(input.value().into_u64()))
        .ok_or(PqError::Amounts)?;
    // Refuses a claim to any later key.
    let (mut outputs, claims) = outputs(pczt, account, RECEIVING_KEY)?;
    keep(pczt, &keys, &mut outputs, &claims)?;
    let inputs = keys
        .into_iter()
        .zip(digests(pczt)?)
        .map(|(key, digest)| Input { key, digest })
        .collect();
    Ok(Spent {
        input_value,
        outputs,
        claims,
        signing: Signing::MoveIn(inputs),
    })
}

/// Proves every input ours.
pub(super) fn keys(account: &PqAccount, pczt: &Pczt) -> Result<Vec<Key>, PqError> {
    let mut keys = Vec::new();
    for input in pczt.transparent().inputs() {
        if input.prevout_txid().is_null() {
            return Err(PqError::Outpoint);
        }
        if input.value().into_u64() == 0 {
            return Err(PqError::Amounts);
        }
        let script = Script::from(input.script_pubkey());
        keys.push(transparent_key::prove(
            account,
            input.bip32_derivation(),
            &script,
        )?);
    }
    Ok(keys)
}

/// Requires every transparent output to return to the address of an input, all of
/// which are proven ours. The transparent outputs come first in both lists. A
/// post-quantum output may pay another wallet; review shows it as a recipient. Every
/// post-quantum output shown as ours must be one of the claims that signing proves:
/// `outputs` makes one claim for each that names this seed's key.
fn keep(
    pczt: &Pczt,
    input_keys: &[Key],
    outputs: &mut [CoinOutput],
    claims: &[Claim],
) -> Result<(), PqError> {
    for (reviewed, output) in outputs.iter_mut().zip(pczt.transparent().outputs()) {
        let script = Script::from(output.script_pubkey());
        let (_, key) = pczt
            .transparent()
            .inputs()
            .iter()
            .zip(input_keys)
            .find(|(input, _)| Script::from(input.script_pubkey()) == script)
            .ok_or(PqError::Unsupported)?;
        reviewed.kind = PqOutputKind::TransparentChange;
        // The matching input proves the return path even when the output omits it.
        reviewed.unusual_index |= key.unusual_index();
    }
    let shown_as_ours = outputs
        .iter()
        .filter(|output| output.claimed_own_key)
        .count();
    if claims.len() != shown_as_ours {
        return Err(PqError::KeyOrigin);
    }
    Ok(())
}

/// The transaction without proofs or signatures. It has no shielded bundle, so the
/// shielded types only fill their places.
pub(super) struct Effects;

impl Authorization for Effects {
    type TransparentAuth = EffectsOnly;
    type SaplingAuth = <Authorized as Authorization>::SaplingAuth;
    type OrchardAuth = <Authorized as Authorization>::OrchardAuth;
}

/// What each input signs. Upstream keeps its own assembly of the same parts private;
/// tests hold the two equal.
fn digests(pczt: &Pczt) -> Result<Vec<[u8; 32]>, PqError> {
    let effects = transparent_effects(pczt)?;
    let hashes = V7SignatureHashes::new(&effects, &[]).map_err(|_| PqError::Unsupported)?;
    pczt.transparent()
        .inputs()
        .iter()
        .enumerate()
        .map(|(index, input)| {
            input
                .with_signable_input(index, |signable| {
                    hashes.signature_hash(&SignableInput::Transparent(signable))
                })
                .map(|digest| *digest.as_ref())
                .map_err(|_| PqError::Unsupported)
        })
        .collect()
}

pub(super) fn tex_input(key: Key, child: &Pczt) -> Result<Input, PqError> {
    let [digest] = digests(child)?
        .try_into()
        .map_err(|_| PqError::InputCount)?;
    Ok(Input { key, digest })
}

/// Both linked legs and move-ins have only transparent value and the fee.
pub(super) fn transparent_effects(pczt: &Pczt) -> Result<TransactionData<Effects>, PqError> {
    // Nothing is shielded, so the fee is all that the coins hold beyond the outputs.
    let fee = ZatBalance::from(pczt.fee().map_err(|_| PqError::Amounts)?);
    // Preflight refuses a lock time and a ZIP 233 amount, so both are zero here.
    let mut fields = V7Fields::default();
    fields.value_deltas.transparent = fee;
    fields.value_deltas.fee = -fee;
    let effects = TransactionData::<Effects>::from_parts_v7_with_pq(
        BranchId::Nu8,
        0, // lock time
        pczt.expiry_height(),
        pczt.transparent()
            .extract_effects()
            .map_err(|_| PqError::Unsupported)?,
        None,
        None,
        None,
        fields,
        pczt.pq_transparent().extract_effects(),
    )
    .map_err(|_| PqError::Unsupported)?;
    effects
        .check_v7_transaction_rules()
        .map_err(|_| PqError::Unsupported)?;
    Ok(effects)
}

// zakura-transparent 7.0.1-rc.3 AccountPrivKey wraps bip32 0.6.0
// ExtendedPrivateKey<secp256k1 0.33.1 SecretKey>, the same inline layout that
// vizor-vault-store's InlineKeySlot audits. No allocation, reference or nested
// destructor. Re-audit both slots together.
/// Holds the account's private key in place and erases its storage on every exit.
/// Only the borrow that `derive` returns reaches the key, so no unsafe read is needed.
pub(super) struct AccountKeySlot(InlineKeySlot<AccountPrivKey>);

impl AccountKeySlot {
    pub(super) fn new() -> Self {
        Self(InlineKeySlot::empty())
    }

    pub(super) fn derive(
        &mut self,
        seed: &[u8],
        selected: &PqAccount,
    ) -> Result<&AccountPrivKey, PqError> {
        let key = AccountPrivKey::from_seed(
            &selected.params(),
            seed,
            crate::zip32_account(selected.account_index),
        )
        .map_err(|_| PqError::Signing)?;
        #[cfg(test)]
        tests::HELD.set(tests::HELD.get() + 1);
        Ok(self.0.write(key))
    }
}

/// Signs every input. The caller has proven every claim.
pub(super) fn sign(
    seed: &[u8],
    selected: &PqAccount,
    inputs: &[Input],
) -> Result<Vec<ActionSignature>, PqError> {
    let mut slot = AccountKeySlot::new();
    let account = slot.derive(seed, selected)?;
    // Growing the vector would leave copies of its signatures behind.
    let mut signatures = Vec::with_capacity(inputs.len());
    for (action_index, Input { key, digest }) in (0..).zip(inputs) {
        let message = Message::from_digest(*digest);
        let mut secret = account
            .derive_secret_key(key.scope, key.child)
            .map_err(|_| PqError::Signing)?;
        let signature =
            (secret.public_key() == key.public_key).then(|| ecdsa::sign(message, &secret));
        // SecretKey is Copy without Drop, so erase this copy explicitly.
        secret.non_secure_erase();
        let signature = signature.ok_or(PqError::NotOwned)?;
        ecdsa::verify(&signature, message, &key.public_key).map_err(|_| PqError::Signing)?;
        signatures.push(ActionSignature {
            pool: PoolId::Transparent,
            action_index,
            signature: signature.serialize_compact().into(),
        });
    }
    Ok(signatures)
}

#[cfg(test)]
mod tests {
    use std::cell::Cell;

    use vizor_vault_protocol::{AccountCommitment, NetworkId};
    use vizor_vault_test_host::pq_wallet::PqWallet;

    use super::*;
    use crate::bonsai::Signing;

    thread_local! {
        pub(super) static HELD: Cell<usize> = const { Cell::new(0) };
    }

    const COMMITMENT: AccountCommitment = AccountCommitment::new([7; 32]);

    fn account(wallet: &PqWallet) -> PqAccount {
        PqAccount {
            account_index: vizor_vault_protocol::VaultAccountIndex::SELECTED,
            network: NetworkId::Testnet,
            commitment: COMMITMENT,
            seed_fingerprint: wallet.origin(0).unwrap().seed_fingerprint,
            transparent_account: wallet.account_public_key().unwrap(),
            orchard_viewing_key: wallet.orchard_viewing_key().unwrap(),
        }
    }

    /// A move-in of two coins at different paths, its request and its checked inputs.
    fn move_in() -> (PqWallet, Vec<u8>, Vec<Input>) {
        let wallet = PqWallet::public("").unwrap();
        let mut payment = wallet.move_in(0).unwrap();
        payment.coins = vec![wallet.coin(0, 0).unwrap(), wallet.coin(1, 7).unwrap()];
        let pczt = wallet.build(&payment).unwrap().pczt;
        let request = pczt.to_vec();
        let params = account(&wallet).params();
        let target = crate::bonsai::nu8_target(params).unwrap();
        let parsed = Pczt::parse(&request, &params, target).unwrap();
        let Signing::MoveIn(inputs) = checked_inputs(&account(&wallet), &parsed).unwrap().signing
        else {
            panic!("not a move-in");
        };
        (wallet, request, inputs)
    }

    /// The account keys this thread's signing held and erased while `run` ran.
    fn slots<R>(run: impl FnOnce() -> R) -> (R, usize, usize) {
        HELD.set(0);
        let (result, erased) =
            crate::inline_key_slot::tests::count_erasures::<AccountPrivKey, _>(run);
        (result, HELD.get(), erased)
    }

    #[test]
    fn account_binding_erases_the_slot_even_when_the_viewing_key_disagrees() {
        let wallet = PqWallet::public("").unwrap();
        let mut selected = account(&wallet);
        let export =
            |selected: &PqAccount| slots(|| crate::bonsai::account_keys(wallet.seed(), selected));
        let (keys, held, erased) = export(&selected);
        assert!(keys.unwrap().binding_signature().is_some());
        assert_eq!((held, erased), (1, 1));
        selected.transparent_account[0] ^= 1;
        let (keys, held, erased) = export(&selected);
        assert_eq!(keys.unwrap_err(), PqError::WrongAccount);
        assert_eq!((held, erased), (1, 1));
    }

    #[test]
    fn the_account_key_is_held_and_erased_when_signing_succeeds() {
        let (wallet, _, inputs) = move_in();
        let (signed, held, erased) = slots(|| sign(wallet.seed(), &account(&wallet), &inputs));
        assert_eq!(signed.unwrap().len(), 2);
        assert_eq!((held, erased), (1, 1));
    }

    #[test]
    fn every_output_shown_as_ours_is_a_claim_that_signing_proves() {
        let (wallet, request, _) = move_in();
        let params = account(&wallet).params();
        let target = crate::bonsai::nu8_target(params).unwrap();
        let pczt = Pczt::parse(&request, &params, target).unwrap();
        let (mut outputs, claims) =
            crate::bonsai::outputs(&pczt, &account(&wallet), RECEIVING_KEY).unwrap();
        let input_keys = keys(&account(&wallet), &pczt).unwrap();
        assert!(!claims.is_empty());
        keep(&pczt, &input_keys, &mut outputs, &claims).unwrap();
        // An output shown as ours without a claim to prove would never be checked.
        assert_eq!(
            keep(&pczt, &input_keys, &mut outputs, &[]),
            Err(PqError::KeyOrigin)
        );
        // A claim the review does not show as ours is refused as well.
        for output in &mut outputs {
            output.claimed_own_key = false;
        }
        assert_eq!(
            keep(&pczt, &input_keys, &mut outputs, &claims),
            Err(PqError::KeyOrigin)
        );
        keep(&pczt, &input_keys, &mut outputs, &[]).unwrap();
    }

    #[test]
    fn the_account_key_is_erased_when_signing_stops_midway() {
        let (wallet, _, mut inputs) = move_in();
        // The second coin's path with the first coin's key: the first input signs,
        // then the second is not ours.
        let first = inputs[0].key.public_key;
        inputs[1].key.public_key = first;
        let (signed, held, erased) = slots(|| sign(wallet.seed(), &account(&wallet), &inputs));
        assert_eq!(signed.unwrap_err(), PqError::NotOwned);
        assert_eq!((held, erased), (1, 1));
    }
}
