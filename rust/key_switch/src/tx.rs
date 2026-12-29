//! Transactions as they go on chain: a v7 transaction (ZIP 248) with one JoinSplit
//! bundle and a fee, its encoding, txid and SigHash, and its encrypted outputs. A key
//! switch of old Orchard notes has a bundle for them too.
//!
//! No spec defines these bundles yet. The JoinSplit bundle follows the Ironwood bundle's
//! shape, and the values `config` marks provisional are working choices.

use std::{fmt, ops::Range};

use orchard::{
    bundle::{
        commitments::{
            hash_ironwood_opaque_payload, hash_opaque_payload_hashes, OpaquePayloadHash,
        },
        opaque_payloads::OpaquePayload,
    },
    hardware_wallet::{KEY_SWITCH_INPUTS, KEY_SWITCH_ORCHARD_INPUTS, KEY_SWITCH_OUTPUTS},
    keys::{FullViewingKey, OutgoingViewingKey, PreparedIncomingViewingKey, Scope},
    note::{ExtractedNoteCommitment, Nullifier, Rho},
    note_encryption::{IronwoodDomain, JoinSplitOutput},
    Note,
};
use serde::{de::Error as _, Deserialize, Deserializer, Serialize, Serializer};
use zcash_note_encryption::{try_note_decryption, EphemeralKeyBytes};

use crate::{
    config::{
        CONSENSUS_BRANCH_ID, FEE_BUNDLE, JOINSPLIT_BUNDLE, ORCHARD_BUNDLE, PAYMENT_SIZES, ZATOSHIS,
    },
    wire::Reader,
};

/// 32 bytes, written as hex.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct H32(pub [u8; 32]);

impl H32 {
    /// The first and last bytes, for display.
    pub fn short(&self) -> String {
        short(&self.0)
    }
}

impl Serialize for H32 {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        hex_bytes::serialize(&self.0, serializer)
    }
}

impl<'de> Deserialize<'de> for H32 {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        hex_bytes::deserialize(deserializer).map(Self)
    }
}

/// The first four and last two bytes of `bytes` as hex, for display.
pub fn short(bytes: &[u8]) -> String {
    if bytes.len() <= 6 {
        return hex::encode(bytes);
    }
    format!(
        "{}…{}",
        hex::encode(&bytes[..4]),
        hex::encode(&bytes[bytes.len() - 2..])
    )
}

/// An amount in ZEC, with at least two decimals.
pub fn zec(zatoshis: i128) -> String {
    let sign = if zatoshis < 0 { "-" } else { "" };
    let zatoshis = zatoshis.unsigned_abs();
    let whole = zatoshis / u128::from(ZATOSHIS);
    let mut fraction = format!("{:08}", zatoshis % u128::from(ZATOSHIS));
    while fraction.len() > 2 && fraction.ends_with('0') {
        fraction.pop();
    }
    format!("{sign}{whole}.{fraction} ZEC")
}

/// Serde for byte strings of any length as hex.
pub mod hex_bytes {
    use super::*;

    /// Writes `bytes` as a hex string.
    pub fn serialize<S: Serializer, T: AsRef<[u8]>>(
        bytes: &T,
        serializer: S,
    ) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&hex::encode(bytes))
    }

    /// Reads a hex string into bytes of the expected length.
    pub fn deserialize<'de, D: Deserializer<'de>, T: TryFrom<Vec<u8>>>(
        deserializer: D,
    ) -> Result<T, D::Error> {
        let text = String::deserialize(deserializer)?;
        let bytes = hex::decode(text).map_err(D::Error::custom)?;
        T::try_from(bytes).map_err(|_| D::Error::custom("wrong byte length"))
    }
}

/// An output's memo, padded with zeros (ZIP 302).
pub type Memo = [u8; 512];

/// ZIP 302's empty memo.
pub const EMPTY_MEMO: Memo = {
    let mut memo = [0; 512];
    memo[0] = 0xf6;
    memo
};

