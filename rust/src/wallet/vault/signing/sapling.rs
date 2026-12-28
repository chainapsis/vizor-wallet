use pasta_curves::group::ff::PrimeField;
use pczt::roles::{
    prover::Prover,
    updater::Updater,
    verifier::{SaplingError, Verifier},
};
use sapling_crypto::{
    prover::{OutputProver, SpendProver},
    zip32::DiversifiableFullViewingKey,
    ProofGenerationKey,
};
use vizor_vault_core::spend::{InputAuthorization, ReviewPool, SpendReview};
use vizor_vault_protocol::{SaplingProofKeyScope, ScopedSaplingProofKey};
use zcash_keys::keys::UnifiedFullViewingKey;
use zcash_proofs::prover::LocalTxProver;
use zeroize::Zeroizing;

use super::super::AccountExport;
use super::{Error, Pczt, Redactor, Signer};

const MISSING_SAPLING_PARAMS_ERROR: &str =
    "PCZT requires Sapling proofs but no Sapling params were supplied. \
     Download sapling-spend.params and sapling-output.params first.";

fn clear_proof_generation_keys(pczt: Pczt) -> Pczt {
    let cleared = Redactor::new(pczt)
        .redact_sapling_with(|mut bundle| {
            bundle.redact_spends(|mut spend| spend.clear_proof_generation_key());
        })
        .finish();
    #[cfg(test)]
    if !std::thread::panicking() {
        assert!(sapling_spends_lack_proof_keys(&cleared));
    }
    cleared
}

#[cfg(test)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(super) struct KeyedPcztLifecycle {
    pub created: usize,
    pub cleared: usize,
    pub active: usize,
}

#[cfg(test)]
std::thread_local! {
    static KEYED_PCZT_LIFECYCLE: core::cell::Cell<KeyedPcztLifecycle> =
        const { core::cell::Cell::new(KeyedPcztLifecycle { created: 0, cleared: 0, active: 0 }) };
}

#[cfg(test)]
pub(super) fn reset_keyed_pczt_lifecycle() {
    KEYED_PCZT_LIFECYCLE.with(|cell| cell.set(KeyedPcztLifecycle::default()));
}

#[cfg(test)]
pub(super) fn keyed_pczt_lifecycle() -> KeyedPcztLifecycle {
    KEYED_PCZT_LIFECYCLE.with(core::cell::Cell::get)
}

#[cfg(test)]
fn record_keyed_created() {
    KEYED_PCZT_LIFECYCLE.with(|cell| {
        let mut state = cell.get();
        state.created += 1;
        state.active += 1;
        cell.set(state);
    });
}

#[cfg(test)]
fn record_keyed_cleared() {
    KEYED_PCZT_LIFECYCLE.with(|cell| {
        let mut state = cell.get();
        state.cleared += 1;
        state.active = state
            .active
            .checked_sub(1)
            .expect("cleared keyed PCZT without active reservation");
        cell.set(state);
    });
}

#[cfg(test)]
pub(super) fn sapling_spends_lack_proof_keys(pczt: &Pczt) -> bool {
    let redacted = Redactor::new(pczt.clone())
        .redact_sapling_with(|mut bundle| {
            bundle.redact_spends(|mut spend| spend.clear_proof_generation_key());
        })
        .finish();
    redacted.sapling() == pczt.sapling()
}

/// RAII owner for a [`Pczt`] whose Sapling spends may carry attached
/// `proof_generation_key` material. Dropping this guard on any return, error or
/// panic unwind clears `proof_generation_key` on every Sapling spend before
/// releasing the [`Pczt`].
#[must_use]
pub(super) struct KeyedPczt {
    pczt: Option<Pczt>,
    #[cfg(test)]
    tracked: bool,
}

impl KeyedPczt {
    pub(super) fn unkeyed(pczt: Pczt) -> Self {
        Self {
            pczt: Some(pczt),
            #[cfg(test)]
            tracked: false,
        }
    }

    fn new_keyed(pczt: Pczt) -> Self {
        #[cfg(test)]
        record_keyed_created();
        Self {
            pczt: Some(pczt),
            #[cfg(test)]
            tracked: true,
        }
    }

