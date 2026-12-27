//! A real Zakura node that stands behind the demo chain, on a Regtest chain that
//! `scripts/hw-demo/run-node.sh` starts: its RPC, the block rewards that pay the wallets'
//! old notes, and its blocks as the demo chain keeps them.

use std::{
    convert::Infallible,
    io::{Read, Write},
    net::{TcpStream, ToSocketAddrs},
    time::Duration,
};

use orchard::{note_encryption::CompactAction, Address};
use released_primitives::transaction::{
    builder::{BuildConfig, Builder},
    fees::zip317::FeeRule,
};
use released_protocol::{
    consensus::BlockHeight, local_consensus::LocalNetwork, memo::MemoBytes, value::Zatoshis,
};
use released_transparent::{address::TransparentAddress, builder::TransparentSigningSet};
use sapling_crypto::prover::mock::{MockOutputProver, MockSpendProver};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use zcash_primitives::transaction::{
    v7::{
        bonsai_joinsplit::{Kind, Transaction as JoinSplitTransaction},
        Envelope,
    },
    Transaction,
};
use zcash_protocol::consensus::BranchId;

use crate::{
    chain::OrchardAction,
    tx::{Output, Payload, EMPTY_MEMO, H32},
};

/// The first block's lockbox payout in `run-node.sh`: a script hash and zatoshis.
const LOCKBOX_PAYOUT: ([u8; 20], u64) = (
    [
        0xd2, 0xf1, 0xb4, 0x36, 0x49, 0x0d, 0x63, 0xfc, 0x07, 0x8d, 0x8a, 0xed, 0x2d, 0x96, 0x6b,
        0xd3, 0xe4, 0x0d, 0x79, 0xf0,
    ],
    1_500_000,
);
/// The height that Ironwood opens at in `run-node.sh`, and Orchard closes.
const IRONWOOD_HEIGHT: u32 = 2;

/// The node's RPC address, `host:port`.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Node(pub String);

/// Why a call has no result.
#[derive(Debug)]
pub enum Failure {
    /// The node refused it.
    Refused(String),
    /// The node didn't answer, so it may have done it.
    NoAnswer(String),
}

impl From<Failure> for String {
    fn from(failure: Failure) -> Self {
        match failure {
            Failure::Refused(reason) => format!("the node refused: {reason}"),
            Failure::NoAnswer(reason) => format!("no answer from the node: {reason}"),
        }
    }
}

impl Node {
    /// Calls `method`.
    pub fn call(&self, method: &str, params: Value) -> Result<Value, Failure> {
        let request = json!({"jsonrpc": "2.0", "id": 1, "method": method, "params": params});
        let answer = self
            .post(&request.to_string())
            .map_err(|error| Failure::NoAnswer(format!("{method} at {}: {error}", self.0)))?;
        match answer.get("error").filter(|error| !error.is_null()) {
            Some(error) => Err(Failure::Refused(
                (error["message"].as_str()).map_or_else(|| error.to_string(), Into::into),
            )),
            None => Ok(answer["result"].clone()),
        }
    }

    /// Posts `body` over HTTP and returns the JSON in the answer.
    fn post(&self, body: &str) -> std::io::Result<Value> {
        let address = self.0.to_socket_addrs()?.next();
        let address = address.ok_or(std::io::ErrorKind::AddrNotAvailable)?;
        let mut stream = TcpStream::connect_timeout(&address, Duration::from_secs(5))?;
        // The node compiles the circuits' keys before its first check.
        stream.set_read_timeout(Some(Duration::from_secs(120)))?;
        write!(
            stream,
            "POST / HTTP/1.1\r\nHost: {}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
            self.0,
            body.len()
        )?;
        let mut answer = String::new();
        stream.read_to_string(&mut answer)?;
        let (_, body) = answer
            .split_once("\r\n\r\n")
            .ok_or(std::io::ErrorKind::InvalidData)?;
        Ok(serde_json::from_str(body)?)
    }

    /// The height of the last block.
    pub fn height(&self) -> Result<u32, Failure> {
        let height = self.call("getblockcount", json!([]))?;
        Ok(height.as_u64().unwrap_or_default() as u32)
    }

    /// The transactions of the block at `height`.
    pub fn block(&self, height: u32) -> Result<Vec<Mined>, String> {
        let block = self.call("getblock", json!([height.to_string(), 2]))?;
        let transactions = block["tx"]
            .as_array()
            .ok_or("a block without transactions")?;
        (transactions.iter())
            .map(|tx| Mined::read(&hex_field(&tx["hex"])?))
            .collect()
    }

