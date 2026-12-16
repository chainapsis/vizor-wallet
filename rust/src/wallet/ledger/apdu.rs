use super::serializer::pack_derivation_path;

pub(crate) const ZCASH_CLA: u8 = 0xe0;
pub(crate) const GET_VK: u8 = 0x50;
pub(crate) const GET_VK_FIRST: u8 = 0x00;
pub(crate) const GET_VK_CONTINUE: u8 = 0x80;
pub(crate) const GET_VK_UFVK: u8 = 0x00;
const RESPONSE_OK: u16 = 0x9000;
pub(crate) const UFVK_RESPONSE_LIMIT: usize = 8 * 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ApduCommand {
    pub cla: u8,
    pub ins: u8,
    pub p1: u8,
    pub p2: u8,
    pub data: Vec<u8>,
}

pub(crate) fn ufvk_commands(
    account_index: u32,
    coin_type: u32,
) -> Result<(ApduCommand, ApduCommand), String> {
    if account_index >= 0x8000_0000 || coin_type >= 0x8000_0000 {
        return Err("Ledger account index and coin type must be below 2^31".into());
    }

    let account = 0x8000_0000 | account_index;
    let coin = 0x8000_0000 | coin_type;
    let mut request = pack_derivation_path(&[0x8000_0020, coin, account])?;
    request.extend_from_slice(&pack_derivation_path(&[0x8000_002c, coin, account])?);
    Ok((
        ApduCommand {
            cla: ZCASH_CLA,
            ins: GET_VK,
            p1: GET_VK_FIRST,
            p2: GET_VK_UFVK,
            data: request,
        },
        ApduCommand {
            cla: ZCASH_CLA,
            ins: GET_VK,
            p1: GET_VK_CONTINUE,
            p2: GET_VK_UFVK,
            data: Vec::new(),
        },
    ))
}

pub(crate) fn decode_raw_ufvk_responses(responses: &[Vec<u8>]) -> Result<String, String> {
    if responses.is_empty() {
        return Err("Ledger UFVK response is missing".into());
    }
    let chunks = responses
        .iter()
        .map(|response| decode_raw_response(response))
        .collect::<Result<Vec<_>, _>>()?;
    decode_ufvk_chunks(&chunks)
}

pub(crate) fn decode_ufvk_chunks(chunks: &[Vec<u8>]) -> Result<String, String> {
    let mut response = chunks.first().cloned().unwrap_or_default();
    if response.len() < 2 {
        return Err("Ledger UFVK response is missing its length prefix".into());
    }

    let key_len = u16::from_be_bytes([response[0], response[1]]) as usize;
    let expected_len = 2 + key_len;
    if expected_len > UFVK_RESPONSE_LIMIT {
        return Err(format!(
            "Ledger UFVK response declares an unreasonable length: {key_len} bytes"
        ));
    }

    for chunk in chunks.iter().skip(1) {
        if response.len() >= expected_len {
            return Err("Ledger UFVK response contains trailing chunks".into());
        }
        if chunk.is_empty() {
            return Err("Ledger UFVK response ended before the declared length".into());
        }
        response.extend_from_slice(chunk);
    }
    if response.len() < expected_len {
        return Err("Ledger UFVK response ended before the declared length".into());
    }
    if response.len() != expected_len {
        return Err("Ledger UFVK response contains trailing bytes".into());
    }

    String::from_utf8(response[2..].to_vec())
        .map_err(|_| "Ledger UFVK response is not valid UTF-8".into())
}

pub(crate) fn decode_raw_response(response: &[u8]) -> Result<Vec<u8>, String> {
    if response.len() < 2 {
        return Err("Ledger APDU response was too short to contain a status word".into());
    }
    let status = u16::from_be_bytes([response[response.len() - 2], response[response.len() - 1]]);
    if status != RESPONSE_OK {
        return Err(map_status_word(status));
    }
    Ok(response[..response.len() - 2].to_vec())
}

const STATUS_PREFIX: &str = "ledger_status_";

/// Every device status error starts with a stable `ledger_status_xxxx: `
/// prefix so callers classify by code; the text after it is for diagnostics.
pub(crate) fn map_status_word(status: u16) -> String {
    format!("{STATUS_PREFIX}{status:04x}: {}", status_word_text(status))
}

/// Reads the status word back out of an error produced by [`map_status_word`],
/// including when it is embedded in a longer message.
pub(crate) fn ledger_status_word(error: &str) -> Option<u16> {
    let (_, rest) = error.split_once(STATUS_PREFIX)?;
    let (code, _) = rest.split_once(':')?;
    if code.len() != 4
        || !code
            .bytes()
            .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
    {
        return None;
    }
    u16::from_str_radix(code, 16).ok()
}

