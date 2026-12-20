//! A demo of the hardware-wallet key switch: a virtual Keystone, a phone wallet and
//! an in-process demo chain, wired together with the real key switch and
//! JoinSplit circuits from the demo orchard branch. See `README.md` for the flow,
//! what is real and what is a stand-in, and how to bump each pin.

pub mod chain;
pub mod config;
pub mod device;
mod negative;
pub mod phone;
pub mod qr;
pub mod session;
pub mod tx;
pub mod wire;

use std::{
    fs,
    path::{Path, PathBuf},
    sync::OnceLock,
    time::Instant,
};

use orchard::{
    circuit::{
        hardware_wallet::{PaymentAuthorization, PaymentKey, SoftwareKey, ValidityKey},
        KeySwitchAuthKey,
    },
    keys::{FullViewingKey, Scope, SpendingKey},
    Address, Note, NoteVersion,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use chain::{Chain, LeafKind, Receipt, Rejection};
use config::{BONSAI_PROFILE, COIN_TYPE, FEE, PARTS, ZATOSHIS};
use device::VirtualKeystone;
use phone::{Notes, Phone, Prepared, Proven};
use qr::QrKeystone;
use tx::{hex_bytes, short, Kind, Transaction};
use wire::{HardwareSigner, Response};

/// The compiled statements, shared by the device, the wallets and the node.
pub struct Circuits {
    /// The phone's key switch validity statement.
    pub validity: ValidityKey,
    /// The phone's payment statement.
    pub payment: PaymentKey,
    /// The device's key switch authorization statement.
    pub auth: KeySwitchAuthKey,
    /// A software wallet's spending-key statement.
    pub software: SoftwareKey,
    /// How long each took to compile, in the order above.
    pub compile_millis: [u64; 4],
}

impl Circuits {
    /// Compiles every statement.
    pub fn compile() -> Result<Self, String> {
        let mut millis = Vec::new();
        let mut timed = |start: Instant| millis.push(start.elapsed().as_millis() as u64);
        let start = Instant::now();
        let validity = ValidityKey::new()?;
        timed(start);
        let start = Instant::now();
        let payment = PaymentKey::new(BONSAI_PROFILE)?;
        timed(start);
        let start = Instant::now();
        let auth = KeySwitchAuthKey::new()?;
        timed(start);
        let start = Instant::now();
        let software = SoftwareKey::new()?;
        timed(start);
        Ok(Self {
            validity,
            payment,
            auth,
            software,
            compile_millis: millis.try_into().expect("four statements"),
        })
    }
}

/// The compiled statements, built once per process.
pub fn circuits() -> Result<&'static Circuits, String> {
    static CIRCUITS: OnceLock<Result<Circuits, String>> = OnceLock::new();
    CIRCUITS
        .get_or_init(Circuits::compile)
        .as_ref()
        .map_err(Clone::clone)
}

/// An amount in ZEC, with at least two decimals.
pub fn zec(zatoshis: i128) -> String {
    let sign = if zatoshis < 0 { "-" } else { "" };
    let zatoshis = zatoshis.unsigned_abs();
    let whole = zatoshis / u128::from(ZATOSHIS);
    let mut fraction = format!("{:08}", zatoshis % u128::from(ZATOSHIS));
    while fraction.len() > 2 && fraction.ends_with('0') {
        fraction.pop();
    }
    format!("{sign}{whole}.{fraction} ZEC")
}

/// One entry of the step log.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct LogEntry {
    /// The step it belongs to, such as "Key switch".
    pub step: String,
    /// Who acted: Phone, Keystone, Node, Attacker or Alice.
    pub actor: String,
    /// What happened.
    pub text: String,
    /// ok, info, rejected (by the node), refused (by the prover or device) or error.
    pub outcome: String,
    /// Sizes, timings, positions and on-chain data.
    pub facts: Vec<(String, String)>,
}

/// What the demo is waiting for.
enum Flow {
    /// The device's keys, to pair with it.
    Pair,
    /// The device's authorization proof for a key switch.
    KeySwitch(Prepared),
    /// The device's signature for a payment, honest or one an attack then misuses.
    Payment {
        prepared: Prepared,
        step: String,
        attack: Option<negative::Attack>,
    },
}

