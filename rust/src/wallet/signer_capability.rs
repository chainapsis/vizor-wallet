//! What each kind of signer can do.
//!
//! Rust is where a refusal is enforced. Dart's
//! `lib/src/providers/signer_capabilities.dart` carries the same table under
//! the same names, to hide entry points and refuse before anything is stored.
//! Turning a capability on for a signer is one line in each table.
//!
//! The table says who may start a feature. Limits that depend on a request
//! (device signature budgets, app versions, the `bonsai-hardware` feature) stay
//! with the code that builds it.

use crate::wallet::keys::HardwareSignerKind;

/// Returned when a Vault account asks for a feature Wallet cannot build for it
/// yet. Dart matches this text; `test/fixtures/signer_capabilities.json` pins
/// both sides.
pub(crate) const COMING_TO_VAULT: &str = "This feature is coming to Vizor Vault";

pub(crate) const SIGNER_UNAVAILABLE: &str = "This account’s signer is unavailable.";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[allow(dead_code)] // Some entry points are refused only in Dart so far.
pub(crate) enum SignerCapability {
    OrdinarySend,
    TransparentShielding,
    ShieldedToQuantumSafe,
    QuantumSafeSend,
    QuantumSafeToTex,
    QuantumSafeDeposit,
    QuantumSafeToOwnShielded,
    QuantumSafeToOwnTransparent,
    Donation,
    SwapDeposit,
    PrivateSwap,
    GiftCard,
    GiftCardBatch,
    Voting,
    IronwoodMigrationImmediate,
    IronwoodMigrationPrivate,
    WalletLinkExport,
    MultipleAccounts,
}

use SignerCapability::*;

const VAULT: &[SignerCapability] = &[
    OrdinarySend,
    TransparentShielding,
    ShieldedToQuantumSafe,
    QuantumSafeSend,
    QuantumSafeToTex,
    QuantumSafeDeposit,
    QuantumSafeToOwnShielded,
    QuantumSafeToOwnTransparent,
    Donation,
    SwapDeposit,
    // NU9 HWKS v14 does not cover per-swap one-time keys.
    GiftCard,
    GiftCardBatch,
    Voting,
    IronwoodMigrationImmediate,
    // WalletLinkExport,
    // MultipleAccounts,
];

/// Whether `signer` (`None` for a software account) has `capability`.
pub(crate) fn allows(signer: Option<HardwareSignerKind>, capability: SignerCapability) -> bool {
    match signer {
        None => true,
        // Keystone and Ledger cannot sign one-time Ironwood spends.
        Some(HardwareSignerKind::Keystone) => capability != PrivateSwap,
        Some(HardwareSignerKind::Ledger) => {
            !matches!(capability, PrivateSwap | IronwoodMigrationPrivate)
        }
        Some(HardwareSignerKind::Vault) => VAULT.contains(&capability),
        Some(HardwareSignerKind::Unavailable) => false,
    }
}

