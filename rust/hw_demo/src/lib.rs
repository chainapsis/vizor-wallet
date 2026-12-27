//! A demo of the hardware-wallet key switch: a virtual Keystone, a phone wallet and
//! an in-process demo chain or a Zakura node, wired together with the real key switch and
//! JoinSplit circuits from the demo orchard branch. See `README.md` for the flow,
//! what is real and what is a stand-in, and how to bump each pin.
//!
//! Without the `std` feature the crate is only what a Keystone links: the device,
//! the wire format, transactions and the working values. That build checks and
//! shows requests and signs payments, and refuses a key switch, which needs the
//! prover.

#![cfg_attr(not(feature = "std"), no_std)]

extern crate alloc;

pub mod config;
pub mod device;
pub mod tx;
pub mod wire;

#[cfg(feature = "std")]
pub mod chain;
#[cfg(feature = "std")]
pub mod circuits;
#[cfg(feature = "std")]
mod demo;
#[cfg(feature = "std")]
mod fountain;
#[cfg(feature = "std")]
mod memory;
#[cfg(feature = "std")]
pub mod node;
#[cfg(feature = "std")]
pub mod phone;
#[cfg(feature = "std")]
pub mod qr;
#[cfg(feature = "std")]
pub mod session;

#[cfg(feature = "std")]
pub use demo::*;
pub use tx::zec;
