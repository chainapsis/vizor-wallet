//! The hardware wallet: what it derives from its seed, checks and answers.
//! [`Profile`] is what the device shares with its phone at pairing, and is enough to
//! check a request and build its review, so a Keystone keeps it from unlock and
//! takes the seed only to answer, as [`Device`]. The virtual Keystone wraps a
//! [`Device`] behind [`HardwareSigner`](crate::wire::HardwareSigner); the Keystone
//! firmware app links the same two types, with its own [`KeySwitchProver`].

use alloc::{
    format,
    string::{String, ToString},
    vec,
    vec::Vec,
};
#[cfg(feature = "std")]
use std::{sync::OnceLock, time::Instant};

#[cfg(feature = "std")]
use orchard::circuit::KeySwitchAuthKey;
use orchard::{
    hardware_wallet::{
        bonsai_viewing_key, DeviceSecrets, JoinSplitNotes, KeyCommitment, KeyCommitmentExtra,
        KeyCommitmentTrapdoor, TrapdoorSecret, KEY_SWITCH_INPUTS, KEY_SWITCH_OUTPUTS,
    },
    keys::{FullViewingKey, SpendingKey},
    note::Nullifier,
    value::NoteValue,
    Note,
};
use serde::Serialize;
use zpq_blake2_160::{
    v2::{SigningKey, PUBLIC_KEY_BYTES},
    KeyMode,
};

#[cfg(feature = "std")]
use crate::{circuits::Circuits, wire::HardwareSigner};
use crate::{
    config::{BONSAI_PROFILE, COIN_TYPE},
    tx::{short, zec, JoinSplit, Transaction},
    wire::{Draft, Request, Response},
};

/// One line of a review screen.
#[derive(Clone, Debug, Serialize)]
pub struct Row {
    /// What the line is about.
    pub label: String,
    /// Its value.
    pub value: String,
}

/// What the virtual Keystone shows before its user confirms.
#[cfg(feature = "std")]
#[derive(Clone, Debug, Serialize)]
pub struct Review {
    /// The screen title.
    pub title: String,
    /// The lines to check.
    pub rows: Vec<Row>,
    /// The size of the scanned request.
    pub request_bytes: usize,
    /// Why the device refuses the request, if it does. Only Reject is offered then.
    pub error: Option<String>,
}

/// What a confirmation produced.
#[cfg(feature = "std")]
#[derive(Clone, Debug)]
pub struct Confirmed {
    /// What the device made.
    pub made: &'static str,
    /// How long it took.
    pub millis: u64,
    /// The size of the response payload.
    pub response_bytes: usize,
    /// The size of the proof or signature in it.
    pub artifact_bytes: usize,
}

/// What a checked request asks the device to make.
#[derive(Clone, Debug)]
enum Task {
    Export,
    KeySwitch {
        extra: KeyCommitmentExtra,
        sighash: [u8; 32],
    },
    Payment {
        sighash: [u8; 32],
    },
}

/// A request the device checked, with its review screen.
pub struct Checked {
    task: Task,
    /// The screen title.
    pub title: String,
    /// The lines to check.
    pub rows: Vec<Row>,
}

/// What answering a request made.
pub struct Answer {
    /// What the device made.
    pub made: &'static str,
    /// The response payload.
    pub response: Vec<u8>,
    /// The size of the proof or signature in it.
    pub artifact_bytes: usize,
}

/// Makes the key switch authorization proof, as orchard's `KeySwitchAuthKey::prove`
/// does. The virtual Keystone uses orchard's prover; a Keystone synthesizes the same
/// statement and proves it with Hinoki's low-memory prover.
pub trait KeySwitchProver {
    /// Proves knowledge of `sk` whose keys and `extra` open the wallet's key
    /// commitment under `trapdoor`, signing `message`, and returns the proof's bytes.
    fn prove(
        &self,
        sk: &SpendingKey,
        extra: &KeyCommitmentExtra,
        trapdoor: &KeyCommitmentTrapdoor,
        message: &[u8; 32],
    ) -> Result<Vec<u8>, String>;
}

