//! Single-owner Vault signing for ordinary and Quantum-Safe proposals.
use super::{
    sync::{
        api_broadcast_notices, parse_network_and_migrate, ApiWalletError, BroadcastNotice,
        StoreAndBroadcastPcztsResult,
    },
    vault_batch::VaultRoundTransport,
};
use crate::wallet::failure::WalletFailure;
use crate::wallet::{
    sync::vault_send::{deposit, Migration, Payment},
    vault::qr_transport::VaultRequestQrProfile,
};
use tokio::sync::Mutex;
use zeroize::Zeroizing;

#[flutter_rust_bridge::frb(opaque)]
pub struct VaultPayment {
    // Short synchronous operations take this before inner. Cancellation
    // waits here, never on the async owner held through a network send.
    preparation: std::sync::Mutex<()>,
    inner: Mutex<Option<Payment>>,
    profile: VaultRequestQrProfile,
}

/// An immutable presentation of the current request. Only the payment
/// retains the originals, accepted responses and proposal reservation.
#[flutter_rust_bridge::frb(non_opaque)]
pub struct VaultRoundPlan {
    pub round_number: u32,
    pub round_count: u32,
    pub original_count: u32,
    pub transport: VaultRoundTransport,
}

/// A transaction the payment will broadcast, known before signing.
#[flutter_rust_bridge::frb(non_opaque)]
pub struct VaultPreparedTransaction {
    pub txid: String,
    pub expiry_height: u32,
}

/// Whether a swap or Pay intent's Vault deposit may be signed. Rust decides
/// from the wallet database and the chain; see [`vault_deposit_attempt`].
#[flutter_rust_bridge::frb(non_opaque)]
pub enum VaultDepositAttemptState {
    /// No open attempt: the deposit may be signed.
    Closed,
    /// The deposit may be on the network and is not settled yet.
    Pending,
    /// A broadcast result for the intent to record, then acknowledge with
    /// [`acknowledge_vault_deposit`].
    Result,
}

#[flutter_rust_bridge::frb(non_opaque)]
pub struct VaultDepositAttempt {
    pub state: VaultDepositAttemptState,
    /// The deposit transaction, unless the attempt is closed.
    pub txid: Option<String>,
    /// For a result: the broadcast status, message and notices.
    pub status: Option<String>,
    pub message: Option<String>,
    pub notices: Vec<BroadcastNotice>,
}

/// Decides whether the Vault deposit of swap intent `intent_id` may be signed.
/// An open attempt is settled first: mined, it becomes a result; expired on
/// the chain `lightwalletd_url` serves now, it closes and releases its
/// reservation; otherwise it stays pending.
pub async fn vault_deposit_attempt(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    intent_id: String,
) -> Result<VaultDepositAttempt, String> {
    let network = parse_network_and_migrate(&db_path, &network)?;
    Ok(
        match deposit::attempt(&db_path, &lightwalletd_url, network, &intent_id).await? {
            deposit::Attempt::Closed => VaultDepositAttempt {
                state: VaultDepositAttemptState::Closed,
                txid: None,
                status: None,
                message: None,
                notices: Vec::new(),
            },
            deposit::Attempt::Pending { txid } => VaultDepositAttempt {
                state: VaultDepositAttemptState::Pending,
                txid: Some(txid),
                status: None,
                message: None,
                notices: Vec::new(),
            },
            deposit::Attempt::Result(result) => VaultDepositAttempt {
                state: VaultDepositAttemptState::Result,
                txid: Some(result.txid),
                status: Some(result.status),
                message: result.message,
                notices: api_broadcast_notices(result.notices),
            },
        },
    )
}

/// Marks the deposit result recorded while retaining the order guard.
pub fn acknowledge_vault_deposit(
    db_path: String,
    network: String,
    intent_id: String,
    expected_txid: String,
) -> Result<(), String> {
    let network = parse_network_and_migrate(&db_path, &network)?;
    deposit::acknowledge(&db_path, network, &intent_id, &expected_txid)
}

const BUSY: &str = "Vault payment is busy";
const CLOSED: &str = "Vault payment is closed";

