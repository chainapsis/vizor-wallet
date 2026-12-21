//! Transactions as they go on chain: a v7 transaction (ZIP 248) with one JoinSplit
//! bundle and a fee, its encoding, txid and SigHash, and its encrypted outputs.
//!
//! No spec defines a JoinSplit bundle yet. This one follows the Ironwood bundle's
//! shape, and the values `config` marks provisional are working choices.

use alloc::{format, string::String, vec, vec::Vec};

use orchard::{
    hardware_wallet::{JoinSplitPublic, JOINSPLIT_SIZES},
    keys::{FullViewingKey, PreparedIncomingViewingKey, Scope},
    note::{ExtractedNoteCommitment, Rho},
    note_encryption::{
        CompactNoteCiphertextBytes, IronwoodDomain, IronwoodNoteEncryption, NoteCiphertextBytes,
    },
    Note,
};
use serde::{de::Error as _, Deserialize, Deserializer, Serialize, Serializer};
use zcash_note_encryption::{
    note_bytes::NoteBytesData, try_note_decryption, Domain, EphemeralKeyBytes, ShieldedOutput,
};

use crate::{
    config::{CONSENSUS_BRANCH_ID, FEE_BUNDLE, JOINSPLIT_BUNDLE, ZATOSHIS},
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

/// The memo every demo output carries: ZIP 302's empty memo.
const EMPTY_MEMO: [u8; 512] = {
    let mut memo = [0; 512];
    memo[0] = 0xf6;
    memo
};

/// An output note as it goes on chain: its commitment, and the note encrypted to its
/// recipient as an Ironwood (V3) note plaintext.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Output {
    /// The extracted note commitment.
    pub cmx: H32,
    /// The ephemeral public key.
    pub epk: H32,
    /// The encrypted note plaintext and memo, 580 bytes.
    #[serde(with = "hex_bytes")]
    pub enc: Vec<u8>,
}

impl Output {
    /// Encrypts `note` to its recipient with an empty memo. The ephemeral key comes
    /// from the note's `rseed` (ZIP 212), so anyone who holds the full note, such as
    /// the device, gets the same bytes.
    pub fn encrypt(note: &Note) -> Self {
        let encryption = IronwoodNoteEncryption::new(None, *note, EMPTY_MEMO);
        Self {
            cmx: H32(ExtractedNoteCommitment::from(note.commitment()).to_bytes()),
            epk: H32(IronwoodDomain::epk_bytes(encryption.epk()).0),
            enc: encryption.encrypt_note_plaintext().0.to_vec(),
        }
    }

    /// Trial-decrypts this output, whose note has `rho`, with either incoming viewing
    /// key of `fvk`. Returns the note and the scope it is under.
    pub fn decrypt(&self, fvk: &FullViewingKey, rho: &[u8; 32]) -> Option<(Note, Scope)> {
        let rho = Option::<Rho>::from(Rho::from_bytes(rho))?;
        let output = Ciphertext {
            epk: EphemeralKeyBytes(self.epk.0),
            cmx: Option::from(ExtractedNoteCommitment::from_bytes(&self.cmx.0))?,
            enc: NoteBytesData(self.enc.as_slice().try_into().ok()?),
        };
        [Scope::External, Scope::Internal]
            .into_iter()
            .find_map(|scope| {
                let ivk = PreparedIncomingViewingKey::new(&fvk.to_ivk(scope));
                try_note_decryption(&IronwoodDomain::for_rho(rho), &ivk, &output)
                    .map(|(note, _, _)| (note, scope))
            })
    }
}

/// An [`Output`] parsed for trial decryption.
struct Ciphertext {
    epk: EphemeralKeyBytes,
    cmx: ExtractedNoteCommitment,
    enc: NoteCiphertextBytes,
}

impl ShieldedOutput<IronwoodDomain> for Ciphertext {
    fn ephemeral_key(&self) -> EphemeralKeyBytes {
        EphemeralKeyBytes(self.epk.0)
    }

    fn cmstar(&self) -> &ExtractedNoteCommitment {
        &self.cmx
    }

    fn enc_ciphertext(&self) -> Option<&NoteCiphertextBytes> {
        Some(&self.enc)
    }

    fn enc_ciphertext_compact(&self) -> CompactNoteCiphertextBytes {
        NoteBytesData(*self.enc.0.first_chunk().expect("52 bytes"))
    }
}

/// One JoinSplit's effects: what it spends and what it makes. It has as many
/// outputs as inputs, a size in [`JOINSPLIT_SIZES`].
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct JoinSplit {
    /// The nullifier of each input. Output `i` takes nullifier `i` as its `rho`.
    pub nullifiers: Vec<H32>,
    /// Inputs minus outputs, in zatoshis.
    pub value_balance: i64,
    /// Its outputs, one per input.
    pub outputs: Vec<Output>,
}

