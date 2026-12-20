//! A real Keystone, over animated QR codes. Requests and replies are the demo's wire
//! bytes inside `zcash-pczt` URs, which the Keystone's Zcash scanner routes by their
//! magic, as it does Bonsai's.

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
}

impl QrKeystone {
    /// The frames of the request waiting on the device, shown in turn.
    pub fn parts(&self) -> &[String] {
        &self.parts
    }

    /// How much of the device's reply has been scanned, in percent.
    pub fn progress(&self) -> u8 {
        self.progress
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
        let cbor = match kind {
            ur::ur::Kind::SinglePart => cbor,
            ur::ur::Kind::MultiPart => {
                let decoder = self.decoder.get_or_insert_with(Box::default);
                if let Err(error) = decoder.receive(&frame) {
                    self.decoder = None;
                    self.progress = 0;
                    return Err(format!("QR frame: {error}"));
                }
                self.progress = decoder.progress();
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
        Ok(())
    }

    fn receive(&mut self) -> Option<Vec<u8>> {
        self.reply.take()
    }
}
