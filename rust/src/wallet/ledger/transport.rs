use hidapi::{HidApi, HidDevice};

#[cfg(debug_assertions)]
use std::{
    env,
    io::{Read, Write},
    net::{IpAddr, SocketAddr, TcpStream},
};

#[cfg(debug_assertions)]
use serde_json::{json, Value};
#[cfg(debug_assertions)]
use url::{Host, Url};

use super::{
    apdu::{decode_ufvk_chunks, map_status_word, ufvk_commands, ApduCommand, ZCASH_CLA},
    serializer::{packet_p1, packet_p2, CommandPackets, MAX_PACKET_SIZE},
    OperationContext,
};

/// Leads USB HID failures, so callers treat them as a lost connection
/// without reading free-form text.
const TRANSPORT_PREFIX: &str = "ledger_transport: ";

fn hid_transport_error(message: String) -> String {
    format!("{TRANSPORT_PREFIX}{message}")
}

fn hid_connection_error(message: &str) -> String {
    if cfg!(target_os = "linux") {
        format!("ledger_linux_usb_access: {message} Check the Ledger udev rules and reconnect the device.")
    } else {
        hid_transport_error(message.to_string())
    }
}

const BOLOS_CLA: u8 = 0xb0;
const GET_APP_AND_VERSION: u8 = 0x01;
const OPEN_APP: u8 = 0xd8;
const CLOSE_APP: u8 = 0xa7;
const RESPONSE_OK: u16 = 0x9000;
const LEDGER_VID: u16 = 0x2c97;
const LEDGER_USAGE_PAGE: u16 = 0xffa0;
const LEDGER_CHANNEL: u16 = 0x0101;
const LEDGER_TAG: u8 = 0x05;
const HID_WRITE_SIZE: usize = 65;
const HID_READ_SIZE: usize = 64;
const HID_POLL_MILLIS: u64 = 100;
const REVIEW_BUSY_STATUS: u16 = 0x6901;
const REVIEW_BUSY_MAX_ATTEMPTS: usize = 3;
const REVIEW_BUSY_RETRY_DELAY: std::time::Duration = std::time::Duration::from_millis(200);

/// Ledger USB product IDs encode the model in the high byte (MMII).
/// Match the legacy IDs first, as in @ledgerhq/devices identifyUSBProductId.
/// Only called after the Ledger VID and signing HID interface are selected.
fn usb_device_model(product_id: u16) -> Option<&'static str> {
    let model = match product_id {
        0x0000 => 0x00,
        0x0001 => 0x10,
        0x0004 => 0x40,
        0x0005 => 0x50,
        0x0006 => 0x60,
        0x0007 => 0x70,
        0x0008 => 0x80,
        _ => product_id >> 8,
    };
    match model {
        0x00 => Some("blue"),
        0x10 => Some("nanoS"),
        0x40 => Some("nanoX"),
        0x50 => Some("nanoSPlus"),
        0x60 => Some("stax"),
        0x70 => Some("flex"),
        0x80 => Some("nanoGen5"),
        _ => None,
    }
}

