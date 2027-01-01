//! Which wallet PIR server the private products talk to.
//!
//! The config itself (pinned static source, dynamic server list, attestation,
//! explicit selection rules) is the shared `zakura-pir-config` profile; the
//! FRB adapter in `crate::api::pir_config` exposes it to Dart. This module
//! holds only the process's applied choice. That one base serves every
//! product, each client composing its own canonical route below it:
//!
//! ```text
//!   selected base ──▶ Enhance      <base>/enhance/v1
//!                 ├─▶ Status       <base>/status/v1
//!                 ├─▶ Transparent  <base>/transparent/v1
//!                 ├─▶ Receiver     <base>/receiver/v1
//!                 └─▶ Recovery     <base>/recovery-witness/v1
//! ```
//!
//! Dart chooses a compatible server at a sync boundary. Each product stays
//! on the applied origin for the session and fails closed without one.

pub(crate) mod health;
mod selection;
#[cfg(test)]
mod tests;

pub(crate) use selection::{
    client_origin, process_selection, selected_server_base, PirProduct, SelectedServer,
};
