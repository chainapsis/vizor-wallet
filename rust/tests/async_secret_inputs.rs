//! Observe synthetic input allocations immediately before their matching free.
//! This dedicated test binary keeps the allocator probe out of the app/library.
use std::alloc::{GlobalAlloc, Layout, System};
use std::future::Future;
use std::ptr;
use std::sync::atomic::{AtomicPtr, AtomicUsize, Ordering};
use std::task::{Context, Poll, Waker};

use rust_lib_zcash_wallet::api::{secret, sync, vault, vault_batch, voting, wallet};
use rust_lib_zcash_wallet::wallet::vault::qr_transport::VaultRequestQrProfile;

struct ObservingAllocator;

#[global_allocator]
static ALLOCATOR: ObservingAllocator = ObservingAllocator;
static WATCHED: AtomicPtr<u8> = AtomicPtr::new(ptr::null_mut());
static INITIALIZED_LEN: AtomicUsize = AtomicUsize::new(0);
// 0: no free observed; 1: erased; 2: still contains nonzero bytes.
static OBSERVED: AtomicUsize = AtomicUsize::new(0);

// SAFETY: Allocation and release delegate to System with the original layout.
// The observer neither changes allocation ownership nor allocates recursively.
unsafe impl GlobalAlloc for ObservingAllocator {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        // SAFETY: Forward the caller's valid allocation layout unchanged.
        unsafe { System.alloc(layout) }
    }

    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        if WATCHED
            .compare_exchange(ptr, ptr::null_mut(), Ordering::SeqCst, Ordering::SeqCst)
            .is_ok()
        {
            let len = INITIALIZED_LEN.load(Ordering::SeqCst);
            // SAFETY: `watch` records only initialized bytes of a live allocation.
            // It stays owned by the tested input until this matching free. Read
            // before freeing, only within its original initialized length; u8
            // alignment is 1. The dedicated test never concurrently mutates it.
            let erased = len <= layout.size()
                && unsafe { std::slice::from_raw_parts(ptr, len) }
                    .iter()
                    .all(|byte| *byte == 0);
            OBSERVED.store(if erased { 1 } else { 2 }, Ordering::SeqCst);
        }
        // SAFETY: Release this still-live System allocation exactly once using
        // the original pointer and layout supplied by its owner.
        unsafe { System.dealloc(ptr, layout) }
    }
}

fn watch(bytes: &[u8]) {
    assert!(!bytes.is_empty());
    assert!(bytes.iter().any(|byte| *byte != 0));
    assert!(WATCHED.load(Ordering::SeqCst).is_null());
    OBSERVED.store(0, Ordering::SeqCst);
    INITIALIZED_LEN.store(bytes.len(), Ordering::SeqCst);
    WATCHED.store(bytes.as_ptr().cast_mut(), Ordering::SeqCst);
}

fn assert_erased() {
    assert!(
        WATCHED.load(Ordering::SeqCst).is_null(),
        "input was not freed"
    );
    assert_eq!(OBSERVED.load(Ordering::SeqCst), 1, "input was not erased");
}

fn check_future<T, E>(future: impl Future<Output = Result<T, E>>, poll: bool) {
    let mut future = Box::pin(future);
    assert_eq!(OBSERVED.load(Ordering::SeqCst), 0);
    if poll {
        let mut context = Context::from_waker(Waker::noop());
        assert!(matches!(
            future.as_mut().poll(&mut context),
            Poll::Ready(Err(_))
        ));
    }
    drop(future);
    assert_erased();
}

fn hotkey() -> Vec<u8> {
    let bytes = vec![9; 64];
    watch(&bytes);
    bytes
}

fn password() -> String {
    let password = "synthetic-password".to_owned();
    watch(password.as_bytes());
    password
}

fn round_context(db_path: &str) -> voting::ApiVotingRoundContext {
    voting::ApiVotingRoundContext {
        db_path: db_path.to_owned(),
        lightwalletd_url: "http://127.0.0.1:1".to_owned(),
        network: "invalid-network".to_owned(),
        round_params: zcash_voting::wire::VotingRoundParams {
            vote_round_id: String::new(),
            snapshot_height: 0,
            ea_pk: Vec::new(),
            nc_root: Vec::new(),
            nullifier_imt_root: Vec::new(),
        },
        round_name: String::new(),
        session_json: None,
        account_uuid: String::new(),
        max_real_notes_per_bundle: None,
        pir_layout: zcash_voting::wire::PirLayout {
            pir_depth: 19,
            tier0_layers: 12,
            tier1_layers: 7,
            poly_len: 4096,
        },
    }
}