    fn from_existing(pczt: Pczt, #[cfg(test)] tracked: bool) -> Self {
        Self {
            pczt: Some(pczt),
            #[cfg(test)]
            tracked,
        }
    }

    pub(super) fn as_ref(&self) -> &Pczt {
        self.pczt.as_ref().expect("active KeyedPczt")
    }

    pub(super) fn clone_keyed(&self) -> Self {
        let cloned = self.as_ref().clone();
        #[cfg(test)]
        if self.tracked {
            record_keyed_created();
        }
        Self {
            pczt: Some(cloned),
            #[cfg(test)]
            tracked: self.tracked,
        }
    }

    pub(super) fn into_signer(mut self) -> Result<KeyedSigner, pczt::roles::signer::Error> {
        let raw = self.pczt.take().expect("active KeyedPczt");
        #[cfg(test)]
        let tracked = core::mem::replace(&mut self.tracked, false);
        Signer::new(raw).map(|signer| KeyedSigner {
            signer: Some(signer),
            #[cfg(test)]
            tracked,
        })
    }

    fn requires_sapling_proofs(&mut self) -> bool {
        let raw = self.pczt.take().expect("active KeyedPczt");
        let prover = Prover::new(raw);
        let needed = prover.requires_sapling_proofs();
        self.pczt = Some(prover.finish());
        needed
    }

    fn check_keyed_prover_fields(&self) -> Result<(), String> {
        let bundle = self.as_ref().sapling();
        if bundle.anchor().is_none() {
            return Err("Sapling proofs: Parser(MissingAnchor)".into());
        }
        if bundle
            .spends()
            .iter()
            .any(|spend| spend.witness().is_none())
        {
            return Err("Sapling proofs: Prover(MissingWitness)".into());
        }
        if bundle.outputs().iter().any(|output| {
            output.recipient().is_none() || output.value().is_none() || output.rseed().is_none()
        }) {
            return Err("Sapling proofs: incomplete output proving fields".into());
        }
        Ok(())
    }

    fn prove_sapling<S, O>(mut self, spend_prover: &S, output_prover: &O) -> Result<Self, String>
    where
        S: SpendProver,
        O: OutputProver,
    {
        self.check_keyed_prover_fields()?;
        let raw = self.pczt.take().expect("active KeyedPczt");
        #[cfg(test)]
        let tracked = core::mem::replace(&mut self.tracked, false);
        let prover = Prover::new(raw)
            .create_sapling_proofs(spend_prover, output_prover)
            .map_err(|e| format!("Sapling proofs: {e:?}"))?;
        Ok(Self::from_existing(
            prover.finish(),
            #[cfg(test)]
            tracked,
        ))
    }

    pub(super) fn into_cleared(mut self) -> Pczt {
        let raw = self.pczt.take().expect("active KeyedPczt");
        let cleared = clear_proof_generation_keys(raw);
        #[cfg(test)]
        if core::mem::replace(&mut self.tracked, false) {
            record_keyed_cleared();
        }
        cleared
    }
}

impl Drop for KeyedPczt {
    fn drop(&mut self) {
        if let Some(raw) = self.pczt.take() {
            let _ = clear_proof_generation_keys(raw);
            #[cfg(test)]
            if core::mem::replace(&mut self.tracked, false) {
                record_keyed_cleared();
            }
        }
    }
}

/// RAII owner for a [`Signer`] holding attached Sapling proof-generation keys.
/// Dropping this guard finishes the [`Signer`] back into a [`Pczt`] and clears
/// `proof_generation_key` on every Sapling spend.
#[must_use]
pub(super) struct KeyedSigner {
    signer: Option<Signer>,
    #[cfg(test)]
    tracked: bool,
}

impl KeyedSigner {
    pub(super) fn as_mut(&mut self) -> &mut Signer {
        self.signer.as_mut().expect("active KeyedSigner")
    }

    pub(super) fn finish(mut self) -> KeyedPczt {
        let raw = self.signer.take().expect("active KeyedSigner").finish();
        #[cfg(test)]
        let tracked = core::mem::replace(&mut self.tracked, false);
        KeyedPczt::from_existing(
            raw,
            #[cfg(test)]
            tracked,
        )
    }
}

