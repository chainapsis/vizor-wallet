//! A stand-in Keystone for trying Vizor's Keystone flows without the device. It holds one
//! account and passes QR codes through two files, as `lib/src/services/qr_bridge.dart` does.
//! `scripts/nu9-devnet/keystone.sh` starts it with a wallet of the NU9 test network.
//!
//! Usage: `nu9_keystone <folder> <coin type>`, with the words in `KEYSTONE_WORDS`.

use std::{fs, io::Write, path::PathBuf, thread::sleep, time::Duration};

use bip0039::{English, Mnemonic};
use key_switch::{circuits::circuits, device::Device, wire::Response};
use rust_lib_zcash_wallet::api::keystone::decode_pczt_from_cbor;
use ur_registry::zcash::{
    zcash_accounts::ZcashAccounts, zcash_pczt::ZcashPczt,
    zcash_unified_full_viewing_key::ZcashUnifiedFullViewingKey,
};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_protocol::consensus::{MAIN_NETWORK, TEST_NETWORK};
use zip32::{fingerprint::SeedFingerprint, AccountId};

/// The most bytes of a code that one frame holds.
const FRAME: usize = 140;

/// The frames that show `cbor`, or the only one for a short code.
fn code(cbor: &[u8], kind: &str) -> Vec<String> {
    if cbor.len() <= FRAME {
        return vec![ur::encode(cbor, kind).to_uppercase()];
    }
    let mut encoder = ur::Encoder::new(cbor, FRAME, kind).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_part().unwrap().to_uppercase())
        .collect()
}

/// The code that connects this account to a wallet, as a viewing key for Testnet.
fn connect_code(usk: &UnifiedSpendingKey, seed: &[u8]) -> Vec<String> {
    let ufvk = usk.to_unified_full_viewing_key().encode(&TEST_NETWORK);
    let account = ZcashUnifiedFullViewingKey::new(ufvk.unwrap(), 0, Some("Keystone".into()));
    let fingerprint = SeedFingerprint::from_seed(seed).unwrap();
    let cbor: Vec<u8> = ZcashAccounts::new(fingerprint.to_bytes().to_vec(), vec![account])
        .try_into()
        .unwrap();
    code(&cbor, "zcash-accounts")
}

/// The request in the wallet's `frames`.
fn read_request(frames: &str) -> Result<Vec<u8>, String> {
    let mut decoder = ur::Decoder::default();
    for frame in frames.lines() {
        (decoder.receive(&frame.to_lowercase())).map_err(|e| e.to_string())?;
        if decoder.complete() {
            let cbor = decoder.message().map_err(|e| e.to_string())?;
            return decode_pczt_from_cbor(cbor.unwrap_or_default());
        }
    }
    Err("The request is incomplete".into())
}

/// Shows what `request` asks for, and answers it once the user says so.
fn review(device: &Device, request: &[u8]) -> Result<Vec<u8>, String> {
    let checked = device.profile().check(request)?;
    println!("\n{}", checked.title);
    for row in checked.rows {
        println!("  {}: {}", row.label, row.value);
    }
    print!("Approve? [y/N] ");
    std::io::stdout().flush().unwrap();
    let mut line = String::new();
    std::io::stdin().read_line(&mut line).unwrap();
    if line.trim() != "y" {
        return Ok(Response::Rejected.encode());
    }
    Ok(device.answer(request, circuits())?.response)
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [folder, coin_type] = &args[..] else {
        panic!("usage: nu9_keystone <folder> <coin type>");
    };
    let folder = PathBuf::from(folder);
    let (asked, shown) = (folder.join("vizor_out.txt"), folder.join("sim_out.txt"));
    let words = std::env::var("KEYSTONE_WORDS").expect("KEYSTONE_WORDS");
    let seed = Mnemonic::<English>::from_phrase(words)
        .expect("the wallet's words")
        .to_seed("");
    let usk = match coin_type.as_str() {
        "1" => UnifiedSpendingKey::from_seed(&TEST_NETWORK, &seed, AccountId::ZERO),
        _ => UnifiedSpendingKey::from_seed(&MAIN_NETWORK, &seed, AccountId::ZERO),
    }
    .unwrap();
    let device = Device::new(*usk.orchard()).unwrap();

    let _ = fs::remove_file(&asked);
    let mut frames = Some(connect_code(&usk, &seed));
    println!("Showing the code that connects this Keystone. Choose Connect Keystone in Vizor.");
    loop {
        // Written again and again, as the wallet takes only what it sees after it looks.
        if let Some(frames) = &frames {
            fs::write(&shown, frames.join("\n")).unwrap();
        }
        sleep(Duration::from_secs(1));
        let Ok(request) = fs::read_to_string(&asked) else {
            continue;
        };
        fs::remove_file(&asked).unwrap();
        fs::remove_file(&shown).unwrap();
        let reply = read_request(&request).and_then(|request| review(&device, &request));
        frames = match reply {
            Ok(reply) => {
                println!("Showing the reply. Scan it in Vizor.");
                let cbor: Vec<u8> = ZcashPczt::new(reply).try_into().unwrap();
                Some(code(&cbor, "zcash-pczt"))
            }
            Err(error) => {
                println!("Refused: {error}");
                None
            }
        };
    }
}
