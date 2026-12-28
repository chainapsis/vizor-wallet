//! The single vault-name rule. Native code checks only transport bounds.

use super::MultiWalletError;
use sha2_secret::{Digest, Sha256};
use unicode_segmentation::UnicodeSegmentation;
use zeroize::Zeroizing;

pub const VAULT_NAME_ADJECTIVES: [&str; 20] = [
    "Windborne",
    "Steadfast",
    "Dutiful",
    "Valiant",
    "Clever",
    "Radiant",
    "Resolute",
    "Gentle",
    "Stalwart",
    "Vigilant",
    "Dawnlit",
    "Moonlit",
    "Trailwise",
    "Silver",
    "Emerald",
    "Amber",
    "Ivory",
    "Mistbound",
    "Loyal",
    "Kindred",
];
pub const VAULT_NAME_ARCHETYPES: [&str; 20] = [
    "Protector",
    "Wardbearer",
    "Defender",
    "Banneret",
    "Wayfinder",
    "Pathfinder",
    "Steward",
    "Herald",
    "Falconer",
    "Castellan",
    "Observer",
    "Envoy",
    "Voyager",
    "Scholar",
    "Artificer",
    "Caretaker",
    "Captain",
    "Smith",
    "Trailguard",
    "Pioneer",
];

/// UTF-8 bytes in the fixed slot name field.
pub const WALLET_NAME_MAX_BYTES: usize = 128;
/// Extended grapheme clusters (Unicode 16.0), the same cap Flutter applies.
pub const WALLET_NAME_MAX_CHARS: usize = 20;

/// Unicode 16.0 general category Cf, generated from the UCD. ZWJ (U+200D)
/// is allowed separately for emoji sequences. Marks, including variation
/// selectors, are not format characters.
const FORMAT: &[(u32, u32)] = &[
    (0x00AD, 0x00AD),
    (0x0600, 0x0605),
    (0x061C, 0x061C),
    (0x06DD, 0x06DD),
    (0x070F, 0x070F),
    (0x0890, 0x0891),
    (0x08E2, 0x08E2),
    (0x180E, 0x180E),
    (0x200B, 0x200F),
    (0x202A, 0x202E),
    (0x2060, 0x2064),
    (0x2066, 0x206F),
    (0xFEFF, 0xFEFF),
    (0xFFF9, 0xFFFB),
    (0x110BD, 0x110BD),
    (0x110CD, 0x110CD),
    (0x13430, 0x1343F),
    (0x1BCA0, 0x1BCA3),
    (0x1D173, 0x1D17A),
    (0xE0001, 0xE0001),
    (0xE0020, 0xE007F),
];

/// Unassigned Default_Ignorable_Code_Point ranges (Unicode 16.0). Renderers
/// hide them if they are ever assigned. Other unassigned scalars stay visible.
const RESERVED_IGNORABLE: &[(u32, u32)] = &[
    (0x2065, 0x2065),
    (0xFFF0, 0xFFF8),
    (0xE0000, 0xE0000),
    (0xE0002, 0xE001F),
    (0xE0080, 0xE00FF),
    (0xE01F0, 0xE0FFF),
];

/// Empty selects the default name. Otherwise the name is NFC, has no leading
/// or trailing whitespace and contains no control, format (except ZWJ), line
/// or paragraph separator, private-use, noncharacter or reserved
/// default-ignorable scalar.
pub fn is_valid_wallet_name(name: &str) -> bool {
    valid_contents(name) && name.graphemes(true).count() <= WALLET_NAME_MAX_CHARS
}

/// TestFlight names may exceed today's input limit. Validate the entire stored
/// name first, then project a bounded prefix without splitting a grapheme.
/// The caller updates only its plaintext copy; this never writes storage.
pub(super) fn stored_wallet_name(name: &str) -> Option<&str> {
    if !valid_contents(name) {
        return None;
    }
    let end = name
        .grapheme_indices(true)
        .nth(WALLET_NAME_MAX_CHARS)
        .map_or(name.len(), |(byte, _)| byte);
    Some(name[..end].trim_end())
}

/// The informational account QR field has a separate 64-byte wire bound.
/// Retain an NFC prefix of complete graphemes only; never split UTF-8/ZWJ.
pub(super) fn account_qr_name(name: &str) -> Option<&str> {
    name.grapheme_indices(true)
        .map(|(at, grapheme)| at + grapheme.len())
        .take_while(|&end| end <= 64)
        .map(|end| &name[..end])
        .filter(|prefix| !prefix.is_empty() && valid_contents(prefix))
        .last()
}

