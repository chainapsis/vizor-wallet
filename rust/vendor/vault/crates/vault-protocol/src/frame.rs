//! Bounded binary frame codec. The encoded bytes are the QR Byte segment.
use super::*;
const CRC: Crc<u32> = Crc::<u32>::new(&CRC_32_ISO_HDLC);
type Bytes = Zeroizing<Vec<u8>>;

fn put(out: &mut Vec<u8>, key: u8, mut n: usize) {
    out.push(key);
    while n >= 128 {
        out.push(n as u8 | 128);
        n >>= 7;
    }
    out.push(n as u8);
}
fn take(input: &mut &[u8], key: u8) -> Result<usize, Error> {
    let mut rest = input.strip_prefix(&[key]).ok_or(Error::InvalidQrFrame)?;
    let mut v = 0;
    for shift in [0, 7, 14] {
        let (&b, next) = rest.split_first().ok_or(Error::InvalidQrFrame)?;
        v |= usize::from(b & 127) << shift;
        if b < 128 {
            if shift > 0 && b == 0 {
                return Err(Error::InvalidQrFrame);
            }
            *input = next;
            return Ok(v);
        }
        rest = next;
    }
    Err(Error::InvalidQrFrame)
}
fn fixed(input: &mut &[u8], key: u8) -> Result<u32, Error> {
    let bytes = input
        .get(..5)
        .filter(|b| b[0] == key)
        .ok_or(Error::InvalidQrFrame)?;
    *input = &input[5..];
    Ok(u32::from_le_bytes([bytes[1], bytes[2], bytes[3], bytes[4]]))
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) struct Meta {
    len: usize,
    checksum: u32,
    k: usize,
}
impl Meta {
    // Each shard consists of an integral number of little-endian GF16 symbols.
    fn size(self) -> usize {
        self.len.div_ceil(2 * self.k) * 2
    }
}
pub struct QrFrameEncoder {
    kind: MessageKind,
    meta: Meta,
    data: Bytes,
    packing: usize,
    emitted: usize,
}
impl QrFrameEncoder {
    pub fn new(message: &Message, piece: usize) -> Result<Self, Error> {
        if message.message_type() == MessageKind::Account {
            return Self::for_account(message);
        }
        Self::build(
            message.message_type(),
            &message.encode_sensitive()?,
            piece,
            None,
        )
    }
    pub fn from_encoded_message(
        kind: MessageKind,
        body: &[u8],
        piece: usize,
    ) -> Result<Self, Error> {
        Message::decode_for_kind(kind, body)?;
        Self::build(
            kind,
            body,
            if kind == MessageKind::Account {
                MAX_FRAGMENT_DATA_BYTES
            } else {
                piece
            },
            None,
        )
    }
    pub fn for_account(message: &Message) -> Result<Self, Error> {
        if message.message_type() != MessageKind::Account {
            return Err(Error::UnsupportedRequest);
        }
        Self::build(
            MessageKind::Account,
            &message.encode_sensitive()?,
            MAX_FRAGMENT_DATA_BYTES,
            None,
        )
    }
    pub fn for_account_multipart(message: &Message, piece: usize) -> Result<Self, Error> {
        if message.message_type() != MessageKind::Account {
            return Err(Error::UnsupportedRequest);
        }
        let body = message.encode_sensitive()?;
        if piece == 0 || piece >= body.len() {
            return Err(Error::FragmentDataLimit(piece));
        }
        Self::build(
            MessageKind::Account,
            &body,
            piece,
            Some(body.len().div_ceil(piece)),
        )
    }
    pub fn for_signing_round_request(
        request: &signing_round::SigningRoundRequest,
        piece: usize,
    ) -> Result<Self, Error> {
        Self::build(
            MessageKind::RoundRequest,
            &request.encode_sensitive()?,
            piece,
            None,
        )
    }
    pub fn for_signing_round_response(
        response: &signing_round::SigningRoundResponse,
        piece: usize,
    ) -> Result<Self, Error> {
        Self::build(
            MessageKind::RoundResponse,
            &response.encode_sensitive()?,
            piece,
            None,
        )
    }
    fn build(
        kind: MessageKind,
        body: &[u8],
        piece: usize,
        account_frames: Option<usize>,
    ) -> Result<Self, Error> {
        if !(2..=MAX_FRAGMENT_DATA_BYTES).contains(&piece) {
            return Err(Error::FragmentDataLimit(piece));
        }
        let limits = kind.codec_limits();
        if kind == MessageKind::Account && body.len() > crate::MAX_ACCOUNT_BODY_BYTES {
            return Err(Error::ResourceLimit);
        }
        let len = body.len();
        if len == 0 || len > limits.envelope_bytes {
            return Err(Error::EnvelopeTooLarge(len));
        }
        let mut count = len.div_ceil(piece & !1);
        let mut packing = 1;
        match kind {
            MessageKind::Account => {
                count = account_frames.unwrap_or(1);
                if [2, 4, 8].contains(&count) {
                    packing = 8 / count;
                }
            }
            MessageKind::RoundResponse if piece == signing_limits::RESPONSE_FRAGMENT_BYTES => {
                count = body.len().div_ceil(piece);
                if count <= MAX_FRAGMENT_COUNT as usize / 2 {
                    packing = 2;
                }
            }
            MessageKind::RoundRequest if count > 1 && count <= 128 && piece >= 128 => {
                packing = 2;
            }
            _ => {}
        }
        let k = count * packing;
        if k == 0 || k > limits.source_parts as usize || k > len.div_ceil(2) {
            return Err(Error::FragmentCountLimit(k as u32));
        }
        let meta = Meta {
            len,
            checksum: CRC.checksum(body),
            k,
        };
        if meta.size() * packing > MAX_FRAGMENT_DATA_BYTES {
            return Err(Error::FragmentDataLimit(meta.size() * packing));
        }
        let mut data = Zeroizing::new(vec![0; k * meta.size()]);
        data[..len].copy_from_slice(body);
        Ok(Self {
            kind,
            meta,
            data,
            packing,
            emitted: 0,
        })
    }
    pub fn packing(&self) -> usize {
        self.packing
    }
    pub fn with_packing(mut self, packing: usize) -> Result<Self, Error> {
        if packing == 0 || packing > self.packing || !self.meta.k.is_multiple_of(packing) {
            return Err(Error::InvalidQrFrame);
        }
        self.packing = packing;
        self.emitted = 0;
        Ok(self)
    }
    pub fn fragment_count(&self) -> usize {
        self.meta.k / self.packing
    }
    pub fn frame_with_sequence(&self, seq: u32) -> Result<Zeroizing<Vec<u8>>, Error> {
        let count = self.fragment_count();
        if seq == 0 || seq as usize > if count == 1 { 1 } else { count * 2 } {
            return Err(Error::SequenceNumberLimit(seq));
        }
        let first = (seq as usize - 1) * self.packing;
        let size = self.meta.size();
        let mut out = Zeroizing::new(Vec::with_capacity(size * self.packing + MAX_QR_OVERHEAD));
        out.extend_from_slice(&[8, 1, 16, self.kind as u8]);
        put(&mut out, 24, self.meta.len);
        out.push(37);
        out.extend_from_slice(&self.meta.checksum.to_le_bytes());
        put(&mut out, 40, self.meta.k);
        put(&mut out, 48, first);
        put(&mut out, 58, size * self.packing);
        for index in first..first + self.packing {
            if index < self.meta.k {
                out.extend_from_slice(&self.data[index * size..(index + 1) * size]);
            } else {
                let base = out.len();
                out.resize(base + size, 0);
                erasure::parity(&self.data, index, &mut out[base..]);
            }
        }
        let crc = CRC.checksum(&out);
        out.push(69);
        out.extend_from_slice(&crc.to_le_bytes());
        Ok(out)
    }
    pub fn next_frame(&mut self) -> Result<Zeroizing<Vec<u8>>, Error> {
        let n = self.fragment_count();
        if self.emitted >= if n == 1 { 1 } else { 2 * n } {
            return Err(Error::EncoderExhausted);
        }
        let frame = self.frame_with_sequence((self.emitted + 1) as u32)?;
        self.emitted += 1;
        Ok(frame)
    }
}