pub async fn prepare_vault_payment(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    proposal_id: u64,
    send_flow_id: String,
    qr_profile: VaultRequestQrProfile,
    deposit_intent_id: Option<String>,
) -> Result<VaultPayment, String> {
    let mut payment = Payment::prepare(
        db_path,
        &lightwalletd_url,
        &network,
        account_uuid,
        proposal_id,
        send_flow_id,
        qr_profile,
    )
    .await?;
    if let Some(intent_id) = deposit_intent_id {
        payment.bind_deposit(intent_id)?;
    }
    Ok(VaultPayment {
        preparation: std::sync::Mutex::new(()),
        inner: Mutex::new(Some(payment)),
        profile: qr_profile,
    })
}

/// Builds the one Immediate Ironwood migration transaction for the approved
/// plan and hands it to Vault as an ordinary round. Proofs start now; the
/// signed migration is sent with [`VaultPayment::complete_migration`].
pub fn prepare_vault_immediate_migration(
    db_path: String,
    network: String,
    account_uuid: String,
    approved_total_input_zatoshi: u64,
    approved_fee_zatoshi: u64,
    approved_migrated_zatoshi: u64,
    approved_input_note_count: u32,
    qr_profile: VaultRequestQrProfile,
) -> Result<VaultPayment, String> {
    let network = super::sync::parse_network_and_migrate(&db_path, &network)?;
    let migration = Migration::prepare_immediate(
        db_path,
        network,
        account_uuid,
        crate::wallet::sync::OrchardMigrationImmediatePlan {
            total_input_zatoshi: approved_total_input_zatoshi,
            fee_zatoshi: approved_fee_zatoshi,
            migrated_zatoshi: approved_migrated_zatoshi,
            input_note_count: approved_input_note_count,
        },
        qr_profile,
    )?;
    Ok(VaultPayment {
        preparation: std::sync::Mutex::new(()),
        inner: Mutex::new(Some(Payment::Migration(migration))),
        profile: qr_profile,
    })
}

impl VaultPayment {
    /// Sends a signed Immediate migration once its proofs are ready.
    pub async fn complete_migration(
        &self,
        lightwalletd_url: String,
    ) -> Result<super::sync::IronwoodMigrationResult, String> {
        let mut owner = self.inner.try_lock().map_err(|_| BUSY)?;
        let Some(Payment::Migration(migration)) = owner.as_ref() else {
            return Err("Not a Vault migration".into());
        };
        let r = migration.complete(&lightwalletd_url).await?;
        owner.take();
        Ok(super::sync::IronwoodMigrationResult {
            txids: r.txids,
            status: r.status,
            broadcasted_count: r.broadcasted_count,
            total_count: r.total_count,
            message: r.message,
            fee_zatoshi: r.fee_zatoshi,
            migrated_zatoshi: r.migrated_zatoshi,
        })
    }

    /// The Immediate migration request this payment signs, for its proof
    /// status (`get_keystone_proof_status`).
    #[flutter_rust_bridge::frb(sync)]
    pub fn migration_request_id(&self) -> Result<String, String> {
        let _preparing = self.preparation.try_lock().map_err(|_| BUSY)?;
        let owner = self.inner.try_lock().map_err(|_| BUSY)?;
        match owner.as_ref() {
            Some(Payment::Migration(migration)) => Ok(migration.request_id().to_string()),
            Some(_) => Err("Not a Vault migration".into()),
            None => Err(CLOSED.into()),
        }
    }

    pub fn request(&self) -> Result<VaultRoundPlan, String> {
        let _preparing = self.preparation.try_lock().map_err(|_| BUSY)?;
        let slot = self.inner.try_lock().map_err(|_| BUSY)?;
        let payment = slot.as_ref().ok_or(CLOSED)?;
        let request = payment.request()?;
        let transport = super::vault_batch::pending_round_transport(
            &zeroize::Zeroizing::new(request),
            self.profile,
            payment.requires_bonsai()?,
        )
        .map_err(|e| match e {
            super::vault_batch::VaultRoundTransportError::RequestTooLarge => {
                "vault_request_too_large".to_owned()
            }
            _ => format!("Vault request unavailable: {e:?}"),
        })?;
        let (round_number, round_count, original_count) = payment.progress();
        Ok(VaultRoundPlan {
            round_number,
            round_count,
            original_count,
            transport,
        })
    }

