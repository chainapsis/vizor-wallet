//! The demo that the app drives: the phone, the demo chain and either Keystone,
//! with the step log and the saved state.

use std::{
    fs,
    path::{Path, PathBuf},
    sync::OnceLock,
    time::Instant,
};

use key_switch::{
    build::{payment_fee, Prepared, Proven},
    circuits::{circuits, Circuits, Statement},
    config::{BONSAI_PROFILE, COIN_TYPE, PAYMENT_SIZES, ZATOSHIS},
    device::{shown_memo, Device},
    tx::{hex_bytes, short, zec, Kind, Memo, Transaction, EMPTY_MEMO, H32},
    wire::{self, Response},
};
use orchard::{
    keys::{FullViewingKey, Scope, SpendingKey},
    Address,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

// The attacks reach into the demo's private state, so they live under it.
#[path = "negative.rs"]
mod negative;

use crate::{
    chain::{self, Chain, Receipt, Rejection},
    keystone::{HardwareSigner, VirtualKeystone},
    memory,
    node::Node,
    parts::parts,
    phone::{self, Phone},
    qr::QrKeystone,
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
    /// The device's authorization proof for a key switch, or its signature for a payment,
    /// which the wallet then changes if `tamper`.
    Approval {
        prepared: Box<Prepared>,
        step: String,
        tamper: bool,
    },
}

impl Flow {
    /// The step it's logged under.
    fn step(&self) -> &str {
        match self {
            Self::Pair => "Setup",
            Self::Approval { step, .. } => step,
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
    /// Starts now, and the memory measurement too.
    fn start() -> Self {
        memory::reset();
        Self {
            started: Instant::now(),
            facts: Vec::new(),
        }
    }
}

/// The file the demo saves to. Its name changes whenever the starting notes do, or the
/// format in a way that serde defaults can't read, since a new name starts everyone over.
pub const STATE_FILE: &str = "hw-demo-state-v16.json";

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
    /// Alice's wallet. Her keys are fixed, see [`alice`].
    alice: Phone,
    /// Which device the phone pairs with.
    signer: Signer,
    /// The virtual Keystone's seed. A real Keystone keeps its own. Any length, so a
    /// real Keystone's BIP 39 seed (64 bytes) gives the virtual one the same keys.
    #[serde(with = "hex_bytes")]
    device_seed: Vec<u8>,
    log: Vec<LogEntry>,
    /// See [`Demo::finish`].
    #[serde(default)]
    sending: Option<(String, Transaction)>,
}

/// The demo: one hardware wallet with its phone, the demo chain and the log.
pub struct Demo {
    path: Option<PathBuf>,
    chain: Chain,
    phone: Phone,
    alice: Phone,
    signer: Signer,
    device_seed: Vec<u8>,
    device: Keystone,
    log: Vec<LogEntry>,
    /// The finished transaction being sent, with its step.
    sending: Option<(String, Transaction)>,
    flow: Option<Flow>,
    clock: Clock,
    /// How long the last key switch took, until a payment after it logs the two together.
    switch_millis: Option<u64>,
    circuits: &'static Circuits,
}

/// How many Ironwood notes the hardware wallet starts with at its old address. The key switch
/// moves them all, with the Orchard ones.
pub const STARTING_NOTES: usize = 20;
/// How many [`SMALL_NOTE`]s it starts with in the closed Orchard pool.
pub const ORCHARD_NOTES: usize = 5;
/// The largest starting note. The others are [`SMALL_NOTE`]s.
const STARTING_NOTE: u64 = 5 * ZATOSHIS;
/// Each of Alice's two starting notes.
const ALICE_STARTING_NOTE: u64 = 6 * ZATOSHIS;
/// What one block of a Zakura node pays in starting notes. Its reward is 6.1875 ZEC.
const BLOCK_REWARD: u64 = 6 * ZATOSHIS;
/// What Alice sends to the wallet's old address after its key switch.
pub const LATE_NOTE: u64 = 2 * ZATOSHIS;
/// The value of the other starting notes, and of each note Alice sends for a JoinSplit
/// size test.
const SMALL_NOTE: u64 = ZATOSHIS;

/// The memo of a payment to Bob, which the Keystone shows next to it.
const MEMO: &str = "Thanks for lunch!";

impl Demo {
    /// Opens the demo saved in `dir`, or starts a new one there that pairs with
    /// `signer`. `None` keeps it in memory.
    pub fn open(dir: Option<&Path>, signer: Signer) -> Result<Self, String> {
        let circuits = circuits();
        let path = dir.map(|dir| dir.join(STATE_FILE));
        let saved = match &path {
            Some(path) if path.exists() => {
                let text = fs::read_to_string(path).map_err(|error| error.to_string())?;
                Some(serde_json::from_str::<Saved>(&text).map_err(|error| error.to_string())?)
            }
            _ => None,
        };
        let saved = saved.unwrap_or_else(|| Saved {
            chain: Chain {
                node: node_address().map(Node),
                ..Chain::default()
            },
            phone: Phone::default(),
            alice: Phone::default(),
            signer,
            device_seed: phone::random().to_vec(),
            log: Vec::new(),
            sending: None,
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
            log: saved.log,
            sending: saved.sending,
            flow: None,
            clock: Clock::start(),
            switch_millis: None,
            circuits,
        };
        // A restart drops a pairing that was waiting on a real Keystone.
        if demo.phone.keys.is_none() {
            demo.begin_pairing()?;
        }
        // The app closed before it learned whether the node got this one.
        if !demo.settled() {
            demo.save()?;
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
        // Another payment could spend other notes, and then both would land.
        if !self.settled() && self.sending.is_some() {
            return Err("the node hasn't answered about the last transaction yet".into());
        }
        match action {
            "key_switch" => self.begin_key_switch(),
            "pay_bob_3" => self.begin_payment("Payment 1", 3 * ZATOSHIS, false),
            "pay_bob_4" => {
                self.begin_payment("Payment 2 (spends the late note)", 4 * ZATOSHIS, false)
            }
            "pay_all" => {
                self.begin_payment_of_all("Payment of everything", self.phone.unspent(false))
            }
            "alice_late_note" => self.alice_sends(),
            other if other.starts_with("small_notes:") || other.starts_with("pay_small:") => {
                let (action, count) = other.split_once(':').expect("checked prefix");
                let count = count.parse().map_err(|_| "not a number of notes")?;
                if !PAYMENT_SIZES.contains(&count) {
                    return Err(format!("no button for {count} notes"));
                }
                if action == "small_notes" {
                    return self.alice_sends_small_notes(count);
                }
                let inputs = self.phone.smallest(count)?;
                self.begin_payment_of_all(&format!("{count}x{count} payment"), inputs)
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

    /// Takes frames of the Keystone's reply, one per line. Once the reply is whole, the
    /// flow waits on `phone_continue`, so the app can close the camera before proving.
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
                            "{}, from frame {}, read {} of the {} frames shown, needs at least {}",
                            millis(timing.scan.as_millis() as u64),
                            timing.first,
                            timing.read,
                            timing.shown,
                            timing.needed
                        ),
                    ),
                ];
                self.clock.facts.extend(facts.clone());
                self.note(&step, WALLET, "Scanned the Keystone's reply", "info", facts);
                break;
            }
        }
        Ok(())
    }

    /// Stores the device's keys from its pairing `response` and mints the starting
    /// notes: the hardware wallet's to its old address, and Alice's to hers.
    fn paired(&mut self, response: &[u8]) -> Result<(), String> {
        let request_bytes = wire::Request::Export.encode().len();
        let response_bytes = response.len();
        let mut phone = Phone::default();
        phone.accept_export(response)?;
        let address = phone.old_address()?;
        self.alice.accept_export(&alice().profile().encode())?;
        let hers = self.alice.old_address()?;
        let mut ironwood = vec![(address, SMALL_NOTE); STARTING_NOTES - 1];
        ironwood.push((address, STARTING_NOTE));
        ironwood.extend([(hers, ALICE_STARTING_NOTE); 2]);
        let mut blocks: Vec<Vec<(Address, u64)>> = Vec::new();
        for note in ironwood {
            let fits = |block: &&mut Vec<(Address, u64)>| {
                block.iter().map(|(_, value)| value).sum::<u64>() + note.1 <= BLOCK_REWARD
            };
            match blocks.last_mut().filter(fits) {
                Some(block) => block.push(note),
                None => blocks.push(vec![note]),
            }
        }
        // The pool holds someone else's note too.
        let mut orchard = vec![(bob(), SMALL_NOTE)];
        orchard.extend([(address, SMALL_NOTE); ORCHARD_NOTES]);
        self.chain.fund(&orchard, &blocks, bob())?;
        // The wallet is paired only once it has its notes, so a node that wasn't ready can be
        // started and the pairing repeated.
        self.phone = phone;
        self.phone.scan(&self.chain);
        self.alice.scan(&self.chain);
        let public_key = self.phone.keys()?.public_key;
        self.note(
            "Setup",
            WALLET,
            "Paired the Keystone over QR and found its starting notes at the old address by trial decryption",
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
                        "{} worth {}",
                        self.phone.unspent(true).len(),
                        zec(phone::total(&self.phone.unspent(true)).into()),
                    ),
                ),
                fact(
                    "Starting notes in the closed Orchard pool",
                    orchard_notes(self.phone.unspent_orchard().iter().map(|note| note.value)),
                ),
                fact("Alice starts with", zec(self.alice.balance().into())),
            ],
        );
        self.save()
    }

    /// Builds a key switch of the notes at old addresses and sends it to the device.
    fn begin_key_switch(&mut self) -> Result<(), String> {
        let step = match self.phone.switch_height {
            None => "Key switch",
            Some(_) => "Key switch again",
        };
        let prepared = self.phone.key_switch(&self.chain)?;
        let request = prepared.request();
        let mut facts = vec![
            fact(
                "C",
                short(prepared.tx.kind.commitment().expect("key switch")),
            ),
            fact("Bonsai public key", short(&self.phone.keys()?.public_key)),
            fact("JoinSplits", sizes(&prepared)),
            fact("Moves", positions(&self.phone, &prepared)),
        ];
        if !prepared.orchard.is_empty() {
            let notes = prepared.orchard.iter().flat_map(|proof| proof.notes());
            facts.push(fact(
                "Moves from the Orchard pool",
                orchard_notes(notes.map(|note| note.value().inner())),
            ));
        }
        facts.push(fact("SigHash", short(&prepared.sighash)));
        facts.push(self.show(request)?);
        self.note(
            step,
            WALLET,
            "Built the key switch transaction and showed it to the Keystone",
            "info",
            facts,
        );
        self.flow = Some(Flow::Approval {
            prepared: Box::new(prepared),
            step: step.into(),
            tamper: false,
        });
        Ok(())
    }

    /// Builds a payment to Bob with [`MEMO`] and sends it to the device.
    fn begin_payment(&mut self, step: &str, amount: u64, tamper: bool) -> Result<(), String> {
        let prepared = (self.phone).payment(&self.chain, bob(), amount, text_memo(MEMO))?;
        self.show_payment(step, amount, prepared, tamper)
    }

    /// Builds one payment to Bob of all that `inputs` hold but the fee, and sends it to
    /// the device.
    fn begin_payment_of_all(
        &mut self,
        step: &str,
        inputs: Vec<phone::OwnedNote>,
    ) -> Result<(), String> {
        let held = phone::total(&inputs);
        let amount = held.saturating_sub(payment_fee(inputs.len()));
        let inputs = self.chain.inputs(&inputs)?;
        let profile = self.phone.profile()?;
        let prepared = profile.payment(self.chain.target(), &inputs, bob(), amount, EMPTY_MEMO)?;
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
        let memo = shown_memo(&prepared.built[0].memos[0])?;
        let facts = vec![
            fact(
                "To",
                format!("Bob {}", short(&bob().to_raw_address_bytes())),
            ),
            fact("Amount", zec(amount.into())),
            fact("Memo", memo.unwrap_or_else(|| "none".into())),
            fact("JoinSplits", sizes(&prepared)),
            fact("Spends", positions(&self.phone, &prepared)),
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
        self.flow = Some(Flow::Approval {
            prepared: Box::new(prepared),
            step: step.into(),
            tamper,
        });
        Ok(())
    }

    /// The step of the flow waiting on the device or phone.
    fn flow_step(&self) -> Option<String> {
        self.flow.as_ref().map(|flow| flow.step().into())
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
            Flow::Approval {
                prepared,
                step,
                tamper: true,
            } => negative::tampered(self, &step, *prepared, response),
            Flow::Approval { prepared, step, .. } => {
                let proven = self.finish(&step, &prepared, response)?;
                self.submit_timed(&step, proven);
                Ok(())
            }
        }
    }

    /// Proves what the device's `response` approved and saves the finished transaction
    /// before it's sent. If the app closes before the node answers, [`Self::open`] sends
    /// this one again. A payment built again could spend other notes, and both would land.
    fn finish(
        &mut self,
        step: &str,
        prepared: &Prepared,
        response: Response,
    ) -> Result<Proven, String> {
        let proven = prepared.prove(response, self.circuits)?;
        self.log_proven(step, WALLET, &proven);
        self.sending = Some((step.into(), proven.tx.clone()));
        // Without the record it isn't sent, so a later save mustn't keep it either.
        self.save().inspect_err(|_| self.sending = None)?;
        Ok(proven)
    }

    /// Whether no saved transaction was waiting for an answer. Sends one again if it was.
    fn settled(&mut self) -> bool {
        let Some((step, tx)) = self.sending.clone() else {
            return true;
        };
        let facts = vec![fact("Transaction id", short(&tx.txid()))];
        self.note(
            &step,
            WALLET,
            "Sent the saved transaction again",
            "info",
            facts,
        );
        let _ = self.send(&step, tx);
        false
    }

    /// Sends a saved transaction. Any answer is final. Without one, which only a Zakura node
    /// can fail to give, it stays saved, and the next start or action sends it again.
    fn send(&mut self, step: &str, tx: Transaction) -> Result<Receipt, Rejection> {
        let key_switch = tx.kind.commitment().is_some();
        let result = self.submit(step, tx);
        let unanswered = matches!(&result, Err(rejection) if rejection.checks.is_empty());
        if !unanswered {
            self.sending = None;
        }
        if let (true, Ok(receipt)) = (key_switch, &result) {
            self.phone.switch_height.get_or_insert(receipt.height);
        }
        result
    }

    /// Submits what the device approved. If the node accepts it, logs how long each part
    /// took since the button was pressed, and the total of a payment and the key switch
    /// right before it.
    fn submit_timed(&mut self, step: &str, proven: Proven) {
        let size = proven.tx.encode().len();
        let key_switch = proven.tx.kind.commitment().is_some();
        // The wallet's part ends here. The node's checks are timed on their own.
        let peak = memory::peak();
        let wallet = self.clock.started.elapsed().as_millis() as u64;
        let Ok(receipt) = self.send(step, proven.tx) else {
            return;
        };
        let mut facts = std::mem::take(&mut self.clock.facts);
        let proofs = [proven.orchard_millis, proven.millis].concat();
        let each: Vec<_> = proofs.iter().copied().map(millis).collect();
        facts.push(fact("Each proof", each.join(", ")));
        facts.push(fact("All proofs", millis(proofs.iter().sum())));
        if proven.compile_millis > 0 {
            facts.push(fact(
                "Compiling the wallet's keys, one at a time",
                millis(proven.compile_millis),
            ));
        }
        if let Some(peak) = peak {
            facts.push(fact("Peak app memory up to sending", format!("{peak} MB")));
        }
        let verified = receipt.checks.iter().map(|check| check.millis).sum();
        let total = wallet + verified;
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
        let took = total - proven.compile_millis;
        if key_switch {
            self.switch_millis = Some(took);
        } else if let Some(switch) = self.switch_millis.take() {
            self.note(
                step,
                WALLET,
                "Timing total: the key switch and this payment, without compiling",
                "ok",
                vec![
                    fact("Key switch", millis(switch)),
                    fact("Payment", millis(took)),
                    fact("Together", millis(switch + took)),
                ],
            );
        }
    }

    /// Alice pays the hardware wallet at the address it gave out before its key switch.
    fn alice_sends(&mut self) -> Result<(), String> {
        const STEP: &str = "Late note";
        if self.phone.switch_height.is_none() {
            return Err("switch keys first: the late note arrives after the switch".into());
        }
        let address = self.phone.old_address()?;
        self.alice_switches(STEP)?;
        let prepared = (self.alice).payment(&self.chain, address, LATE_NOTE, EMPTY_MEMO)?;
        self.alice_submits(
            STEP,
            &format!(
                "Built a payment of {} to the wallet's old address",
                zec(LATE_NOTE.into())
            ),
            prepared,
        )
    }

    /// Alice sends the wallet `size` notes of [`SMALL_NOTE`] in one JoinSplit of that
    /// size. That leaves no output for change, so she first pays herself exactly what it takes.
    fn alice_sends_small_notes(&mut self, size: usize) -> Result<(), String> {
        let step = format!("{size}x{size} notes from Alice");
        let address = self.phone.new_address(1)?;
        self.alice_switches(&step)?;
        let fee = payment_fee(size);
        let exact = SMALL_NOTE * size as u64 + fee;
        let own = self.alice.new_address(0)?;
        let split = (self.alice).payment(&self.chain, own, exact, EMPTY_MEMO)?;
        self.alice_submits(
            &step,
            "Built a payment to herself, for the exact note",
            split,
        )?;
        let input = self.alice.unspent(false);
        let input = (input
            .into_iter()
            .find(|owned| owned.note().value().inner() == exact))
        .ok_or("Alice can't find her exact note")?;
        let target = self.chain.target();
        let built = (self.alice.profile()?).joinsplit(
            target,
            &self.chain.inputs(&[input])?,
            &vec![(address, SMALL_NOTE, EMPTY_MEMO); size],
        )?;
        let prepared = Prepared::new(target, vec![built], Kind::Payment, fee);
        self.alice_submits(
            &step,
            &format!(
                "Built a payment of {size} × {} to the wallet's second address",
                zec(SMALL_NOTE.into()),
            ),
            prepared,
        )
    }

    /// Alice's own key switch, if she has notes at old addresses, as any wallet needs
    /// before it can pay.
    fn alice_switches(&mut self, step: &str) -> Result<(), String> {
        if self.alice.unspent(true).is_empty() {
            return Ok(());
        }
        let prepared = self.alice.key_switch(&self.chain)?;
        self.alice_submits(
            step,
            "Built her own key switch: a software wallet needs one before it can pay",
            prepared,
        )
    }

    /// Alice's wallet logs what it `built`, approves it with its own keys, proves it and
    /// sends it: what the Keystone and its wallet do, in one app.
    fn alice_submits(&mut self, step: &str, built: &str, prepared: Prepared) -> Result<(), String> {
        self.note(
            step,
            "Alice",
            built,
            "info",
            vec![
                fact("JoinSplits", sizes(&prepared)),
                fact("Spends", positions(&self.alice, &prepared)),
                fact("SigHash", short(&prepared.sighash)),
            ],
        );
        let answer = alice().answer(&prepared.request(), self.circuits)?;
        let proven = prepared.prove(Response::decode(&answer.response)?, self.circuits)?;
        self.log_proven(step, "Alice", &proven);
        self.submit(step, proven.tx)
            .map_err(|rejection| rejection.reason)?;
        self.alice.scan(&self.chain);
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
                facts.extend(on_chain);
                self.note(step, "Node", "Accepted: every proof verified", "ok", facts);
            }
            Err(rejection) => {
                let mut facts = checks(&rejection.checks);
                facts.extend(on_chain);
                let (verdict, outcome) = match rejection.checks.is_empty() {
                    true => ("No verdict", "error"),
                    false => ("Rejected", "rejected"),
                };
                let text = format!("{verdict}: {}", rejection.reason);
                self.note(step, "Node", &text, outcome, facts);
            }
        }
        result
    }

    /// Logs the proofs that `actor` made.
    fn log_proven(&mut self, step: &str, actor: &str, proven: &Proven) {
        if let Some(bundle) = &proven.tx.orchard {
            let proofs = bundle.proofs.iter().zip(&proven.orchard_millis);
            let facts = proofs.enumerate().map(|(i, (proof, took))| {
                fact(
                    &format!("Orchard spend {i}"),
                    format!("{} B in {}", proof.len(), millis(*took)),
                )
            });
            let facts = facts.collect();
            let text = "Proved that it spends the Orchard notes, ten to a proof";
            self.note(step, actor, text, "ok", facts);
        }
        let statement = match proven.tx.kind {
            Kind::KeySwitch { .. } => "validity",
            Kind::Payment => "payment",
        };
        let proofs = proven.tx.joinsplits.iter().zip(&proven.tx.proofs);
        let facts: Vec<_> = proofs
            .zip(&proven.millis)
            .enumerate()
            .map(|(i, ((joinsplit, proof), took))| {
                let size = joinsplit.size();
                fact(
                    &format!("JoinSplit {i}"),
                    format!("{size}: {} B in {}", proof.len(), millis(*took)),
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

    /// Writes the state, when it has a file. It replaces the old one in one step, so an app
    /// killed while saving leaves one or the other.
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
            log: self.log.clone(),
            sending: self.sending.clone(),
        };
        let text = serde_json::to_string(&saved).map_err(|error| error.to_string())?;
        let new = path.with_extension("tmp");
        fs::write(&new, text)
            .and_then(|()| fs::rename(&new, path))
            .map_err(|error| error.to_string())
    }

    /// The whole demo, for the UI.
    pub fn snapshot(&self) -> Value {
        let new_fvk = self
            .phone
            .profile()
            .ok()
            .map(|profile| profile.new_fvk().clone());
        let second = self.phone.new_address(1).ok();
        // A late note reached an old address after the first key switch, like Alice's.
        let late = |owned: &phone::OwnedNote| {
            let switch = self.phone.switch_height;
            owned.old && switch.is_some_and(|switch| owned.height > switch)
        };
        let notes: Vec<Value> = self
            .phone
            .notes
            .iter()
            .map(|owned| {
                let note = owned.note();
                let scope = new_fvk
                    .as_ref()
                    .and_then(|fvk| fvk.scope_for_address(&note.recipient()));
                let address = match scope {
                    None => "old address",
                    Some(Scope::Internal) => "change",
                    _ if Some(note.recipient()) == second => "second address",
                    _ => "new address",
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
        let leaves: Vec<Value> = (self.chain.outputs.iter())
            .map(|output| {
                json!({
                    "position": output.position,
                    "commitment": output.output.cmx.short(),
                    "owner": self.note_owner(output.position),
                })
            })
            .collect();
        let address = |address: Result<Address, String>| {
            (address.ok()).map(|address| short(&address.to_raw_address_bytes()))
        };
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
                "switched": self.phone.switch_height.is_some(),
                "balance": zec(self.phone.balance().into()),
                "old_balance": zec(self.phone.old_balance().into()),
                "old_address": address(self.phone.old_address()),
                "new_address": address(self.phone.new_address(0)),
                "public_key": self.phone.keys().ok().map(|keys| short(&keys.public_key)),
                "notes": notes,
                "has_late_note": self.phone.notes.iter().any(late),
                "alice_balance": zec(self.alice.balance().into()),
                "old_notes": self.phone.unspent(true).len(),
                "orchard_notes": self.phone.orchard.iter().map(|note| json!({
                    "position": note.position,
                    "value": zec(note.value.into()),
                    "spent": note.spent,
                })).collect::<Vec<_>>(),
                "new_notes": self.phone.unspent(false).len(),
                "sizes": PAYMENT_SIZES,
                "starting_notes": STARTING_NOTES,
                "starting_orchard_notes": ORCHARD_NOTES,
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
                (Some(_), Keystone::Qr(device)) if device.parts().is_empty() => json!("phone"),
                (Some(_), _) => json!("device"),
            },
            "chain": {
                "node": self.chain.node.as_ref().map(|node| &node.0),
                "height": self.chain.height(),
                // Before the pairing mints the first notes, the tree has no root.
                "root": self.chain.anchors.last().map_or("none yet".into(), H32::short),
                "nullifiers": self.chain.nullifiers.len(),
                "leaves": leaves,
                "blocks": blocks,
            },
            "circuits": statements(circuits),
            "profile": {
                "name": BONSAI_PROFILE.name,
                "public_key_bytes": BONSAI_PROFILE.public_key_bytes,
                "signature_bytes": BONSAI_PROFILE.signature_bytes,
            },
            "pins": env!("HW_DEMO_PINS").split(';').filter(|line| !line.is_empty()).collect::<Vec<_>>(),
            "parts": parts(self.chain.node.is_some()),
            "negatives": negative::CASES.iter().map(|case| json!({
                "id": case.id,
                "title": case.title,
                "detail": case.detail,
                "available": case.available(self),
            })).collect::<Vec<_>>(),
            "log": self.log,
        })
    }

    /// Who the note at `position` belongs to, for the note tree view.
    fn note_owner(&self, position: u32) -> &'static str {
        let holds = |wallet: &Phone| wallet.notes.iter().any(|owned| owned.position == position);
        if holds(&self.phone) {
            "this wallet"
        } else if holds(&self.alice) {
            "Alice"
        } else {
            ""
        }
    }
}