impl Drop for KeyedSigner {
    fn drop(&mut self) {
        if let Some(signer) = self.signer.take() {
            let _ = clear_proof_generation_keys(signer.finish());
            #[cfg(test)]
            if core::mem::replace(&mut self.tracked, false) {
                record_keyed_cleared();
            }
        }
    }
}

fn validate_unkeyed_prover_commitments(pczt: &Pczt) -> Result<(), String> {
    if !Prover::new(pczt.clone()).requires_sapling_proofs() {
        return Ok(());
    }
    Verifier::new(pczt.clone())
        .with_sapling(|parsed| {
            for spend in parsed.spends() {
                spend.verify_cv()?;
            }
            for output in parsed.outputs() {
                output.verify_cv()?;
                output.verify_note_commitment()?;
            }
            Ok::<(), SaplingError<()>>(())
        })
        .map_err(|e| format!("Sapling proofs: {e:?}"))?;
    Ok(())
}

fn account_dfvk(source: &AccountExport) -> Result<DiversifiableFullViewingKey, Error> {
    UnifiedFullViewingKey::decode(&source.network(), source.ufvk())
        .map_err(|_| Error::AccountUnavailable)?
        .sapling()
        .cloned()
        .ok_or(Error::AccountUnavailable)
}

pub(super) fn scoped_spends(
    source: &AccountExport,
    original: &Pczt,
    review: &SpendReview,
) -> Result<Vec<(usize, SaplingProofKeyScope)>, Error> {
    let spends = original.sapling().spends();
    let outputs = original.sapling().outputs();
    if spends.is_empty() && outputs.is_empty() {
        return Ok(Vec::new());
    }
    // Every caller first obtains a validated SDK review. Its action, signature
    // and byte budgets are authoritative; historical producer measurements
    // must not become a second, narrower admission policy here.
    if spends.is_empty() {
        return Err(Error::OriginalMismatch);
    }
    // Wallet's send proposals spend real Sapling notes. Where the Sapling
    // builder would pad with random-address dummy outputs, Wallet's change
    // strategy (`OwnedSaplingPadding`) adds zero-value change to the
    // account's internal address instead, so every output here is the
    // account's own or a payment. Ownership itself is enforced by the SDK
    // review above, which refuses an unowned output, padding included. The
    // retained original never contains a Sapling proof key.
    let dfvk = account_dfvk(source)?;
    let internal = dfvk.to_internal_fvk();
    let mut scopes = Vec::with_capacity(spends.len());
    Verifier::new(original.clone())
        .with_sapling(|bundle| {
            for (index, spend) in bundle.spends().iter().enumerate() {
                let reviewed = review.inputs.iter().find(|input| {
                    input.pool == ReviewPool::Sapling
                        && input.action_index == index as u32
                        && input.authorization == InputAuthorization::Required
                });
                let Some(reviewed) = reviewed else {
                    return Err(SaplingError::Custom(()));
                };
                let raw = &spends[index];
                if spend.spend_auth_sig().is_some()
                    || spend.proof_generation_key().is_some()
                    || raw.rk() != &reviewed.randomized_key
                    || raw.nullifier() != &reviewed.nullifier
                {
                    return Err(SaplingError::Custom(()));
                }
                let external = spend.verify_nullifier(Some(dfvk.fvk())).is_ok()
                    && spend.verify_rk(Some(dfvk.fvk())).is_ok();
                let internal = spend.verify_nullifier(Some(&internal)).is_ok()
                    && spend.verify_rk(Some(&internal)).is_ok();
                let scope = match (external, internal) {
                    (true, false) => SaplingProofKeyScope::External,
                    (false, true) => SaplingProofKeyScope::Internal,
                    _ => return Err(SaplingError::Custom(())),
                };
                scopes.push((index, scope));
            }
            Ok(())
        })
        .map_err(|_| Error::OriginalMismatch)?;
    Ok(scopes)
}

