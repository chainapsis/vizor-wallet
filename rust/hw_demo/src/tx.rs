//! Demo transactions as they go on chain, and their SigHash.

use orchard::circuit::hardware_wallet::JoinSplitPublic;
use serde::{de::Error as _, Deserialize, Deserializer, Serialize, Serializer};

use crate::config::SIGHASH_PERSONAL;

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

/// The public inputs of one JoinSplit, besides SigHash and C.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Body {
    /// The tree root that the inputs and, for a payment, the registration are in.
    pub anchor: H32,
    /// The nullifier of each input.
    pub nullifiers: [H32; 2],
    /// The note commitment of each output.
    pub commitments: [H32; 2],
    /// Inputs minus outputs, in zatoshis: what the JoinSplit pays toward the fee.
    pub value_balance: i64,
}

impl From<&JoinSplitPublic> for Body {
    fn from(public: &JoinSplitPublic) -> Self {
        Self {
            anchor: H32(public.anchor),
            nullifiers: public.nullifiers.map(H32),
            commitments: public.commitments.map(H32),
            value_balance: public.value_balance,
        }
    }
}

impl Body {
    /// The same inputs, as the orchard verifier takes them.
    pub fn public(&self) -> JoinSplitPublic {
        JoinSplitPublic {
            anchor: self.anchor.0,
            nullifiers: self.nullifiers.map(|nullifier| nullifier.0),
            commitments: self.commitments.map(|commitment| commitment.0),
            value_balance: self.value_balance,
        }
    }
}

/// One JoinSplit as it goes on chain.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct JoinSplit {
    /// Its public inputs.
    pub body: Body,
    /// Its Hinoki proof.
    #[serde(with = "hex_bytes")]
    pub proof: Vec<u8>,
}

/// What kind of transaction this is, with what only that kind carries.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "type")]
pub enum Kind {
    /// Registers the key commitment `C`. The device's authorization proof shows
    /// that whoever holds the spending key for C's keys signed this transaction.
    KeySwitch {
        /// The key commitment C.
        #[serde(with = "hex_bytes")]
        commitment: [u8; 64],
        /// The device's key switch authorization proof.
        #[serde(with = "hex_bytes")]
        auth_proof: Vec<u8>,
    },
    /// Spends notes under a registered key. Nothing about the key or signature is
    /// on chain.
    Payment,
}

/// A demo transaction.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Transaction {
    /// Its kind.
    pub kind: Kind,
    /// Its JoinSplits.
    pub joinsplits: Vec<JoinSplit>,
}

impl Transaction {
    /// The SigHash of this transaction.
    pub fn sighash(&self) -> [u8; 32] {
        let commitment = match &self.kind {
            Kind::KeySwitch { commitment, .. } => Some(commitment),
            Kind::Payment => None,
        };
        sighash(
            commitment,
            self.joinsplits.iter().map(|joinsplit| &joinsplit.body),
        )
    }

    /// The fee: what the JoinSplits take out of the pool.
    pub fn fee(&self) -> i64 {
        self.joinsplits
            .iter()
            .map(|joinsplit| joinsplit.body.value_balance)
            .sum()
    }
}

/// The demo SigHash: BLAKE2b-256 over the kind, C for a key switch, and every
/// JoinSplit's public inputs. Proofs aren't covered, as in ZIP 244.
pub fn sighash<'a>(
    commitment: Option<&[u8; 64]>,
    bodies: impl Iterator<Item = &'a Body>,
) -> [u8; 32] {
    let mut state = blake2b_simd::Params::new()
        .hash_length(32)
        .personal(SIGHASH_PERSONAL)
        .to_state();
    match commitment {
        Some(commitment) => state.update(&[1]).update(commitment),
        None => state.update(&[0]),
    };
    for body in bodies {
        state.update(&body.anchor.0);
        for nullifier in &body.nullifiers {
            state.update(&nullifier.0);
        }
        for commitment in &body.commitments {
            state.update(&commitment.0);
        }
        state.update(&body.value_balance.to_le_bytes());
    }
    state
        .finalize()
        .as_bytes()
        .try_into()
        .expect("32-byte hash")
}
