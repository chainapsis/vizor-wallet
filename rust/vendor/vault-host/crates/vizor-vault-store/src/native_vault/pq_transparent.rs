use super::{VaultError, VaultMaterial, VaultProcessViewingIdentity};
use crate::passphrase::NativePassphrase;
use vizor_vault_core::bonsai::{self, PqAccount, PqError};
use vizor_vault_protocol::pq_keys::AccountPqKeys;

#[derive(Debug, PartialEq, Eq)]
pub enum VaultPqError {
    Material(VaultError),
    IdentityMismatch,
    Request(PqError),
}

impl VaultProcessViewingIdentity {
    pub(in crate::native_vault) fn pq_account(&self) -> Result<PqAccount, PqError> {
        // The PQ projection omits Sapling, so it cannot recompute the UFVK
        // commitment itself. Check the full selected context before projecting.
        let selected = self.signing_account();
        if !self.binding.matches_account(selected.account_context())
            || self.binding.seed_fingerprint != selected.transparent_context().seed_fingerprint()
        {
            return Err(PqError::WrongAccount);
        }
        Ok(PqAccount {
            account_index: self.binding.account_index,
            network: self.binding.network,
            commitment: self.binding.account_commitment,
            seed_fingerprint: self.binding.seed_fingerprint,
            transparent_account: self.binding.transparent_account_pubkey,
            orchard_viewing_key: self.binding.orchard_fvk,
        })
    }
}

impl VaultMaterial {
    /// The account's first post-quantum public keys, for its account QR. Nothing
    /// is stored.
    pub fn pq_account_keys(
        self,
        passphrase: Option<&NativePassphrase>,
        authorized_identity: &VaultProcessViewingIdentity,
    ) -> Result<AccountPqKeys, VaultPqError> {
        self.with_pq_seed(passphrase, authorized_identity, |seed, account| {
            bonsai::account_keys(seed, &account)
        })
    }

    /// The receive address of the account's first post-quantum key. It needs
    /// the seed, so nothing that viewing data holds can make it.
    pub fn pq_receive_address(
        self,
        passphrase: Option<&NativePassphrase>,
        authorized_identity: &VaultProcessViewingIdentity,
    ) -> Result<String, VaultPqError> {
        self.with_pq_seed(passphrase, authorized_identity, |seed, account| {
            bonsai::receive_address(seed, &account)
        })
    }

    /// The freshly derived identity must match the caller's current native
    /// authorization claim.
    fn with_pq_seed<T>(
        self,
        passphrase: Option<&NativePassphrase>,
        authorized_identity: &VaultProcessViewingIdentity,
        run: impl FnOnce(&[u8], PqAccount) -> Result<T, PqError>,
    ) -> Result<T, VaultPqError> {
        // Derive only for the network selected by native authorization.
        if self.network != authorized_identity.binding.network {
            return Err(VaultPqError::Request(PqError::WrongNetwork));
        }
        let seed = match passphrase {
            Some(passphrase) => self.seed_with_passphrase(passphrase),
            None => self.seed(),
        }
        .map_err(VaultPqError::Material)?;
        let identity = self
            .process_viewing_identity_from_seed(seed.as_slice())
            .map_err(VaultPqError::Material)?;
        if !authorized_identity.matches(&identity) {
            return Err(VaultPqError::IdentityMismatch);
        }
        let account = identity.pq_account().map_err(VaultPqError::Request)?;
        run(seed.as_slice(), account).map_err(VaultPqError::Request)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::native_vault::{VaultDraft, seed_derivations_on_this_thread};
    use vizor_vault_protocol::NetworkId;
    use zeroize::Zeroizing;

    fn material(network: NetworkId) -> VaultMaterial {
        // Published entropy-zero BIP39 vector, never a real wallet.
        let mut words = [0; 24];
        words[23] = 102;
        VaultDraft::restore_for_network(&words, network)
            .unwrap()
            .complete_restore()
            .unwrap()
    }

    #[test]
    fn material_network_is_checked_before_deriving_keys_or_address() {
        for (network, opposite) in [
            (NetworkId::Mainnet, NetworkId::Testnet),
            (NetworkId::Testnet, NetworkId::Mainnet),
        ] {
            let identity = material(network).into_process_viewing_identity().unwrap();
            let before = seed_derivations_on_this_thread();
            assert_eq!(
                material(opposite)
                    .pq_account_keys(None, &identity)
                    .unwrap_err(),
                VaultPqError::Request(PqError::WrongNetwork)
            );
            assert_eq!(
                material(opposite).pq_receive_address(None, &identity).err(),
                Some(VaultPqError::Request(PqError::WrongNetwork))
            );
            assert_eq!(seed_derivations_on_this_thread(), before);
        }
    }

    #[test]
    fn fresh_identity_must_match_even_when_the_commitment_and_network_match() {
        let hidden = NativePassphrase::from_utf8(Zeroizing::new(b"TREZOR".to_vec())).unwrap();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let mut identity = material(network).into_process_viewing_identity().unwrap();
            let before = seed_derivations_on_this_thread();
            assert_eq!(
                material(network)
                    .pq_account_keys(Some(&hidden), &identity)
                    .unwrap_err(),
                VaultPqError::IdentityMismatch
            );
            identity.binding.sapling_dfvk[127] ^= 1;
            assert_eq!(
                material(network).pq_receive_address(None, &identity).err(),
                Some(VaultPqError::IdentityMismatch)
            );
            assert_eq!(seed_derivations_on_this_thread(), before + 2);
        }
    }
}
