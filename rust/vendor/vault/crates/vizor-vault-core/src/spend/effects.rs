//! Derive both ZIP-244 digests from one set of parsed transaction effects.
//! For v6 without Sapling, collect effects inside the same full Verifier
//! callbacks that authenticate the actions. Every pool, including an empty
//! one, still goes through the upstream pre-authorization parser and extractor.

use super::{Pczt, ReviewPool, SpendError, V6_TX_VERSION, Verifier};
use orchard::primitives::redpallas::{SpendAuth, VerificationKey};
use zcash_primitives::transaction::{
    TransactionData,
    sighash::{SignableInput, signature_hash},
    txid::{TxIdDigester, to_txid},
};
use zcash_protocol::{
    consensus::{BranchId, OrchardProtocolRevision},
    value::ZatBalance,
};
use zeroize::Zeroizing;

type Effects = TransactionData<pczt::EffectsOnly>;
type Digests = ([u8; 32], [u8; 32]);

fn digest(effects: Effects) -> Result<Digests, SpendError> {
    let parts = effects.digest(TxIdDigester);
    let sighash = signature_hash(&effects, &SignableInput::Shielded, &parts)
        .map_err(|_| SpendError::Parse("invalid shielded sighash".to_owned()))?;
    let txid = to_txid(effects.version(), effects.consensus_branch_id(), &parts);
    Ok((*txid.as_ref(), *sighash.as_ref()))
}

fn invalid(e: impl std::fmt::Debug) -> SpendError {
    SpendError::Parse(format!("signer: {e:?}"))
}

struct Pending {
    branch: BranchId,
    lock_time: u32,
    expiry: u32,
    transparent: Option<transparent::bundle::Bundle<transparent::bundle::EffectsOnly>>,
    orchard: Option<Option<orchard::Bundle<orchard::bundle::EffectsOnly, ZatBalance>>>,
}

struct Dummy {
    index: usize,
    rk: VerificationKey<SpendAuth>,
    signature: Zeroizing<[u8; 64]>,
}

impl Dummy {
    fn verify(&self, sighash: &[u8; 32]) -> Result<(), SpendError> {
        self.rk
            .verify(sighash, &(*self.signature).into())
            .map_err(|_| {
                SpendError::InvalidCommitment(format!(
                    "action {}: invalid dummy signature",
                    self.index
                ))
            })
    }
}

pub(super) struct SpendDigests {
    ready: Option<Digests>,
    pending: Option<Pending>,
    // Orchard precedes Ironwood. Its dummy signatures require the complete
    // transaction, so bind them as soon as Ironwood effects become available.
    first_dummy: Option<Dummy>,
    dummies: Vec<Dummy>,
}

impl SpendDigests {
    // validate_global has already checked the tx version/group pair, network,
    // exact branch, expiry, lock time policy and modifiability.
    pub(super) fn start(pczt: Pczt) -> Result<(Pczt, Self), SpendError> {
        let mut digests = Self {
            ready: None,
            pending: None,
            first_dummy: None,
            dummies: Vec::new(),
        };
        if *pczt.global().tx_version() != V6_TX_VERSION
            || !pczt.sapling().spends().is_empty()
            || !pczt.sapling().outputs().is_empty()
        {
            digests.ready = Some(digest(pczt.clone().into_effects().map_err(invalid)?)?);
            return Ok((pczt, digests));
        }
        let branch = BranchId::try_from(*pczt.global().consensus_branch_id()).map_err(invalid)?;
        if branch
            .orchard_protocol_revision()
            .is_none_or(|r| r < OrchardProtocolRevision::V3)
        {
            return Err(SpendError::UnsupportedConsensusBranch);
        }
        let lock_time =
            pczt::common::determine_lock_time(pczt.global(), pczt.transparent().inputs())
                .ok_or_else(|| invalid("incompatible lock times"))?;
        let expiry = *pczt.global().expiry_height();
        let mut transparent = None;
        let pczt = Verifier::new(pczt)
            .with_transparent::<(), _>(|bundle| {
                transparent = Some(bundle.extract_effects());
                Ok(())
            })
            .map_err(invalid)?
            .with_sapling::<(), _>(|bundle| {
                if !matches!(bundle.extract_effects::<ZatBalance>(), Ok(None)) {
                    return Err(pczt::roles::verifier::SaplingError::Custom(()));
                }
                Ok(())
            })
            .map_err(invalid)?
            .finish();
        digests.pending = Some(Pending {
            branch,
            lock_time,
            expiry,
            transparent: transparent
                .ok_or(SpendError::ReviewBinding)?
                .map_err(invalid)?,
            orchard: None,
        });
        Ok((pczt, digests))
    }

    pub(super) fn sighash(&self) -> Option<[u8; 32]> {
        self.ready.map(|(_, hash)| hash)
    }

    pub(super) fn collect(
        &mut self,
        pool: ReviewPool,
        bundle: &orchard::pczt::Bundle,
    ) -> Result<(), SpendError> {
        let Some(pending) = self.pending.as_mut() else {
            return Ok(());
        };
        let effects = bundle.extract_effects::<ZatBalance>().map_err(invalid)?;
        match pool {
            ReviewPool::Orchard if pending.orchard.is_none() => pending.orchard = Some(effects),
            ReviewPool::Ironwood => {
                let pending = self.pending.take().ok_or(SpendError::ReviewBinding)?;
                let tx = Effects::from_parts_v6(
                    pending.branch,
                    pending.lock_time,
                    pending.expiry.into(),
                    pending.transparent,
                    None,
                    pending.orchard.ok_or(SpendError::ReviewBinding)?,
                    effects,
                );
                let hashes = digest(tx)?;
                for dummy in self
                    .first_dummy
                    .take()
                    .into_iter()
                    .chain(self.dummies.drain(..))
                {
                    dummy.verify(&hashes.1)?;
                }
                self.ready = Some(hashes);
            }
            _ => return Err(SpendError::ReviewBinding),
        }
        Ok(())
    }

    pub(super) fn verify_dummy(
        &mut self,
        index: usize,
        spend: &orchard::pczt::Spend,
    ) -> Result<(), SpendError> {
        let dummy = Dummy {
            index,
            rk: spend.rk().clone(),
            signature: Zeroizing::new(
                spend
                    .spend_auth_sig()
                    .as_ref()
                    .ok_or(SpendError::ReviewBinding)?
                    .into(),
            ),
        };
        if let Some((_, hash)) = &self.ready {
            dummy.verify(hash)
        } else if self.first_dummy.is_none() {
            self.first_dummy = Some(dummy);
            Ok(())
        } else {
            self.dummies.push(dummy);
            Ok(())
        }
    }

    pub(super) fn finish(self) -> Result<Digests, SpendError> {
        if self.pending.is_some() || self.first_dummy.is_some() || !self.dummies.is_empty() {
            return Err(SpendError::ReviewBinding);
        }
        self.ready.ok_or(SpendError::ReviewBinding)
    }
}