/// An output's opaque payload. The chain has the payload itself, and a hardware wallet
/// gets its hash, which is all that the transaction's digest takes.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Payload {
    /// The full opaque payload published on chain.
    Full(
        #[serde(
            serialize_with = "serialize_payload",
            deserialize_with = "hex_bytes::deserialize"
        )]
        OpaquePayload,
    ),
    /// The hash of those bytes.
    Hash(H32),
}

/// Writes `payload` as a hex string.
fn serialize_payload<S: Serializer>(
    payload: &OpaquePayload,
    serializer: S,
) -> Result<S::Ok, S::Error> {
    hex_bytes::serialize(&payload.as_bytes(), serializer)
}

impl Payload {
    /// The payload's hash.
    pub fn hash(&self) -> H32 {
        match self {
            Payload::Full(payload) => H32(*hash_ironwood_opaque_payload(payload).as_bytes()),
            Payload::Hash(hash) => *hash,
        }
    }

    /// The bytes this side has: the payload, or its hash.
    pub fn as_bytes(&self) -> &[u8] {
        match self {
            Payload::Full(payload) => payload.as_bytes(),
            Payload::Hash(hash) => &hash.0,
        }
    }
}

/// An output note as it goes on chain: its commitment, the note encrypted to its
/// recipient as an Ironwood (V3) note plaintext and to its sender, and its payload.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Output {
    /// The extracted note commitment.
    pub cmx: H32,
    /// The ephemeral public key.
    pub epk: H32,
    /// The encrypted note plaintext and memo, 580 bytes.
    #[serde(with = "hex_bytes")]
    pub enc: Vec<u8>,
    /// What the sender needs to recover the note, encrypted to the sender, 80 bytes.
    #[serde(with = "hex_bytes")]
    pub out: Vec<u8>,
    /// The opaque payload, which every output has.
    pub payload: Payload,
}

impl Output {
    /// Encrypts `note` and `memo` to the note's recipient and to the holder of `ovk`, and
    /// makes the output's payload.
    pub fn encrypt(ovk: &OutgoingViewingKey, note: &Note, memo: &Memo) -> Result<Self, String> {
        let (output, payload) = JoinSplitOutput::encrypt(Some(ovk), *note, *memo, &mut rand::rng())
            .map_err(|error| format!("{error}"))?;
        Ok(Self::from_parts(&output, Payload::Full(payload)))
    }

    /// Rebuilds the output that [`Output::encrypt`] makes, around its `payload`. The
    /// ephemeral key comes from the note's `rseed` (ZIP 212), so the device gets the
    /// same bytes.
    pub fn rebuild(
        ovk: &OutgoingViewingKey,
        note: &Note,
        memo: &Memo,
        payload: Payload,
    ) -> Result<Self, String> {
        let output =
            JoinSplitOutput::rebuild(ovk, *note, *memo).map_err(|error| format!("{error}"))?;
        Ok(Self::from_parts(&output, payload))
    }

    /// The output with orchard's `output` and this `payload`.
    pub fn from_parts(output: &JoinSplitOutput, payload: Payload) -> Self {
        Self {
            cmx: H32(output.cmx().to_bytes()),
            epk: H32(output.ephemeral_key().0),
            enc: output.enc_ciphertext().to_vec(),
            out: output.out_ciphertext().to_vec(),
            payload,
        }
    }

    /// The commitment and ciphertexts as orchard's type, or `None` if one is malformed.
    pub(crate) fn parse(&self) -> Option<JoinSplitOutput> {
        Some(JoinSplitOutput::from_parts(
            Option::from(ExtractedNoteCommitment::from_bytes(&self.cmx.0))?,
            EphemeralKeyBytes(self.epk.0),
            self.enc.as_slice().try_into().ok()?,
            self.out.as_slice().try_into().ok()?,
        ))
    }