#[cfg(debug_assertions)]
const SPECULOS_UFVK_API_URL: &str = "VIZOR_LEDGER_SPECULOS_UFVK_API_URL";
#[cfg(debug_assertions)]
const SPECULOS_SIGNING_API_URL: &str = "VIZOR_LEDGER_SPECULOS_SIGNING_API_URL";
#[cfg(debug_assertions)]
const SPECULOS_IO_POLL_MILLIS: u64 = 100;
#[cfg(debug_assertions)]
const SPECULOS_MAX_RESPONSE_BYTES: usize = 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct RunningDeviceApp {
    pub name: String,
    pub version: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct TransparentSignature {
    /// DER-encoded ECDSA signature. Ledger uses the low bit of the DER sequence
    /// tag to return the public-key parity, so callers must clear that bit before
    /// parsing the DER value.
    pub signature: Vec<u8>,
    pub sighash_type: u8,
}

enum Backend {
    Hid(HidDevice),
    #[cfg(debug_assertions)]
    Speculos(SpeculosClient),
}

#[derive(Clone, Copy)]
enum TransportPurpose {
    Device,
    Ufvk,
    Signing,
}

pub(super) struct LedgerTransport {
    backend: Backend,
    operation: OperationContext,
    device_model: Option<&'static str>,
}

// Only continuations follow approval. Give each page its own deadline
// without extending the operation or shortening a human review.
fn response_context(
    mut operation: OperationContext,
    command: &ApduCommand,
    now: std::time::Instant,
) -> OperationContext {
    use super::apdu::{GET_VK, GET_VK_CONTINUE};
    let continuation = command.ins == GET_VK && command.p1 == GET_VK_CONTINUE;
    #[cfg(feature = "bonsai-hardware")]
    let continuation = continuation
        || matches!(
            command.ins,
            super::bonsai::INS_BONSAI_TOP_LEAVES | super::bonsai::INS_BONSAI_KEY
        );
    if command.cla == ZCASH_CLA && continuation {
        operation.deadline = operation
            .deadline
            .min(now + std::time::Duration::from_secs(15));
    }
    operation
}

impl LedgerTransport {
    /// The operation this transport runs under, with the deadline its signatures
    /// have extended.
    #[cfg(feature = "bonsai-hardware")]
    pub(super) fn operation(&self) -> OperationContext {
        self.operation
    }

    pub(super) fn connect(operation: OperationContext) -> Result<Self, String> {
        Self::connect_for(operation, TransportPurpose::Device)
    }

    pub(super) fn connect_ufvk(operation: OperationContext) -> Result<Self, String> {
        Self::connect_for(operation, TransportPurpose::Ufvk)
    }

    pub(super) fn connect_signing(operation: OperationContext) -> Result<Self, String> {
        Self::connect_for(operation, TransportPurpose::Signing)
    }

    fn connect_for(operation: OperationContext, purpose: TransportPurpose) -> Result<Self, String> {
        operation.check()?;
        #[cfg(debug_assertions)]
        if let Some(client) = SpeculosClient::from_environment(purpose)? {
            operation.check()?;
            return Ok(Self {
                backend: Backend::Speculos(client),
                operation,
                device_model: None,
            });
        }
        #[cfg(not(debug_assertions))]
        let _ = purpose;

        let hid = HidApi::new()
            .map_err(|e| hid_transport_error(format!("Initialize Ledger HID: {e}")))?;
        let device_info = hid
            .device_list()
            .find(|device| {
                device.vendor_id() == LEDGER_VID && device.usage_page() == LEDGER_USAGE_PAGE
            })
            .ok_or_else(|| {
                hid_connection_error("No Ledger device found. Connect and unlock your Ledger.")
            })?;
        let device_model = usb_device_model(device_info.product_id());
        let device = device_info
            .open_device(&hid)
            .map_err(|e| hid_connection_error(&format!("Open Ledger HID device: {e}")))?;
        operation.check()?;
        Ok(Self {
            backend: Backend::Hid(device),
            operation,
            device_model,
        })
    }

    pub(super) fn device_model(&self) -> Option<&'static str> {
        self.device_model
    }

    pub(super) fn current_app(&self) -> Result<RunningDeviceApp, String> {
        let data = self.exchange_with_cla(BOLOS_CLA, GET_APP_AND_VERSION, 0, 0, Vec::new())?;
        decode_app_and_version_response(&data)
    }

    pub(super) fn open_app(&self, name: &str) -> Result<(), String> {
        if !name.is_ascii() || name.is_empty() {
            return Err("Ledger app name must be non-empty ASCII".into());
        }
        self.exchange_allowing_disconnect(ZCASH_CLA, OPEN_APP, name.as_bytes().to_vec())?;
        Ok(())
    }

    pub(super) fn close_app(&self) -> Result<(), String> {
        self.exchange_allowing_disconnect(BOLOS_CLA, CLOSE_APP, Vec::new())?;
        Ok(())
    }

    /// Keep the caller's USB lease until the unfinished export has been
    /// interrupted. An unplugged device recovers on its own idle timer.
    pub(super) fn run_export<T>(
        mut self,
        export: impl FnOnce(&Self) -> Result<T, String>,
    ) -> Result<T, String> {
        let result = export(&self);
        if result.is_err() {
            // Cancellation invalidated the original context. Bound the
            // GET_VERSION cleanup independently and preserve the first error.
            self.operation = OperationContext {
                generation: u64::MAX,
                deadline: std::time::Instant::now() + std::time::Duration::from_millis(500),
            };
            let _ = self.exchange(0xc4, 0, 0, Vec::new());
        }
        result
    }

    pub(super) fn verify_account(
        &self,
        account_key: &super::device_account::DeviceAccountKey,
    ) -> Result<(), String> {
        let command = account_key.request()?;
        let response = self.exchange(command.ins, command.p1, command.p2, command.data)?;
        account_key.verify(&response)
    }

    pub(super) fn ufvk(&self, account_index: u32, coin_type: u32) -> Result<String, String> {
        let (first, continuation) = ufvk_commands(account_index, coin_type)?;
        let mut chunks = vec![self.exchange(first.ins, first.p1, first.p2, first.data)?];
        let expected_len = chunks[0]
            .get(..2)
            .map(|prefix| 2 + u16::from_be_bytes([prefix[0], prefix[1]]) as usize)
            .ok_or_else(|| "Ledger UFVK response is missing its length prefix".to_string())?;
        if expected_len > super::apdu::UFVK_RESPONSE_LIMIT {
            return Err("Invalid Ledger viewing key length".into());
        }
        while chunks.iter().map(Vec::len).sum::<usize>() < expected_len {
            if chunks.last().is_some_and(Vec::is_empty) {
                return Err("Empty Ledger viewing key continuation".into());
            }
            chunks.push(self.exchange(
                continuation.ins,
                continuation.p1,
                continuation.p2,
                continuation.data.clone(),
            )?);
        }
        decode_ufvk_chunks(&chunks)
    }

    pub(super) fn send_pczt_with_progress(
        &self,
        commands: &[CommandPackets],
        progress: &dyn Fn(&str, Option<&str>),
    ) -> Result<(), String> {
        progress("sending", self.device_model);
        for command in commands {
            let total = command.packets.len();
            if total == 0 {
                return Err("Ledger PCZT command has no packets".into());
            }
            for (index, packet) in command.packets.iter().enumerate() {
                // The response to the final bundle packet can wait for user review.
                // Emit before exchange, not after its approval-bearing response.
                if command.finishes_pczt && index + 1 == total {
                    progress("reviewing", self.device_model);
                }
                self.exchange_response(
                    ZCASH_CLA,
                    command.instruction,
                    packet_p1(index, total),
                    packet_p2(index, total, command.finishes_pczt),
                    packet.clone(),
                )
                .and_then(|response| {
                    if command.instruction == 0x58 && response.status == 0x6a80 {
                        progress("ironwoodDataRejected", self.device_model);
                    }
                    response.into_data()
                })
                .map_err(|error| {
                    format!(
                        "Ledger PCZT APDU {:#04x} packet {}/{} failed: {error}",
                        command.instruction,
                        index + 1,
                        total
                    )
                })?;
            }
        }
        Ok(())
    }

    pub(super) fn sign_action(
        &self,
        instruction: u8,
        action_index: usize,
    ) -> Result<[u8; 64], String> {
        let action_index =
            u8::try_from(action_index).map_err(|_| "Ledger action index exceeds the APDU range")?;
        let response = self.exchange(instruction, 0, action_index, Vec::new())?;
        let signature: [u8; 64] = response.try_into().map_err(|response: Vec<u8>| {
            format!(
                "Ledger returned a {}-byte spend authorization signature; expected 64",
                response.len()
            )
        })?;
        if signature.iter().all(|byte| *byte == 0) {
            return Err("Ledger returned an all-zero spend authorization signature".into());
        }
        Ok(signature)
    }

    pub(super) fn sign_transparent_input(
        &self,
        input_index: usize,
    ) -> Result<TransparentSignature, String> {
        let input_index =
            u8::try_from(input_index).map_err(|_| "Ledger input index exceeds the APDU range")?;
        let response = self.exchange(0x55, 0, input_index, Vec::new())?;
        decode_transparent_signature_response(response)
    }

    fn exchange(&self, ins: u8, p1: u8, p2: u8, data: Vec<u8>) -> Result<Vec<u8>, String> {
        self.exchange_with_cla(ZCASH_CLA, ins, p1, p2, data)
    }

    fn exchange_with_cla(
        &self,
        cla: u8,
        ins: u8,
        p1: u8,
        p2: u8,
        data: Vec<u8>,
    ) -> Result<Vec<u8>, String> {
        self.exchange_response(cla, ins, p1, p2, data)?.into_data()
    }

    fn exchange_response(
        &self,
        cla: u8,
        ins: u8,
        p1: u8,
        p2: u8,
        data: Vec<u8>,
    ) -> Result<ApduResponse, String> {
        let command = build_command(cla, ins, p1, p2, data)?;
        retry_review_busy(
            || self.exchange_hid(&command),
            |response| response.status,
            || {
                self.operation.check()?;
                std::thread::sleep(REVIEW_BUSY_RETRY_DELAY);
                self.operation.check()
            },
        )
    }

    /// App transitions may detach HID before the status word reaches the host.
    /// Once the request is fully written, a missing read is treated as an
    /// indeterminate transition and the caller must reconnect and verify the
    /// running app before continuing.
    fn exchange_allowing_disconnect(&self, cla: u8, ins: u8, data: Vec<u8>) -> Result<(), String> {
        let command = build_command(cla, ins, 0, 0, data)?;
        let response = match &self.backend {
            Backend::Hid(_) => {
                self.operation.check()?;
                self.write_apdu(&encode_command(&command))?;
                let answer = match self.read_apdu(self.operation) {
                    Ok(answer) => answer,
                    Err(_) => return Ok(()),
                };
                decode_response(answer)
                    .ok_or("Ledger HID response was too short to contain a status word")?
            }
            #[cfg(debug_assertions)]
            Backend::Speculos(_) => self.exchange_hid(&command)?,
        };
        if response.status != RESPONSE_OK {
            return Err(map_status_word(response.status));
        }
        Ok(())
    }

    fn exchange_hid(&self, command: &ApduCommand) -> Result<ApduResponse, String> {
        self.operation.check()?;
        let response = response_context(self.operation, command, std::time::Instant::now());
        let answer = match &self.backend {
            Backend::Hid(_) => {
                self.write_apdu(&encode_command(command))?;
                self.read_apdu(response)?
            }
            #[cfg(debug_assertions)]
            Backend::Speculos(client) => {
                client.exchange_apdu(&encode_command(command), response)?
            }
        };
        decode_response(answer)
            .ok_or_else(|| "Ledger response was too short to contain a status word".into())
    }

    fn write_apdu(&self, command: &[u8]) -> Result<(), String> {
        let mut framed = Vec::with_capacity(command.len() + 2);
        framed.extend_from_slice(&(command.len() as u16).to_be_bytes());
        framed.extend_from_slice(command);

        for (sequence, chunk) in framed.chunks(HID_WRITE_SIZE - 6).enumerate() {
            self.operation.check()?;
            let sequence = u16::try_from(sequence)
                .map_err(|_| "Ledger HID request requires too many packets")?;
            let mut packet = [0u8; HID_WRITE_SIZE];
            packet[1..3].copy_from_slice(&LEDGER_CHANNEL.to_be_bytes());
            packet[3] = LEDGER_TAG;
            packet[4..6].copy_from_slice(&sequence.to_be_bytes());
            packet[6..6 + chunk.len()].copy_from_slice(chunk);

            let device = match &self.backend {
                Backend::Hid(device) => device,
                #[cfg(debug_assertions)]
                Backend::Speculos(_) => {
                    return Err("Internal error: attempted HID write through Speculos".into())
                }
            };
            let written = device
                .write(&packet)
                .map_err(|e| hid_transport_error(format!("Write Ledger HID packet: {e}")))?;
            if written != packet.len() {
                return Err(
                    "Ledger HID request was only partially written; reconnect and retry".into(),
                );
            }
        }
        Ok(())
    }

    fn read_apdu(&self, operation: OperationContext) -> Result<Vec<u8>, String> {
        let mut answer = Vec::new();
        let mut expected_len = None;
        let mut expected_sequence = 0u16;

        loop {
            operation.check()?;
            let poll_millis = operation
                .remaining()
                .min(std::time::Duration::from_millis(HID_POLL_MILLIS))
                .as_millis()
                .max(1) as i32;
            let mut packet = [0u8; HID_READ_SIZE];
            let device = match &self.backend {
                Backend::Hid(device) => device,
                #[cfg(debug_assertions)]
                Backend::Speculos(_) => {
                    return Err("Internal error: attempted HID read through Speculos".into())
                }
            };
            let read = device
                .read_timeout(&mut packet, poll_millis)
                .map_err(|e| hid_transport_error(format!("Read Ledger HID packet: {e}")))?;
            if read == 0 {
                continue;
            }
            if read < 5 || (expected_sequence == 0 && read < 7) {
                return Err("Ledger HID response had an incomplete header".into());
            }
            if u16::from_be_bytes([packet[0], packet[1]]) != LEDGER_CHANNEL {
                return Err("Ledger HID response used an unexpected channel".into());
            }
            if packet[2] != LEDGER_TAG {
                return Err("Ledger HID response used an unexpected tag".into());
            }
            if u16::from_be_bytes([packet[3], packet[4]]) != expected_sequence {
                return Err("Ledger HID response packets arrived out of sequence".into());
            }

            let payload_start = if expected_sequence == 0 {
                let length = u16::from_be_bytes([packet[5], packet[6]]) as usize;
                expected_len = Some(length);
                7
            } else {
                5
            };
            let expected_len = expected_len.expect("first Ledger HID frame sets response length");
            let missing = expected_len.saturating_sub(answer.len());
            let available = read.saturating_sub(payload_start);
            let take = missing.min(available);
            answer.extend_from_slice(&packet[payload_start..payload_start + take]);

            if answer.len() == expected_len {
                return Ok(answer);
            }
            if take == 0 {
                return Err("Ledger HID response packet contained no payload".into());
            }
            expected_sequence = expected_sequence
                .checked_add(1)
                .ok_or_else(|| "Ledger HID response requires too many packets".to_string())?;
        }
    }
}

