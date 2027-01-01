//! Versioned, address-display assertions against a real Speculos device app.
//! Uses disposable notes and a temporary account DB; no network or funds are used.
use super::*;
use orchard::{
    builder::{Builder as OrchardBuilder, BundleType},
    bundle::BundleVersion,
    keys::{FullViewingKey, Scope, SpendingKey},
    note::{NoteVersion, RandomSeed, Rho},
    tree::{MerkleHashOrchard, MerklePath},
    value::NoteValue,
    Note,
};
use pczt::Pczt;
use zcash_address::unified::{Address, Encoding, Receiver, Revision, Uitem};
use zcash_primitives::transaction::builder::PcztParts;
use zcash_protocol::consensus::{BranchId, MainNetwork};

pub(super) fn run(args: &[String]) -> Result<(), String> {
    let [_, api_url, artifact_dir] = args else {
        return Err("Usage: address-smoke <speculos-api-url> <artifact-dir>".into());
    };
    fs::create_dir_all(artifact_dir).map_err(|e| e.to_string())?;
    env::set_var("VIZOR_LEDGER_SPECULOS_UFVK_API_URL", api_url);
    env::set_var("VIZOR_LEDGER_SPECULOS_SIGNING_API_URL", api_url);
    let client = SpeculosClient::new(api_url)?;
    client.require_supported_zcash_app()?;
    let app = ledger_device_app()?;
    let extension = parse_app_version(&app.app_version).ok_or("Invalid app version")? >= (3, 11, 0);
    let support = LedgerAppSupport {
        user_address: extension,
        ..CANARY_APP_SUPPORT
    };
    let (export, _) = export_account_from_speculos(&client, "main", true)?;
    let directory = tempfile::tempdir().map_err(|e| e.to_string())?;
    let db_path = directory
        .path()
        .join("wallet.db")
        .to_string_lossy()
        .into_owned();
    let account = import_hardware_account(
        db_path.clone(),
        "main".into(),
        "Speculos addresses".into(),
        export.ufvk.clone(),
        export.seed_fingerprint.clone(),
        0,
        None,
        "ledger".into(),
        None,
        None,
    )?;
    let key = UnifiedFullViewingKey::decode(&WalletNetwork::Main, &export.ufvk)
        .map_err(|e| e.to_string())?
        .orchard()
        .cloned()
        .ok_or("Missing Orchard key")?;
    let recipient = FullViewingKey::from(&SpendingKey::from_bytes([0x42; 32]).unwrap())
        .address_at(1u32, Scope::External);
    let orchard = Receiver::Orchard(recipient.to_raw_address_bytes());
    let only = ua(vec![orchard.clone()]);
    let multi = ua(vec![
        Receiver::P2pkh([7; 20]),
        Receiver::Sapling([8; 43]),
        orchard.clone(),
    ]);
    let unknown = ua(vec![
        orchard.clone(),
        Receiver::Unknown {
            typecode: 0xff,
            data: vec![9; 8],
        },
    ]);
    let transparent = transparent_smoke_pczt(&export.ufvk, &export.seed_fingerprint)?;
    let t_receiver = match transparent.transparent_receiver {
        TransparentAddress::PublicKeyHash(bytes) => Receiver::P2pkh(bytes),
        TransparentAddress::ScriptHash(bytes) => Receiver::P2sh(bytes),
    };
    let t_ua = ua(vec![t_receiver, orchard]);
    let t_pczt = Updater::new(Pczt::parse(&transparent.bytes).map_err(|e| format!("{e:?}"))?)
        .update_transparent_with(|mut bundle| {
            bundle.update_output_with(0, |mut output| {
                output.set_user_address(t_ua.clone());
                Ok(())
            })
        })
        .map_err(|e| format!("{e:?}"))?
        .finish()
        .serialize()
        .map_err(|e| format!("{e:?}"))?;
    let mut cases = vec![
        (
            "orchard-only",
            shielded(
                &key,
                &export.seed_fingerprint,
                &[(recipient, only.clone(), 90_000)],
            )?,
            vec![only.clone()],
            extension,
        ),
        (
            "multi-receiver",
            shielded(
                &key,
                &export.seed_fingerprint,
                &[(recipient, multi.clone(), 90_000)],
            )?,
            vec![multi.clone()],
            extension,
        ),
        ("transparent-ua", t_pczt, vec![t_ua], extension),
        (
            "unknown-receiver",
            shielded(
                &key,
                &export.seed_fingerprint,
                &[(recipient, unknown, 90_000)],
            )?,
            vec![],
            false,
        ),
    ];
    let change = key.address_at(2u32, Scope::Internal);
    cases.push((
        "internal-change",
        shielded(
            &key,
            &export.seed_fingerprint,
            &[
                (recipient, only.clone(), 40_000),
                (
                    change,
                    ua(vec![Receiver::Orchard(change.to_raw_address_bytes())]),
                    50_000,
                ),
            ],
        )?,
        vec![only.clone()],
        extension,
    ));
    let gift_outputs = (0..4)
        .map(|i| {
            let r = FullViewingKey::from(&SpendingKey::from_bytes([0x50 + i; 32]).unwrap())
                .address_at(1u32, Scope::External);
            (
                r,
                ua(vec![Receiver::Orchard(r.to_raw_address_bytes())]),
                20_000,
            )
        })
        .chain(std::iter::once((
            change,
            ua(vec![Receiver::Orchard(change.to_raw_address_bytes())]),
            10_000,
        )))
        .collect::<Vec<_>>();
    cases.push((
        "four-recipients",
        shielded(&key, &export.seed_fingerprint, &gift_outputs)?,
        gift_outputs[..4]
            .iter()
            .map(|(_, a, _)| a.clone())
            .collect(),
        extension,
    ));
    let mut results = vec![];
    for (name, bytes, expected, extended) in cases {
        // The exact same signer view is reused for rejection and approval.
        let bytes = rust_lib_zcash_wallet::wallet::sync::redact_pczt_for_signer(&bytes)?;
        let plan = ledger_build_pczt_full_signing_apdu_plan(
            db_path.clone(),
            account.account_uuid.clone(),
            bytes.clone(),
            "main".into(),
            support,
        )?;
        verify_smoke_account_preflight(&client, &plan)?;
        let old = ledger_build_pczt_full_signing_apdu_plan(
            db_path.clone(),
            account.account_uuid.clone(),
            bytes.clone(),
            "main".into(),
            CANARY_APP_SUPPORT,
        )?;
        if old.commands.len() != plan.commands.len() {
            return Err(format!("{name}: extension added an APDU"));
        }
        let changed = plan
            .commands
            .iter()
            .zip(&old.commands)
            .filter(|(a, b)| a.data != b.data)
            .count();
        if changed != if extended { expected.len() } else { 0 } {
            return Err(format!(
                "{name}: expected extension={extended}, changed packets={changed}"
            ));
        }
        if name == "multi-receiver" {
            let rejected = exchange_review(&client, &plan.commands, true, artifact_dir, "refused")?;
            if !matches!(
                rejected.0.last().map(|r| response_status(r)).transpose()?,
                Some(0x5501 | 0x6985)
            ) {
                return Err("Device did not reject the review".into());
            }
            thread::sleep(SPECULOS_UFVK_STATUS_WAIT);
        }
        // Exercise the production mobile plan/finalizer boundary with the
        // device's real APDU parser and signature implementation.
        let (responses, screens) =
            exchange_review(&client, &plan.commands, false, artifact_dir, name)?;
        if responses.iter().any(|r| response_status(r) != Ok(0x9000)) {
            return Err(format!("{name}: device refused request"));
        }
        let signed = ledger_finalize_mobile_pczt_full_signing(
            db_path.clone(),
            account.account_uuid.clone(),
            bytes.clone(),
            "main".into(),
            responses,
        )?;
        if signed == bytes {
            return Err(format!("{name}: no signature attached"));
        }
        let all_text = screens.join(" ");
        let normalized = all_text
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ")
            .to_ascii_lowercase();
        // Nano address pages repeat the title between chunks of the address.
        // Keep the Bech32 text fragments, excluding the paginated titles.
        let compact = address_fragments(&screens);
        if extended {
            for address in &expected {
                if !compact.contains(address) {
                    return Err(format!(
                        "{name}: complete original UA not present in device review; see screens"
                    ));
                }
            }
            if normalized.contains("address cannot be checked") {
                return Err(format!("{name}: unexpected unverified-address warning"));
            }
        }
        if name == "unknown-receiver"
            && extension
            && !normalized.contains("address cannot be checked")
        {
            return Err("Unsupported UA did not retain its device warning".into());
        }
        if matches!(name, "orchard-only" | "internal-change")
            && normalized.contains("output #2 amount")
        {
            return Err(format!(
                "{name}: dummy or internal change was shown as a payment"
            ));
        }
        if name == "four-recipients"
            && (!normalized.contains("output #4 amount") || normalized.contains("output #5 amount"))
        {
            return Err("Device did not display exactly four payments".into());
        }
        if name == "orchard-only" && parse_app_version(&app.app_version).unwrap() >= (3, 11, 1) {
            thread::sleep(SPECULOS_UFVK_STATUS_WAIT);
            verify_device_refusal(&client, &plan.commands, artifact_dir)?;
        }
        let result = json!({"case":name,"app_version":app.app_version,"extension":extended,"changed_packets":changed,"apdu_count":plan.commands.len(),"whole_address_verified":extended,"signed":true,"screens":screens});
        println!(
            "case={name} extension={extended} signed=true apdus={}",
            plan.commands.len()
        );
        results.push(result);
        thread::sleep(SPECULOS_UFVK_STATUS_WAIT);
    }
    fs::write(
        PathBuf::from(artifact_dir).join("results.json"),
        serde_json::to_vec_pretty(&json!({"app_version":app.app_version,"results":results}))
            .map_err(|e| e.to_string())?,
    )
    .map_err(|e| e.to_string())?;
    println!("address_smoke=passed app_version={}", app.app_version);
    Ok(())
}

