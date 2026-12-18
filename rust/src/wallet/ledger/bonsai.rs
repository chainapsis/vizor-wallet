//! Ledger signing of Bonsai (PQ transparent) payments, built only with the
//! `bonsai-hardware` feature. The APDUs follow the Zcash app's `BONSAI_APDU.md`
//! and `PCZT_APDU.md`; see `docs/ledger/bonsai.md` for the wallet side.
//!
//! The device derives a Bonsai key for `(account, index)` from its seed. Key
//! setup streams the key's 512 top-tree leaves, which the wallet keeps: each
//! signature later needs the path from one leaf to the root, and the device
//! keeps only the root.

use pczt::v3::Pczt;
use transparent::pq::{single_key, ParameterSet};
use zcash_primitives::transaction::Transaction;

use super::{
    apdu::ledger_status_word,
    parse::{convert_transparent_output, Global},
    serializer::{
        compact_size, packet_p1, packet_p2, serialize_header, serialize_transparent_outputs,
        CommandPackets, MAX_PACKET_SIZE,
    },
};

/// The most PQ inputs the device reviews in one payment.
pub(crate) const MAX_PQ_INPUTS: usize = 32;
const MAX_PQ_OUTPUTS: usize = 10;

const INS_PCZT_HEADER: u8 = 0x52;
const INS_PCZT_TRANSPARENT_INPUT: u8 = 0x53;
const INS_PCZT_TRANSPARENT_OUTPUT: u8 = 0x54;
const INS_PCZT_PQ_OUTPUT: u8 = 0x5a;
const INS_PCZT_PQ_INPUT: u8 = 0x5b;
const INS_PCZT_SIGN_PQ: u8 = 0x5c;
const INS_PCZT_SIGN_PQ_PATH: u8 = 0x5d;
const INS_PCZT_SIGN_PQ_NEXT: u8 = 0x5e;
const INS_BONSAI_KEY_SETUP: u8 = 0x60;
pub(super) const INS_BONSAI_TOP_LEAVES: u8 = 0x61;
pub(super) const INS_BONSAI_KEY: u8 = 0x62;

const NODE: usize = 20;
const LIVE_HEIGHT: usize = 9;
const LIVE_LEAVES: usize = 1 << LIVE_HEIGHT;
const UPPER_SIBLINGS: usize = 7;
const LEAF_REPLIES: usize = LIVE_LEAVES.div_ceil(12);
const PUBLIC_KEY: usize = 2 * NODE;
const TAG: usize = 32;
/// The stored tree: the 512 live leaves, then the 7 siblings above them.
pub(crate) const TREE: usize = (LIVE_LEAVES + UPPER_SIBLINGS) * NODE;
const SIGNATURE: usize = 7812;

const REVIEW_REFUSED: &str = "ledger_status_6985: Ledger refused the payment. It was either \
rejected on the device, or the device showed \"Transaction cannot be verified\" because the \
payment is larger than it can review.";

/// One APDU round trip with the Zcash app. Status words other than success are
/// returned as errors in `apdu::map_status_word`'s form.
pub(crate) trait Device {
    /// Only a complete signature counts as progress toward finishing a payment.
    fn signature_received(&mut self) -> Result<(), String>;

    /// Sends one command with CLA `0xE0` and returns its response data.
    fn exchange(&self, ins: u8, p1: u8, p2: u8, data: Vec<u8>) -> Result<Vec<u8>, String>;
}

/// A Bonsai key the device set up, with the top tree its signatures need.
#[derive(Clone, PartialEq, Eq)]
pub(crate) struct LedgerBonsaiKey {
    pub account: u32,
    pub index: u32,
    pub public_key: [u8; PUBLIC_KEY],
    /// Shows the device it set this key up, so it trusts the key without a new setup.
    pub tag: [u8; TAG],
    tree: Vec<u8>,
}

impl std::fmt::Debug for LedgerBonsaiKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("LedgerBonsaiKey")
            .field("account", &self.account)
            .field("index", &self.index)
            .finish_non_exhaustive()
    }
}

impl LedgerBonsaiKey {
    /// Accepts a key only when its stored tree hashes to the public key's root.
    pub(crate) fn new(
        account: u32,
        index: u32,
        public_key: [u8; PUBLIC_KEY],
        tag: [u8; TAG],
        tree: Vec<u8>,
    ) -> Result<Self, String> {
        let key = Self::stored(account, index, public_key, tag, tree)?;
        if key.root() != key.public_key[NODE..] {
            return Err("Ledger Bonsai key tree does not hash to its public key".into());
        }
        Ok(key)
    }