#[cfg(feature = "bonsai-hardware")]
impl super::bonsai::Device for LedgerTransport {
    fn signature_received(&mut self) -> Result<(), String> {
        self.operation
            .refresh_after_signature(std::time::Instant::now())
    }

    fn exchange(&self, ins: u8, p1: u8, p2: u8, data: Vec<u8>) -> Result<Vec<u8>, String> {
        LedgerTransport::exchange(self, ins, p1, p2, data)
    }
}

/// SDK 1.37.0 can return 0x6901 before the Zcash app receives the first
/// display APDU. Replaying only that rejected APDU is therefore safe.
fn retry_review_busy<T>(
    mut exchange: impl FnMut() -> Result<T, String>,
    status: impl Fn(&T) -> u16,
    mut wait: impl FnMut() -> Result<(), String>,
) -> Result<T, String> {
    for attempt in 0..REVIEW_BUSY_MAX_ATTEMPTS {
        let response = exchange()?;
        if status(&response) != REVIEW_BUSY_STATUS || attempt + 1 == REVIEW_BUSY_MAX_ATTEMPTS {
            return Ok(response);
        }
        wait()?;
    }
    unreachable!("the bounded Ledger review retry loop always returns")
}

#[cfg(debug_assertions)]
#[derive(Debug)]
struct SpeculosClient {
    address: SocketAddr,
    host_header: String,
}

