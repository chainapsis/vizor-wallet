//! The QR payloads between the phone and a hardware wallet: the exact bytes a
//! Keystone would scan and show. The phone reaches a device only through
//! [`HardwareSigner`], so a Keystone simulator or a ForgeBox can replace the
//! virtual one without wallet changes. No PCZT format covers a JoinSplit bundle
//! yet, so a request carries the unsigned v7 transaction and, for each JoinSplit and
//! each proof over old Orchard notes, the full notes the device checks it against.

use alloc::{
    format,
    string::{String, ToString},
    vec::Vec,
};

use orchard::{
    hardware_wallet::KEY_SWITCH_ORCHARD_INPUTS,
    note::{RandomSeed, Rho},
    value::NoteValue,
    Address, Note, NoteVersion,
};

use zpq_blake2_160::lite::PUBLIC_KEY_BYTES;

use crate::tx::{Memo, Size};

/// Every payload starts with these bytes and a version. A Keystone routes the
/// demo's requests by them.
pub const MAGIC: &[u8; 4] = b"HWKS";
const VERSION: u8 = 11;

const EXPORT_REQUEST: u8 = 1;
const EXPORT_RESPONSE: u8 = 2;
const KEY_SWITCH_REQUEST: u8 = 3;
const KEY_SWITCH_RESPONSE: u8 = 4;
const PAYMENT_REQUEST: u8 = 5;
const PAYMENT_RESPONSE: u8 = 6;
const REJECTED: u8 = 7;

/// A hardware wallet, reached only through QR payloads.
pub trait HardwareSigner {
    /// Shows the device a request. The device reviews it on its own screen.
    fn send(&mut self, request: Vec<u8>) -> Result<(), String>;
    /// The device's response once its user has decided, or `None` while it waits.
    fn receive(&mut self) -> Option<Vec<u8>>;
}

/// A JoinSplit's notes for the device to check it against: full input notes, so it
/// can recompute their nullifiers, and each output's recipient, value, `rseed` and memo.
/// Output `i` takes the nullifier of input `i` as its `rho`, so there are at most as
/// many outputs as inputs.
#[derive(Clone, Debug)]
pub struct Draft {
    /// The notes it spends.
    pub inputs: Vec<Note>,
    /// The notes it makes, before their `rho` is set.
    pub outputs: Vec<(Address, u64, [u8; 32], Memo)>,
}

/// The old Orchard notes that one proof spends, zero-value ones in its unused slots.
pub type OrchardNotes = [Note; KEY_SWITCH_ORCHARD_INPUTS];

/// What the phone asks the device.
#[derive(Clone, Debug)]
pub enum Request {
    /// Share the viewing key, the trapdoor secret `s` and the Bonsai public key.
    Export,
    /// Authorize a key switch.
    KeySwitch {
        /// Its v7 encoding before its proofs are in.
        transaction: Vec<u8>,
        /// Each JoinSplit's notes, in the transaction's order.
        joinsplits: Vec<Draft>,
        /// The old Orchard notes of each proof that spends some, in the transaction's order.
        orchard: Vec<OrchardNotes>,
    },
    /// Sign a payment.
    Payment {
        /// Its v7 encoding before its proofs are in.
        transaction: Vec<u8>,
        /// Each JoinSplit's notes, in the transaction's order.
        joinsplits: Vec<Draft>,
    },
}

/// What the device answers.
#[derive(Clone, Debug)]
pub enum Response {
    /// The keys the phone needs.
    Export {
        /// The full viewing key `ak || nk || rivk_ext` of the old addresses. The Bonsai
        /// public key turns it into the one of the new addresses.
        fvk: [u8; 96],
        /// The secret `s` that the key commitment's trapdoor `r` comes from.
        secret: [u8; 32],
        /// The Bonsai public key.
        public_key: [u8; PUBLIC_KEY_BYTES],
    },
    /// The key switch authorization proof.
    KeySwitch {
        /// The proof bytes.
        auth_proof: Vec<u8>,
    },
    /// The Bonsai public key and its signature over SigHash.
    Payment {
        /// The Bonsai public key.
        public_key: [u8; PUBLIC_KEY_BYTES],
        /// The signature.
        signature: Vec<u8>,
    },
    /// The user rejected the request on the virtual device. A real one shows no
    /// reply instead.
    Rejected,
}

impl Request {
    /// The payload bytes.
    pub fn encode(&self) -> Vec<u8> {
        let mut out = header();
        match self {
            Request::Export => out.push(EXPORT_REQUEST),
            Request::KeySwitch {
                transaction,
                joinsplits,
                orchard,
            } => {
                out.push(KEY_SWITCH_REQUEST);
                put_bytes(&mut out, transaction);
                put_drafts(&mut out, joinsplits);
                out.push(orchard.len() as u8);
                out.extend(orchard.iter().flatten().flat_map(note_bytes));
            }
            Request::Payment {
                transaction,
                joinsplits,
            } => {
                out.push(PAYMENT_REQUEST);
                put_bytes(&mut out, transaction);
                put_drafts(&mut out, joinsplits);
            }
        }
        out
    }