    /// True only after every original has been authorized.
    pub fn accept(
        &self,
        transport: &VaultRoundTransport,
        response: Option<Vec<u8>>,
    ) -> Result<bool, String> {
        let response = response.map(Zeroizing::new);
        let _preparing = self.preparation.try_lock().map_err(|_| BUSY)?;
        let mut slot = self.inner.try_lock().map_err(|_| BUSY)?;
        let payment = slot.as_mut().ok_or(CLOSED)?;
        let response = match response {
            Some(bytes) => bytes,
            None => transport
                .take_sapling_response()
                .map_err(|_| "No native Sapling response")?,
        };
        payment.accept(&response)
    }

    /// Recovery records these before the first broadcast attempt.
    pub fn prepared_transactions(&self) -> Result<Vec<VaultPreparedTransaction>, String> {
        let _preparing = self.preparation.try_lock().map_err(|_| BUSY)?;
        let slot = self.inner.try_lock().map_err(|_| BUSY)?;
        let payment = slot.as_ref().ok_or(CLOSED)?;
        Ok(payment
            .prepared_transactions()?
            .into_iter()
            .map(|(txid, expiry_height)| VaultPreparedTransaction {
                txid: txid.to_string(),
                expiry_height,
            })
            .collect())
    }

    pub fn cancel(&self) -> Result<(), String> {
        let _preparing = self.preparation.lock().map_err(|_| BUSY)?;
        cancel_slot(&self.inner, Payment::cancel)
    }

    pub async fn broadcast(
        &self,
        lightwalletd_url: String,
        spend_params_path: Option<String>,
        output_params_path: Option<String>,
    ) -> Result<StoreAndBroadcastPcztsResult, ApiWalletError> {
        let result = broadcast_slot(&self.inner, async |payment| {
            payment
                .broadcast(
                    &lightwalletd_url,
                    spend_params_path.as_deref(),
                    output_params_path.as_deref(),
                )
                .await
        })
        .await?;
        Ok(result.into())
    }

    /// Broadcasts the deposit checkpointed when Vault signed for `intent_id`.
    /// Its record survives acknowledgment. An error coded
    /// `RetryAfterRecovery` keeps the attempt and this payment for the same
    /// signatures to be sent again; any other error was raised before the
    /// deposit reached a node, and closes the attempt this payment holds
    /// and releases its inputs.
    pub async fn broadcast_deposit(
        &self,
        lightwalletd_url: String,
        spend_params_path: Option<String>,
        output_params_path: Option<String>,
        intent_id: String,
    ) -> Result<StoreAndBroadcastPcztsResult, ApiWalletError> {
        // Keep the slot locked, but move the payment into this future. Its first
        // suspension is after the durable checkpoint. If dropped, only chain
        // recovery may settle it: a failed resend cannot prove the first call
        // never reached a node. An explicit refusal still permits cleanup or retry.
        let mut slot = self
            .inner
            .try_lock()
            .map_err(|_| WalletFailure::from(BUSY))?;
        let mut payment = slot.take().ok_or_else(|| WalletFailure::from(CLOSED))?;
        let result = match payment
            .broadcast_deposit(
                &lightwalletd_url,
                spend_params_path.as_deref(),
                output_params_path.as_deref(),
                &intent_id,
            )
            .await
        {
            Ok(result) => result,
            Err(error) => {
                *slot = Some(payment);
                return Err(error.into());
            }
        };
        Ok(result.into())
    }
}

// The async guard owns the slot through submission. All bridge calls use
// try_lock so cancellation cannot wait for success and then see a closed slot.
// Ordinary sends retain ownership on failure or drop. Deposits use the
// single-use handoff in broadcast_deposit instead.
async fn broadcast_slot<T, R>(
    slot: &Mutex<Option<T>>,
    send: impl AsyncFnOnce(&mut T) -> Result<R, WalletFailure>,
) -> Result<R, WalletFailure> {
    let mut owner = slot.try_lock().map_err(|_| BUSY)?;
    let result = send(owner.as_mut().ok_or(CLOSED)?).await?;
    owner.take();
    Ok(result)
}

