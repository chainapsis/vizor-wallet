//! The virtual Keystone: a hardware wallet that holds the seed, derives the spending
//! key, the Bonsai key and `r` from it, checks every request itself and shows a
//! review screen before it answers.

use std::time::Instant;

use orchard::{
    circuit::{
        hardware_wallet::{JoinSplitWitness, PaymentAuthorization, TreePath},
        KeyCommitment, KeyCommitmentExtra, KeyCommitmentTrapdoor,
    },
    keys::{FullViewingKey, SpendingKey},
};
use serde::Serialize;
use zpq_blake2_160::{KeyMode, SigningKey};

use crate::{
    config::{
        BONSAI_PROFILE, BONSAI_PUBLIC_SEED_PERSONAL, BONSAI_SECRET_PERSONAL, COIN_TYPE,
        TRAPDOOR_PERSONAL,
    },
    tx::{self, short, Body},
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
    /// Derives every key from `seed`: the ZIP 32 spending key, and under their own
    /// demo personalizations the Bonsai key and the trapdoor `r`.
    pub fn from_seed(name: &str, seed: &[u8; 32]) -> Result<Self, String> {
        let sk = SpendingKey::from_zip32_seed(seed, COIN_TYPE, zip32::AccountId::ZERO)
            .map_err(|error| format!("ZIP 32: {error:?}"))?;
        let fvk = FullViewingKey::from(&sk);
        let mut secret = derive::<40>(BONSAI_SECRET_PERSONAL, seed);
        let bonsai = SigningKey::from_seed(
            KeyMode::Regular,
            &mut secret,
            derive::<20>(BONSAI_PUBLIC_SEED_PERSONAL, seed),
        );
        let public_key = bonsai.public_key().to_vec();
        Ok(Self {
            name: name.into(),
            extra: BONSAI_PROFILE.key_digest(&public_key),
            trapdoor: KeyCommitmentTrapdoor::from_bytes(derive::<32>(TRAPDOOR_PERSONAL, seed)),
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
    /// phone computed: it recomputes nullifiers, commitments, the fee, C and SigHash.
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
                commitment,
                joinsplits,
            } => {
                let own = KeyCommitment::derive(&self.fvk, &self.extra, &self.trapdoor).to_bytes();
                if commitment != own {
                    return Err("C doesn't open to this device's keys and Bonsai key".into());
                }
                let (bodies, mut rows) = self.joinsplits(&joinsplits)?;
                let sighash = tx::sighash(Some(&commitment), bodies.iter());
                rows.insert(
                    0,
                    row(
                        "Registers",
                        format!("key commitment C {}", short(&commitment)),
                    ),
                );
                rows.insert(1, row("Bonsai key k", short(&self.extra.to_bytes())));
                rows.push(row("SigHash", short(&sighash)));
                Ok((
                    Task::KeySwitch { sighash },
                    "Switch to this device's key".into(),
                    rows,
                ))
            }
            Request::Payment { joinsplits } => {
                let (bodies, mut rows) = self.joinsplits(&joinsplits)?;
                let sighash = tx::sighash(None, bodies.iter());
                rows.push(row("SigHash", short(&sighash)));
                Ok((
                    Task::Payment { sighash },
                    "Confirm transaction".into(),
                    rows,
                ))
            }
        }
    }

    /// Recomputes each JoinSplit's public inputs from its notes, and lists what
    /// leaves the wallet, the change and the fee.
    fn joinsplits(&self, drafts: &[Draft]) -> Result<(Vec<Body>, Vec<Row>), String> {
        let mut bodies = Vec::new();
        let mut rows = Vec::new();
        for draft in drafts {
            let witness = JoinSplitWitness::new(
                self.fvk.clone(),
                draft.anchor,
                draft.inputs.map(|note| (note, TreePath::dummy())),
                draft.outputs,
            )?;
            bodies.push(Body::from(&witness.public()?));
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
        let fee: i64 = bodies.iter().map(|body| body.value_balance).sum();
        rows.push(Row {
            label: "Fee".into(),
            value: zec(i128::from(fee)),
        });
        Ok((bodies, rows))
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

/// `N` bytes of BLAKE2b under `personal` over the seed and account 0.
fn derive<const N: usize>(personal: &[u8; 16], seed: &[u8; 32]) -> [u8; N] {
    let hash = blake2b_simd::Params::new()
        .hash_length(N)
        .personal(personal)
        .to_state()
        .update(seed)
        .update(&0u32.to_le_bytes())
        .finalize();
    hash.as_bytes().try_into().expect("N-byte hash")
}
