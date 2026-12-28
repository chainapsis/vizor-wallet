use super::*;

fn now(ms: u64) -> Clock {
    Clock {
        boot: [1; 16],
        milliseconds: ms,
    }
}
fn pin() -> Passcode {
    Passcode::from_digits(b"012345").unwrap()
}
fn plain() -> WalletPlaintext {
    let mut words = [0; 24];
    words[23] = 102;
    WalletPlaintext::from_material(
        crate::native_vault::VaultDraft::restore(&words)
            .unwrap()
            .complete_restore()
            .unwrap(),
        "public fixture",
        1,
    )
    .unwrap()
}

/// Synthetic current-format setup metadata with an explicitly injected reserved start.
fn with_start_metadata(origin: SetupOrigin, kind: u8, value: u32) -> WalletPlaintext {
    let mut plaintext = plain();
    plaintext.set_setup(origin, Some("2026-11")).unwrap();
    plaintext.0[173] = kind;
    plaintext.0[174..178].copy_from_slice(&value.to_be_bytes());
    plaintext
}

#[test]
fn zero_start_metadata_round_trips() {
    for origin in [
        SetupOrigin::Unknown,
        SetupOrigin::Created,
        SetupOrigin::Restored,
    ] {
        for month in [None, Some("2026-11")] {
            let mut stored = plain();
            stored.set_setup(origin, month).unwrap();
            assert!(stored.0[173..178].iter().all(|byte| *byte == 0));
            let parsed = WalletPlaintext::parse(stored.0.as_slice()).unwrap();
            assert!(parsed.0.as_slice() == stored.0.as_slice());
            assert!(parsed.presentation().as_slice() == &stored.0[32..173]);
        }
    }
}

#[test]
fn nonzero_start_metadata_is_rejected() {
    for origin in [
        SetupOrigin::Unknown,
        SetupOrigin::Created,
        SetupOrigin::Restored,
    ] {
        for (kind, value) in [
            (0, 1),
            (1, 201810),
            (1, 202303),
            (1, 202611),
            (2, 419200),
            (2, 1687104),
            (2, u32::MAX),
            (3, 0),
        ] {
            let mut stored = with_start_metadata(origin, kind, value);
            let before = Zeroizing::new(**stored.0);
            assert!(matches!(
                WalletPlaintext::parse(stored.0.as_slice()),
                Err(MultiWalletError::InvalidDocument)
            ));
            assert_eq!(
                stored.set_setup(origin, Some("2026-12")),
                Err(MultiWalletError::InvalidDocument)
            );
            assert!(stored.0.as_slice() == before.as_slice());
        }
    }
}

#[test]
fn nonzero_reserved_plaintext_bytes_are_rejected() {
    for offset in 173..SLOT_PLAINTEXT_BYTES {
        let mut stored = plain();
        stored.0[offset] = 1;
        assert!(matches!(
            WalletPlaintext::parse(stored.0.as_slice()),
            Err(MultiWalletError::InvalidDocument)
        ));
    }
}

/// Current-format plaintext bytes stay unchanged.
#[test]
fn the_stored_format_does_not_change() {
    for origin in [SetupOrigin::Created, SetupOrigin::Restored] {
        let mut vault = plain();
        vault.set_setup(origin, Some("2026-12")).unwrap();
        // The entropy of these public words is all zeros.
        let mut stored = [0; 256];
        stored[33] = 14;
        stored[34..48].copy_from_slice(b"public fixture");
        stored[162] = 1;
        stored[163] = 1;
        stored[164] = origin as u8;
        stored[165] = 1;
        stored[166..173].copy_from_slice(b"2026-12");
        assert!(vault.0.as_slice() == stored);
        assert!(WalletPlaintext::parse(&stored).is_ok());
    }
}

/// Public captured slots include both current and non-current reserved start bytes.
#[test]
fn captured_slots_require_zero_start_metadata() {
    let fixture: serde_json::Value = serde_json::from_slice(include_bytes!(
        "../../../../fixtures/native-vault/stored-vaults.json"
    ))
    .unwrap();
    let bytes = |name: &str| -> Vec<u8> {
        let text = fixture[name].as_str().unwrap();
        (0..text.len())
            .step_by(2)
            .map(|at| u8::from_str_radix(&text[at..at + 2], 16).unwrap())
            .collect()
    };
    let root = RootRecord::from_protected_record(&bytes("root_hex")).unwrap();
    let document = VaultDocument::open(&root, &bytes("document_hex")).unwrap();
    let account = |vault: WalletPlaintext| {
        vault
            .into_material(NetworkId::Mainnet)
            .unwrap()
            .account_export()
            .unwrap()
            .account_commitment
    };
    for (pin, origin, legacy_start) in [
        (b"012345", SetupOrigin::Created, false),
        (b"123456", SetupOrigin::Restored, false),
        (b"234567", SetupOrigin::Restored, true),
        (b"345678", SetupOrigin::Restored, true),
    ] {
        let keys = document.keys(&Passcode::from_digits(pin).unwrap()).unwrap();
        let result = document.probe(&keys, CredentialMethod::Pin);
        if legacy_start {
            assert!(matches!(result, Err(MultiWalletError::InvalidDocument)));
            continue;
        }
        let (_, vault) = result.unwrap().unwrap().into_parts();
        assert_eq!(
            vault.0[164..173],
            [&[origin as u8, 1], &b"2026-12"[..]].concat()
        );
        assert!(vault.0[173..178].iter().all(|byte| *byte == 0));
        assert_eq!(account(vault), account(plain()));
    }
}

