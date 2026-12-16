//! Byte-exact serializer for the Ledger Zcash app's compact PCZT APDU subset.

use zcash_protocol::consensus::BranchId;

use super::limits::ensure_count;
use super::parse::{
    Bip32Derivation, Global, IronwoodBundle, ParsedPczt, ShieldedAction, ShieldedBundle,
    TransparentInput, TransparentOutput, LEDGER_APP_UPDATE_REQUIRED, LEDGER_MEMO_HASH_UNSUPPORTED,
    LEDGER_NU8_APP_UPDATE_REQUIRED,
};
use super::LedgerAppSupport;

pub(super) const MAX_PACKET_SIZE: usize = 255;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct CommandPackets {
    pub instruction: u8,
    pub packets: Vec<Vec<u8>>,
    pub finishes_pczt: bool,
}

pub(super) fn serialize_pczt(
    pczt: &ParsedPczt,
    app_support: LedgerAppSupport,
) -> Result<Vec<CommandPackets>, String> {
    if !app_support.memo_hash && pczt.memo_reaches_hash_path {
        return Err(LEDGER_MEMO_HASH_UNSUPPORTED.into());
    }
    // Older apps answer these with a generic IncorrectData; name the update instead.
    if !app_support.nu7_branch && pczt.global.consensus_branch_id == u32::from(BranchId::Nu7) {
        return Err(LEDGER_APP_UPDATE_REQUIRED.into());
    }
    // Before the Orchard check, so an app older than 3.10.0 is told to reach 3.12.0.
    if !app_support.nu8_branch && pczt.global.consensus_branch_id == u32::from(BranchId::Nu8) {
        return Err(LEDGER_NU8_APP_UPDATE_REQUIRED.into());
    }
    if !app_support.orchard_to_ironwood && spends_orchard_into_ironwood(pczt) {
        return Err(LEDGER_APP_UPDATE_REQUIRED.into());
    }
    let is_v6 = pczt.global.tx_version >= 6;
    let mut commands = vec![
        CommandPackets {
            instruction: 0x52,
            packets: vec![serialize_header(&pczt.global)],
            finishes_pczt: false,
        },
        CommandPackets {
            instruction: 0x53,
            packets: serialize_transparent_inputs(&pczt.transparent_inputs)?,
            finishes_pczt: false,
        },
        CommandPackets {
            instruction: 0x54,
            packets: serialize_transparent_outputs(
                &pczt.transparent_outputs,
                app_support.user_address,
            )?,
            finishes_pczt: false,
        },
        CommandPackets {
            instruction: 0x56,
            packets: serialize_orchard_bundle(
                pczt.orchard_bundle.as_ref(),
                app_support.user_address,
            )?,
            finishes_pczt: !is_v6,
        },
    ];

    if is_v6 {
        commands.push(CommandPackets {
            instruction: 0x58,
            packets: serialize_ironwood_bundle(
                pczt.ironwood_bundle.as_ref(),
                app_support.user_address,
            )?,
            finishes_pczt: true,
        });
    }

    Ok(commands)
}

pub(super) fn serialize_transparent_inputs(
    inputs: &[TransparentInput],
) -> Result<Vec<Vec<u8>>, String> {
    ensure_count(
        "transparent inputs",
        inputs.len(),
        super::limits::MAX_TRANSPARENT_INPUTS,
    )?;
    let mut packets = vec![compact_size(inputs.len())?];

    for input in inputs {
        let mut small_fields = Vec::with_capacity(49);
        small_fields.extend_from_slice(&input.prevout_txid);
        push_u32_le(&mut small_fields, input.prevout_index);
        push_optional_u32_le(&mut small_fields, input.sequence);
        small_fields.extend_from_slice(&input.value.to_le_bytes());
        packets.push(small_fields);

        packets.extend(field_packets(&input.script_pubkey)?);

        let mut signing_fields = vec![input.sighash_type];
        signing_fields.extend_from_slice(&serialize_bip32_derivation(Some(&input.derivation))?);
        ensure_packet_size(&signing_fields)?;
        packets.push(signing_fields);
    }

    Ok(packets)
}