#[cfg(feature = "std")]
impl KeySwitchProver for KeySwitchAuthKey {
    /// Proves with orchard's prover.
    fn prove(
        &self,
        sk: &SpendingKey,
        extra: &KeyCommitmentExtra,
        trapdoor: &KeyCommitmentTrapdoor,
        message: &[u8; 32],
    ) -> Result<Vec<u8>, String> {
        KeySwitchAuthKey::prove(self, sk, extra, trapdoor, message)
            .map(|proof| proof.as_bytes().to_vec())
    }
}

/// The authorization statement, compiled on first use. A Keystone compiles only
/// this one: the demo's other statements belong to the phone and the node.
#[cfg(feature = "std")]
pub fn auth_key() -> Result<&'static KeySwitchAuthKey, String> {
    static KEY: OnceLock<Result<KeySwitchAuthKey, String>> = OnceLock::new();
    KEY.get_or_init(KeySwitchAuthKey::new)
        .as_ref()
        .map_err(Clone::clone)
}

/// What the device shares with its phone at pairing: the viewing key of its old
/// addresses, the secret `s` that its trapdoors come from, and its Bonsai public key.
#[derive(Clone)]
pub struct Profile {
    /// The viewing key of the old addresses, whose notes only a key switch spends.
    old: FullViewingKey,
    /// The viewing key of the new addresses, which the device derives from its own
    /// Bonsai key. Only payments spend their notes.
    new: FullViewingKey,
    secret: TrapdoorSecret,
    public_key: [u8; PUBLIC_KEY_BYTES],
}

impl Profile {
    /// The profile of the wallet whose old addresses `old` views.
    fn new(
        old: FullViewingKey,
        secret: TrapdoorSecret,
        public_key: [u8; PUBLIC_KEY_BYTES],
    ) -> Result<Self, String> {
        Ok(Self {
            new: bonsai_viewing_key(&old, &public_key).ok_or("no viewing key for this wallet")?,
            old,
            secret,
            public_key,
        })
    }

    /// Reads the profile from its pairing response, the form a Keystone keeps it in.
    pub fn decode(bytes: &[u8]) -> Result<Self, String> {
        let Response::Export {
            fvk,
            secret,
            public_key,
        } = Response::decode(bytes)?
        else {
            return Err("not a pairing response".into());
        };
        let old = FullViewingKey::from_bytes(&fvk).ok_or("invalid viewing key")?;
        Self::new(old, TrapdoorSecret::from_bytes(secret), public_key)
    }

    /// The pairing response that carries this profile.
    pub fn encode(&self) -> Vec<u8> {
        Response::Export {
            fvk: self.old.to_bytes(),
            secret: self.secret.to_bytes(),
            public_key: self.public_key,
        }
        .encode()
    }

    /// The device's Bonsai public key, which its new addresses commit to.
    pub fn public_key(&self) -> &[u8; PUBLIC_KEY_BYTES] {
        &self.public_key
    }