#[cfg(debug_assertions)]
impl SpeculosClient {
    fn from_environment(purpose: TransportPurpose) -> Result<Option<Self>, String> {
        let ufvk_url = env::var_os(SPECULOS_UFVK_API_URL)
            .map(|value| {
                value
                    .into_string()
                    .map_err(|_| format!("{SPECULOS_UFVK_API_URL} must be valid Unicode"))
            })
            .transpose()?;
        let signing_url = env::var_os(SPECULOS_SIGNING_API_URL)
            .map(|value| {
                value
                    .into_string()
                    .map_err(|_| format!("{SPECULOS_SIGNING_API_URL} must be valid Unicode"))
            })
            .transpose()?;
        Self::from_config(purpose, ufvk_url.as_deref(), signing_url.as_deref())
    }

    fn from_config(
        purpose: TransportPurpose,
        ufvk_url: Option<&str>,
        signing_url: Option<&str>,
    ) -> Result<Option<Self>, String> {
        if ufvk_url.is_none() && signing_url.is_none() {
            return Ok(None);
        }
        let missing_config = || {
            format!(
                "Speculos E2E transport requires both {SPECULOS_UFVK_API_URL} and {SPECULOS_SIGNING_API_URL}"
            )
        };
        let ufvk = Self::new(ufvk_url.ok_or_else(missing_config)?, SPECULOS_UFVK_API_URL)?;
        let signing = Self::new(
            signing_url.ok_or_else(missing_config)?,
            SPECULOS_SIGNING_API_URL,
        )?;

        Ok(Some(match purpose {
            TransportPurpose::Device | TransportPurpose::Ufvk => ufvk,
            TransportPurpose::Signing => signing,
        }))
    }

    fn new(api_url: &str, variable: &str) -> Result<Self, String> {
        let url = Url::parse(api_url)
            .map_err(|error| format!("Invalid {variable} Speculos API URL: {error}"))?;
        if url.scheme() != "http" {
            return Err(format!("{variable} must use plain http for local Speculos"));
        }
        if !url.username().is_empty() || url.password().is_some() {
            return Err(format!("{variable} must not contain credentials"));
        }
        if url.path() != "/" || url.query().is_some() || url.fragment().is_some() {
            return Err(format!(
                "{variable} must contain only an origin, for example http://127.0.0.1:5000"
            ));
        }
        let ip = match url.host() {
            Some(Host::Ipv4(ip)) => IpAddr::V4(ip),
            Some(Host::Ipv6(ip)) => IpAddr::V6(ip),
            Some(Host::Domain(_)) => {
                return Err(format!(
                    "{variable} must use an explicit loopback IP address, not a hostname"
                ))
            }
            None => return Err(format!("{variable} is missing a host")),
        };
        if !ip.is_loopback() {
            return Err(format!("{variable} must use a loopback IP address"));
        }
        let port = url
            .port()
            .ok_or_else(|| format!("{variable} must include an explicit port"))?;
        Ok(Self {
            address: SocketAddr::new(ip, port),
            host_header: match ip {
                IpAddr::V4(_) => format!("{ip}:{port}"),
                IpAddr::V6(_) => format!("[{ip}]:{port}"),
            },
        })
    }

    fn exchange_apdu(
        &self,
        command: &[u8],
        operation: OperationContext,
    ) -> Result<Vec<u8>, String> {
        operation.check()?;
        let timeout = operation
            .remaining()
            .min(std::time::Duration::from_millis(SPECULOS_IO_POLL_MILLIS));
        if timeout.is_zero() {
            operation.check()?;
            return Err("Ledger operation timed out".into());
        }
        let mut stream = TcpStream::connect_timeout(&self.address, timeout)
            .map_err(|error| format!("Connect to Speculos API: {error}"))?;
        stream
            .set_read_timeout(Some(timeout))
            .map_err(|error| format!("Set Speculos read timeout: {error}"))?;
        stream
            .set_write_timeout(Some(timeout))
            .map_err(|error| format!("Set Speculos write timeout: {error}"))?;

        let body = json!({ "data": hex::encode(command) }).to_string();
        let request = format!(
            "POST /apdu HTTP/1.1\r\nHost: {}\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
            self.host_header,
            body.len(),
            body
        );
        stream
            .write_all(request.as_bytes())
            .map_err(|error| format!("Write Speculos APDU request: {error}"))?;

        let mut response = Vec::new();
        let mut buffer = [0u8; 4096];
        loop {
            operation.check()?;
            match stream.read(&mut buffer) {
                Ok(0) => break,
                Ok(read) => {
                    if response.len().saturating_add(read) > SPECULOS_MAX_RESPONSE_BYTES {
                        return Err("Speculos API response exceeded 1 MiB".into());
                    }
                    response.extend_from_slice(&buffer[..read]);
                }
                Err(error)
                    if matches!(
                        error.kind(),
                        std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                    ) =>
                {
                    continue;
                }
                Err(error) => return Err(format!("Read Speculos APDU response: {error}")),
            }
        }
        operation.check()?;

        let body = decode_http_response(&response)?;
        let json: Value = serde_json::from_slice(&body)
            .map_err(|error| format!("Decode Speculos APDU JSON response: {error}"))?;
        let data = json
            .get("data")
            .and_then(Value::as_str)
            .ok_or("Speculos /apdu response is missing string field 'data'")?;
        hex::decode(data).map_err(|error| format!("Decode Speculos APDU response: {error}"))
    }
}