/// The file the demo saves to. Its name changes whenever the format does.
pub const STATE_FILE: &str = "hw-demo-state-v3.json";

/// Which hardware wallet a new demo pairs with.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Signer {
    /// A [`VirtualKeystone`] in this process, confirmed in the demo's UI.
    Virtual,
    /// A real Keystone or the Keystone simulator, over QR codes.
    Qr,
}

/// The hardware wallet the phone talks to.
enum Keystone {
    Virtual(Box<VirtualKeystone>),
    Qr(QrKeystone),
}

impl Keystone {
    /// The seam both kinds of device sit behind.
    fn signer(&mut self) -> &mut dyn HardwareSigner {
        match self {
            Self::Virtual(device) => device.as_mut(),
            Self::Qr(device) => device,
        }
    }
}

/// The state that persists across restarts.
#[derive(Serialize, Deserialize)]
struct Saved {
    chain: Chain,
    phone: Phone,
    /// Alice's notes. Her spending key is fixed, see [`alice`].
    alice: Notes,
    /// The virtual device's seed. A real device keeps it in its secure element.
    signer: Signer,
    /// The virtual Keystone's seed. A real Keystone keeps its own.
    #[serde(with = "hex_bytes")]
    device_seed: [u8; 32],
    /// Carol, a second hardware wallet the registration attack borrows.
    carol: Option<Carol>,
    log: Vec<LogEntry>,
}

/// A second hardware wallet: its phone and its device's seed.
#[derive(Clone, Serialize, Deserialize)]
struct Carol {
    phone: Phone,
    #[serde(with = "hex_bytes")]
    seed: [u8; 32],
}

/// The demo: one hardware wallet with its phone, the demo chain and the log.
pub struct Demo {
    path: Option<PathBuf>,
    chain: Chain,
    phone: Phone,
    alice: Notes,
    signer: Signer,
    device_seed: [u8; 32],
    device: Keystone,
    carol: Option<Carol>,
    log: Vec<LogEntry>,
    flow: Option<Flow>,
    circuits: &'static Circuits,
}

/// Starting balance of the hardware wallet.
const STARTING_NOTE: u64 = 10 * ZATOSHIS;
/// Alice's starting balance.
const ALICE_STARTING_NOTE: u64 = 5 * ZATOSHIS;
/// What Alice sends to the pre-switch address.
pub const LATE_NOTE: u64 = 2 * ZATOSHIS;

impl Demo {
    /// Opens the demo saved in `dir`, or starts a new one there that pairs with
    /// `signer`. `None` keeps it in memory.
    pub fn open(dir: Option<&Path>, signer: Signer) -> Result<Self, String> {
        let circuits = circuits()?;
        let path = dir.map(|dir| dir.join(STATE_FILE));
        let saved = match &path {
            Some(path) if path.exists() => {
                let text = fs::read_to_string(path).map_err(|error| error.to_string())?;
                Some(serde_json::from_str::<Saved>(&text).map_err(|error| error.to_string())?)
            }
            _ => None,
        };
        let saved = saved.unwrap_or_else(|| Saved {
            chain: Chain::default(),
            phone: Phone::default(),
            alice: Notes::default(),
            signer,
            device_seed: phone::random(),
            carol: None,
            log: Vec::new(),
        });
        let mut demo = Self {
            device: match saved.signer {
                Signer::Virtual => Keystone::Virtual(Box::new(VirtualKeystone::from_seed(
                    "Keystone",
                    &saved.device_seed,
                )?)),
                Signer::Qr => Keystone::Qr(QrKeystone::default()),
            },
            path,
            chain: saved.chain,
            phone: saved.phone,
            alice: saved.alice,
            signer: saved.signer,
            device_seed: saved.device_seed,
            carol: saved.carol,
            log: saved.log,
            flow: None,
            circuits,
        };
        // A restart drops a pairing that was waiting on a real Keystone.
        if demo.phone.keys.is_none() {
            demo.begin_pairing()?;
        }
        Ok(demo)
    }