    /// A key read back from wallet storage. Its tree was checked when the
    /// device set it up, and the device checks every path it is sent.
    pub(crate) fn stored(
        account: u32,
        index: u32,
        public_key: [u8; PUBLIC_KEY],
        tag: [u8; TAG],
        tree: Vec<u8>,
    ) -> Result<Self, String> {
        if tree.len() != TREE {
            return Err(format!(
                "Ledger Bonsai key tree has {} bytes; expected {TREE}",
                tree.len()
            ));
        }
        Ok(Self {
            account,
            index,
            public_key,
            tag,
            tree,
        })
    }

    /// The live leaves and upper siblings, as [`LedgerBonsaiKey::new`] takes them.
    pub(crate) fn tree(&self) -> &[u8] {
        &self.tree
    }

    fn upper(&self) -> impl Iterator<Item = &[u8]> {
        self.tree[LIVE_LEAVES * NODE..].chunks(NODE)
    }

    /// The live subtree's levels, from the 512 leaves up to its one root.
    fn live_levels(&self) -> Vec<Vec<[u8; NODE]>> {
        let hash = TreeHash::new(&self.public_key[..NODE]);
        let leaves = self.tree[..LIVE_LEAVES * NODE]
            .chunks(NODE)
            .map(|leaf| leaf.try_into().expect("node width"))
            .collect::<Vec<_>>();
        let mut levels = vec![leaves];
        for height in 1..=LIVE_HEIGHT {
            let below = levels.last().expect("leaves");
            let level = below
                .chunks(2)
                .enumerate()
                .map(|(index, pair)| hash.node(height, index, &[pair[0], pair[1]].concat::<u8>()))
                .collect();
            levels.push(level);
        }
        levels
    }

    /// Hashes the live root with each upper sibling, the live root being the left child.
    fn root(&self) -> [u8; NODE] {
        let hash = TreeHash::new(&self.public_key[..NODE]);
        let mut node = self.live_levels()[LIVE_HEIGHT][0];
        for (offset, sibling) in self.upper().enumerate() {
            node = hash.node(LIVE_HEIGHT + 1 + offset, 0, &[&node[..], sibling].concat());
        }
        node
    }

    /// The 16 siblings from top-tree leaf `leaf` up to the root, lowest first.
    fn top_path(&self, leaf: u16) -> Result<Vec<u8>, String> {
        let leaf = usize::from(leaf);
        if leaf >= LIVE_LEAVES {
            return Err(format!(
                "Ledger asked for top-tree leaf {leaf}, outside its 512"
            ));
        }
        let mut path = Vec::with_capacity((LIVE_HEIGHT + UPPER_SIBLINGS) * NODE);
        for (height, level) in self.live_levels()[..LIVE_HEIGHT].iter().enumerate() {
            path.extend_from_slice(&level[(leaf >> height) ^ 1]);
        }
        self.upper()
            .for_each(|sibling| path.extend_from_slice(sibling));
        Ok(path)
    }
}

/// ZPQ-B2SB-160's `H`: BLAKE2s-256 over the public seed padded to a block, a
/// hash address and the children, truncated to a node.
struct TreeHash(blake2s_simd::State);

impl TreeHash {
    /// Starts every hash of one key's tree from its public seed.
    fn new(public_seed: &[u8]) -> Self {
        let mut block = [0u8; 64];
        block[..NODE].copy_from_slice(public_seed);
        let mut state = blake2s_simd::State::new();
        state.update(&block);
        Self(state)
    }

    /// Hashes a top-tree node at `height` and `index` from its children.
    fn node(&self, height: usize, index: usize, children: &[u8]) -> [u8; NODE] {
        // Layer 2 (the top tree), tree 0, kind 2 (tree node), then 0, height, index.
        let mut address = [0u8; 22];
        address[0] = 2;
        address[9] = 2;
        address[14..18].copy_from_slice(&(height as u32).to_be_bytes());
        address[18..22].copy_from_slice(&(index as u32).to_be_bytes());
        let digest = self.0.clone().update(&address).update(children).finalize();
        digest.as_bytes()[..NODE].try_into().expect("node width")
    }
}