fn cancel_slot<T>(
    slot: &Mutex<Option<T>>,
    release: impl FnOnce(&T) -> Result<(), String>,
) -> Result<(), String> {
    let mut slot = slot.try_lock().map_err(|_| BUSY)?;
    if let Some(payment) = slot.as_ref() {
        release(payment)?;
        slot.take();
    }
    Ok(())
}

/// Read the same reserved request that Wallet will verify on acceptance.
#[cfg(test)]
pub(crate) fn retained_test_request(payment: &VaultPayment) -> Zeroizing<Vec<u8>> {
    let slot = payment.inner.try_lock().unwrap();
    Zeroizing::new(slot.as_ref().unwrap().request().unwrap())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cancel_waits_for_preparation_but_never_for_a_send() {
        use std::{sync::mpsc, time::Duration};
        let payment = VaultPayment {
            preparation: std::sync::Mutex::new(()),
            inner: Mutex::new(None),
            profile: VaultRequestQrProfile::Mobile,
        };
        std::thread::scope(|scope| {
            let preparing = payment.preparation.lock().unwrap();
            let slot = payment.inner.try_lock().unwrap();
            let (done, result) = mpsc::channel();
            let owner = &payment;
            scope.spawn(move || done.send(owner.cancel()).unwrap());
            assert_eq!(
                result.recv_timeout(Duration::from_millis(50)),
                Err(mpsc::RecvTimeoutError::Timeout)
            );
            drop(slot);
            drop(preparing);
            assert_eq!(result.recv_timeout(Duration::from_secs(2)).unwrap(), Ok(()));
        });
        let _sending = payment.inner.try_lock().unwrap();
        assert_eq!(payment.cancel(), Err(BUSY.into()));
    }

    #[test]
    fn failed_release_keeps_the_owner_for_retry() {
        let slot = Mutex::new(Some(17));
        assert!(cancel_slot(&slot, |_| Err("busy".into())).is_err());
        assert_eq!(*slot.try_lock().unwrap(), Some(17));
        cancel_slot(&slot, |id| {
            assert_eq!(*id, 17);
            Ok(())
        })
        .unwrap();
        assert!(slot.try_lock().unwrap().is_none());
        cancel_slot(&slot, |_| panic!("already released")).unwrap();
    }

    #[tokio::test]
    async fn recovery_code_reaches_bridge_and_retry_uses_same_owner() {
        use crate::{api::sync::ApiWalletErrorCode, wallet::failure::FailureCode};
        let slot = Mutex::new(Some(17));
        let failure = broadcast_slot(&slot, async |id| {
            assert_eq!(*id, 17);
            Err::<(), _>(WalletFailure::coded(
                FailureCode::RetryAfterRecovery,
                "sync",
            ))
        })
        .await
        .unwrap_err();
        let error = ApiWalletError::from(failure);
        assert!(matches!(error.code, ApiWalletErrorCode::RetryAfterRecovery));
        assert_eq!(broadcast_slot(&slot, async |id| Ok(*id)).await, Ok(17));
        assert!(slot.try_lock().unwrap().is_none());
    }

    #[tokio::test]
    async fn cancel_refuses_an_in_flight_broadcast_until_it_finishes() {
        for outcome in [Ok(()), Err(WalletFailure::from("route unavailable"))] {
            let slot = Mutex::new(Some(17));
            let (resume, pending) = tokio::sync::oneshot::channel();
            let expected = outcome.clone();
            let send = broadcast_slot(&slot, async move |id| {
                assert_eq!(*id, 17);
                pending.await.unwrap();
                outcome
            });
            tokio::pin!(send);
            assert!(futures::poll!(&mut send).is_pending());
            assert_eq!(
                cancel_slot(&slot, |_| panic!("still in use")),
                Err(BUSY.into())
            );
            resume.send(()).unwrap();
            assert_eq!(send.await, expected);
            let mut released = None;
            cancel_slot(&slot, |id| {
                released = Some(*id);
                Ok(())
            })
            .unwrap();
            assert_eq!(released, expected.err().map(|_| 17));
        }
    }
}