    /// Runs one action, logging any error, and saves.
    pub fn run(&mut self, action: &str) {
        if let Err(error) = self.dispatch(action) {
            self.note("Error", "Phone", &error, "error", Vec::new());
        }
        if let Err(error) = self.save() {
            self.note(
                "Error",
                "Phone",
                &format!("saving: {error}"),
                "error",
                Vec::new(),
            );
        }
    }

    /// Runs one action.
    fn dispatch(&mut self, action: &str) -> Result<(), String> {
        if self.flow.is_some()
            && !matches!(
                action,
                "device_confirm" | "device_reject" | "phone_continue" | "phone_cancel"
            )
            && !action.starts_with("qr:")
        {
            return Err("finish the request on the Keystone first".into());
        }
        match action {
            "key_switch" => self.begin_key_switch(),
            "pay_bob_3" => self.begin_payment("Payment 1", 3 * ZATOSHIS, None),
            "pay_bob_4" => {
                self.begin_payment("Payment 2 (spends the late note)", 4 * ZATOSHIS, None)
            }
            "alice_late_note" => self.alice_sends(),
            "pair" if self.phone.keys.is_none() => self.begin_pairing(),
            "device_confirm" => self.device_confirm(),
            "device_reject" => {
                let step = self.flow_step().ok_or("nothing waiting on the Keystone")?;
                let Keystone::Virtual(device) = &mut self.device else {
                    return Err("reject on the Keystone itself".into());
                };
                device.reject();
                self.note(
                    &step,
                    "Keystone",
                    "Rejected on the device",
                    "refused",
                    Vec::new(),
                );
                Ok(())
            }
            "phone_continue" => self.phone_continue(),
            "phone_cancel" => {
                let step = self.flow_step().ok_or("nothing waiting on the Keystone")?;
                self.flow = None;
                if let Keystone::Virtual(device) = &mut self.device {
                    device.reject();
                }
                self.device.signer().receive();
                self.note(
                    &step,
                    "Phone",
                    "Cancelled the request",
                    "refused",
                    Vec::new(),
                );
                Ok(())
            }
            other => {
                if let Some(frames) = other.strip_prefix("qr:") {
                    return self.scan(frames);
                }
                match other.strip_prefix("negative:").map(str::parse::<u8>) {
                    Some(Ok(id)) => negative::run(self, id),
                    _ => Err(format!("unknown action {other}")),
                }
            }
        }
    }

    /// Shows the device the pairing request. A virtual Keystone answers it at once.
    fn begin_pairing(&mut self) -> Result<(), String> {
        let request = wire::Request::Export.encode();
        match &mut self.device {
            Keystone::Virtual(device) => {
                let response = pair(device, self.circuits, request)?;
                self.paired(&response)
            }
            Keystone::Qr(device) => {
                device.send(request)?;
                self.note(
                    "Setup",
                    "Phone",
                    "Showed the Keystone the pairing request",
                    "info",
                    Vec::new(),
                );
                self.flow = Some(Flow::Pair);
                Ok(())
            }
        }
    }

    /// Takes frames of the Keystone's reply, one per line, and finishes the flow
    /// once the reply is whole.
    fn scan(&mut self, frames: &str) -> Result<(), String> {
        let Keystone::Qr(device) = &mut self.device else {
            return Err("the virtual Keystone answers in the app".into());
        };
        for frame in frames.lines().filter(|frame| !frame.is_empty()) {
            if device.scan(frame)? == 100 {
                return self.phone_continue();
            }
        }
        Ok(())
    }

    /// Stores the device's keys from its pairing `response` and mints the starting
    /// notes: the hardware wallet's to its pre-switch address, and Alice's.
    fn paired(&mut self, response: &[u8]) -> Result<(), String> {
        let request_bytes = wire::Request::Export.encode().len();
        let response_bytes = response.len();
        self.phone.accept_export(response)?;
        let notes = [
            new_note(self.phone.old_address()?, STARTING_NOTE)?,
            new_note(
                alice_fvk().address_at(0u32, Scope::External),
                ALICE_STARTING_NOTE,
            )?,
        ];
        let positions = self.chain.mint("Starting notes", &notes);
        self.phone.scan(&self.chain);
        self.alice.scan(&alice_fvk(), &self.chain);
        let k = self.phone.extra()?.to_bytes();
        self.note(
            "Setup",
            "Phone",
            "Paired the Keystone over QR and found its starting note at the pre-switch address by trial decryption",
            "info",
            vec![
                fact("Request", format!("{request_bytes} B")),
                fact(
                    "Response",
                    format!("{response_bytes} B: viewing key, r, Bonsai public key"),
                ),
                fact("Bonsai key k", short(&k)),
                fact(
                    "Starting note",
                    format!("{} at position {}", zec(STARTING_NOTE.into()), positions[0]),
                ),
                fact(
                    "Alice's starting note",
                    format!(
                        "{} at position {}",
                        zec(ALICE_STARTING_NOTE.into()),
                        positions[1]
                    ),
                ),
            ],
        );
        self.save()
    }