#[test]
fn two_matching_slots_are_a_storage_error_not_the_first_wallet() {
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    let keys = doc.keys(&pin()).unwrap();
    for i in 0..2 {
        doc.slots[i] = doc
            .encrypt_slot(
                i,
                [i as u8 + 1; 16],
                1,
                keys[i * 32..(i + 1) * 32].try_into().unwrap(),
                &plain(),
            )
            .unwrap();
    }
    doc.generation = 1;
    let restored = VaultDocument::open(&root, &doc.seal(&root).unwrap()).unwrap();
    assert!(matches!(
        restored.probe(&keys, CredentialMethod::Pin),
        Err(MultiWalletError::Ambiguous)
    ));
}

#[test]
fn selected_verification_keeps_all_slot_validation_and_charges_foreign_credentials() {
    for credential in [pin(), Passcode::from_bytes(b"ExactCase1!").unwrap()] {
        for variant in 0..4 {
            let root = RootRecord::generate().unwrap();
            let mut doc = VaultDocument::empty(&root).unwrap();
            let keys = doc.keys(&credential).unwrap();
            let foreign = Passcode::from_digits(b"654321").unwrap();
            let foreign_keys = doc.keys(&foreign).unwrap();
            let valid = plain();
            let mut malformed = plain();
            malformed.0[178] = 1;
            doc.slots[0] = doc
                .encrypt_slot(0, [1; 16], 1, keys[..32].try_into().unwrap(), &plain())
                .unwrap();
            if variant > 0 {
                let second_key = if variant == 3 {
                    &foreign_keys[32..64]
                } else {
                    &keys[32..64]
                };
                doc.slots[1] = doc
                    .encrypt_slot(
                        1,
                        [2; 16],
                        1,
                        second_key.try_into().unwrap(),
                        if variant == 2 { &malformed } else { &valid },
                    )
                    .unwrap();
            }
            doc.generation = 1;
            let selected = doc.selection(0);
            let mut budget = AttemptBudget::fresh(root.store_id(), now(0));
            let reservation = budget
                .begin(AttemptKind::Reauthorize, now(0), &root)
                .unwrap();
            let checkpoint = reservation.checkpoint().to_vec();
            let mut attempt = budget
                .acknowledge_reserved(reservation, &checkpoint)
                .unwrap();
            let result = doc.verify_selected_passcode(
                selected,
                if variant == 3 { &foreign } else { &credential },
                &mut attempt,
            );
            match variant {
                0 => assert_eq!(result, Ok(())),
                1 => assert_eq!(result, Err(MultiWalletError::Ambiguous)),
                2 => assert_eq!(result, Err(MultiWalletError::InvalidDocument)),
                3 => assert_eq!(result, Err(MultiWalletError::PasscodeMismatch)),
                _ => unreachable!(),
            }
            budget.complete(attempt, now(0)).unwrap();
            assert_eq!(budget.failures(), if variant == 0 { 0 } else { 1 });
            assert!(doc.selection(0) == selected);
        }
    }
}

#[test]
fn owned_secret_types_erase_in_place_and_moves_preserve_the_allocation() {
    fn erases_on_drop<T: Zeroize + ZeroizeOnDrop>() {}
    erases_on_drop::<Passcode>();
    erases_on_drop::<RootRecord>();
    erases_on_drop::<WalletPlaintext>();
    erases_on_drop::<SelectedWallet>();
    let mut passcode = pin();
    passcode.zeroize();
    assert!(passcode.bytes.iter().all(|b| *b == 0));
    let mut root = RootRecord::generate().unwrap();
    let pointer = root.secret.as_ptr();
    let mut pending = Some(root);
    root = pending.take().unwrap();
    assert!(root.secret.as_ptr() == pointer);
    root.zeroize();
    assert!(root.secret.iter().all(|b| *b == 0));
    assert!(root.key().is_err());
    let mut value = plain();
    value.zeroize();
    assert!(value.0.iter().all(|b| *b == 0));
    assert!(value.into_material(NetworkId::Mainnet).is_err());
    let mut workspace = Zeroizing::new(vec![Block::new(); 2]);
    workspace[0].as_mut().fill(7);
    workspace.zeroize();
    // Initialized Blocks and spare capacity are erased before the Vec becomes empty.
    assert!(workspace.is_empty());
}

#[test]
fn passcode_change_waiting_for_input_has_no_secret_owner() {
    let change = PasscodeChange {
        selection: WalletSelection {
            store: [1; 16],
            wallet: [2; 16],
            slot: 3,
            generation: 4,
        },
        document_generation: 5,
        used: false,
        credential_method: CredentialMethod::Pin,
    };
    // Exhaustive destructuring pins the complete field inventory and each current type.
    // It cannot prove that a future scalar/domain type is non-secret, so field changes still
    // require an explicit custody review.
    let PasscodeChange {
        selection,
        document_generation,
        used,
        credential_method,
    } = change;
    let _: WalletSelection = selection;
    let _: u64 = document_generation;
    let _: bool = used;
    let _: CredentialMethod = credential_method;
}

