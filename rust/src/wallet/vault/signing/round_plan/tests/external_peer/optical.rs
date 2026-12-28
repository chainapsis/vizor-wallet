//! The optional PNG lane. Each frame crosses a separate helper process
//! (`tools/vault-e2e-optical`) that renders it as a QR PNG and returns only
//! what an independent detector reads back from the pixels. The helper is its
//! own Cargo project, so its QR, PNG and detector crates never enter the
//! Wallet graph. Unset, frames pass unchanged.
use super::Zeroizing;
use std::{
    io::{BufReader, Read, Write},
    process::{Child, ChildStdin, ChildStdout, Command, Stdio},
};

pub(super) struct Optical {
    child: Child,
    input: ChildStdin,
    output: BufReader<ChildStdout>,
}

impl Optical {
    /// Starts the helper named by `VIZOR_VAULT_E2E_OPTICAL`, when set.
    pub(super) fn new() -> Option<Self> {
        let exe = std::env::var_os("VIZOR_VAULT_E2E_OPTICAL")?;
        let mut command = Command::new(exe);
        command.env_clear();
        // The Flutter widget renderer, when that lane supplies one.
        if let Some(socket) = std::env::var_os("VAULT_FLUTTER_SOCKET") {
            command.env("VAULT_FLUTTER_SOCKET", socket);
        }
        let mut child = command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .spawn()
            .expect("optical helper");
        let input = child.stdin.take().unwrap();
        let output = BufReader::new(child.stdout.take().unwrap());
        Some(Self {
            child,
            input,
            output,
        })
    }

    // Binary helper protocol: command byte and big-endian u32 length.
    // The response is a length-prefixed byte buffer, including embedded NULs.
    fn exchange(&mut self, command: u8, data: &[u8]) -> Zeroizing<Vec<u8>> {
        self.input.write_all(&[command]).unwrap();
        self.input
            .write_all(&u32::try_from(data.len()).unwrap().to_be_bytes())
            .unwrap();
        self.input.write_all(data).unwrap();
        self.input.flush().unwrap();
        let mut size = [0; 4];
        self.output
            .read_exact(&mut size)
            .expect("optical helper ended");
        let len = u32::from_be_bytes(size) as usize;
        assert!((1..=vizor_vault_protocol::MAX_QR_FRAME_BYTES).contains(&len));
        let mut reply = Zeroizing::new(vec![0; len]);
        self.output
            .read_exact(&mut reply)
            .expect("optical helper output");
        reply
    }

    pub(super) fn pass(&mut self, frame: &[u8], outgoing: bool) -> Vec<u8> {
        let mut decoded = self.exchange(u8::from(outgoing), frame);
        assert!(decoded.as_slice() == frame, "optical byte mismatch");
        std::mem::take(&mut *decoded)
    }

    pub(super) fn native(&mut self, frame: &[u8], png: &str) {
        use base64::Engine;
        let bytes = Zeroizing::new(
            base64::engine::general_purpose::STANDARD
                .decode(png)
                .expect("mobile PNG"),
        );
        assert!(
            self.exchange(2, &bytes).as_slice() == frame,
            "native PNG mismatch"
        );
    }

    pub(super) fn report(&mut self) {
        let reply = self.exchange(3, &[]);
        let report = std::str::from_utf8(&reply).unwrap();
        assert!(report.starts_with("PNG counts="));
        println!("{report}");
    }
}

impl Drop for Optical {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}