fn spends_orchard_into_ironwood(pczt: &ParsedPczt) -> bool {
    pczt.orchard_bundle
        .as_ref()
        .is_some_and(|bundle| bundle.actions.iter().any(|action| action.spend_value != 0))
        && pczt
            .ironwood_bundle
            .as_ref()
            .is_some_and(|bundle| bundle.actions.iter().any(|action| action.action.value != 0))
}

pub(super) fn serialize_header(global: &Global) -> Vec<u8> {
    let mut bytes = Vec::with_capacity(34);
    bytes.extend_from_slice(b"PCZT");
    // The device's PCZT format version follows the transaction version.
    let version = match global.tx_version {
        7.. => 3,
        6 => 2,
        _ => 1,
    };
    push_u32_le(&mut bytes, version);
    push_u32_le(&mut bytes, global.tx_version);
    push_u32_le(&mut bytes, global.version_group_id);
    push_u32_le(&mut bytes, global.consensus_branch_id);
    match global.fallback_lock_time {
        Some(value) => {
            bytes.push(1);
            push_u32_le(&mut bytes, value);
        }
        None => bytes.push(0),
    }
    push_u32_le(&mut bytes, global.expiry_height);
    push_u32_le(&mut bytes, global.coin_type);
    bytes.push(global.tx_modifiable);
    bytes
}

pub(super) fn serialize_transparent_outputs(
    outputs: &[TransparentOutput],
    user_address: bool,
) -> Result<Vec<Vec<u8>>, String> {
    ensure_count(
        "transparent outputs",
        outputs.len(),
        super::limits::MAX_TRANSPARENT_OUTPUTS,
    )?;
    let mut packets = vec![compact_size(outputs.len())?];

    for output in outputs {
        packets.push(output.value.to_le_bytes().to_vec());
        packets.extend(field_packets(&output.script_pubkey)?);
        let mut metadata = serialize_bip32_derivation(output.derivation.as_ref())?;
        if user_address && output.derivation.is_none() && output.value != 0 {
            if let Some(address) = &output.user_address {
                metadata.reserve_exact(address.encoded_len());
                address.append_to(&mut metadata);
            }
        }
        ensure_packet_size(&metadata)?;
        packets.push(metadata);
    }

    Ok(packets)
}

fn serialize_orchard_bundle(
    bundle: Option<&ShieldedBundle>,
    user_address: bool,
) -> Result<Vec<Vec<u8>>, String> {
    let Some(bundle) = bundle else {
        return Ok(vec![vec![0]]);
    };
    let actions = bundle.actions.iter().collect::<Vec<_>>();
    serialize_shielded_bundle(
        &actions,
        bundle.flags,
        bundle.value_balance,
        &bundle.anchor,
        |_| None,
        user_address,
    )
}

pub(super) fn serialize_ironwood_bundle(
    bundle: Option<&IronwoodBundle>,
    user_address: bool,
) -> Result<Vec<Vec<u8>>, String> {
    let Some(bundle) = bundle else {
        return Ok(vec![vec![0]]);
    };
    let actions = bundle
        .actions
        .iter()
        .map(|item| &item.action)
        .collect::<Vec<_>>();
    serialize_shielded_bundle(
        &actions,
        bundle.flags,
        bundle.value_balance,
        &bundle.anchor,
        |index| Some(bundle.actions[index].note_plaintext_version),
        user_address,
    )
}