impl JoinSplit {
    /// The effects of a JoinSplit with these public inputs that makes `notes`.
    pub fn new(public: &JoinSplitPublic, notes: &[Note]) -> Self {
        Self {
            nullifiers: public.nullifiers.iter().copied().map(H32).collect(),
            value_balance: public.value_balance,
            outputs: notes.iter().map(Output::encrypt).collect(),
        }
    }

    /// Its public inputs at `anchor`, as the verifiers take them.
    pub fn public(&self, anchor: &H32) -> JoinSplitPublic {
        JoinSplitPublic {
            anchor: anchor.0,
            nullifiers: self
                .nullifiers
                .iter()
                .map(|nullifier| nullifier.0)
                .collect(),
            commitments: self.outputs.iter().map(|output| output.cmx.0).collect(),
            value_balance: self.value_balance,
        }
    }

    /// How many notes it spends, which is also how many it makes.
    pub fn size(&self) -> usize {
        self.nullifiers.len()
    }
}

/// Which statement the bundle's proofs use, with what only a key switch carries.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "type")]
pub enum Kind {
    /// A software wallet's spend: the statement derives every key from `sk`.
    Software,
    /// Registers the key commitment `C`. The device's authorization proof shows that
    /// whoever holds the spending key for C's keys approved this transaction.
    KeySwitch {
        /// The key commitment C. Effecting data.
        #[serde(with = "hex_bytes")]
        commitment: [u8; 64],
        /// The device's key switch authorization proof. Authorizing data.
        #[serde(with = "hex_bytes")]
        auth_proof: Vec<u8>,
    },
    /// Spends notes under a registered key. Nothing about the key or signature is
    /// on chain.
    Payment,
}

