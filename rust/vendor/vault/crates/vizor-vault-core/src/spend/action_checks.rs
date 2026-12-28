//! Independent read-only checks on the fully parsed, shape-bounded actions.
//! Results never outlive this bundle. Fold in wire order so a later failure
//! cannot replace an earlier refusal, and keep signature checks in the owner.

use super::*;
use crate::one_time_spend::InputHint;
use orchard::pczt::Action;

pub(super) struct CheckedAction {
    pub spend_value: u64,
    pub output_value: u64,
    pub dependency: Option<VerifiedShieldedInputFact>,
    pub input_scope: Option<Scope>,
    pub output_scope: Option<Scope>,
}

pub(super) fn check(
    actions: &[Action],
    pool: ReviewPool,
    account: &AccountContext,
    hints: &[Option<InputHint>],
    results: &mut [Result<CheckedAction, SpendError>],
) {
    let verify = |index: usize| {
        check_one(
            &actions[index],
            index,
            pool,
            account,
            hints.get(index).copied().flatten(),
        )
    };
    if actions.len() < 2 {
        if let Some(slot) = results.first_mut() {
            *slot = verify(0);
        }
        return;
    }
    let (mut permits, helpers) = crate::worker_budget::acquire_up_to(actions.len() - 1);
    if helpers == 0 {
        for (index, result) in results.iter_mut().enumerate() {
            *result = verify(index);
        }
        return;
    }
    // At most three short-lived helpers from the process-wide CPU budget.
    // The caller handles chunk 0 and falls back serially if the OS refuses spawn.
    let width = actions.len().div_ceil(helpers + 1);
    let completed = std::thread::scope(|scope| {
        let run = |base: usize, chunk: &mut [Result<CheckedAction, SpendError>]| {
            for (offset, result) in chunk.iter_mut().enumerate() {
                *result = verify(base + offset);
            }
        };
        let (first, rest) = results.split_at_mut(width);
        for (id, chunk) in rest.chunks_mut(width).enumerate() {
            let base = (id + 1) * width;
            let permit = permits[id].take().expect("permit acquired per chunk");
            let work = &mut *chunk;
            if std::thread::Builder::new()
                .spawn_scoped(scope, move || {
                    let _permit = permit;
                    run(base, work);
                })
                .is_err()
            {
                return false;
            }
        }
        run(0, first);
        true
    });
    if !completed {
        for (index, result) in results.iter_mut().enumerate() {
            *result = verify(index);
        }
    }
}

fn check_one(
    action: &Action,
    index: usize,
    pool: ReviewPool,
    account: &AccountContext,
    hint: Option<InputHint>,
) -> Result<CheckedAction, SpendError> {
    let fvk = &account.orchard_fvk;
    let mut refusal = None;
    let mut refuse = |error: SpendError| {
        refusal = Some(error);
        custom("spend refused")
    };
    let mut verify = || -> Result<CheckedAction, pczt::roles::verifier::OrchardError<String>> {
        if action.spend().dummy_sk().is_some() {
            return Err(custom(format!("action {index}: dummy key disclosed")));
        }
        action
            .verify_cv_net()
            .map_err(pczt_verify("cv_net", index))?;
        action
            .output()
            .verify_note_commitment(action.spend())
            .map_err(pczt_verify("note commitment", index))?;

        let spend_value = action
            .spend()
            .value()
            .ok_or_else(|| custom(format!("action {index}: missing spend value")))?
            .inner();
        let output_value = action
            .output()
            .value()
            .ok_or_else(|| custom(format!("action {index}: missing output value")))?
            .inner();
        ensure_money(spend_value).map_err(|_| custom("input exceeds MAX_MONEY"))?;
        ensure_money(output_value).map_err(|_| custom("output exceeds MAX_MONEY"))?;
        let is_preauthorized_dummy = spend_value == 0
            && action.spend().spend_auth_sig().is_some()
            && action.spend().verify_nullifier(None).is_ok()
            && action.spend().verify_rk(None).is_ok();
        // A real spend must randomize the selected account's key.
        // Verified, preauthorized padding has its own dummy identity.
        if !is_preauthorized_dummy
            && action
                .spend()
                .alpha()
                .is_some_and(|alpha| alpha.to_bytes() == [0; 32])
        {
            return Err(custom("zero spend randomizer"));
        }

        if is_preauthorized_dummy && hint.is_some() {
            return Err(custom("one-time metadata on dummy input"));
        }
        let derived = hint
            .map(|hint| hint.derive(fvk))
            .transpose()
            .map_err(|_| custom("one-time input derivation"))?;
        let input_fvk = derived.as_ref().unwrap_or(fvk);
        let mut input_scope = None;
        if !is_preauthorized_dummy {
            if action
                .spend()
                .fvk()
                .as_ref()
                .is_some_and(|embedded| embedded != input_fvk)
            {
                return Err(refuse(SpendError::AccountMismatch));
            }
            let recipient = action
                .spend()
                .recipient()
                .ok_or_else(|| refuse(SpendError::MissingData(MissingData::NoteData)))?;
            let owned = if hint.is_some() {
                recipient == input_fvk.address_at(0u64, orchard::keys::Scope::External)
            } else {
                input_scope = account.orchard_scope(&recipient);
                input_scope.is_some()
            };
            if !owned {
                return Err(refuse(SpendError::AccountMismatch));
            }
        }
        let dependency = if is_preauthorized_dummy {
            None
        } else {
            // Same predicates as zakura-orchard 7 Spend::verify_nullifier:
            // above we required exact embedded FVK equality (even for zero
            // value), or the selected FVK when absent, and matched the full
            // address to a scope of that key. A one-time key must match its
            // external receiver at index zero. Use the same authenticated
            // Note for the nullifier and the graph commitment.
            let spend = action.spend();
            let missing = || SpendError::MissingData(MissingData::NoteData);
            let recipient = spend.recipient().ok_or_else(|| refuse(missing()))?;
            let note = Note::from_parts(
                recipient,
                NoteValue::from_raw(spend_value),
                spend.rho().ok_or_else(|| refuse(missing()))?,
                spend.rseed().ok_or_else(|| refuse(missing()))?,
                *spend.note_version(),
            )
            .into_option()
            .ok_or_else(|| refuse(SpendError::AccountMismatch))?;
            let valid = note.nullifier(input_fvk) == *spend.nullifier();
            debug_assert_eq!(valid, spend.verify_nullifier(Some(input_fvk)).is_ok());
            if !valid {
                return Err(refuse(SpendError::AccountMismatch));
            }
            spend
                .verify_rk(Some(input_fvk))
                .map_err(|error| refuse(unowned_spend(&error)))?;
            if spend.spend_auth_sig().is_some() {
                return Err(custom(format!(
                    "action {index}: owned spend already signed"
                )));
            }
            Some(VerifiedShieldedInputFact {
                pool,
                action_index: index as u32,
                value_zat: spend_value,
                recipient: recipient.to_raw_address_bytes(),
                nullifier: action.spend().nullifier().to_bytes(),
                note_commitment: ExtractedNoteCommitment::from(note.commitment()).to_bytes(),
            })
        };
        let output_scope = action.output().recipient().as_ref().and_then(|recipient| {
            if input_scope.is_some() && action.spend().recipient().as_ref() == Some(recipient) {
                input_scope
            } else {
                account.orchard_scope(recipient)
            }
        });
        Ok(CheckedAction {
            spend_value,
            output_value,
            dependency,
            input_scope,
            output_scope,
        })
    };
    verify().map_err(|e| refusal.unwrap_or_else(|| SpendError::InvalidCommitment(format!("{e:?}"))))
}
