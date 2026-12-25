//! The demo that the app drives: the phone, the demo chain and either Keystone,
//! with the step log and the saved state.

use std::{
    fs,
    path::{Path, PathBuf},
    sync::OnceLock,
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
    config::{BONSAI_PROFILE, COIN_TYPE, FEE, PARTS, PAYMENT_SIZES, ZATOSHIS},
    device::{Device, VirtualKeystone},
    memory,
    phone::{self, Phone, Prepared, Proven, Stage, Waiting},
    qr::QrKeystone,
    tx::{hex_bytes, short, zec, Kind, Transaction, H32},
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

    /// The SigHash of the transaction it's for, if any.
    fn sighash(&self) -> Option<H32> {
        match self {
            Self::Pair => None,
            Self::Approval { prepared, .. } => Some(H32(prepared.sighash)),
        }
    }
}

/// When the button of the transaction under way was pressed, and what its log's timing
/// summary says so far.
struct Clock {
    started: Instant,
    facts: Vec<(String, String)>,
    /// Whether the transaction was picked up after a restart, so this has only part of its
    /// time and no summary is logged.
    resumed: bool,
}

impl Clock {
    /// Starts now, and the memory measurement too.
    fn start() -> Self {
        memory::reset();
        Self {
            started: Instant::now(),
            facts: Vec::new(),
            resumed: false,
        }
    }
}

/// The file the demo saves to. Its name changes whenever the starting notes do, or the
/// format in a way that serde defaults can't read, since a new name starts everyone over.
pub const STATE_FILE: &str = "hw-demo-state-v12.json";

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
    flow: Option<Flow>,
    clock: Clock,
    /// How long the last key switch took, until a payment after it logs the two together.
    switch_millis: Option<u64>,
    circuits: &'static Circuits,
}