    /// Trial-decrypts this output, whose note has `rho`, with either incoming viewing
    /// key of `fvk`. Returns the note and its memo.
    pub fn decrypt(&self, fvk: &FullViewingKey, rho: &[u8; 32]) -> Option<(Note, Memo)> {
        let rho = Option::<Rho>::from(Rho::from_bytes(rho))?;
        let output = self.parse()?;
        [Scope::External, Scope::Internal]
            .into_iter()
            .find_map(|scope| {
                let ivk = PreparedIncomingViewingKey::new(&fvk.to_ivk(scope));
                try_note_decryption(&IronwoodDomain::for_rho(rho), &ivk, &output)
                    .map(|(note, _, memo)| (note, memo))
            })
    }
}

/// The key that the wallet whose new addresses `new` views recovers its output `note`
/// with: its internal one for change, a key switch's outputs included, so that its
/// external one shows only what it paid others.
pub fn ovk(new: &FullViewingKey, note: &Note) -> OutgoingViewingKey {
    let scope = new.scope_for_address(&note.recipient());
    new.to_ovk(scope.unwrap_or(Scope::External))
}

/// How many notes a JoinSplit spends and how many it makes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Size {
    /// The notes it spends.
    pub inputs: usize,
    /// The notes it makes.
    pub outputs: usize,
}

impl fmt::Display for Size {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}x{}", self.inputs, self.outputs)
    }
}

impl Size {
    /// The size `inputs` by `outputs`, if a transaction of that kind can have it: 10x2 in
    /// a key switch, one of [`PAYMENT_SIZES`] in a payment.
    pub(crate) fn checked(inputs: u64, outputs: u64, key_switch: bool) -> Result<Self, String> {
        let known = if key_switch {
            (inputs, outputs) == (KEY_SWITCH_INPUTS as u64, KEY_SWITCH_OUTPUTS as u64)
        } else {
            inputs == outputs && PAYMENT_SIZES.iter().any(|&size| size as u64 == inputs)
        };
        if !known {
            let kind = if key_switch { "key switch" } else { "payment" };
            return Err(format!("a {kind} has no {inputs}x{outputs} JoinSplit"));
        }
        Ok(Self {
            inputs: inputs as usize,
            outputs: outputs as usize,
        })
    }

    /// Its encoding: two compactSizes.
    fn encode(self) -> Vec<u8> {
        [
            compact_size(self.inputs as u64),
            compact_size(self.outputs as u64),
        ]
        .concat()
    }
}

/// One JoinSplit's effects: what it spends and what it makes.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct JoinSplit {
    /// The nullifier of each input. Output `i` takes nullifier `i` as its `rho`.
    pub nullifiers: Vec<H32>,
    /// Inputs minus outputs, in zatoshis. Negative if it takes value that old Orchard notes
    /// release.
    pub value_balance: i64,
    /// Its outputs, at most one per input.
    pub outputs: Vec<Output>,
}

impl JoinSplit {
    /// The effects of a JoinSplit that reveals `nullifiers`, releases `value_balance`
    /// and makes `outputs`.
    pub fn new(nullifiers: &[Nullifier], value_balance: i64, outputs: Vec<Output>) -> Self {
        Self {
            nullifiers: nullifiers
                .iter()
                .map(|nullifier| H32(nullifier.to_bytes()))
                .collect(),
            value_balance,
            outputs,
        }
    }

    /// How many notes it spends and makes.
    pub fn size(&self) -> Size {
        Size {
            inputs: self.nullifiers.len(),
            outputs: self.outputs.len(),
        }
    }
}

/// The effects of one `KeySwitchOrchardKey` proof: the old Orchard notes it spends. It makes none,
/// so the JoinSplits take their value.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct OrchardSpend {
    /// What each of the [`KEY_SWITCH_ORCHARD_INPUTS`] inputs reveals: the note's nullifier, or
    /// a value in its place if the note has no value.
    pub nullifiers: Vec<H32>,
    /// What leaves the Orchard pool, in zatoshis.
    pub value_balance: i64,
}