    /// Builds the key switch transaction and sends it to the device.
    fn begin_key_switch(&mut self) -> Result<(), String> {
        let prepared = self.phone.key_switch(&self.chain)?;
        let request = prepared.request();
        let facts = vec![
            fact(
                "C",
                short(prepared.tx.kind.commitment().expect("key switch")),
            ),
            fact("k", short(&self.phone.extra()?.to_bytes())),
            fact("Spends", positions(&prepared)),
            fact("SigHash", short(&prepared.sighash)),
            fact("Request", format!("{} B", request.len())),
        ];
        self.device.signer().send(request)?;
        self.note(
            "Key switch",
            "Phone",
            "Built the key switch transaction and showed it to the Keystone",
            "info",
            facts,
        );
        self.flow = Some(Flow::KeySwitch(prepared));
        Ok(())
    }

    /// Builds a payment to Bob and sends it to the device.
    fn begin_payment(
        &mut self,
        step: &str,
        amount: u64,
        attack: Option<negative::Attack>,
    ) -> Result<(), String> {
        let prepared = self.phone.payment(&self.chain, bob(), amount)?;
        let request = prepared.request();
        let facts = vec![
            fact(
                "To",
                format!("Bob {}", short(&bob().to_raw_address_bytes())),
            ),
            fact("Amount", zec(amount.into())),
            fact("Spends", positions(&prepared)),
            fact("SigHash", short(&prepared.sighash)),
            fact("Request", format!("{} B", request.len())),
        ];
        self.device.signer().send(request)?;
        self.note(
            step,
            "Phone",
            "Built the payment and showed it to the Keystone",
            "info",
            facts,
        );
        self.flow = Some(Flow::Payment {
            prepared,
            step: step.into(),
            attack,
        });
        Ok(())
    }

    /// The step of the flow waiting on the device or phone.
    fn flow_step(&self) -> Option<String> {
        match &self.flow {
            Some(Flow::Pair) => Some("Setup".into()),
            Some(Flow::KeySwitch(_)) => Some("Key switch".into()),
            Some(Flow::Payment { step, .. }) => Some(step.clone()),
            None => None,
        }
    }

    /// The user confirms on the device.
    fn device_confirm(&mut self) -> Result<(), String> {
        let step = self.flow_step().ok_or("nothing waiting on the Keystone")?;
        let Keystone::Virtual(device) = &mut self.device else {
            return Err("confirm on the Keystone itself".into());
        };
        let confirmed = device.confirm(self.circuits)?;
        self.note(
            &step,
            "Keystone",
            &format!("Confirmed on the device and made the {}", confirmed.made),
            "ok",
            vec![
                fact("Time", millis(confirmed.millis)),
                fact("Made", format!("{} B", confirmed.artifact_bytes)),
                fact("Response", format!("{} B", confirmed.response_bytes)),
            ],
        );
        Ok(())
    }