fn serialize_shielded_bundle(
    actions: &[&ShieldedAction],
    flags: u8,
    value_balance: i128,
    anchor: &[u8; 32],
    note_version: impl Fn(usize) -> Option<u8>,
    user_address: bool,
) -> Result<Vec<Vec<u8>>, String> {
    ensure_count(
        "shielded actions",
        actions.len(),
        super::limits::MAX_SHIELDED_ACTIONS_PER_POOL,
    )?;
    let mut packets = vec![compact_size(actions.len())?];
    if actions.is_empty() {
        return Ok(packets);
    }

    for (index, action) in actions.iter().enumerate() {
        serialize_shielded_action(action, note_version(index), &mut packets, user_address)?;
    }

    let magnitude = u64::try_from(value_balance.unsigned_abs())
        .map_err(|_| "Shielded value balance exceeds Ledger's u64 range")?;
    let mut trailer = Vec::with_capacity(42);
    trailer.push(flags);
    trailer.extend_from_slice(&magnitude.to_le_bytes());
    trailer.push(u8::from(value_balance.is_negative()));
    trailer.extend_from_slice(anchor);
    packets.push(trailer);
    Ok(packets)
}

fn serialize_shielded_action(
    action: &ShieldedAction,
    note_plaintext_version: Option<u8>,
    packets: &mut Vec<Vec<u8>>,
    user_address: bool,
) -> Result<(), String> {
    let mut spend = Vec::with_capacity(243);
    spend.extend_from_slice(&action.cv_net);
    spend.extend_from_slice(&action.nullifier);
    spend.extend_from_slice(&action.rk);
    spend.extend_from_slice(&action.spend_recipient);
    spend.extend_from_slice(&action.spend_value.to_le_bytes());
    spend.extend_from_slice(&action.spend_rho);
    spend.extend_from_slice(&action.spend_rseed);
    spend.extend_from_slice(&action.alpha);
    packets.push(spend);

    let mut derivation = Vec::with_capacity(33 + action.signing_path.len() * 4);
    // Keep account metadata local; firmware derives keys from the path.
    derivation.extend_from_slice(&[0; 32]);
    derivation.extend_from_slice(&pack_derivation_path(&action.signing_path)?);
    packets.push(derivation);

    let mut output = Vec::with_capacity(64);
    output.extend_from_slice(&action.cmx);
    output.extend_from_slice(&action.ephemeral_key);
    packets.push(output);
    packets.extend(field_packets(&action.enc_ciphertext)?);
    packets.extend(field_packets(&action.out_ciphertext)?);

    let address = action
        .user_address
        .as_ref()
        .filter(|_| user_address && action.value != 0);
    let mut metadata = Vec::with_capacity(
        115 + usize::from(note_plaintext_version.is_some())
            + address.map_or(0, |a| a.encoded_len()),
    );
    metadata.extend_from_slice(&action.recipient);
    metadata.extend_from_slice(&action.value.to_le_bytes());
    metadata.extend_from_slice(&action.rseed);
    metadata.extend_from_slice(&action.rcv);
    if let Some(version) = note_plaintext_version {
        metadata.push(version);
    }
    if let Some(address) = address {
        address.append_to(&mut metadata);
    }
    ensure_packet_size(&metadata)?;
    packets.push(metadata);

    Ok(())
}

fn serialize_bip32_derivation(derivation: Option<&Bip32Derivation>) -> Result<Vec<u8>, String> {
    let Some(derivation) = derivation else {
        return Ok(vec![0]);
    };

    let mut bytes = vec![1];
    bytes.extend_from_slice(&derivation.pubkey);
    // The wire fingerprint is not used by the device for key validation.
    bytes.extend_from_slice(&[0; 32]);
    bytes.extend_from_slice(&pack_derivation_path(&derivation.signing_path)?);
    ensure_packet_size(&bytes)?;
    Ok(bytes)
}

pub(super) fn pack_derivation_path(path: &[u32]) -> Result<Vec<u8>, String> {
    let path_len = u8::try_from(path.len()).map_err(|_| "Ledger derivation path is too long")?;
    let mut bytes = Vec::with_capacity(1 + path.len() * 4);
    bytes.push(path_len);
    for component in path {
        bytes.extend_from_slice(&component.to_be_bytes());
    }
    ensure_packet_size(&bytes)?;
    Ok(bytes)
}