#[test]
fn selected_wallet_rejects_same_selection_from_a_divergent_document() {
    let root = RootRecord::generate().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let selected_pin = pin();
    let selected_keys = document.keys(&selected_pin).unwrap();
    let other_pin = Passcode::from_digits(b"123456").unwrap();
    let other_keys = document.keys(&other_pin).unwrap();
    document.slots[0] = document
        .encrypt_slot(
            0,
            [1; 16],
            1,
            selected_keys[..32].try_into().unwrap(),
            &plain(),
        )
        .unwrap();
    document.slots[1] = document
        .encrypt_slot(
            1,
            [2; 16],
            1,
            other_keys[32..64].try_into().unwrap(),
            &plain(),
        )
        .unwrap();
    document.generation = 1;
    let selected = document
        .probe(&selected_keys, CredentialMethod::Pin)
        .unwrap()
        .unwrap()
        .into_parts()
        .0;

    let fork = || VaultDocument::open(&root, &document.seal(&root).unwrap()).unwrap();
    let mut changed_selected_slot = fork();
    let mut changed_plaintext = plain();
    changed_plaintext
        .set_presentation("changed target slot", 2)
        .unwrap();
    changed_selected_slot.slots[0] = changed_selected_slot
        .encrypt_slot(
            0,
            [1; 16],
            1,
            selected_keys[..32].try_into().unwrap(),
            &changed_plaintext,
        )
        .unwrap();
    assert!(matches!(
        changed_selected_slot.reopen(&selected),
        Err(MultiWalletError::StaleSelection)
    ));

    let mut changed_other_slot = fork();
    changed_plaintext
        .set_presentation("changed other slot", 3)
        .unwrap();
    changed_other_slot.slots[1] = changed_other_slot
        .encrypt_slot(
            1,
            [2; 16],
            1,
            other_keys[32..64].try_into().unwrap(),
            &changed_plaintext,
        )
        .unwrap();
    assert!(matches!(
        changed_other_slot.reopen(&selected),
        Err(MultiWalletError::StaleSelection)
    ));
    assert!(matches!(
        changed_other_slot.rewrite_presentation(&selected, "renamed", 4),
        Err(MultiWalletError::StaleSelection)
    ));

    let mut change = PasscodeChange {
        selection: selected.selection(),
        document_generation: changed_other_slot.generation(),
        used: false,
        credential_method: CredentialMethod::Pin,
    };
    let mut budget = AttemptBudget::fresh(root.store_id(), now(0));
    let reservation = budget.begin(AttemptKind::Duplicate, now(0), &root).unwrap();
    let checkpoint = reservation.checkpoint().to_vec();
    let mut attempt = budget
        .acknowledge_reserved(reservation, &checkpoint)
        .unwrap();
    let replacement_pin = Passcode::from_digits(b"654321").unwrap();
    assert!(matches!(
        changed_other_slot.finish_passcode_change(
            &mut change,
            &selected,
            &replacement_pin,
            &mut attempt,
        ),
        Err(MultiWalletError::StaleSelection)
    ));
    budget.complete(attempt, now(0)).unwrap();
}

#[test]
fn public_header_is_authenticated_and_unknown_formats_never_become_empty() {
    let root = RootRecord::generate().unwrap();
    let doc = VaultDocument::empty(&root).unwrap();
    let encoded = doc.seal(&root).unwrap();
    assert_eq!(encoded.len(), DOCUMENT_BYTES);
    for offset in [12, 28, 36, 52, 64, HEADER_BYTES - 1] {
        let mut changed = encoded.clone();
        changed[offset] ^= 1;
        assert!(matches!(
            VaultDocument::open(&root, &changed),
            Err(MultiWalletError::AuthenticationFailed)
        ));
    }
    let mut changed = encoded;
    changed[9] = 2;
    assert!(matches!(
        VaultDocument::open(&root, &changed),
        Err(MultiWalletError::UnsupportedFormat)
    ));
}

#[test]
fn reservation_ack_is_exact_and_abandoned_permits_cannot_probe_again() {
    let root = RootRecord::generate().unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), now(0));
    let reservation = budget.begin(AttemptKind::Duplicate, now(0), &root).unwrap();
    let mut incorrect = reservation.checkpoint().to_vec();
    incorrect[0] ^= 1;
    assert!(matches!(
        budget.acknowledge_reserved(reservation, &incorrect),
        Err(MultiWalletError::InvalidAttempt)
    ));
    budget.abandon().unwrap();
    assert_eq!(budget.failures(), 1);
    let reservation = budget.begin(AttemptKind::Duplicate, now(1), &root).unwrap();
    let persisted = reservation.checkpoint().to_vec();
    let mut permit = budget
        .acknowledge_reserved(reservation, &persisted)
        .unwrap();
    budget.abandon().unwrap();
    // Settlement is rejected after abandon even if the caller retained an old permit.
    assert!(matches!(
        permit.claim(root.store_id(), AttemptKind::Duplicate),
        Err(MultiWalletError::InvalidAttempt)
    ));
    assert!(matches!(
        budget.complete(permit, now(1)),
        Err(MultiWalletError::InvalidAttempt)
    ));
}