    /// The phone scans the device's response and finishes the flow.
    fn phone_continue(&mut self) -> Result<(), String> {
        let bytes = self
            .device
            .signer()
            .receive()
            .ok_or("the Keystone hasn't answered")?;
        let flow = self.flow.take().ok_or("nothing waiting on the phone")?;
        let response = Response::decode(&bytes)?;
        if matches!(response, Response::Rejected) {
            let step = match &flow {
                Flow::Pair => "Setup",
                Flow::KeySwitch(_) => "Key switch",
                Flow::Payment { step, .. } => step,
            };
            self.note(
                step,
                "Phone",
                "The Keystone rejected the request; nothing was sent",
                "refused",
                Vec::new(),
            );
            return Ok(());
        }
        match flow {
            Flow::Pair => self.paired(&bytes),
            Flow::KeySwitch(prepared) => {
                let Response::KeySwitch { auth_proof } = response else {
                    return Err("unexpected response".into());
                };
                let proven = self
                    .phone
                    .prove_key_switch(&prepared, auth_proof, self.circuits)?;
                self.log_proven("Key switch", "Phone", "validity", &proven);
                if let Ok(receipt) = self.submit("Key switch", proven.tx) {
                    let position = receipt
                        .positions
                        .iter()
                        .find(|(_, kind)| *kind == LeafKind::Registration)
                        .map(|(position, _)| *position);
                    self.phone.registration = position;
                    self.phone.switch_height = Some(receipt.height);
                }
                Ok(())
            }
            Flow::Payment {
                prepared,
                step,
                attack,
            } => {
                let Response::Payment {
                    public_key,
                    signature,
                } = response
                else {
                    return Err("unexpected response".into());
                };
                let authorization = PaymentAuthorization {
                    public_key,
                    signature,
                };
                if let Some(attack) = attack {
                    return negative::finish(self, attack, &step, prepared, authorization);
                }
                let registration = prepared
                    .registration
                    .clone()
                    .ok_or("no registration path")?;
                let proven = self.phone.prove_payment(
                    &prepared,
                    &authorization,
                    &registration,
                    self.circuits,
                )?;
                self.log_proven(&step, "Phone", "payment", &proven);
                let _ = self.submit(&step, proven.tx);
                Ok(())
            }
        }
    }

    /// Alice, a software wallet, pays the hardware wallet at the address it gave out
    /// before the switch.
    fn alice_sends(&mut self) -> Result<(), String> {
        const STEP: &str = "Late note";
        if self.phone.registration.is_none() {
            return Err("switch keys first: the late note arrives after the switch".into());
        }
        let address = self.phone.old_address()?;
        let (sk, fvk) = (alice(), alice_fvk());
        self.alice.scan(&fvk, &self.chain);
        let inputs = self.alice.select(LATE_NOTE + FEE)?;
        let change = phone::total(&inputs) - LATE_NOTE - FEE;
        let witness = phone::build(
            &fvk,
            &self.chain,
            &inputs,
            [
                (address, LATE_NOTE),
                (fvk.address_at(0u32, Scope::Internal), change),
            ],
        )?;
        let prepared = Prepared::new(&self.chain, vec![witness], inputs, Kind::Software, None)?;
        self.note(
            STEP,
            "Alice",
            "Built a payment of 2 ZEC to the address the wallet gave out before its key switch",
            "info",
            vec![
                fact("To", short(&address.to_raw_address_bytes())),
                fact("Spends", positions(&prepared)),
                fact("SigHash", short(&prepared.sighash)),
            ],
        );
        let circuits = self.circuits;
        let proven = prepared.prove(None, |witness| {
            circuits.software.prove(&sk, witness, &prepared.sighash)
        })?;
        self.log_proven(STEP, "Alice", "spending-key", &proven);
        self.submit(STEP, proven.tx)
            .map_err(|rejection| rejection.reason)?;
        self.alice.scan(&fvk, &self.chain);
        Ok(())
    }

    /// Submits `tx` and logs the node's verdict.
    fn submit(&mut self, step: &str, tx: Transaction) -> Result<Receipt, Rejection> {
        let on_chain = on_chain(&tx);
        let result = self.chain.submit(step, tx, self.circuits);
        self.phone.scan(&self.chain);
        match &result {
            Ok(receipt) => {
                let mut facts = checks(&receipt.checks);
                facts.push(fact("Height", receipt.height.to_string()));
                facts.push(fact(
                    "Positions",
                    receipt
                        .positions
                        .iter()
                        .map(|(position, kind)| match kind {
                            LeafKind::Note => format!("{position} note"),
                            LeafKind::Registration => format!("{position} H_reg(C)"),
                        })
                        .collect::<Vec<_>>()
                        .join(", "),
                ));
                facts.extend(on_chain);
                self.note(step, "Node", "Accepted: every proof verified", "ok", facts);
            }
            Err(rejection) => {
                let mut facts = checks(&rejection.checks);
                facts.extend(on_chain);
                self.note(
                    step,
                    "Node",
                    &format!("Rejected: {}", rejection.reason),
                    "rejected",
                    facts,
                );
            }
        }
        result
    }

