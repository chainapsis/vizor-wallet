//! The virtual Keystone: a hardware wallet that holds the seed, derives the spending
//! key, the Bonsai key and `r` from it, checks every request itself and shows a
//! review screen before it answers.

use std::time::Instant;

use orchard::{
    circuit::{
        hardware_wallet::{DeviceSecrets, JoinSplitWitness, PaymentAuthorization, TreePath},
        KeyCommitment, KeyCommitmentExtra, KeyCommitmentTrapdoor,
    },
    keys::{FullViewingKey, SpendingKey},
};
use serde::Serialize;
use zpq_blake2_160::{KeyMode, SigningKey};

use crate::{
    config::{BONSAI_PROFILE, COIN_TYPE},
    tx::{short, JoinSplit, Kind, Transaction, H32},
    wire::{Draft, HardwareSigner, Request, Response},
    zec, Circuits,
};

/// One line of a review screen.
#[derive(Clone, Debug, Serialize)]
pub struct Row {
    /// What the line is about.
    pub label: String,
    /// Its value.
    pub value: String,
}

/// What the device shows before its user confirms.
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

/// A request waiting on the user.
#[derive(Clone, Debug)]
struct Inbox {
    task: Option<Task>,
    review: Review,
}

/// A hardware wallet behind [`HardwareSigner`].
pub struct VirtualKeystone {
    name: String,
    sk: SpendingKey,
    fvk: FullViewingKey,
    bonsai: SigningKey,
    public_key: Vec<u8>,
    extra: KeyCommitmentExtra,
    trapdoor: KeyCommitmentTrapdoor,
    inbox: Option<Inbox>,
    outbox: Option<Vec<u8>>,
}