    /// Parses a payload, rejecting anything malformed or with trailing bytes.
    pub fn decode(bytes: &[u8]) -> Result<Self, String> {
        let mut reader = Reader::new(bytes)?;
        let request = match reader.byte()? {
            EXPORT_REQUEST => Request::Export,
            KEY_SWITCH_REQUEST => Request::KeySwitch {
                transaction: reader.bytes()?,
                joinsplits: reader.drafts(true)?,
                orchard: reader.orchard_notes()?,
            },
            PAYMENT_REQUEST => Request::Payment {
                transaction: reader.bytes()?,
                joinsplits: reader.drafts(false)?,
            },
            tag => return Err(format!("unknown request type {tag}")),
        };
        reader.finish()?;
        Ok(request)
    }
}

impl Response {
    /// The payload bytes.
    pub fn encode(&self) -> Vec<u8> {
        let mut out = header();
        match self {
            Response::Export {
                fvk,
                secret,
                public_key,
            } => {
                out.push(EXPORT_RESPONSE);
                out.extend_from_slice(fvk);
                out.extend_from_slice(secret);
                out.extend_from_slice(public_key);
            }
            Response::KeySwitch { auth_proof } => {
                out.push(KEY_SWITCH_RESPONSE);
                put_bytes(&mut out, auth_proof);
            }
            Response::Payment {
                public_key,
                signature,
            } => {
                out.push(PAYMENT_RESPONSE);
                out.extend_from_slice(public_key);
                put_bytes(&mut out, signature);
            }
            Response::Rejected => out.push(REJECTED),
        }
        out
    }

    /// Parses a payload, rejecting anything malformed or with trailing bytes.
    pub fn decode(bytes: &[u8]) -> Result<Self, String> {
        let mut reader = Reader::new(bytes)?;
        let response = match reader.byte()? {
            EXPORT_RESPONSE => Response::Export {
                fvk: reader.array()?,
                secret: reader.array()?,
                public_key: reader.array()?,
            },
            KEY_SWITCH_RESPONSE => Response::KeySwitch {
                auth_proof: reader.bytes()?,
            },
            PAYMENT_RESPONSE => Response::Payment {
                public_key: reader.array()?,
                signature: reader.bytes()?,
            },
            REJECTED => Response::Rejected,
            tag => return Err(format!("unknown response type {tag}")),
        };
        reader.finish()?;
        Ok(response)
    }
}

/// A note as 115 bytes: raw address, value, `rho` and `rseed`. Its version isn't there:
/// a key switch's old Orchard notes are V2, and every other note is an Ironwood (V3) one.
pub fn note_bytes(note: &Note) -> Vec<u8> {
    let mut out = note.recipient().to_raw_address_bytes().to_vec();
    out.extend_from_slice(&note.value().inner().to_le_bytes());
    out.extend_from_slice(&note.rho().to_bytes());
    out.extend_from_slice(note.rseed().as_bytes());
    out
}

/// Parses the [`note_bytes`] of an Ironwood note.
pub fn note_from_bytes(bytes: &[u8]) -> Result<Note, String> {
    let mut reader = Reader { bytes, at: 0 };
    let note = reader.note(NoteVersion::V3)?;
    reader.finish()?;
    Ok(note)
}

/// The magic bytes and version.
fn header() -> Vec<u8> {
    let mut out = MAGIC.to_vec();
    out.push(VERSION);
    out
}

/// Writes a length-prefixed byte string.
fn put_bytes(out: &mut Vec<u8>, bytes: &[u8]) {
    out.extend_from_slice(&(bytes.len() as u32).to_le_bytes());
    out.extend_from_slice(bytes);
}

/// Writes a count and each draft.
fn put_drafts(out: &mut Vec<u8>, drafts: &[Draft]) {
    out.push(drafts.len() as u8);
    for draft in drafts {
        out.push(draft.inputs.len() as u8);
        out.push(draft.outputs.len() as u8);
        for note in &draft.inputs {
            out.extend_from_slice(&note_bytes(note));
        }
        for (address, value, rseed, memo) in &draft.outputs {
            out.extend_from_slice(&address.to_raw_address_bytes());
            out.extend_from_slice(&value.to_le_bytes());
            out.extend_from_slice(rseed);
            // The zeros that pad a memo stay out of the QR codes.
            let len = memo
                .iter()
                .rposition(|&byte| byte != 0)
                .map_or(0, |at| at + 1);
            put_bytes(out, &memo[..len]);
        }
    }
}

/// Reads a payload or a transaction front to back.
pub(crate) struct Reader<'a> {
    bytes: &'a [u8],
    at: usize,
}

impl<'a> Reader<'a> {
    /// Starts at the first of `bytes`.
    pub(crate) fn over(bytes: &'a [u8]) -> Self {
        Self { bytes, at: 0 }
    }