impl OrchardSpend {
    /// The effects of a proof that reveals `nullifiers` and releases `value_balance`.
    pub fn new(nullifiers: &[Nullifier], value_balance: i64) -> Self {
        Self {
            nullifiers: (nullifiers.iter())
                .map(|nullifier| H32(nullifier.to_bytes()))
                .collect(),
            value_balance,
        }
    }
}

/// The bundle that spends old Orchard notes in a key switch, whose authorization proof
/// authorizes it too.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct OrchardBundle {
    /// Each proof's effects, at least one.
    pub spends: Vec<OrchardSpend>,
    /// The root of the closed Orchard pool's tree. Authorizing data.
    pub anchor: H32,
    /// One Hinoki proof per spend, empty before proving. Authorizing data.
    #[serde(with = "hex_list")]
    pub proofs: Vec<Vec<u8>>,
}

impl OrchardBundle {
    /// Each spend's nullifiers and value balance, in order.
    fn effects(&self) -> Vec<u8> {
        let mut out = Vec::new();
        for spend in &self.spends {
            out.extend(spend.nullifiers.iter().flat_map(|nullifier| nullifier.0));
            out.extend(spend.value_balance.to_le_bytes());
        }
        out
    }

    /// The bundle's effecting data: a count, then the spends.
    fn effecting_data(&self) -> Vec<u8> {
        [compact_size(self.spends.len() as u64), self.effects()].concat()
    }

    /// The bundle's authorizing data: the anchor, then the proofs.
    fn authorizing_data(&self) -> Vec<u8> {
        let mut out = self.anchor.0.to_vec();
        put_proofs(&mut out, &self.proofs);
        out
    }

    /// Parses the effecting and authorizing data of a bundle that has no proofs yet.
    fn decode_unsigned(mut effecting: Reader, mut authorizing: Reader) -> Result<Self, String> {
        let spends = (0..effecting.compact_size()?)
            .map(|_| {
                Ok(OrchardSpend {
                    nullifiers: (0..KEY_SWITCH_ORCHARD_INPUTS)
                        .map(|_| effecting.array().map(H32))
                        .collect::<Result<_, _>>()?,
                    value_balance: i64::from_le_bytes(effecting.array()?),
                })
            })
            .collect::<Result<Vec<_>, String>>()?;
        if spends.is_empty() {
            return Err("a bundle of Orchard notes needs a proof".into());
        }
        effecting.finish()?;
        let anchor = H32(authorizing.array()?);
        authorizing.finish()?;
        Ok(Self {
            spends,
            anchor,
            proofs: Vec::new(),
        })
    }
}

/// What the bundle does, with what only a key switch carries.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "type")]
pub enum Kind {
    /// Moves notes from old addresses to new ones, which commit to a Bonsai key. The one
    /// authorization proof shows that whoever holds the spending key for C's keys approved
    /// it, and every JoinSplit's proof opens the same C.
    KeySwitch {
        /// The key commitment C, fresh in each key switch. Effecting data.
        #[serde(with = "hex_bytes")]
        commitment: [u8; 64],
        /// The key switch authorization proof. Authorizing data.
        #[serde(with = "hex_bytes")]
        auth_proof: Vec<u8>,
    },
    /// Spends notes at new addresses. A software and a hardware wallet make the same proof, so nothing
    /// on chain says which one paid.
    Payment,
}

impl Kind {
    /// The bundle's flags byte.
    fn flags(&self) -> u8 {
        match self {
            Kind::Payment => 1,
            Kind::KeySwitch { .. } => 3,
        }
    }

    /// C, for a key switch.
    pub fn commitment(&self) -> Option<&[u8; 64]> {
        match self {
            Kind::KeySwitch { commitment, .. } => Some(commitment),
            _ => None,
        }
    }
}

