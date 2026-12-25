//! Rebuilds a message from the parts of a multi-part UR.
//!
//! The first pass shows each fragment once, and every later part XORs a few of them.
//! `ur`'s decoder only uses a mix that comes down to one unknown fragment, so a scan that
//! starts late can need twice the parts. This one solves all the mixes together, and needs
//! a few parts more than there are fragments.

use crc::{Crc, CRC_32_ISO_HDLC};
use minicbor::bytes::ByteSlice;
use ur::fountain::Part;

/// The most fragments a message may have, since the rows take memory with its square. The
/// largest Keystone reply has 328.
const MAX_FRAGMENTS: u32 = 4096;

/// The fragments worked out so far.
#[derive(Default)]
pub(super) struct Decoder {
    /// What every part of the message repeats: how many fragments it has, its length, its
    /// checksum and the length of a fragment.
    message: (u32, u32, u32, usize),
    /// Row `i` XORs fragment `i` with some later ones. It starts with a bit for each
    /// fragment in it, and their XOR follows.
    rows: Vec<Option<Vec<u8>>>,
    /// How many rows there are.
    found: usize,
}

impl Decoder {
    /// Takes the CBOR of one part, and returns the message once the parts determine it.
    /// Fails on a part of another message, and on a message that doesn't match its checksum.
    pub(super) fn receive(&mut self, cbor: &[u8]) -> Result<Option<Vec<u8>>, String> {
        let invalid = |error: minicbor::decode::Error| error.to_string();
        let (sequence, count, length, checksum, data): (u32, u32, u32, u32, &ByteSlice) =
            minicbor::decode(cbor).map_err(invalid)?;
        if sequence == 0
            || length == 0
            || data.is_empty()
            || count > MAX_FRAGMENTS
            || (length as usize).div_ceil(data.len()) != count as usize
        {
            return Err("part is inconsistent with itself".into());
        }
        let message = (count, length, checksum, data.len());
        let count = count as usize;
        if self.rows.is_empty() {
            self.message = message;
            self.rows = vec![None; count];
        } else if self.message != message {
            return Err("part is inconsistent with previous ones".into());
        }

        let part: Part = minicbor::decode(cbor).map_err(invalid)?;
        let mut row = vec![0; count.div_ceil(8)];
        for index in part.indexes() {
            row[index / 8] |= 1 << (index % 8);
        }
        row.extend_from_slice(data);
        for index in 0..count {
            if !holds(&row, index) {
                continue;
            }
            match &self.rows[index] {
                Some(known) => xor(&mut row, known),
                None => {
                    self.rows[index] = Some(row);
                    self.found += 1;
                    break;
                }
            }
        }
        if self.found < count {
            return Ok(None);
        }

        // From the last row up, each later fragment is already alone in its own row.
        let mut rows: Vec<_> = self.rows.iter().flatten().cloned().collect();
        for index in (0..count).rev() {
            let (row, later) = rows[index..].split_first_mut().expect("one row a fragment");
            for (offset, known) in later.iter().enumerate() {
                if holds(row, index + 1 + offset) {
                    xor(row, known);
                }
            }
        }
        let mut message: Vec<u8> = rows
            .iter()
            .flat_map(|row| &row[count.div_ceil(8)..])
            .copied()
            .collect();
        message.truncate(length as usize);
        if Crc::<u32>::new(&CRC_32_ISO_HDLC).checksum(&message) != checksum {
            return Err("message doesn't match its checksum".into());
        }
        Ok(Some(message))
    }

    /// How much of the message the parts determine, in percent.
    pub(super) fn progress(&self) -> u32 {
        (self.found * 100 / self.rows.len().max(1)) as u32
    }
}

/// Whether `row` has fragment `index` in it.
fn holds(row: &[u8], index: usize) -> bool {
    row[index / 8] >> (index % 8) & 1 == 1
}

/// XORs `other` into `row`, the fragments' bits included.
fn xor(row: &mut [u8], other: &[u8]) {
    for (byte, other) in row.iter_mut().zip(other) {
        *byte ^= other;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The CBOR of the parts of `message` from the `skip`th on, as a Keystone shows them.
    fn parts(message: &[u8], skip: usize) -> impl Iterator<Item = Vec<u8>> {
        let mut encoder = ur::Encoder::new(message, 200, "zcash-pczt").unwrap();
        std::iter::repeat_with(move || ur::decode(&encoder.next_part().unwrap()).unwrap().1)
            .skip(skip)
    }

    /// A reply near Keystone's 64 KiB limit, whatever part the camera starts on.
    #[test]
    fn a_late_scan_needs_few_extra_parts() {
        let message: Vec<u8> = (0..60_000u32).map(|i| ((i * i) >> 7) as u8).collect();
        for (skip, extra) in [(0, 0), (1, 50), (20, 50), (300, 50), (1000, 50)] {
            let mut decoder = Decoder::default();
            let (read, decoded) = parts(&message, skip)
                .zip(1..)
                .find_map(|(part, read)| Some((read, decoder.receive(&part).unwrap()?)))
                .unwrap();
            assert_eq!(decoded, message, "from part {skip}");
            assert!(read <= 300 + extra, "from part {skip}: read {read}");
            assert_eq!(decoder.progress(), 100);
        }
    }

    /// A wrong part that reads fine on its own must not end up in the message.
    #[test]
    fn refuses_a_message_that_does_not_match_its_checksum() {
        let message = [7; 1000];
        let mut decoder = Decoder::default();
        let mut wrong = parts(&message, 0).next().unwrap();
        *wrong.last_mut().unwrap() ^= 1;
        assert_eq!(decoder.receive(&wrong), Ok(None));
        let result = parts(&message, 1).find_map(|part| decoder.receive(&part).transpose());
        assert!(result.unwrap().is_err());
    }

    /// A hostile QR must not make the decoder use up the memory.
    #[test]
    fn refuses_a_message_of_too_many_parts() {
        for (count, accepted) in [(4096, true), (4097, false)] {
            let mut encoder = ur::Encoder::new(&vec![1; count], 1, "zcash-pczt").unwrap();
            let part = ur::decode(&encoder.next_part().unwrap()).unwrap().1;
            assert_eq!(Decoder::default().receive(&part).is_ok(), accepted);
        }
    }

    /// Only the checksum tells the first of these apart.
    #[test]
    fn refuses_a_part_of_another_message() {
        let mut decoder = Decoder::default();
        let first = parts(&[1; 1000], 0).next().unwrap();
        assert_eq!(decoder.receive(&first), Ok(None));
        for other in [&[2; 1000][..], &[1; 1001]] {
            assert!(decoder.receive(&parts(other, 0).next().unwrap()).is_err());
        }
    }
}
