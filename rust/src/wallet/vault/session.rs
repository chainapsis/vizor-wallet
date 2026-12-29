//! An exact-owner adapter. Only this native boundary supplies monotonic time.

use std::time::{Duration, Instant};

use uuid::Uuid;

use super::{AccountQrDecoder, Error, ScanStatus};
use crate::wallet::network::WalletNetwork;

struct Owner {
    id: Uuid,
    opened: Instant,
    network: WalletNetwork,
    decoder: AccountQrDecoder,
}

#[derive(Default)]
pub(crate) struct AccountScanSessions {
    owner: Option<Owner>,
}

impl AccountScanSessions {
    pub(crate) fn open(&mut self, network: WalletNetwork, now: Instant) -> Result<Uuid, String> {
        if network == WalletNetwork::Regtest {
            return Err(Error::UnsupportedNetwork.to_string());
        }
        if self.owner.is_some() {
            return Err("A vault account scan is already open".to_string());
        }
        let id = Uuid::new_v4();
        self.owner = Some(Owner {
            id,
            opened: now,
            network,
            decoder: AccountQrDecoder::new(Duration::ZERO),
        });
        Ok(id)
    }

    pub(crate) fn receive(
        &mut self,
        id: Uuid,
        frame: &[u8],
        now: Instant,
    ) -> Result<ScanStatus, Error> {
        let owner = self
            .owner
            .as_mut()
            .filter(|owner| owner.id == id)
            .ok_or(Error::Closed)?;
        let result = now
            .checked_duration_since(owner.opened)
            .ok_or(Error::ClockWentBackwards)
            .and_then(|elapsed| owner.decoder.receive(frame, elapsed))
            .and_then(|status| {
                if let ScanStatus::Complete(ref account) = status {
                    account.validate_identity(owner.network)?;
                }
                Ok(status)
            });
        if result.is_err() || matches!(result, Ok(ScanStatus::Complete(_))) {
            self.owner = None;
        }
        result
    }

    pub(crate) fn close(&mut self, id: Uuid) -> bool {
        if self.owner.as_ref().is_some_and(|owner| owner.id == id) {
            self.owner = None;
            true
        } else {
            false
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn first_frame() -> zeroize::Zeroizing<Vec<u8>> {
        super::super::tests::account_frame(super::super::tests::TESTNET_ACCOUNT)
    }

    #[test]
    fn exact_owner_cancellation_cannot_close_a_replacement() {
        let mut sessions = AccountScanSessions::default();
        let now = Instant::now();
        let first = sessions.open(WalletNetwork::Test, now).unwrap();
        let later = now + Duration::from_secs(3600);
        assert!(sessions.open(WalletNetwork::Test, later).is_err());
        assert!(sessions.close(first));
        let second = sessions.open(WalletNetwork::Test, later).unwrap();
        assert_ne!(first, second);
        assert!(!sessions.close(first));
        assert_eq!(sessions.receive(first, &[0xff], later), Err(Error::Closed));
        assert!(matches!(
            sessions.receive(second, &first_frame(), later),
            Ok(ScanStatus::Complete(_))
        ));
        assert!(!sessions.close(second));
        assert_eq!(sessions.receive(second, &[0xff], later), Err(Error::Closed));
    }

    #[test]
    fn mainnet_scan_rejects_a_testnet_export_and_retires_its_owner() {
        let mut sessions = AccountScanSessions::default();
        let now = Instant::now();
        let owner = sessions.open(WalletNetwork::Main, now).unwrap();
        assert_eq!(
            sessions.receive(owner, &first_frame(), now),
            Err(Error::UnsupportedNetwork)
        );
        assert_eq!(
            sessions.receive(owner, &first_frame(), now),
            Err(Error::Closed)
        );
        assert!(sessions.open(WalletNetwork::Test, now).is_ok());
    }

    #[test]
    fn long_wait_never_replaces_an_owner_and_late_frames_can_complete() {
        let mut sessions = AccountScanSessions::default();
        let now = Instant::now();
        let first = sessions.open(WalletNetwork::Test, now).unwrap();
        let later = now + Duration::from_secs(3600);
        assert!(sessions.open(WalletNetwork::Test, later).is_err());
        assert!(!sessions.close(Uuid::new_v4()));
        assert!(sessions.open(WalletNetwork::Test, later).is_err());
        assert!(matches!(
            sessions.receive(first, &first_frame(), later),
            Ok(ScanStatus::Complete(_))
        ));
        let second = sessions.open(WalletNetwork::Test, later).unwrap();
        assert!(!sessions.close(first));
        assert!(sessions.close(second));
    }

    #[test]
    fn malformed_input_and_clock_rollback_are_terminal_only_for_the_owner() {
        let mut sessions = AccountScanSessions::default();
        let now = Instant::now();
        let first = sessions.open(WalletNetwork::Test, now).unwrap();
        assert!(sessions.open(WalletNetwork::Regtest, now).is_err());
        assert_eq!(
            sessions.receive(Uuid::new_v4(), &[0xff], now),
            Err(Error::Closed)
        );
        assert_eq!(sessions.receive(first, &[0xff], now), Err(Error::FrameKind));
        assert_eq!(sessions.receive(first, &[0xff], now), Err(Error::Closed));
        let second = sessions.open(WalletNetwork::Test, now).unwrap();
        assert_eq!(
            sessions.receive(second, &[0xff], now - Duration::from_secs(1)),
            Err(Error::ClockWentBackwards)
        );
        assert!(!sessions.close(second));
    }
}