/// A v7 transaction with one JoinSplit bundle, a key switch's bundle of old Orchard notes if
/// it spends any, and a fee.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Transaction {
    /// The last height it may be mined at.
    pub expiry_height: u32,
    /// The fee, which the value balances of both pools pay.
    pub fee: u64,
    /// The bundle's statement, and for a key switch C and its authorization proof.
    pub kind: Kind,
    /// The old Orchard notes that a key switch spends, if any.
    pub orchard: Option<OrchardBundle>,
    /// The JoinSplits' effects.
    pub joinsplits: Vec<JoinSplit>,
    /// The tree root every JoinSplit proves against. Authorizing data.
    pub anchor: H32,
    /// One Hinoki proof per JoinSplit, empty before proving. Authorizing data.
    #[serde(with = "hex_list")]
    pub proofs: Vec<Vec<u8>>,
}

impl Transaction {
    /// What leaves the Orchard pool, and what leaves the Ironwood pool.
    pub fn released(&self) -> [i128; 2] {
        let orchard = self.orchard.iter().flat_map(|bundle| &bundle.spends);
        let joinsplits = self.joinsplits.iter();
        [
            orchard.map(|spend| i128::from(spend.value_balance)).sum(),
            joinsplits.map(|js| i128::from(js.value_balance)).sum(),
        ]
    }

    /// Whether the value pool deltas sum to zero: the two pools release exactly the fee.
    pub fn balances(&self) -> bool {
        let [orchard, ironwood] = self.released();
        orchard + ironwood == i128::from(self.fee)
    }

    /// The transaction id: ZIP 248's `txid_digest`.
    pub fn txid(&self) -> [u8; 32] {
        let header = hash(
            b"ZTxIdHeadersH_v7",
            &[
                &HEADER.to_le_bytes(),
                &VERSION_GROUP_ID.to_le_bytes(),
                &CONSENSUS_BRANCH_ID.to_le_bytes(),
                &self.expiry_height.to_le_bytes(),
            ],
        );
        let mut deltas = Vec::new();
        for ((kind, variant), value) in self.value_pool_deltas() {
            deltas.extend(compact_size(kind));
            deltas.extend(compact_size(variant));
            deltas.extend(value.to_le_bytes());
        }
        let mut bundles = Vec::new();
        if let Some(orchard) = &self.orchard {
            bundles.extend(bundle_id(ORCHARD_BUNDLE));
            bundles.extend(hash(b"ZTxIdOrchRecHash", &[&orchard.effects()]));
        }
        bundles.extend(bundle_id(JOINSPLIT_BUNDLE));
        bundles.extend(self.effects_digest());
        let mut personal = *b"ZcashTxHash_\0\0\0\0";
        personal[12..].copy_from_slice(&CONSENSUS_BRANCH_ID.to_le_bytes());
        hash(
            &personal,
            &[
                &header,
                &hash(b"ZTxIdVPDeltaHash", &[&deltas]),
                &hash(b"ZTxIdEffBnd_Hash", &[&bundles]),
            ],
        )
    }

    /// The SigHash that the proofs, the device's signature and its authorization
    /// proof all bind: ZIP 248's variant 0 signature digest for the JoinSplit bundle,
    /// with an empty signature context. The txid in it covers the old Orchard notes too.
    /// Proofs aren't covered.
    pub fn sighash(&self) -> [u8; 32] {
        hash(
            b"ZcashSigHash_v7_",
            &[
                &[0],
                &self.txid(),
                // No transparent or PQ transparent inputs.
                &hash(b"ZTxTrAmountsHash", &[]),
                &hash(b"ZTxTrScriptsHash", &[]),
                &hash(b"ZTxPqSpentOutHsh", &[]),
                &bundle_id(JOINSPLIT_BUNDLE),
            ],
        )
    }

    /// This transaction as a hardware wallet takes it: the hash of each payload in place
    /// of the payload. It has the same txid and SigHash.
    pub fn with_payload_hashes(&self) -> Self {
        let mut tx = self.clone();
        for output in tx.joinsplits.iter_mut().flat_map(|js| &mut js.outputs) {
            output.payload = Payload::Hash(output.payload.hash());
        }
        tx
    }

    /// The positions of its JoinSplits' inputs, zero-value ones included. A payment's
    /// signature covers all of them, since one wallet makes every JoinSplit.
    pub fn inputs(&self) -> Range<u16> {
        let count: usize = self.joinsplits.iter().map(|js| js.nullifiers.len()).sum();
        0..u16::try_from(count).expect("a transaction has room for far fewer inputs")
    }