#[test]
fn crash_is_charged_reboot_restarts_remaining_wait_and_only_time_decays_failures() {
    let root = RootRecord::generate().unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), now(0));
    for i in 0..6 {
        let _interrupted = budget.begin(AttemptKind::Unlock, now(i), &root).unwrap();
        let stored = budget.seal(&root).unwrap();
        budget = AttemptBudget::restore(&root, Some(&stored), true, now(i)).unwrap();
    }
    assert_eq!(budget.failures(), 6);
    let stored = budget.seal(&root).unwrap();
    let boot = Clock {
        boot: [2; 16],
        milliseconds: 50,
    };
    let mut rebooted = AttemptBudget::restore(&root, Some(&stored), true, boot).unwrap();
    assert!(matches!(
        rebooted.begin(AttemptKind::Unlock, boot, &root),
        Err(MultiWalletError::Delayed(60_000))
    ));
    let stored = rebooted.seal(&root).unwrap();
    let decayed = AttemptBudget::restore(
        &root,
        Some(&stored),
        true,
        Clock {
            boot: boot.boot,
            milliseconds: 50 + FAILURE_DECAY_MS,
        },
    )
    .unwrap();
    assert_eq!(decayed.failures(), 5);
}

#[test]
fn damaged_counter_recovers_to_maximum_delay_without_zeroing_existing_wallets() {
    let root = RootRecord::generate().unwrap();
    let budget = AttemptBudget::fresh(root.store_id(), now(0));
    assert_eq!(budget.failures(), 0); // No reservation before OS authorization.
    let intact = budget.seal(&root).unwrap();
    let mut bad_tag = intact.clone();
    bad_tag[40] ^= 1;
    for stored in [Vec::new(), intact[..127].to_vec(), bad_tag] {
        let mut recovered = AttemptBudget::restore(&root, Some(&stored), true, now(10)).unwrap();
        assert_eq!(recovered.failures(), DELAYS_MS.len() as u32);
        assert!(matches!(
            recovered.begin(AttemptKind::Unlock, now(10), &root),
            Err(MultiWalletError::Delayed(FAILURE_DECAY_MS))
        ));
        let repaired = recovered.seal(&root).unwrap();
        let mut later =
            AttemptBudget::restore(&root, Some(&repaired), true, now(10 + FAILURE_DECAY_MS))
                .unwrap();
        assert!(
            later
                .begin(AttemptKind::Unlock, now(10 + FAILURE_DECAY_MS), &root)
                .is_ok()
        );
        assert!(
            later.failures() > 0,
            "recovery must not clear historical failures"
        );
        let empty = AttemptBudget::restore(&root, Some(&stored), false, now(10)).unwrap();
        assert_eq!(
            empty.failures(),
            0,
            "only a genuinely empty document may start fresh"
        );
    }
}

#[test]
fn same_boot_clock_regression_restarts_remaining_wait_without_permanent_lockout() {
    let root = RootRecord::generate().unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), now(100));
    for i in 0..6 {
        let _reserved = budget
            .begin(AttemptKind::Unlock, now(100 + i), &root)
            .unwrap();
        budget = AttemptBudget::restore(
            &root,
            Some(&budget.seal(&root).unwrap()),
            true,
            now(100 + i),
        )
        .unwrap();
    }
    let stored = budget.seal(&root).unwrap();
    let mut restored = AttemptBudget::restore(&root, Some(&stored), true, now(10)).unwrap();
    assert_eq!(restored.failures(), 6);
    assert!(matches!(
        restored.begin(AttemptKind::Unlock, now(10), &root),
        Err(MultiWalletError::Delayed(60_000))
    ));
    let stored = restored.seal(&root).unwrap();
    let mut restored = AttemptBudget::restore(&root, Some(&stored), true, now(60_010)).unwrap();
    assert!(
        restored
            .begin(AttemptKind::Unlock, now(60_010), &root)
            .is_ok()
    );

    let mut budget = AttemptBudget::fresh(root.store_id(), now(100));
    let reserved = budget.begin(AttemptKind::Unlock, now(100), &root).unwrap();
    let stored = reserved.checkpoint().to_vec();
    let mut permit = budget.acknowledge_reserved(reserved, &stored).unwrap();
    permit.claim(root.store_id(), AttemptKind::Unlock).unwrap();
    permit.finish().unwrap();
    budget.complete(permit, now(10)).unwrap();
    let stored = budget.seal(&root).unwrap();
    assert!(AttemptBudget::restore(&root, Some(&stored), true, now(11)).is_ok());
}

#[test]
fn claimed_attempt_cannot_be_abandoned_and_budget_drop_revokes_publication() {
    let root = RootRecord::generate().unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), now(0));
    let reservation = budget.begin(AttemptKind::Unlock, now(0), &root).unwrap();
    let persisted = reservation.checkpoint().to_vec();
    let mut permit = budget
        .acknowledge_reserved(reservation, &persisted)
        .unwrap();
    permit.claim(root.store_id(), AttemptKind::Unlock).unwrap();
    assert!(matches!(
        budget.abandon(),
        Err(MultiWalletError::AttemptInProgress)
    ));
    assert!(matches!(
        budget.begin(AttemptKind::Unlock, now(1), &root),
        Err(MultiWalletError::InvalidAttempt)
    ));
    drop(budget);
    assert!(matches!(
        permit.finish(),
        Err(MultiWalletError::InvalidAttempt)
    ));
}

