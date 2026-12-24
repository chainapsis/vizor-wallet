//! The demo that the app drives: the phone, the demo chain and either Keystone,
//! with the step log and the saved state.

use std::{
    fs,
    path::{Path, PathBuf},
    time::Instant,
};

use orchard::{
    keys::{FullViewingKey, Scope, SpendingKey},
    Address, Note, NoteVersion,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

// The attacks reach into the demo's private state, so they live under it.
#[path = "negative.rs"]
mod negative;

use crate::{
    chain::{self, Chain, Receipt, Rejection},
    circuits::{circuits, Circuits},
    config::{BONSAI_PROFILE, COIN_TYPE, FEE, JOINSPLIT_SIZES, PARTS, ZATOSHIS},
    device::{Signature, VirtualKeystone},
    phone::{self, Notes, Phone, Prepared, Proven},
    qr::QrKeystone,
    tx::{self, hex_bytes, short, zec, Kind, Transaction, H32},
    wire::{self, HardwareSigner, Response},
};

/// The demo's name for the wallet it runs in, in the UI and the step log: the
/// phone on iOS and Android, the desktop app elsewhere.
pub const WALLET: &str = if cfg!(any(target_os = "ios", target_os = "android")) {
    "Phone"
} else {
    "Desktop wallet"
};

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
    /// The device's signature for a payment, which the wallet then changes if `tamper`.
    Payment {
        prepared: Prepared,
        step: String,
        tamper: bool,
    },
}

impl Flow {
    /// The step it's logged under.
    fn step(&self) -> &str {
        match self {
            Self::Pair => "Setup",
            Self::KeySwitch(_) => "Key switch",
            Self::Payment { step, .. } => step,
        }
    }
}

/// When the button of the transaction under way was pressed, and what its log's timing
/// summary says so far.
struct Clock {
    started: Instant,
    facts: Vec<(String, String)>,
}

impl Clock {
    /// Starts now.
    fn start() -> Self {
        Self {
            started: Instant::now(),
            facts: Vec::new(),
        }
    }
}

/// The file the demo saves to. Its name changes whenever the format or the starting
/// notes do.
pub const STATE_FILE: &str = "hw-demo-state-v10.json";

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
    /// Which device the phone pairs with.
    signer: Signer,
    /// The virtual Keystone's seed. A real Keystone keeps its own. Any length, so a
    /// real Keystone's BIP 39 seed (64 bytes) gives the virtual one the same keys.
    #[serde(with = "hex_bytes")]
    device_seed: Vec<u8>,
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
    device_seed: Vec<u8>,
    device: Keystone,
    carol: Option<Carol>,
    log: Vec<LogEntry>,
    flow: Option<Flow>,
    clock: Clock,
    circuits: &'static Circuits,
}