    /// Every output, in order.
    pub fn outputs(&self) -> impl Iterator<Item = &Output> {
        self.joinsplits.iter().flat_map(|js| &js.outputs)
    }

    /// The transaction's bytes, as a v7 transaction.
    pub fn encode(&self) -> Vec<u8> {
        let mut out = Vec::new();
        out.extend(HEADER.to_le_bytes());
        out.extend(VERSION_GROUP_ID.to_le_bytes());
        out.extend(CONSENSUS_BRANCH_ID.to_le_bytes());
        out.extend(self.expiry_height.to_le_bytes());
        let deltas = self.value_pool_deltas();
        out.extend(compact_size(deltas.len() as u64));
        for (bundle, value) in deltas {
            out.extend(bundle_id(bundle));
            out.extend(value.to_le_bytes());
        }
        let orchard = self.orchard.as_ref();
        for (orchard, joinsplits) in [
            (
                orchard.map(OrchardBundle::effecting_data),
                self.effecting_data(),
            ),
            (
                orchard.map(OrchardBundle::authorizing_data),
                self.authorizing_data(),
            ),
        ] {
            out.extend(compact_size(1 + u64::from(orchard.is_some())));
            let orchard = orchard.map(|data| (ORCHARD_BUNDLE, data));
            for (bundle, data) in orchard.into_iter().chain([(JOINSPLIT_BUNDLE, joinsplits)]) {
                out.extend(bundle_id(bundle));
                out.extend(compact_size(data.len() as u64));
                out.extend(data);
            }
        }
        out
    }

    /// Parses an unsigned key switch, or payment if not `key_switch`, as a hardware wallet
    /// takes it: payload hashes ([`Transaction::with_payload_hashes`]), no proofs and, for a
    /// key switch, an empty authorization proof. Refuses the other kind, old Orchard notes in
    /// a payment, and any bytes [`Transaction::encode`] wouldn't write for what it parsed.
    pub fn decode_unsigned(bytes: &[u8], key_switch: bool) -> Result<Self, String> {
        let mut reader = Reader::over(bytes);
        // The header, version group and branch, which the re-encoding checks.
        reader.take(12)?;
        let expiry_height = u32::from_le_bytes(reader.array()?);
        let mut fee = 0;
        for _ in 0..reader.compact_size()? {
            let bundle = (reader.compact_size()?, reader.compact_size()?);
            let value = i64::from_le_bytes(reader.array()?);
            if bundle == FEE_BUNDLE {
                fee = value
                    .checked_neg()
                    .and_then(|fee| u64::try_from(fee).ok())
                    .ok_or("the fee is negative")?;
            }
        }
        // A count, then each bundle's type, variant and data: the JoinSplits', after the old
        // Orchard notes' if there are any.
        let mut bundles = || -> Result<_, String> {
            let count = reader.compact_size()?;
            let mut bundle = |expected| -> Result<_, String> {
                if (reader.compact_size()?, reader.compact_size()?) != expected {
                    return Err("the transaction has a bundle that it can't have".into());
                }
                Ok(Reader::over(reader.compact_bytes()?))
            };
            let orchard = match (count, key_switch) {
                (1, _) => None,
                (2, true) => Some(bundle(ORCHARD_BUNDLE)?),
                _ => return Err("the transaction has a bundle that it can't have".into()),
            };
            Ok((orchard, bundle(JOINSPLIT_BUNDLE)?))
        };
        let (orchard_effecting, mut effecting) = bundles()?;
        let (orchard_authorizing, mut authorizing) = bundles()?;
        reader.finish()?;
        let orchard = match (orchard_effecting, orchard_authorizing) {
            (Some(effecting), Some(authorizing)) => {
                Some(OrchardBundle::decode_unsigned(effecting, authorizing)?)
            }
            (None, None) => None,
            _ => return Err("half of a bundle is missing".into()),
        };

        let output = |reader: &mut Reader| -> Result<_, String> {
            Ok(Output {
                cmx: H32(reader.array()?),
                epk: H32(reader.array()?),
                enc: reader.take(580)?.to_vec(),
                out: reader.take(80)?.to_vec(),
                // Read below, after the flags and C.
                payload: Payload::Hash(H32::default()),
            })
        };
        let mut joinsplits: Vec<JoinSplit> = Vec::new();
        for _ in 0..effecting.compact_size()? {
            let (inputs, outputs) = (effecting.compact_size()?, effecting.compact_size()?);
            let Size { inputs, outputs } = Size::checked(inputs, outputs, key_switch)?;
            let nullifiers = (0..inputs)
                .map(|_| effecting.array().map(H32))
                .collect::<Result<_, _>>()?;
            let value_balance = i64::from_le_bytes(effecting.array()?);
            let outputs = (0..outputs)
                .map(|_| output(&mut effecting))
                .collect::<Result<_, _>>()?;
            joinsplits.push(JoinSplit {
                nullifiers,
                value_balance,
                outputs,
            });
        }
        let kind = match (effecting.byte()?, key_switch) {
            (1, false) => Kind::Payment,
            (3, true) => Kind::KeySwitch {
                commitment: effecting.array()?,
                auth_proof: Vec::new(),
            },
            _ => return Err("the transaction isn't what the request says".into()),
        };
        for output in joinsplits.iter_mut().flat_map(|js| &mut js.outputs) {
            output.payload = Payload::Hash(H32(effecting.array()?));
        }
        effecting.finish()?;
        let anchor = H32(authorizing.array()?);
        if key_switch && !authorizing.compact_bytes()?.is_empty() {
            return Err("the key switch already carries an authorization proof".into());
        }
        authorizing.finish()?;

        let tx = Self {
            expiry_height,
            fee,
            kind,
            orchard,
            joinsplits,
            anchor,
            proofs: Vec::new(),
        };
        if tx.encode() != bytes {
            return Err("the transaction isn't in its canonical encoding".into());
        }
        Ok(tx)
    }

