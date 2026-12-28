//! Synthetic-only, thread-local observation before watched allocations are freed.

use std::{
    alloc::{GlobalAlloc, Layout, System},
    cell::RefCell,
    ops::{Deref, DerefMut},
};

use serde::{Deserialize, Serialize};
use serde_with::{DeserializeAs, SerializeAs};
use zeroize::{Zeroize, Zeroizing};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Kind {
    Signature,
    Postcard,
    PreparedPqAddress,
    Quiz,
}

#[derive(Clone, Copy)]
struct Watched {
    address: usize,
    length: usize,
    kind: Kind,
    cleared: Option<bool>,
}

const EMPTY: Watched = Watched {
    address: 0,
    length: 0,
    kind: Kind::Signature,
    cleared: None,
};

struct State {
    active: bool,
    fail_entropy: bool,
    watched: [Watched; 32],
    count: usize,
}

thread_local! {
    static STATE: RefCell<State> = const { RefCell::new(State {
        active: false, fail_entropy: false, watched: [EMPTY; 32], count: 0,
    }) };
}

struct ObservedAllocator;

// SAFETY: Allocation ownership and layout are delegated unchanged to System.
// The observer never allocates and reads only registered, initialized byte
// slices while their allocation is still live and exclusively being freed.
unsafe impl GlobalAlloc for ObservedAllocator {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        // SAFETY: The caller supplies GlobalAlloc's valid allocation layout.
        unsafe { System.alloc(layout) }
    }

    unsafe fn dealloc(&self, pointer: *mut u8, layout: Layout) {
        let _ = STATE.try_with(|state| {
            if let Ok(mut state) = state.try_borrow_mut()
                && state.active
            {
                for entry in &mut state.watched {
                    if entry.address == pointer as usize && entry.cleared.is_none() {
                        // SAFETY: watch() registered a fully initialized slice;
                        // its owner has not reallocated or moved out its bytes.
                        // System has not freed this allocation yet. The layout
                        // check bounds the read and dealloc has exclusive access.
                        entry.cleared = Some(
                            entry.length <= layout.size()
                                && unsafe {
                                    std::slice::from_raw_parts(pointer, entry.length)
                                        .iter()
                                        .all(|byte| *byte == 0)
                                },
                        );
                    }
                }
            }
        });
        // SAFETY: This is the original pointer/layout pair, freed exactly once.
        unsafe { System.dealloc(pointer, layout) }
    }
}

#[global_allocator]
static ALLOCATOR: ObservedAllocator = ObservedAllocator;

pub(crate) fn watch(kind: Kind, bytes: &[u8]) {
    STATE.with(|state| {
        let mut state = state.borrow_mut();
        if state.active {
            let index = state.count;
            assert!(
                index < state.watched.len(),
                "too many synthetic buffer observations"
            );
            state.watched[index] = Watched {
                address: bytes.as_ptr() as usize,
                length: bytes.len(),
                kind,
                cleared: None,
            };
            state.count += 1;
        }
    });
}

pub(crate) struct Probe;

impl Probe {
    pub(crate) fn begin(fail_entropy: bool) -> Self {
        STATE.with(|state| {
            let mut state = state.borrow_mut();
            assert!(!state.active, "nested synthetic buffer probe");
            state.active = true;
            state.fail_entropy = fail_entropy;
            state.count = 0;
            state.watched.fill(EMPTY);
        });
        Self
    }

    pub(crate) fn finish(self) -> Snapshot {
        STATE.with(|state| {
            let state = state.borrow();
            Snapshot(state.watched, state.count)
        })
    }
}

impl Drop for Probe {
    fn drop(&mut self) {
        STATE.with(|state| state.borrow_mut().active = false);
    }
}

pub(crate) struct Snapshot([Watched; 32], usize);

impl Snapshot {
    pub(crate) fn assert_cleared(&self, kind: Kind, count: usize) {
        let entries: Vec<_> = self.0[..self.1]
            .iter()
            .filter(|entry| entry.kind == kind)
            .collect();
        assert_eq!(entries.len(), count, "{kind:?} owner observation count");
        assert!(
            entries.iter().all(|entry| entry.cleared == Some(true)),
            "{kind:?} bytes were not cleared before release"
        );
    }
}

pub(crate) trait SignatureBytes {
    fn bytes(&self) -> &[u8];
}

impl SignatureBytes for Vec<u8> {
    fn bytes(&self) -> &[u8] {
        self
    }
}

impl SignatureBytes for Zeroizing<Vec<u8>> {
    fn bytes(&self) -> &[u8] {
        self
    }
}

pub(crate) struct SignatureOwner;

impl<'de, V: Deserialize<'de> + SignatureBytes> DeserializeAs<'de, V> for SignatureOwner {
    fn deserialize_as<D: serde::Deserializer<'de>>(deserializer: D) -> Result<V, D::Error> {
        let value = V::deserialize(deserializer)?;
        watch(Kind::Signature, value.bytes());
        Ok(value)
    }
}

impl<V: Serialize> SerializeAs<V> for SignatureOwner {
    fn serialize_as<S: serde::Serializer>(value: &V, serializer: S) -> Result<S::Ok, S::Error> {
        value.serialize(serializer)
    }
}

#[derive(Default)]
pub(crate) struct QuizRandomBytes([u8; 2]);

impl Deref for QuizRandomBytes {
    type Target = [u8; 2];
    fn deref(&self) -> &Self::Target {
        &self.0
    }
}

impl DerefMut for QuizRandomBytes {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.0
    }
}

impl Zeroize for QuizRandomBytes {
    fn zeroize(&mut self) {
        self.0.zeroize();
        STATE.with(|state| {
            let mut state = state.borrow_mut();
            if state.active {
                let index = state.count;
                state.watched[index] = Watched {
                    kind: Kind::Quiz,
                    cleared: Some(self.0 == [0; 2]),
                    ..EMPTY
                };
                state.count += 1;
            }
        });
    }
}

pub(crate) fn fill_quiz(bytes: &mut [u8]) -> Option<Result<(), crate::native_vault::VaultError>> {
    STATE.with(|state| {
        let state = state.borrow();
        if !state.active {
            return None;
        }
        bytes.copy_from_slice(&[0x12, 0x34]);
        Some(if state.fail_entropy {
            Err(crate::native_vault::VaultError::EntropyUnavailable)
        } else {
            Ok(())
        })
    })
}