#[test]
fn unpolled_and_rejected_api_inputs_are_erased_before_free() {
    // Calibration: the original pattern really does release an unpolled input
    // without executing its body's Zeroizing constructor.
    async fn original_pattern(raw: Vec<u8>) {
        let _protected = zeroize::Zeroizing::new(raw);
    }
    let raw = vec![9; 64];
    watch(&raw);
    drop(original_pattern(raw));
    assert_eq!(OBSERVED.load(Ordering::SeqCst), 2);

    // The generated prepare step guards each input before the queued closure.
    let queued_hotkey = zeroize::Zeroizing::new(hotkey());
    let queued = move || async move { drop(queued_hotkey) };
    drop(queued);
    assert_erased();
    let queued_password = zeroize::Zeroizing::new(password());
    let queued = move || async move { drop(queued_password) };
    drop(queued);
    assert_erased();

    // Once polled, a pending task still retires its owner on cancellation.
    let pending_input = zeroize::Zeroizing::new(hotkey());
    let mut pending = Box::pin(async move {
        let _input = pending_input;
        std::future::pending::<()>().await;
    });
    let mut context = Context::from_waker(Waker::noop());
    assert!(pending.as_mut().poll(&mut context).is_pending());
    assert_eq!(OBSERVED.load(Ordering::SeqCst), 0);
    drop(pending);
    assert_erased();

    let dir = tempfile::tempdir().unwrap();
    let db_path = dir.path().join("must-not-be-opened.sqlite");
    let db_path = db_path.to_str().unwrap();
    for poll in [false, true] {
        check_future(
            voting::precompute_delegation_proof(round_context(db_path), Vec::new(), hotkey(), 0),
            poll,
        );
        check_future(
            voting::build_keystone_delegation_requests(round_context(db_path), hotkey(), vec![0]),
            poll,
        );
        check_future(
            voting::recover_rejected_ledger_delegation(
                round_context(db_path),
                hotkey(),
                0,
                vec![1; 32],
            ),
            poll,
        );
        check_future(
            sync::complete_orchard_migration_denominations_pczt(
                db_path.to_owned(),
                String::new(),
                "invalid-network".to_owned(),
                String::new(),
                String::new(),
                Vec::new(),
                password(),
                String::new(),
                Vec::new(),
            ),
            poll,
        );
        check_future(
            sync::complete_orchard_migration_single_qr_pczt(
                db_path.to_owned(),
                String::new(),
                "invalid-network".to_owned(),
                String::new(),
                String::new(),
                Vec::new(),
                password(),
                String::new(),
            ),
            poll,
        );
    }
    // PQ normal handlers guard decoded inputs before queueing too; API errors
    // must erase both optional inputs, including one not selected for use.
    for use_password in [false, true] {
        let (mnemonic, credential) = if use_password {
            (None, Some(password()))
        } else {
            (Some(hotkey()), None)
        };
        assert!(sync::refresh_bonsai_account(
            db_path.into(),
            "invalid-network".into(),
            String::new(),
            String::new(),
            mnemonic,
            credential
        )
        .is_err());
        assert_erased();
    }
    assert!(wallet::get_bonsai_receive_address(
        db_path.into(),
        "invalid-network".into(),
        String::new(),
        Some(hotkey())
    )
    .is_err());
    assert_erased();
    assert!(sync::execute_consolidation_batch(
        db_path.into(),
        String::new(),
        "invalid-network".into(),
        String::new(),
        hotkey(),
        0,
        None,
        Some(vec!["reviewed".into()]),
    )
    .is_err());
    assert_erased();
    assert!(
        sync::execute_consolidation_batch_with_macos_stored_mnemonic(
            db_path.into(),
            String::new(),
            "invalid-network".into(),
            String::new(),
            password(),
            0,
            None,
            Some(vec!["reviewed".into()]),
        )
        .is_err()
    );
    assert_erased();
    let invalid_salt = || String::from("!");
    assert!(secret::encrypt_secret_payload(hotkey(), String::new(), invalid_salt()).is_err());
    assert_erased();
    assert!(secret::encrypt_secret_payload(vec![1], password(), invalid_salt()).is_err());
    assert_erased();
    assert!(secret::decrypt_secret_payload(String::new(), password(), invalid_salt()).is_err());
    assert_erased();
    assert!(secret::derive_secret_password_verifier(password(), invalid_salt()).is_err());
    assert_erased();
    assert!(sync::execute_proposal(
        db_path.into(),
        String::new(),
        0,
        String::new(),
        hotkey(),
        None,
        None
    )
    .is_err());
    assert_erased();
    assert!(sync::execute_proposal_with_macos_stored_mnemonic(
        db_path.into(),
        String::new(),
        0,
        String::new(),
        password(),
        None,
        None
    )
    .is_err());
    assert_erased();
    let transport = vault_batch::vault_round_transport(
        include_bytes!("../src/wallet/vault/fixtures/independent/request.pb").to_vec(),
        VaultRequestQrProfile::Mobile,
    )
    .unwrap();
    transport.cancel().unwrap();
    assert!(transport.receive_response_frame(hotkey()).is_err());
    assert_erased();

    // The allocator probe is process-global. Check all Vault inputs serially,
    // including rejection before account decoding or session lookup.
    let invalid = || String::from("invalid-network");
    assert!(vault::validate_vault_account_export(hotkey(), "test".into()).is_err());
    assert_erased();
    assert!(vault::receive_vault_account_frame(String::new(), hotkey()).is_err());
    assert_erased();
    assert!(
        vault::import_vault_account(db_path.into(), invalid(), String::new(), hotkey(), 1).is_err()
    );
    assert_erased();
    assert!(vault::find_existing_vault_account(db_path.into(), invalid(), hotkey()).is_err());
    assert_erased();
    assert!(vault::vault_account_quantum_safe_keys(db_path.into(), invalid(), hotkey()).is_err());
    assert_erased();
    assert!(vault::add_vault_account_quantum_safe_keys(
        String::new(),
        db_path.into(),
        invalid(),
        hotkey()
    )
    .is_err());
    assert_erased();
    assert!(!std::path::Path::new(db_path).exists());
}

/// A bare codegen run must fail the normal Cargo test lane rather than silently
/// remove the queue guards. The authoritative wrapper also checks these shapes.
#[test]
fn generated_bridge_keeps_primitive_inputs_guarded_before_queueing() {
    vizor_rust_bridge_guard::check(include_str!("../src/frb_generated.rs")).unwrap();
}