pub(crate) fn require(
    signer: Option<HardwareSignerKind>,
    capability: SignerCapability,
) -> Result<(), String> {
    if allows(signer, capability) {
        return Ok(());
    }
    Err(match signer {
        Some(HardwareSignerKind::Vault) => COMING_TO_VAULT,
        _ => SIGNER_UNAVAILABLE,
    }
    .into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wallet::vault::support_matrix::rows;

    /// The capability that admits a row's request, or `None` for a row that no
    /// capability switch decides. Every row is listed, so a new one has to be
    /// placed here.
    fn capability(row: &str) -> Option<SignerCapability> {
        match row {
            "ordinary-orchard-shielded-ua"
            | "ordinary-orchard-transparent"
            | "ordinary-orchard-tex"
            | "ordinary-orchard-own-transparent"
            | "ordinary-orchard-own-shielded"
            | "ordinary-sapling-own-ironwood" => Some(OrdinarySend),
            "ordinary-transparent-own-shielded" => Some(TransparentShielding),
            "ordinary-transparent-own-quantum-safe" | "ordinary-transparent-quantum-safe" => Some(QuantumSafeDeposit),
            "ordinary-quantum-safe-transparent"
            | "ordinary-quantum-safe-quantum-safe"
            | "ordinary-quantum-safe-own-quantum-safe"
            | "ordinary-quantum-safe-shielded-ua" => Some(QuantumSafeSend),
            "ordinary-quantum-safe-tex" => Some(QuantumSafeToTex),
            "ordinary-quantum-safe-own-transparent" => Some(QuantumSafeToOwnTransparent),
            "ordinary-quantum-safe-own-shielded" => Some(QuantumSafeToOwnShielded),
            "voting-orchard-hotkey" => Some(Voting),
            "migration-orchard-own-ironwood-immediate" => Some(IronwoodMigrationImmediate),
            // Only a Gift Card batch pays several recipients in one transaction.
            "ordinary-orchard-multiple-shielded-ua" => Some(GiftCardBatch),
            "ordinary-orchard-quantum-safe" | "ordinary-orchard-own-quantum-safe" => {
                Some(ShieldedToQuantumSafe)
            }
            // Sapling notes are reserved for migration.
            "ordinary-sapling-shielded-ua"
            | "ordinary-sapling-transparent"
            | "ordinary-sapling-own-transparent"
            | "ordinary-sapling-own-sapling"
            | "ordinary-sapling-tex"
            // Vault refuses these too.
            | "ordinary-sapling-own-orchard"
            | "ordinary-sapling-quantum-safe"
            | "ordinary-sapling-own-quantum-safe"
            // No signer has a transparent-funded payment producer.
            | "ordinary-transparent-transparent"
            | "ordinary-transparent-tex"
            | "ordinary-transparent-shielded-ua"
            | "ordinary-transparent-own-transparent"
            // Independent transactions. A Gift Card batch is one transaction.
            | "batch-orchard-shielded-ua" => None,
            other => panic!("{other}: map this row to a capability or except it"),
        }
    }

    // Capabilities without a row: Donation, SwapDeposit, PrivateSwap, GiftCard,
    // IronwoodMigrationPrivate, WalletLinkExport and MultipleAccounts.
    #[test]
    fn a_vault_capability_is_on_only_where_the_matrix_says_wallet_builds_it() {
        let vault = Some(HardwareSignerKind::Vault);
        for row in rows() {
            if let Some(capability) = capability(&row.id) {
                assert!(
                    !allows(vault, capability) || row.wallet_creates,
                    "{}: {capability:?} is on for Vault but Wallet cannot build it",
                    row.id
                );
            }
        }
    }

    /// Every capability, in Dart's order. The match makes a new variant fail
    /// to compile until it is listed here and in the shared fixture.
    const ALL: [SignerCapability; 18] = [
        OrdinarySend,
        TransparentShielding,
        ShieldedToQuantumSafe,
        QuantumSafeSend,
        QuantumSafeToTex,
        QuantumSafeDeposit,
        QuantumSafeToOwnShielded,
        QuantumSafeToOwnTransparent,
        Donation,
        SwapDeposit,
        PrivateSwap,
        GiftCard,
        GiftCardBatch,
        Voting,
        IronwoodMigrationImmediate,
        IronwoodMigrationPrivate,
        WalletLinkExport,
        MultipleAccounts,
    ];

    fn dart_name(capability: SignerCapability) -> String {
        match capability {
            OrdinarySend
            | TransparentShielding
            | ShieldedToQuantumSafe
            | QuantumSafeSend
            | QuantumSafeToTex
            | QuantumSafeDeposit
            | QuantumSafeToOwnShielded
            | QuantumSafeToOwnTransparent
            | Donation
            | SwapDeposit
            | PrivateSwap
            | GiftCard
            | GiftCardBatch
            | Voting
            | IronwoodMigrationImmediate
            | IronwoodMigrationPrivate
            | WalletLinkExport
            | MultipleAccounts => {}
        }
        let name = format!("{capability:?}");
        let mut chars = name.chars();
        let first = chars.next().unwrap().to_ascii_lowercase();
        std::iter::once(first).chain(chars).collect()
    }

    #[derive(serde::Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Refusals {
        coming_to_vault: String,
        signer_unavailable: String,
    }

    #[derive(serde::Deserialize)]
    struct Fixture {
        capabilities: Vec<String>,
        allowed: std::collections::BTreeMap<String, Vec<String>>,
        refusals: Refusals,
    }

    /// `test/fixtures/signer_capabilities.json` pins this table, its refusal
    /// text and Dart's `signer_capabilities.dart` to one another; the Dart side
    /// is `test/providers/signer_capability_parity_test.dart`.
    #[test]
    fn the_table_and_refusals_match_the_shared_fixture() {
        let fixture: Fixture = serde_json::from_str(include_str!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../test/fixtures/signer_capabilities.json"
        )))
        .unwrap();
        let names: Vec<_> = ALL.iter().map(|&c| dart_name(c)).collect();
        assert_eq!(names, fixture.capabilities);
        let signers = [
            ("software", None),
            ("keystone", Some(HardwareSignerKind::Keystone)),
            ("ledger", Some(HardwareSignerKind::Ledger)),
            ("vault", Some(HardwareSignerKind::Vault)),
            ("unavailable", Some(HardwareSignerKind::Unavailable)),
        ];
        assert_eq!(fixture.allowed.len(), signers.len());
        for (key, signer) in signers {
            let allowed: Vec<_> = ALL
                .iter()
                .filter(|&&c| allows(signer, c))
                .map(|&c| dart_name(c))
                .collect();
            assert_eq!(allowed, fixture.allowed[key], "{key}");
        }
        assert_eq!(COMING_TO_VAULT, fixture.refusals.coming_to_vault);
        assert_eq!(SIGNER_UNAVAILABLE, fixture.refusals.signer_unavailable);
    }

    #[test]
    fn refusals_name_vault_only_for_vault_accounts() {
        assert_eq!(
            require(Some(HardwareSignerKind::Vault), WalletLinkExport),
            Err(COMING_TO_VAULT.into())
        );
        assert_eq!(
            require(Some(HardwareSignerKind::Unavailable), OrdinarySend),
            Err(SIGNER_UNAVAILABLE.into())
        );
        assert_eq!(require(None, Voting), Ok(()));
        assert_eq!(require(Some(HardwareSignerKind::Keystone), Voting), Ok(()));
    }
}