    /// Checks `request` and builds its review screen. The device trusts nothing the
    /// phone computed: it recomputes nullifiers, commitments, ciphertexts, the fee,
    /// C and SigHash.
    pub fn check(&self, request: &[u8]) -> Result<Checked, String> {
        let row = |label: &str, value: String| Row {
            label: label.into(),
            value,
        };
        let checked = |task, title: &str, rows| Checked {
            task,
            title: title.into(),
            rows,
        };
        match Request::decode(request)? {
            Request::Export => Ok(checked(
                Task::Export,
                "Share keys with this wallet",
                vec![
                    row("Viewing key", "ak, nk and rivk_ext".into()),
                    row("Trapdoor secret s", "derived from the seed".into()),
                    row("Bonsai public key", short(&self.public_key)),
                    row("Profile", BONSAI_PROFILE.name.into()),
                ],
            )),
            Request::KeySwitch {
                transaction,
                joinsplits,
            } => {
                let (tx, mut rows) = self.transaction(&transaction, &joinsplits, true)?;
                // `transaction` computed this nullifier from the notes.
                let first = &tx.joinsplits.first().ok_or("no JoinSplit")?.nullifiers[0];
                let first = Option::<Nullifier>::from(Nullifier::from_bytes(&first.0))
                    .ok_or("invalid nullifier")?;
                let extra = KeyCommitmentExtra::for_key_switch(&first);
                let own = KeyCommitment::derive(&self.old, &extra, &self.secret.trapdoor(&extra))
                    .to_bytes();
                if tx.kind.commitment() != Some(&own) {
                    return Err("C isn't this device's key commitment for this key switch".into());
                }
                rows.insert(0, row("Bonsai public key", short(&self.public_key)));
                rows.insert(1, row("Key commitment C", short(&own)));
                Ok(checked(
                    Task::KeySwitch {
                        extra,
                        sighash: tx.sighash(),
                    },
                    "Move notes to this device's key",
                    rows,
                ))
            }
            Request::Payment {
                transaction,
                joinsplits,
            } => {
                let (tx, rows) = self.transaction(&transaction, &joinsplits, false)?;
                Ok(checked(
                    Task::Payment {
                        sighash: tx.sighash(),
                    },
                    "Confirm transaction",
                    rows,
                ))
            }
        }
    }

    /// Parses the unsigned transaction and rebuilds each JoinSplit from its full
    /// notes, refusing one that differs, a note spent twice and a fee the JoinSplits
    /// don't release. A key switch spends notes of the old addresses and a payment notes
    /// of the new ones. Lists what leaves the wallet, the change, the fee, the expiry
    /// and the SigHash it signs. Only a new address counts as this wallet's.
    fn transaction(
        &self,
        bytes: &[u8],
        drafts: &[Draft],
        key_switch: bool,
    ) -> Result<(Transaction, Vec<Row>), String> {
        let tx = Transaction::decode_unsigned(bytes, key_switch)?;
        if drafts.len() != tx.joinsplits.len() {
            return Err("the notes are not for the transaction's JoinSplits".into());
        }
        let mut nullifiers = Vec::new();
        let mut rows = Vec::new();
        for (joinsplit, draft) in tx.joinsplits.iter().zip(drafts) {
            let (rebuilt, notes) = match draft.inputs.len() {
                2 => rebuild::<2, 2>(&self.new, draft)?,
                5 => rebuild::<5, 5>(&self.new, draft)?,
                _ => rebuild::<KEY_SWITCH_INPUTS, KEY_SWITCH_OUTPUTS>(&self.old, draft)?,
            };
            if rebuilt != *joinsplit {
                return Err("a JoinSplit isn't the one its notes make".into());
            }
            for nullifier in rebuilt.nullifiers {
                if nullifiers.contains(&nullifier) {
                    return Err("the transaction spends a note twice".into());
                }
                nullifiers.push(nullifier);
            }
            for note in notes {
                let value = note.value().inner();
                if value == 0 {
                    continue;
                }
                let (label, to) = match self.new.scope_for_address(&note.recipient()) {
                    Some(_) => ("Change", "this wallet".to_string()),
                    None => ("Send", short(&note.recipient().to_raw_address_bytes())),
                };
                rows.push(Row {
                    label: label.into(),
                    value: format!("{} to {to}", zec(i128::from(value))),
                });
            }
        }
        if !tx.balances() {
            return Err("the fee isn't what the JoinSplits release".into());
        }
        let row = |label: &str, value: String| Row {
            label: label.into(),
            value,
        };
        rows.push(row("Fee", zec(i128::from(tx.fee))));
        rows.push(row("Expires after height", tx.expiry_height.to_string()));
        rows.push(row("Transaction id", short(&tx.txid())));
        rows.push(row("SigHash", short(&tx.sighash())));
        Ok((tx, rows))
    }
}