#[cfg(debug_assertions)]
fn decode_http_response(response: &[u8]) -> Result<Vec<u8>, String> {
    if response.len() > SPECULOS_MAX_RESPONSE_BYTES {
        return Err("Speculos API response exceeded 1 MiB".into());
    }
    let header_end = response
        .windows(4)
        .position(|window| window == b"\r\n\r\n")
        .ok_or("Speculos HTTP response is missing a header terminator")?;
    let headers = std::str::from_utf8(&response[..header_end])
        .map_err(|_| "Speculos HTTP response headers are not UTF-8")?;
    let status = headers
        .lines()
        .next()
        .and_then(|line| line.split_whitespace().nth(1))
        .and_then(|status| status.parse::<u16>().ok())
        .ok_or("Speculos HTTP response has an invalid status line")?;
    let body = &response[header_end + 4..];
    if !(200..300).contains(&status) {
        return Err(format!(
            "Speculos API returned HTTP {status}: {}",
            String::from_utf8_lossy(body)
        ));
    }
    let transfer_encoding = headers.lines().skip(1).find_map(|line| {
        line.split_once(':').and_then(|(name, value)| {
            name.eq_ignore_ascii_case("transfer-encoding")
                .then(|| value.trim())
        })
    });
    let content_length = headers.lines().skip(1).find_map(|line| {
        line.split_once(':').and_then(|(name, value)| {
            name.eq_ignore_ascii_case("content-length")
                .then(|| value.trim().parse::<usize>())
        })
    });
    if transfer_encoding.is_some() && content_length.is_some() {
        return Err(
            "Speculos HTTP response must not combine Transfer-Encoding and Content-Length".into(),
        );
    }
    if let Some(encoding) = transfer_encoding {
        let encodings = encoding.split(',').map(str::trim).collect::<Vec<_>>();
        if encodings.len() != 1 || !encodings[0].eq_ignore_ascii_case("chunked") {
            return Err("Speculos API returned an unsupported transfer encoding".into());
        }
        return decode_chunked_body(body);
    }
    if let Some(length) = content_length {
        let length = length.map_err(|_| "Speculos HTTP Content-Length is invalid")?;
        if body.len() != length {
            return Err(format!(
                "Speculos HTTP body length {} does not match Content-Length {length}",
                body.len()
            ));
        }
    }
    Ok(body.to_vec())
}

#[cfg(debug_assertions)]
fn decode_chunked_body(body: &[u8]) -> Result<Vec<u8>, String> {
    let mut cursor = 0usize;
    let mut decoded = Vec::new();
    loop {
        let line_end = find_crlf(body, cursor)
            .ok_or("Speculos chunked response is missing a chunk-size terminator")?;
        let size_line = std::str::from_utf8(&body[cursor..line_end])
            .map_err(|_| "Speculos chunk size is not UTF-8")?;
        let size_text = size_line
            .split_once(';')
            .map_or(size_line, |(size, _)| size)
            .trim();
        if size_text.is_empty() {
            return Err("Speculos chunked response has an empty chunk size".into());
        }
        let size = usize::from_str_radix(size_text, 16)
            .map_err(|_| "Speculos chunk size is not hexadecimal")?;
        cursor = line_end + 2;

        if size == 0 {
            loop {
                let trailer_end = find_crlf(body, cursor)
                    .ok_or("Speculos chunked response has incomplete trailers")?;
                if trailer_end == cursor {
                    cursor += 2;
                    if cursor != body.len() {
                        return Err("Speculos chunked response has bytes after its trailers".into());
                    }
                    return Ok(decoded);
                }
                cursor = trailer_end + 2;
            }
        }

        let chunk_end = cursor
            .checked_add(size)
            .ok_or("Speculos chunk size overflowed")?;
        let terminator_end = chunk_end
            .checked_add(2)
            .ok_or("Speculos chunk terminator overflowed")?;
        let chunk = body
            .get(cursor..chunk_end)
            .ok_or("Speculos chunked response ended mid-chunk")?;
        if body.get(chunk_end..terminator_end) != Some(b"\r\n") {
            return Err("Speculos chunked response has an invalid chunk terminator".into());
        }
        if decoded.len().saturating_add(chunk.len()) > SPECULOS_MAX_RESPONSE_BYTES {
            return Err("Decoded Speculos API response exceeded 1 MiB".into());
        }
        decoded.extend_from_slice(chunk);
        cursor = terminator_end;
    }
}

#[cfg(debug_assertions)]
fn find_crlf(bytes: &[u8], start: usize) -> Option<usize> {
    bytes
        .get(start..)?
        .windows(2)
        .position(|window| window == b"\r\n")
        .map(|offset| start + offset)
}

struct ApduResponse {
    data: Vec<u8>,
    status: u16,
}

impl ApduResponse {
    fn into_data(self) -> Result<Vec<u8>, String> {
        if self.status == RESPONSE_OK {
            Ok(self.data)
        } else {
            Err(map_status_word(self.status))
        }
    }
}

fn encode_command(command: &ApduCommand) -> Vec<u8> {
    let mut bytes = vec![
        command.cla,
        command.ins,
        command.p1,
        command.p2,
        command.data.len() as u8,
    ];
    bytes.extend_from_slice(&command.data);
    bytes
}

fn decode_response(mut bytes: Vec<u8>) -> Option<ApduResponse> {
    let status_offset = bytes.len().checked_sub(2)?;
    let status = u16::from_be_bytes([bytes[status_offset], bytes[status_offset + 1]]);
    bytes.truncate(status_offset);
    Some(ApduResponse {
        data: bytes,
        status,
    })
}

fn build_command(cla: u8, ins: u8, p1: u8, p2: u8, data: Vec<u8>) -> Result<ApduCommand, String> {
    if data.len() > MAX_PACKET_SIZE {
        return Err(format!(
            "Ledger APDU payload exceeds 255 bytes: {}",
            data.len()
        ));
    }
    Ok(ApduCommand {
        cla,
        ins,
        p1,
        p2,
        data,
    })
}

fn decode_transparent_signature_response(
    response: Vec<u8>,
) -> Result<TransparentSignature, String> {
    // A secp256k1 DER signature is at most 72 bytes; Ledger appends one
    // sighash-type byte. The lower bound rejects empty/truncated DER values.
    if !(9..=73).contains(&response.len()) {
        return Err(format!(
            "Ledger returned a {}-byte transparent signature; expected DER plus sighash type",
            response.len()
        ));
    }

    let (signature, sighash_type) = response.split_at(response.len() - 1);
    if signature[0] & 0xfe != 0x30 {
        return Err("Ledger transparent signature has an invalid DER sequence tag".into());
    }
    if signature[1] as usize + 2 != signature.len() {
        return Err("Ledger transparent signature has an invalid DER length".into());
    }

    Ok(TransparentSignature {
        signature: signature.to_vec(),
        sighash_type: sighash_type[0],
    })
}