    /// The root of the node's rehashed Ironwood tree after the block at `height`, or `None`
    /// if the tree is empty.
    pub fn root(&self, height: u32) -> Result<Option<H32>, String> {
        let trees = self.call("z_getrecoverytreestate", json!([height.to_string()]))?;
        let root = &trees["ironwood"]["root"];
        if root.is_null() {
            return Ok(None);
        }
        Ok(Some(H32(array(hex_field(root)?)?)))
    }

    /// Mines a block whose reward pays `notes`, and the `rest` of it to that address: Orchard
    /// notes in the first block, Ironwood ones after it.
    pub fn mine_reward(&self, notes: &[(Address, u64)], rest: Address) -> Result<(), String> {
        let template = self.call("getblocktemplate", json!([]))?;
        let height = template["height"].as_u64().ok_or("no height")? as u32;
        let subsidy = self.call("getblocksubsidy", json!([height]))?;
        let reward = (subsidy["miner"].as_f64()).ok_or("no block reward")?;
        // Whole zatoshis, which a double of this size holds exactly once rounded.
        let reward = (reward * crate::config::ZATOSHIS as f64).round() as u64;
        let paid: u64 = notes.iter().map(|(_, value)| value).sum();
        let left = reward.checked_sub(paid);
        let left = left.ok_or("the block reward doesn't cover its notes")?;
        let notes = [notes, &[(rest, left)]].concat();
        let coinbase = reward_transaction(height, &notes)?;
        let mut coinbase_bytes = Vec::new();
        (coinbase.write(&mut coinbase_bytes)).map_err(|error| error.to_string())?;

        // A block of one transaction: that's the root of both its trees.
        // RPCs show hashes in reverse.
        let hash = |value: &Value| -> Result<[u8; 32], String> {
            let mut bytes: [u8; 32] = array(hex_field(value)?)?;
            bytes.reverse();
            Ok(bytes)
        };
        let commitment = blake2b_simd::Params::new()
            .hash_length(32)
            .personal(b"ZcashBlockCommit")
            .to_state()
            .update(&hash(&template["defaultroots"]["chainhistoryroot"])?)
            .update(coinbase.auth_commitment().as_bytes())
            .update(&[0; 32])
            .finalize();
        let bits: [u8; 4] = array(hex_field(&template["bits"])?)?;
        let time = template["curtime"].as_u64().ok_or("no time")? as u32;
        let block = [
            &4u32.to_le_bytes()[..],
            &hash(&template["previousblockhash"])?,
            coinbase.txid().as_ref(),
            commitment.as_bytes(),
            &time.to_le_bytes(),
            &u32::from_be_bytes(bits).to_le_bytes(),
            &[0; 32],
            // Regtest's Equihash solution, which this chain doesn't check.
            &[36],
            &[0; 36],
            &[1],
            &coinbase_bytes,
        ]
        .concat();
        match self.call("submitblock", json!([hex::encode(block)]))? {
            Value::Null => Ok(()),
            answer => Err(format!("the node refused a block reward: {answer}")),
        }
    }
}

/// The coinbase that pays `notes` at `height`. The released Zcash crates build it, since
/// Common proves no new Orchard notes.
fn reward_transaction(
    height: u32,
    notes: &[(Address, u64)],
) -> Result<released_primitives::transaction::Transaction, String> {
    let first = Some(BlockHeight::from_u32(1));
    let network = LocalNetwork {
        overwinter: first,
        sapling: first,
        blossom: first,
        heartwood: first,
        canopy: first,
        nu5: first,
        nu6: first,
        nu6_1: first,
        nu6_2: first,
        nu6_3: Some(BlockHeight::from_u32(IRONWOOD_HEIGHT)),
        nu7: None,
    };
    let config = BuildConfig::Coinbase { miner_data: None };
    let mut builder = Builder::new(network, height.into(), config);
    let zatoshis = |value: u64| Zatoshis::from_u64(value).map_err(|error| format!("{error:?}"));
    if height == 1 {
        let (script, value) = LOCKBOX_PAYOUT;
        builder
            .add_transparent_output(&TransparentAddress::ScriptHash(script), zatoshis(value)?)
            .map_err(|error| error.to_string())?;
    }
    for &(address, value) in notes {
        let address =
            released_orchard::Address::from_raw_address_bytes(&address.to_raw_address_bytes());
        let address = Option::from(address).ok_or("an address of the released crates")?;
        // ZIP 213: anyone can read a coinbase's notes.
        let ovk = Some(released_orchard::keys::OutgoingViewingKey::from([0; 32]));
        let memo = MemoBytes::from_bytes(&EMPTY_MEMO).expect("it fits");
        if height < IRONWOOD_HEIGHT {
            builder.add_orchard_output::<Infallible>(ovk, address, zatoshis(value)?, memo)
        } else {
            builder.add_ironwood_output::<Infallible>(ovk, address, zatoshis(value)?, memo)
        }
        .map_err(|error| error.to_string())?;
    }
    let built = builder
        .build(
            &TransparentSigningSet::new(),
            &[],
            &[],
            rand::rng(),
            &MockSpendProver,
            &MockOutputProver,
            &FeeRule::standard(),
        )
        .map_err(|error| error.to_string())?;
    Ok(built.transaction().clone())
}