/// Rebuilds a JoinSplit from the notes of `draft`, all under `fvk`, as it must be on
/// chain, and returns the notes it makes.
fn rebuild<const N: usize, const M: usize>(
    fvk: &FullViewingKey,
    draft: &Draft,
) -> Result<(JoinSplit, Vec<Note>), String> {
    let inputs: [Note; N] = (draft.inputs.as_slice().try_into()).map_err(|_| "wrong size")?;
    let outputs: Vec<_> = draft
        .outputs
        .iter()
        .map(|&(address, value, rseed)| (address, NoteValue::from_raw(value), rseed))
        .collect();
    let outputs = outputs.try_into().map_err(|_| "wrong size")?;
    let notes = JoinSplitNotes::<N, M>::new(fvk, inputs, outputs)?;
    let joinsplit = JoinSplit::new(&notes.nullifiers(), notes.value_balance(), notes.outputs());
    Ok((joinsplit, notes.outputs().to_vec()))
}

/// The device holding its seed: its [`Profile`] and the keys that answer. Alice's
/// software wallet holds one too, since it does the same with the keys in the app.
pub struct Device {
    profile: Profile,
    /// Only the key switch proof takes `sk`.
    sk: SpendingKey,
    bonsai: SigningKey,
}

impl Device {
    /// Derives every key from `seed`, a ZIP 32 seed of 32 to 252 bytes: the spending
    /// key of account 0, and from it the Bonsai key and `s` ([`DeviceSecrets`]).
    pub fn from_seed(seed: &[u8]) -> Result<Self, String> {
        let sk = SpendingKey::from_zip32_seed(seed, COIN_TYPE, zip32::AccountId::ZERO)
            .map_err(|error| format!("ZIP 32: {error:?}"))?;
        let mut secrets = DeviceSecrets::derive(&sk);
        let bonsai = SigningKey::from_seed(
            KeyMode::Regular,
            &mut secrets.bonsai_secret,
            secrets.bonsai_public_seed,
        );
        Ok(Self {
            profile: Profile::new(
                FullViewingKey::from(&sk),
                secrets.trapdoor_secret.clone(),
                bonsai.public_key(),
            )?,
            sk,
            bonsai,
        })
    }

    /// What the device shares at pairing.
    pub fn profile(&self) -> &Profile {
        &self.profile
    }

    /// Checks `request` again and answers it: the profile for pairing, the
    /// authorization proof from `prover` for a key switch, or a Bonsai signature for a
    /// payment.
    pub fn answer(&self, request: &[u8], prover: &dyn KeySwitchProver) -> Result<Answer, String> {
        let profile = &self.profile;
        let (made, response, artifact_bytes) = match profile.check(request)?.task {
            Task::Export => {
                let len = 96 + 32 + profile.public_key.len();
                (
                    "viewing key, s and Bonsai public key",
                    profile.encode(),
                    len,
                )
            }
            Task::KeySwitch { extra, sighash } => {
                let trapdoor = profile.secret.trapdoor(&extra);
                let auth_proof = prover.prove(&self.sk, &extra, &trapdoor, &sighash)?;
                let len = auth_proof.len();
                (
                    "key switch authorization proof",
                    Response::KeySwitch { auth_proof }.encode(),
                    len,
                )
            }
            Task::Payment { sighash } => {
                let signature = self
                    .bonsai
                    .sign(&sighash, BONSAI_PROFILE.context)
                    .map_err(|error| format!("Bonsai signing: {error:?}"))?
                    .to_vec();
                let len = signature.len();
                (
                    "Bonsai signature over SigHash",
                    Response::Payment {
                        public_key: profile.public_key,
                        signature,
                    }
                    .encode(),
                    len,
                )
            }
        };
        Ok(Answer {
            made,
            response,
            artifact_bytes,
        })
    }
}

