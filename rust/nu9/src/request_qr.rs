//! Public payment requests use the same fountain as Keystone. The bytes
//! registry item contains a CBOR byte string, not a PCZT or a text string.
use anyhow::{Result, anyhow, ensure};

pub fn encode(uri: &str, fragment_length: usize) -> Result<Vec<String>> {
    ensure!(fragment_length > 0 && !uri.is_empty());
    let mut cbor = Vec::new();
    minicbor::Encoder::new(&mut cbor).bytes(uri.as_bytes())?;
    let mut encoder = ur::Encoder::new(&cbor, fragment_length, "bytes")
        .map_err(|e| anyhow!("request encoder: {e}"))?;
    // The first pass of the fountain is systematic. Loop it at 5 fps so a
    // scanner can join anywhere and recover a missed part on the next pass.
    let count = encoder.fragment_count();
    ensure!(count > 1, "expected a multipart payment request");
    (0..count)
        .map(|_| {
            encoder
                .next_part()
                .map(|p| p.to_ascii_uppercase())
                .map_err(|e| anyhow!("request frame: {e}"))
        })
        .collect()
}

pub fn decode(parts: &[String]) -> Result<Vec<u8>> {
    let mut fountain = ur::Decoder::default();
    for frame in parts {
        let value = frame.to_ascii_lowercase();
        ensure!(value.starts_with("ur:bytes/"), "wrong registry type");
        fountain
            .receive(&value)
            .map_err(|e| anyhow!("request part: {e}"))?;
    }
    let cbor = fountain
        .message()
        .map_err(|e| anyhow!("request fountain: {e}"))?
        .ok_or_else(|| anyhow!("incomplete request"))?;
    let mut decoder = minicbor::Decoder::new(&cbor);
    let bytes = decoder.bytes()?;
    ensure!(decoder.position() == cbor.len(), "extra data after request");
    std::str::from_utf8(bytes)?;
    Ok(bytes.to_vec())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exact_bytes_at_every_join_position() {
        let uri = format!(
            "zcash:uregtest1CaseMatters?req-pqek={}aZ9_-",
            "K".repeat(1650)
        );
        let mut parts = encode(&uri, 140).unwrap();
        assert_eq!(parts.len(), 13);
        for (index, part) in parts.iter().enumerate() {
            assert!(part.starts_with(&format!("UR:BYTES/{}-13/", index + 1)));
            assert_eq!(part, &part.to_ascii_uppercase());
            assert!(part.len() <= 419, "exceeds level M v12 alphanumeric");
        }
        for _ in 0..parts.len() {
            parts.rotate_left(1);
            assert_eq!(decode(&parts).unwrap(), uri.as_bytes());
        }
    }

    #[test]
    fn refuses_missing_corrupt_and_wrong_type() {
        let mut parts = encode(&"test".repeat(420), 140).unwrap();
        assert!(decode(&parts[1..]).is_err());
        let original = parts[0].clone();
        parts[0] = original.replace("BYTES", "ZCASH-PCZT");
        assert!(decode(&parts).is_err());
        parts[0] = original;
        parts[0].pop();
        assert!(decode(&parts).is_err());
    }
}