    /// Logs the proofs that `actor` made.
    fn log_proven(&mut self, step: &str, actor: &str, statement: &str, proven: &Proven) {
        let mut facts = Vec::new();
        for (i, (proof, millis)) in proven.tx.proofs.iter().zip(&proven.millis).enumerate() {
            facts.push(fact(
                &format!("JoinSplit {i}"),
                format!("{} B in {}", proof.len(), self::millis(*millis)),
            ));
        }
        self.note(
            step,
            actor,
            &format!("Made the {statement} proof"),
            "ok",
            facts,
        );
    }

    /// Appends a log entry.
    fn note(
        &mut self,
        step: &str,
        actor: &str,
        text: &str,
        outcome: &str,
        facts: Vec<(String, String)>,
    ) {
        self.log.push(LogEntry {
            step: step.into(),
            actor: actor.into(),
            text: text.into(),
            outcome: outcome.into(),
            facts,
        });
    }

    /// Writes the state, when it has a file.
    fn save(&self) -> Result<(), String> {
        let Some(path) = &self.path else {
            return Ok(());
        };
        let saved = Saved {
            chain: self.chain.clone(),
            phone: self.phone.clone(),
            alice: self.alice.clone(),
            signer: self.signer,
            device_seed: self.device_seed,
            carol: self.carol.clone(),
            log: self.log.clone(),
        };
        let text = serde_json::to_string(&saved).map_err(|error| error.to_string())?;
        fs::write(path, text).map_err(|error| error.to_string())
    }