/// A request waiting on the user.
#[cfg(feature = "std")]
struct Inbox {
    request: Vec<u8>,
    review: Review,
}

/// A [`Device`] behind [`HardwareSigner`], whose user confirms or rejects in the
/// demo's UI.
#[cfg(feature = "std")]
pub struct VirtualKeystone {
    name: String,
    device: Device,
    inbox: Option<Inbox>,
    outbox: Option<Vec<u8>>,
}

#[cfg(feature = "std")]
impl VirtualKeystone {
    /// A virtual Keystone holding `seed`; see [`Device::from_seed`].
    pub fn from_seed(name: &str, seed: &[u8]) -> Result<Self, String> {
        Ok(Self {
            name: name.into(),
            device: Device::from_seed(seed)?,
            inbox: None,
            outbox: None,
        })
    }

    /// The device's name.
    pub fn name(&self) -> &str {
        &self.name
    }

    /// The device's Bonsai public key.
    pub fn public_key(&self) -> &[u8; PUBLIC_KEY_BYTES] {
        self.device.profile.public_key()
    }

    /// The review screen of the request waiting on the user, if any.
    pub fn review(&self) -> Option<&Review> {
        self.inbox.as_ref().map(|inbox| &inbox.review)
    }

    /// The user confirms: the device makes what the request asked for and queues its
    /// response.
    pub fn confirm(&mut self, circuits: &Circuits) -> Result<Confirmed, String> {
        let inbox = self.inbox.take().ok_or("nothing to confirm")?;
        if inbox.review.error.is_some() {
            return Err("the device refused this request".into());
        }
        let start = Instant::now();
        let answer = self.device.answer(&inbox.request, &circuits.auth)?;
        let millis = start.elapsed().as_millis() as u64;
        let response_bytes = answer.response.len();
        self.outbox = Some(answer.response);
        Ok(Confirmed {
            made: answer.made,
            millis,
            response_bytes,
            artifact_bytes: answer.artifact_bytes,
        })
    }

    /// The user rejects the request.
    pub fn reject(&mut self) {
        self.inbox = None;
        self.outbox = Some(Response::Rejected.encode());
    }
}

#[cfg(feature = "std")]
impl HardwareSigner for VirtualKeystone {
    fn send(&mut self, request: Vec<u8>) -> Result<(), String> {
        let request_bytes = request.len();
        let review = match self.device.profile.check(&request) {
            Ok(checked) => Review {
                title: checked.title,
                rows: checked.rows,
                request_bytes,
                error: None,
            },
            Err(error) => Review {
                title: "Request refused".into(),
                rows: Vec::new(),
                request_bytes,
                error: Some(error),
            },
        };
        self.outbox = None;
        self.inbox = Some(Inbox { request, review });
        Ok(())
    }

    fn receive(&mut self) -> Option<Vec<u8>> {
        self.outbox.take()
    }
}

#[cfg(all(test, feature = "std"))]
mod tests {
    use super::*;
    use crate::tx::Kind;
    use orchard::{
        keys::Scope,
        note::{RandomSeed, Rho},
        NoteVersion,
    };

    /// A note of `value` to `fvk`'s first address, with `rho` and `rseed` from `salt`.
    fn note(fvk: &FullViewingKey, value: u64, salt: u8) -> Note {
        let mut rho = [salt; 32];
        rho[31] &= 0x3f;
        let rho = Rho::from_bytes(&rho).unwrap();
        let rseed = RandomSeed::from_bytes([salt.wrapping_add(100); 32], &rho).unwrap();
        Note::from_parts(
            fvk.address_at(0u32, Scope::External),
            NoteValue::from_raw(value),
            rho,
            rseed,
            NoteVersion::V3,
        )
        .unwrap()
    }