/// Sets up key `index` of `account` on the device and checks its tree. This
/// takes the device about 11 s on a Nano S Plus.
pub(super) fn set_up_key(
    device: &impl Device,
    account: u32,
    index: u32,
) -> Result<LedgerBonsaiKey, String> {
    let request = [account.to_be_bytes(), index.to_be_bytes()].concat();
    expect_empty(
        "key setup",
        device.exchange(INS_BONSAI_KEY_SETUP, 0, 0, request)?,
    )?;
    read_key(account, index, |last| {
        device.exchange(
            if last {
                INS_BONSAI_KEY
            } else {
                INS_BONSAI_TOP_LEAVES
            },
            0,
            0,
            Vec::new(),
        )
    })
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
pub(crate) fn export_account(
    network: crate::wallet::network::WalletNetwork,
    account: u32,
    coin: u32,
    version: &str,
    approved: impl FnOnce() -> Result<(), String>,
) -> Result<crate::wallet::keys::HardwareReceiveKey, String> {
    use super::device_account::DeviceAccountKey;
    use crate::wallet::keys;
    #[cfg(target_os = "macos")]
    if mobile::exchange_active() {
        return mobile::export_account(network, account, coin, version, approved);
    }
    let operation = super::lock_operation()?;
    let device = super::transport::LedgerTransport::connect_ufvk(operation.context())?;
    super::require_readiness_app(&device.current_app()?, version)?;
    // Read the public account identifier before review. No commands may
    // interrupt the approved stream or follow its final status screen.
    let command = DeviceAccountKey::request_for(account, coin)?;
    let identity = Device::exchange(&device, command.ins, command.p1, command.p2, command.data)?;
    let (ufvk, key) = device.run_export(|device| read_account(device, account, coin, approved))?;
    let ufvk = crate::wallet::ledger::account_identity::wallet_export(network, ufvk)?;
    let viewing_key = zcash_keys::keys::UnifiedFullViewingKey::decode(&network, &ufvk)
        .map_err(|_| "Invalid Ledger viewing key")?;
    super::device_account::verify_public_key(
        &keys::ledger_device_public_key(&viewing_key)?,
        &identity,
    )?;
    operation.context().check()?;
    Ok(keys::HardwareReceiveKey {
        ufvk,
        material: keys::PreparedReceiveKey::Ledger(key),
    })
}

fn read_account(
    device: &impl Device,
    account: u32,
    coin: u32,
    approved: impl FnOnce() -> Result<(), String>,
) -> Result<(String, LedgerBonsaiKey), String> {
    use super::apdu;
    const ACCOUNT_EXPORT: u8 = 2;
    let (first, next) = apdu::ufvk_commands(account, coin)?;
    let mut header = device
        .exchange(first.ins, first.p1, ACCOUNT_EXPORT, first.data)
        .map_err(|error| {
            if ledger_status_word(&error) == Some(0x6b00) {
                "ledger_combined_export_unsupported".to_owned()
            } else {
                error
            }
        })?;
    let expected = [
        coin.to_be_bytes(),
        account.to_be_bytes(),
        0u32.to_be_bytes(),
    ]
    .concat();
    if !header.starts_with(&expected) || header.len() < 30 || header.len() > 255 {
        return Err("Invalid Ledger account export header".into());
    }
    approved()?;
    let mut bytes = header.split_off(28);
    let length = usize::from(u16::from_be_bytes([bytes[0], bytes[1]])) + 2;
    if length <= 2 || length > apdu::UFVK_RESPONSE_LIMIT {
        return Err("Invalid Ledger viewing key length".into());
    }
    let mut page = 0u8;
    let mut more = || {
        page = page.checked_add(1).ok_or("Too many Ledger account pages")?;
        let mut data = header[12..28].to_vec();
        data.push(page);
        device.exchange(next.ins, next.p1, ACCOUNT_EXPORT, data)
    };
    while bytes.len() < length {
        let chunk = more()?;
        if chunk.len() != (length - bytes.len()).min(255) {
            return Err("Invalid Ledger viewing key chunk".into());
        }
        bytes.extend(chunk);
    }
    let ufvk = apdu::decode_ufvk_chunks(&[bytes])?;
    let key = read_key(account, 0, |_| more())?;
    Ok((ufvk, key))
}

fn read_key(
    account: u32,
    index: u32,
    mut read: impl FnMut(bool) -> Result<Vec<u8>, String>,
) -> Result<LedgerBonsaiKey, String> {
    let mut tree = Vec::with_capacity(TREE);
    for _ in 0..LEAF_REPLIES {
        let page = read(false)?;
        if page.len() != (LIVE_LEAVES * NODE - tree.len()).min(12 * NODE) {
            return Err("Invalid Ledger top-tree leaf page".into());
        }
        tree.extend(page);
    }
    if tree.len() != LIVE_LEAVES * NODE {
        return Err(format!(
            "Ledger sent {} bytes of top-tree leaves; expected {}",
            tree.len(),
            LIVE_LEAVES * NODE
        ));
    }
    let reply = read(true)?;
    if reply.len() != PUBLIC_KEY + UPPER_SIBLINGS * NODE + TAG {
        return Err(format!("Ledger Bonsai key reply has {} bytes", reply.len()));
    }
    let (public_key, rest) = reply.split_at(PUBLIC_KEY);
    let (upper, tag) = rest.split_at(UPPER_SIBLINGS * NODE);
    tree.extend_from_slice(upper);
    LedgerBonsaiKey::new(
        account,
        index,
        public_key.try_into().expect("checked length"),
        tag.try_into().expect("checked length"),
        tree,
    )
}

pub(crate) enum Funding {
    Pq(Vec<LedgerBonsaiKey>, Option<String>),
    Legacy {
        account: u32,
        keys: Vec<(u32, u32, [u8; 33])>,
        change: Option<(u32, [u8; 33])>,
    },
    Ironwood(u32),
}

pub(super) fn commands(pczt: &Pczt, source: &Funding) -> Result<Vec<CommandPackets>, String> {
    let pq = pczt.pq_transparent();
    let legacy = pczt.transparent();
    let invalid = "Unexpected Ledger funding source";
    let ironwood = pczt.spends_ironwood_notes().map_err(debug)?;
    if pczt.has_sapling_or_orchard() {
        return Err(invalid.into());
    }
    use zcash_script::script::Evaluable;
    let mut transparent_inputs = Vec::new();
    let keys: &[LedgerBonsaiKey] = match source {
        Funding::Pq(keys, _)
            if !pq.inputs().is_empty() && legacy.inputs().is_empty() && !ironwood =>
        {
            keys
        }
        Funding::Ironwood(_)
            if ironwood
                && legacy.inputs().is_empty()
                && legacy.outputs().is_empty()
                && pq.inputs().is_empty() =>
        {
            &[]
        }
        Funding::Legacy {
            account,
            keys,
            change,
        } if !keys.is_empty()
            && keys.len() == legacy.inputs().len()
            && legacy.outputs().len() == usize::from(change.is_some())
            && pq.inputs().is_empty()
            && pczt.ironwood_bundle().map_err(debug)?.is_none() =>
        {
            super::limits::ensure_count(
                "transparent inputs",
                keys.len(),
                super::limits::MAX_TRANSPARENT_INPUTS,
            )?;
            for (input, &(scope, index, pubkey)) in legacy.inputs().iter().zip(keys) {
                let sighash_type = input.sighash_type().encode();
                if sighash_type != 1 {
                    return Err("Ledger requires SIGHASH_ALL".into());
                }
                transparent_inputs.push(super::parse::TransparentInput {
                    prevout_txid: (*input.prevout_txid()).into(),
                    prevout_index: *input.prevout_index(),
                    sequence: *input.sequence(),
                    value: input.value().into_u64(),
                    script_pubkey: input.script_pubkey().to_bytes(),
                    sighash_type,
                    derivation: super::parse::Bip32Derivation {
                        signing_path: vec![
                            0x8000002c,
                            global(pczt).coin_type | 0x80000000,
                            *account | 0x80000000,
                            scope,
                            index,
                        ],
                        pubkey,
                        seed_fingerprint: [0; 32],
                    },
                });
            }
            &[]
        }
        _ => return Err(invalid.into()),
    };
    if pq.inputs().len() > MAX_PQ_INPUTS {
        return Err(too_many_inputs(pq.inputs().len()));
    }
    if pq.outputs().len() > MAX_PQ_OUTPUTS {
        return Err(format!(
            "Ledger reviews at most {MAX_PQ_OUTPUTS} Quantum-Safe outputs; this payment has {}",
            pq.outputs().len()
        ));
    }

    let inputs = pq
        .inputs()
        .iter()
        .map(|input| {
            let public_key = input_public_key(input.body().unwrap_or_default())?;
            let key = keys
                .iter()
                .find(|key| key.public_key == public_key)
                .ok_or("A Quantum-Safe coin is held by a key this Ledger has not set up")?;
            let mut entry = Vec::with_capacity(162);
            entry.extend_from_slice(input.prevout_txid().as_ref());
            entry.extend_from_slice(&input.prevout_index().to_le_bytes());
            entry.extend_from_slice(&input.sequence().unwrap_or(u32::MAX).to_le_bytes());
            entry.extend(coin_bytes(input.coin())?);
            push_key(&mut entry, key);
            Ok(entry)
        })
        .collect::<Result<Vec<_>, String>>()?;

    let outputs = pq
        .outputs()
        .iter()
        .map(|output| {
            let mut entry = coin_bytes(output.txout())?;
            match output.key_origins().values().next() {
                None => entry.push(0),
                Some(origin) => {
                    let (account, index) = crate::wallet::sync::bonsai::external_pq_key(origin)
                        .ok_or("Invalid Ledger change origin")?;
                    let key = keys
                        .iter()
                        .find(|key| key.account == account && key.index == index)
                        .ok_or("The payment's change goes to a key this Ledger has not set up")?;
                    let commitment = single_key::commitment(ParameterSet::Bonsai, &key.public_key)
                        .map_err(debug)?;
                    if *output.txout().commitment() != commitment {
                        return Err("The payment's change does not pay its Ledger key".into());
                    }
                    entry.push(1);
                    push_key(&mut entry, key);
                }
            }
            Ok(entry)
        })
        .collect::<Result<Vec<_>, String>>()?;

    let mut transparent_outputs = pczt
        .transparent()
        .outputs()
        .iter()
        .map(|output| convert_transparent_output(output, global(pczt).coin_type))
        .collect::<Result<Vec<_>, _>>()?;

    if let Funding::Legacy {
        account,
        change: Some((index, pubkey)),
        ..
    } = source
    {
        // The wallet checked the reserved internal key against the reviewed
        // script. Ledger derives it independently before hiding this output.
        let change = &mut transparent_outputs[0];
        change.user_address = None;
        change.derivation = Some(super::parse::Bip32Derivation {
            signing_path: vec![
                0x8000002c,
                global(pczt).coin_type | 0x80000000,
                *account | 0x80000000,
                1,
                *index,
            ],
            pubkey: *pubkey,
            seed_fingerprint: [0; 32],
        });
    }
    let mut commands = vec![
        CommandPackets {
            instruction: INS_PCZT_HEADER,
            packets: vec![serialize_header(&global(pczt))],
            finishes_pczt: false,
        },
        CommandPackets {
            instruction: INS_PCZT_TRANSPARENT_INPUT,
            packets: super::serializer::serialize_transparent_inputs(&transparent_inputs)?,
            finishes_pczt: false,
        },
        CommandPackets {
            instruction: INS_PCZT_TRANSPARENT_OUTPUT,
            packets: serialize_transparent_outputs(&transparent_outputs, false)?,
            finishes_pczt: false,
        },
    ];
    if let Some(bundle) = pczt.ironwood_bundle().map_err(debug)? {
        let ironwood = match source {
            Funding::Ironwood(account) => {
                super::parse::ironwood_funding(bundle, &global(pczt), *account)?
            }
            Funding::Pq(_, address) => super::parse::shielding_bundle(
                &bundle,
                &global(pczt),
                keys.first().ok_or("Missing Ledger account")?.account,
                address.as_deref().ok_or("Missing shielding address")?,
            )?,
            _ => return Err(invalid.into()),
        };
        commands.extend([
            CommandPackets {
                instruction: 0x56,
                packets: vec![compact_size(0)?],
                finishes_pczt: false,
            },
            CommandPackets {
                instruction: 0x58,
                packets: super::serializer::serialize_ironwood_bundle(Some(&ironwood), true)?,
                finishes_pczt: false,
            },
        ]);
    }
    // V7 omits the PQ input command entirely when its count is zero.
    if !inputs.is_empty() {
        commands.push(CommandPackets {
            instruction: INS_PCZT_PQ_INPUT,
            packets: pack_entries(&inputs)?,
            finishes_pczt: false,
        });
    }
    commands.push(CommandPackets {
        instruction: INS_PCZT_PQ_OUTPUT,
        packets: pack_entries(&outputs)?,
        finishes_pczt: true,
    });
    Ok(commands)
}

/// How far a Ledger Bonsai payment has got, for the progress the app shows.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum PaymentProgress {
    /// Sending the payment to the Ledger.
    Sending,
    /// The Ledger shows the payment and waits for the hold to sign.
    AwaitingApproval,
    /// The Ledger signs coin `coin`, counting from 1, of the payment's `coins`.
    Signing { coin: usize, coins: usize },
    /// The Ledger has signed every coin, and the wallet stores and broadcasts
    /// the payment.
    Broadcasting,
}