fn verify_device_refusal(
    client: &SpeculosClient,
    commands: &[LedgerApduCommand],
    artifacts: &str,
) -> Result<(), String> {
    let mut malformed = commands
        .iter()
        .map(|c| LedgerApduCommand {
            cla: c.cla,
            ins: c.ins,
            p1: c.p1,
            p2: c.p2,
            data: c.data.clone(),
        })
        .collect::<Vec<_>>();
    // Make the external output's recovery ciphertext fail authentication.
    // Public commitment checks still pass; refusal waits for device review.
    // This request is intentionally invalid and must never be finalized.
    let metadata = malformed
        .iter()
        .position(|c| c.ins == 0x58 && c.p1 == 0x80 && c.data.len() == 118)
        .ok_or("Missing addressed Ironwood output metadata")?;
    let ciphertext = &mut malformed[metadata - 1];
    if ciphertext.data.len() != 81 {
        return Err("Missing recovery ciphertext packet".into());
    }
    ciphertext.data[1] ^= 1;
    let (responses, screens) =
        exchange_review(client, &malformed, true, artifacts, "verification-refused")?;
    if !matches!(
        responses.last().map(|r| response_status(r)).transpose()?,
        Some(0x5501 | 0x6985)
    ) {
        return Err(format!(
            "Device verification failure did not return Deny: {:?}",
            responses.last().map(|r| response_status(r))
        ));
    }
    let text = screens
        .join(" ")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_ascii_lowercase();
    if !text.contains("transaction cannot be verified") {
        return Err("Device did not explain its verification refusal".into());
    }
    println!("device_verification_refusal=passed");
    Ok(())
}

