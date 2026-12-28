//! Public rc.3 KAT controls for the same smallest-counter policy used by Common #905.

use super::*;

const KEY: &[u8; 40] = include_bytes!("../../../../fixtures/pq/bonsai-counter-key.bin");
const MESSAGE: &[u8; 32] = include_bytes!("../../../../fixtures/pq/bonsai-counter-message.bin");
const FIRST: &[u8] = include_bytes!("../../../../fixtures/pq/bonsai-first-counter.sig");
const SECOND: &[u8] = include_bytes!("../../../../fixtures/pq/bonsai-second-counter.sig");

#[test]
fn signature_results_refuse_a_valid_signature_that_skips_the_first_counter() {
    let message = SigningMessage {
        public_key: KEY.to_vec(),
        digest: *MESSAGE,
        context: b"",
    };
    for signature in [FIRST, SECOND] {
        transparent::pq::verify(ParameterSet::Bonsai, KEY, MESSAGE, b"", signature).unwrap();
    }
    assert_eq!(verify_signature_result(&message, FIRST), Ok(()));
    assert_eq!(
        verify_signature_result(&message, SECOND),
        Err(PqError::Signing)
    );
    assert_eq!(
        verify_signature_result(&message, &FIRST[..FIRST.len() - 1]),
        Err(PqError::Signing)
    );
    let mut wrong = message;
    wrong.digest[0] ^= 1;
    assert_eq!(
        verify_signature_result(&wrong, FIRST),
        Err(PqError::Signing)
    );
}