    /// The nonzero value pool deltas, in bundle type order.
    fn value_pool_deltas(&self) -> Vec<((u64, u64), i64)> {
        let [orchard, ironwood] = self.released();
        [
            (ORCHARD_BUNDLE, orchard as i64),
            (JOINSPLIT_BUNDLE, ironwood as i64),
            (FEE_BUNDLE, -(self.fee as i64)),
        ]
        .into_iter()
        .filter(|(_, value)| *value != 0)
        .collect()
    }

    /// The bundle's effecting data: the JoinSplits, each led by its size, the flags,
    /// C and the outputs' payloads.
    fn effecting_data(&self) -> Vec<u8> {
        let mut out = compact_size(self.joinsplits.len() as u64);
        for joinsplit in &self.joinsplits {
            out.extend(joinsplit.size().encode());
            for nullifier in &joinsplit.nullifiers {
                out.extend(nullifier.0);
            }
            out.extend(joinsplit.value_balance.to_le_bytes());
            for output in &joinsplit.outputs {
                out.extend(output.cmx.0);
                out.extend(output.epk.0);
                out.extend(&output.enc);
                out.extend(&output.out);
            }
        }
        out.push(self.kind.flags());
        if let Some(commitment) = self.kind.commitment() {
            out.extend(commitment);
        }
        for output in self.outputs() {
            out.extend(output.payload.as_bytes());
        }
        out
    }

    /// The bundle's authorizing data: the anchor, the proofs and, for a key switch,
    /// the authorization proof.
    fn authorizing_data(&self) -> Vec<u8> {
        let mut out = self.anchor.0.to_vec();
        put_proofs(&mut out, &self.proofs);
        if let Kind::KeySwitch { auth_proof, .. } = &self.kind {
            out.extend(compact_size(auth_proof.len() as u64));
            out.extend(auth_proof);
        }
        out
    }