/// Sends the payment for review, then signs the selected inputs on the device.
/// Common checks every returned signature against the input's key.
pub(crate) fn sign(
    device: &mut impl Device,
    pczt: &mut Pczt,
    funding: &[Transaction],
    source: &Funding,
    progress: &dyn Fn(PaymentProgress),
) -> Result<(), String> {
    // Common's signer trusts the coins the PCZT claims, so check them against their
    // funding transactions before the device reviews the payment.
    pczt.verify_spent_coins(funding)
        .map_err(|error| format!("Invalid proposal: {error:?}"))?;
    let commands = commands(pczt, source)?;
    progress(PaymentProgress::Sending);
    for command in &commands {
        let total = command.packets.len();
        for (index, packet) in command.packets.iter().enumerate() {
            let review = command.finishes_pczt && index + 1 == total;
            if review {
                progress(PaymentProgress::AwaitingApproval);
            }
            device
                .exchange(
                    command.instruction,
                    packet_p1(index, total),
                    packet_p2(index, total, command.finishes_pczt),
                    packet.clone(),
                )
                .map_err(|error| {
                    if matches!(command.instruction, 0x56 | 0x58)
                        && (matches!(ledger_status_word(&error), Some(0x6d00 | 0x6a86 | 0x6b00))
                            // Older V7 apps expect PQ inputs immediately after transparent
                            // outputs and refuse the empty Orchard count as incorrect data.
                            || (command.instruction == 0x56 && ledger_status_word(&error) == Some(0x6a80)))
                    {
                        format!("ledger_shielding_unsupported: {error}")
                    } else if review && ledger_status_word(&error) == Some(0x6985) {
                        REVIEW_REFUSED.to_string()
                    } else {
                        format!(
                            "Ledger PCZT APDU {:#04x} packet {}/{} failed: {error}",
                            command.instruction,
                            index + 1,
                            total
                        )
                    }
                })?;
        }
    }
    let keys = match source {
        Funding::Legacy { keys, .. } => {
            return pczt
                .sign_legacy_external(keys.iter().enumerate().map(|(i, k)| (i, k.2)), |i, _| {
                    let mut reply = device.exchange(0x55, 0, i as u8, vec![])?;
                    if !(9..=73).contains(&reply.len())
                        || reply.pop() != Some(1)
                        || reply[0] & 0xfe != 0x30
                    {
                        return Err("Invalid Ledger transparent signature".to_string());
                    }
                    reply[0] = 0x30;
                    Ok(reply)
                })
                .map_err(|e| format!("Ledger transparent signing failed: {e:?}"))
        }
        Funding::Ironwood(_) => {
            let bundle = pczt
                .ironwood_bundle()
                .map_err(debug)?
                .ok_or("Missing Ironwood bundle")?;
            for (i, a) in bundle.actions().iter().enumerate() {
                if a.spend().spend_auth_sig().is_some() {
                    continue;
                }
                let signature = device
                    .exchange(0x59, 0, i as u8, vec![])?
                    .try_into()
                    .map_err(|_| "Invalid Ledger Ironwood signature")?;
                pczt.apply_ironwood_signature(i, signature).map_err(debug)?;
            }
            return Ok(());
        }
        Funding::Pq(keys, _) => keys,
    };
    let coins = pczt.pq_transparent().inputs().len();
    let mut coin = 0;
    pczt.sign_bonsai(|request| {
        let key = keys
            .iter()
            .find(|key| key.public_key[..] == *request.public_key())
            .ok_or_else(|| "Ledger has not set up this coin's key".to_string())?;
        coin += 1;
        progress(PaymentProgress::Signing { coin, coins });
        sign_input(device, key, request.pq_input()).map(Some)
    })
    .map_err(|error| format!("Ledger Quantum-Safe signing failed: {error:?}"))
}