#[test]
fn candidate_classifications_finish_before_returning_including_negative_results() {
    fn classified(root: &RootRecord, kind: AttemptKind, body: impl FnOnce(&mut Attempt)) {
        let mut budget = AttemptBudget::fresh(root.store_id(), now(0));
        let reserved = budget.begin(kind, now(0), root).unwrap();
        let stored = reserved.checkpoint().to_vec();
        let mut permit = budget.acknowledge_reserved(reserved, &stored).unwrap();
        body(&mut permit);
        // A classification may not bypass the same atomic boundary as a successful mutation.
        assert!(matches!(
            permit.finish(),
            Err(MultiWalletError::InvalidAttempt)
        ));
        budget.complete(permit, now(0)).unwrap();
    }
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    for i in 0..SLOT_COUNT {
        let pin = Passcode::from_digits(&[b'1' + i as u8; 6]).unwrap();
        let keys = doc.keys(&pin).unwrap();
        doc.slots[i] = doc
            .encrypt_slot(
                i,
                [i as u8 + 1; 16],
                1,
                keys[i * 32..(i + 1) * 32].try_into().unwrap(),
                &plain(),
            )
            .unwrap();
    }
    doc.generation = 1;
    let selected = doc.selection(0);
    let wrong = Passcode::from_digits(b"999999").unwrap();
    let first = Passcode::from_digits(b"111111").unwrap();
    let other = Passcode::from_digits(b"222222").unwrap();
    classified(&root, AttemptKind::Unlock, |attempt| {
        assert!(matches!(
            doc.unlock(&wrong, attempt),
            Err(MultiWalletError::PasscodeMismatch)
        ));
    });
    classified(&root, AttemptKind::Delete, |attempt| {
        assert!(matches!(
            doc.remove(selected, &other, attempt),
            Err(MultiWalletError::PasscodeMismatch)
        ));
    });
    classified(&root, AttemptKind::Change, |attempt| {
        assert!(matches!(
            doc.begin_passcode_change(selected, &wrong, attempt),
            Err(MultiWalletError::PasscodeMismatch)
        ));
    });
    classified(&root, AttemptKind::Duplicate, |attempt| {
        assert!(matches!(
            doc.add(&first, plain(), attempt),
            Err(MultiWalletError::DuplicatePasscode)
        ));
    });
    classified(&root, AttemptKind::Duplicate, |attempt| {
        assert!(matches!(
            doc.add(&wrong, plain(), attempt),
            Err(MultiWalletError::Full)
        ));
    });
    let mut change = None;
    let session = doc
        .probe(&doc.keys(&first).unwrap(), CredentialMethod::Pin)
        .unwrap()
        .unwrap()
        .into_parts()
        .0;
    classified(&root, AttemptKind::Change, |attempt| {
        change = Some(
            doc.begin_passcode_change(selected, &first, attempt)
                .unwrap(),
        );
    });
    classified(&root, AttemptKind::Duplicate, |attempt| {
        assert!(matches!(
            doc.finish_passcode_change(change.as_mut().unwrap(), &session, &other, attempt),
            Err(MultiWalletError::DuplicatePasscode)
        ));
    });
    let keys = doc.keys(&first).unwrap();
    doc.slots[1] = doc
        .encrypt_slot(1, [2; 16], 1, keys[32..64].try_into().unwrap(), &plain())
        .unwrap();
    classified(&root, AttemptKind::Unlock, |attempt| {
        assert!(matches!(
            doc.unlock(&first, attempt),
            Err(MultiWalletError::Ambiguous)
        ));
    });
}

#[test]
fn startup_is_only_occupancy_and_root_roundtrip_does_not_use_seed_decoder() {
    let root = RootRecord::generate().unwrap();
    let bytes = root.protected_record().unwrap();
    assert_eq!(bytes.len(), 64);
    let decoded = RootRecord::from_protected_record(bytes.as_slice()).unwrap();
    let doc = VaultDocument::empty(&decoded).unwrap();
    assert!(doc.startup() == StartupScreen::Welcome);
    assert!(VaultDocument::open(&decoded, &doc.seal(&root).unwrap()).is_ok());
}

fn encode_public_fixture_hex(bytes: &[u8]) -> String {
    use std::fmt::Write as _;

    let mut encoded = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        write!(&mut encoded, "{byte:02x}").unwrap();
    }
    encoded
}

fn ambiguous_public_fixture() -> (Vec<u8>, Vec<u8>) {
    let root = RootRecord::generate().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let keys = document.keys(&pin()).unwrap();
    for slot in 0..2 {
        document.slots[slot] = document
            .encrypt_slot(
                slot,
                [slot as u8 + 1; 16],
                1,
                keys[slot * 32..(slot + 1) * 32].try_into().unwrap(),
                &plain(),
            )
            .unwrap();
    }
    document.generation = 1;
    let root_bytes = root.protected_record().unwrap().to_vec();
    let document_bytes = document.seal(&root).unwrap();
    let decoded_root = RootRecord::from_protected_record(&root_bytes).unwrap();
    let decoded_document = VaultDocument::open(&decoded_root, &document_bytes).unwrap();
    let decoded_keys = decoded_document.keys(&pin()).unwrap();
    assert!(matches!(
        decoded_document.probe(&decoded_keys, CredentialMethod::Pin),
        Err(MultiWalletError::Ambiguous)
    ));
    (root_bytes, document_bytes)
}