fn address_fragments(screens: &[String]) -> String {
    screens
        .iter()
        .flat_map(|screen| screen.split_whitespace())
        .filter(|word| {
            word.bytes()
                .all(|b| b"qpzry9x8gf2tvdw0s3jn54khce6mua7l1".contains(&b))
        })
        .collect()
}

fn ua(receivers: Vec<Receiver>) -> String {
    Address::try_from_items(
        Revision::R0,
        receivers.into_iter().map(Uitem::Data).collect(),
    )
    .unwrap()
    .encode(&NetworkType::Main)
}

fn shielded(
    key: &FullViewingKey,
    fingerprint: &[u8],
    outputs: &[(orchard::Address, String, u64)],
) -> Result<Vec<u8>, String> {
    let rho = Rho::from_bytes(&[1; 32]).unwrap();
    let seed = (0..=255)
        .find_map(|b| Option::from(RandomSeed::from_bytes([b; 32], &rho)))
        .unwrap();
    let note = Note::from_parts(
        key.address_at(0u32, Scope::External),
        NoteValue::from_raw(100_000),
        rho,
        seed,
        NoteVersion::V3,
    )
    .unwrap();
    let path = MerklePath::from_parts(0, [MerkleHashOrchard::from_bytes(&[0; 32]).unwrap(); 32]);
    let version = BundleVersion::ironwood_v3();
    let mut builder = OrchardBuilder::new(
        BundleType::DEFAULT,
        version,
        version.default_flags(),
        path.root(note.commitment().into()),
    )
    .map_err(|e| format!("{e:?}"))?;
    builder
        .add_spend(key.clone(), note, path)
        .map_err(|e| format!("{e:?}"))?;
    for (recipient, _, value) in outputs {
        builder
            .add_output(
                Some(key.to_ovk(Scope::External)),
                *recipient,
                NoteValue::from_raw(*value),
                *MemoBytes::empty().as_array(),
            )
            .map_err(|e| format!("{e:?}"))?;
    }
    let (mut bundle, metadata) = builder
        .build_for_pczt(&mut OsRng)
        .map_err(|e| format!("{e:?}"))?;
    let derivation = orchard::pczt::Zip32Derivation::parse(
        fingerprint.try_into().map_err(|_| "Invalid fingerprint")?,
        vec![0x8000_0020, 0x8000_0085, 0x8000_0000],
    )
    .map_err(|e| format!("{e:?}"))?;
    bundle
        .update_with(|mut b| {
            b.update_action_with(metadata.spend_action_index(0).unwrap(), |mut a| {
                a.set_spend_zip32_derivation(derivation);
                Ok(())
            })?;
            for (i, (_, address, _)) in outputs.iter().enumerate() {
                b.update_action_with(metadata.output_action_index(i).unwrap(), |mut a| {
                    a.set_output_user_address(address.clone());
                    Ok(())
                })?;
            }
            Ok(())
        })
        .map_err(|e| format!("{e:?}"))?;
    let pczt = Creator::build_from_parts(PcztParts {
        params: MainNetwork,
        version: TxVersion::V6,
        consensus_branch_id: BranchId::Nu6_3,
        lock_time: 0,
        expiry_height: BlockHeight::from_u32(0),
        // Each fixture spends 100,000 zatoshis and returns 90,000 in outputs.
        fee: Zatoshis::const_from_u64(10_000),
        zip233_amount: Zatoshis::ZERO,
        transparent: None,
        pq_transparent: None,
        sapling: None,
        orchard: None,
        ironwood: Some(bundle),
    })
    .ok_or("Create Ironwood PCZT")?;
    IoFinalizer::new(pczt)
        .finalize_io()
        .map_err(|e| format!("{e:?}"))?
        .serialize()
        .map_err(|e| format!("{e:?}"))
}

