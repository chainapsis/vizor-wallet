//! What the wallet talks to a hardware wallet through, and the virtual Keystone, which
//! answers in this process with the same [`Device`] that a software wallet approves with.

use std::time::Instant;

use key_switch::{
    circuits::Circuits,
    device::{Device, Row},
    wire::Response,
};
use serde::Serialize;
use zpq_blake2_144::PUBLIC_KEY_BYTES;

/// A hardware wallet, reached only through QR payloads.
pub trait HardwareSigner {
    /// Shows the device a request. The device reviews it on its own screen.
    fn send(&mut self, request: Vec<u8>) -> Result<(), String>;
    /// The device's response once its user has decided, or `None` while it waits.
    fn receive(&mut self) -> Option<Vec<u8>>;
}

/// What the virtual Keystone shows before its user confirms.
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

/// A request waiting on the user.
struct Inbox {
    request: Vec<u8>,
    review: Review,
}

/// A [`Device`] behind [`HardwareSigner`], whose user confirms or rejects in the
/// demo's UI.
pub struct VirtualKeystone {
    name: String,
    device: Device,
    inbox: Option<Inbox>,
    outbox: Option<Vec<u8>>,
}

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
        self.device.profile().public_key()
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

impl HardwareSigner for VirtualKeystone {
    fn send(&mut self, request: Vec<u8>) -> Result<(), String> {
        let request_bytes = request.len();
        let review = match self.device.profile().check(&request) {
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