    /// The device takes a request of each JoinSplit size. The firmware's tests build the same
    /// ones and pin the same digests and SigHashes, so both sides encode and sign alike.
    #[test]
    fn requests_of_each_size_match_the_firmwares() {
        let device = Device::from_seed(&[7; 32]).unwrap();
        let profile = device.profile();
        let theirs = Device::from_seed(&[9; 32]).unwrap().profile().old.clone();
        let theirs = theirs.address_at(0u32, Scope::External);
        let mine = profile.new.address_at(0u32, Scope::External);
        let change = profile.new.address_at(0u32, Scope::Internal);
        for (size, outputs, encoded, sighash) in [
            (
                2,
                vec![(theirs, 50_000), (change, 50_000)],
                "4f6786aee2309bc1d0498c56dda4a16f1a61e84f7712f1f92b8d218abddb7f7c",
                "7160b7c422a73752635563924fae40ee530b4897b737e62360fe702f987961be",
            ),
            (
                5,
                vec![
                    (theirs, 50_000),
                    (theirs, 10_000),
                    (mine, 20_000),
                    (change, 20_000),
                    (theirs, 0),
                ],
                "f2fb10d5ec260b48774312cb900bb0c18a75b450f94fa010de894e006bdeff37",
                "abb0d849607a59e3557715cf4074ab649d0ae80bcef9ac60afe43f946acd4127",
            ),
            (
                KEY_SWITCH_INPUTS,
                vec![(change, 100_000), (change, 0)],
                "2837abbe3355976db7f8d31d4d09c6e015a011e61426c143af20c968a151cbac",
                "e6260253141d3ff51bedd8f440cff83b4ca2f01dfd6025d331503ce6144825bb",
            ),
        ] {
            let key_switch = size == KEY_SWITCH_INPUTS;
            let from = if key_switch {
                &profile.old
            } else {
                &profile.new
            };
            let values = [70_000, 40_000].into_iter().chain([0; 8]).take(size);
            let draft = Draft {
                inputs: (1..)
                    .zip(values)
                    .map(|(salt, value)| note(from, value, salt))
                    .collect(),
                outputs: (3..)
                    .zip(outputs)
                    .map(|(salt, (address, value))| (address, value, [salt; 32]))
                    .collect(),
            };
            let (joinsplit, _) = match size {
                2 => rebuild::<2, 2>(from, &draft),
                5 => rebuild::<5, 5>(from, &draft),
                _ => rebuild::<KEY_SWITCH_INPUTS, KEY_SWITCH_OUTPUTS>(from, &draft),
            }
            .unwrap();
            let kind = if key_switch {
                let first = draft.inputs[0].nullifier(from);
                let extra = KeyCommitmentExtra::for_key_switch(&first);
                let trapdoor = profile.secret.trapdoor(&extra);
                Kind::KeySwitch {
                    commitment: KeyCommitment::derive(from, &extra, &trapdoor).to_bytes(),
                    auth_proof: Vec::new(),
                }
            } else {
                Kind::Payment
            };
            let tx = Transaction {
                expiry_height: 1_000,
                fee: 10_000,
                kind,
                joinsplits: vec![joinsplit],
                anchor: crate::tx::H32([1; 32]),
                proofs: Vec::new(),
            };
            let (transaction, joinsplits) = (tx.encode(), vec![draft]);
            let request = if key_switch {
                Request::KeySwitch {
                    transaction,
                    joinsplits,
                }
            } else {
                Request::Payment {
                    transaction,
                    joinsplits,
                }
            }
            .encode();
            profile.check(&request).unwrap();
            let digest = blake2b_simd::Params::new().hash_length(32).hash(&request);
            assert_eq!(
                (
                    hex::encode(digest.as_bytes()).as_str(),
                    hex::encode(tx.sighash()).as_str()
                ),
                (encoded, sighash),
                "{size}"
            );
        }
    }
}