pub(super) fn attach(
    source: &AccountExport,
    original: Pczt,
    spends: &[(usize, SaplingProofKeyScope)],
    keys: &[ScopedSaplingProofKey],
) -> Result<KeyedPczt, Error> {
    let dfvk = account_dfvk(source)?;
    let mut checked = Vec::with_capacity(keys.len());
    for key in keys {
        let fvk = match key.scope() {
            SaplingProofKeyScope::External => dfvk.fvk().clone(),
            SaplingProofKeyScope::Internal => dfvk.to_internal_fvk(),
        };
        let bytes = key.key_bytes();
        if bytes[..32] != fvk.vk.ak.to_bytes() {
            return Err(Error::ResponseBinding);
        }
        let nsk_bytes = Zeroizing::new(bytes[32..].try_into().map_err(|_| Error::ResponseBinding)?);
        let key_material = ProofKeySlot::new(ProofGenerationKey {
            ak: fvk.vk.ak.clone(),
            nsk: Option::from(<_ as PrimeField>::from_repr(*nsk_bytes))
                .ok_or(Error::ResponseBinding)?,
        });
        if key_material.as_ref().to_viewing_key().nk != fvk.vk.nk {
            return Err(Error::ResponseBinding);
        }
        checked.push((key.scope(), key_material));
    }
    if spends
        .iter()
        .any(|(_, scope)| !checked.iter().any(|(entry, _)| entry == scope))
    {
        return Err(Error::ResponseBinding);
    }
    // Reject out-of-range spend indices up front so `update_sapling_with`
    // cannot fail partway through after attaching keys to earlier spends.
    let spend_count = original.sapling().spends().len();
    if spends.iter().any(|&(index, _)| index >= spend_count) {
        return Err(Error::Finalization);
    }
    Updater::new(original)
        .update_sapling_with(|mut bundle| {
            for &(index, scope) in spends {
                let (_, key) = checked
                    .iter()
                    .find(|(entry, _)| *entry == scope)
                    .expect("scopes checked before attachment");
                bundle.update_spend_with(index, |mut spend| {
                    spend.set_proof_generation_key(key.as_ref().clone())
                })?;
            }
            Ok(())
        })
        .map(|updater| KeyedPczt::new_keyed(updater.finish()))
        .map_err(|_| Error::Finalization)
}

