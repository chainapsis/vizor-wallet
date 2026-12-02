use std::panic;

use zeroize::Zeroizing;

use crate::wallet::secret_payload;

/// Owned bridge input whose buffer is erased even if its task is never polled.
#[flutter_rust_bridge::frb(opaque)]
pub struct SecretBytes {
    inner: Zeroizing<Vec<u8>>,
}

impl SecretBytes {
    pub(crate) fn as_slice(&self) -> &[u8] {
        self.inner.as_slice()
    }
}

/// Owned bridge input whose password is erased even if its task is never polled.
#[flutter_rust_bridge::frb(opaque)]
pub struct SecretString {
    inner: Zeroizing<String>,
}

impl SecretString {
    pub(crate) fn as_bytes(&self) -> &[u8] {
        self.inner.as_bytes()
    }
}

/// Protect decoded bytes before FRB captures them in a scheduled async task.
#[flutter_rust_bridge::frb(dart2rust(
    dart_type = "List<int>",
    dart_code = "({} is Uint8List ? {} : Uint8List.fromList({}))"
))]
pub fn decode_secret_bytes(raw: Vec<u8>) -> SecretBytes {
    SecretBytes {
        inner: Zeroizing::new(raw),
    }
}

/// Protect a decoded password before FRB captures it in a scheduled async task.
#[flutter_rust_bridge::frb(dart2rust(dart_type = "String", dart_code = "{}"))]
pub fn decode_secret_string(raw: String) -> SecretString {
    SecretString {
        inner: Zeroizing::new(raw),
    }
}

// FRB 2.11.1 requires both directions even for these input-only owners.
// Reverse conversion transfers the allocation to the encoder without copying it.
#[flutter_rust_bridge::frb(rust2dart(dart_type = "List<int>", dart_code = "{}"))]
pub fn encode_secret_bytes(mut raw: SecretBytes) -> Vec<u8> {
    std::mem::take(&mut *raw.inner)
}

#[flutter_rust_bridge::frb(rust2dart(dart_type = "String", dart_code = "{}"))]
pub fn encode_secret_string(mut raw: SecretString) -> String {
    std::mem::take(&mut *raw.inner)
}

fn catch<T>(f: impl FnOnce() -> Result<T, String> + panic::UnwindSafe) -> Result<T, String> {
    match panic::catch_unwind(f) {
        Ok(result) => result,
        Err(e) => Err(super::panic_message(e.as_ref())),
    }
}

/// Encrypt bytes into the app secure-storage payload format.
pub fn encrypt_secret_payload(
    plain_bytes: Vec<u8>,
    password: String,
    salt_base64: String,
) -> Result<String, String> {
    catch(|| {
        secret_payload::encrypt_payload_with_base64_salt(
            Zeroizing::new(plain_bytes),
            Zeroizing::new(password.into_bytes()),
            &salt_base64,
        )
    })
}

/// Decrypt the app secure-storage payload format into plaintext bytes.
pub fn decrypt_secret_payload(
    payload_json: String,
    password: String,
    salt_base64: String,
) -> Result<Vec<u8>, String> {
    catch(|| {
        let clear_text = secret_payload::decrypt_payload_with_base64_salt(
            payload_json.as_bytes(),
            Zeroizing::new(password.into_bytes()),
            &salt_base64,
        )?;
        Ok(clear_text.to_vec())
    })
}

/// Derive the base64-encoded password verifier used by Dart secure storage.
pub fn derive_secret_password_verifier(
    password: String,
    salt_base64: String,
) -> Result<String, String> {
    catch(|| {
        secret_payload::derive_password_verifier_base64(
            Zeroizing::new(password.into_bytes()),
            &salt_base64,
        )
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::frb_generated::{SseDecode, SseEncode};
    use flutter_rust_bridge::for_generated::{Dart2RustMessageSse, SseDeserializer, SseSerializer};

    fn wire_deserializer(value: impl SseEncode) -> SseDeserializer {
        let mut serializer = SseSerializer::new();
        value.sse_encode(&mut serializer);
        let wire = serializer.cursor.into_inner().into_boxed_slice();
        let len = i32::try_from(wire.len()).unwrap();
        let ptr = Box::into_raw(wire).cast::<u8>();
        // SAFETY: The boxed slice owns exactly `len` initialized, aligned bytes.
        // Transfer that allocation once to FRB, whose Vec owner releases it with
        // the same length/capacity and allocator. No pointer is used afterward.
        let message = unsafe { Dart2RustMessageSse::from_wire(ptr, len, len) };
        SseDeserializer::new(message)
    }

    #[test]
    fn generated_secret_bytes_decoder_preserves_the_existing_wire_format() {
        let bytes = vec![1, 0, 255, 128];
        let mut deserializer = wire_deserializer(bytes.clone());
        let protected = SecretBytes::sse_decode(&mut deserializer);
        deserializer.end();
        assert_eq!(protected.as_slice(), bytes);
        let ptr = protected.as_slice().as_ptr();
        let encoded = encode_secret_bytes(protected);
        assert_eq!(encoded.as_ptr(), ptr);
        assert_eq!(encoded, bytes);
    }

    #[test]
    fn generated_secret_string_decoder_preserves_the_existing_wire_format() {
        let password = "test-password".to_owned();
        let mut deserializer = wire_deserializer(password.clone());
        let protected = SecretString::sse_decode(&mut deserializer);
        deserializer.end();
        assert_eq!(protected.as_bytes(), password.as_bytes());
        let ptr = protected.as_bytes().as_ptr();
        let encoded = encode_secret_string(protected);
        assert_eq!(encoded.as_ptr(), ptr);
        assert_eq!(encoded, password);
    }
}