impl Kind {
    /// The bundle's flags byte: bit 0 for the hardware statements, bit 1 for a key
    /// switch.
    fn flags(&self) -> u8 {
        match self {
            Kind::Software => 0,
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

/// A v7 transaction with one JoinSplit bundle and a fee.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Transaction {
    /// The last height it may be mined at.
    pub expiry_height: u32,
    /// The fee, which the JoinSplits' value balances pay.
    pub fee: u64,
    /// The bundle's statement, and for a key switch C and its authorization proof.
    pub kind: Kind,
    /// The JoinSplits' effects.
    pub joinsplits: Vec<JoinSplit>,
    /// The tree root every JoinSplit proves against. Authorizing data.
    pub anchor: H32,
    /// One Hinoki proof per JoinSplit, empty before proving. Authorizing data.
    #[serde(with = "hex_list")]
    pub proofs: Vec<Vec<u8>>,
}

impl Transaction {
    /// Each JoinSplit's public inputs, as the verifiers take them.
    pub fn publics(&self) -> Vec<JoinSplitPublic> {
        self.joinsplits
            .iter()
            .map(|joinsplit| joinsplit.public(&self.anchor))
            .collect()
    }

    /// Whether the value pool deltas sum to zero: the JoinSplits release exactly the
    /// fee.
    pub fn balances(&self) -> bool {
        let released: i128 = self
            .joinsplits
            .iter()
            .map(|joinsplit| i128::from(joinsplit.value_balance))
            .sum();
        released == i128::from(self.fee)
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
        let mut bundle = bundle_id(JOINSPLIT_BUNDLE);
        bundle.extend(self.effects_digest());
        let mut personal = *b"ZcashTxHash_\0\0\0\0";
        personal[12..].copy_from_slice(&CONSENSUS_BRANCH_ID.to_le_bytes());
        hash(
            &personal,
            &[
                &header,
                &hash(b"ZTxIdVPDeltaHash", &[&deltas]),
                &hash(b"ZTxIdEffBnd_Hash", &[&bundle]),
            ],
        )
    }

    /// The SigHash that the proofs, the device's signature and its authorization
    /// proof all bind: ZIP 248's variant 0 signature digest for the JoinSplit bundle,
    /// with an empty signature context. Proofs aren't covered.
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
        for data in [self.effecting_data(), self.authorizing_data()] {
            out.extend(compact_size(1));
            out.extend(bundle_id(JOINSPLIT_BUNDLE));
            out.extend(compact_size(data.len() as u64));
            out.extend(data);
        }
        out
    }

    /// Parses an unsigned transaction, as a hardware wallet takes it: no JoinSplit
    /// proofs and, for a key switch, an empty authorization proof. Refuses any bytes
    /// [`Transaction::encode`] wouldn't write for what it parsed.
    pub fn decode_unsigned(bytes: &[u8]) -> Result<Self, String> {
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
        let mut bundle = || -> Result<_, String> {
            // A count of one, the bundle's type and variant, then its data.
            reader.compact_size()?;
            reader.compact_size()?;
            reader.compact_size()?;
            Ok(Reader::over(reader.compact_bytes()?))
        };
        let (mut effecting, mut authorizing) = (bundle()?, bundle()?);
        reader.finish()?;

        let output = |reader: &mut Reader| -> Result<_, String> {
            Ok(Output {
                cmx: H32(reader.array()?),
                epk: H32(reader.array()?),
                enc: reader.take(580)?.to_vec(),
            })
        };
        let mut joinsplits = Vec::new();
        for _ in 0..effecting.compact_size()? {
            let size = effecting.compact_size()?;
            if !JOINSPLIT_SIZES.iter().any(|&known| known as u64 == size) {
                return Err(format!("no JoinSplit takes {size} notes"));
            }
            let nullifiers = (0..size)
                .map(|_| effecting.array().map(H32))
                .collect::<Result<_, _>>()?;
            let value_balance = i64::from_le_bytes(effecting.array()?);
            let outputs = (0..size)
                .map(|_| output(&mut effecting))
                .collect::<Result<_, _>>()?;
            joinsplits.push(JoinSplit {
                nullifiers,
                value_balance,
                outputs,
            });
        }
        let kind = match effecting.byte()? {
            1 => Kind::Payment,
            3 => Kind::KeySwitch {
                commitment: effecting.array()?,
                auth_proof: Vec::new(),
            },
            _ => return Err("not a hardware wallet bundle".into()),
        };
        effecting.finish()?;
        let anchor = H32(authorizing.array()?);
        if matches!(kind, Kind::KeySwitch { .. }) && !authorizing.compact_bytes()?.is_empty() {
            return Err("the key switch already carries an authorization proof".into());
        }
        authorizing.finish()?;

        let tx = Self {
            expiry_height,
            fee,
            kind,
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
        let released = self
            .joinsplits
            .iter()
            .map(|joinsplit| joinsplit.value_balance)
            .sum();
        [
            (JOINSPLIT_BUNDLE, released),
            (FEE_BUNDLE, -(self.fee as i64)),
        ]
        .into_iter()
        .filter(|(_, value)| *value != 0)
        .collect()
    }

    /// The bundle's effecting data: the JoinSplits, each led by its size, the flags
    /// and C.
    fn effecting_data(&self) -> Vec<u8> {
        let mut out = compact_size(self.joinsplits.len() as u64);
        for joinsplit in &self.joinsplits {
            out.extend(compact_size(joinsplit.size() as u64));
            for nullifier in &joinsplit.nullifiers {
                out.extend(nullifier.0);
            }
            out.extend(joinsplit.value_balance.to_le_bytes());
            for output in &joinsplit.outputs {
                out.extend(output.cmx.0);
                out.extend(output.epk.0);
                out.extend(&output.enc);
            }
        }
        out.push(self.kind.flags());
        if let Some(commitment) = self.kind.commitment() {
            out.extend(commitment);
        }
        out
    }

    /// The bundle's authorizing data: the anchor, the proofs and, for a key switch,
    /// the authorization proof.
    fn authorizing_data(&self) -> Vec<u8> {
        let mut out = self.anchor.0.to_vec();
        for proof in &self.proofs {
            out.extend(compact_size(proof.len() as u64));
            out.extend(proof);
        }
        if let Kind::KeySwitch { auth_proof, .. } = &self.kind {
            out.extend(compact_size(auth_proof.len() as u64));
            out.extend(auth_proof);
        }
        out
    }

    /// The bundle's effects digest, shaped like the Ironwood bundle's (ZIP 248
    /// T.3.4): the compact parts, the memos, the rest, then the flags and C.
    fn effects_digest(&self) -> [u8; 32] {
        let (mut compact, mut memos, mut rest) = (Vec::new(), Vec::new(), Vec::new());
        for joinsplit in &self.joinsplits {
            for nullifier in &joinsplit.nullifiers {
                compact.extend(nullifier.0);
            }
            rest.extend(compact_size(joinsplit.size() as u64));
            rest.extend(joinsplit.value_balance.to_le_bytes());
            for output in &joinsplit.outputs {
                compact.extend(output.cmx.0);
                compact.extend(output.epk.0);
                compact.extend(&output.enc[..52]);
                memos.extend(&output.enc[52..564]);
                rest.extend(&output.enc[564..]);
            }
        }
        let mut tail = vec![self.kind.flags()];
        if let Some(commitment) = self.kind.commitment() {
            tail.extend(commitment);
        }
        hash(
            b"ZTxIdIrnJSpl_Hsh",
            &[
                &hash(b"ZTxIdIrnJSplCHsh", &[&compact]),
                &hash(b"ZTxIdIrnJSplMHsh", &[&memos]),
                &hash(b"ZTxIdIrnJSplNHsh", &[&rest]),
                &tail,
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