    /// Starts after a valid header.
    fn new(bytes: &'a [u8]) -> Result<Self, String> {
        let mut reader = Self::over(bytes);
        if reader.take(MAGIC.len())? != MAGIC || reader.byte()? != VERSION {
            return Err(format!("not a version {VERSION} key switch demo payload"));
        }
        Ok(reader)
    }

    /// The next `n` bytes.
    pub(crate) fn take(&mut self, n: usize) -> Result<&'a [u8], String> {
        let end = self
            .at
            .checked_add(n)
            .filter(|end| *end <= self.bytes.len());
        let end = end.ok_or("payload is truncated")?;
        let slice = &self.bytes[self.at..end];
        self.at = end;
        Ok(slice)
    }

    /// The next byte.
    pub(crate) fn byte(&mut self) -> Result<u8, String> {
        Ok(self.take(1)?[0])
    }

    /// The next `N` bytes.
    pub(crate) fn array<const N: usize>(&mut self) -> Result<[u8; N], String> {
        Ok(self.take(N)?.try_into().expect("took N bytes"))
    }

    /// The next compactSize. [`Transaction::decode_unsigned`] refuses a longer form
    /// than its value needs when it re-encodes.
    ///
    /// [`Transaction::decode_unsigned`]: crate::tx::Transaction::decode_unsigned
    pub(crate) fn compact_size(&mut self) -> Result<u64, String> {
        Ok(match self.byte()? {
            0xfd => u16::from_le_bytes(self.array()?).into(),
            0xfe => u32::from_le_bytes(self.array()?).into(),
            0xff => u64::from_le_bytes(self.array()?),
            n => n.into(),
        })
    }

    /// The next byte string with a compactSize length.
    pub(crate) fn compact_bytes(&mut self) -> Result<&'a [u8], String> {
        let len = self.compact_size()?;
        self.take(usize::try_from(len).map_err(|_| "a field is too long")?)
    }

    /// The next length-prefixed byte string.
    fn bytes(&mut self) -> Result<Vec<u8>, String> {
        let len = u32::from_le_bytes(self.array()?) as usize;
        Ok(self.take(len)?.to_vec())
    }

    /// The next memo, padded with zeros again.
    fn memo(&mut self) -> Result<Memo, String> {
        let bytes = self.bytes()?;
        let mut memo = [0; 512];
        memo.get_mut(..bytes.len())
            .ok_or("a memo is longer than 512 bytes")?
            .copy_from_slice(&bytes);
        Ok(memo)
    }

    /// The next address.
    fn address(&mut self) -> Result<Address, String> {
        Option::from(Address::from_raw_address_bytes(&self.array()?))
            .ok_or_else(|| "invalid address".to_string())
    }

    /// The next full note, of `version`.
    fn note(&mut self, version: NoteVersion) -> Result<Note, String> {
        let address = self.address()?;
        let value = NoteValue::from_raw(u64::from_le_bytes(self.array()?));
        let rho = Option::<Rho>::from(Rho::from_bytes(&self.array()?)).ok_or("invalid rho")?;
        let rseed = Option::<RandomSeed>::from(RandomSeed::from_bytes(self.array()?, &rho))
            .ok_or("invalid rseed")?;
        Option::from(Note::from_parts(address, value, rho, rseed, version))
            .ok_or_else(|| "invalid note".to_string())
    }

    /// The next count, which can be zero, and the notes of each proof over Orchard notes.
    fn orchard_notes(&mut self) -> Result<Vec<OrchardNotes>, String> {
        (0..self.byte()?)
            .map(|_| {
                let notes = (0..KEY_SWITCH_ORCHARD_INPUTS)
                    .map(|_| self.note(NoteVersion::V2))
                    .collect::<Result<Vec<_>, _>>()?;
                Ok(notes.try_into().expect("one per input"))
            })
            .collect()
    }

    /// The next count and drafts, of a key switch or a payment.
    fn drafts(&mut self, key_switch: bool) -> Result<Vec<Draft>, String> {
        let count = self.byte()?;
        if count == 0 {
            return Err("a transaction needs a JoinSplit".into());
        }
        (0..count)
            .map(|_| {
                let (inputs, outputs) = (self.byte()?, self.byte()?);
                let size = Size::checked(inputs.into(), outputs.into(), key_switch)?;
                let inputs = (0..size.inputs)
                    .map(|_| self.note(NoteVersion::V3))
                    .collect::<Result<_, _>>()?;
                let outputs = (0..size.outputs)
                    .map(|_| {
                        Ok((
                            self.address()?,
                            u64::from_le_bytes(self.array()?),
                            self.array()?,
                            self.memo()?,
                        ))
                    })
                    .collect::<Result<_, String>>()?;
                Ok(Draft { inputs, outputs })
            })
            .collect()
    }

    /// Fails on trailing bytes.
    pub(crate) fn finish(self) -> Result<(), String> {
        if self.at == self.bytes.len() {
            Ok(())
        } else {
            Err("payload has trailing bytes".into())
        }
    }
}