fn decode_app_and_version_response(response: &[u8]) -> Result<RunningDeviceApp, String> {
    let mut cursor = 0usize;
    let format = take_byte(response, &mut cursor, "format")?;
    if format != 1 {
        return Err(format!(
            "Ledger returned unsupported app-info format {format}"
        ));
    }

    let name = take_length_prefixed_string(response, &mut cursor, "app name")?;
    let version = take_length_prefixed_string(response, &mut cursor, "app version")?;

    if cursor < response.len() {
        let flags_len = take_byte(response, &mut cursor, "flags length")? as usize;
        let flags_end = cursor
            .checked_add(flags_len)
            .ok_or_else(|| "Ledger app-info flags length overflowed".to_string())?;
        if flags_end != response.len() {
            return Err("Ledger app-info response has malformed flags".into());
        }
    }

    Ok(RunningDeviceApp { name, version })
}

fn take_byte(response: &[u8], cursor: &mut usize, field: &str) -> Result<u8, String> {
    let value = response
        .get(*cursor)
        .copied()
        .ok_or_else(|| format!("Ledger app-info response is missing {field}"))?;
    *cursor += 1;
    Ok(value)
}

fn take_length_prefixed_string(
    response: &[u8],
    cursor: &mut usize,
    field: &str,
) -> Result<String, String> {
    let length = take_byte(response, cursor, &format!("{field} length"))? as usize;
    let end = cursor
        .checked_add(length)
        .ok_or_else(|| format!("Ledger {field} length overflowed"))?;
    let bytes = response
        .get(*cursor..end)
        .ok_or_else(|| format!("Ledger app-info response truncated {field}"))?;
    *cursor = end;
    std::str::from_utf8(bytes)
        .map(str::to_owned)
        .map_err(|_| format!("Ledger {field} is not valid UTF-8"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_export_pages_shorten_the_response_deadline() {
        use std::time::{Duration, Instant};
        let now = Instant::now();
        let operation = OperationContext {
            generation: 42,
            deadline: now + Duration::from_secs(300),
        };
        let (first, next) = ufvk_commands(0, 1).unwrap();
        assert_eq!(
            response_context(operation, &first, now).deadline,
            operation.deadline
        );
        let page = response_context(operation, &next, now);
        assert_eq!(page.generation, 42);
        assert_eq!(page.deadline, now + Duration::from_secs(15));
        assert!(page.check_at(page.deadline).is_err());
        assert_eq!(
            response_context(page, &next, now + Duration::from_secs(1)).deadline,
            page.deadline
        );
        #[cfg(feature = "bonsai-hardware")]
        for ins in [0x60, 0x61, 0x62] {
            let cmd = build_command(ZCASH_CLA, ins, 0, 0, vec![]).unwrap();
            assert_eq!(
                response_context(operation, &cmd, now).deadline,
                if ins == 0x60 {
                    operation.deadline
                } else {
                    page.deadline
                }
            );
        }
    }

    #[test]
    fn hid_failures_carry_a_stable_prefix() {
        assert_eq!(
            hid_transport_error("Read Ledger HID packet: device disconnected".into()),
            "ledger_transport: Read Ledger HID packet: device disconnected"
        );
        let missing = hid_connection_error("No Ledger device found.");
        if cfg!(target_os = "linux") {
            assert!(missing.starts_with("ledger_linux_usb_access: No Ledger device found."));
        } else {
            assert_eq!(missing, "ledger_transport: No Ledger device found.");
        }
    }

    #[test]
    fn usb_models_support_interface_variants_and_legacy_ids() {
        for (legacy, prefix, expected) in [
            (0x0000, 0x00, "blue"),
            (0x0001, 0x10, "nanoS"),
            (0x0004, 0x40, "nanoX"),
            (0x0005, 0x50, "nanoSPlus"),
            (0x0006, 0x60, "stax"),
            (0x0007, 0x70, "flex"),
            (0x0008, 0x80, "nanoGen5"),
        ] {
            assert_eq!(usb_device_model(legacy), Some(expected));
            for interface in [0x00, 0x01, 0x11, 0x15, 0xff] {
                // Small legacy IDs take precedence over the Blue prefix.
                let pid = prefix << 8 | interface;
                if prefix == 0 && interface == 1 {
                    continue;
                }
                assert_eq!(usb_device_model(pid), Some(expected), "PID {pid:#06x}");
            }
        }
        for unknown in [0x2011, 0x9011, 0xffff] {
            assert_eq!(usb_device_model(unknown), None);
        }
    }

    #[cfg(debug_assertions)]
    #[test]
    fn signing_progress_reports_model_and_only_flags_ironwood_data_rejection() {
        use std::{
            net::TcpListener,
            sync::{Arc, Mutex},
            time::{Duration, Instant},
        };

        for (model, instruction, status, expect_rejection) in [
            (Some("flex"), 0x56, "9000", false),
            (None, 0x56, "9000", false),
            (Some("stax"), 0x58, "6a80", true),
            (Some("stax"), 0x56, "6a80", false),
            (Some("stax"), 0x58, "6985", false),
        ] {
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            let url = format!("http://{}", listener.local_addr().unwrap());
            let events = Arc::new(Mutex::new(Vec::new()));
            let server_events = Arc::clone(&events);
            let server = std::thread::spawn(move || {
                for status in ["9000", status] {
                    let (mut stream, _) = listener.accept().unwrap();
                    stream
                        .set_read_timeout(Some(Duration::from_secs(5)))
                        .unwrap();
                    let mut request = Vec::new();
                    let mut buffer = [0u8; 512];
                    while !request.ends_with(b"}") {
                        let count = stream.read(&mut buffer).unwrap();
                        assert_ne!(count, 0);
                        request.extend_from_slice(&buffer[..count]);
                    }
                    server_events
                        .lock()
                        .unwrap()
                        .push(("exchange".to_owned(), None));
                    write!(stream, "HTTP/1.1 200 OK\r\nContent-Length: 15\r\nConnection: close\r\n\r\n{{\"data\":\"{status}\"}}").unwrap();
                }
            });
            let transport = LedgerTransport {
                backend: Backend::Speculos(SpeculosClient::new(&url, "TEST_URL").unwrap()),
                operation: OperationContext {
                    generation: u64::MAX,
                    deadline: Instant::now() + Duration::from_secs(5),
                },
                device_model: model,
            };
            let result = transport.send_pczt_with_progress(
                &[CommandPackets {
                    instruction,
                    packets: vec![vec![1], vec![2]],
                    finishes_pczt: true,
                }],
                &|phase, device_model| {
                    events
                        .lock()
                        .unwrap()
                        .push((phase.to_owned(), device_model.map(str::to_owned)))
                },
            );
            server.join().unwrap();
            assert_eq!(result.is_ok(), status == "9000");
            let mut expected = vec![
                ("sending".to_owned(), model.map(str::to_owned)),
                ("exchange".to_owned(), None),
                ("reviewing".to_owned(), model.map(str::to_owned)),
                ("exchange".to_owned(), None),
            ];
            if expect_rejection {
                expected.push(("ironwoodDataRejected".to_owned(), model.map(str::to_owned)));
            }
            assert_eq!(*events.lock().unwrap(), expected);
        }
    }

    #[test]
    fn status_words_are_actionable() {
        assert!(map_status_word(0x6985).contains("rejected"));
        assert!(map_status_word(0x5501).contains("rejected"));
        assert!(map_status_word(0x5515).contains("locked"));
        assert!(map_status_word(0x6982).contains("locked"));
        assert!(map_status_word(0x6601).contains("switching"));
        assert!(map_status_word(0x6901).contains("starting a review"));
        assert!(map_status_word(0x6807).contains("not installed"));
        assert!(map_status_word(0xb007).contains("reopen"));
        assert!(map_status_word(0x6d00).contains("running Ledger app"));
    }

    #[test]
    fn review_busy_fault_is_retried_until_the_apdu_succeeds() {
        let mut responses = [REVIEW_BUSY_STATUS, RESPONSE_OK].into_iter();
        let mut exchanges = 0;
        let mut waits = 0;

        let response = retry_review_busy(
            || {
                exchanges += 1;
                Ok(responses.next().unwrap())
            },
            |status| *status,
            || {
                waits += 1;
                Ok(())
            },
        )
        .unwrap();

        assert_eq!(response, RESPONSE_OK);
        assert_eq!(exchanges, 2);
        assert_eq!(waits, 1);
    }

    #[test]
    fn persistent_review_busy_fault_stops_at_the_retry_limit() {
        let mut exchanges = 0;
        let mut waits = 0;

        let response = retry_review_busy(
            || {
                exchanges += 1;
                Ok(REVIEW_BUSY_STATUS)
            },
            |status| *status,
            || {
                waits += 1;
                Ok(())
            },
        )
        .unwrap();

        assert_eq!(response, REVIEW_BUSY_STATUS);
        assert_eq!(exchanges, REVIEW_BUSY_MAX_ATTEMPTS);
        assert_eq!(waits, REVIEW_BUSY_MAX_ATTEMPTS - 1);
    }

    #[test]
    fn non_review_status_fault_is_not_retried() {
        let mut exchanges = 0;
        let mut waits = 0;

        let response = retry_review_busy(
            || {
                exchanges += 1;
                Ok(0x6985)
            },
            |status| *status,
            || {
                waits += 1;
                Ok(())
            },
        )
        .unwrap();

        assert_eq!(response, 0x6985);
        assert_eq!(exchanges, 1);
        assert_eq!(waits, 0);
    }

    #[test]
    fn app_info_decodes_dashboard_and_running_app() {
        let dashboard = hex::decode("0105424f4c4f5309312e342e302d726332").unwrap();
        assert_eq!(
            decode_app_and_version_response(&dashboard).unwrap(),
            RunningDeviceApp {
                name: "BOLOS".into(),
                version: "1.4.0-rc2".into(),
            }
        );

        let app = hex::decode("01055a6361736805332e392e320102").unwrap();
        assert_eq!(
            decode_app_and_version_response(&app).unwrap(),
            RunningDeviceApp {
                name: "Zcash".into(),
                version: "3.9.2".into(),
            }
        );
    }

    #[test]
    fn device_management_apdus_match_ledger_protocol() {
        assert_eq!(
            encode_command(&build_command(BOLOS_CLA, GET_APP_AND_VERSION, 0, 0, vec![]).unwrap()),
            [0xb0, 0x01, 0x00, 0x00, 0x00]
        );
        assert_eq!(
            encode_command(&build_command(ZCASH_CLA, OPEN_APP, 0, 0, b"Zcash".to_vec()).unwrap()),
            [0xe0, 0xd8, 0x00, 0x00, 0x05, b'Z', b'c', b'a', b's', b'h']
        );
        assert_eq!(
            encode_command(&build_command(BOLOS_CLA, CLOSE_APP, 0, 0, vec![]).unwrap()),
            [0xb0, 0xa7, 0x00, 0x00, 0x00]
        );
    }

    #[test]
    fn apdu_command_preserves_maximum_payload_and_rejects_oversize() {
        let data: Vec<u8> = (0..=254).collect();
        let command = build_command(0xe0, 0x56, 0x80, 0x01, data.clone()).unwrap();
        let encoded = encode_command(&command);
        assert_eq!(&encoded[..5], &[0xe0, 0x56, 0x80, 0x01, 0xff]);
        assert_eq!(&encoded[5..], data);
        assert_eq!(
            build_command(0xe0, 0x56, 0, 0, vec![0; 256]).unwrap_err(),
            "Ledger APDU payload exceeds 255 bytes: 256"
        );
    }

    #[test]
    fn apdu_response_requires_two_status_bytes_and_preserves_unknown_codes() {
        assert!(decode_response(vec![]).is_none());
        assert!(decode_response(vec![0x90]).is_none());
        for status in [0x0000u16, 0x6901, 0x6985, 0x9000, 0xffff] {
            let empty = decode_response(status.to_be_bytes().to_vec()).unwrap();
            assert!(empty.data.is_empty());
            assert_eq!(empty.status, status);

            let mut bytes = vec![0x90, 0x00, 0xff, 0x01];
            bytes.extend_from_slice(&status.to_be_bytes());
            let response = decode_response(bytes).unwrap();
            assert_eq!(response.data, [0x90, 0x00, 0xff, 0x01]);
            assert_eq!(response.status, status);
        }
    }

    #[test]
    fn apdu_response_preserves_a_full_hid_response() {
        let mut bytes = vec![0xa5; u16::MAX as usize - 2];
        bytes.extend_from_slice(&RESPONSE_OK.to_be_bytes());
        let response = decode_response(bytes).unwrap();
        assert_eq!(response.data, vec![0xa5; u16::MAX as usize - 2]);
        assert_eq!(response.status, RESPONSE_OK);
    }

    #[test]
    fn app_info_rejects_truncated_or_malformed_fields() {
        assert!(decode_app_and_version_response(&[2])
            .unwrap_err()
            .contains("unsupported"));
        assert!(decode_app_and_version_response(&[1, 5, b'Z'])
            .unwrap_err()
            .contains("truncated app name"));
        assert!(
            decode_app_and_version_response(&[1, 1, b'Z', 1, b'1', 2, 0])
                .unwrap_err()
                .contains("malformed flags")
        );
    }

    #[test]
    fn transparent_signature_response_preserves_der_and_sighash() {
        let mut response = hex::decode(
            "314402202b22627d88f9ecebf2ab586ffa970232cddad6eabb3289fa1359b2bc9f5554bc02207cfba5db7c01b89c5d540dcb1ada67d485ab1638c2151eaa78b4d368059c007801",
        )
        .unwrap();
        let expected = response[..response.len() - 1].to_vec();

        let decoded = decode_transparent_signature_response(std::mem::take(&mut response)).unwrap();
        assert_eq!(decoded.signature, expected);
        assert_eq!(decoded.sighash_type, 1);
    }

    #[test]
    fn transparent_signature_response_rejects_truncated_der() {
        assert!(decode_transparent_signature_response(vec![0x30, 1])
            .unwrap_err()
            .contains("expected DER"));

        let malformed = vec![0x30, 7, 2, 1, 1, 2, 1, 1, 1];
        assert!(decode_transparent_signature_response(malformed)
            .unwrap_err()
            .contains("DER length"));
    }

    #[cfg(debug_assertions)]
    #[test]
    fn speculos_url_accepts_only_explicit_loopback_http_origins() {
        let ipv4 = SpeculosClient::new("http://127.0.0.1:5004", "TEST_URL").unwrap();
        assert_eq!(ipv4.address, "127.0.0.1:5004".parse().unwrap());
        assert_eq!(ipv4.host_header, "127.0.0.1:5004");

        let ipv6 = SpeculosClient::new("http://[::1]:5005", "TEST_URL").unwrap();
        assert_eq!(ipv6.address, "[::1]:5005".parse().unwrap());
        assert_eq!(ipv6.host_header, "[::1]:5005");

        for url in [
            "https://127.0.0.1:5004",
            "http://localhost:5004",
            "http://192.0.2.1:5004",
            "http://127.0.0.1",
            "http://127.0.0.1:5004/apdu",
            "http://127.0.0.1:5004?mode=test",
            "http://user@127.0.0.1:5004",
        ] {
            assert!(
                SpeculosClient::new(url, "TEST_URL").is_err(),
                "unexpectedly accepted {url}"
            );
        }
    }

    #[cfg(debug_assertions)]
    #[test]
    fn speculos_config_accepts_shared_or_separate_endpoints() {
        let ufvk_url = "http://127.0.0.1:5004";
        let signing_url = "http://127.0.0.1:5005";
        let device = SpeculosClient::from_config(
            TransportPurpose::Device,
            Some(ufvk_url),
            Some(signing_url),
        )
        .unwrap()
        .unwrap();
        let ufvk =
            SpeculosClient::from_config(TransportPurpose::Ufvk, Some(ufvk_url), Some(signing_url))
                .unwrap()
                .unwrap();
        let signing = SpeculosClient::from_config(
            TransportPurpose::Signing,
            Some(ufvk_url),
            Some(signing_url),
        )
        .unwrap()
        .unwrap();

        assert_eq!(device.address.port(), 5004);
        assert_eq!(ufvk.address.port(), 5004);
        assert_eq!(signing.address.port(), 5005);
        assert!(
            SpeculosClient::from_config(TransportPurpose::Ufvk, None, None)
                .unwrap()
                .is_none()
        );
        assert!(
            SpeculosClient::from_config(TransportPurpose::Signing, Some(ufvk_url), None,)
                .unwrap_err()
                .contains("requires both")
        );
        let shared =
            SpeculosClient::from_config(TransportPurpose::Signing, Some(ufvk_url), Some(ufvk_url))
                .unwrap()
                .unwrap();
        assert_eq!(shared.address, ufvk.address);
    }

    #[cfg(debug_assertions)]
    #[test]
    fn speculos_http_response_requires_success_and_consistent_framing() {
        let response = b"HTTP/1.1 200 OK\r\nContent-Length: 15\r\nConnection: close\r\n\r\n{\"data\":\"9000\"}";
        assert_eq!(
            decode_http_response(response).unwrap(),
            b"{\"data\":\"9000\"}"
        );

        let failed = b"HTTP/1.1 500 Error\r\nContent-Length: 4\r\n\r\nboom";
        assert!(decode_http_response(failed)
            .unwrap_err()
            .contains("HTTP 500"));

        let truncated = b"HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\n{}";
        assert!(decode_http_response(truncated)
            .unwrap_err()
            .contains("does not match"));

        let chunked = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n7;source=speculos\r\n{\"data\"\r\n8\r\n:\"9000\"}\r\n0\r\nX-Test: ok\r\n\r\n";
        assert_eq!(
            decode_http_response(chunked).unwrap(),
            b"{\"data\":\"9000\"}"
        );

        let conflicting = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Length: 2\r\n\r\n2\r\n{}\r\n0\r\n\r\n";
        assert!(decode_http_response(conflicting)
            .unwrap_err()
            .contains("must not combine"));
    }

    #[cfg(debug_assertions)]
    #[test]
    fn speculos_chunked_response_rejects_incomplete_and_malformed_bodies() {
        for (body, expected) in [
            (b"2".as_slice(), "chunk-size terminator"),
            (b"x\r\n".as_slice(), "not hexadecimal"),
            (b"4\r\n{}".as_slice(), "ended mid-chunk"),
            (b"2\r\n{}xx".as_slice(), "invalid chunk terminator"),
            (b"0\r\n".as_slice(), "incomplete trailers"),
            (b"0\r\n\r\nextra".as_slice(), "bytes after"),
        ] {
            assert!(
                decode_chunked_body(body).unwrap_err().contains(expected),
                "unexpected error for {body:?}"
            );
        }
    }

    #[cfg(debug_assertions)]
    #[test]
    fn speculos_http_response_enforces_raw_and_decoded_limits() {
        let raw = vec![b'x'; SPECULOS_MAX_RESPONSE_BYTES + 1];
        assert!(decode_http_response(&raw)
            .unwrap_err()
            .contains("exceeded 1 MiB"));

        let payload = vec![b'x'; SPECULOS_MAX_RESPONSE_BYTES + 1];
        let mut chunked = format!("{:x}\r\n", payload.len()).into_bytes();
        chunked.extend_from_slice(&payload);
        chunked.extend_from_slice(b"\r\n0\r\n\r\n");
        assert!(decode_chunked_body(&chunked)
            .unwrap_err()
            .contains("Decoded Speculos API response exceeded 1 MiB"));
    }
}