    /// The bundle's effects digest, shaped like the Ironwood bundle's (ZIP 248
    /// T.3.4): the compact parts, the memos, the rest, the flags and C, then the
    /// payloads.
    fn effects_digest(&self) -> [u8; 32] {
        let (mut compact, mut memos, mut rest) = (Vec::new(), Vec::new(), Vec::new());
        for joinsplit in &self.joinsplits {
            for nullifier in &joinsplit.nullifiers {
                compact.extend(nullifier.0);
            }
            rest.extend(joinsplit.size().encode());
            rest.extend(joinsplit.value_balance.to_le_bytes());
            for output in &joinsplit.outputs {
                compact.extend(output.cmx.0);
                compact.extend(output.epk.0);
                compact.extend(&output.enc[..52]);
                memos.extend(&output.enc[52..564]);
                rest.extend(&output.enc[564..]);
                rest.extend(&output.out);
            }
        }
        let mut tail = vec![self.kind.flags()];
        if let Some(commitment) = self.kind.commitment() {
            tail.extend(commitment);
        }
        let payloads: Vec<_> = self
            .outputs()
            .filter_map(|output| OpaquePayloadHash::from_bytes(&output.payload.hash().0))
            .collect();
        let payloads =
            hash_opaque_payload_hashes(&payloads, payloads.len()).expect("a JoinSplit has outputs");
        hash(
            b"ZTxIdIrnJSpl_Hsh",
            &[
                &hash(b"ZTxIdIrnJSplCHsh", &[&compact]),
                &hash(b"ZTxIdIrnJSplMHsh", &[&memos]),
                &hash(b"ZTxIdIrnJSplNHsh", &[&rest]),
                &tail,
                payloads.as_bytes(),
            ],
        )
    }
}

/// The v7 header word: the version with the overwintered bit.
const HEADER: u32 = 7 | 1 << 31;
/// The v7 version group id.
const VERSION_GROUP_ID: u32 = 0x8787_a320;

/// BLAKE2b-256 under `personal` over `parts`.
fn hash(personal: &[u8; 16], parts: &[&[u8]]) -> [u8; 32] {
    let mut state = blake2b_simd::Params::new()
        .hash_length(32)
        .personal(personal)
        .to_state();
    for part in parts {
        state.update(part);
    }
    state.finalize().as_bytes().try_into().expect("32 bytes")
}

/// A bundle's type and variant, each as a compactSize.
fn bundle_id((kind, variant): (u64, u64)) -> Vec<u8> {
    [compact_size(kind), compact_size(variant)].concat()
}

/// Writes each of `proofs` after its length.
fn put_proofs(out: &mut Vec<u8>, proofs: &[Vec<u8>]) {
    for proof in proofs {
        out.extend(compact_size(proof.len() as u64));
        out.extend(proof);
    }
}

/// Bitcoin's compactSize encoding of `n`.
fn compact_size(n: u64) -> Vec<u8> {
    match n {
        0..=0xfc => vec![n as u8],
        0xfd..=0xffff => [&[0xfd][..], &(n as u16).to_le_bytes()].concat(),
        0x1_0000..=0xffff_ffff => [&[0xfe][..], &(n as u32).to_le_bytes()].concat(),
        _ => [&[0xff][..], &n.to_le_bytes()].concat(),
    }
}

/// Serde for a list of byte strings as hex.
mod hex_list {
    use super::*;

    /// Writes each byte string as hex.
    pub fn serialize<S: Serializer>(list: &[Vec<u8>], serializer: S) -> Result<S::Ok, S::Error> {
        serializer.collect_seq(list.iter().map(hex::encode))
    }

    /// Reads a list of hex strings.
    pub fn deserialize<'de, D: Deserializer<'de>>(
        deserializer: D,
    ) -> Result<Vec<Vec<u8>>, D::Error> {
        Vec::<String>::deserialize(deserializer)?
            .into_iter()
            .map(|text| hex::decode(text).map_err(D::Error::custom))
            .collect()
    }
}
