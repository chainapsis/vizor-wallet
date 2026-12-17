//! One callback per BLE operation. The synchronous signer stays on the calling
//! thread (including block_in_place); no callback is shared across payments.
use super::super::{apdu, device_account::DeviceAccountKey, lock_operation, OperationContext};
use super::*;
#[cfg(any(target_os = "ios", target_os = "android", test))]
use crate::wallet::{keys, network::WalletNetwork};
use flutter_rust_bridge::DartFnFuture;
use std::time::Instant;

type Exchange = Box<dyn Fn(apdu::ApduCommand) -> DartFnFuture<Vec<u8>> + Send + Sync>;
tokio::task_local! { static EXCHANGE: Exchange; }

pub(crate) fn with_exchange<T>(exchange: Exchange, operation: impl FnOnce() -> T) -> T {
    EXCHANGE.sync_scope(exchange, operation)
}

/// macOS also has USB. Route by the operation's scoped callback, never by
/// connection status: a failed BLE packet must not start a USB request.
#[cfg(target_os = "macos")]
pub(super) fn exchange_active() -> bool {
    EXCHANGE.try_with(|_| ()).is_ok()
}

struct BleDevice(OperationContext);
impl Device for BleDevice {
    fn signature_received(&mut self) -> Result<(), String> {
        self.0.refresh_after_signature(Instant::now())
    }

    fn exchange(&self, ins: u8, p1: u8, p2: u8, data: Vec<u8>) -> Result<Vec<u8>, String> {
        self.0.check()?;
        if data.len() > 255 {
            return Err("Ledger packet is too large".into());
        }
        let future = EXCHANGE
            .try_with(|send| {
                send(apdu::ApduCommand {
                    cla: apdu::ZCASH_CLA,
                    ins,
                    p1,
                    p2,
                    data,
                })
            })
            .map_err(|_| "No Ledger Bluetooth operation")?;
        let read = async { tokio::time::timeout(self.0.remaining(), future).await };
        let result = match tokio::runtime::Handle::try_current() {
            Ok(runtime) => runtime.block_on(read),
            Err(_) => tokio::runtime::Builder::new_current_thread()
                .enable_time()
                .build()
                .map_err(debug)?
                .block_on(read),
        };
        self.0.check()?;
        let bytes = result.map_err(|_| "Ledger operation timed out")?;
        if bytes.is_empty() {
            return Err("Ledger Bluetooth transport disconnected".into());
        }
        apdu::decode_raw_response(&bytes)
    }
}

impl BleDevice {
    fn verify(&self, key: &DeviceAccountKey) -> Result<(), String> {
        if key.coin_type != 1 {
            return Err("Ledger Bonsai requires a test network".into());
        }
        let c = key.request()?;
        key.verify(&self.exchange(c.ins, c.p1, c.p2, c.data)?)
    }
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
pub(crate) fn export_account(
    network: WalletNetwork,
    account: u32,
    coin: u32,
    _version: &str,
    approved: impl FnOnce() -> Result<(), String>,
) -> Result<keys::HardwareReceiveKey, String> {
    let operation = lock_operation()?;
    let device = BleDevice(operation.context());
    let c = DeviceAccountKey::request_for(account, coin)?;
    let identity = device.exchange(c.ins, c.p1, c.p2, c.data)?;
    let (ufvk, key) = read_account(&device, account, coin, approved)?;
    let ufvk = crate::wallet::ledger::account_identity::wallet_export(network, ufvk)?;
    let viewing_key = zcash_keys::keys::UnifiedFullViewingKey::decode(&network, &ufvk)
        .map_err(|_| "Invalid Ledger viewing key")?;
    super::super::device_account::verify_public_key(
        &keys::ledger_device_public_key(&viewing_key)?,
        &identity,
    )?;
    device.0.check()?;
    Ok(keys::HardwareReceiveKey {
        ufvk,
        material: keys::PreparedReceiveKey::Ledger(key),
    })
}

pub(crate) fn set_up_keys(
    key: &DeviceAccountKey,
    _version: &str,
    indices: &[u32],
) -> Result<Vec<LedgerBonsaiKey>, String> {
    let operation = lock_operation()?;
    let device = BleDevice(operation.context());
    device.verify(key)?;
    indices
        .iter()
        .map(|i| set_up_key(&device, key.account_index, *i))
        .collect()
}

pub(crate) fn sign_payment(
    key: &DeviceAccountKey,
    _version: &str,
    pczt: &mut Pczt,
    funding: &[Transaction],
    source: &Funding,
    payment: Option<&SecondLeg>,
    progress: &dyn Fn(PaymentProgress),
) -> Result<Option<Vec<u8>>, String> {
    commands(pczt, source)?;
    let operation = lock_operation()?;
    let mut device = BleDevice(operation.context());
    device.verify(key)?;
    sign(&mut device, pczt, funding, source, progress)?;
    payment
        .map(|payment| {
            super::super::wait_for_signed_status(device.0)?;
            sign_second_leg(&device, pczt, payment, progress)
        })
        .transpose()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn scoped_ble_exchange_checks_status_and_never_replays() {
        let op = lock_operation().unwrap();
        let device = BleDevice(op.context());
        let send = || device.exchange(0x50, 0, 2, vec![1, 2]);
        assert!(send().is_err());
        with_exchange(
            Box::new(|c| {
                assert_eq!(
                    (c.cla, c.ins, c.p1, c.p2, c.data),
                    (0xe0, 0x50, 0, 2, vec![1, 2])
                );
                Box::pin(async { vec![42, 0x90, 0] })
            }),
            || assert_eq!(send(), Ok(vec![42])),
        );
        with_exchange(Box::new(|_| Box::pin(async { vec![0x69, 0x85] })), || {
            assert_eq!(ledger_status_word(&send().unwrap_err()), Some(0x6985))
        });
        assert!(send().is_err());
    }
}
