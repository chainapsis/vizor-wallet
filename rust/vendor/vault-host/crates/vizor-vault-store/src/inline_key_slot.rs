//! Inline ownership for the pinned, non-erasing account and signing key types.
//!
//! The closed set below contains only inline values, with no allocations,
//! references or other resources requiring destruction. `MaybeUninit` permits
//! erasing their storage without constructing a zero-valued live key. Re-audit
//! this ownership argument whenever the dependency representation changes.

use core::mem::{MaybeUninit, needs_drop};
use zeroize::Zeroize;

mod sealed {
    pub trait InlineKey {}

    // zakura-sapling-crypto 7.0.1-rc.3: extended metadata/chain code/diversifier key,
    // expanded ask/nsk/ovk are all inline. The signing key's
    // nested scalar and verification point also own no indirect resources.
    impl InlineKey for sapling::zip32::ExtendedSpendingKey {}
    impl InlineKey for sapling::keys::ExpandedSpendingKey {}

    // zakura-orchard 7.0.1-rc.3: SpendingKey is a Copy wrapper around [u8; 32]
    // with no Drop, so each use would otherwise leave an unerased copy.
    impl InlineKey for orchard::keys::SpendingKey {}

    // zip32 0.2.1 holds two inline [u8; 32] values and PhantomData.
    impl InlineKey for zip32::hardened_only::HardenedOnlyKey<vizor_vault_core::OrchardZip32> {}

    // zakura-orchard 7.0.1-rc.3 with backend-halo2: SpendAuthorizingKey wraps the
    // crate's redpallas SigningKey, an enum over the Copy zakura-reddsa 7.0.1-rc.3
    // (pallas-pasta) SigningKey. Its Fq scalar ([u64; 4]), Ep point (three Fp
    // [u64; 4] coordinates) and [u8; 32] encoding are inline, without Drop.
    impl InlineKey for orchard::keys::SpendAuthorizingKey {}

    // zakura-transparent 7.0.1-rc.3 AccountPrivKey wraps bip32 0.6.0
    // ExtendedPrivateKey<secp256k1 0.33.1 SecretKey>. Its secret scalar,
    // depth, parent fingerprint, child number and chain code are inline,
    // without allocations, references or nested destructors.
    impl InlineKey for transparent::keys::AccountPrivKey {}
}

// MaybeUninit suppresses nested destructors. A dependency adding one must fail
// compilation instead of silently bypassing its resource or cleanup contract.
const _: () = assert!(!needs_drop::<sapling::zip32::ExtendedSpendingKey>());
const _: () = assert!(!needs_drop::<sapling::keys::ExpandedSpendingKey>());
const _: () = assert!(!needs_drop::<orchard::keys::SpendingKey>());
const _: () = assert!(!needs_drop::<
    zip32::hardened_only::HardenedOnlyKey<vizor_vault_core::OrchardZip32>,
>());
const _: () = assert!(!needs_drop::<orchard::keys::SpendAuthorizingKey>());
const _: () = assert!(!needs_drop::<transparent::keys::AccountPrivKey>());

/// One initialized key, borrowed in place and erased before its storage retires.
/// Assignment of a replacement owner drops and erases the previous owner.
pub(crate) struct InlineKeySlot<T: sealed::InlineKey> {
    key: MaybeUninit<T>,
}

impl<T: sealed::InlineKey> InlineKeySlot<T> {
    pub(crate) fn new(key: T) -> Self {
        Self {
            key: MaybeUninit::new(key),
        }
    }

    pub(crate) fn as_ref(&self) -> &T {
        // SAFETY: new initializes the slot exactly once. There is no mutable
        // access or move-out; this borrow prevents exclusive Drop access until
        // it ends. Drop erases the slot only at retirement and never reads T
        // again. The sealed inline types own no resources that skipped Drop
        // could leak; the compile-time guards reject new nested destructors.
        unsafe { self.key.assume_init_ref() }
    }
}