/// How many notes the hardware wallet starts with at its old address. The key switch moves
/// them all.
pub const STARTING_NOTES: usize = 20;
/// The largest starting note. The others are [`SMALL_NOTE`]s.
const STARTING_NOTE: u64 = 10 * ZATOSHIS;
/// Alice's starting balance.
const ALICE_STARTING_NOTE: u64 = 5 * ZATOSHIS;
/// What Alice sends to the wallet's old address after its key switch.
pub const LATE_NOTE: u64 = 2 * ZATOSHIS;
/// The value of the other starting notes, and of each note Alice sends for a JoinSplit
/// size test.
const SMALL_NOTE: u64 = ZATOSHIS;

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
            chain: Chain::default(),
            phone: Phone::default(),
            alice: Phone::default(),
            signer,
            device_seed: phone::random().to_vec(),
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
            log: saved.log,
            flow: None,
            clock: Clock::start(),
            switch_millis: None,
            circuits,
        };
        // A restart drops a pairing that was waiting on a real Keystone.
        if demo.phone.keys.is_none() {
            demo.begin_pairing()?;
        }
        demo.drop_expired();
        demo.send_finished()?;
        Ok(demo)
    }

    /// Runs one action, logging any error, and saves, except after a frame of a reply.
    /// [`Self::scan`] saves the whole reply itself, and the frames before the last change
    /// nothing that a restart would keep.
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
        self.drop_expired();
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
            "pay_all" => self.begin_payment_of_all("Payment of everything", self.phone.free(false)),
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
                let flow = self.flow.take().ok_or("nothing waiting on the Keystone")?;
                self.release(&flow);
                if let Keystone::Virtual(device) = &mut self.device {
                    device.reject();
                }
                self.device.signer().receive();
                self.note(
                    flow.step(),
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
                if let Some(id) = other.strip_prefix("continue:") {
                    return self.resume(id);
                }
                if let Some(id) = other.strip_prefix("cancel:") {
                    return self.cancel(id);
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
                self.keep_reply();
                return self.save();
            }
        }
        Ok(())
    }

    /// Stores the device's keys from its pairing `response` and mints the starting
    /// notes: the hardware wallet's to its old address, and Alice's to hers.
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
        self.alice.accept_export(&alice().profile().encode())?;
        notes.push(new_note(self.alice.old_address()?, ALICE_STARTING_NOTE)?);
        let positions = self.chain.mint("Starting notes", &notes);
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
                        "{STARTING_NOTES} worth {} at positions {} to {}",
                        zec(self.phone.balance().into()),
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

    /// Builds a key switch of the notes at old addresses and sends it to the device.
    fn begin_key_switch(&mut self) -> Result<(), String> {
        let step = match self.phone.switch_height {
            None => "Key switch",
            Some(_) => "Key switch again",
        };
        let prepared = self.phone.key_switch(&self.chain)?;
        let request = prepared.request();
        self.reserve(step, &prepared, &request)?;
        let facts = vec![
            fact(
                "C",
                short(prepared.tx.kind.commitment().expect("key switch")),
            ),
            fact("Bonsai public key", short(&self.phone.keys()?.public_key)),
            fact("JoinSplits", sizes(&prepared)),
            fact("Moves", positions(&prepared)),
            fact("SigHash", short(&prepared.sighash)),
            self.show(request)?,
        ];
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

    /// Builds a payment to Bob and sends it to the device.
    fn begin_payment(&mut self, step: &str, amount: u64, tamper: bool) -> Result<(), String> {
        let prepared = self.phone.payment(&self.chain, bob(), amount)?;
        self.show_payment(step, amount, prepared, tamper)
    }

    /// Builds one payment to Bob of all that `inputs` hold but the fee, and sends it to
    /// the device.
    fn begin_payment_of_all(
        &mut self,
        step: &str,
        inputs: Vec<phone::OwnedNote>,
    ) -> Result<(), String> {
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
        // A restart ends the attack rather than finishing the payment it starts from.
        if !tamper {
            self.reserve(step, &prepared, &request)?;
        }
        let facts = vec![
            fact(
                "To",
                format!("Bob {}", short(&bob().to_raw_address_bytes())),
            ),
            fact("Amount", zec(amount.into())),
            fact("JoinSplits", sizes(&prepared)),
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
        self.flow = Some(Flow::Approval {
            prepared: Box::new(prepared),
            step: step.into(),
            tamper,
        });
        Ok(())
    }

    /// Saves `prepared` with its `request` before the device sees it. That reserves its
    /// notes, and a restart can pick it up from here.
    fn reserve(&mut self, step: &str, prepared: &Prepared, request: &[u8]) -> Result<(), String> {
        self.phone.waiting.push(Waiting {
            step: step.into(),
            sighash: H32(prepared.sighash),
            expiry_height: prepared.tx.expiry_height,
            positions: prepared.inputs.iter().map(|owned| owned.position).collect(),
            request: request.to_vec(),
            stage: Stage::Asked,
        });
        self.save()
    }

    /// Frees the notes of the transaction that `flow` was for.
    fn release(&mut self, flow: &Flow) {
        if let Some(sighash) = flow.sighash() {
            self.phone.release(sighash);
        }
    }

    /// The saved transaction that's under way with the device. Pairing has none, and
    /// neither does an attack.
    fn asked(&mut self) -> Option<&mut Waiting> {
        let sighash = self.flow.as_ref()?.sighash()?;
        let mut waiting = self.phone.waiting.iter_mut();
        waiting.find(|waiting| waiting.sighash == sighash)
    }

    /// Moves the device's whole reply to its saved transaction, so a restart after the next
    /// save doesn't need the device again.
    fn keep_reply(&mut self) {
        if self.asked().is_none() {
            return;
        }
        let reply = self.device.signer().receive();
        if let (Some(waiting), Some(reply)) = (self.asked(), reply) {
            waiting.stage = Stage::Answered(reply);
        }
    }

    /// The saved transaction whose SigHash is `id` in hex.
    fn saved(&self, id: &str) -> Result<Waiting, String> {
        let mut waiting = self.phone.waiting.iter();
        let found = waiting.find(|waiting| hex::encode(waiting.sighash.0) == id);
        found
            .cloned()
            .ok_or_else(|| "no such transaction is waiting".into())
    }

    /// Picks up the saved transaction `id` where a restart left it: shows the device the
    /// same request, or goes on with the reply it already gave.
    fn resume(&mut self, id: &str) -> Result<(), String> {
        let waiting = self.saved(id)?;
        if let Stage::Finished(_) = waiting.stage {
            self.save()?;
            return self.send_finished();
        }
        let prepared = self.phone.restore(&self.chain, &waiting)?;
        let mut facts = vec![
            fact("Spends", positions(&prepared)),
            fact("SigHash, as before", short(&prepared.sighash)),
            fact("Anchor", prepared.tx.anchor.short()),
        ];
        let answered = matches!(waiting.stage, Stage::Answered(_));
        let text = if answered {
            "Continued with the Keystone's saved reply"
        } else {
            facts.push(self.show(waiting.request)?);
            "Showed the Keystone the saved request again. If it still shows its reply, scan that"
        };
        self.note(&waiting.step, WALLET, text, "info", facts);
        self.flow = Some(Flow::Approval {
            prepared: Box::new(prepared),
            step: waiting.step,
            tamper: false,
        });
        self.clock.resumed = true;
        if answered {
            return self.phone_continue();
        }
        Ok(())
    }

    /// Cancels the saved transaction `id`, unless the node may already have it.
    fn cancel(&mut self, id: &str) -> Result<(), String> {
        let waiting = self.saved(id)?;
        if let Stage::Finished(_) = waiting.stage {
            return Err("this transaction may have been sent, so it can't be cancelled".into());
        }
        self.phone.release(waiting.sighash);
        self.note(
            &waiting.step,
            WALLET,
            "Cancelled the saved request and freed its notes",
            "refused",
            Vec::new(),
        );
        Ok(())
    }

    /// Drops the saved transactions that are too old to be mined, which frees their notes.
    fn drop_expired(&mut self) {
        let height = self.chain.height();
        for waiting in self.phone.waiting.clone() {
            if height <= waiting.expiry_height {
                continue;
            }
            self.phone.release(waiting.sighash);
            self.note(
                &waiting.step,
                WALLET,
                "Expired before it was on chain, so its notes are free again",
                "refused",
                vec![fact(
                    "Last height it could be mined at",
                    waiting.expiry_height.to_string(),
                )],
            );
        }
    }

    /// Sends the finished transactions again, since the app may have closed before the node
    /// got them.
    fn send_finished(&mut self) -> Result<(), String> {
        for waiting in self.phone.waiting.clone() {
            let Stage::Finished(tx) = waiting.stage else {
                continue;
            };
            self.note(
                &waiting.step,
                WALLET,
                "Sent the recorded transaction again",
                "info",
                vec![fact("SigHash, as before", waiting.sighash.short())],
            );
            let _ = self.send(&waiting.step, tx);
            self.save()?;
        }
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
        self.keep_reply();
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
        // If the reply turns out not to fit, the transaction goes back to waiting for one.
        let saved = self
            .asked()
            .map(|waiting| std::mem::replace(&mut waiting.stage, Stage::Asked));
        let bytes = match saved {
            Some(Stage::Answered(reply)) => Some(reply),
            _ => self.device.signer().receive(),
        };
        let bytes = bytes.ok_or("the Keystone hasn't answered")?;
        let flow = self.flow.take().ok_or("nothing waiting on the wallet")?;
        let response = Response::decode(&bytes)?;
        if matches!(response, Response::Rejected) {
            self.release(&flow);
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

    /// Proves what the device's `response` approved and records the finished transaction,
    /// so that whatever happens once it's sent, a restart sends this one again.
    fn finish(
        &mut self,
        step: &str,
        prepared: &Prepared,
        response: Response,
    ) -> Result<Proven, String> {
        let proven = prepared.prove(response, self.circuits)?;
        self.log_proven(step, WALLET, &proven);
        let mut waiting = self.phone.waiting.iter_mut();
        let waiting = waiting.find(|waiting| waiting.sighash.0 == prepared.sighash);
        waiting.ok_or("the transaction wasn't saved")?.stage = Stage::Finished(proven.tx.clone());
        self.save()?;
        Ok(proven)
    }

    /// Sends a recorded transaction, which ends its wait. The node is in this app, so even
    /// its rejection is final and frees the notes.
    fn send(&mut self, step: &str, tx: Transaction) -> Result<Receipt, Rejection> {
        let sighash = H32(tx.sighash());
        let key_switch = tx.kind.commitment().is_some();
        let result = self.submit(step, tx);
        self.phone.release(sighash);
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
        if self.clock.resumed {
            self.switch_millis = None;
            return;
        }
        let mut facts = std::mem::take(&mut self.clock.facts);
        let proofs: Vec<_> = proven.millis.iter().copied().map(millis).collect();
        facts.push(fact("Each proof", proofs.join(", ")));
        facts.push(fact("All proofs", millis(proven.millis.iter().sum())));
        if proven.compile_millis > 0 {
            facts.push(fact(
                "Compiling the wallet's key",
                millis(proven.compile_millis),
            ));
        }
        if let Some(peak) = peak {
            facts.push(fact("Peak app memory up to sending", format!("{peak} MB")));
        }
        let verified = receipt.checks.iter().map(|check| check.millis).sum();
        let total = wallet + verified;
        facts.push(fact(
            "Node verification, with the wallet's key",
            millis(verified),
        ));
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
        let prepared = self.alice.payment(&self.chain, address, LATE_NOTE)?;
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
    /// size, from a note the demo chain gives her for it.
    fn alice_sends_small_notes(&mut self, size: usize) -> Result<(), String> {
        let step = format!("{size}x{size} notes from Alice");
        let address = self.phone.new_address(1)?;
        let funding = SMALL_NOTE * size as u64 + FEE;
        let position = self.chain.mint(
            "Alice's funding",
            &[new_note(self.alice.new_address(0)?, funding)?],
        )[0];
        self.alice.scan(&self.chain);
        let input = self.alice.unspent(false);
        let input = (input.into_iter().find(|owned| owned.position == position))
            .ok_or("Alice can't find her funding note")?;
        let built = phone::build(
            &self.alice.new_fvk()?,
            &self.chain,
            std::slice::from_ref(&input),
            &vec![(address, SMALL_NOTE); size],
        )?;
        let prepared = Prepared::new(&self.chain, vec![built], vec![input], Kind::Payment);
        self.alice_submits(
            &step,
            &format!(
                "Built a payment of {size} × {} to the wallet's second address, from {} the demo chain gave her",
                zec(SMALL_NOTE.into()),
                zec(funding.into())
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
                fact("Spends", positions(&prepared)),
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
    fn log_proven(&mut self, step: &str, actor: &str, proven: &Proven) {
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
        };
        let text = serde_json::to_string(&saved).map_err(|error| error.to_string())?;
        let new = path.with_extension("tmp");
        fs::write(&new, text)
            .and_then(|()| fs::rename(&new, path))
            .map_err(|error| error.to_string())
    }

    /// The whole demo, for the UI.
    pub fn snapshot(&self) -> Value {
        let new_fvk = self.phone.new_fvk().ok();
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
                    "reserved": self.phone.reserved(owned.position),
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
        // The one under way with the device has its own panel.
        let under_way = self.flow.as_ref().and_then(Flow::sighash);
        let waiting = self.phone.waiting.iter();
        let waiting: Vec<Value> = waiting
            .filter(|waiting| Some(waiting.sighash) != under_way)
            .map(|waiting| {
                let stage = match waiting.stage {
                    Stage::Asked => "The Keystone's reply hasn't been scanned.",
                    Stage::Answered(_) => "The Keystone's reply is saved.",
                    Stage::Finished(_) => "It's finished and may have been sent.",
                };
                json!({
                    "id": hex::encode(waiting.sighash.0),
                    "step": waiting.step,
                    "detail": format!(
                        "{stage} SigHash {}, expires after height {}.",
                        waiting.sighash.short(),
                        waiting.expiry_height
                    ),
                    "can_cancel": !matches!(waiting.stage, Stage::Finished(_)),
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
                "old_balance": zec(phone::total(&self.phone.unspent(true)).into()),
                "old_address": address(self.phone.old_address()),
                "new_address": address(self.phone.new_address(0)),
                "public_key": self.phone.keys().ok().map(|keys| short(&keys.public_key)),
                "notes": notes,
                "waiting": waiting,
                "has_late_note": self.phone.notes.iter().any(late),
                "alice_balance": zec(self.alice.balance().into()),
                "old_notes": self.phone.unspent(true).len(),
                "new_notes": self.phone.unspent(false).len(),
                "sizes": PAYMENT_SIZES,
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
                (Some(_), Keystone::Qr(device)) if device.parts().is_empty() => json!("phone"),
                (Some(_), _) => json!("device"),
            },
            "chain": {
                "height": self.chain.height(),
                // Before the pairing mints the first notes, the tree has no root.
                "root": self.chain.anchors.last().map_or("none yet".into(), H32::short),
                "nullifiers": self.chain.nullifiers.len(),
                "leaves": leaves,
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
    for (i, (joinsplit, proof)) in tx.joinsplits.iter().zip(&tx.proofs).enumerate() {
        let size = joinsplit.size();
        let shorts = |items: Vec<String>| items.join(" ");
        facts.push(fact(
            &format!("On chain: JoinSplit {i}"),
            format!(
                "{size}: nullifiers {}, outputs {} with {} × {} B ciphertexts, balance {}, proof {} B",
                shorts(joinsplit.nullifiers.iter().map(H32::short).collect()),
                shorts(joinsplit.outputs.iter().map(|output| output.cmx.short()).collect()),
                size.outputs,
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

#[cfg(test)]
mod tests {
    use super::*;

    /// A key switch takes the 20 largest old notes and leaves the 21st for the next one.
    #[test]
    fn key_switch_takes_at_most_twenty_notes() {
        let mut wallet = Phone::default();
        wallet
            .accept_export(&alice().profile().encode())
            .expect("valid profile");
        let address = wallet.old_address().unwrap();
        let notes: Vec<_> = (1..=21)
            .map(|value| new_note(address, value * FEE).unwrap())
            .collect();
        let mut chain = Chain::default();
        chain.mint("Old notes", &notes);
        wallet.scan(&chain);

        let prepared = wallet.key_switch(&chain).unwrap();
        assert_eq!(prepared.tx.joinsplits.len(), 2);
        assert_eq!(prepared.inputs.len(), 20);
        assert_eq!(phone::total(&prepared.inputs), (2..=21).sum::<u64>() * FEE);
    }

    /// Opens the demo saved in `dir`, as the app does when it starts.
    fn reopen(dir: &Path) -> Demo {
        Demo::open(Some(dir), Signer::Virtual).unwrap()
    }

    /// A demo in a folder of its own, whose wallet also has notes of 5 and 6 ZEC at its new
    /// address, at positions 21 and 22.
    fn demo_with_new_notes(name: &str) -> (PathBuf, Demo) {
        let dir = std::env::temp_dir().join(format!("hw-demo-{name}-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let mut demo = reopen(&dir);
        let address = demo.phone.new_address(0).unwrap();
        let notes = [5, 6].map(|value| new_note(address, value * ZATOSHIS).unwrap());
        assert_eq!(demo.chain.mint("New notes", &notes), [21, 22]);
        demo.phone.scan(&demo.chain);
        (dir, demo)
    }

    /// The positions of the free notes at new addresses, newest first.
    fn free(demo: &Demo) -> Vec<u32> {
        let free = demo.phone.free(false);
        free.iter().map(|owned| owned.position).collect()
    }

    /// The action `name` on the wallet's first waiting transaction.
    fn on_waiting(demo: &Demo, name: &str) -> String {
        format!("{name}:{}", hex::encode(demo.phone.waiting[0].sighash.0))
    }

    /// Across restarts, a second payment can't take the notes of one that waits for the
    /// Keystone. Cancelling or expiring frees them.
    #[test]
    fn a_second_payment_cannot_take_reserved_notes() {
        let (dir, mut demo) = demo_with_new_notes("reserved");
        let balance = demo.phone.balance();
        demo.run("pay_bob_3");
        let first = demo.phone.waiting[0].clone();
        assert_eq!(first.positions, [22]);
        drop(demo);

        let mut demo = reopen(&dir);
        assert!(demo.flow.is_none());
        assert_eq!(demo.phone.waiting[0].sighash, first.sighash);
        assert_eq!(free(&demo), [21]);
        assert_eq!(demo.phone.balance(), balance);
        demo.run("pay_bob_3");
        assert_eq!(demo.phone.waiting[1].positions, [21]);
        drop(demo);

        // Nothing is left for a third one.
        let mut demo = reopen(&dir);
        demo.run("pay_bob_3");
        assert_eq!(demo.log.last().unwrap().outcome, "error");
        assert_eq!(demo.phone.waiting.len(), 2);

        demo.run(&on_waiting(&demo, "cancel"));
        assert_eq!(free(&demo), [22]);

        // The second one's last height passes while the app is closed.
        while demo.chain.height() <= demo.phone.waiting[0].expiry_height {
            demo.chain.mint("Another block", &[]);
        }
        demo.save().unwrap();
        drop(demo);
        let demo = reopen(&dir);
        assert!(demo.phone.waiting.is_empty());
        assert_eq!(free(&demo), [22, 21]);

        // A demo saved before transactions were still opens.
        demo.save().unwrap();
        let path = dir.join(STATE_FILE);
        let mut saved: Value = serde_json::from_str(&fs::read_to_string(&path).unwrap()).unwrap();
        for wallet in ["phone", "alice"] {
            let wallet = saved[wallet].as_object_mut().unwrap();
            wallet.remove("waiting").unwrap();
        }
        fs::write(&path, saved.to_string()).unwrap();
        assert_eq!(free(&reopen(&dir)), [22, 21]);
        fs::remove_dir_all(&dir).unwrap();
    }

    /// The Keystone's saved reply finishes a payment after a restart, against a newer
    /// anchor. A payment that was recorded but not sent goes out as it was.
    #[test]
    fn a_restart_finishes_what_the_keystone_signed() {
        let (dir, mut demo) = demo_with_new_notes("signed");
        demo.run("pay_bob_3");
        demo.run("device_confirm");
        let asked = demo.phone.waiting[0].clone();
        drop(demo);

        let mut demo = reopen(&dir);
        let address = demo.alice.new_address(0).unwrap();
        demo.chain
            .mint("A newer anchor", &[new_note(address, ZATOSHIS).unwrap()]);
        demo.run(&on_waiting(&demo, "continue"));
        let sent = demo.chain.blocks.last().unwrap().tx.clone().unwrap();
        assert_eq!(H32(sent.sighash()), asked.sighash);
        assert_eq!(
            sent.anchor,
            demo.chain.anchors[demo.chain.anchors.len() - 2]
        );
        assert!(demo.phone.waiting.is_empty());
        assert!(!free(&demo).contains(&22));

        demo.run("pay_bob_3");
        demo.run("device_confirm");
        let Some(Flow::Approval { prepared, step, .. }) = demo.flow.take() else {
            panic!("a payment is under way");
        };
        let Stage::Answered(reply) = demo.phone.waiting[0].stage.clone() else {
            panic!("the reply is saved");
        };
        let response = Response::decode(&reply).unwrap();
        let recorded = demo.finish(&step, &prepared, response).unwrap().tx;
        // It may have been sent for all the wallet knows, so it can't be cancelled.
        demo.run(&on_waiting(&demo, "cancel"));
        assert_eq!(demo.phone.waiting.len(), 1);
        let height = demo.chain.height();
        drop(demo);

        // Reopening sends it once, and the next time there's nothing left to send.
        for _ in 0..2 {
            let demo = reopen(&dir);
            assert_eq!(demo.chain.height(), height + 1);
            let sent = demo.chain.blocks.last().unwrap().tx.as_ref().unwrap();
            assert_eq!(sent.encode(), recorded.encode());
            assert!(demo.phone.waiting.is_empty());
            assert!((prepared.inputs.iter()).all(|input| {
                let mut notes = demo.phone.notes.iter();
                notes.any(|owned| owned.position == input.position && owned.spent)
            }));
        }
        fs::remove_dir_all(&dir).unwrap();
    }
}
