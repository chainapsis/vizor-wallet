//! Local test driver. The only input to verification is the three mined
//! transaction IDs and their bytes, in UI order, supplied on stdin.
use anyhow::{Context, Result};

fn main() -> Result<()> {
    let mut args = std::env::args().skip(1);
    match args.next().as_deref() {
        Some("miner") => println!(
            "{}",
            pq_shielded_demo::fixture::miner(&args.next().context("Missing faucet")?)?
        ),
        Some("verify") => {
            let port = args.next().context("Missing port")?.parse()?;
            let transactions = serde_json::from_reader(std::io::stdin().lock())?;
            tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()?
                .block_on(pq_shielded_demo::fixture::verify(port, transactions))?;
        }
        _ => anyhow::bail!("Expected miner or verify"),
    }
    Ok(())
}
