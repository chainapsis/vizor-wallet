//! Rebuilds a message from the frames of a multi-part UR.
//!
//! The first pass shows each fragment once, and every later frame XORs a few of them.
//! `ur`'s decoder only uses a mix that comes down to one unknown fragment, so a scan that
//! starts late can need twice the frames. This one solves all the mixes together, and needs
//! a few frames more than there are fragments.

use crc::{Crc, CRC_32_ISO_HDLC};
use minicbor::bytes::ByteSlice;
use ur::fountain::Part;

/// The most fragments a message may have, since the rows take memory with its square. The
/// wallet's own scanner has the same limit.
const MAX_FRAGMENTS: u32 = 4096;

/// The fragments worked out so far.
#[derive(Default)]
pub struct Decoder {
    /// What every frame of the message repeats: how many fragments it has, its length, its
    /// checksum and the length of a fragment.
    message: (u32, u32, u32, usize),
    /// Row `i` XORs fragment `i` with some later ones. It starts with a bit for each
    /// fragment in it, and their XOR follows.
    rows: Vec<Option<Vec<u8>>>,
    /// How many rows there are.
    found: usize,
}

impl Decoder {
    /// Takes the CBOR of one frame, and returns the message once the frames determine it.
    /// Fails on a frame of another message, and on a message that doesn't match its checksum.
    pub fn receive(&mut self, cbor: &[u8]) -> Result<Option<Vec<u8>>, String> {
        let invalid = |error: minicbor::decode::Error| error.to_string();
        let (sequence, count, length, checksum, data): (u32, u32, u32, u32, &ByteSlice) =
            minicbor::decode(cbor).map_err(invalid)?;
        if sequence == 0
            || length == 0
            || data.is_empty()
            || count > MAX_FRAGMENTS
            || (length as usize).div_ceil(data.len()) != count as usize
        {
            return Err("its numbers don't add up".into());
        }
        let message = (count, length, checksum, data.len());
        let count = count as usize;
        if self.rows.is_empty() {
            self.message = message;
            self.rows = vec![None; count];
        } else if self.message != message {
            return Err("it is part of another reply".into());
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
        let mut message: Vec<u8> = (rows.iter())
            .flat_map(|row| &row[count.div_ceil(8)..])
            .copied()
            .collect();
        message.truncate(length as usize);
        if Crc::<u32>::new(&CRC_32_ISO_HDLC).checksum(&message) != checksum {
            return Err("the reply doesn't match its checksum".into());
        }
        Ok(Some(message))
    }

    /// How much of the message the frames determine, in percent.
    pub fn progress(&self) -> u8 {
        (self.found * 100 / self.rows.len().max(1)) as u8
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

    /// The CBOR of the frames of `message` from the `skip`th on, as a Keystone shows them.
    fn frames(message: &[u8], skip: usize) -> impl Iterator<Item = Vec<u8>> {
        let mut encoder = ur::Encoder::new(message, 200, "zcash-pczt").unwrap();
        std::iter::repeat_with(move || ur::decode(&encoder.next_part().unwrap()).unwrap().1)
            .skip(skip)
    }

    /// A reply as long as a key switch's, whatever frame the camera starts on.
    #[test]
    fn a_late_scan_needs_few_extra_frames() {
        let message: Vec<u8> = (0..59_766u32).map(|i| ((i * i) >> 7) as u8).collect();
        let fragments = message.len().div_ceil(200);
        for skip in [0, 1, 20, 100, fragments, 1000] {
            let mut decoder = Decoder::default();
            let read = frames(&message, skip)
                .enumerate()
                .find_map(|(index, frame)| {
                    let decoded = decoder.receive(&frame).unwrap()?;
                    assert_eq!(decoded, message, "from frame {skip}");
                    Some(index + 1)
                })
                .unwrap();
            println!("from frame {skip}: read {read} for {fragments} fragments");
            assert!(read <= fragments + if skip == 0 { 0 } else { 50 });
            assert_eq!(decoder.progress(), 100);
        }
    }

    /// A misread frame that parses must not end up in the message.
    #[test]
    fn refuses_a_message_that_does_not_match_its_checksum() {
        let message = [7; 1000];
        let mut decoder = Decoder::default();
        let mut wrong = frames(&message, 0).next().unwrap();
        *wrong.last_mut().unwrap() ^= 1;
        assert_eq!(decoder.receive(&wrong), Ok(None));
        let result = frames(&message, 1).find_map(|frame| decoder.receive(&frame).transpose());
        assert!(result.unwrap().is_err());
    }

    /// A hostile QR must not make the decoder use up the memory.
    #[test]
    fn refuses_a_message_of_too_many_fragments() {
        for (count, accepted) in [(4096, true), (4097, false)] {
            let mut encoder = ur::Encoder::new(&vec![1; count], 1, "zcash-pczt").unwrap();
            let frame = ur::decode(&encoder.next_part().unwrap()).unwrap().1;
            assert_eq!(Decoder::default().receive(&frame).is_ok(), accepted);
        }
    }

    #[test]
    fn refuses_a_frame_of_another_message() {
        let mut decoder = Decoder::default();
        let first = frames(&[1; 1000], 0).next().unwrap();
        assert_eq!(decoder.receive(&first), Ok(None));
        for other in [&[2; 1000][..], &[1; 1001]] {
            assert!(decoder.receive(&frames(other, 0).next().unwrap()).is_err());
        }
    }
}
