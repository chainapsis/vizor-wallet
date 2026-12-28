//! A demo of the hardware-wallet key switch: a virtual Keystone, a phone wallet and
//! an in-process demo chain or a Zakura node, wired together with the key switch and
//! payments of the `key_switch` crate, which the app uses too. See `README.md` for the flow,
//! what is real and what is a stand-in, and how to bump each pin.

pub mod chain;
mod demo;
mod fountain;
pub mod keystone;
mod memory;
pub mod node;
mod parts;
pub mod phone;
pub mod qr;
pub mod session;
mod verify;

pub use demo::*;
