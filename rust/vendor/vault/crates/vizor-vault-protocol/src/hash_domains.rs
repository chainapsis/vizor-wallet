//! Vault-owned SHA-256 domains, including their single preimage separator NUL.
//!
//! These are independent of transaction consensus, ZIP derivation and QR schemas.

pub const ACCOUNT: &[u8] = b"vizor-vault/account/v1\0";
pub const REQUEST: &[u8] = b"vizor-vault/request/v1\0";
pub const INDEPENDENT_REQUEST: &[u8] = b"vizor-vault/independent-request/v1\0";
pub const SPEND_REVIEW: &[u8] = b"vizor-vault/spend-review/v1\0";
pub const INDEPENDENT_REVIEW: &[u8] = b"vizor-vault/independent-review/v1\0";
pub const VOTING_REVIEW: &[u8] = b"vizor-vault/voting-delegation-review/v1\0";
pub const TEX_ACCOUNT: &[u8] = b"vizor-vault/tex-account/v1\0";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn account_and_request_hashes_keep_their_preimages_and_one_separator() {
        // Independently generated SHA-256 vectors. The first preimage starts
        // 08 01 1a 0b followed by the UFVK. Index zero is omitted.
        let account =
            crate::compute_account_commitment(crate::NetworkId::Mainnet, 0, "public-ufvk").unwrap();
        assert_eq!(
            *account.as_bytes(),
            [
                17, 115, 194, 169, 79, 4, 217, 218, 19, 111, 10, 79, 211, 14, 237, 200, 153, 64,
                64, 74, 66, 208, 68, 68, 175, 161, 3, 222, 238, 149, 130, 21
            ]
        );
        let request = crate::compute_request_digest(
            crate::RequestId::new([0x11; 32]),
            crate::NetworkId::Mainnet,
            account,
            &[0x42],
        )
        .unwrap();
        assert_eq!(
            *request.as_bytes(),
            [
                234, 3, 63, 12, 144, 188, 20, 70, 198, 234, 90, 32, 225, 231, 244, 156, 185, 206,
                158, 194, 98, 14, 177, 77, 131, 36, 39, 217, 59, 136, 132, 75
            ]
        );
    }

    #[test]
    fn all_vault_hash_domains_use_the_current_namespace_and_one_separator() {
        for (domain, purpose) in [
            (ACCOUNT, "account"),
            (REQUEST, "request"),
            (INDEPENDENT_REQUEST, "independent-request"),
            (SPEND_REVIEW, "spend-review"),
            (INDEPENDENT_REVIEW, "independent-review"),
            (VOTING_REVIEW, "voting-delegation-review"),
            (TEX_ACCOUNT, "tex-account"),
        ] {
            assert_eq!(
                domain,
                format!("vizor-vault/{purpose}/v1\0").as_bytes(),
                "{purpose}"
            );
            assert_eq!(domain.iter().filter(|byte| **byte == 0).count(), 1);
        }
    }
}