#[test]
#[ignore = "exports one frozen synthetic multi-wallet ambiguity fixture"]
fn export_ambiguous_public_fixture() {
    let target = std::path::PathBuf::from(
        std::env::var_os("VAULT_MULTI_WALLET_AMBIGUOUS_FIXTURE_OUT")
            .expect("VAULT_MULTI_WALLET_AMBIGUOUS_FIXTURE_OUT"),
    );
    assert!(!target.exists(), "fresh public fixture output required");
    let parent = target.parent().expect("fixture output parent");
    std::fs::create_dir_all(parent).unwrap();
    let (root, document) = ambiguous_public_fixture();
    let fixture = serde_json::json!({
        "schema": "vizor-vault-multi-wallet-ambiguous-public-v1",
        "public_fixture_only": true,
        "root64_hex": encode_public_fixture_hex(&root),
        "document_hex": encode_public_fixture_hex(&document),
        "public_pin": {
            "encoding": "ascii-digits",
            "value": "012345"
        },
        "occupied_slots": 2,
        "expected_probe": "ambiguous-storage",
        "custody": "synthetic public BIP39 fixture with no real keys or funds"
    });
    let mut bytes = serde_json::to_vec_pretty(&fixture).unwrap();
    bytes.push(b'\n');
    std::fs::write(target, bytes).unwrap();
}

fn public_metadata_attempt<T>(
    root: &RootRecord,
    kind: AttemptKind,
    body: impl FnOnce(&mut Attempt) -> T,
) -> T {
    let mut budget = AttemptBudget::fresh(root.store_id(), now(0));
    let reserved = budget.begin(kind, now(0), root).unwrap();
    let stored = reserved.checkpoint().to_vec();
    let mut permit = budget.acknowledge_reserved(reserved, &stored).unwrap();
    let result = body(&mut permit);
    budget.complete(permit, now(0)).unwrap();
    result
}

#[test]
fn password_credentials_are_exact_domain_separated_and_preserved_by_change() {
    for invalid in [
        b"Short1!".as_slice(),
        b"allletters!",
        b"12345678!",
        b"NoSymbol123",
        b"Has space1!",
        "Password1!é".as_bytes(),
    ] {
        assert!(matches!(
            Passcode::from_password(invalid),
            Err(MultiWalletError::InvalidPasscode)
        ));
    }
    assert!(matches!(
        Passcode::from_bytes(b"123456").unwrap().method(),
        CredentialMethod::Pin
    ));

    let root = RootRecord::generate().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let mut erased = Passcode::from_password(b"EraseThis1!").unwrap();
    erased.zeroize();
    assert!(matches!(
        document.keys(&erased),
        Err(MultiWalletError::InvalidPasscode)
    ));
    let password = Passcode::from_password(b"ExactCase1!").unwrap();
    let pin = Passcode::from_digits(b"123456").unwrap();
    assert_ne!(
        document.keys(&password).unwrap().as_slice(),
        document.keys(&pin).unwrap().as_slice()
    );
    let opened = public_metadata_attempt(&root, AttemptKind::Duplicate, |attempt| {
        document.add_opened(&password, plain(), attempt).unwrap()
    });
    assert!(opened.credential_method() == CredentialMethod::Password);
    let selection = opened.selection();
    let selected = opened.into_parts().0;
    let mut change = public_metadata_attempt(&root, AttemptKind::Change, |attempt| {
        document
            .begin_passcode_change(selection, &password, attempt)
            .unwrap()
    });
    let mut wrong_method_budget = AttemptBudget::fresh(root.store_id(), now(0));
    let wrong_method_reservation = wrong_method_budget
        .begin(AttemptKind::Duplicate, now(0), &root)
        .unwrap();
    let wrong_method_checkpoint = wrong_method_reservation.checkpoint().to_vec();
    let mut wrong_method_attempt = wrong_method_budget
        .acknowledge_reserved(wrong_method_reservation, &wrong_method_checkpoint)
        .unwrap();
    assert!(matches!(
        document.finish_passcode_change(
            &mut change,
            &selected,
            &Passcode::from_digits(b"654321").unwrap(),
            &mut wrong_method_attempt,
        ),
        Err(MultiWalletError::InvalidPasscode)
    ));
    wrong_method_budget.abandon().unwrap();
    let replacement = Passcode::from_password(b"NewExactCase2$").unwrap();
    let changed = public_metadata_attempt(&root, AttemptKind::Duplicate, |attempt| {
        document
            .finish_passcode_change(&mut change, &selected, &replacement, attempt)
            .unwrap()
    });
    assert!(changed.credential_method() == CredentialMethod::Password);
    let reopened = public_metadata_attempt(&root, AttemptKind::Unlock, |attempt| {
        document.unlock(&replacement, attempt).unwrap()
    });
    assert!(reopened.selection() == changed.selection());
}

#[test]
fn current_setup_metadata_survives_rewrites() {
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    let old_pin = pin();
    let keys = doc.keys(&old_pin).unwrap();
    let mut original = plain();
    original
        .set_setup(SetupOrigin::Restored, Some("2026-11"))
        .unwrap();
    let before = original.0[164..178].to_vec();
    doc.slots[0] = doc
        .encrypt_slot(0, [1; 16], 1, keys[..32].try_into().unwrap(), &original)
        .unwrap();
    doc.generation = 1;
    let selected = doc
        .probe(&keys, CredentialMethod::Pin)
        .unwrap()
        .unwrap()
        .into_parts()
        .0;
    let selected = doc
        .rewrite_presentation(&selected, "renamed fixture", 4)
        .unwrap();
    let mut change = public_metadata_attempt(&root, AttemptKind::Change, |a| {
        doc.begin_passcode_change(selected.selection(), &old_pin, a)
            .unwrap()
    });
    let new_pin = Passcode::from_digits(b"123456").unwrap();
    let changed = public_metadata_attempt(&root, AttemptKind::Duplicate, |a| {
        doc.finish_passcode_change(&mut change, &selected, &new_pin, a)
            .unwrap()
    });
    assert!(changed.presentation()[132..141] == before[..9]);
    let reopened = doc
        .probe(&doc.keys(&new_pin).unwrap(), CredentialMethod::Pin)
        .unwrap()
        .unwrap()
        .into_parts()
        .1;
    assert_eq!(reopened.name(), "renamed fixture");
    assert_eq!(reopened.avatar(), 4);
    assert!(reopened.0[164..178] == before);
}