impl VirtualKeystone {
    /// Derives every key from `seed`: the ZIP 32 spending key, and from that the
    /// Bonsai key and the trapdoor `r` ([`DeviceSecrets`]).
    pub fn from_seed(name: &str, seed: &[u8; 32]) -> Result<Self, String> {
        let sk = SpendingKey::from_zip32_seed(seed, COIN_TYPE, zip32::AccountId::ZERO)
            .map_err(|error| format!("ZIP 32: {error:?}"))?;
        let fvk = FullViewingKey::from(&sk);
        let mut secrets = DeviceSecrets::derive(&sk);
        let bonsai = SigningKey::from_seed(
            KeyMode::Regular,
            &mut secrets.bonsai_secret,
            secrets.bonsai_public_seed,
        );
        let public_key = bonsai.public_key().to_vec();
        Ok(Self {
            name: name.into(),
            extra: BONSAI_PROFILE.key_digest(&public_key),
            trapdoor: secrets.trapdoor,
            sk,
            fvk,
            bonsai,
            public_key,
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
        self.extra.to_bytes()
    }

    /// The review screen of the request waiting on the user, if any.
    pub fn review(&self) -> Option<&Review> {
        self.inbox.as_ref().map(|inbox| &inbox.review)
    }

    /// The user confirms: the device makes what the request asked for and queues its
    /// response.
    pub fn confirm(&mut self, circuits: &Circuits) -> Result<Confirmed, String> {
        let inbox = self.inbox.take().ok_or("nothing to confirm")?;
        let task = inbox.task.ok_or("the device refused this request")?;
        let start = Instant::now();
        let (made, response, artifact_bytes) = match task {
            Task::Export => (
                "viewing key, r and Bonsai public key",
                Response::Export {
                    fvk: self.fvk.to_bytes(),
                    trapdoor: self.trapdoor.to_bytes(),
                    public_key: self.public_key.clone(),
                },
                96 + 32 + self.public_key.len(),
            ),
            Task::KeySwitch { sighash } => {
                let proof = circuits
                    .auth
                    .prove(&self.sk, &self.extra, &self.trapdoor, &sighash)?;
                let auth_proof = proof.as_bytes().to_vec();
                let len = auth_proof.len();
                (
                    "key switch authorization proof",
                    Response::KeySwitch { auth_proof },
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
                        public_key: self.public_key.clone(),
                        signature,
                    },
                    len,
                )
            }
        };
        let millis = start.elapsed().as_millis() as u64;
        let response = response.encode();
        let response_bytes = response.len();
        self.outbox = Some(response);
        Ok(Confirmed {
            made,
            millis,
            response_bytes,
            artifact_bytes,
        })
    }

    /// Signs `sighash` with no review, as whoever owns the device could. Only the
    /// attack that borrows another wallet's registration uses this.
    pub fn sign_unreviewed(&self, sighash: &[u8; 32]) -> Result<PaymentAuthorization, String> {
        Ok(PaymentAuthorization {
            public_key: self.public_key.clone(),
            signature: self
                .bonsai
                .sign(sighash, BONSAI_PROFILE.context)
                .map_err(|error| format!("Bonsai signing: {error:?}"))?
                .to_vec(),
        })
    }

    /// The user rejects the request.
    pub fn reject(&mut self) {
        self.inbox = None;
        self.outbox = Some(Response::Rejected.encode());
    }

    /// Checks `request` and builds its review screen. The device trusts nothing the
    /// phone computed: it recomputes nullifiers, commitments, ciphertexts, the fee,
    /// C and SigHash.
    fn check(&self, request: &[u8]) -> Result<(Task, String, Vec<Row>), String> {
        let row = |label: &str, value: String| Row {
            label: label.into(),
            value,
        };
        match Request::decode(request)? {
            Request::Export => Ok((
                Task::Export,
                "Share keys with this phone".into(),
                vec![
                    row("Viewing key", "ak, nk and rivk_ext".into()),
                    row("Trapdoor r", "derived from the seed".into()),
                    row("Bonsai key k", short(&self.extra.to_bytes())),
                    row("Profile", BONSAI_PROFILE.name.into()),
                ],
            )),
            Request::KeySwitch {
                expiry_height,
                commitment,
                joinsplits,
            } => {
                let own = KeyCommitment::derive(&self.fvk, &self.extra, &self.trapdoor).to_bytes();
                if commitment != own {
                    return Err("C doesn't open to this device's keys and Bonsai key".into());
                }
                let kind = Kind::KeySwitch {
                    commitment,
                    auth_proof: Vec::new(),
                };
                let (sighash, mut rows) = self.transaction(expiry_height, kind, &joinsplits)?;
                rows.insert(
                    0,
                    row(
                        "Registers",
                        format!("key commitment C {}", short(&commitment)),
                    ),
                );
                rows.insert(1, row("Bonsai key k", short(&self.extra.to_bytes())));
                Ok((
                    Task::KeySwitch { sighash },
                    "Switch to this device's key".into(),
                    rows,
                ))
            }
            Request::Payment {
                expiry_height,
                joinsplits,
            } => {
                let (sighash, rows) =
                    self.transaction(expiry_height, Kind::Payment, &joinsplits)?;
                Ok((
                    Task::Payment { sighash },
                    "Confirm transaction".into(),
                    rows,
                ))
            }
        }
    }

    /// Rebuilds the transaction's effects from the full notes, and lists what leaves
    /// the wallet, the change, the fee, the expiry and the SigHash it signs.
    fn transaction(
        &self,
        expiry_height: u32,
        kind: Kind,
        drafts: &[Draft],
    ) -> Result<([u8; 32], Vec<Row>), String> {
        let anchor = drafts.first().ok_or("no JoinSplit")?.anchor;
        let mut joinsplits = Vec::new();
        let mut rows = Vec::new();
        for draft in drafts {
            if draft.anchor != anchor {
                return Err("the JoinSplits have different anchors".into());
            }
            let witness = JoinSplitWitness::new(
                self.fvk.clone(),
                draft.anchor,
                draft.inputs.map(|note| (note, TreePath::dummy())),
                draft.outputs,
            )?;
            joinsplits.push(JoinSplit::new(&witness.public()?, &witness.output_notes()));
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
        let fee: i64 = joinsplits
            .iter()
            .map(|joinsplit| joinsplit.value_balance)
            .sum();
        let fee = u64::try_from(fee).map_err(|_| "the JoinSplits add value to the pool")?;
        let tx = Transaction {
            expiry_height,
            fee,
            kind,
            joinsplits,
            anchor: H32(anchor),
            proofs: Vec::new(),
        };
        let sighash = tx.sighash();
        let row = |label: &str, value: String| Row {
            label: label.into(),
            value,
        };
        rows.push(row("Fee", zec(i128::from(fee))));
        rows.push(row("Expires after height", expiry_height.to_string()));
        rows.push(row("Transaction id", short(&tx.txid())));
        rows.push(row("SigHash", short(&sighash)));
        Ok((sighash, rows))
    }
}

impl HardwareSigner for VirtualKeystone {
    fn send(&mut self, request: Vec<u8>) -> Result<(), String> {
        let request_bytes = request.len();
        self.outbox = None;
        self.inbox = Some(match self.check(&request) {
            Ok((task, title, rows)) => Inbox {
                task: Some(task),
                review: Review {
                    title,
                    rows,
                    request_bytes,
                    error: None,
                },
            },
            Err(error) => Inbox {
                task: None,
                review: Review {
                    title: "Request refused".into(),
                    rows: Vec::new(),
                    request_bytes,
                    error: Some(error),
                },
            },
        });
        Ok(())
    }

    fn receive(&mut self) -> Option<Vec<u8>> {
        self.outbox.take()
    }
}
