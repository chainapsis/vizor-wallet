//! Moving an account's balance from one shielded pool to another.
//!
//! - [`crossing`] names the pools a move goes between. A new pool starts there.
//! - [`one_step`] moves the whole balance at once, as an ordinary proposal.
//! - [`scheduled`] keeps the runs that move it in parts over time, and
//!   `send/scheduled_migration.rs` builds, proves and sends their transactions.
//! - [`wallet_ops`] is what a scheduled run reads and locks in the wallet, per
//!   source pool.

pub(crate) mod crossing;
pub(crate) mod one_step;
pub(crate) mod scheduled;
pub(super) mod wallet_ops;

pub(crate) use crossing::PoolCrossing;
