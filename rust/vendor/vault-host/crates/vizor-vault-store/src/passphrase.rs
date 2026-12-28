//! Bounded native ownership for one standard BIP39 passphrase context.

use std::str;

use unicode_normalization::UnicodeNormalization;
use zeroize::Zeroizing;

use crate::native_vault::VaultError;

pub const MAX_RAW_PASSPHRASE_BYTES: usize = 256;
pub const MAX_NORMALIZED_PASSPHRASE_BYTES: usize = 1024;

/// Owns one NFKD-normalized BIP39 passphrase for a native-only session.
///
/// Construction consumes a zeroizing raw UTF-8 buffer. Invalid input and both
/// size-limit failures erase that buffer on return. This type exposes no text,
/// byte, serialization, `Clone`, or `Debug` API.
pub struct NativePassphrase {
    normalized: Zeroizing<String>,
}

impl NativePassphrase {
    pub fn from_utf8(raw: Zeroizing<Vec<u8>>) -> Result<Self, VaultError> {
        if raw.len() > MAX_RAW_PASSPHRASE_BYTES {
            return Err(VaultError::PassphraseLimit);
        }
        let raw_utf8 =
            str::from_utf8(raw.as_slice()).map_err(|_| VaultError::InvalidPassphraseEncoding)?;
        // Fill one bounded allocation. A growing String would free earlier
        // partial copies of the passphrase without erasing them.
        let mut normalized = Zeroizing::new(String::with_capacity(MAX_NORMALIZED_PASSPHRASE_BYTES));
        for character in raw_utf8.nfkd() {
            if normalized.len() + character.len_utf8() > MAX_NORMALIZED_PASSPHRASE_BYTES {
                return Err(VaultError::PassphraseLimit);
            }
            normalized.push(character);
        }
        Ok(Self { normalized })
    }

    /// Compares two already-normalized native owners without exposing either
    /// passphrase to the caller.
    pub fn equivalent(&self, other: &Self) -> bool {
        self.normalized == other.normalized
    }

    pub(crate) fn normalized(&self) -> &str {
        self.normalized.as_str()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn owned(value: &[u8]) -> Zeroizing<Vec<u8>> {
        Zeroizing::new(value.to_vec())
    }

    #[test]
    fn rejects_invalid_utf8_and_raw_oversize_without_truncation() {
        assert!(matches!(
            NativePassphrase::from_utf8(owned(&[0xff])),
            Err(VaultError::InvalidPassphraseEncoding)
        ));
        assert!(NativePassphrase::from_utf8(owned(&vec![b'a'; 256])).is_ok());
        assert!(matches!(
            NativePassphrase::from_utf8(owned(&vec![b'a'; 257])),
            Err(VaultError::PassphraseLimit)
        ));
    }

    #[test]
    fn normalized_bound_is_exact_and_checked_after_nfkd() {
        // U+FDFA has a 33-byte NFKD form. Thirty-one copies plus one ASCII
        // byte normalize to exactly 1,024 bytes from only 94 raw bytes.
        let exact = format!("{}a", "\u{fdfa}".repeat(31));
        let accepted = NativePassphrase::from_utf8(owned(exact.as_bytes())).unwrap();
        assert_eq!(accepted.normalized.len(), MAX_NORMALIZED_PASSPHRASE_BYTES);

        let over = format!("{}ab", "\u{fdfa}".repeat(31));
        assert!(matches!(
            NativePassphrase::from_utf8(owned(over.as_bytes())),
            Err(VaultError::PassphraseLimit)
        ));
    }

    #[test]
    fn normalization_is_standard_nfkd_without_trim_or_case_fold() {
        let composed = NativePassphrase::from_utf8(owned("Café".as_bytes())).unwrap();
        let decomposed = NativePassphrase::from_utf8(owned("Cafe\u{301}".as_bytes())).unwrap();
        assert!(composed.equivalent(&decomposed));

        let spaced = NativePassphrase::from_utf8(owned(" Café ".as_bytes())).unwrap();
        let uppercase = NativePassphrase::from_utf8(owned("CAFÉ".as_bytes())).unwrap();
        assert!(!spaced.equivalent(&composed));
        assert!(!uppercase.equivalent(&composed));
        assert_eq!(spaced.normalized(), " Cafe\u{301} ");
    }

    #[test]
    fn normalization_matches_bip39_byte_for_byte() {
        let exact = format!("{}a", "\u{fdfa}".repeat(31));
        let inputs = [
            "",
            "plain ascii passphrase",
            " Café ",
            "Cafe\u{301}",
            "한글 비밀 문구",
            "\u{1112}\u{1161}\u{11ab}",
            "ㅎㅏㄴ",
            "Ａｂｃ①ﬁ",
            "\u{212b}ngström",
            "a\u{301}\u{316}",
            "열쇠🔑 키",
            exact.as_str(),
        ];
        for input in inputs {
            let mut expected = std::borrow::Cow::Borrowed(input);
            bip39::Mnemonic::normalize_utf8_cow(&mut expected);
            let actual = NativePassphrase::from_utf8(owned(input.as_bytes())).unwrap();
            assert_eq!(actual.normalized(), expected.as_ref(), "{input:?}");
        }
    }

    #[test]
    fn normalization_never_reallocates_its_owner() {
        let korean = "한글 비밀 문구".repeat(4);
        let exact = format!("{}a", "\u{fdfa}".repeat(31));
        for input in [korean.as_str(), exact.as_str(), "Café", "ascii"] {
            let accepted = NativePassphrase::from_utf8(owned(input.as_bytes())).unwrap();
            assert_eq!(
                accepted.normalized.capacity(),
                MAX_NORMALIZED_PASSPHRASE_BYTES
            );
        }
    }
}
