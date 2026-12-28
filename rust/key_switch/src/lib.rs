//! The hardware wallet key switch, and payments after it.
//!
//! A key switch moves an account's notes from its old addresses to new ones, which commit to
//! a Bonsai public key. From then on a Bonsai signature approves each payment, which a
//! Keystone can make in seconds, and nothing on chain tells a hardware wallet from a software
//! one. [`build`] is the wallet's side of both, [`device`] holds the keys and approves, and
//! `docs/key-switch.md` has the whole flow.

pub mod build;
pub mod circuits;
pub mod config;
pub mod device;
pub mod tx;
pub mod wire;
