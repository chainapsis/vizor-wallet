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
        DeviceSecrets, JoinSplitNotes, KeyCommitment, KeyCommitmentExtra, KeyCommitmentTrapdoor,
        TrapdoorSecret,
    },
    keys::{FullViewingKey, SpendingKey},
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
    tx::{ovk, short, zec, JoinSplit, Kind, Output, Transaction},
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
    KeySwitch { sighash: [u8; 32] },
    Payment { sighash: [u8; 32] },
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

/// What the device shares with its phone at pairing: its viewing key, the secret `s`
/// that its trapdoor comes from, and its Bonsai public key.
#[derive(Clone)]
pub struct Profile {
    fvk: FullViewingKey,
    secret: TrapdoorSecret,
    public_key: [u8; PUBLIC_KEY_BYTES],
}

impl Profile {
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
        Ok(Self {
            fvk: FullViewingKey::from_bytes(&fvk).ok_or("invalid viewing key")?,
            secret: TrapdoorSecret::from_bytes(secret),
            public_key,
        })
    }

    /// The pairing response that carries this profile.
    pub fn encode(&self) -> Vec<u8> {
        Response::Export {
            fvk: self.fvk.to_bytes(),
            secret: self.secret.to_bytes(),
            public_key: self.public_key,
        }
        .encode()
    }

    /// The device's Bonsai public key, which its key commitment binds.
    pub fn public_key(&self) -> &[u8; PUBLIC_KEY_BYTES] {
        &self.public_key
    }

    /// The `extra` bytes of the key commitment: the Bonsai public key.
    fn extra(&self) -> KeyCommitmentExtra {
        KeyCommitmentExtra::from_bytes(self.public_key)
    }

    /// The trapdoor `r` of the commitment to the Bonsai public key, derived from `s`.
    fn trapdoor(&self) -> KeyCommitmentTrapdoor {
        self.secret.trapdoor(&self.extra())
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
                let (tx, mut rows) = self.transaction(&transaction, &joinsplits)?;
                let own =
                    KeyCommitment::derive(&self.fvk, &self.extra(), &self.trapdoor()).to_bytes();
                if tx.kind.commitment() != Some(&own) {
                    return Err("C doesn't open to this device's keys and Bonsai key".into());
                }
                rows.insert(
                    0,
                    row("Registers", format!("key commitment C {}", short(&own))),
                );
                rows.insert(1, row("Bonsai public key", short(&self.public_key)));
                Ok(checked(
                    Task::KeySwitch {
                        sighash: tx.sighash(),
                    },
                    "Switch to this device's key",
                    rows,
                ))
            }
            Request::Payment {
                transaction,
                joinsplits,
            } => {
                let (tx, rows) = self.transaction(&transaction, &joinsplits)?;
                if !matches!(tx.kind, Kind::Payment) {
                    return Err("a payment can't register a key commitment".into());
                }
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
    /// don't release. Lists what leaves the wallet, the change, the fee, the expiry
    /// and the SigHash it signs.
    fn transaction(
        &self,
        bytes: &[u8],
        drafts: &[Draft],
    ) -> Result<(Transaction, Vec<Row>), String> {
        let tx = Transaction::decode_unsigned(bytes)?;
        if drafts.len() != tx.joinsplits.len() {
            return Err("the notes are not for the transaction's JoinSplits".into());
        }
        let mut nullifiers = Vec::new();
        let mut rows = Vec::new();
        for (joinsplit, draft) in tx.joinsplits.iter().zip(drafts) {
            let (rebuilt, notes) = match draft.inputs.len() {
                2 => rebuild::<2>(&self.fvk, draft, joinsplit)?,
                5 => rebuild::<5>(&self.fvk, draft, joinsplit)?,
                size => return Err(format!("no JoinSplit takes {size} notes")),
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
                let (label, to) = match self.fvk.scope_for_address(&note.recipient()) {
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

/// Rebuilds a JoinSplit from the notes of `draft`, as it must be on chain, and returns
/// the notes it makes. It takes the payload hashes from `sent`: they aren't made from
/// the notes, and can't change who is paid.
fn rebuild<const N: usize>(
    fvk: &FullViewingKey,
    draft: &Draft,
    sent: &JoinSplit,
) -> Result<(JoinSplit, Vec<Note>), String> {
    let inputs: [Note; N] = (draft.inputs.as_slice().try_into()).map_err(|_| "wrong size")?;
    let outputs: Vec<_> = draft
        .outputs
        .iter()
        .map(|&(address, value, rseed)| (address, NoteValue::from_raw(value), rseed))
        .collect();
    let outputs = outputs.try_into().map_err(|_| "wrong size")?;
    let notes = JoinSplitNotes::<N>::new(fvk, inputs, outputs)?;
    let balance = i64::try_from(notes.value_balance()).map_err(|_| "the balance is too large")?;
    let made = notes.outputs().iter().zip(&sent.outputs);
    let made =
        made.map(|(note, sent)| Output::rebuild(&ovk(fvk, note), note, sent.payload.clone()));
    let joinsplit = JoinSplit::new(&notes.nullifiers(), balance, made.collect());
    Ok((joinsplit, notes.outputs().to_vec()))
}

/// A Bonsai signature with the public key that made it.
#[derive(Clone, Debug)]
pub struct Signature {
    /// The Bonsai public key.
    pub public_key: [u8; PUBLIC_KEY_BYTES],
    /// Its signature over a SigHash.
    pub signature: Vec<u8>,
}

/// The device holding its seed: its [`Profile`] and the keys that answer.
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
            profile: Profile {
                fvk: FullViewingKey::from(&sk),
                secret: secrets.trapdoor_secret,
                public_key: bonsai.public_key(),
            },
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
            Task::KeySwitch { sighash } => {
                let auth_proof =
                    prover.prove(&self.sk, &profile.extra(), &profile.trapdoor(), &sighash)?;
                let len = auth_proof.len();
                (
                    "key switch authorization proof",
                    Response::KeySwitch { auth_proof }.encode(),
                    len,
                )
            }
            Task::Payment { sighash } => {
                let Signature {
                    public_key,
                    signature,
                } = self.sign_unreviewed(&sighash)?;
                let len = signature.len();
                (
                    "Bonsai signature over SigHash",
                    Response::Payment {
                        public_key,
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

    /// Signs `sighash` with no review, as whoever owns the device could. Only
    /// [`Device::answer`] and the attack that borrows another wallet's registration
    /// use this.
    pub fn sign_unreviewed(&self, sighash: &[u8; 32]) -> Result<Signature, String> {
        Ok(Signature {
            public_key: self.profile.public_key,
            signature: self
                .bonsai
                .sign(sighash, BONSAI_PROFILE.context)
                .map_err(|error| format!("Bonsai signing: {error:?}"))?
                .to_vec(),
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

    /// Signs `sighash` with no review; see [`Device::sign_unreviewed`].
    pub fn sign_unreviewed(&self, sighash: &[u8; 32]) -> Result<Signature, String> {
        self.device.sign_unreviewed(sighash)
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
    use orchard::{
        keys::{Scope, SpendingKey},
        note::{RandomSeed, Rho},
        Address, NoteVersion,
    };

    use super::*;
    use crate::{phone::Phone, tx::H32};

    fn address(fvk: &FullViewingKey, scope: Scope) -> Address {
        fvk.address_at(0u32, scope)
    }

    /// A payment of 5 with change of 3 from `fvk`, as the phone builds it, with its notes.
    fn payment<const N: usize>(fvk: &FullViewingKey) -> (Transaction, Draft) {
        let inputs: [Note; N] = std::array::from_fn(|index| {
            let rho = Rho::from_bytes(&[index as u8 + 1; 32]).unwrap();
            let rseed = RandomSeed::from_bytes([9; 32], &rho).unwrap();
            let value = NoteValue::from_raw(if index == 0 { 9 } else { 0 });
            let to = address(fvk, Scope::External);
            Note::from_parts(to, value, rho, rseed, NoteVersion::V3).unwrap()
        });
        let bob = FullViewingKey::from(&SpendingKey::from_bytes([3; 32]).unwrap());
        let outputs: [_; N] = std::array::from_fn(|index| {
            let (to, value) = match index {
                0 => (address(&bob, Scope::External), 5),
                1 => (address(fvk, Scope::Internal), 3),
                _ => (address(&bob, Scope::External), 0),
            };
            (to, value, [index as u8; 32])
        });
        let made = outputs.map(|(to, value, rseed)| (to, NoteValue::from_raw(value), rseed));
        let notes = JoinSplitNotes::new(fvk, inputs, made).unwrap();
        let encrypt = |note| Output::encrypt(&ovk(fvk, note), note);
        let joinsplit = JoinSplit::new(
            &notes.nullifiers(),
            1,
            notes.outputs().iter().map(encrypt).collect(),
        );
        let tx = Transaction {
            expiry_height: 40,
            fee: 1,
            kind: Kind::Payment,
            joinsplits: vec![joinsplit],
            anchor: H32([1; 32]),
            proofs: Vec::new(),
        };
        let draft = Draft {
            inputs: inputs.to_vec(),
            outputs: outputs.to_vec(),
        };
        (tx, draft)
    }

    fn check_payment<const N: usize>() {
        let device = Device::from_seed(&[7; 32]).unwrap();
        let profile = device.profile();
        let (tx, draft) = payment::<N>(&profile.fvk);
        let sighash = |tx: &Transaction, draft: &Draft| {
            let request = Request::Payment {
                transaction: tx.encode(),
                joinsplits: vec![draft.clone()],
            };
            match profile.check(&request.encode())?.task {
                Task::Payment { sighash } => Ok(sighash),
                _ => Err("not a payment".to_string()),
            }
        };

        // The device signs the SigHash of the transaction with the whole payloads, from
        // a request that has only their hashes.
        let sent = tx.with_payload_hashes();
        assert_eq!(tx.encode().len() - sent.encode().len(), N * (1600 - 32));
        assert_eq!(sighash(&sent, &draft), Ok(tx.sighash()));
        // It takes no request with whole payloads.
        assert!(sighash(&tx, &draft).is_err());

        // It refuses ciphertexts, recipients and values that don't match the notes.
        let changes: [fn(&mut Output); 4] = [
            |output| output.enc[0] ^= 1,
            |output| output.enc[579] ^= 1,
            |output| output.out[0] ^= 1,
            |output| output.epk.0[0] ^= 1,
        ];
        for index in 0..N {
            for change in changes {
                let mut changed = sent.clone();
                change(&mut changed.joinsplits[0].outputs[index]);
                assert!(sighash(&changed, &draft).is_err());
            }
        }
        let mut other = draft.clone();
        other.outputs[0].0 = address(&profile.fvk, Scope::External);
        assert!(sighash(&sent, &other).is_err());
        let mut other = draft.clone();
        (other.outputs[0].1, other.outputs[1].1) = (4, 4);
        assert!(sighash(&sent, &other).is_err());

        // Another payload is another transaction, so a signature binds the payloads.
        let mut changed = sent.clone();
        changed.joinsplits[0].outputs[0].payload = crate::tx::Payload::Hash(H32([1; 32]));
        assert_ne!(sighash(&changed, &draft).unwrap(), tx.sighash());

        // The sender recovers what it paid with one key and its change with the other.
        for (index, output) in tx.joinsplits[0].outputs.iter().enumerate() {
            let rho = tx.joinsplits[0].nullifiers[index].0;
            for scope in [Scope::External, Scope::Internal] {
                let recovered = output.recover(&profile.fvk.to_ovk(scope), &rho);
                let own = (scope == Scope::Internal) == (index == 1);
                assert_eq!(
                    recovered.map(|note| note.value().inner()),
                    own.then_some(draft.outputs[index].1)
                );
            }
        }
    }

    #[test]
    fn device_signs_only_the_outputs_its_notes_make() {
        check_payment::<2>();
        check_payment::<5>();
    }

    /// The phone gets `s` at pairing and derives the same `r` and C as the device.
    #[test]
    fn phone_derives_the_device_trapdoor_and_commitment() {
        let device = Device::from_seed(&[7; 32]).unwrap();
        let profile = device.profile();
        let mut phone = Phone::default();
        phone.accept_export(&profile.encode()).unwrap();
        assert_eq!(
            phone.trapdoor().unwrap().to_bytes(),
            profile.trapdoor().to_bytes()
        );
        assert_eq!(
            phone.commitment().unwrap(),
            KeyCommitment::derive(&profile.fvk, &profile.extra(), &profile.trapdoor())
        );
    }
}