/// What a mined transaction changes on the demo chain.
#[derive(Default)]
pub struct Mined {
    /// Its id.
    pub txid: H32,
    /// Its Orchard actions.
    pub orchard: Vec<OrchardAction>,
    /// The nullifiers that its proofs of old Orchard notes reveal.
    pub orchard_nullifiers: Vec<H32>,
    /// The Ironwood nullifiers it reveals.
    pub nullifiers: Vec<H32>,
    /// Its Ironwood outputs, each after the `rho` its note takes.
    pub outputs: Vec<(H32, Output)>,
}

impl Mined {
    /// Reads the transaction `bytes`, with JoinSplits or of an older kind.
    fn read(bytes: &[u8]) -> Result<Self, String> {
        let joinsplits = Envelope::read(bytes).ok();
        let joinsplits = joinsplits.and_then(|tx| JoinSplitTransaction::parse(&tx).ok());
        match joinsplits {
            Some(tx) => Ok(Self::joinsplits(&tx)),
            // Only transactions before v5 need the branch, and this chain has none but the
            // genesis block's, which is the same on every branch.
            None => Transaction::read(bytes, BranchId::Nu9)
                .map(|tx| Self::actions(&tx))
                .map_err(|error| format!("reading a mined transaction: {error}")),
        }
    }

    /// What a key switch or a payment after it changes.
    fn joinsplits(tx: &JoinSplitTransaction) -> Self {
        let effects = tx.effects();
        let mut mined = Self {
            txid: H32(*effects.txid().as_ref()),
            ..Self::default()
        };
        if let Kind::KeySwitch { orchard, .. } = effects.kind() {
            let nullifiers = orchard.iter().flat_map(|spend| spend.nullifiers);
            mined.orchard_nullifiers = nullifiers.map(|nf| H32(nf.to_bytes())).collect();
        }
        let mut payloads = effects.payloads().iter();
        for joinsplit in effects.joinsplits() {
            let nullifiers = joinsplit.nullifiers.iter().map(|nf| H32(nf.to_bytes()));
            for (rho, output) in nullifiers.clone().zip(&joinsplit.outputs) {
                let payload = payloads.next().expect("each output has a payload").clone();
                let output = Output::from_parts(output, Payload::Full(payload));
                mined.outputs.push((rho, output));
            }
            mined.nullifiers.extend(nullifiers);
        }
        mined
    }

    /// What a transaction with Orchard and Ironwood actions changes.
    fn actions(tx: &Transaction) -> Self {
        let mut mined = Self {
            txid: H32(*tx.txid().as_ref()),
            ..Self::default()
        };
        for action in tx
            .orchard_bundle()
            .iter()
            .flat_map(|bundle| bundle.actions())
        {
            (mined.orchard).push(OrchardAction::from(CompactAction::from(action)));
        }
        for action in tx
            .ironwood_bundle()
            .iter()
            .flat_map(|bundle| bundle.actions())
        {
            let nullifier = H32(action.nullifier().to_bytes());
            let ciphertexts = action.encrypted_note();
            let output = Output {
                cmx: H32(action.cmx().to_bytes()),
                epk: H32(ciphertexts.epk_bytes),
                enc: ciphertexts.enc_ciphertext.to_vec(),
                out: ciphertexts.out_ciphertext.to_vec(),
                // Wallets find their notes without it, and it isn't in the note tree.
                payload: Payload::Hash(H32::default()),
            };
            mined.nullifiers.push(nullifier);
            mined.outputs.push((nullifier, output));
        }
        mined
    }
}

/// The bytes of a hex string in an answer.
fn hex_field(value: &Value) -> Result<Vec<u8>, String> {
    let text = value.as_str().ok_or("the node's answer lacks a field")?;
    hex::decode(text).map_err(|error| error.to_string())
}

/// `bytes`, which must be `N` long.
fn array<const N: usize>(bytes: Vec<u8>) -> Result<[u8; N], String> {
    (bytes.try_into()).map_err(|_| "the node's answer has the wrong length".into())
}