impl<T: sealed::InlineKey> Drop for InlineKeySlot<T> {
    fn drop(&mut self) {
        self.key.zeroize();
        #[cfg(all(test, any(target_arch = "aarch64", target_arch = "x86_64")))]
        tests::observe_erasure(&self.key);
    }
}

#[cfg(all(test, any(target_arch = "aarch64", target_arch = "x86_64")))]
mod tests {
    use super::*;
    use core::{any::type_name, hint::black_box, mem::size_of};
    use std::cell::RefCell;

    #[derive(Debug, PartialEq, Eq)]
    struct Erasure {
        kind: &'static str,
        cleared: bool,
    }

    thread_local! {
        static ERASURES: RefCell<Option<Vec<Erasure>>> = const { RefCell::new(None) };
    }

    pub(super) fn observe_erasure<T>(key: &MaybeUninit<T>) {
        ERASURES.with_borrow_mut(|observations| {
            if let Some(observations) = observations {
                // SAFETY: Drop still owns this live, aligned slot exclusively;
                // its allocation remains readable and has no concurrent writer.
                // Observe architectural bytes only, never an erased T or freed
                // memory. The audited inline types need no skipped destructor.
                let bytes = unsafe {
                    crate::secret_memory::snapshot(key.as_ptr().cast::<u8>(), size_of::<T>())
                };
                observations.push(Erasure {
                    kind: type_name::<T>(),
                    cleared: bytes.iter().all(|byte| *byte == 0),
                });
            }
        });
    }

    fn observe<R>(f: impl FnOnce() -> R) -> (R, Vec<Erasure>) {
        ERASURES.with_borrow_mut(|observations| {
            assert!(observations.is_none());
            *observations = Some(Vec::new());
        });
        let result = f();
        let observations = ERASURES.with_borrow_mut(|observations| observations.take().unwrap());
        (result, observations)
    }

    fn expected<T>(count: usize) -> Vec<Erasure> {
        (0..count)
            .map(|_| Erasure {
                kind: type_name::<T>(),
                cleared: true,
            })
            .collect()
    }

    fn check_drop<T: sealed::InlineKey>(key: T) {
        let ((), observations) = observe(|| {
            let slot = InlineKeySlot::new(key);
            black_box(slot.as_ref());
        });
        assert_eq!(observations, expected::<T>(1));
    }

    fn check_error<T: sealed::InlineKey>(key: T) {
        fn fail<T: sealed::InlineKey>(key: T) -> Result<(), ()> {
            let slot = InlineKeySlot::new(key);
            black_box(slot.as_ref());
            Err(())?;
            Ok(())
        }
        let (result, observations) = observe(|| fail(key));
        assert_eq!(result, Err(()));
        assert_eq!(observations, expected::<T>(1));
    }

    fn check_replacement<T: sealed::InlineKey>(first: T, second: T) {
        let ((), observations) = observe(|| {
            let mut slot = InlineKeySlot::new(first);
            black_box(slot.as_ref());
            slot = InlineKeySlot::new(second);
            ERASURES.with_borrow(|observations| {
                assert_eq!(observations.as_ref().unwrap(), &expected::<T>(1));
            });
            black_box(slot.as_ref());
        });
        assert_eq!(observations, expected::<T>(2));
    }

    fn extended(byte: u8) -> sapling::zip32::ExtendedSpendingKey {
        sapling::zip32::ExtendedSpendingKey::master(&[byte; 32])
    }

    fn expanded(byte: u8) -> sapling::keys::ExpandedSpendingKey {
        sapling::keys::ExpandedSpendingKey::from_spending_key(&[byte; 32])
    }

    fn orchard_spending(byte: u8) -> orchard::keys::SpendingKey {
        orchard::keys::SpendingKey::from_bytes([byte; 32])
            .into_option()
            .unwrap()
    }

    fn orchard_authorizing(byte: u8) -> orchard::keys::SpendAuthorizingKey {
        orchard::keys::SpendAuthorizingKey::from(&orchard_spending(byte))
    }