mod robustness {
    use super::*;
    use proptest::prelude::*;

    proptest! {
        #![proptest_config(ProptestConfig { cases: 2048, ..ProptestConfig::default() })]
        #[test]
        fn arbitrary_slot_plaintext_refuses_or_preserves_its_validated_shape(bytes in proptest::collection::vec(any::<u8>(), 0..512)) {
            if let Ok(parsed) = WalletPlaintext::parse(&bytes) {
                prop_assert_eq!(&parsed.0[..32], &bytes[..32]);
                prop_assert_eq!(&parsed.0[162..], &bytes[162..]);
                let len = usize::from(u16::from_be_bytes([bytes[32], bytes[33]]));
                let original = std::str::from_utf8(&bytes[34..34 + len]).unwrap();
                prop_assert_eq!(Some(parsed.name()), name::stored_wallet_name(original));
                prop_assert!(is_valid_wallet_name(parsed.name()));
                prop_assert!(parsed.name().len() <= 128);
                prop_assert!(parsed.avatar() <= 15);
                prop_assert_eq!(parsed.presentation().len(), WALLET_PRESENTATION_BYTES);
            }
        }
    }

    #[test]
    fn every_slot_name_length_is_bounded_before_slicing() {
        for length in 0..=u16::MAX {
            let mut bytes = [0; SLOT_PLAINTEXT_BYTES];
            bytes[32..34].copy_from_slice(&length.to_be_bytes());
            bytes[163] = 1;
            if length <= 128 {
                // NFC combining marks cover every byte length using at most two graphemes.
                let length = usize::from(length);
                let prefix = if length == 0 { 0 } else { 2 - length % 2 };
                let name = "a".repeat(prefix) + &"\u{030D}".repeat((length - prefix) / 2);
                bytes[34..34 + length].copy_from_slice(name.as_bytes());
                let parsed = WalletPlaintext::parse(&bytes).unwrap();
                assert_eq!(parsed.name().len(), length);
            } else {
                assert!(WalletPlaintext::parse(&bytes).is_err());
            }
        }
    }
}

#[test]
fn stored_names_over_twenty_graphemes_unlock_without_an_extra_write() {
    let family = "👨‍👩‍👧‍👦";
    for (stored, expected) in [
        ("a".repeat(21), "a".repeat(20)),
        ("a".repeat(48), "a".repeat(20)),
        ("a".repeat(19) + family + "b", "a".repeat(19) + family),
        ("a".repeat(19) + " b", "a".repeat(19)),
    ] {
        let root = RootRecord::generate().unwrap();
        let mut document = VaultDocument::empty(&root).unwrap();
        let keys = document.keys(&pin()).unwrap();
        let mut old = plain();
        old.0[32..162].fill(0);
        old.0[32..34].copy_from_slice(&(stored.len() as u16).to_be_bytes());
        old.0[34..34 + stored.len()].copy_from_slice(stored.as_bytes());
        document.slots[0] = document
            .encrypt_slot(0, [1; 16], 1, keys[..32].try_into().unwrap(), &old)
            .unwrap();
        document.generation = 1;
        let encoded = document.seal(&root).unwrap();
        let mut reopened = VaultDocument::open(&root, &encoded).unwrap();
        let before = reopened.slots[0].0.clone();
        let opened = public_metadata_attempt(&root, AttemptKind::Unlock, |attempt| {
            reopened.unlock(&pin(), attempt)
        })
        .unwrap();
        let (selected, plaintext) = opened.into_parts();
        assert_eq!(plaintext.name(), expected);
        assert_eq!(reopened.reopen(&selected).unwrap().name(), expected);
        assert_eq!(reopened.slots[0].0, before);
        assert!(is_valid_wallet_name(&expected));
        assert!(!is_valid_wallet_name(&stored));

        let selected = reopened
            .rewrite_presentation(&selected, &expected, 2)
            .unwrap();
        assert_ne!(reopened.slots[0].0, before);
        assert_eq!(reopened.reopen(&selected).unwrap().name(), expected);
        let slot = &reopened.slots[0];
        let stored = crypt(
            &selected.key,
            &slot.0[28..40].try_into().unwrap(),
            &reopened.slot_aad(0, slot),
            &slot.0[SLOT_METADATA_BYTES..],
            false,
        )
        .unwrap();
        assert_eq!(
            usize::from(u16::from_be_bytes([stored[32], stored[33]])),
            expected.len()
        );
        assert_eq!(&stored[34..34 + expected.len()], expected.as_bytes());
    }
}