fn field_packets(field: &[u8]) -> Result<Vec<Vec<u8>>, String> {
    let mut bytes = compact_size(field.len())?;
    bytes.extend_from_slice(field);
    Ok(bytes
        .chunks(MAX_PACKET_SIZE)
        .map(|chunk| chunk.to_vec())
        .collect())
}

pub(super) fn compact_size(value: usize) -> Result<Vec<u8>, String> {
    if value < 253 {
        return Ok(vec![value as u8]);
    }
    if value <= u16::MAX as usize {
        let mut bytes = vec![253];
        bytes.extend_from_slice(&(value as u16).to_le_bytes());
        return Ok(bytes);
    }
    if value <= u32::MAX as usize {
        let mut bytes = vec![254];
        bytes.extend_from_slice(&(value as u32).to_le_bytes());
        return Ok(bytes);
    }
    let value = u64::try_from(value).map_err(|_| "Length exceeds CompactSize range")?;
    let mut bytes = vec![255];
    bytes.extend_from_slice(&value.to_le_bytes());
    Ok(bytes)
}

fn ensure_packet_size(packet: &[u8]) -> Result<(), String> {
    if packet.len() > MAX_PACKET_SIZE {
        Err(format!(
            "Ledger APDU payload exceeds {MAX_PACKET_SIZE} bytes: {}",
            packet.len()
        ))
    } else {
        Ok(())
    }
}

pub(super) fn packet_p1(index: usize, total: usize) -> u8 {
    if index == 0 {
        0x00
    } else if index == total - 1 {
        0x01
    } else {
        0x80
    }
}

pub(super) fn packet_p2(index: usize, total: usize, finishes_pczt: bool) -> u8 {
    if finishes_pczt && index == total - 1 {
        0x01
    } else {
        0x00
    }
}

fn push_u32_le(bytes: &mut Vec<u8>, value: u32) {
    bytes.extend_from_slice(&value.to_le_bytes());
}

