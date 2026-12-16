//! Developer CLI for validating the experimental Ledger integration without
//! wiring it into Vizor's production account/send flows.

use std::{env, fs, process};

use rust_lib_zcash_wallet::wallet::ledger;

fn main() {
    if let Err(error) = run() {
        eprintln!("Ledger PoC error: {error}");
        process::exit(1);
    }
}

fn run() -> Result<(), String> {
    let mut args = env::args().skip(1);
    match args.next().as_deref() {
        Some("version") => {
            let app = ledger::get_device_app()?;
            println!("{} {}", app.name, app.version);
            Ok(())
        }
        Some("ufvk") => {
            let account_index = args
                .next()
                .as_deref()
                .unwrap_or("0")
                .parse::<u32>()
                .map_err(|_| "Account index must be a non-negative integer".to_string())?;
            // 133 is the Mainnet coin type, the one the installed Zcash app serves.
            println!("{}", ledger::get_ufvk(account_index, 133, None)?);
            Ok(())
        }
        Some("sign") => {
            let path = args
                .next()
                .ok_or("Usage: ledger_zcash_poc sign <pczt-file>")?;
            let pczt = fs::read(&path).map_err(|e| format!("Read {path}: {e}"))?;
            // Real hardware: keep the memo guard, as 3.9.3 resets on hashed memos.
            // An older app refuses NU7, NU8 and Orchard-to-Ironwood transactions itself.
            let signatures = ledger::sign_pczt(
                &pczt,
                ledger::LedgerAppSupport {
                    memo_hash: false,
                    nu7_branch: true,
                    orchard_to_ironwood: true,
                    user_address: false,
                    nu8_branch: true,
                },
                None,
            )?;
            for signature in signatures {
                let pool = match signature.value_pool() {
                    orchard::ValuePool::Orchard => "orchard",
                    orchard::ValuePool::Ironwood => "ironwood",
                };
                println!(
                    "{pool}:{}:{}",
                    signature.action_index(),
                    hex::encode(signature.signature())
                );
            }
            Ok(())
        }
        _ => Err(
            "Usage: ledger_zcash_poc <version | ufvk [account-index] | sign <pczt-file>>".into(),
        ),
    }
}