#[test]
fn activity_cipher_is_fixed_size_authenticated_and_survives_credential_changes() {
    let root = RootRecord::generate().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let initial = public_metadata_attempt(&root, AttemptKind::Duplicate, |attempt| {
        document.add_opened(&pin(), plain(), attempt).unwrap()
    })
    .into_parts()
    .0;
    // Format byte, one row: signed request on day 20000, count 1.
    let events = [1, 1, 3, 0, 0, 0x4e, 0x20, 1];
    let encrypted = initial.seal_activity(&events).unwrap();
    assert_eq!(encrypted.len(), 211);
    assert_ne!(
        encrypted.as_slice(),
        initial.seal_activity(&events).unwrap().as_slice()
    );
    assert_eq!(
        initial.open_activity(&encrypted).unwrap().as_slice(),
        events
    );
    for index in 0..encrypted.len() {
        let mut changed = encrypted.clone();
        changed[index] ^= 1;
        assert!(initial.open_activity(&changed).is_err());
    }
    assert_eq!(
        initial.seal_activity(&[1, 0]).unwrap().len(),
        encrypted.len()
    );
    for invalid in [
        &[1, 21][..],
        &[1, 0, 1],
        &[1, 1, 0, 0, 0, 0x4e, 0x20, 1],
        &[1, 1, 3, 0, 0, 0, 0, 1, 2, 3, 4],
    ] {
        assert!(initial.seal_activity(invalid).is_err());
    }
    let renamed = document
        .rewrite_presentation(&initial, "another public name", 2)
        .unwrap();
    assert_eq!(
        renamed.open_activity(&encrypted).unwrap().as_slice(),
        events
    );
    let mut change = public_metadata_attempt(&root, AttemptKind::Change, |attempt| {
        document
            .begin_passcode_change(renamed.selection(), &pin(), attempt)
            .unwrap()
    });
    let next = Passcode::from_digits(b"123456").unwrap();
    let changed = public_metadata_attempt(&root, AttemptKind::Duplicate, |attempt| {
        document
            .finish_passcode_change(&mut change, &renamed, &next, attempt)
            .unwrap()
    });
    assert_eq!(
        changed.open_activity(&encrypted).unwrap().as_slice(),
        events
    );
    let mut reopened = public_metadata_attempt(&root, AttemptKind::Unlock, |attempt| {
        document.unlock(&next, attempt).unwrap()
    })
    .into_parts()
    .0;
    assert_eq!(
        reopened.open_activity(&encrypted).unwrap().as_slice(),
        events
    );
    // Same public fixture entropy in another slot cannot decrypt these events.
    let other = public_metadata_attempt(&root, AttemptKind::Duplicate, |attempt| {
        document.add_opened(&pin(), plain(), attempt).unwrap()
    })
    .into_parts()
    .0;
    assert!(other.open_activity(&encrypted).is_err());
    // Even the same phrase, store ID and wallet ID need the original OS root.
    let mut alternate_root = RootRecord::generate().unwrap();
    alternate_root.store = root.store;
    let wrong_root_key = security_log::derive_key(
        &plain(),
        reopened.selection,
        &security_log::root_context(&alternate_root).unwrap(),
    );
    let original_key = std::mem::replace(&mut reopened.activity_key, wrong_root_key);
    assert!(reopened.open_activity(&encrypted).is_err());
    reopened.activity_key = original_key;
    reopened.zeroize();
    assert!(reopened.activity_key.iter().all(|b| *b == 0));
    assert!(reopened.open_activity(&encrypted).is_err());
}

#[test]
fn appended_activity_is_sealed_per_wallet_and_read_with_expiry() {
    let root = RootRecord::generate().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let wallet = public_metadata_attempt(&root, AttemptKind::Duplicate, |attempt| {
        document.add_opened(&pin(), plain(), attempt).unwrap()
    })
    .into_parts()
    .0;
    let day = 20_000;
    assert_eq!(wallet.read_activity(None, day).unwrap().as_slice(), [1, 0]);
    let first = wallet.append_activity(None, 1, day, 1).unwrap();
    assert_eq!(first.len(), security_log::SEALED_BYTES);
    let second = wallet.append_activity(Some(&first), 3, day, 1).unwrap();
    let third = wallet.append_activity(Some(&second), 3, day, 1).unwrap();
    assert_eq!(third.len(), security_log::SEALED_BYTES);
    assert_eq!(
        wallet.read_activity(Some(&third), day).unwrap().as_slice(),
        [1, 2, 3, 0, 0, 0x4e, 0x20, 2, 1, 0, 0, 0x4e, 0x20, 1]
    );
    // 91 days later the rows are no longer shown, though the stored bytes are unchanged.
    assert_eq!(
        wallet
            .read_activity(Some(&third), day + 91)
            .unwrap()
            .as_slice(),
        [1, 0]
    );
    let mut tampered = third.clone();
    tampered[20] ^= 1;
    assert!(wallet.append_activity(Some(&tampered), 3, day, 1).is_err());
    assert!(wallet.read_activity(Some(&tampered), day).is_err());
    let other_pin = Passcode::from_digits(b"123456").unwrap();
    let other = public_metadata_attempt(&root, AttemptKind::Duplicate, |attempt| {
        document.add_opened(&other_pin, plain(), attempt).unwrap()
    })
    .into_parts()
    .0;
    assert!(other.read_activity(Some(&third), day).is_err());
}

#[test]
fn activity_hasher_erases_its_secret_state_on_drop() {
    fn requires_erasure<T: ZeroizeOnDrop>() {}
    requires_erasure::<sha2_secret::Sha256>();
}