const NAME_KEY_DOMAIN: &[u8] = b"vizor-vault/hidden-account-qr-name/v1/key";
const MAX_NAME_BLOCKS: u32 = 4;

// Standard HMAC-SHA256 specialized to a fixed 32-byte key. The explicit pads
// and intermediate avoid leaving key-derived temporary arrays unerased inside
// a generic HMAC constructor. sha2_secret erases hash cores/buffers on drop.
fn hmac_sha256(key: &[u8; 32], message: &[u8], output: &mut [u8; 32]) {
    let mut ipad = Zeroizing::new([0x36u8; 64]);
    let mut opad = Zeroizing::new([0x5cu8; 64]);
    for i in 0..32 {
        ipad[i] ^= key[i];
        opad[i] ^= key[i];
    }
    let mut inner = Sha256::new();
    inner.update(ipad.as_slice());
    inner.update(message);
    let mut digest = Zeroizing::new([0u8; 32]);
    inner.finalize_into((&mut *digest).into());
    let mut outer = Sha256::new();
    outer.update(opad.as_slice());
    outer.update(digest.as_slice());
    outer.finalize_into(output.into());
}

fn sample_name(mut draw: impl FnMut(u32, &mut [u8; 32])) -> Result<String, MultiWalletError> {
    let mut indices = Zeroizing::new([0usize; 2]);
    let mut chosen = 0;
    for counter in 0..MAX_NAME_BLOCKS {
        let mut block = Zeroizing::new([0u8; 32]);
        draw(counter, &mut block);
        for &value in block.iter() {
            let upper = if chosen == 0 {
                VAULT_NAME_ADJECTIVES.len()
            } else {
                VAULT_NAME_ARCHETYPES.len()
            };
            let value = usize::from(value);
            if value < 256 - 256 % upper {
                indices[chosen] = value % upper;
                chosen += 1;
                if chosen == 2 {
                    return Ok(format!(
                        "{} {}",
                        VAULT_NAME_ADJECTIVES[indices[0]], VAULT_NAME_ARCHETYPES[indices[1]]
                    ));
                }
            }
        }
    }
    Err(MultiWalletError::Random)
}

pub(super) fn derived_account_qr_name(
    activity_key: &[u8; 32],
    fingerprint: &[u8; 32],
) -> Result<String, MultiWalletError> {
    // Derive a dedicated purpose key; never reuse the activity AEAD key for HMAC.
    let mut hash = Sha256::new();
    hash.update(NAME_KEY_DOMAIN);
    hash.update(activity_key);
    let mut name_key = Zeroizing::new([0u8; 32]);
    hash.finalize_into((&mut *name_key).into());
    sample_name(|counter, out| {
        let mut message = Zeroizing::new([0u8; 36]);
        message[..32].copy_from_slice(fingerprint);
        message[32..].copy_from_slice(&counter.to_be_bytes());
        hmac_sha256(&name_key, message.as_slice(), out);
    })
}

fn valid_contents(name: &str) -> bool {
    name.len() <= WALLET_NAME_MAX_BYTES
        && name.trim() == name
        && unicode_normalization::is_nfc(name)
        && !name.chars().any(hidden)
}