fn status_word_text(status: u16) -> String {
    match status {
        // The Zcash app aliases 0x6982 to both SecurityStatusNotSatisfied and
        // NothingReceived; both mean the device must be unlocked again.
        0x5515 | 0x6982 | 0x5303 => {
            "Ledger device is locked; unlock it and reopen the Zcash app".into()
        }
        0x63c0 => "A wrong Ledger PIN was entered; unlock your Ledger".into(),
        0x5501 => "Ledger request was rejected on the device".into(),
        0x6985 => "Ledger request was rejected or the PCZT was not finalized".into(),
        0x5502 => "Ledger device PIN is not set".into(),
        0x5223 => "Ledger device returned an internal error".into(),
        0x6601 => "Ledger device is busy switching apps; retry shortly".into(),
        0x6700 => "Ledger Zcash app rejected the command length".into(),
        0x670a => "Ledger app-open request did not include an app name".into(),
        0x6807 => "The Zcash app is not installed on this Ledger".into(),
        0x6901 => "Ledger display is busy starting a review; retry shortly".into(),
        0x6a80 => "Ledger rejected the PCZT data or key path".into(),
        0x6a84 => "Ledger ran out of memory for this transaction; try a smaller amount".into(),
        0x6b00 => "Ledger Zcash app rejected the command parameters".into(),
        0x6e00 => "Ledger device does not support this command class".into(),
        0x6d00 => "The running Ledger app does not support this command".into(),
        0x6f00 => "Ledger Zcash app reported a technical problem".into(),
        0x6f01 => "Ledger Zcash app could not parse the transaction version".into(),
        0x6f02 => "Ledger Zcash app could not parse the transaction".into(),
        0x6f03 => "Ledger random number generator failed".into(),
        0x6faa => "Ledger Zcash app halted; close and reopen the app".into(),
        0xb007 => "Ledger Zcash app is in the wrong state; close and reopen the app".into(),
        _ => format!("Ledger Zcash app returned status 0x{status:04x}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ufvk_plan_matches_the_zcash_app_protocol() {
        let (first, continuation) = ufvk_commands(7, 133).unwrap();
        assert_eq!(
            (first.cla, first.ins, first.p1, first.p2),
            (0xe0, 0x50, 0, 0)
        );
        assert_eq!(
            first.data,
            hex::decode("03800000208000008580000007038000002c8000008580000007").unwrap()
        );
        assert_eq!(
            ufvk_commands(7, 1).unwrap().0.data,
            hex::decode("03800000208000000180000007038000002c8000000180000007").unwrap()
        );
        assert_eq!(
            (
                continuation.cla,
                continuation.ins,
                continuation.p1,
                continuation.p2
            ),
            (0xe0, 0x50, 0x80, 0)
        );
        assert!(continuation.data.is_empty());
    }

    #[test]
    fn raw_ufvk_responses_are_status_checked_and_reassembled() {
        let responses = vec![
            vec![0, 5, b'u', b'v', 0x90, 0],
            vec![b'i', b'e', b'w', 0x90, 0],
        ];
        assert_eq!(decode_raw_ufvk_responses(&responses).unwrap(), "uview");
        assert!(decode_raw_ufvk_responses(&[vec![0x69, 0x85]])
            .unwrap_err()
            .contains("rejected"));
        assert!(decode_raw_ufvk_responses(&[vec![0, 5, b'u', 0x90, 0]])
            .unwrap_err()
            .contains("before the declared length"));
        assert!(
            decode_raw_ufvk_responses(&[vec![0, 5, b'u', 0x90, 0], vec![0x90, 0],])
                .unwrap_err()
                .contains("before the declared length")
        );
    }

    #[test]
    fn every_status_word_error_carries_its_code_prefix() {
        for status in [
            0x5515, 0x6982, 0x5303, 0x63c0, 0x5501, 0x6985, 0x5502, 0x5223, 0x6601, 0x6700, 0x670a,
            0x6807, 0x6901, 0x6a80, 0x6a84, 0x6b00, 0x6e00, 0x6d00, 0x6f00, 0x6f01, 0x6f02, 0x6f03,
            0x6faa, 0xb007, 0x6400,
        ] {
            let error = map_status_word(status);
            assert!(
                error.starts_with(&format!("ledger_status_{status:04x}: ")),
                "{error}"
            );
            assert_eq!(ledger_status_word(&error), Some(status));
        }
        assert_eq!(
            map_status_word(0x6a80),
            "ledger_status_6a80: Ledger rejected the PCZT data or key path"
        );
        assert_eq!(
            map_status_word(0x6a84),
            "ledger_status_6a84: Ledger ran out of memory for this transaction; try a smaller amount"
        );
        assert_eq!(
            map_status_word(0x6400),
            "ledger_status_6400: Ledger Zcash app returned status 0x6400"
        );
    }

    #[test]
    fn status_word_is_read_only_from_a_well_formed_prefix() {
        assert_eq!(
            ledger_status_word(
                "Ledger did not become ready in Zcash after switching apps: ledger_status_6601: busy"
            ),
            Some(0x6601)
        );
        assert_eq!(
            ledger_status_word(&decode_raw_response(&[0x6a, 0x80]).unwrap_err()),
            Some(0x6a80)
        );
        for error in [
            "Ledger request was rejected or the PCZT was not finalized",
            "User rejected (0x6985)",
            "ledger_status_6A80: uppercase",
            "ledger_status_6a8: short",
            "ledger_status_6a80 missing colon",
            "ledger_status_",
        ] {
            assert_eq!(ledger_status_word(error), None, "{error}");
        }
    }
}
