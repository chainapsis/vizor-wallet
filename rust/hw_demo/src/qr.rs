//! A real Keystone, over animated QR codes. Requests and replies are the demo's wire
//! bytes inside `zcash-pczt` URs, which the Keystone's Zcash scanner routes by their
//! magic, as it does Bonsai's.

use std::time::{Duration, Instant};

use ur_registry::{error::URError, traits::RegistryItem, zcash::zcash_pczt::ZcashPczt};

use crate::wire::HardwareSigner;

/// The bytes each frame carries, as in Vizor's Keystone requests.
const FRAGMENT_BYTES: usize = 140;

/// A Keystone the phone shows requests to and scans replies from.
#[derive(Default)]
pub struct QrKeystone {
    parts: Vec<String>,
    decoder: Option<Box<ur::Decoder>>,
    progress: u8,
    reply: Option<Vec<u8>>,
    /// When the request went on screen, and when the first frame of its reply was
    /// read.
    shown: Option<Instant>,
    answered: Option<Instant>,
    /// How many different frames of the reply have been read, and how many hold it
    /// when none is missed.
    frames: (usize, usize),
    /// The lowest and highest sequence numbers read. The Keystone counts up from 1.
    sequences: Option<(usize, usize)>,
}

/// How a reply was scanned, for the step log.
pub struct ScanTiming {
    /// From showing the request to reading the reply's first frame.
    pub wait: Duration,
    /// From the reply's first frame to its last.
    pub scan: Duration,
    /// Different frames read.
    pub read: usize,
    /// Frames the Keystone showed from the first one read to the last.
    pub shown: usize,
    /// Frames that hold the reply when none is missed.
    pub needed: usize,
}

impl QrKeystone {
    /// The frames of the request waiting on the device, shown in turn.
    pub fn parts(&self) -> &[String] {
        &self.parts
    }

    /// How much of the device's reply has been scanned, in percent. It waits at 99
    /// while later frames fill in for missed ones.
    pub fn progress(&self) -> u8 {
        self.progress
    }

    /// How the reply is being scanned. `shown` over `scan` is the Keystone's real frame
    /// rate, and `read` over `shown` is the share the camera caught.
    pub fn timing(&self) -> ScanTiming {
        let answered = self.answered.unwrap_or_else(Instant::now);
        let requested = self.shown.unwrap_or(answered);
        ScanTiming {
            wait: answered - requested,
            scan: answered.elapsed(),
            read: self.frames.0,
            shown: self.sequences.map_or(1, |(first, last)| last - first + 1),
            needed: self.frames.1,
        }
    }

    /// Takes one scanned frame of the device's reply and returns how much of the
    /// reply has arrived, in percent. A frame that doesn't fit the frames before it
    /// restarts the reply.
    pub fn scan(&mut self, frame: &str) -> Result<u8, String> {
        if self.parts.is_empty() {
            return Err("no request is waiting on the Keystone".into());
        }
        let frame = frame.to_lowercase();
        let (kind, cbor) = ur::decode(&frame).map_err(|error| format!("QR frame: {error}"))?;
        self.answered.get_or_insert_with(Instant::now);
        self.frames.0 += 1;
        let cbor = match kind {
            ur::ur::Kind::SinglePart => {
                self.frames.1 = 1;
                cbor
            }
            ur::ur::Kind::MultiPart => {
                let decoder = self.decoder.get_or_insert_with(Box::default);
                if let Err(error) = decoder.receive(&frame) {
                    self.decoder = None;
                    self.progress = 0;
                    self.frames = (0, 0);
                    self.sequences = None;
                    return Err(format!("QR frame: {error}"));
                }
                // `ur:<type>/<sequence>-<count>/<data>`. The decoder's own progress
                // assumes 1.75 times `count` frames, so a clean scan ends at 57%.
                let (sequence, count) = frame
                    .split('/')
                    .nth(1)
                    .and_then(|part| part.split_once('-'))
                    .and_then(|(sequence, count)| {
                        Some((sequence.parse().ok()?, count.parse().ok()?))
                    })
                    .ok_or("QR frame: no count")?;
                self.frames.1 = count;
                let (first, last) = self.sequences.unwrap_or((sequence, sequence));
                self.sequences = Some((first.min(sequence), last.max(sequence)));
                self.progress = (self.frames.0 * 100 / self.frames.1.max(1)).min(99) as u8;
                match decoder
                    .message()
                    .map_err(|error| format!("QR reply: {error}"))?
                {
                    Some(message) if decoder.complete() => message,
                    _ => return Ok(self.progress),
                }
            }
        };
        let reply = ZcashPczt::try_from(cbor)
            .map_err(|error: URError| format!("QR reply: {error:?}"))?
            .get_data();
        self.parts.clear();
        self.decoder = None;
        self.progress = 100;
        self.reply = Some(reply);
        Ok(100)
    }
}

impl HardwareSigner for QrKeystone {
    fn send(&mut self, request: Vec<u8>) -> Result<(), String> {
        let cbor: Vec<u8> = ZcashPczt::new(request)
            .try_into()
            .map_err(|error: URError| format!("QR request: {error:?}"))?;
        let mut encoder = ur::Encoder::new(
            &cbor,
            FRAGMENT_BYTES,
            ZcashPczt::get_registry_type().get_type(),
        )
        .map_err(|error| format!("QR request: {error}"))?;
        self.parts = (0..encoder.fragment_count())
            .map(|_| encoder.next_part().map(|part| part.to_uppercase()))
            .collect::<Result<_, _>>()
            .map_err(|error| format!("QR request: {error}"))?;
        self.decoder = None;
        self.progress = 0;
        self.reply = None;
        self.shown = Some(Instant::now());
        self.answered = None;
        self.frames = (0, 0);
        self.sequences = None;
        Ok(())
    }

    fn receive(&mut self) -> Option<Vec<u8>> {
        self.reply.take()
    }
}