/// The Zakura node a new demo uses, from `HW_DEMO_NODE` when the demo runs or was built, or
/// `None` for the in-process chain. A phone only has what it was built with.
fn node_address() -> Option<String> {
    let running = std::env::var("HW_DEMO_NODE").ok();
    let built = option_env!("HW_DEMO_NODE").map(Into::into);
    running.or(built).filter(|address| !address.is_empty())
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

/// A demo address from a fixed seed: Bob's, or an attacker's.
fn demo_address(seed: u8) -> Address {
    let sk = SpendingKey::from_zip32_seed(&[seed; 32], COIN_TYPE, zip32::AccountId::ZERO)
        .expect("valid demo seed");
    FullViewingKey::from(&sk).address_at(0u32, Scope::External)
}

/// The memo of `text`, which must fit in 512 bytes.
fn text_memo(text: &str) -> Memo {
    let mut memo = [0; 512];
    memo[..text.len()].copy_from_slice(text.as_bytes());
    memo
}

/// The keys of Alice's software wallet, from a fixed seed. She derives, checks and signs
/// what a hardware wallet does, but in her app.
fn alice() -> &'static Device {
    static ALICE: OnceLock<Device> = OnceLock::new();
    ALICE.get_or_init(|| Device::from_seed(&[0xa1; 32]).expect("valid demo seed"))
}