fn parse(
    raw: &[u8],
    family: MessageKind,
    limits: QrAdmissionLimits,
) -> Result<(Meta, usize, &[u8]), Error> {
    let mut input = raw
        .strip_prefix(&[8, 1, 16, family as u8])
        .ok_or(Error::InvalidQrFrame)?;
    let len = take(&mut input, 24)?;
    let checksum = fixed(&mut input, 37)?;
    let k = take(&mut input, 40)?;
    let first = take(&mut input, 48)?;
    let bytes = take(&mut input, 58)?;
    if bytes == 0 || bytes > MAX_FRAGMENT_DATA_BYTES {
        return Err(Error::FragmentDataLimit(bytes));
    }
    if input.len() != bytes + 5 {
        return Err(Error::InvalidQrFrame);
    }
    let (payload, mut end) = input.split_at(bytes);
    if fixed(&mut end, 69)? != CRC.checksum(&raw[..raw.len() - 5]) {
        return Err(Error::InvalidQrFrame);
    }
    if len == 0
        || len > limits.envelope_bytes
        || family == MessageKind::Account && len > crate::MAX_ACCOUNT_BODY_BYTES
    {
        return Err(Error::ClaimedMessageLength(len as u32));
    }
    if k == 0 || k > limits.source_parts as usize || k > len.div_ceil(2) {
        return Err(Error::FragmentCountLimit(k as u32));
    }
    let meta = Meta { len, checksum, k };
    let size = meta.size();
    let packing = bytes / size;
    if !matches!(packing, 1 | 2 | 4)
        || (packing == 4 && family != MessageKind::Account)
        || !k.is_multiple_of(packing)
        || !first.is_multiple_of(packing)
        || !bytes.is_multiple_of(size)
        || first >= 2 * k
        || first % k + packing > k
        || k == 1 && first > 0
    {
        return Err(Error::InvalidQrFrame);
    }
    Ok((meta, first, payload))
}

