//! Small Protobuf codec for the closed, ordered schemas in this workspace.
//! Encoding measures first, then emits directly into one zeroizing allocation.
//! Decoding borrows length-delimited fields. Callers read fields in schema
//! order and finish each message to reject unknown or duplicate fields.
use crate::{
    Error,
    sensitive::{CountingWriter, SensitiveWriter, Write},
};
use sha2::{Digest, Sha256};
use zeroize::Zeroizing;

mod body;
pub(crate) use body::{account, decode_frame, decode_pending, pq_keys, request, response};

type Result<T> = std::result::Result<T, Error>;
const INVALID: Error = Error::InvalidProtobuf;

/// Count without retaining the canonical bytes.
pub fn encoded_len(emit: impl Fn(&mut Writer<'_>) -> Result<()>) -> Result<usize> {
    let mut count = CountingWriter::default();
    emit(&mut Writer(&mut count))?;
    Ok(count.len())
}

/// The closure must emit the same canonical message on every pass.
pub fn encode(
    limit: usize,
    emit: impl Fn(&mut Writer<'_>) -> Result<()>,
) -> Result<Zeroizing<Vec<u8>>> {
    let size = encoded_len(&emit)?;
    if size > limit {
        return Err(Error::EnvelopeTooLarge(size));
    }
    let mut sink = SensitiveWriter::try_with_capacity(size)?;
    emit(&mut Writer(&mut sink))?;
    sink.finish().map_err(|_| INVALID)
}

/// Hash the same bounded canonical stream as encode without collecting
/// another copy of the message. Nested fields still use exact wire lengths.
pub fn sha256(
    domain: &[u8],
    limit: usize,
    emit: impl Fn(&mut Writer<'_>) -> Result<()>,
) -> Result<[u8; 32]> {
    struct Sink {
        remaining: usize,
        digest: Sha256,
    }
    impl Write for Sink {
        type Error = ();
        fn write_all(&mut self, bytes: &[u8]) -> std::result::Result<(), ()> {
            self.remaining = self.remaining.checked_sub(bytes.len()).ok_or(())?;
            self.digest.update(bytes);
            Ok(())
        }
    }
    let size = encoded_len(&emit)?;
    if size > limit {
        return Err(Error::EnvelopeTooLarge(size));
    }
    let mut sink = Sink {
        remaining: size,
        digest: Sha256::new().chain_update(domain),
    };
    emit(&mut Writer(&mut sink))?;
    if sink.remaining != 0 {
        return Err(INVALID);
    }
    Ok(sink.digest.finalize().into())
}

/// Stream a domain-separated canonical preimage into SHA-256. No second
/// PCZT-sized buffer is allocated, even on the reject path.
pub(crate) fn hash(
    domain: &[u8],
    limit: usize,
    emit: impl FnOnce(&mut Writer<'_>) -> Result<()>,
) -> Result<[u8; 32]> {
    struct HashWriter {
        state: Sha256,
        length: CountingWriter,
    }
    impl Write for HashWriter {
        type Error = ();
        fn write_all(&mut self, bytes: &[u8]) -> std::result::Result<(), ()> {
            self.length.write_all(bytes)?;
            self.state.update(bytes);
            Ok(())
        }
    }
    let mut sink = HashWriter {
        state: Sha256::new_with_prefix(domain),
        length: CountingWriter::default(),
    };
    emit(&mut Writer(&mut sink))?;
    if sink.length.len() > limit {
        return Err(Error::EnvelopeTooLarge(sink.length.len()));
    }
    Ok(sink.state.finalize().into())
}

fn tag(field: u32, wire: u32) -> Result<u64> {
    if field == 0 || field > 0x1fff_ffff {
        return Err(INVALID);
    }
    Ok(((field << 3) | wire).into())
}

/// Tags must be emitted in ascending order, repeated fields contiguously.
pub struct Writer<'a>(pub(crate) &'a mut dyn Write<Error = ()>);
impl Writer<'_> {
    fn varint(&mut self, mut value: u64) -> Result<()> {
        while value >= 128 {
            self.0
                .write_all(&[(value as u8) | 128])
                .map_err(|_| INVALID)?;
            value >>= 7;
        }
        self.0.write_all(&[value as u8]).map_err(|_| INVALID)
    }

    /// Explicit presence, including zero.
    pub fn uint(&mut self, field: u32, value: u64) -> Result<()> {
        self.varint(tag(field, 0)?)?;
        self.varint(value)
    }

    /// Scalar field with proto3 default omission.
    pub fn number(&mut self, field: u32, value: u32) -> Result<()> {
        if value != 0 {
            self.uint(field, value.into())?;
        }
        Ok(())
    }

    fn header(&mut self, field: u32, len: usize) -> Result<()> {
        self.varint(tag(field, 2)?)?;
        self.varint(u32::try_from(len).map_err(|_| Error::ResourceLimit)?.into())
    }

    pub fn bytes(&mut self, field: u32, data: &[u8]) -> Result<()> {
        self.header(field, data.len())?;
        self.0.write_all(data).map_err(|_| INVALID)
    }

    pub fn nested(
        &mut self,
        field: u32,
        emit: impl Fn(&mut Writer<'_>) -> Result<()>,
    ) -> Result<()> {
        self.header(field, encoded_len(&emit)?)?;
        emit(self)
    }
}

#[derive(Clone, Copy)]
pub struct Reader<'a>(&'a [u8]);
impl<'a> Reader<'a> {
    pub fn new(data: &'a [u8]) -> Self {
        Self(data)
    }

    fn varint(&mut self) -> Result<u64> {
        let mut value = 0;
        for shift in (0..=63).step_by(7) {
            let (&byte, rest) = self.0.split_first().ok_or(INVALID)?;
            self.0 = rest;
            if (shift == 63 && byte > 1) || (shift > 0 && byte == 0) {
                return Err(INVALID);
            }
            value |= u64::from(byte & 127) << shift;
            if byte < 128 {
                return Ok(value);
            }
        }
        Err(INVALID)
    }

    fn has(&self, tag: u64) -> Result<bool> {
        let mut peek = *self;
        Ok(!self.0.is_empty() && peek.varint()? == tag)
    }
    pub fn has_bytes(&self, field: u32) -> Result<bool> {
        self.has(tag(field, 2)?)
    }

    /// Read a required unsigned integer, including explicit zero.
    pub fn uint(&mut self, field: u32) -> Result<u64> {
        if self.varint()? != tag(field, 0)? {
            return Err(INVALID);
        }
        self.varint()
    }

    /// Read a proto3 scalar. An explicit default is noncanonical.
    pub fn number(&mut self, field: u32) -> Result<u32> {
        if !self.has(tag(field, 0)?)? {
            return Ok(0);
        }
        let n = u32::try_from(self.uint(field)?).map_err(|_| INVALID)?;
        if n == 0 {
            return Err(INVALID);
        }
        Ok(n)
    }

    pub fn bytes(&mut self, field: u32) -> Result<&'a [u8]> {
        if self.varint()? != tag(field, 2)? {
            return Err(INVALID);
        }
        let length = u32::try_from(self.varint()?).map_err(|_| INVALID)? as usize;
        let (value, rest) = self.0.split_at_checked(length).ok_or(INVALID)?;
        self.0 = rest;
        Ok(value)
    }
    pub fn fixed<const N: usize>(&mut self, field: u32) -> Result<[u8; N]> {
        self.bytes(field)?
            .try_into()
            .map_err(|_| Error::InvalidFixedLength { expected: N })
    }
    pub fn string(&mut self, field: u32) -> Result<&'a str> {
        std::str::from_utf8(self.bytes(field)?).map_err(|_| INVALID)
    }
    pub fn repeated(&mut self, field: u32, max: usize) -> Result<Vec<&'a [u8]>> {
        let mut items = Vec::new();
        while self.has_bytes(field)? {
            if items.len() == max {
                return Err(Error::ResourceLimit);
            }
            items.try_reserve(1).map_err(|_| Error::ResourceLimit)?;
            items.push(self.bytes(field)?);
        }
        Ok(items)
    }
    pub fn finish(self) -> Result<()> {
        if self.0.is_empty() {
            Ok(())
        } else {
            Err(INVALID)
        }
    }
}

#[cfg(test)]
mod tests;
