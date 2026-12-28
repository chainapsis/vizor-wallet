pub(crate) trait Write {
    type Error;
    fn write_all(&mut self, bytes: &[u8]) -> Result<(), Self::Error>;
}
use zeroize::{Zeroize, Zeroizing};

/// Copy directly into a checked allocation for a zeroizing owner.
pub(crate) fn copy_bytes(bytes: &[u8]) -> Result<Vec<u8>, crate::Error> {
    let mut owned = Vec::new();
    owned
        .try_reserve_exact(bytes.len())
        .map_err(|_| crate::Error::ResourceLimit)?;
    owned.extend_from_slice(bytes);
    Ok(owned)
}

/// Counts canonical Protobuf bytes without retaining the encoded value.
#[derive(Default)]
pub(crate) struct CountingWriter {
    len: usize,
}

impl CountingWriter {
    pub(crate) fn len(&self) -> usize {
        self.len
    }
}

impl Write for CountingWriter {
    type Error = ();

    fn write_all(&mut self, bytes: &[u8]) -> Result<(), Self::Error> {
        self.len = self.len.checked_add(bytes.len()).ok_or(())?;
        Ok(())
    }
}

/// A fixed-capacity Protobuf writer whose owned bytes are erased on every exit path.
///
/// Callers measure the canonical encoding first. Rejecting writes beyond that
/// measurement prevents reallocations from leaving superseded private copies.
pub(crate) struct SensitiveWriter {
    bytes: Option<Zeroizing<Vec<u8>>>,
    limit: usize,
}

impl SensitiveWriter {
    pub(crate) fn try_with_capacity(limit: usize) -> Result<Self, crate::Error> {
        #[cfg(test)]
        crate::signing_capacity_tests::observe_writer(limit);
        let mut bytes = Vec::new();
        bytes
            .try_reserve_exact(limit)
            .map_err(|_| crate::Error::ResourceLimit)?;
        Ok(Self {
            bytes: Some(Zeroizing::new(bytes)),
            limit,
        })
    }

    #[cfg(test)]
    pub(crate) fn with_capacity(limit: usize) -> Self {
        Self {
            bytes: Some(Zeroizing::new(Vec::with_capacity(limit))),
            limit,
        }
    }

    pub(crate) fn finish(mut self) -> Result<Zeroizing<Vec<u8>>, ()> {
        let bytes = self.bytes.take().ok_or(())?;
        if bytes.len() != self.limit {
            return Err(());
        }
        Ok(bytes)
    }
}

impl Write for SensitiveWriter {
    type Error = ();

    fn write_all(&mut self, incoming: &[u8]) -> Result<(), Self::Error> {
        let bytes = self.bytes.as_mut().ok_or(())?;
        let next = bytes.len().checked_add(incoming.len()).ok_or(())?;
        if next > self.limit || next > bytes.capacity() {
            return Err(());
        }
        bytes.extend_from_slice(incoming);
        Ok(())
    }
}

impl Drop for SensitiveWriter {
    fn drop(&mut self) {
        if let Some(bytes) = &mut self.bytes {
            bytes.zeroize();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sensitive_writer_never_grows_past_its_measured_capacity() {
        let mut writer = SensitiveWriter::with_capacity(3);
        writer.write_all(&[1, 2, 3]).unwrap();
        assert!(writer.write_all(&[4]).is_err());
        assert_eq!(writer.finish().unwrap().as_slice(), &[1, 2, 3]);
    }

    #[test]
    fn sensitive_writer_preserves_its_allocation_on_partial_and_rejected_writes() {
        let mut writer = SensitiveWriter::with_capacity(257);
        let capacity = writer.bytes.as_ref().unwrap().capacity();
        let allocation = writer.bytes.as_ref().unwrap().as_ptr();
        writer.write_all(&[0xa5; 128]).unwrap();
        assert_eq!(writer.bytes.as_ref().unwrap().capacity(), capacity);
        assert_eq!(writer.bytes.as_ref().unwrap().as_ptr(), allocation);
        assert!(writer.write_all(&[0x5a; 130]).is_err());
        assert_eq!(writer.bytes.as_ref().unwrap().len(), 128);
        assert_eq!(writer.bytes.as_ref().unwrap().capacity(), capacity);
        assert_eq!(writer.bytes.as_ref().unwrap().as_ptr(), allocation);
        writer.write_all(&[0x5a; 129]).unwrap();
        let bytes = writer.finish().unwrap();
        assert_eq!(bytes.len(), 257);
        assert_eq!(bytes.capacity(), capacity);
        assert_eq!(bytes.as_ptr(), allocation);
    }

    #[test]
    fn sensitive_writer_rejects_an_incomplete_encoding_without_reallocation() {
        let mut writer = SensitiveWriter::with_capacity(257);
        let capacity = writer.bytes.as_ref().unwrap().capacity();
        let allocation = writer.bytes.as_ref().unwrap().as_ptr();
        writer.write_all(&[0xa5; 128]).unwrap();
        assert_eq!(writer.bytes.as_ref().unwrap().capacity(), capacity);
        assert_eq!(writer.bytes.as_ref().unwrap().as_ptr(), allocation);
        assert!(writer.finish().is_err());
    }
}
