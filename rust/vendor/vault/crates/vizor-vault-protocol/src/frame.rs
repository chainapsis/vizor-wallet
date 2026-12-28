//! Bounded binary frame codec. The encoded bytes are the QR Byte segment.
use super::*;
use crate::sensitive::{SensitiveWriter, Write as _};
use std::sync::Mutex;

// Table-free reflected CRC-32/ISO-HDLC. For a 32-bit step the outgoing
// feedback bits are q = x / (1 + z * 0xedb88320) mod z^32 over GF(2).
// The modular reciprocal is 0xf7011641. Retain the high 32 product bits
// of q * (z * 0xedb88320). Only the final 0..3 bytes need scalar steps.
#[inline]
const fn crc_word(x: u32) -> u32 {
    let q = x
        ^ (x << 6)
        ^ (x << 9)
        ^ (x << 10)
        ^ (x << 12)
        ^ (x << 16)
        ^ (x << 24)
        ^ (x << 25)
        ^ (x << 26)
        ^ (x << 28)
        ^ (x << 29)
        ^ (x << 30)
        ^ (x << 31);
    q ^ (q >> 1)
        ^ (q >> 2)
        ^ (q >> 4)
        ^ (q >> 5)
        ^ (q >> 7)
        ^ (q >> 8)
        ^ (q >> 10)
        ^ (q >> 11)
        ^ (q >> 12)
        ^ (q >> 16)
        ^ (q >> 22)
        ^ (q >> 23)
        ^ (q >> 26)
}

// Columns of the linear map that advances a partial CRC by n zero words.
// Indices are fragment lengths and public bit positions. The mask, never
// the memory address, depends on the checksum.
const STRIPE: usize = 128;
static ADVANCE: [[u32; 32]; 3 * STRIPE + 1] = {
    let mut table = [[0; 32]; 3 * STRIPE + 1];
    let mut bit = 0;
    while bit < 32 {
        table[0][bit] = 1 << bit;
        let mut n = 1;
        while n < table.len() {
            table[n][bit] = crc_word(table[n - 1][bit]);
            n += 1;
        }
        bit += 1;
    }
    table
};

fn advance(value: u32, words: usize) -> u32 {
    let mut out = 0;
    for (i, &column) in ADVANCE[words].iter().enumerate() {
        out ^= column & 0u32.wrapping_sub((value >> i) & 1);
    }
    out
}

fn crc32(bytes: &[u8]) -> u32 {
    let (mut words, tail) = bytes.as_chunks::<4>();
    let mut crc = !0u32;
    // Break the long dependency chain into four contiguous CRC streams.
    // Only the first stream receives the incoming state. Fold the other
    // three back in order using CRC(a || b) = advance(CRC(a), |b|) ^ CRC_0(b).
    while words.len() >= 32 {
        let n = (words.len() / 4).min(STRIPE);
        let (a, rest) = words.split_at(n);
        let (b, rest) = rest.split_at(n);
        let (c, rest) = rest.split_at(n);
        let (d, rest) = rest.split_at(n);
        let (mut x, mut y, mut z, mut w) = (crc, 0, 0, 0);
        for i in 0..n {
            x = crc_word(x ^ u32::from_le_bytes(a[i]));
            y = crc_word(y ^ u32::from_le_bytes(b[i]));
            z = crc_word(z ^ u32::from_le_bytes(c[i]));
            w = crc_word(w ^ u32::from_le_bytes(d[i]));
        }
        crc = advance(x, 3 * n) ^ advance(y, 2 * n) ^ advance(z, n) ^ w;
        words = rest;
    }
    for word in words {
        crc = crc_word(crc ^ u32::from_le_bytes(*word));
    }
    for &byte in tail {
        crc ^= u32::from(byte);
        for _ in 0..8 {
            crc = (crc >> 1) ^ (0xedb88320 & 0u32.wrapping_sub(crc & 1));
        }
    }
    !crc
}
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
struct Cycle {
    data: Bytes,
    repairs: bool,
}