/// How many notes the hardware wallet starts with at its pre-switch address. The key
/// switch spends one and makes one, so as many are left for one payment to spend.
pub const STARTING_NOTES: usize = 20;
/// The newest starting note, which the key switch and the payments from the newest notes
/// spend. The others are [`SMALL_NOTE`]s.
const STARTING_NOTE: u64 = 10 * ZATOSHIS;
/// Alice's starting balance.
const ALICE_STARTING_NOTE: u64 = 5 * ZATOSHIS;
/// What Alice sends to the pre-switch address.
pub const LATE_NOTE: u64 = 2 * ZATOSHIS;
/// The value of the other starting notes, and of each note Alice sends for a JoinSplit
/// size test.
const SMALL_NOTE: u64 = ZATOSHIS;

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
            device_seed: phone::random().to_vec(),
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
            clock: Clock::start(),
            circuits,
        };
        // A restart drops a pairing that was waiting on a real Keystone.
        if demo.phone.keys.is_none() {
            demo.begin_pairing()?;
        }
        Ok(demo)
    }

    /// Runs one action, logging any error, and saves, except after a frame of an
    /// unfinished reply, which changes nothing that a restart would keep.
    pub fn run(&mut self, action: &str) {
        if self.flow.is_none() {
            self.clock = Clock::start();
        }
        if let Err(error) = self.dispatch(action) {
            self.note("Error", WALLET, &error, "error", Vec::new());
        }
        if action.starts_with("qr:") && self.flow.is_some() {
            return;
        }
        if let Err(error) = self.save() {
            self.note(
                "Error",
                WALLET,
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
            "pay_bob_3" => self.begin_payment("Payment 1", 3 * ZATOSHIS, false),
            "pay_bob_4" => {
                self.begin_payment("Payment 2 (spends the late note)", 4 * ZATOSHIS, false)
            }
            "alice_late_note" => self.alice_sends(),
            other if other.starts_with("small_notes:") || other.starts_with("pay_small:") => {
                let (action, count) = other.split_once(':').expect("checked prefix");
                let count = count.parse().map_err(|_| "not a number of notes")?;
                match action {
                    "small_notes" if JOINSPLIT_SIZES.contains(&count) => {
                        self.alice_sends_small_notes(count)
                    }
                    "pay_small" if JOINSPLIT_SIZES.contains(&count) => self
                        .begin_payment_from_small_notes(&format!("{count}x{count} payment"), count),
                    "pay_small" if count == STARTING_NOTES => {
                        self.begin_payment_from_small_notes(&format!("{count} note payment"), count)
                    }
                    _ => Err(format!("no button for {count} notes")),
                }
            }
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
                    WALLET,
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
                    WALLET,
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
            // The camera's last frames can arrive after the reply is complete.
            if device.parts().is_empty() {
                return Ok(());
            }
            device.scan(frame)?;
            if device.parts().is_empty() {
                let timing = device.timing();
                let step = self.flow.as_ref().map_or("Setup", Flow::step).to_owned();
                let facts = vec![
                    fact(
                        "Request shown to the reply's first frame",
                        millis(timing.wait.as_millis() as u64),
                    ),
                    fact(
                        "Scan back",
                        format!(
                            "{}, read {} of the {} frames shown, needs at least {}",
                            millis(timing.scan.as_millis() as u64),
                            timing.read,
                            timing.shown,
                            timing.needed
                        ),
                    ),
                ];
                self.clock.facts.extend(facts.clone());
                self.note(&step, WALLET, "Scanned the Keystone's reply", "info", facts);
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
        let address = self.phone.old_address()?;
        let mut notes = [SMALL_NOTE; STARTING_NOTES - 1]
            .into_iter()
            .chain([STARTING_NOTE])
            .map(|value| new_note(address, value))
            .collect::<Result<Vec<_>, _>>()?;
        notes.push(new_note(
            alice_fvk().address_at(0u32, Scope::External),
            ALICE_STARTING_NOTE,
        )?);
        let positions = self.chain.mint("Starting notes", &notes);
        self.phone.scan(&self.chain);
        self.alice.scan(&alice_fvk(), &self.chain);
        let public_key = self.phone.keys()?.public_key;
        self.note(
            "Setup",
            WALLET,
            "Paired the Keystone over QR and found its starting notes at the pre-switch address by trial decryption",
            "info",
            vec![
                fact("Request", format!("{request_bytes} B")),
                fact(
                    "Response",
                    format!("{response_bytes} B: viewing key, s, Bonsai public key"),
                ),
                fact("Bonsai public key", short(&public_key)),
                fact(
                    "Starting notes",
                    format!(
                        "{STARTING_NOTES} worth {} at positions {} to {}",
                        zec(self.phone.notes.balance().into()),
                        positions[0],
                        positions[STARTING_NOTES - 1]
                    ),
                ),
                fact(
                    "Alice's starting note",
                    format!(
                        "{} at position {}",
                        zec(ALICE_STARTING_NOTE.into()),
                        positions[STARTING_NOTES]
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
            fact("Bonsai public key", short(&self.phone.keys()?.public_key)),
            fact("Spends", positions(&prepared)),
            fact("SigHash", short(&prepared.sighash)),
            self.show(request)?,
        ];
        self.note(
            "Key switch",
            WALLET,
            "Built the key switch transaction and showed it to the Keystone",
            "info",
            facts,
        );
        self.flow = Some(Flow::KeySwitch(prepared));
        Ok(())
    }

    /// Builds a payment to Bob and sends it to the device.
    fn begin_payment(&mut self, step: &str, amount: u64, tamper: bool) -> Result<(), String> {
        let prepared = self.phone.payment(&self.chain, bob(), amount)?;
        self.show_payment(step, amount, prepared, tamper)
    }

    /// Builds one payment to Bob that spends the `count` smallest notes, all they hold but
    /// the fee, and sends it to the device.
    fn begin_payment_from_small_notes(&mut self, step: &str, count: usize) -> Result<(), String> {
        let inputs = self.phone.notes.smallest(count)?;
        let amount = phone::total(&inputs).saturating_sub(FEE);
        let prepared = self.phone.payment_of_all(&self.chain, inputs, bob())?;
        self.show_payment(step, amount, prepared, false)
    }

    /// Shows the device `request`. Returns the request's size, which the timing summary
    /// repeats.
    fn show(&mut self, request: Vec<u8>) -> Result<(String, String), String> {
        let mut size = format!("{} B", request.len());
        self.device.signer().send(request)?;
        if let Keystone::Qr(device) = &self.device {
            size += &format!(" in {} QR frames", device.parts().len());
        }
        let size = fact("Request", size);
        let shown = millis(self.clock.started.elapsed().as_millis() as u64);
        self.clock.facts = vec![size.clone(), fact("Button to request shown", shown)];
        Ok(size)
    }

    /// Sends a built payment of `amount` to Bob to the device.
    fn show_payment(
        &mut self,
        step: &str,
        amount: u64,
        prepared: Prepared,
        tamper: bool,
    ) -> Result<(), String> {
        let request = prepared.request();
        let sizes = prepared.tx.joinsplits.iter().map(tx::JoinSplit::size);
        let sizes: Vec<_> = sizes.map(|size| format!("{size}x{size}")).collect();
        let facts = vec![
            fact(
                "To",
                format!("Bob {}", short(&bob().to_raw_address_bytes())),
            ),
            fact("Amount", zec(amount.into())),
            fact("JoinSplits", sizes.join(", ")),
            fact("Spends", positions(&prepared)),
            fact("SigHash", short(&prepared.sighash)),
            self.show(request)?,
        ];
        self.note(
            step,
            WALLET,
            "Built the payment and showed it to the Keystone",
            "info",
            facts,
        );
        self.flow = Some(Flow::Payment {
            prepared,
            step: step.into(),
            tamper,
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
        self.clock
            .facts
            .push(fact("Virtual Keystone's answer", millis(confirmed.millis)));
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
        let flow = self.flow.take().ok_or("nothing waiting on the wallet")?;
        let response = Response::decode(&bytes)?;
        if matches!(response, Response::Rejected) {
            self.note(
                flow.step(),
                WALLET,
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
                self.log_proven("Key switch", WALLET, "validity", &proven);
                if let Some(receipt) = self.submit_timed("Key switch", proven) {
                    self.phone.registration = receipt.key_switch;
                    self.phone.switch_height = Some(receipt.height);
                }
                Ok(())
            }
            Flow::Payment {
                prepared,
                step,
                tamper,
            } => {
                let Response::Payment {
                    public_key,
                    signature,
                } = response
                else {
                    return Err("unexpected response".into());
                };
                let signature = Signature {
                    public_key,
                    signature,
                };
                if tamper {
                    return negative::tampered(self, &step, prepared, signature);
                }
                let path = prepared.registration.as_ref().ok_or("no key switch path")?;
                let proven = self.phone.prove_payment(
                    &prepared,
                    &signature,
                    path,
                    &prepared.key_switch_root,
                    self.circuits,
                )?;
                self.log_proven(&step, WALLET, "payment", &proven);
                self.submit_timed(&step, proven);
                Ok(())
            }
        }
    }

    /// Submits what the device approved. If the node accepts it, logs how long each part
    /// took since the button was pressed.
    fn submit_timed(&mut self, step: &str, proven: Proven) -> Option<Receipt> {
        let size = proven.tx.encode().len();
        let receipt = self.submit(step, proven.tx).ok()?;
        let total = self.clock.started.elapsed().as_millis() as u64;
        let mut facts = std::mem::take(&mut self.clock.facts);
        let proofs: Vec<_> = proven.millis.iter().copied().map(millis).collect();
        facts.push(fact("Each proof", proofs.join(", ")));
        facts.push(fact("All proofs", millis(proven.millis.iter().sum())));
        if proven.compile_millis > 0 {
            facts.push(fact(
                "Compiling the statement, first use only",
                millis(proven.compile_millis),
            ));
        }
        let verified = receipt.checks.iter().map(|check| check.millis).sum();
        facts.push(fact("Node verification", millis(verified)));
        facts.push(fact("Transaction size", format!("{size} B")));
        let mut accepted = millis(total);
        if proven.compile_millis > 0 {
            accepted += &format!(
                ", {} without compiling",
                millis(total - proven.compile_millis)
            );
        }
        facts.push(fact("Button to accepted", accepted));
        self.note(step, WALLET, "Timing summary", "ok", facts);
        Some(receipt)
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
        let inputs = self.alice.select(LATE_NOTE + FEE, phone::LARGEST)?;
        let change = phone::total(&inputs) - LATE_NOTE - FEE;
        let built = phone::build(
            &fvk,
            &self.chain,
            &inputs,
            &[
                (address, LATE_NOTE),
                (fvk.address_at(0u32, Scope::Internal), change),
            ],
        )?;
        let prepared = Prepared::new(&self.chain, vec![built], inputs, Kind::Payment, None);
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
        let proven = prepared.prove_with_spending_key(&sk, self.circuits)?;
        self.log_proven(STEP, "Alice", "payment", &proven);
        self.submit(STEP, proven.tx)
            .map_err(|rejection| rejection.reason)?;
        self.alice.scan(&fvk, &self.chain);
        Ok(())
    }

    /// Alice sends the wallet `size` notes of [`SMALL_NOTE`] in one JoinSplit of that
    /// size, from a note the demo chain gives her for it.
    fn alice_sends_small_notes(&mut self, size: usize) -> Result<(), String> {
        let step = format!("{size}x{size} notes from Alice");
        let address = self.phone.second_address()?;
        let (sk, fvk) = (alice(), alice_fvk());
        let funding = SMALL_NOTE * size as u64 + FEE;
        let position = self.chain.mint(
            "Alice's funding",
            &[new_note(fvk.address_at(0u32, Scope::External), funding)?],
        )[0];
        self.alice.scan(&fvk, &self.chain);
        let input = self
            .alice
            .unspent()
            .find(|owned| owned.position == position)
            .cloned()
            .ok_or("Alice can't find her funding note")?;
        let built = phone::build(
            &fvk,
            &self.chain,
            std::slice::from_ref(&input),
            &vec![(address, SMALL_NOTE); size],
        )?;
        let prepared = Prepared::new(&self.chain, vec![built], vec![input], Kind::Payment, None);
        self.note(
            &step,
            "Alice",
            &format!(
                "Built a payment of {size} × {} to the wallet's second address, from {} the demo chain gave her",
                zec(SMALL_NOTE.into()),
                zec(funding.into())
            ),
            "info",
            vec![
                fact("To", short(&address.to_raw_address_bytes())),
                fact("JoinSplit", format!("{size}x{size}")),
                fact("Spends", positions(&prepared)),
                fact("SigHash", short(&prepared.sighash)),
            ],
        );
        let proven = prepared.prove_with_spending_key(&sk, self.circuits)?;
        self.log_proven(&step, "Alice", "payment", &proven);
        self.submit(&step, proven.tx)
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
                let positions: Vec<_> = receipt.positions.iter().map(u32::to_string).collect();
                facts.push(fact("Note tree positions", positions.join(", ")));
                if let Some(position) = receipt.key_switch {
                    facts.push(fact("Key switch tree position", position.to_string()));
                }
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

    /// Logs the JoinSplit proofs that `actor` made.
    fn log_proven(&mut self, step: &str, actor: &str, statement: &str, proven: &Proven) {
        let proofs = proven.tx.joinsplits.iter().zip(&proven.tx.proofs);
        let facts: Vec<_> = proofs
            .zip(&proven.millis)
            .enumerate()
            .map(|(i, ((joinsplit, proof), took))| {
                let size = joinsplit.size();
                fact(
                    &format!("JoinSplit {i}"),
                    format!("{size}x{size}: {} B in {}", proof.len(), millis(*took)),
                )
            })
            .collect();
        let text = match facts.len() {
            1 => format!("Made the {statement} proof"),
            count => format!("Made {count} {statement} proofs, one after another"),
        };
        self.note(step, actor, &text, "ok", facts);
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
            device_seed: self.device_seed.clone(),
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
        let second = self.phone.second_address().ok();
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
                    _ if Some(note.recipient()) == second => "second address",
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
        let leaves = |commitments: Vec<String>, owner: &dyn Fn(u32) -> &'static str| {
            let rows = (0..).zip(commitments).map(|(position, commitment)| {
                json!({
                    "position": position,
                    "commitment": commitment,
                    "owner": owner(position),
                })
            });
            rows.collect::<Vec<_>>()
        };
        let notes_on_chain = self.chain.outputs.iter();
        let key_switches = self.chain.key_switches();
        let anchor = self.chain.anchor();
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
            "wallet_name": WALLET,
            "wallet": {
                "paired": self.phone.keys.is_some(),
                "switched": self.phone.registration.is_some(),
                "registration": self.phone.registration,
                "switch_height": self.phone.switch_height,
                "balance": zec(self.phone.notes.balance().into()),
                "old_address": old.map(|address| short(&address.to_raw_address_bytes())),
                "public_key": self.phone.keys().ok().map(|keys| short(&keys.public_key)),
                "c": self.phone.commitment().ok().map(|commitment| short(&commitment.to_bytes())),
                "notes": notes,
                "has_late_note": self.phone.notes.found.iter().any(late),
                "late_note_spent": self.phone.notes.found.iter().any(|owned| owned.spent && late(owned)),
                "alice_balance": zec(self.alice.balance().into()),
                "unspent_notes": self.phone.notes.unspent().count(),
                "sizes": JOINSPLIT_SIZES,
                "starting_notes": STARTING_NOTES,
                "bob": short(&bob().to_raw_address_bytes()),
            },
            "keystone": match &self.device {
                Keystone::Virtual(device) => json!({
                    "kind": "virtual",
                    "name": device.name(),
                    "public_key": short(device.public_key()),
                    "review": device.review(),
                }),
                Keystone::Qr(device) => json!({
                    "kind": "qr",
                    "name": "Keystone",
                    "public_key": self.phone.keys().ok().map(|keys| short(&keys.public_key)),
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
                "root": anchor.notes.short(),
                "key_switch_root": anchor.key_switches.short(),
                "nullifiers": self.chain.nullifiers.len(),
                "leaves": leaves(
                    notes_on_chain.map(|output| output.output.cmx.short()).collect(),
                    &|position| self.note_owner(position),
                ),
                "key_switches": leaves(
                    key_switches.iter().map(|commitment| short(&commitment.to_bytes())).collect(),
                    &|position| self.key_switch_owner(position),
                ),
                "blocks": blocks,
            },
            "circuits": circuits.list(),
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

    /// Who the note at `position` belongs to, for the note tree view.
    fn note_owner(&self, position: u32) -> &'static str {
        let holds = |notes: &Notes| notes.found.iter().any(|owned| owned.position == position);
        if holds(&self.phone.notes) {
            "this wallet"
        } else if holds(&self.alice) {
            "Alice"
        } else if self
            .carol
            .as_ref()
            .is_some_and(|carol| holds(&carol.phone.notes))
        {
            "Carol"
        } else {
            ""
        }
    }

    /// Whose key switch is at `position`, for the key switch tree view.
    fn key_switch_owner(&self, position: u32) -> &'static str {
        if self.phone.registration == Some(position) {
            "this wallet"
        } else {
            "Carol"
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
            "On chain: who paid",
            "not shown: a software and a hardware wallet make the same proof".into(),
        )),
    }
    for (i, (joinsplit, proof)) in tx.joinsplits.iter().zip(&tx.proofs).enumerate() {
        let size = joinsplit.size();
        let shorts = |items: Vec<String>| items.join(" ");
        facts.push(fact(
            &format!("On chain: JoinSplit {i}"),
            format!(
                "{size}x{size}: nullifiers {}, outputs {} with {size} × {} B ciphertexts, balance {}, proof {} B",
                shorts(joinsplit.nullifiers.iter().map(H32::short).collect()),
                shorts(joinsplit.outputs.iter().map(|output| output.cmx.short()).collect()),
                joinsplit.outputs.first().map_or(0, |output| output.enc.len()),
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