/// Runs one input's signature: the device names a leaf, takes its path and
/// returns the 7,812-byte signature in parts.
fn sign_input(
    device: &mut impl Device,
    key: &LedgerBonsaiKey,
    input: usize,
) -> Result<Vec<u8>, String> {
    let input = u8::try_from(input).map_err(|_| "PQ input index exceeds the APDU range")?;
    let leaf = device.exchange(INS_PCZT_SIGN_PQ, 0, input, Vec::new())?;
    let leaf: [u8; 2] = leaf
        .try_into()
        .map_err(|_| "Ledger's PQ leaf reply is not 2 bytes".to_string())?;
    let path = key.top_path(u16::from_be_bytes(leaf))?;
    let parts = path.chunks(MAX_PACKET_SIZE).collect::<Vec<_>>();
    for (index, part) in parts.iter().enumerate() {
        let p1 = if index + 1 < parts.len() { 0x80 } else { 0x00 };
        expect_empty(
            "PQ path",
            device.exchange(INS_PCZT_SIGN_PQ_PATH, p1, 0, part.to_vec())?,
        )?;
    }
    let mut signature = Vec::with_capacity(SIGNATURE);
    loop {
        let part = device.exchange(INS_PCZT_SIGN_PQ_NEXT, 0, 0, Vec::new())?;
        if part.is_empty() {
            break;
        }
        signature.extend(part);
        if signature.len() > SIGNATURE {
            return Err("Ledger's PQ signature is longer than 7,812 bytes".into());
        }
    }
    if signature.len() != SIGNATURE {
        return Err(format!(
            "Ledger returned a {}-byte PQ signature; expected {SIGNATURE}",
            signature.len()
        ));
    }
    device.signature_received()?;
    Ok(signature)
}

