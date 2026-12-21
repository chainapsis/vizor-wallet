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
        DeviceSecrets, JoinSplitWitness, KeyCommitment, KeyCommitmentExtra, KeyCommitmentTrapdoor,
        PaymentAuthorization, TreePath,
    },
    keys::{FullViewingKey, SpendingKey},
};
use serde::Serialize;
use zpq_blake2_160::{v2::SigningKey, KeyMode};

use crate::{
    config::{BONSAI_PROFILE, COIN_TYPE},
    tx::{short, zec, JoinSplit, Kind, Transaction},
    wire::{Draft, Request, Response},
};
#[cfg(feature = "std")]
use crate::{wire::HardwareSigner, Circuits};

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

/// What the device shares with its phone at pairing: its viewing key, `r` and its
/// Bonsai public key.
#[derive(Clone)]
pub struct Profile {
    fvk: FullViewingKey,
    trapdoor: KeyCommitmentTrapdoor,
    public_key: Vec<u8>,
    extra: KeyCommitmentExtra,
}

impl Profile {
    /// Reads the profile from its pairing response, the form a Keystone keeps it in.
    pub fn decode(bytes: &[u8]) -> Result<Self, String> {
        let Response::Export {
            fvk,
            trapdoor,
            public_key,
        } = Response::decode(bytes)?
        else {
            return Err("not a pairing response".into());
        };
        Ok(Self {
            fvk: FullViewingKey::from_bytes(&fvk).ok_or("invalid viewing key")?,
            trapdoor: KeyCommitmentTrapdoor::from_bytes(trapdoor),
            extra: BONSAI_PROFILE.key_digest(&public_key),
            public_key,
        })
    }

    /// The pairing response that carries this profile.
    pub fn encode(&self) -> Vec<u8> {
        Response::Export {
            fvk: self.fvk.to_bytes(),
            trapdoor: self.trapdoor.to_bytes(),
            public_key: self.public_key.clone(),
        }
        .encode()
    }

    /// The digest `k` of the device's Bonsai public key.
    pub fn key_digest(&self) -> [u8; 32] {
        self.extra.to_bytes()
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
                    row("Trapdoor r", "derived from the seed".into()),
                    row("Bonsai key k", short(&self.extra.to_bytes())),
                    row("Profile", BONSAI_PROFILE.name.into()),
                ],
            )),
            Request::KeySwitch {
                transaction,
                joinsplits,
            } => {
                let (tx, mut rows) = self.transaction(&transaction, &joinsplits)?;
                let own = KeyCommitment::derive(&self.fvk, &self.extra, &self.trapdoor).to_bytes();
                if tx.kind.commitment() != Some(&own) {
                    return Err("C doesn't open to this device's keys and Bonsai key".into());
                }
                rows.insert(
                    0,
                    row("Registers", format!("key commitment C {}", short(&own))),
                );
                rows.insert(1, row("Bonsai key k", short(&self.extra.to_bytes())));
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
            let witness = JoinSplitWitness::new(
                self.fvk.clone(),
                tx.anchor.0,
                draft
                    .inputs
                    .iter()
                    .map(|note| (*note, TreePath::dummy()))
                    .collect(),
                draft.outputs.clone(),
            )?;
            let public = witness.public()?;
            if JoinSplit::new(&public, &witness.output_notes()) != *joinsplit {
                return Err("a JoinSplit isn't the one its notes make".into());
            }
            for nullifier in public.nullifiers {
                if nullifiers.contains(&nullifier) {
                    return Err("the transaction spends a note twice".into());
                }
                nullifiers.push(nullifier);
            }
            for note in witness.output_notes() {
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

/// The device holding its seed: its [`Profile`] and the keys that answer.
pub struct Device {
    profile: Profile,
    /// Only the key switch proof takes `sk`.
    sk: SpendingKey,
    bonsai: SigningKey,
}

impl Device {
    /// Derives every key from `seed`, a ZIP 32 seed of 32 to 252 bytes: the spending
    /// key of account 0, and from it the Bonsai key and `r` ([`DeviceSecrets`]).
    pub fn from_seed(seed: &[u8]) -> Result<Self, String> {
        let sk = SpendingKey::from_zip32_seed(seed, COIN_TYPE, zip32::AccountId::ZERO)
            .map_err(|error| format!("ZIP 32: {error:?}"))?;
        let mut secrets = DeviceSecrets::derive(&sk);
        let bonsai = SigningKey::from_seed(
            KeyMode::Regular,
            &mut secrets.bonsai_secret,
            secrets.bonsai_public_seed,
        );
        let public_key = bonsai.public_key().to_vec();
        Ok(Self {
            profile: Profile {
                fvk: FullViewingKey::from(&sk),
                trapdoor: secrets.trapdoor,
                extra: BONSAI_PROFILE.key_digest(&public_key),
                public_key,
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
                    "viewing key, r and Bonsai public key",
                    profile.encode(),
                    len,
                )
            }
            Task::KeySwitch { sighash } => {
                let auth_proof =
                    prover.prove(&self.sk, &profile.extra, &profile.trapdoor, &sighash)?;
                let len = auth_proof.len();
                (
                    "key switch authorization proof",
                    Response::KeySwitch { auth_proof }.encode(),
                    len,
                )
            }
            Task::Payment { sighash } => {
                let PaymentAuthorization {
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
    pub fn sign_unreviewed(&self, sighash: &[u8; 32]) -> Result<PaymentAuthorization, String> {
        Ok(PaymentAuthorization {
            public_key: self.profile.public_key.clone(),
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

    /// The digest `k` of the device's Bonsai public key.
    pub fn key_digest(&self) -> [u8; 32] {
        self.device.profile.key_digest()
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
    pub fn sign_unreviewed(&self, sighash: &[u8; 32]) -> Result<PaymentAuthorization, String> {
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
