//! Regtest-only worker for the Linux wallet. Control and seed input use private
//! pipes. No account data is accepted from a network listener or command line.
mod host;
mod network;
mod payment;
mod queries;
mod request_qr;
mod session;

use anyhow::{Context, Result, bail};
use session::{Command, Session};
use std::io::{self, BufRead, Write};
use zeroize::Zeroizing;

async fn wallet() -> Result<()> {
    let mut session = None;
    for line in io::stdin().lock().lines() {
        let text = Zeroizing::new(line?);
        let cmd: Command = serde_json::from_str(&text).context("invalid wallet command")?;
        drop(text);
        let reply = match session.as_mut() {
            None => {
                let (new, reply) = Session::start(&cmd).await?;
                session = Some(new);
                reply
            }
            Some(active) => active
                .run(&cmd)
                .await
                .with_context(|| format!("operation {}", cmd.op))?,
        };
        println!("{reply}");
        io::stdout().flush()?;
    }
    Ok(())
}

#[tokio::main(worker_threads = 4)]
async fn main() -> Result<()> {
    match std::env::args().nth(1).as_deref() {
        Some("host") => host::run().await,
        Some("wallet") => wallet().await,
        Some("verify-ur") => {
            // Offline verifier input is the sequence decoded from the movie.
            let parts: Vec<String> = serde_json::from_reader(io::stdin().lock())?;
            io::stdout().write_all(&request_qr::decode(&parts)?)?;
            Ok(())
        }
        _ => bail!("choose host, wallet or verify-ur mode"),
    }
}