pub(super) fn prove(
    source: &AccountExport,
    original: Pczt,
    spends: &[(usize, SaplingProofKeyScope)],
    keys: &[ScopedSaplingProofKey],
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<Vec<u8>, String> {
    validate_unkeyed_prover_commitments(&original)?;
    let pczt = crate::wallet::sync::add_non_sapling_proofs_to_pczt(original)?;
    let keyed = attach(source, pczt, spends, keys).map_err(|e| e.to_string())?;
    prove_keyed(keyed, spend_params_path, output_params_path)
}

fn prove_keyed(
    mut keyed: KeyedPczt,
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<Vec<u8>, String> {
    if !keyed.requires_sapling_proofs() {
        return keyed
            .into_cleared()
            .serialize()
            .map_err(|_| "Invalid proved transaction".to_string());
    }
    let (Some(sp), Some(op)) = (spend_params_path, output_params_path) else {
        return Err(MISSING_SAPLING_PARAMS_ERROR.into());
    };
    if sp.is_empty() || op.is_empty() {
        return Err(MISSING_SAPLING_PARAMS_ERROR.into());
    }
    let local_prover = LocalTxProver::new(std::path::Path::new(sp), std::path::Path::new(op));
    prove_keyed_with(keyed, &local_prover, &local_prover, Pczt::serialize)
}

fn prove_keyed_with<S, O, E>(
    mut keyed: KeyedPczt,
    spend_prover: &S,
    output_prover: &O,
    serialize: impl FnOnce(Pczt) -> Result<Vec<u8>, E>,
) -> Result<Vec<u8>, String>
where
    S: SpendProver,
    O: OutputProver,
{
    let proved = if keyed.requires_sapling_proofs() {
        keyed.prove_sapling(spend_prover, output_prover)?
    } else {
        keyed
    };
    let cleared = proved.into_cleared();
    serialize(cleared).map_err(|_| "Invalid proved transaction".to_string())
}

// Same inline-erasure contract as the pinned SDK's SaplingKeySlot. Dependency
// owned circuit/PCZT copies are transient native values in verification/proving;
// those dependency types do not provide the same inline-erasure guarantee.
struct ProofKeySlot(core::mem::MaybeUninit<ProofGenerationKey>);
const _: () = assert!(!core::mem::needs_drop::<ProofGenerationKey>());
impl ProofKeySlot {
    fn new(key: ProofGenerationKey) -> Self {
        Self(core::mem::MaybeUninit::new(key))
    }
    fn as_ref(&self) -> &ProofGenerationKey {
        // SAFETY: initialized once, borrowed in place, never moved out. Drop
        // erases only after all borrows end; the guard excludes nested Drop.
        unsafe { self.0.assume_init_ref() }
    }
}
impl Drop for ProofKeySlot {
    fn drop(&mut self) {
        zeroize::Zeroize::zeroize(&mut self.0);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wallet::vault::{
        sign_host_request,
        signing::{
            payment_signer_view,
            round_application::{prepare_original_round, OriginalMemberSnapshot},
        },
        synthetic_account_qr,
    };
    use incrementalmerkletree::{Hashable, MerklePath};
    use orchard::keys::Scope;
    use pasta_curves::group::ff::Field;
    use pczt::roles::{creator::Creator, io_finalizer::IoFinalizer};
    use sapling_crypto::{value::NoteValue, Node, Note, Rseed};
    use vizor_vault_protocol::{
        logical_manifest::LogicalOperationId,
        signing_round::{SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse},
        NetworkId, RequestId, SigningRequest,
    };
    use zcash_client_backend::fees::StandardFeeRule;
    use zcash_keys::keys::UnifiedFullViewingKey;
    use zcash_primitives::transaction::builder::{BuildConfig, Builder, BundlePadding};
    use zcash_protocol::{
        consensus::{Network, NetworkUpgrade, Parameters},
        memo::MemoBytes,
        value::Zatoshis,
    };

    struct ZeroizingMockProver;

    impl SpendProver for ZeroizingMockProver {
        type Proof = [u8; 192];

        fn prepare_circuit(
            proof_generation_key: ProofGenerationKey,
            diversifier: sapling_crypto::Diversifier,
            _rseed: sapling_crypto::Rseed,
            value: sapling_crypto::value::NoteValue,
            alpha: jubjub::Fr,
            rcv: sapling_crypto::value::ValueCommitTrapdoor,
            anchor: bls12_381::Scalar,
            _merkle_path: sapling_crypto::MerklePath,
        ) -> Option<sapling_crypto::circuit::Spend> {
            let slot = ProofKeySlot::new(proof_generation_key);
            let payment_address = slot
                .as_ref()
                .to_viewing_key()
                .to_payment_address(diversifier);
            drop(slot);
            Some(sapling_crypto::circuit::Spend {
                value_commitment_opening: Some(sapling_crypto::circuit::ValueCommitmentOpening {
                    value,
                    randomness: rcv.inner(),
                }),
                proof_generation_key: None,
                payment_address,
                commitment_randomness: Some(jubjub::Fr::ZERO),
                ar: Some(alpha),
                auth_path: Vec::new(),
                anchor: Some(anchor),
            })
        }

        fn create_proof<R: voting_crypto_deps::rand::Rng>(
            &self,
            _circuit: sapling_crypto::circuit::Spend,
            _rng: &mut R,
        ) -> Self::Proof {
            [0x5a; 192]
        }

        fn encode_proof(proof: Self::Proof) -> sapling_crypto::bundle::GrothProofBytes {
            proof
        }
    }

    impl OutputProver for ZeroizingMockProver {
        type Proof = [u8; 192];

        fn prepare_circuit(
            _esk: &sapling_crypto::keys::EphemeralSecretKey,
            payment_address: sapling_crypto::PaymentAddress,
            rcm: jubjub::Fr,
            value: sapling_crypto::value::NoteValue,
            rcv: sapling_crypto::value::ValueCommitTrapdoor,
        ) -> sapling_crypto::circuit::Output {
            sapling_crypto::circuit::Output {
                value_commitment_opening: Some(sapling_crypto::circuit::ValueCommitmentOpening {
                    value,
                    randomness: rcv.inner(),
                }),
                payment_address: Some(payment_address),
                commitment_randomness: Some(rcm),
                esk: None,
            }
        }

        fn create_proof<R: voting_crypto_deps::rand::Rng>(
            &self,
            _circuit: sapling_crypto::circuit::Output,
            _rng: &mut R,
        ) -> Self::Proof {
            [0xa5; 192]
        }

        fn encode_proof(proof: Self::Proof) -> sapling_crypto::bundle::GrothProofBytes {
            proof
        }
    }

    fn sapling_test_context() -> (
        AccountExport,
        Pczt,
        Vec<(usize, SaplingProofKeyScope)>,
        Vec<ScopedSaplingProofKey>,
    ) {
        let source =
            AccountExport::decode(&synthetic_account_qr(NetworkId::Testnet, false)).unwrap();
        let network = Network::TestNetwork;
        let target = network.activation_height(NetworkUpgrade::Nu8).unwrap();
        let keys = UnifiedFullViewingKey::decode(&network, source.ufvk()).unwrap();
        let sapling = keys.sapling().unwrap();
        let ironwood = keys.orchard().unwrap();
        let note = Note::from_parts(
            sapling.default_address().1,
            NoteValue::from_raw(1_000_000),
            Rseed::AfterZip212([0x55; 32]),
        );
        let path = MerklePath::<Node, 32>::from_parts(
            (0..32).map(|i| Node::empty_root(i.into())).collect(),
            0.into(),
        )
        .unwrap();
        let mut builder = Builder::new(
            network,
            target,
            BuildConfig::Standard {
                sapling_anchor: Some(path.root(Node::from_cmu(&note.cmu())).into()),
                orchard_anchor: None,
                ironwood_anchor: Some(orchard::Anchor::empty_tree()),
                orchard_padding: BundlePadding::DEFAULT,
                ironwood_padding: BundlePadding::DEFAULT,
            },
        );
        builder
            .add_sapling_spend::<StandardFeeRule>(sapling.fvk().clone(), note, path)
            .unwrap();
        for (i, address) in [sapling.default_address().1, sapling.change_address().1]
            .into_iter()
            .enumerate()
        {
            builder
                .add_sapling_output::<StandardFeeRule>(
                    None,
                    address,
                    Zatoshis::from_u64(if i == 0 { 450_000 } else { 0 }).unwrap(),
                    MemoBytes::empty(),
                )
                .unwrap();
            builder
                .add_ironwood_output::<StandardFeeRule>(
                    None,
                    ironwood.address_at(i as u32, Scope::Internal),
                    Zatoshis::from_u64(if i == 0 { 530_000 } else { 0 }).unwrap(),
                    MemoBytes::empty(),
                )
                .unwrap();
        }
        let built = builder
            .build_for_pczt(
                voting_crypto_deps::rand::rngs::OsRng,
                &StandardFeeRule::Zip317,
            )
            .unwrap();
        let pczt = IoFinalizer::new(Creator::build_from_parts(built.pczt_parts).unwrap())
            .finalize_io()
            .unwrap();
        let raw_bytes = pczt.clone().serialize().unwrap();
        let account = source.as_protocol_export().account_commitment;
        let child = SigningRequest::new(
            RequestId::new([0x31; 32]),
            NetworkId::Testnet,
            account,
            payment_signer_view(pczt.clone()).unwrap(),
        )
        .unwrap();
        let request = SigningRoundRequest::new(
            LogicalOperationId::new([0x32; 32]),
            NetworkId::Testnet,
            account,
            vec![SigningRoundRequestChild::new(0, child)],
        )
        .unwrap()
        .encode_sensitive()
        .unwrap();
        let snapshots = [OriginalMemberSnapshot::new(0, &raw_bytes)];
        let prepared = prepare_original_round(&source, &snapshots, &request).unwrap();
        let response = SigningRoundResponse::decode(&sign_host_request(&request)).unwrap();
        let staged = prepared
            .verify_and_stage(&source, &snapshots, &sign_host_request(&request))
            .unwrap();
        let scopes = scoped_spends(&source, &pczt, staged.members()[0].review()).unwrap();
        let proof_keys = response
            .sapling_proof_keys()
            .iter()
            .map(|k| ScopedSaplingProofKey::from_bytes(k.scope(), k.key_bytes()).unwrap())
            .collect();
        (source, pczt, scopes, proof_keys)
    }

    #[test]
    fn attach_rejects_out_of_range_spend_index_before_keying_earlier_spends() {
        let (source, pczt, _, keys) = sapling_test_context();
        reset_keyed_pczt_lifecycle();
        let result = attach(
            &source,
            pczt,
            &[
                (0, SaplingProofKeyScope::External),
                (9, SaplingProofKeyScope::External),
            ],
            &keys,
        );
        assert!(matches!(result, Err(Error::Finalization)));
        assert_eq!(
            keyed_pczt_lifecycle(),
            KeyedPcztLifecycle {
                created: 0,
                cleared: 0,
                active: 0,
            }
        );
    }

    #[test]
    fn prove_keyed_clears_proof_keys_on_success_prover_rejection_and_serialization_error() {
        let (source, pczt, scopes, keys) = sapling_test_context();

        // 1. Successful proving clears proof_generation_key before serializing.
        reset_keyed_pczt_lifecycle();
        let keyed = attach(&source, pczt.clone(), &scopes, &keys).unwrap();
        assert!(!sapling_spends_lack_proof_keys(keyed.as_ref()));
        let proved_bytes = prove_keyed_with(
            keyed,
            &ZeroizingMockProver,
            &ZeroizingMockProver,
            Pczt::serialize,
        )
        .unwrap();
        assert_eq!(
            keyed_pczt_lifecycle(),
            KeyedPcztLifecycle {
                created: 1,
                cleared: 1,
                active: 0,
            }
        );
        let parsed = Pczt::parse(&proved_bytes).unwrap();
        assert!(sapling_spends_lack_proof_keys(&parsed));
        for key in &keys {
            assert!(!proved_bytes
                .windows(32)
                .any(|window| window == &key.key_bytes()[32..]));
        }

        // 2. Prover field failures (missing anchor / missing witness / missing output recipient)
        // reject before Prover::new consumes the keyed Pczt, so Drop clears every spend;
        // missing output rcv is rejected by prove() before attach() even keys the PCZT.
        reset_keyed_pczt_lifecycle();
        let missing_output_rcv = Redactor::new(pczt.clone())
            .redact_sapling_with(|mut b| b.redact_outputs(|mut o| o.clear_rcv()))
            .finish();
        assert!(prove(&source, missing_output_rcv, &scopes, &keys, None, None).is_err());
        assert_eq!(
            keyed_pczt_lifecycle(),
            KeyedPcztLifecycle {
                created: 0,
                cleared: 0,
                active: 0,
            }
        );

        for corrupt in [
            |p: Pczt| {
                Redactor::new(p)
                    .redact_sapling_with(|mut b| b.clear_anchor())
                    .finish()
            },
            |p: Pczt| {
                Redactor::new(p)
                    .redact_sapling_with(|mut b| b.redact_spends(|mut s| s.clear_witness()))
                    .finish()
            },
            |p: Pczt| {
                Redactor::new(p)
                    .redact_sapling_with(|mut b| b.redact_outputs(|mut o| o.clear_recipient()))
                    .finish()
            },
        ] {
            reset_keyed_pczt_lifecycle();
            let keyed = KeyedPczt::new_keyed(corrupt(
                attach(&source, pczt.clone(), &scopes, &keys)
                    .unwrap()
                    .into_cleared(),
            ));
            assert!(prove_keyed_with(
                keyed,
                &ZeroizingMockProver,
                &ZeroizingMockProver,
                Pczt::serialize,
            )
            .is_err());
            assert_eq!(
                keyed_pczt_lifecycle(),
                KeyedPcztLifecycle {
                    created: 2,
                    cleared: 2,
                    active: 0,
                }
            );
        }

        // 3. Serialization error after proving happens on an already-cleared PCZT.
        reset_keyed_pczt_lifecycle();
        let keyed = attach(&source, pczt, &scopes, &keys).unwrap();
        let err = prove_keyed_with(
            keyed,
            &ZeroizingMockProver,
            &ZeroizingMockProver,
            |_cleared| Err::<Vec<u8>, _>("injected serialize failure"),
        )
        .unwrap_err();
        assert_eq!(err, "Invalid proved transaction");
        assert_eq!(
            keyed_pczt_lifecycle(),
            KeyedPcztLifecycle {
                created: 1,
                cleared: 1,
                active: 0,
            }
        );
    }
}
