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
        KeyCommitmentTrapdoor, OrchardRecoveryNotes, TrapdoorSecret, KEY_SWITCH_INPUTS,
        KEY_SWITCH_OUTPUTS,
    },
    keys::{FullViewingKey, Scope, SpendingKey},
    note::Nullifier,
    value::NoteValue,
    Note,
};
use serde::Serialize;
use zpq_blake2_160::{
    lite::{SigningKey, PUBLIC_KEY_BYTES},
    KeyMode,
};

#[cfg(feature = "std")]
use crate::{circuits::Circuits, wire::HardwareSigner};
use crate::{
    config::{BONSAI_PROFILE, COIN_TYPE},
    tx::{
        ovk, short, zec, JoinSplit, Memo, OrchardSpend, Output, Payload, Transaction, EMPTY_MEMO,
        H32,
    },
    wire::{Draft, OrchardNotes, Request, Response},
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
                orchard,
            } => {
                let (tx, mut rows) = self.transaction(&transaction, &joinsplits, Some(&orchard))?;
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
                let (tx, rows) = self.transaction(&transaction, &joinsplits, None)?;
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

    /// Rebuilds the JoinSplit of `draft` with these `payloads`, see [`rebuild`]. Ten notes
    /// are a key switch's, from the old addresses.
    fn rebuild(
        &self,
        draft: &Draft,
        payloads: Vec<Payload>,
    ) -> Result<(JoinSplit, Vec<Note>), String> {
        let (old, new) = (&self.old, &self.new);
        match draft.inputs.len() {
            2 => rebuild::<2, 2>(new, new, draft, payloads),
            5 => rebuild::<5, 5>(new, new, draft, payloads),
            _ => rebuild::<KEY_SWITCH_INPUTS, KEY_SWITCH_OUTPUTS>(old, new, draft, payloads),
        }
    }

    /// Parses the unsigned transaction, a key switch that spends the `orchard` notes or a
    /// payment if that's `None`. Rebuilds each JoinSplit and each spend of Orchard notes from
    /// the full notes, refusing one that differs, a note spent twice and a fee that the two
    /// pools don't release. A key switch spends notes of the old addresses and a payment notes
    /// of the new ones. Refuses a memo that [`shown_memo`] does, and any in a key switch or on
    /// change. Lists what comes from the Orchard pool, what leaves the wallet, each memo, the
    /// change, the fee, the expiry and the SigHash it signs. Only a new address counts as this
    /// wallet's.
    fn transaction(
        &self,
        bytes: &[u8],
        drafts: &[Draft],
        orchard: Option<&[OrchardNotes]>,
    ) -> Result<(Transaction, Vec<Row>), String> {
        let key_switch = orchard.is_some();
        let tx = Transaction::decode_unsigned(bytes, key_switch)?;
        let orchard = orchard.unwrap_or_default();
        let spends = tx.orchard.as_ref().map_or(&[][..], |bundle| &bundle.spends);
        if drafts.len() != tx.joinsplits.len() || orchard.len() != spends.len() {
            return Err("the notes are not for the transaction's proofs".into());
        }
        let mut orchard_nullifiers = Vec::new();
        for (spend, notes) in spends.iter().zip(orchard) {
            let notes = OrchardRecoveryNotes::new(&self.old, *notes)?;
            if OrchardSpend::new(&notes.nullifiers(), notes.value_balance()) != *spend {
                return Err("a spend of Orchard notes isn't the one its notes make".into());
            }
            add_new(&mut orchard_nullifiers, &spend.nullifiers)?;
        }
        let mut nullifiers = Vec::new();
        let mut rows = Vec::new();
        if !spends.is_empty() {
            let [value, _] = tx.released();
            rows.push(Row {
                label: "From old Orchard notes".into(),
                value: zec(value),
            });
        }
        for (joinsplit, draft) in tx.joinsplits.iter().zip(drafts) {
            let outputs = joinsplit.outputs.iter();
            let payloads = outputs.map(|output| output.payload.clone()).collect();
            let (rebuilt, notes) = self.rebuild(draft, payloads)?;
            if rebuilt != *joinsplit {
                return Err("a JoinSplit isn't the one its notes make".into());
            }
            add_new(&mut nullifiers, &rebuilt.nullifiers)?;
            for (note, (.., memo)) in notes.iter().zip(&draft.outputs) {
                let value = note.value().inner();
                let scope = self.new.scope_for_address(&note.recipient());
                if (key_switch || scope == Some(Scope::Internal)) && *memo != EMPTY_MEMO {
                    return Err("a key switch and change can't carry a memo".into());
                }
                let memo = shown_memo(memo)?;
                if value == 0 && memo.is_none() {
                    continue;
                }
                let (label, to) = match scope {
                    Some(_) => ("Change", "this wallet".to_string()),
                    None => ("Send", short(&note.recipient().to_raw_address_bytes())),
                };
                rows.push(Row {
                    label: label.into(),
                    value: format!("{} to {to}", zec(i128::from(value))),
                });
                rows.extend(memo.map(|value| Row {
                    label: "Memo".into(),
                    value,
                }));
            }
        }
        if !tx.balances() {
            return Err("the fee isn't what the transaction releases".into());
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

/// What the device shows for a memo: its text, or `None` for the empty memo. Refuses one that
/// a Keystone's screen can't show for what it is: bytes that aren't text, text without a
/// character, and text with anything but printable ASCII and line feeds.
pub(crate) fn shown_memo(memo: &Memo) -> Result<Option<String>, String> {
    if *memo == EMPTY_MEMO {
        return Ok(None);
    }
    let text = core::str::from_utf8(memo).unwrap_or_default();
    let text = text.trim_end_matches('\0');
    if text.is_empty() || !text.bytes().all(|byte| matches!(byte, b'\n' | b' '..=b'~')) {
        return Err("an output has a memo that the screen can't show".into());
    }
    Ok(Some(text.into()))
}

/// Adds `nullifiers` to the ones `seen` in their pool, refusing any that's already there.
fn add_new(seen: &mut Vec<H32>, nullifiers: &[H32]) -> Result<(), String> {
    for nullifier in nullifiers {
        if seen.contains(nullifier) {
            return Err("the transaction spends a note twice".into());
        }
        seen.push(*nullifier);
    }
    Ok(())
}

/// Rebuilds a JoinSplit from the notes of `draft`, all under `fvk`, as it must be on
/// chain, and returns the notes it makes. The wallet whose new addresses `new` views can
/// recover its outputs. Their `payloads` aren't made from the notes, so the device can't
/// check them, but they can't change who is paid.
fn rebuild<const N: usize, const M: usize>(
    fvk: &FullViewingKey,
    new: &FullViewingKey,
    draft: &Draft,
    payloads: Vec<Payload>,
) -> Result<(JoinSplit, Vec<Note>), String> {
    let inputs: [Note; N] = (draft.inputs.as_slice().try_into()).map_err(|_| "wrong size")?;
    let outputs: Vec<_> = draft
        .outputs
        .iter()
        .map(|&(address, value, rseed, _)| (address, NoteValue::from_raw(value), rseed))
        .collect();
    let outputs = outputs.try_into().map_err(|_| "wrong size")?;
    let notes = JoinSplitNotes::<N, M>::new(fvk, inputs, outputs)?;
    let made = notes.outputs().iter().zip(&draft.outputs).zip(payloads);
    let made = made
        .map(|((note, (.., memo)), payload)| Output::rebuild(&ovk(new, note), note, memo, payload));
    let made = made.collect::<Result<_, _>>()?;
    let joinsplit = JoinSplit::new(&notes.nullifiers(), notes.value_balance(), made);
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
        let answer = self.device.answer(&inbox.request, circuits)?;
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
    use crate::tx::{Kind, OrchardBundle};
    use orchard::{
        bundle::opaque_payloads::OpaquePayload,
        keys::Scope,
        note::{RandomSeed, Rho},
        NoteVersion,
    };

    /// A note of `value` and `version` to `fvk`'s first address, with `rho` and `rseed` from
    /// `salt`.
    fn note(fvk: &FullViewingKey, value: u64, salt: u8, version: NoteVersion) -> Note {
        let mut rho = [salt; 32];
        rho[31] &= 0x3f;
        let rho = Rho::from_bytes(&rho).unwrap();
        let rseed = RandomSeed::from_bytes([salt.wrapping_add(100); 32], &rho).unwrap();
        Note::from_parts(
            fvk.address_at(0u32, Scope::External),
            NoteValue::from_raw(value),
            rho,
            rseed,
            version,
        )
        .unwrap()
    }

    /// Each output's payload hash in the requests that the firmware's tests build too.
    fn payload_hashes() -> Vec<Payload> {
        let hashes = (11..16).map(|byte| Payload::Hash(H32([byte; 32])));
        hashes.collect()
    }

    /// The transaction of one JoinSplit that takes `size` notes of wallet 7, with these
    /// payloads, and its notes. Of two it pays wallet 9 and keeps the rest as change, and
    /// of five it has zero-value notes in the slots it doesn't use. Of ten it's a key
    /// switch to change. The firmware's tests build the same ones.
    fn sample(profile: &Profile, size: usize, payloads: Vec<Payload>) -> (Transaction, Draft) {
        let theirs = Device::from_seed(&[9; 32]).unwrap().profile().old.clone();
        let theirs = theirs.address_at(0u32, Scope::External);
        let mine = profile.new.address_at(0u32, Scope::External);
        let change = profile.new.address_at(0u32, Scope::Internal);
        let key_switch = size == KEY_SWITCH_INPUTS;
        let (from, outputs) = match size {
            2 => (&profile.new, vec![(theirs, 50_000), (change, 50_000)]),
            5 => (
                &profile.new,
                vec![
                    (theirs, 50_000),
                    (theirs, 10_000),
                    (mine, 20_000),
                    (change, 20_000),
                    (theirs, 0),
                ],
            ),
            _ => (&profile.old, vec![(change, 100_000), (change, 0)]),
        };
        let values = [70_000, 40_000].into_iter().chain([0; 8]).take(size);
        let draft = Draft {
            inputs: (1..)
                .zip(values)
                .map(|(salt, value)| note(from, value, salt, NoteVersion::V3))
                .collect(),
            outputs: (3..)
                .zip(outputs)
                .map(|(salt, (address, value))| (address, value, [salt; 32], EMPTY_MEMO))
                .collect(),
        };
        let (joinsplit, _) = profile.rebuild(&draft, payloads).unwrap();
        let kind = if key_switch {
            let extra = KeyCommitmentExtra::for_key_switch(&draft.inputs[0].nullifier(from));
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
            orchard: None,
            joinsplits: vec![joinsplit],
            anchor: H32([1; 32]),
            proofs: Vec::new(),
        };
        (tx, draft)
    }

    /// The key switch of [`sample`] with old Orchard notes of wallet 7 too, whose value joins
    /// its change. The firmware's tests build the same one.
    fn orchard_sample(profile: &Profile) -> (Transaction, Draft, OrchardNotes) {
        let (mut tx, mut draft) = sample(profile, KEY_SWITCH_INPUTS, payload_hashes());
        let mut salts = 21..;
        let notes = [60_000, 30_000, 0, 0, 0, 0, 0, 0, 0, 0].map(|value| {
            let salt = salts.next().unwrap();
            note(&profile.old, value, salt, NoteVersion::V2)
        });
        draft.outputs[0].1 += 90_000;
        tx.joinsplits[0] = profile.rebuild(&draft, payload_hashes()).unwrap().0;
        let spent = OrchardRecoveryNotes::new(&profile.old, notes).unwrap();
        tx.orchard = Some(OrchardBundle {
            spends: vec![OrchardSpend::new(
                &spent.nullifiers(),
                spent.value_balance(),
            )],
            anchor: H32([2; 32]),
            proofs: Vec::new(),
        });
        (tx, draft, notes)
    }

    /// The transaction and notes of [`sample`] with a memo on some outputs, each given as the
    /// output's index and the memo's bytes.
    fn with_memos(
        profile: &Profile,
        size: usize,
        memos: &[(usize, &[u8])],
    ) -> (Transaction, Draft) {
        let (mut tx, mut draft) = sample(profile, size, payload_hashes());
        for (output, bytes) in memos {
            let memo = &mut draft.outputs[*output].3;
            *memo = [0; 512];
            memo[..bytes.len()].copy_from_slice(bytes);
        }
        tx.joinsplits[0] = profile.rebuild(&draft, payload_hashes()).unwrap().0;
        (tx, draft)
    }

    /// The request for `tx`, whose one JoinSplit has the notes of `draft`, with the `orchard`
    /// notes if it's a key switch.
    fn request(tx: &Transaction, draft: &Draft, orchard: &[OrchardNotes]) -> Vec<u8> {
        let (transaction, joinsplits) = (tx.encode(), vec![draft.clone()]);
        match tx.kind {
            Kind::KeySwitch { .. } => Request::KeySwitch {
                transaction,
                joinsplits,
                orchard: orchard.to_vec(),
            },
            Kind::Payment => Request::Payment {
                transaction,
                joinsplits,
            },
        }
        .encode()
    }

    /// The device takes a request of each JoinSplit size, and one with old Orchard notes. The
    /// firmware's tests build the same ones and pin the same digests and SigHashes, so both
    /// sides encode and sign alike.
    #[test]
    fn requests_match_the_firmwares() {
        let device = Device::from_seed(&[7; 32]).unwrap();
        let profile = device.profile();
        let of_size = |size| {
            let (tx, draft) = sample(profile, size, payload_hashes());
            (request(&tx, &draft, &[]), tx)
        };
        let (tx, draft, notes) = orchard_sample(profile);
        let with_orchard = (request(&tx, &draft, &[notes]), tx);
        let (tx, draft) = with_memos(
            profile,
            5,
            &[
                (0, b"Invoice 42\nThanks, Bob!"),
                (2, &[b'~'; 512]),
                (4, b"No value, only a memo"),
            ],
        );
        let with_memos = (request(&tx, &draft, &[]), tx);
        for ((request, tx), encoded, sighash) in [
            (
                of_size(2),
                "e82f82db217d62581dc14d8a99e750e3ec888248904b44f451e4bddfc71fbe6b",
                "54c8ec79bb371ece8503a8d13287faa0a7f1a4b0b5d1f84a97f55f41fec4bab2",
            ),
            (
                of_size(5),
                "1279e9d6e9d74a8a68b8d0a6c36eeb233df53fd21552239660da4d8de4427931",
                "4a4ba30c80823225517ec365d7635183adc3a44da3fb4fe398779064224a323a",
            ),
            (
                of_size(KEY_SWITCH_INPUTS),
                "f1cabe08a99228c443893d9c416f651d0360b3ff356d0464710569cc06bcdf1b",
                "9f9d12469524d281aa5a0e6738e7508d5491ac794f56dedf57e2cf86a421bfdc",
            ),
            (
                with_orchard,
                "37ab55a6326fb319095ecae3baf595576b1244e82c0ea1bfa18b6e748f4e75aa",
                "63a676c8e7c26e03db4a2e9e49373a4e1215649661146ee5f0820e9c151ded02",
            ),
            (
                with_memos,
                "d90900bd9af24e3d552848778c348c029196609c7d7035e57b106796e2e4d013",
                "128ef496f6fd4c8d49f608ba7e0772bbbd8ea49af14f00e6dbf202b3e6c17529",
            ),
        ] {
            profile.check(&request).unwrap();
            let digest = blake2b_simd::Params::new().hash_length(32).hash(&request);
            assert_eq!(
                (
                    hex::encode(digest.as_bytes()).as_str(),
                    hex::encode(tx.sighash()).as_str()
                ),
                (encoded, sighash)
            );
        }
    }

    /// The device refuses a memo that its screen can't show, and any on change or in a key
    /// switch, as the firmware does.
    #[test]
    fn refuses_memos_it_does_not_show() {
        let device = Device::from_seed(&[7; 32]).unwrap();
        let profile = device.profile();
        let unshown = "an output has a memo that the screen can't show";
        let misplaced = "a key switch and change can't carry a memo";
        for (size, output, memo, why) in [
            (2, 0, &b"caf\xc3\xa9"[..], unshown),
            (2, 0, b"pay\0Bob", unshown),
            (2, 0, b"\xff\x01", unshown),
            (2, 0, b"", unshown),
            (5, 4, b"\xff", unshown),
            (2, 1, b"change", misplaced),
            (KEY_SWITCH_INPUTS, 1, b"no value", misplaced),
        ] {
            let (tx, draft) = with_memos(profile, size, &[(output, memo)]);
            let refused = profile.check(&request(&tx, &draft, &[]));
            assert_eq!(refused.err().as_deref(), Some(why));
        }
    }

    /// The device signs the SigHash of the transaction with the whole payloads, from a
    /// request that has only their hashes, and refuses an output that its notes don't make.
    #[test]
    fn device_signs_only_the_outputs_its_notes_make() {
        let device = Device::from_seed(&[7; 32]).unwrap();
        let profile = device.profile();
        let sighash = |tx: &Transaction, draft: &Draft| {
            Ok::<_, String>(match profile.check(&request(tx, draft, &[]))?.task {
                Task::Payment { sighash } | Task::KeySwitch { sighash, .. } => sighash,
                Task::Export => unreachable!("a request with a transaction"),
            })
        };
        for size in [2, 5, KEY_SWITCH_INPUTS] {
            let payloads = (1..6).map(|byte| OpaquePayload::from_bytes(vec![byte; 1_600]).unwrap());
            let (tx, draft) = sample(profile, size, payloads.map(Payload::Full).collect());
            let sent = tx.with_payload_hashes();
            let outputs = tx.outputs().count();
            assert_eq!(
                tx.encode().len() - sent.encode().len(),
                outputs * (1_600 - 32)
            );
            assert_eq!(sighash(&sent, &draft), Ok(tx.sighash()));
            assert!(sighash(&tx, &draft).is_err());

            let changes: [fn(&mut Output); 4] = [
                |output| output.enc[0] ^= 1,
                |output| output.enc[579] ^= 1,
                |output| output.out[0] ^= 1,
                |output| output.epk.0[0] ^= 1,
            ];
            for index in 0..outputs {
                for change in changes {
                    let mut changed = sent.clone();
                    change(&mut changed.joinsplits[0].outputs[index]);
                    assert!(sighash(&changed, &draft).is_err());
                }
            }
            // Another payload makes another transaction, so a signature binds the payloads.
            let mut changed = sent.clone();
            changed.joinsplits[0].outputs[0].payload = Payload::Hash(H32([1; 32]));
            assert_ne!(sighash(&changed, &draft).unwrap(), tx.sighash());

            // The sender recovers its change with the internal outgoing key of its new
            // addresses, and the other outputs with the external one.
            for (index, output) in tx.outputs().enumerate() {
                let rho = Rho::from_bytes(&tx.joinsplits[0].nullifiers[index].0).unwrap();
                let (address, value, ..) = draft.outputs[index];
                let change = profile.new.scope_for_address(&address) == Some(Scope::Internal);
                for (scope, own) in [(Scope::Internal, change), (Scope::External, !change)] {
                    let recovered = (output.parse().unwrap())
                        .recover(&profile.new.to_ovk(scope), rho)
                        .map(|(note, address, _)| (address, note.value().inner()));
                    assert_eq!(recovered, own.then_some((address, value)));
                }
            }
        }
    }

    /// The device refuses old Orchard notes that it can't account for, and any in a payment.
    #[test]
    fn device_refuses_orchard_notes_that_do_not_match() {
        let device = Device::from_seed(&[7; 32]).unwrap();
        let profile = device.profile();
        let (honest, draft, notes) = orchard_sample(profile);
        let refused = |tx: &Transaction, draft: &Draft, notes: &[OrchardNotes]| {
            profile.check(&request(tx, draft, notes)).err().unwrap()
        };
        let changed = |change: fn(&mut OrchardBundle)| {
            let mut tx = honest.clone();
            change(tx.orchard.as_mut().unwrap());
            tx
        };
        let theirs = Device::from_seed(&[9; 32]).unwrap();
        let mut stolen = notes;
        stolen[1] = note(&theirs.profile().old, 30_000, 22, NoteVersion::V2);
        let (mut payment, payment_draft) = sample(profile, 2, payload_hashes());
        payment.orchard = honest.orchard.clone();
        let mut without = honest.clone();
        without.orchard = None;

        let differs = "a spend of Orchard notes isn't the one its notes make";
        let miscounted = "the notes are not for the transaction's proofs";
        for (tx, draft, notes, why) in [
            (
                changed(|bundle| bundle.spends[0].value_balance += 1),
                &draft,
                &[notes][..],
                differs,
            ),
            (
                changed(|bundle| bundle.spends[0].nullifiers.swap(0, 1)),
                &draft,
                &[notes],
                differs,
            ),
            (
                changed(|bundle| bundle.spends.push(bundle.spends[0].clone())),
                &draft,
                &[notes, notes],
                "the transaction spends a note twice",
            ),
            (
                honest.clone(),
                &draft,
                &[stolen],
                "an input note is not for this viewing key",
            ),
            (honest.clone(), &draft, &[], miscounted),
            (without, &draft, &[notes], miscounted),
            (
                payment,
                &payment_draft,
                &[],
                "the transaction has a bundle that it can't have",
            ),
        ] {
            assert_eq!(refused(&tx, draft, notes), why);
        }
    }
}
