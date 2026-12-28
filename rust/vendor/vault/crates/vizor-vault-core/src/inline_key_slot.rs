//! Erasing storage shared by the Sapling proof key and the Bonsai account key.
//! Both are inline values without references, allocations or nested destructors.
//! Re-audit their layouts whenever a pinned dependency changes.

use core::mem::{MaybeUninit, needs_drop};
use transparent::keys::AccountPrivKey;
use zeroize::Zeroize;

// The only constructors are for these audited layouts. MaybeUninit skips
// destructors, so a dependency adding one must fail compilation.
const _: () = assert!(!needs_drop::<sapling::ProofGenerationKey>());
const _: () = assert!(!needs_drop::<AccountPrivKey>());

pub(crate) struct InlineKeySlot<T> {
    key: MaybeUninit<T>,
}

/// A transparent account key may fail to derive. Borrow only the result of
/// writing it in place, and erase the slot even if it was never initialized.
impl InlineKeySlot<AccountPrivKey> {
    pub(crate) fn empty() -> Self {
        Self {
            key: MaybeUninit::uninit(),
        }
    }

    pub(crate) fn write(&mut self, key: AccountPrivKey) -> &AccountPrivKey {
        self.key.write(key)
    }
}

impl<T> Drop for InlineKeySlot<T> {
    fn drop(&mut self) {
        self.key.zeroize();
        #[cfg(test)]
        tests::observe_erasure(&self.key);
    }
}

/// Only the Sapling slot supports a later read. Its constructor always
/// initializes the key, and it has no empty constructor or write method.
pub(crate) type SaplingKeySlot = InlineKeySlot<sapling::ProofGenerationKey>;

impl SaplingKeySlot {
    pub(crate) fn new(key: sapling::ProofGenerationKey) -> Self {
        Self {
            key: MaybeUninit::new(key),
        }
    }

    #[allow(unsafe_code)]
    pub(crate) fn as_ref(&self) -> &sapling::ProofGenerationKey {
        // SAFETY: new initializes the slot exactly once. There is no mutable
        // access or move-out; this borrow prevents exclusive Drop access until
        // it ends. Drop erases the slot only at retirement and never reads T
        // again. The inline proof key owns no resources that skipped Drop
        // could leak; the compile-time guard rejects new nested destructors.
        unsafe { self.key.assume_init_ref() }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use core::{any::type_name, hint::black_box};
    use std::cell::RefCell;

    type Erasure = &'static str;

    thread_local! {
        static ERASURES: RefCell<Option<Vec<Erasure>>> = const { RefCell::new(None) };
    }

    pub(super) fn observe_erasure<T>(_key: &MaybeUninit<T>) {
        ERASURES.with_borrow_mut(|observations| {
            if let Some(observations) = observations {
                #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
                {
                    // SAFETY: Drop still owns the live, aligned slot exclusively.
                    // Observe only the bytes after zeroization, never an erased T.
                    let bytes = unsafe {
                        crate::secret_memory::snapshot(_key.as_ptr().cast::<u8>(), size_of::<T>())
                    };
                    assert!(bytes.iter().all(|byte| *byte == 0));
                }
                observations.push(type_name::<T>());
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
        vec![type_name::<T>(); count]
    }

    pub(crate) fn count_erasures<T, R>(run: impl FnOnce() -> R) -> (R, usize) {
        let (result, observed) = observe(run);
        assert!(observed.iter().all(|kind| *kind == type_name::<T>()));
        (result, observed.len())
    }

    fn check_drop(key: sapling::ProofGenerationKey) {
        let ((), observations) = observe(|| {
            let slot = SaplingKeySlot::new(key);
            black_box(slot.as_ref());
        });
        assert_eq!(observations, expected::<sapling::ProofGenerationKey>(1));
    }

    fn check_error(key: sapling::ProofGenerationKey) {
        fn fail(key: sapling::ProofGenerationKey) -> Result<(), ()> {
            let slot = SaplingKeySlot::new(key);
            black_box(slot.as_ref());
            Err(())?;
            Ok(())
        }
        let (result, observations) = observe(|| fail(key));
        assert_eq!(result, Err(()));
        assert_eq!(observations, expected::<sapling::ProofGenerationKey>(1));
    }

    fn check_replacement(first: sapling::ProofGenerationKey, second: sapling::ProofGenerationKey) {
        let ((), observations) = observe(|| {
            let mut slot = SaplingKeySlot::new(first);
            black_box(slot.as_ref());
            slot = SaplingKeySlot::new(second);
            ERASURES.with_borrow(|observations| {
                assert_eq!(
                    observations.as_ref().unwrap(),
                    &expected::<sapling::ProofGenerationKey>(1)
                );
            });
            black_box(slot.as_ref());
        });
        assert_eq!(observations, expected::<sapling::ProofGenerationKey>(2));
    }

    fn proof_key(byte: u8) -> sapling::ProofGenerationKey {
        use pasta_curves::group::ff::PrimeField;
        let vizor_vault_protocol::Message::AccountExport(export) =
            vizor_vault_protocol::Message::decode_for_kind(
                vizor_vault_protocol::MessageKind::Account,
                &crate::current_account::encoded(include_bytes!(
                    "../../../fixtures/native-vault-v2/mainnet/mainnet-account-export.pb"
                )),
            )
            .unwrap()
        else {
            panic!("synthetic fixture must be an account export")
        };
        let account = crate::AccountContext::from_account_export(&export).unwrap();
        let mut nsk = [0; 32];
        nsk[0] = byte;
        sapling::ProofGenerationKey {
            ak: account.sapling_dfvk().fvk().vk.ak.clone(),
            nsk: Option::from(<_ as PrimeField>::from_repr(nsk)).unwrap(),
        }
    }

    #[test]
    fn drop_erases_inline_proof_key() {
        check_drop(proof_key(0x42));
    }

    #[test]
    fn early_error_erases_inline_proof_key() {
        check_error(proof_key(0x42));
    }

    #[test]
    fn replacement_erases_each_previous_slot_before_retirement() {
        check_replacement(proof_key(0x42), proof_key(0x43));
    }
}