/// Check a captured display slot against its expected primary cycle.
/// This does not authorize scanning or signing.
pub fn is_primary_frame(bytes: &[u8], kind: MessageKind, index: usize, count: usize) -> bool {
    let Ok((meta, first, payload)) = parse(bytes, kind, kind.codec_limits()) else {
        return false;
    };
    let packing = payload.len() / meta.size();
    index < count && count.checked_mul(packing) == Some(meta.k) && first == index * packing
}

impl BoundedQrReassembler {
    pub(super) fn ingest<T>(
        &mut self,
        family: MessageKind,
        fragment: &[u8],
        decode: impl FnOnce(&[u8]) -> Result<T, Error>,
    ) -> Result<BoundedReceiveStatus<T>, Error> {
        let (meta, first, payload) = parse(fragment, family, self.limits)?;
        if self.metadata.is_some_and(|m| m != meta) {
            return Err(Error::MixedSession);
        }
        self.metadata = Some(meta);
        let previous = self.rows.len();
        for (i, shard) in payload.chunks_exact(meta.size()).enumerate() {
            let id = first + i;
            if let Some(old) = self.rows.get(&id) {
                if old.as_slice() != shard {
                    return Err(Error::MixedSession);
                }
            } else if self.rows.len() < meta.k {
                self.rows.insert(id, Zeroizing::new(shard.to_vec()));
            }
        }
        if previous == self.rows.len() {
            return Ok(BoundedReceiveStatus::Duplicate {
                unique_fragments: previous,
                expected_fragments: meta.k as u32,
            });
        }
        self.unique += 1;
        if self.unique > self.limits.unique_fragments {
            return Err(Error::UniqueFragmentLimit);
        }
        if self.rows.len() < meta.k {
            return Ok(BoundedReceiveStatus::Incomplete {
                unique_fragments: self.rows.len(),
                expected_fragments: meta.k as u32,
            });
        }
        let mut source = erasure::restore(&self.rows, meta.k, meta.size())?;
        // Rows beyond the decoding threshold in the last QR must agree too.
        for (offset, shard) in payload.chunks_exact(meta.size()).enumerate() {
            let id = first + offset;
            if self.rows.contains_key(&id) {
                continue;
            }
            let mut check = Zeroizing::new(vec![0; meta.size()]);
            if id < meta.k {
                check.copy_from_slice(&source[id * meta.size()..(id + 1) * meta.size()]);
            } else {
                erasure::parity(&source, id, &mut check);
            }
            if check.as_slice() != shard {
                return Err(Error::MixedSession);
            }
        }
        if source[meta.len..].iter().any(|b| *b != 0) {
            return Err(Error::InvalidQrFrame);
        }
        source.truncate(meta.len);
        if CRC.checksum(&source) != meta.checksum {
            return Err(Error::MixedSession);
        }
        let result = decode(&source)?;
        self.reset();
        Ok(BoundedReceiveStatus::Complete(result))
    }
}

#[cfg(test)]
mod tests;