    #[test]
    fn orchard_path_erases_all_chain_codes_and_spending_keys() {
        type Node = zip32::hardened_only::HardenedOnlyKey<vizor_vault_core::OrchardZip32>;
        let ((), observed) = observe(|| {
            drop(
                crate::derive_spending_key(
                    vizor_vault_core::NetworkId::Mainnet,
                    vizor_vault_core::VaultAccountIndex::SELECTED,
                    &[0x75; 64],
                )
                .unwrap(),
            );
        });
        assert_eq!(
            observed
                .iter()
                .filter(|item| item.kind == type_name::<Node>())
                .count(),
            4
        );
        assert_eq!(
            observed
                .iter()
                .filter(|item| item.kind == type_name::<orchard::keys::SpendingKey>())
                .count(),
            4
        );
        assert!(observed.iter().all(|item| item.cleared));
        check_error(Node::master(&[&[0x33; 64]]));
    }

    fn public_material() -> crate::native_vault::VaultMaterial {
        let mut words = [0; crate::native_vault::WORD_COUNT];
        words[23] = 102;
        crate::native_vault::VaultDraft::restore_for_network(
            &words,
            vizor_vault_core::NetworkId::Testnet,
        )
        .unwrap()
        .complete_restore()
        .unwrap()
    }

    #[test]
    fn transparent_account_key_is_erased_after_fresh_identity_derivation() {
        let (result, observations) = observe(|| {
            crate::native_vault::FreshVaultSigningContext::from_material(public_material(), None)
        });
        assert!(result.is_ok());
        let transparent = observations
            .into_iter()
            .filter(|entry| entry.kind == type_name::<transparent::keys::AccountPrivKey>())
            .collect::<Vec<_>>();
        assert_eq!(
            transparent,
            expected::<transparent::keys::AccountPrivKey>(1)
        );
    }

    #[test]
    fn transparent_account_key_is_erased_on_child_binding_failure() {
        let mut context =
            crate::native_vault::FreshVaultSigningContext::from_material(public_material(), None)
                .unwrap();
        let children =
            std::collections::BTreeSet::from([crate::transparent_inputs::TransparentChildId {
                scope: vizor_vault_core::transparent_inputs::TransparentInputScope::External,
                child_index: 0,
                pubkey: [0; 33],
            }]);
        let (result, observations) =
            observe(|| context.prepare_signing_keys(children, std::collections::BTreeSet::new()));
        assert!(result.is_err());
        let transparent = observations
            .into_iter()
            .filter(|entry| entry.kind == type_name::<transparent::keys::AccountPrivKey>())
            .collect::<Vec<_>>();
        assert_eq!(
            transparent,
            expected::<transparent::keys::AccountPrivKey>(1)
        );
    }

    fn transparent_account(byte: u8) -> transparent::keys::AccountPrivKey {
        transparent::keys::AccountPrivKey::from_seed(
            &crate::network_params(vizor_vault_core::NetworkId::Testnet),
            &[byte; 32],
            zip32::AccountId::ZERO,
        )
        .unwrap()
    }

    #[test]
    fn drop_erases_every_inline_signing_key_type() {
        check_drop(extended(0x42));
        check_drop(expanded(0x42));
        check_drop(orchard_spending(0x42));
        check_drop(orchard_authorizing(0x42));
        check_drop(transparent_account(0x42));
    }

    #[test]
    fn early_error_erases_every_inline_signing_key_type() {
        check_error(extended(0x42));
        check_error(expanded(0x42));
        check_error(orchard_spending(0x42));
        check_error(orchard_authorizing(0x42));
        check_error(transparent_account(0x42));
    }

    #[test]
    fn replacement_erases_each_previous_slot_before_retirement() {
        check_replacement(extended(0x42), extended(0x43));
        check_replacement(expanded(0x42), expanded(0x43));
        check_replacement(orchard_spending(0x42), orchard_spending(0x43));
        check_replacement(orchard_authorizing(0x42), orchard_authorizing(0x43));
        check_replacement(transparent_account(0x42), transparent_account(0x43));
    }
}