/// Bob, who the payments go to.
fn bob() -> Address {
    demo_address(0xb0)
}

/// Mallory, who the tampered transaction pays instead.
fn mallory() -> Address {
    demo_address(0x3a)
}

/// The tree positions of the notes of `wallet` that `prepared` spends.
fn positions(wallet: &Phone, prepared: &Prepared) -> String {
    let positions: Vec<_> = wallet
        .spent(prepared)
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

/// How many of the Orchard notes with these `values` have value, and their total.
fn orchard_notes(values: impl Iterator<Item = u64>) -> String {
    let values: Vec<_> = values.filter(|&value| value > 0).collect();
    let total: u64 = values.iter().sum();
    format!("{} worth {}", values.len(), zec(total.into()))
}

/// Each compiled statement and its compile time, for the circuits panel.
fn statements(circuits: &Circuits) -> Vec<Value> {
    const PINNED: &str = "pinned digest checked";
    [
        (
            Statement::Authorization,
            "Key switch authorization (whoever holds sk)",
            PINNED,
        ),
        (
            Statement::Validity,
            "Key switch validity 10x2 (every wallet)",
            PINNED,
        ),
        (
            Statement::Orchard,
            "Key switch of ten old Orchard notes (every wallet)",
            "digest not pinned yet",
        ),
        (
            Statement::Two,
            "Payment 2x2 (every wallet, and the node)",
            PINNED,
        ),
        (
            Statement::Five,
            "Payment 5x5 (every wallet, and the node)",
            PINNED,
        ),
    ]
    .into_iter()
    .filter_map(|(statement, name, digest)| {
        let millis = circuits.compile_millis(statement)?;
        Some(json!({"name": name, "digest": digest, "compile_ms": millis}))
    })
    .collect()
}

/// The size of each JoinSplit of `prepared`.
fn sizes(prepared: &Prepared) -> String {
    let sizes = prepared.tx.joinsplits.iter();
    let sizes: Vec<_> = sizes
        .map(|joinsplit| joinsplit.size().to_string())
        .collect();
    sizes.join(", ")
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
        Kind::Payment => {}
    }
    facts.push(fact(
        "On chain: which kind of wallet",
        "not shown: a software and a hardware wallet send the same".into(),
    ));
    let shorts = |items: Vec<String>| items.join(" ");
    if let Some(bundle) = &tx.orchard {
        for (i, (spend, proof)) in bundle.spends.iter().zip(&bundle.proofs).enumerate() {
            facts.push(fact(
                &format!("On chain: Orchard spend {i}"),
                format!(
                    "nullifiers {}, balance {}, proof {} B",
                    shorts(spend.nullifiers.iter().map(H32::short).collect()),
                    zec(spend.value_balance.into()),
                    proof.len()
                ),
            ));
        }
        facts.push(fact("On chain: Orchard anchor", bundle.anchor.short()));
    }
    for (i, (joinsplit, proof)) in tx.joinsplits.iter().zip(&tx.proofs).enumerate() {
        let size = joinsplit.size();
        facts.push(fact(
            &format!("On chain: JoinSplit {i}"),
            format!(
                "{size}: nullifiers {}, outputs {} with {} × {} B ciphertexts and {} B payloads, balance {}, proof {} B",
                shorts(joinsplit.nullifiers.iter().map(H32::short).collect()),
                shorts(joinsplit.outputs.iter().map(|output| output.cmx.short()).collect()),
                size.outputs,
                (joinsplit.outputs.first())
                    .map_or(0, |output| output.enc.len() + output.out.len()),
                (joinsplit.outputs.first()).map_or(0, |output| output.payload.as_bytes().len()),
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

#[cfg(test)]
mod tests {
    use orchard::NoteVersion;

    use super::*;
    use crate::chain::new_note;
    use key_switch::build::KeySwitchBatch;

    /// A key switch takes the 20 largest old notes and leaves the 21st for the next one.
    #[test]
    fn key_switch_takes_at_most_twenty_notes() {
        let mut wallet = Phone::default();
        wallet
            .accept_export(&alice().profile().encode())
            .expect("valid profile");
        let address = wallet.old_address().unwrap();
        let notes: Vec<_> = (1..=21)
            .map(|value| new_note(address, value * ZATOSHIS, NoteVersion::V3).unwrap())
            .collect();
        let mut chain = Chain::default();
        chain.mint("Old notes", &notes);
        wallet.scan(&chain);

        let prepared = wallet.key_switch(&chain).unwrap();
        assert_eq!(prepared.tx.joinsplits.len(), 2);
        let spent: Vec<_> = wallet.spent(&prepared).cloned().collect();
        assert_eq!(spent.len(), 20);
        let largest = (2..=21).sum::<u64>() * ZATOSHIS;
        assert_eq!(phone::total(&spent), largest);
    }

    /// Eleven old Orchard notes and no Ironwood ones take two proofs, the first with ten of
    /// them, and one JoinSplit of zero-value inputs, which the node accepts and still relays.
    #[test]
    fn a_wallet_with_only_orchard_notes_switches() {
        let mut wallet = Phone::default();
        wallet.accept_export(&alice().profile().encode()).unwrap();
        let address = wallet.old_address().unwrap();
        let old: Vec<_> = (1..=11)
            .map(|value| new_note(address, value * ZATOSHIS, NoteVersion::V2).unwrap())
            .collect();
        let mut chain = Chain::default();
        chain.mint_orchard(&old);
        let other = new_note(bob(), ZATOSHIS, NoteVersion::V3).unwrap();
        chain.mint("Someone's note", &[other]);
        wallet.scan(&chain);
        assert_eq!(wallet.balance(), 66 * ZATOSHIS);

        let prepared = wallet.key_switch(&chain).unwrap();
        let spent = prepared.orchard.iter().map(|proof| {
            let notes = proof.notes().into_iter();
            notes.filter(|note| note.value().inner() > 0).count()
        });
        assert_eq!(spent.collect::<Vec<_>>(), [10, 1]);
        assert_eq!(prepared.tx.joinsplits.len(), 1);
        let answer = alice().answer(&prepared.request(), circuits()).unwrap();
        let response = Response::decode(&answer.response).unwrap();
        let tx = prepared.prove(response, circuits()).unwrap().tx;
        assert!(tx.encode().len() <= 320_000);
        chain
            .submit("Key switch", tx.clone(), circuits())
            .expect("a valid key switch");
        wallet.scan(&chain);
        assert_eq!(wallet.old_balance(), 0);
        assert_eq!(
            wallet.balance(),
            66 * ZATOSHIS - KeySwitchBatch::next(0, 11).fee()
        );

        // Its nullifiers are on the chain now.
        let again = chain.submit("Again", tx, circuits()).unwrap_err();
        let spent = |name: &str| {
            again
                .checks
                .iter()
                .any(|check| !check.ok && check.name == name)
        };
        assert!(spent("Orchard spend 0: nullifiers are new"));
        assert!(spent("Orchard spend 1: nullifiers are new"));
    }

    /// The app closes after it saved a payment and before it sent it. Opening it sends that
    /// same payment, once.
    #[test]
    fn a_restart_sends_the_saved_payment_once() {
        let dir = std::env::temp_dir().join(format!("hw-demo-resend-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let open = || Demo::open(Some(&dir), Signer::Virtual).unwrap();
        let mut demo = open();
        // Two notes that could each pay Bob.
        let address = demo.phone.new_address(0).unwrap();
        let notes =
            [5, 6].map(|value| new_note(address, value * ZATOSHIS, NoteVersion::V3).unwrap());
        demo.chain.mint("New notes", &notes);
        demo.phone.scan(&demo.chain);
        let (balance, height) = (demo.phone.balance(), demo.chain.height());

        demo.run("pay_bob_3");
        demo.run("device_confirm");
        let reply = demo.device.signer().receive().unwrap();
        let Some(Flow::Approval { prepared, step, .. }) = demo.flow.take() else {
            panic!("a payment is under way");
        };
        let response = Response::decode(&reply).unwrap();
        let saved = demo.finish(&step, &prepared, response).unwrap().tx;
        drop(demo);

        for _ in 0..2 {
            let demo = open();
            assert_eq!(demo.chain.height(), height + 1);
            let sent = demo.chain.blocks.last().unwrap().tx.as_ref().unwrap();
            assert_eq!(sent.encode(), saved.encode());
            let paid = 3 * ZATOSHIS + payment_fee(2);
            assert_eq!(demo.phone.balance(), balance - paid);
        }
        fs::remove_dir_all(&dir).unwrap();
    }

    /// Bob reads the memo of his payment on chain, and the change has none.
    #[test]
    fn bob_reads_his_memo() {
        let mut demo = Demo::open(None, Signer::Virtual).unwrap();
        let address = demo.phone.new_address(0).unwrap();
        let note = new_note(address, 5 * ZATOSHIS, NoteVersion::V3).unwrap();
        demo.chain.mint("New note", &[note]);
        demo.phone.scan(&demo.chain);
        demo.run("pay_bob_3");
        let review = demo.snapshot()["keystone"]["review"]["rows"].clone();
        assert_eq!(review[1], json!({ "label": "Memo", "value": MEMO }));

        let Some(Flow::Approval { prepared, .. }) = &demo.flow else {
            panic!("a payment is under way");
        };
        let joinsplit = &prepared.tx.joinsplits[0];
        let bob = SpendingKey::from_zip32_seed(&[0xb0; 32], COIN_TYPE, zip32::AccountId::ZERO);
        let bob = FullViewingKey::from(&bob.unwrap());
        let read = |output: usize, fvk| {
            let rho = &joinsplit.nullifiers[output].0;
            joinsplit.outputs[output].decrypt(fvk, rho).unwrap().1
        };
        assert_eq!(read(0, &bob), text_memo(MEMO));
        assert_eq!(
            read(1, &demo.phone.profile().unwrap().new_fvk()),
            EMPTY_MEMO
        );
    }

    /// A payment that a node gave no answer about goes before the next one.
    #[test]
    fn an_unanswered_payment_goes_first() {
        let mut demo = Demo::open(None, Signer::Virtual).unwrap();
        // Two notes that could each pay Bob.
        let address = demo.phone.new_address(0).unwrap();
        let notes =
            [5, 6].map(|value| new_note(address, value * ZATOSHIS, NoteVersion::V3).unwrap());
        demo.chain.mint("New notes", &notes);
        demo.phone.scan(&demo.chain);
        let (balance, height) = (demo.phone.balance(), demo.chain.height());

        // Nothing listens on this port.
        demo.chain.node = Some(Node("127.0.0.1:1".into()));
        for action in ["pay_bob_3", "device_confirm", "phone_continue", "pay_bob_3"] {
            demo.run(action);
        }
        assert!(demo.sending.is_some() && demo.flow.is_none());

        demo.chain.node = None;
        demo.run("pay_bob_3");
        assert!(demo.sending.is_none() && demo.flow.is_some());
        assert_eq!(demo.chain.height(), height + 1);
        let paid = 3 * ZATOSHIS + payment_fee(2);
        assert_eq!(demo.phone.balance(), balance - paid);
    }
}