pub struct QrFrameEncoder {
    kind: MessageKind,
    meta: Meta,
    cycle: Mutex<Cycle>,
    packing: usize,
    emitted: usize,
}
impl QrFrameEncoder {
    pub fn new(message: &Message, piece: usize) -> Result<Self, Error> {
        if message.message_type() == MessageKind::Account {
            return Self::for_account(message);
        }
        if let Message::SigningRoundRequest(request) = message {
            return Self::for_signing_round_request(request, piece);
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
        request.validate_for_encode()?;
        let len = protobuf::encoded_len(|w| protobuf::request(w, request))?;
        Self::build_with(MessageKind::RoundRequest, len, piece, None, |sink| {
            protobuf::request(&mut protobuf::Writer(sink), request)
        })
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
        Self::build_with(kind, body.len(), piece, account_frames, |sink| {
            sink.write_all(body).map_err(|_| Error::ResourceLimit)
        })
    }

    // Reserve the final padded storage once, before emitting any private data.
    fn build_with(
        kind: MessageKind,
        len: usize,
        piece: usize,
        account_frames: Option<usize>,
        write: impl FnOnce(&mut SensitiveWriter) -> Result<(), Error>,
    ) -> Result<Self, Error> {
        if !(2..=MAX_FRAGMENT_DATA_BYTES).contains(&piece) {
            return Err(Error::FragmentDataLimit(piece));
        }
        let limits = kind.codec_limits();
        if kind == MessageKind::Account && len > crate::MAX_ACCOUNT_BODY_BYTES {
            return Err(Error::ResourceLimit);
        }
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
                count = len.div_ceil(piece);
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
        let mut meta = Meta {
            len,
            checksum: 0,
            k,
        };
        if meta.size() * packing > MAX_FRAGMENT_DATA_BYTES {
            return Err(Error::FragmentDataLimit(meta.size() * packing));
        }
        let padded = k * meta.size();
        let mut sink = SensitiveWriter::try_with_capacity(padded)?;
        write(&mut sink)?;
        sink.write_all(&[0; 2 * MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as usize][..padded - len])
            .map_err(|_| Error::ResourceLimit)?;
        let data = sink.finish().map_err(|_| Error::InvalidProtobuf)?;
        meta.checksum = crc32(&data[..len]);
        Ok(Self {
            kind,
            meta,
            cycle: Mutex::new(Cycle {
                data,
                repairs: false,
            }),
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
        let bytes = size * self.packing;
        // Four one-byte field tags, two fixed32s with tags and the prefix.
        let overhead = 18
            + [self.meta.len, self.meta.k, first, bytes]
                .into_iter()
                .map(|n| 1 + usize::from(n >= 128) + usize::from(n >= 16384))
                .sum::<usize>();
        let mut out = Zeroizing::new(Vec::new());
        out.try_reserve_exact(bytes + overhead)
            .map_err(|_| Error::ResourceLimit)?;
        out.extend_from_slice(&[8, 1, 16, self.kind as u8]);
        put(&mut out, 24, self.meta.len);
        out.push(37);
        out.extend_from_slice(&self.meta.checksum.to_le_bytes());
        put(&mut out, 40, self.meta.k);
        put(&mut out, 48, first);
        put(&mut out, 58, size * self.packing);
        // Packing divides k, so a frame never straddles the two cycles.
        let repairs = first >= self.meta.k;
        let start = first % self.meta.k * size;
        {
            let mut cycle = self.cycle.lock().map_err(|_| Error::InvalidQrFrame)?;
            if cycle.repairs != repairs {
                erasure::switch_cycle(&mut cycle.data, size, repairs)?;
                cycle.repairs = repairs;
            }
            out.extend_from_slice(&cycle.data[start..start + bytes]);
        }
        let crc = crc32(&out);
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
    if fixed(&mut end, 69)? != crc32(&raw[..raw.len() - 5]) {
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
        decode: impl FnOnce(Bytes) -> Result<T, Error>,
    ) -> Result<BoundedReceiveStatus<T>, Error> {
        let (meta, first, payload) = parse(fragment, family, self.limits)?;
        if self.metadata.is_some_and(|m| m != meta) {
            return Err(Error::MixedSession);
        }
        self.metadata = Some(meta);
        let previous = self.rows.len();
        for (i, shard) in payload.chunks_exact(meta.size()).enumerate() {
            let id = first + i;
            if let Some(old) = self.rows.get(id, meta.size()) {
                if old != shard {
                    return Err(Error::MixedSession);
                }
            } else if self.rows.len() < meta.k {
                self.rows.insert(id, shard, meta.k)?;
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
        // Detach the complete session before consuming its storage. Every
        // validation exit below, including a decoder failure, leaves an empty
        // receiver. Only the detached slot map is used to check surplus rows.
        let mut rows = std::mem::take(&mut self.rows);
        self.reset();
        let mut source = rows.restore(meta.k, meta.size())?;
        // Rows beyond the decoding threshold in the last QR must agree too.
        for (offset, shard) in payload.chunks_exact(meta.size()).enumerate() {
            let id = first + offset;
            if rows.contains(id) {
                continue;
            }
            let mut scratch = Zeroizing::new([0u8; MAX_FRAGMENT_DATA_BYTES]);
            let check = &mut scratch[..meta.size()];
            if id < meta.k {
                check.copy_from_slice(&source[id * meta.size()..(id + 1) * meta.size()]);
            } else {
                erasure::parity(&source, id, check);
            }
            if check != shard {
                return Err(Error::MixedSession);
            }
        }
        if source[meta.len..].iter().any(|b| *b != 0) {
            return Err(Error::InvalidQrFrame);
        }
        source.truncate(meta.len);
        if crc32(&source) != meta.checksum {
            return Err(Error::MixedSession);
        }
        decode(source).map(BoundedReceiveStatus::Complete)
    }
}

#[cfg(test)]
mod tests;