/// Sets up keys `indices` of the paired account on the connected Ledger, after
/// checking the app version and that the Ledger holds this account.
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
// Unit tests stand in for the device; see `sync::bonsai::ledger::tests`.
#[cfg_attr(test, allow(dead_code))]
pub(crate) fn set_up_keys(
    account_key: &super::device_account::DeviceAccountKey,
    expected_app_version: &str,
    indices: &[u32],
) -> Result<Vec<LedgerBonsaiKey>, String> {
    #[cfg(target_os = "macos")]
    if mobile::exchange_active() {
        return mobile::set_up_keys(account_key, expected_app_version, indices);
    }
    let operation = super::lock_operation()?;
    let transport = super::transport::LedgerTransport::connect_signing(operation.context())?;
    super::require_readiness_app(&transport.current_app()?, expected_app_version)?;
    transport.verify_account(account_key)?;
    transport.run_export(|device| {
        indices
            .iter()
            .map(|index| {
                operation.context().check()?;
                set_up_key(device, account_key.account_index, *index)
            })
            .collect()
    })
}

/// Has the connected Ledger review and sign the payment's PQ inputs, after
/// checking the app version and that the Ledger holds this account.
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
// Unit tests stand in for the device; see `sync::bonsai::ledger::tests`.
#[cfg_attr(test, allow(dead_code))]
pub(crate) fn sign_payment(
    account_key: &super::device_account::DeviceAccountKey,
    expected_app_version: &str,
    pczt: &mut Pczt,
    funding: &[Transaction],
    source: &Funding,
    payment: Option<&SecondLeg>,
    progress: &dyn Fn(PaymentProgress),
) -> Result<Option<Vec<u8>>, String> {
    #[cfg(target_os = "macos")]
    if mobile::exchange_active() {
        return mobile::sign_payment(
            account_key,
            expected_app_version,
            pczt,
            funding,
            source,
            payment,
            progress,
        );
    }
    // Refuse what the device cannot sign before asking for the review.
    commands(pczt, source)?;
    let operation = super::lock_operation()?;
    let _cooldown = super::SigningStatusCooldownGuard;
    let mut transport = super::transport::LedgerTransport::connect_signing(operation.context())?;
    super::require_readiness_app(&transport.current_app()?, expected_app_version)?;
    transport.verify_account(account_key)?;
    sign(&mut transport, pczt, funding, source, progress)?;
    payment
        .map(|payment| {
            super::wait_for_signed_status(transport.operation())?;
            sign_second_leg(&transport, pczt, payment, progress)
        })
        .transpose()
}