    /// The whole demo, for the UI.
    pub fn snapshot(&self) -> Value {
        let fvk = self.phone.fvk().ok();
        let old = self.phone.old_address().ok();
        // A late note reached the pre-switch address after the switch, like Alice's.
        let late = |owned: &phone::OwnedNote| {
            Some(owned.note().recipient()) == old
                && self
                    .phone
                    .switch_height
                    .is_some_and(|switch| owned.height > switch)
        };
        let notes: Vec<Value> = self
            .phone
            .notes
            .found
            .iter()
            .map(|owned| {
                let note = owned.note();
                let address = match (&fvk, Some(note.recipient()) == old) {
                    (_, true) => "pre-switch address",
                    (Some(fvk), false)
                        if fvk.scope_for_address(&note.recipient()) == Some(Scope::Internal) =>
                    {
                        "change"
                    }
                    _ => "other address",
                };
                json!({
                    "position": owned.position,
                    "height": owned.height,
                    "value": zec(note.value().inner().into()),
                    "address": address,
                    "spent": owned.spent,
                    "late": late(owned),
                })
            })
            .collect();
        let leaves: Vec<Value> = self
            .chain
            .leaves
            .iter()
            .enumerate()
            .map(|(position, leaf)| {
                json!({
                    "position": position,
                    "kind": match leaf.kind { LeafKind::Note => "note", LeafKind::Registration => "registration" },
                    "digest": leaf.digest.short(),
                    "height": leaf.height,
                    "owner": self.owner(position as u32, leaf.kind),
                })
            })
            .collect();
        let blocks: Vec<Value> = self
            .chain
            .blocks
            .iter()
            .map(|block| {
                json!({
                    "height": block.height,
                    "label": block.label,
                    "positions": block.positions,
                    "on_chain": block.tx.as_ref().map(|tx| on_chain(tx).into_iter().map(|(label, value)| json!([label, value])).collect::<Vec<_>>()),
                })
            })
            .collect();
        let circuits = self.circuits;
        json!({
            "wallet": {
                "paired": self.phone.keys.is_some(),
                "switched": self.phone.registration.is_some(),
                "registration": self.phone.registration,
                "switch_height": self.phone.switch_height,
                "balance": zec(self.phone.notes.balance().into()),
                "old_address": old.map(|address| short(&address.to_raw_address_bytes())),
                "k": self.phone.extra().ok().map(|extra| short(&extra.to_bytes())),
                "c": self.phone.commitment().ok().map(|commitment| short(&commitment.to_bytes())),
                "notes": notes,
                "has_late_note": self.phone.notes.found.iter().any(late),
                "late_note_spent": self.phone.notes.found.iter().any(|owned| owned.spent && late(owned)),
                "alice_balance": zec(self.alice.balance().into()),
                "bob": short(&bob().to_raw_address_bytes()),
            },
            "keystone": match &self.device {
                Keystone::Virtual(device) => json!({
                    "kind": "virtual",
                    "name": device.name(),
                    "k": short(&device.key_digest()),
                    "review": device.review(),
                }),
                Keystone::Qr(device) => json!({
                    "kind": "qr",
                    "name": "Keystone",
                    "k": self.phone.extra().ok().map(|extra| short(&extra.to_bytes())),
                    "frames": device.parts(),
                    "progress": device.progress(),
                }),
            },
            "awaiting": match (&self.flow, &self.device) {
                (None, _) => Value::Null,
                (Some(_), Keystone::Virtual(device)) if device.review().is_none() => json!("phone"),
                (Some(_), _) => json!("device"),
            },
            "chain": {
                "height": self.chain.height(),
                "root": short(&self.chain.root()),
                "nullifiers": self.chain.nullifiers.len(),
                "leaves": leaves,
                "blocks": blocks,
            },
            "circuits": [
                {"name": "Validity (phone)", "digest": short(&circuits.validity.key_digest()), "compile_ms": circuits.compile_millis[0]},
                {"name": "Payment (phone)", "digest": short(&circuits.payment.key_digest()), "compile_ms": circuits.compile_millis[1]},
                {"name": "Key switch authorization (device)", "digest": "pinned digest checked", "compile_ms": circuits.compile_millis[2]},
                {"name": "Spending-key JoinSplit (Alice)", "digest": short(&circuits.software.key_digest()), "compile_ms": circuits.compile_millis[3]},
            ],
            "profile": {
                "name": BONSAI_PROFILE.name,
                "public_key_bytes": BONSAI_PROFILE.public_key_bytes,
                "signature_bytes": BONSAI_PROFILE.signature_bytes,
            },
            "pins": env!("HW_DEMO_PINS").split(';').filter(|line| !line.is_empty()).collect::<Vec<_>>(),
            "parts": PARTS,
            "negatives": negative::CASES.iter().map(|case| json!({
                "id": case.id,
                "title": case.title,
                "detail": case.detail,
                "available": self.phone.registration.is_some(),
            })).collect::<Vec<_>>(),
            "log": self.log,
        })
    }

    /// Who a leaf belongs to, for the tree view.
    fn owner(&self, position: u32, kind: LeafKind) -> &'static str {
        let ours = |phone: &Phone| match kind {
            LeafKind::Registration => phone.registration == Some(position),
            LeafKind::Note => phone
                .notes
                .found
                .iter()
                .any(|owned| owned.position == position),
        };
        if ours(&self.phone) {
            "this wallet"
        } else if kind == LeafKind::Note
            && self
                .alice
                .found
                .iter()
                .any(|owned| owned.position == position)
        {
            "Alice"
        } else if self.carol.as_ref().is_some_and(|carol| ours(&carol.phone)) {
            "Carol"
        } else {
            ""
        }
    }
}

/// Sends `request` to `device`, confirms it on the device and returns the
/// response, as a setup step or an attacker who owns the device would.
fn pair(
    device: &mut VirtualKeystone,
    circuits: &Circuits,
    request: Vec<u8>,
) -> Result<Vec<u8>, String> {
    device.send(request)?;
    device.confirm(circuits)?;
    device
        .receive()
        .ok_or_else(|| "the device didn't answer".into())
}