fn exchange_review(
    client: &SpeculosClient,
    commands: &[LedgerApduCommand],
    reject: bool,
    artifacts: &str,
    name: &str,
) -> Result<(Vec<Vec<u8>>, Vec<String>), String> {
    let mut responses = vec![];
    let mut screens = vec![];
    for command in commands {
        let review = matches!(command.ins, 0x56 | 0x58) && command.p2 == 1;
        let worker = review.then(|| {
            let client = client.clone();
            thread::spawn(move || {
                let mut screens = vec![];
                let started = std::time::Instant::now();
                while started.elapsed() < Duration::from_secs(90) {
                    let screen = client.current_screen_text()?;
                    if screens.last() != Some(&screen) {
                        println!("device_screen={screen}");
                        screens.push(screen.clone());
                    }
                    let lower = screen.to_ascii_lowercase();
                    if lower == "continue" {
                        client.press_button("both")?;
                    } else if lower.contains("approve")
                        || lower.contains("accept")
                        || lower.contains("sign transaction")
                    {
                        if reject {
                            client.press_button("right")?;
                        } else {
                            client.press_button("both")?;
                            return Ok(screens);
                        }
                    } else if reject && matches!(lower.as_str(), "reject transaction" | "close") {
                        client.press_button("both")?;
                        return Ok(screens);
                    } else if lower.contains("review")
                        || lower.contains("transaction")
                        || screens.len() > 1
                    {
                        client.press_button("right")?;
                    }
                    thread::sleep(Duration::from_millis(150));
                }
                Err("Timed out navigating device review".to_string())
            })
        });
        println!(
            "sending ins={:02x} p1={:02x} p2={:02x} len={}",
            command.ins,
            command.p1,
            command.p2,
            command.data.len()
        );
        let response = client.exchange_apdu(command);
        if let Some(worker) = worker {
            screens = worker.join().map_err(|_| "Review worker panicked")??;
        }
        let response = response?;
        let status = response_status(&response)?;
        println!("response_status={status:#06x}");
        responses.push(response);
        if status != 0x9000 {
            break;
        }
    }
    fs::write(
        PathBuf::from(artifacts).join(format!("{name}-screens.json")),
        serde_json::to_vec_pretty(&screens).map_err(|e| e.to_string())?,
    )
    .map_err(|e| e.to_string())?;
    Ok((responses, screens))
}