/// Builds the ordinary PCZT of a payment's second leg from its signed first leg.
pub(crate) type SecondLeg<'a> = dyn Fn(&Pczt) -> Result<Vec<u8>, String> + 'a;

/// Signs the second leg that `payment` builds from the signed `pczt`, through the
/// Zcash app's ordinary full signing on the same session. The device reviews it
/// on its own. Returns the signed leg's PCZT.
pub(crate) fn sign_second_leg(
    device: &impl Device,
    pczt: &Pczt,
    payment: &SecondLeg,
    progress: &dyn Fn(PaymentProgress),
) -> Result<Vec<u8>, String> {
    let leg = payment(pczt)?;
    let plan = super::build_pczt_full_signing_plan(&leg, super::LedgerAppSupport::NEWEST)?;
    // The review starts on the last packet before the first signature request.
    let review = plan
        .iter()
        .position(|c| matches!(c.ins, 0x55 | 0x57 | 0x59))
        .map(|first| first.saturating_sub(1));
    // `Device::exchange` strips the success status the plan's decoder expects.
    let responses = plan
        .into_iter()
        .enumerate()
        .map(|(index, c)| {
            if Some(index) == review {
                progress(PaymentProgress::AwaitingApproval);
            }
            let mut reply = device.exchange(c.ins, c.p1, c.p2, c.data)?;
            reply.extend_from_slice(&[0x90, 0x00]);
            Ok(reply)
        })
        .collect::<Result<Vec<_>, String>>()?;
    super::finalize_pczt_full_signing(&leg, &responses)
}