/// A note of `value` to `address`, with fresh randomness.
fn new_note(address: Address, value: u64) -> Result<Note, String> {
    for _ in 0..8 {
        let rho = phone::random();
        let mut rho_bytes = rho;
        rho_bytes[31] &= 0x3f;
        let Some(rho) = Option::from(orchard::note::Rho::from_bytes(&rho_bytes)) else {
            continue;
        };
        let Some(rseed) =
            Option::from(orchard::note::RandomSeed::from_bytes(phone::random(), &rho))
        else {
            continue;
        };
        if let Some(note) = Option::from(Note::from_parts(
            address,
            orchard::value::NoteValue::from_raw(value),
            rho,
            rseed,
            NoteVersion::V3,
        )) {
            return Ok(note);
        }
    }
    Err("no note for this randomness".into())
}

/// A demo address from a fixed seed: Bob's, or an attacker's.
fn demo_address(seed: u8) -> Address {
    let sk = SpendingKey::from_zip32_seed(&[seed; 32], COIN_TYPE, zip32::AccountId::ZERO)
        .expect("valid demo seed");
    FullViewingKey::from(&sk).address_at(0u32, Scope::External)
}

/// Alice's spending key: a software wallet's, from a fixed seed.
fn alice() -> SpendingKey {
    SpendingKey::from_zip32_seed(&[0xa1; 32], COIN_TYPE, zip32::AccountId::ZERO)
        .expect("valid demo seed")
}

/// Alice's full viewing key.
fn alice_fvk() -> FullViewingKey {
    FullViewingKey::from(&alice())
}

/// Bob, who the payments go to.
fn bob() -> Address {
    demo_address(0xb0)
}

/// Mallory, who the tampered transaction pays instead.
fn mallory() -> Address {
    demo_address(0x3a)
}

/// The tree positions `prepared` spends.
fn positions(prepared: &Prepared) -> String {
    let positions: Vec<_> = prepared
        .inputs
        .iter()
        .map(|owned| {
            format!(
                "{} ({})",
                owned.position,
                zec(owned.note().value().inner().into())
            )
        })
        .collect();
    positions.join(", ")
}

/// What `tx` puts on chain.
fn on_chain(tx: &Transaction) -> Vec<(String, String)> {
    let mut facts = vec![fact("On chain: txid", short(&tx.txid()))];
    match &tx.kind {
        Kind::KeySwitch {
            commitment,
            auth_proof,
        } => {
            facts.push(fact("On chain: C", short(commitment)));
            facts.push(fact(
                "On chain: authorization proof",
                format!("{} B", auth_proof.len()),
            ));
        }
        Kind::Payment => facts.push(fact(
            "On chain: signature",
            "none: no Bonsai key, signature, k or C".into(),
        )),
        Kind::Software => {}
    }
    for (i, (joinsplit, proof)) in tx.joinsplits.iter().zip(&tx.proofs).enumerate() {
        facts.push(fact(
            &format!("On chain: JoinSplit {i}"),
            format!(
                "nullifiers {} {}, outputs {} {} with 2 × {} B ciphertexts, balance {}, proof {} B",
                joinsplit.nullifiers[0].short(),
                joinsplit.nullifiers[1].short(),
                joinsplit.outputs[0].cmx.short(),
                joinsplit.outputs[1].cmx.short(),
                joinsplit.outputs[0].enc.len(),
                zec(joinsplit.value_balance.into()),
                proof.len()
            ),
        ));
    }
    facts.push(fact("On chain: anchor", tx.anchor.short()));
    facts.push(fact(
        "On chain: fee and expiry",
        format!("{}, height {}", zec(tx.fee.into()), tx.expiry_height),
    ));
    facts.push(fact("On chain: size", format!("{} B", tx.encode().len())));
    facts
}

/// The node's checks as facts.
fn checks(checks: &[chain::Check]) -> Vec<(String, String)> {
    checks
        .iter()
        .map(|check| {
            let verdict = if check.ok { "pass" } else { "FAIL" };
            let time = if check.millis > 0 {
                format!(" in {}", millis(check.millis))
            } else {
                String::new()
            };
            fact(
                &format!("Check: {}", check.name),
                format!("{verdict}{time}"),
            )
        })
        .collect()
}

/// A labeled fact.
fn fact(label: &str, value: String) -> (String, String) {
    (label.into(), value)
}

/// A duration, for display.
fn millis(millis: u64) -> String {
    if millis >= 1000 {
        format!("{:.2} s", millis as f64 / 1000.0)
    } else {
        format!("{millis} ms")
    }
}