fn hidden(c: char) -> bool {
    let v = u32::from(c);
    c.is_control()
        || (c != '\u{200D}' && FORMAT.iter().any(|&(lo, hi)| (lo..=hi).contains(&v)))
        || RESERVED_IGNORABLE
            .iter()
            .any(|&(lo, hi)| (lo..=hi).contains(&v))
        || matches!(c, '\u{2028}' | '\u{2029}')
        || matches!(v, 0xE000..=0xF8FF | 0xF_0000..=0xF_FFFD | 0x10_0000..=0x10_FFFD)
        || matches!(v, 0xFDD0..=0xFDEF)
        || v & 0xFFFE == 0xFFFE
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn account_qr_prefix_preserves_graphemes_and_the_64_byte_limit() {
        for (input, expected) in [
            ("😀".repeat(20), "😀".repeat(16)),
            ("한".repeat(20), "한".repeat(20)),
            ("🇰🇷".repeat(10), "🇰🇷".repeat(8)),
            (
                format!("{}{}", "a".repeat(15), "👨‍👩‍👧‍👦".repeat(2)),
                format!("{}👨‍👩‍👧‍👦", "a".repeat(15)),
            ),
            (
                format!("{}{}", "a".repeat(14), "👨‍👩‍👧‍👦".repeat(2)),
                format!("{}{}", "a".repeat(14), "👨‍👩‍👧‍👦".repeat(2)),
            ),
        ] {
            assert!(is_valid_wallet_name(&input));
            assert_eq!(account_qr_name(&input), Some(expected.as_str()));
            assert!(expected.len() <= 64);
        }
        assert_eq!(account_qr_name(""), None);
        assert_eq!(account_qr_name("  "), None);
        let long_grapheme = "👩‍".repeat(12) + "👩";
        assert!(is_valid_wallet_name(&long_grapheme));
        assert_eq!(long_grapheme.graphemes(true).count(), 1);
        assert_eq!(account_qr_name(&long_grapheme), None);
    }

    #[test]
    fn account_qr_cut_never_scalar_trims_inside_an_original_grapheme() {
        let input = "😀".repeat(15) + "\u{0D4E} x";
        assert!(is_valid_wallet_name(&input));
        assert_eq!(input.len(), 65);
        assert_eq!(input.graphemes(true).count(), 17);
        let cut = account_qr_name(&input).unwrap();
        assert_eq!(cut, "😀".repeat(15));
        assert!(
            input
                .grapheme_indices(true)
                .any(|(index, _)| index == cut.len())
        );
        assert!(is_valid_wallet_name(cut));
    }

    #[test]
    fn account_qr_name_prf_matches_independent_python_hmac_vectors() {
        let data: serde_json::Value = serde_json::from_str(include_str!(
            "../../../../fixtures/native-vault/account-qr-name-prf.json"
        ))
        .unwrap();
        let bytes = |text: &str| -> Vec<u8> {
            (0..text.len())
                .step_by(2)
                .map(|i| u8::from_str_radix(&text[i..i + 2], 16).unwrap())
                .collect()
        };
        for v in data["hmac_vectors"].as_array().unwrap() {
            let key: [u8; 32] = bytes(v["key_hex"].as_str().unwrap()).try_into().unwrap();
            let mut output = Zeroizing::new([0; 32]);
            hmac_sha256(
                &key,
                &bytes(v["message_hex"].as_str().unwrap()),
                &mut output,
            );
            assert_eq!(
                output.as_slice(),
                bytes(v["expected_hmac"].as_str().unwrap())
            );
        }
        for v in data["name_vectors"].as_array().unwrap() {
            let key: [u8; 32] = bytes(v["key_hex"].as_str().unwrap()).try_into().unwrap();
            let fp: [u8; 32] = bytes(v["fingerprint_hex"].as_str().unwrap())
                .try_into()
                .unwrap();
            assert_eq!(
                derived_account_qr_name(&key, &fp).unwrap(),
                v["expected_name"].as_str().unwrap()
            );
        }
    }

    #[test]
    fn persona_rejection_is_bounded_and_accepts_no_modulo_bias() {
        let mut draws = 0;
        assert!(matches!(
            sample_name(|_, out| {
                draws += 1;
                out.fill(255);
            }),
            Err(MultiWalletError::Random)
        ));
        assert_eq!(draws, MAX_NAME_BLOCKS);
        let name = sample_name(|_, out| {
            out.fill(255);
            out[..4].copy_from_slice(&[240, 255, 0, 19]);
        })
        .unwrap();
        assert_eq!(
            name,
            format!("{} {}", VAULT_NAME_ADJECTIVES[0], VAULT_NAME_ARCHETYPES[19])
        );
    }

    #[test]
    fn synthetic_keys_reach_every_persona_with_distribution_within_chance() {
        let mut counts = std::collections::BTreeMap::<String, u64>::new();
        for i in 0u32..80_000 {
            let mut key = [0u8; 32];
            key[..4].copy_from_slice(&i.to_be_bytes());
            let name = derived_account_qr_name(&key, &[7; 32]).unwrap();
            *counts.entry(name).or_default() += 1;
        }
        assert_eq!(counts.len(), 400);
        let chi2: f64 = counts
            .values()
            .map(|n| (*n as f64 - 200.0).powi(2) / 200.0)
            .sum();
        assert!(chi2 < 600.0, "distribution chi2 {chi2}");
        // Names are not identifiers: independent fingerprints can collide among
        // 400 choices. Compare many, rather than requiring uniqueness.
        let names = (0u8..64)
            .map(|i| derived_account_qr_name(&[8; 32], &[i; 32]).unwrap())
            .collect::<std::collections::BTreeSet<_>>();
        assert!(names.len() > 45);
    }

    // Generate Dart's preflight from the Rust predicate, including its ZWJ
    // exception. Unpaired UTF-16 surrogates cannot occur in a Rust str.
    #[test]
    fn dart_wallet_name_policy_matches_rust() {
        use std::fmt::Write;

        let mut dart = format!(
            "// Generated by vizor-vault-store's dart_wallet_name_policy_matches_rust test.\n\
             // Regenerate with VAULT_GENERATE_NAME_POLICY=1 cargo test -p vizor-vault-store --lib dart_wallet_name_policy\n\
             const maximumCharacters = {WALLET_NAME_MAX_CHARS};\n\
             const maximumUtf8Bytes = {WALLET_NAME_MAX_BYTES};\n\
             final forbidden = RegExp(\n  r'['\n"
        );
        let mut start = None;
        // One sentinel past the last scalar closes the final range.
        let end = u32::from(char::MAX) + 1;
        for value in 0..=end {
            if value < end && char::from_u32(value).is_none_or(hidden) {
                start.get_or_insert(value);
            } else if let Some(first) = start.take() {
                write!(dart, "  r'\\u{{{first:x}}}").unwrap();
                if first + 1 < value {
                    write!(dart, "-\\u{{{:x}}}", value - 1).unwrap();
                }
                dart.push_str("'\n");
            }
        }
        dart.push_str("  r']',\n  unicode: true,\n);\n");
        let path = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../app/lib/features/wallet/state/vault_name_policy.g.dart"
        );
        if std::env::var("VAULT_GENERATE_NAME_POLICY").as_deref() == Ok("1") {
            std::fs::write(path, &dart).unwrap();
        }
        assert_eq!(std::fs::read_to_string(path).unwrap(), dart);
    }

    #[test]
    fn shared_grapheme_and_byte_boundary_vectors() {
        let fixture: serde_json::Value = serde_json::from_str(include_str!(
            "../../../../fixtures/app/vault_name_policy_v1.json"
        ))
        .unwrap();
        assert_eq!(fixture["unicode_version"], "16.0.0");
        assert_eq!(unicode_segmentation::UNICODE_VERSION, (16, 0, 0));
        for vector in fixture["vectors"].as_array().unwrap() {
            let input = vector["input"].as_str().unwrap();
            assert_eq!(input.len(), vector["utf8_bytes"].as_u64().unwrap() as usize);
            assert_eq!(
                input.graphemes(true).count(),
                vector["graphemes"].as_u64().unwrap() as usize,
                "{}",
                vector["id"]
            );
            assert_eq!(
                is_valid_wallet_name(input),
                vector["rust_valid"].as_bool().unwrap(),
                "{}",
                vector["id"]
            );
            assert_eq!(
                stored_wallet_name(input),
                vector["stored_rust_label"].as_str(),
                "{}",
                vector["id"]
            );
        }
    }

    #[test]
    fn accepts_emoji_marks_and_complex_scripts_on_every_platform() {
        for name in [
            "",
            "Vault One",
            "\u{2764}\u{FE0F}",
            "\u{2764}\u{FE0E} text",
            "\u{1F600}",
            "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}",
            "\u{1F44D}\u{1F3FD}",
            "\u{1F1F0}\u{1F1F7}",
            "\u{0E2A}\u{0E27}\u{0E31}\u{0E2A}\u{0E14}\u{0E35}",
            "\u{0928}\u{092E}\u{0938}\u{094D}\u{0924}\u{0947}",
            "\u{D55C}\u{AE00} \u{C9C0}\u{AC11}",
            "caf\u{00E9}",
            &"a".repeat(WALLET_NAME_MAX_CHARS),
            &"\u{AC00}".repeat(WALLET_NAME_MAX_CHARS),
        ] {
            assert!(is_valid_wallet_name(name), "{name:?}");
        }
    }

    #[test]
    fn rejects_hidden_unnormalized_padded_and_overlong_names() {
        for name in [
            " padded",
            "padded ",
            "\u{3000}",
            "line\nbreak",
            "tab\tname",
            "nul\u{0}",
            "del\u{7F}",
            "c1\u{85}",
            "left\u{202E}right",
            "mark\u{200E}",
            "zero\u{200B}width",
            "soft\u{00AD}hyphen",
            "bom\u{FEFF}",
            "tag\u{E0041}",
            "line\u{2028}sep",
            "para\u{2029}sep",
            "private\u{E000}",
            "plane\u{F0000}",
            "non\u{FDD0}char",
            "non\u{FFFE}char",
            "reserved\u{2065}",
            "reserved\u{E0080}",
            "e\u{0301}",
            &"a".repeat(WALLET_NAME_MAX_CHARS + 1),
            &"\u{AC00}".repeat(WALLET_NAME_MAX_BYTES / 3 + 1),
            &"\u{1F600}".repeat(WALLET_NAME_MAX_BYTES / 4 + 1),
        ] {
            assert!(!is_valid_wallet_name(name), "{name:?}");
        }
    }
}