#[cfg(any(target_os = "ios", target_os = "android", target_os = "macos", test))]
pub(crate) mod mobile;
#[cfg(any(target_os = "ios", target_os = "android", target_os = "macos"))]
pub(crate) use mobile::with_exchange;
#[cfg(any(target_os = "ios", target_os = "android"))]
pub(crate) use mobile::{export_account, set_up_keys, sign_payment};

/// The error for a payment that spends more coins than the device reviews.
pub(crate) fn too_many_inputs(count: usize) -> String {
    format!(
        "Ledger can sign at most {MAX_PQ_INPUTS} Quantum-Safe coins in one payment, and this \
         one needs {count}. Send a smaller amount, or consolidate coins first."
    )
}

/// The fixed v7 header fields the device reads.
fn global(pczt: &Pczt) -> Global {
    let global = pczt.global();
    Global {
        tx_version: global.tx_version(),
        version_group_id: global.version_group_id(),
        consensus_branch_id: global.consensus_branch_id(),
        fallback_lock_time: global.fallback_lock_time(),
        expiry_height: global.expiry_height(),
        coin_type: global.coin_type(),
        tx_modifiable: global.tx_modifiable(),
    }
}

/// The public key a single-key Bonsai input script carries: `0x28 || pk || 0xba`.
fn input_public_key(body: &[u8]) -> Result<[u8; PUBLIC_KEY], String> {
    match body {
        [0x28, key @ .., 0xba] if key.len() == PUBLIC_KEY => {
            Ok(key.try_into().expect("checked length"))
        }
        _ => Err("Ledger signs only single-key Bonsai coins".into()),
    }
}

/// A coin as v7 encodes it: value, format, scheme and script commitment.
fn coin_bytes(coin: &zcash_primitives::transaction::v7::PqTxOut) -> Result<Vec<u8>, String> {
    let mut bytes = Vec::with_capacity(42);
    coin.write(&mut bytes).map_err(|e| e.to_string())?;
    Ok(bytes)
}

/// `account || index` big-endian, the public key and its tag.
fn push_key(entry: &mut Vec<u8>, key: &LedgerBonsaiKey) {
    entry.extend_from_slice(&key.account.to_be_bytes());
    entry.extend_from_slice(&key.index.to_be_bytes());
    entry.extend_from_slice(&key.public_key);
    entry.extend_from_slice(&key.tag);
}

/// The count, then whole entries packed into as few packets as fit.
fn pack_entries(entries: &[Vec<u8>]) -> Result<Vec<Vec<u8>>, String> {
    let mut packets = vec![compact_size(entries.len())?];
    for entry in entries {
        let last = packets.last_mut().expect("count packet");
        if last.len() + entry.len() <= MAX_PACKET_SIZE {
            last.extend_from_slice(entry);
        } else {
            packets.push(entry.clone());
        }
    }
    Ok(packets)
}

fn expect_empty(step: &str, response: Vec<u8>) -> Result<(), String> {
    if response.is_empty() {
        Ok(())
    } else {
        Err(format!("Ledger {step} returned unexpected data"))
    }
}

fn debug(error: impl std::fmt::Debug) -> String {
    format!("{error:?}")
}

#[cfg(test)]
mod tests;
#[cfg(test)]
pub(crate) use tests::synthetic_key;