fn push_optional_u32_le(bytes: &mut Vec<u8>, value: Option<u32>) {
    match value {
        Some(value) => {
            bytes.push(1);
            push_u32_le(bytes, value);
        }
        None => bytes.push(0),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wallet::ledger::parse::IronwoodAction;

    fn assert_boundary(
        serialize: impl Fn(usize) -> Result<Vec<Vec<u8>>, String>,
        maximum: usize,
        label: &str,
    ) {
        assert!(serialize(maximum - 1).is_ok());
        assert!(serialize(maximum).is_ok());
        assert_eq!(
            serialize(maximum + 1).unwrap_err(),
            format!(
                "ledger_capacity: Ledger supports at most {maximum} {label}; found {}",
                maximum + 1
            )
        );
    }

    fn global(tx_version: u32) -> Global {
        Global {
            tx_version,
            version_group_id: 0x26a7_270a,
            consensus_branch_id: 0xc2d6_d0b4,
            fallback_lock_time: None,
            expiry_height: 0,
            coin_type: 133,
            tx_modifiable: 0,
        }
    }

    fn transparent_input() -> TransparentInput {
        TransparentInput {
            prevout_txid: [0x58; 32],
            prevout_index: 7,
            sequence: Some(0),
            value: 81_630_485,
            script_pubkey: hex::decode("76a914ca3ba17907dde979bf4e88f5c1be0ddf0847b25d88ac")
                .unwrap(),
            sighash_type: 1,
            derivation: Bip32Derivation {
                signing_path: vec![0x8000_002c, 0x8000_0085, 0x8000_0000, 0, 2],
                pubkey: hex::decode(
                    "0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798",
                )
                .unwrap()
                .try_into()
                .unwrap(),
                seed_fingerprint: [0x11; 32],
            },
        }
    }

    fn transparent_output() -> TransparentOutput {
        TransparentOutput {
            value: 1,
            script_pubkey: transparent_input().script_pubkey,
            derivation: None,
            user_address: None,
        }
    }

    fn shielded_action() -> ShieldedAction {
        ShieldedAction {
            cv_net: [0; 32],
            nullifier: [0; 32],
            rk: [0; 32],
            spend_recipient: [0; 43],
            spend_value: 0,
            spend_rho: [0; 32],
            spend_rseed: [0; 32],
            alpha: [0; 32],
            signing_path: vec![],
            seed_fingerprint: [0; 32],
            cmx: [0; 32],
            ephemeral_key: [0; 32],
            enc_ciphertext: vec![],
            out_ciphertext: vec![],
            recipient: [0; 43],
            value: 0,
            rseed: [0; 32],
            rcv: [0; 32],
            user_address: None,
        }
    }

    #[test]
    fn shielded_user_address_tail_follows_rcv_and_the_ironwood_version_byte() {
        use zcash_address::unified::{Address, Encoding, Receiver, Revision, Uitem};
        use zcash_protocol::consensus::NetworkType;
        let paid = Receiver::Orchard([7; 43]);
        let original = Address::try_from_items(
            Revision::R0,
            vec![
                Uitem::Data(paid.clone()),
                Uitem::Data(Receiver::Sapling([8; 43])),
            ],
        )
        .unwrap()
        .encode(&NetworkType::Main);
        let mut action = shielded_action();
        action.value = 1;
        action.recipient = [7; 43];
        action.user_address =
            super::super::user_address::checked_user_address(Some(&original), paid, 133).unwrap();
        for version in [None, Some(3)] {
            let mut old = Vec::new();
            let mut new = Vec::new();
            serialize_shielded_action(&action, version, &mut old, false).unwrap();
            serialize_shielded_action(&action, version, &mut new, true).unwrap();
            assert_eq!(old.len(), new.len(), "no extra device round trip");
            assert_eq!(&old[..old.len() - 1], &new[..new.len() - 1]);
            let mut expected = old.last().unwrap().clone();
            if version.is_some() {
                assert_eq!(expected[115], 3);
            }
            expected.extend_from_slice(&[2, 44, 2]);
            expected.extend_from_slice(&[8; 43]);
            assert_eq!(new.last().unwrap(), &expected);
            assert!(new.iter().all(|packet| packet.len() <= MAX_PACKET_SIZE));
        }
        action.value = 0;
        let mut packets = Vec::new();
        serialize_shielded_action(&action, Some(3), &mut packets, true).unwrap();
        assert_eq!(
            packets.last().unwrap().len(),
            116,
            "dummy carries no extension"
        );
    }

    #[test]
    fn transparent_user_address_is_version_gated_and_never_attached_to_change() {
        use zcash_address::unified::{Address, Encoding, Receiver, Revision, Uitem};
        use zcash_protocol::consensus::NetworkType;
        let paid = Receiver::P2pkh([9; 20]);
        let original = Address::try_from_items(
            Revision::R0,
            vec![
                Uitem::Data(paid.clone()),
                Uitem::Data(Receiver::Orchard([7; 43])),
            ],
        )
        .unwrap()
        .encode(&NetworkType::Main);
        let mut output = transparent_output();
        output.user_address =
            super::super::user_address::checked_user_address(Some(&original), paid, 133).unwrap();
        let old = serialize_transparent_outputs(&[output.clone()], false).unwrap();
        let new = serialize_transparent_outputs(&[output.clone()], true).unwrap();
        assert_eq!(old.len(), new.len());
        assert_eq!(old.last().unwrap(), &[0]);
        assert_eq!(
            new.last().unwrap(),
            &[vec![0, 2, 44, 3], vec![7; 43]].concat()
        );
        output.derivation = Some(transparent_input().derivation);
        assert_eq!(
            serialize_transparent_outputs(&[output.clone()], true).unwrap(),
            serialize_transparent_outputs(&[output], false).unwrap()
        );
    }

    #[test]
    fn category_limits_match_ledger_zcash_3_9_3() {
        assert_eq!(
            (
                super::super::limits::MAX_TRANSPARENT_INPUTS,
                super::super::limits::MAX_TRANSPARENT_OUTPUTS,
                super::super::limits::MAX_SHIELDED_ACTIONS_PER_POOL,
            ),
            (32, 10, 32),
        );
        assert_boundary(
            |count| serialize_transparent_inputs(&vec![transparent_input(); count]),
            super::super::limits::MAX_TRANSPARENT_INPUTS,
            "transparent inputs",
        );
        assert_boundary(
            |count| serialize_transparent_outputs(&vec![transparent_output(); count], false),
            super::super::limits::MAX_TRANSPARENT_OUTPUTS,
            "transparent outputs",
        );
        assert_boundary(
            |count| {
                serialize_orchard_bundle(
                    Some(&ShieldedBundle {
                        actions: vec![shielded_action(); count],
                        flags: 0,
                        value_balance: 0,
                        anchor: [0; 32],
                    }),
                    false,
                )
            },
            super::super::limits::MAX_SHIELDED_ACTIONS_PER_POOL,
            "shielded actions",
        );
        assert_boundary(
            |count| {
                serialize_ironwood_bundle(
                    Some(&IronwoodBundle {
                        actions: vec![
                            IronwoodAction {
                                action: shielded_action(),
                                note_plaintext_version: 3,
                            };
                            count
                        ],
                        flags: 0,
                        value_balance: 0,
                        anchor: [0; 32],
                    }),
                    false,
                )
            },
            super::super::limits::MAX_SHIELDED_ACTIONS_PER_POOL,
            "shielded actions",
        );

        assert!(serialize_pczt(
            &ParsedPczt {
                global: global(6),
                transparent_inputs: vec![],
                transparent_outputs: vec![],
                memo_reaches_hash_path: false,
                orchard_bundle: Some(ShieldedBundle {
                    actions: vec![shielded_action(); 32],
                    flags: 0,
                    value_balance: 0,
                    anchor: [0; 32],
                }),
                ironwood_bundle: Some(IronwoodBundle {
                    actions: vec![
                        IronwoodAction {
                            action: shielded_action(),
                            note_plaintext_version: 3,
                        };
                        32
                    ],
                    flags: 0,
                    value_balance: 0,
                    anchor: [0; 32],
                }),
            },
            LedgerAppSupport::NEWEST
        )
        .is_ok());
    }

    #[test]
    fn header_selects_pczt_version_from_transaction_version() {
        let v5 = serialize_header(&global(5));
        let v6 = serialize_header(&global(6));
        assert_eq!(&v5[..8], b"PCZT\x01\x00\x00\x00");
        assert_eq!(&v6[..8], b"PCZT\x02\x00\x00\x00");
    }

    #[test]
    fn v6_command_order_includes_empty_ironwood_bundle() {
        let commands = serialize_pczt(
            &ParsedPczt {
                global: global(6),
                transparent_inputs: vec![],
                transparent_outputs: vec![],
                orchard_bundle: None,
                ironwood_bundle: None,
                memo_reaches_hash_path: false,
            },
            LedgerAppSupport::NEWEST,
        )
        .unwrap();

        assert_eq!(
            commands
                .iter()
                .map(|command| command.instruction)
                .collect::<Vec<_>>(),
            vec![0x52, 0x53, 0x54, 0x56, 0x58]
        );
        assert_eq!(commands.last().unwrap().packets, vec![vec![0]]);
        assert!(commands.last().unwrap().finishes_pczt);
    }

    #[test]
    fn nu7_branch_needs_an_app_that_accepts_it() {
        let pczt = |branch: BranchId| ParsedPczt {
            global: Global {
                consensus_branch_id: branch.into(),
                ..global(6)
            },
            transparent_inputs: vec![],
            transparent_outputs: vec![],
            orchard_bundle: None,
            ironwood_bundle: None,
            memo_reaches_hash_path: false,
        };
        let before_3_10 = LedgerAppSupport {
            memo_hash: true,
            nu7_branch: false,
            orchard_to_ironwood: false,
            user_address: false,
            nu8_branch: false,
        };

        assert_eq!(
            serialize_pczt(&pczt(BranchId::Nu7), before_3_10).unwrap_err(),
            LEDGER_APP_UPDATE_REQUIRED
        );
        assert!(serialize_pczt(&pczt(BranchId::Nu6_3), before_3_10).is_ok());
        assert!(serialize_pczt(&pczt(BranchId::Nu7), LedgerAppSupport::NEWEST).is_ok());
    }

    #[test]
    fn nu8_branch_needs_an_app_that_accepts_it() {
        let pczt = |branch: BranchId, orchard_spend| ParsedPczt {
            global: Global {
                consensus_branch_id: branch.into(),
                ..global(6)
            },
            transparent_inputs: vec![],
            transparent_outputs: vec![],
            orchard_bundle: Some(ShieldedBundle {
                actions: vec![ShieldedAction {
                    spend_value: orchard_spend,
                    value: 0,
                    ..shielded_action()
                }],
                flags: 0,
                value_balance: 0,
                anchor: [0; 32],
            }),
            ironwood_bundle: Some(IronwoodBundle {
                actions: vec![IronwoodAction {
                    action: ShieldedAction {
                        spend_value: 0,
                        value: 90_000,
                        ..shielded_action()
                    },
                    note_plaintext_version: 3,
                }],
                flags: 0,
                value_balance: 0,
                anchor: [0; 32],
            }),
            memo_reaches_hash_path: false,
        };
        let app_3_11_3 = LedgerAppSupport {
            nu8_branch: false,
            ..LedgerAppSupport::NEWEST
        };
        let app_3_9_4 = LedgerAppSupport {
            memo_hash: true,
            ..LedgerAppSupport::OLDEST
        };

        assert_eq!(
            serialize_pczt(&pczt(BranchId::Nu8, 0), app_3_11_3).unwrap_err(),
            LEDGER_NU8_APP_UPDATE_REQUIRED
        );
        assert!(serialize_pczt(&pczt(BranchId::Nu7, 0), app_3_11_3).is_ok());
        assert!(serialize_pczt(&pczt(BranchId::Nu8, 0), LedgerAppSupport::NEWEST).is_ok());
        // An app older than 3.10.0 is told to reach 3.12.0, not 3.10.0.
        assert_eq!(
            serialize_pczt(&pczt(BranchId::Nu8, 100_000), app_3_9_4).unwrap_err(),
            LEDGER_NU8_APP_UPDATE_REQUIRED
        );
        assert!(serialize_pczt(&pczt(BranchId::Nu8, 100_000), LedgerAppSupport::NEWEST).is_ok());
    }

    #[test]
    fn orchard_into_ironwood_needs_an_app_that_signs_it() {
        let action = |spend_value, value| ShieldedAction {
            spend_value,
            value,
            ..shielded_action()
        };
        let pczt = |orchard_spend| ParsedPczt {
            global: global(6),
            transparent_inputs: vec![],
            transparent_outputs: vec![],
            orchard_bundle: Some(ShieldedBundle {
                actions: vec![action(orchard_spend, 0)],
                flags: 0,
                value_balance: 0,
                anchor: [0; 32],
            }),
            ironwood_bundle: Some(IronwoodBundle {
                actions: vec![IronwoodAction {
                    action: action(0, 90_000),
                    note_plaintext_version: 3,
                }],
                flags: 0,
                value_balance: 0,
                anchor: [0; 32],
            }),
            memo_reaches_hash_path: false,
        };
        let before_3_10 = LedgerAppSupport {
            memo_hash: true,
            nu7_branch: true,
            orchard_to_ironwood: false,
            user_address: false,
            nu8_branch: false,
        };

        assert_eq!(
            serialize_pczt(&pczt(100_000), before_3_10).unwrap_err(),
            LEDGER_APP_UPDATE_REQUIRED
        );
        // Padding with no Orchard value is not a crossing.
        assert!(serialize_pczt(&pczt(0), before_3_10).is_ok());
        assert!(serialize_pczt(&pczt(100_000), LedgerAppSupport::NEWEST).is_ok());
    }

    #[test]
    fn compact_size_matches_zcash_encoding() {
        assert_eq!(compact_size(252).unwrap(), vec![0xfc]);
        assert_eq!(compact_size(580).unwrap(), vec![0xfd, 0x44, 0x02]);
    }

    #[test]
    fn large_fields_are_split_at_apdu_limit() {
        let packets = field_packets(&vec![0x11; 580]).unwrap();
        assert_eq!(packets.len(), 3);
        assert_eq!(packets[0].len(), 255);
        assert_eq!(&packets[0][..3], &[0xfd, 0x44, 0x02]);
        assert_eq!(packets.iter().map(Vec::len).sum::<usize>(), 583);
    }

    #[test]
    fn derivation_paths_use_big_endian_components() {
        let path = pack_derivation_path(&[0x8000_0020, 0x8000_0085, 0x8000_0000]).unwrap();
        assert_eq!(hex::encode(path), "03800000208000008580000000");
    }

    #[test]
    fn packet_framing_matches_ledger_contract() {
        assert_eq!(packet_p1(0, 1), 0x00);
        assert_eq!(packet_p1(0, 3), 0x00);
        assert_eq!(packet_p1(1, 3), 0x80);
        assert_eq!(packet_p1(2, 3), 0x01);
        assert_eq!(packet_p2(2, 3, true), 0x01);
        assert_eq!(packet_p2(1, 3, true), 0x00);
    }

    #[test]
    fn transparent_input_packets_match_device_protocol() {
        let packets = serialize_transparent_inputs(&[transparent_input()]).unwrap();

        assert_eq!(packets.len(), 4);
        assert_eq!(packets[0], vec![1]);

        let mut expected_small_fields = vec![0x58; 32];
        expected_small_fields.extend_from_slice(&7u32.to_le_bytes());
        expected_small_fields.push(1);
        expected_small_fields.extend_from_slice(&0u32.to_le_bytes());
        expected_small_fields.extend_from_slice(&81_630_485u64.to_le_bytes());
        assert_eq!(packets[1], expected_small_fields);

        assert_eq!(packets[2][0], 25);
        assert_eq!(
            &packets[2][1..],
            transparent_input().script_pubkey.as_slice()
        );

        assert_eq!(packets[3][0], 1);
        assert_eq!(packets[3][1], 1);
        assert_eq!(&packets[3][2..35], &transparent_input().derivation.pubkey);
        assert_eq!(&packets[3][35..67], &[0; 32]);
        assert_eq!(transparent_input().derivation.seed_fingerprint, [0x11; 32]);
        assert_eq!(packets[3][67], 5);
        assert_eq!(
            hex::encode(&packets[3][68..]),
            "8000002c80000085800000000000000000000002"
        );
    }

    #[test]
    fn transparent_input_packets_encode_empty_bundle() {
        assert_eq!(serialize_transparent_inputs(&[]).unwrap(), vec![vec![0]]);
    }

    #[test]
    fn shielded_wire_fingerprint_is_zero_without_mutating_local_metadata() {
        let mut action = shielded_action();
        action.seed_fingerprint = [0x22; 32];
        action.signing_path = vec![0x8000_0020, 0x8000_0085, 0x8000_0007];
        let mut packets = Vec::new();
        serialize_shielded_action(&action, None, &mut packets, false).unwrap();
        assert_eq!(&packets[1][..32], &[0; 32]);
        assert_eq!(
            &packets[1][32..],
            pack_derivation_path(&action.signing_path)
                .unwrap()
                .as_slice()
        );
        assert_eq!(action.seed_fingerprint, [0x22; 32]);
    }

    #[test]
    fn transparent_input_packets_accept_the_ledger_limit() {
        assert!(serialize_transparent_inputs(&vec![
            transparent_input();
            super::super::limits::MAX_TRANSPARENT_INPUTS
        ])
        .is_ok());
    }
}
