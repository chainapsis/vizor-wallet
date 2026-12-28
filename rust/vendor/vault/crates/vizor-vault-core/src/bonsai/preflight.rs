//! Allocation-free structural pass before the upstream ZIP 374 PCZT version 3 parser.
//!
//! A short `postcard` input can claim very long collections. Upstream's wire
//! types are private, so this reader walks the same fields in the same order
//! over borrowed bytes. It admits only the shapes this module reviews; every other
//! collection, option and bundle must be absent.

use transparent::sighash::SIGHASH_ALL;
use vizor_vault_protocol::signing_limits::{MAX_PQ_INPUTS, MAX_PQ_TRANSPARENT_INPUTS};
use zcash_note_encryption::{ENC_CIPHERTEXT_SIZE, OUT_CIPHERTEXT_SIZE};

use super::{
    PqError,
    shielding::{ACTIONS, SealedNote},
};

/// Outputs to review: transparent, post-quantum, and one for each Ironwood action.
pub(super) const MAX_OUTPUTS: usize = vizor_vault_protocol::signing_limits::MAX_PQ_OUTPUTS;
const PQ_INPUTS: u64 = MAX_PQ_INPUTS as u64;
// Standard P2PKH and P2SH scripts are 25 and 23 bytes.
const MAX_SCRIPT_BYTES: usize = 25;
const P2PKH_SCRIPT_BYTES: usize = 25;
const PUBLIC_KEY_BYTES: usize = 33;
const PQ_PUBLIC_KEY_BYTES: usize = 40;
// A paid key's origin, and room for those of a few other signers' keys.
const MAX_OUTPUT_KEY_ORIGINS: usize = 4;
// m / purpose' / coin type' / account' / scope / child.
const BIP44_PATH_STEPS: u64 = 5;
// A one-byte push, a 40-byte Bonsai key and OP_CHECKPQSIG.
const SINGLE_KEY_BODY_BYTES: usize = 42;
// ZIP 374. Version 4 was the format before it.
const PCZT_VERSION: u32 = 3;
// Bound even other participants' derivation paths before walking their elements.
const MAX_KEY_ORIGIN_PATH: usize = 8;
const ORCHARD_ADDRESS_BYTES: usize = 43;
const ORCHARD_VIEWING_KEY_BYTES: usize = 96;
// A Merkle path of 32 hashes.
const WITNESS_BYTES: usize = 32 * 32;
// Spends, outputs and cross-address transfers enabled, as upstream builds it.
const IRONWOOD_FLAGS: u8 = 0b111;
// The wire's second note version, which is 3.
const NOTE_VERSION_3: u64 = 1;

#[cfg_attr(test, derive(Debug, PartialEq, Eq))]
pub(super) struct Preflight<'a> {
    #[cfg(test)]
    pub(super) expiry_height: u64,
    /// The outputs of the Ironwood bundle, if there is one.
    pub(super) ironwood: Option<[SealedNote<'a>; ACTIONS]>,
}

pub(super) fn pczt(bytes: &[u8], coin_type: u32) -> Result<Preflight<'_>, PqError> {
    parse_coin_member(bytes, coin_type, Some(false))
}

/// What an ordinary signing-round member's version 3 PCZT declares before upstream
/// parses it.
#[cfg_attr(test, derive(Debug, PartialEq, Eq))]
pub(crate) struct RoundPreflight {
    pub(crate) consensus_branch_id: u32,
    /// Offsets of the absent viewing-key options of unsigned Ironwood spends.
    keyless_spends: Vec<usize>,
}

impl RoundPreflight {
    /// The member with the selected account's viewing key stated for each unsigned
    /// spend that omits it, for the upstream review only. Digests, responses and
    /// signatures keep using the request's own bytes. A stated key is never replaced.
    pub(crate) fn with_viewing_key(
        &self,
        bytes: &[u8],
        key: &[u8; ORCHARD_VIEWING_KEY_BYTES],
    ) -> Vec<u8> {
        let mut filled = Vec::with_capacity(bytes.len() + self.keyless_spends.len() * key.len());
        let mut copied = 0;
        for &offset in &self.keyless_spends {
            filled.extend_from_slice(&bytes[copied..offset]);
            filled.push(1);
            filled.extend_from_slice(key);
            copied = offset + 1;
        }
        filled.extend_from_slice(&bytes[copied..]);
        filled
    }
}

/// Select the structural walk before allocating or parsing the member.
pub(crate) fn round_payment(
    bytes: &[u8],
    coin_type: u32,
    max_actions: usize,
) -> Result<RoundPreflight, PqError> {
    let mut r = Reader { bytes };
    if r.take(4)? != b"PCZT" {
        return Err(PqError::Malformed);
    }
    if r.take(4)? != PCZT_VERSION.to_le_bytes() {
        return Err(PqError::Unsupported);
    }
    r.varint()?; // tx_version
    r.varint()?; // version_group_id
    let consensus_branch_id = u32::try_from(r.varint()?).map_err(|_| PqError::Unsupported)?;
    if r.option()? && r.varint()? != 0 {
        return Err(PqError::Unsupported); // fallback_lock_time
    }
    r.varint()?; // expiry_height
    r.varint()?; // fee
    if r.varint()? != 0 {
        return Err(PqError::Unsupported); // zip233_amount
    }
    if r.varint()? != u64::from(coin_type) {
        return Err(PqError::WrongNetwork);
    }
    if r.byte()? != 0 {
        return Err(PqError::Unsupported); // tx_modifiable
    }
    r.absent_collection()?; // proprietary

    // The transparent bundle carries only post-quantum outputs.
    if !r.option()? {
        return Err(PqError::Unsupported);
    }
    // Only Ironwood-funded members have three empty collections here.
    if !r.bytes.starts_with(&[0, 0, 0]) {
        if bytes.len() > vizor_vault_protocol::signing_limits::MAX_PQ_PCZT_BYTES {
            return Err(PqError::ResourceLimit);
        }
        parse_coin_member(bytes, coin_type, None)?;
        return Ok(RoundPreflight {
            consensus_branch_id,
            keyless_spends: Vec::new(),
        });
    }
    r.absent_collection()?; // legacy inputs
    r.absent_collection()?; // legacy outputs
    r.absent_collection()?; // post-quantum inputs
    let pq_outputs = r.count(MAX_OUTPUTS)?;
    if pq_outputs == 0 {
        return Err(PqError::Unsupported);
    }
    for _ in 0..pq_outputs {
        r.pq_output_prefix()?;
        if r.option()? {
            r.blob(crate::MAX_REVIEW_ADDRESS_BYTES)?; // user_address
        }
        r.absent_collection()?; // proprietary
    }

    r.absent_option()?; // sapling
    r.absent_option()?; // orchard
    r.required()?; // ironwood
    let actions = r.count(max_actions)?;
    if actions == 0 {
        return Err(PqError::Unsupported);
    }
    let mut keyless_spends = Vec::new();
    for _ in 0..actions {
        if let Some(remaining) = r.round_action()? {
            keyless_spends.push(bytes.len() - remaining);
        }
    }
    if r.byte()? != IRONWOOD_FLAGS {
        return Err(PqError::Unsupported);
    }
    r.varint()?; // value_sum magnitude
    r.option()?; // value_sum sign
    r.required_array::<32>()?; // anchor
    if r.varint()? != NOTE_VERSION_3 {
        return Err(PqError::Unsupported);
    }
    if r.option()? {
        // The remaining request bytes bound an attached proof.
        r.blob(usize::MAX)?;
    }
    if r.option()? {
        r.array::<32>()?; // bsk
    }
    if !r.bytes.is_empty() {
        return Err(PqError::Malformed);
    }
    Ok(RoundPreflight {
        consensus_branch_id,
        keyless_spends,
    })
}

fn parse_coin_member(
    bytes: &[u8],
    coin_type: u32,
    tex: Option<bool>,
) -> Result<Preflight<'_>, PqError> {
    let mut r = Reader { bytes };
    if r.take(4)? != b"PCZT" {
        return Err(PqError::Malformed);
    }
    if r.take(4)? != PCZT_VERSION.to_le_bytes() {
        return Err(PqError::Unsupported);
    }

    // Global. The review shows no lock time and no burn, so neither may be set.
    r.varint()?; // tx_version
    r.varint()?; // version_group_id
    r.varint()?; // consensus_branch_id
    if r.option()? && r.varint()? != 0 {
        return Err(PqError::Unsupported); // fallback_lock_time
    }
    let _expiry_height = r.varint()?;
    r.varint()?; // fee
    if r.varint()? != 0 {
        return Err(PqError::Unsupported); // zip233_amount
    }
    if r.varint()? != u64::from(coin_type) {
        return Err(PqError::WrongNetwork);
    }
    // Nothing may change the reviewed inputs or outputs.
    if r.byte()? != 0 {
        return Err(PqError::Unsupported); // tx_modifiable
    }
    r.absent_collection()?; // proprietary

    // Transparent bundle, which holds both kinds of coin.
    if !r.option()? {
        return Err(PqError::InputCount);
    }
    let transparent_inputs = r.count(MAX_PQ_TRANSPARENT_INPUTS)?;
    for _ in 0..transparent_inputs {
        r.transparent_input()?;
    }
    let transparent_outputs = r.count(MAX_OUTPUTS)?;
    for _ in 0..transparent_outputs {
        r.varint()?; // value
        r.blob(MAX_SCRIPT_BYTES)?; // script_pubkey
        r.absent_option()?; // redeem_script
        match r.varint()? {
            0 => (),
            // A move-in proves its change by its inputs instead.
            1 if transparent_inputs == 0 => r.bip32_derivation()?,
            _ => return Err(PqError::Unsupported),
        }
        if r.option()? {
            r.blob(crate::MAX_REVIEW_ADDRESS_BYTES)?; // user_address
        }
        r.absent_collection()?; // proprietary
    }

    // Post-quantum bundle. One request spends one kind of coin.
    match (transparent_inputs, r.varint()?) {
        (0, count @ 1..=PQ_INPUTS) => {
            for _ in 0..count {
                r.pq_input()?;
            }
        }
        (1.., 0) => (),
        _ => return Err(PqError::InputCount),
    }
    let pq_outputs = r.count(MAX_OUTPUTS - transparent_outputs)?;
    for _ in 0..pq_outputs {
        r.pq_output_prefix()?;
        // Upstream checks a user address only when it signs, which a move-in never does.
        r.absent_option()?; // user_address
        r.absent_collection()?; // proprietary
    }
    // Ordinary coins move to post-quantum keys, so at least one output pays one.
    if tex.unwrap_or(transparent_inputs > 0 && pq_outputs == 0) {
        if (transparent_inputs, transparent_outputs, pq_outputs) != (1, 1, 0) {
            return Err(PqError::Unsupported);
        }
    } else if transparent_inputs > 0 && pq_outputs == 0 {
        return Err(PqError::Unsupported);
    }

    r.absent_option()?; // sapling
    r.absent_option()?; // orchard

    // Ironwood bundle. A move-in shields nothing.
    let outputs = transparent_outputs + pq_outputs;
    let ironwood = match r.option()? {
        false if outputs == 0 => return Err(PqError::Amounts),
        false => None,
        true if transparent_inputs > 0 => return Err(PqError::Unsupported),
        true if outputs + ACTIONS > MAX_OUTPUTS => return Err(PqError::ResourceLimit),
        true => Some(r.ironwood(bytes.len())?),
    };
    if !r.bytes.is_empty() {
        return Err(PqError::Malformed);
    }
    Ok(Preflight {
        #[cfg(test)]
        expiry_height: _expiry_height,
        ironwood,
    })
}

struct Reader<'a> {
    bytes: &'a [u8],
}

impl<'a> Reader<'a> {
    fn take(&mut self, length: usize) -> Result<&'a [u8], PqError> {
        let (head, tail) = self
            .bytes
            .split_at_checked(length)
            .ok_or(PqError::Malformed)?;
        self.bytes = tail;
        Ok(head)
    }

    fn array<const N: usize>(&mut self) -> Result<&'a [u8; N], PqError> {
        let (head, tail) = self.bytes.split_first_chunk().ok_or(PqError::Malformed)?;
        self.bytes = tail;
        Ok(head)
    }

    fn byte(&mut self) -> Result<u8, PqError> {
        self.take(1)?.first().copied().ok_or(PqError::Malformed)
    }

    fn varint(&mut self) -> Result<u64, PqError> {
        let mut value = 0u64;
        for shift in (0..64).step_by(7) {
            let byte = self.byte()?;
            let part = u64::from(byte & 0x7f);
            if shift == 63 && part > 1 {
                return Err(PqError::Malformed);
            }
            value |= part << shift;
            if byte & 0x80 == 0 {
                return Ok(value);
            }
        }
        Err(PqError::Malformed)
    }

    fn option(&mut self) -> Result<bool, PqError> {
        match self.byte()? {
            0 => Ok(false),
            1 => Ok(true),
            _ => Err(PqError::Malformed),
        }
    }

    fn absent_option(&mut self) -> Result<(), PqError> {
        if self.option()? {
            return Err(PqError::Unsupported);
        }
        Ok(())
    }

    fn required(&mut self) -> Result<(), PqError> {
        if !self.option()? {
            return Err(PqError::Unsupported);
        }
        Ok(())
    }

    fn required_array<const N: usize>(&mut self) -> Result<&'a [u8; N], PqError> {
        self.required()?;
        self.array()
    }

    fn absent_collection(&mut self) -> Result<(), PqError> {
        if self.varint()? != 0 {
            return Err(PqError::Unsupported);
        }
        Ok(())
    }

    fn count(&mut self, max: usize) -> Result<usize, PqError> {
        usize::try_from(self.varint()?)
            .ok()
            .filter(|count| *count <= max)
            .ok_or(PqError::ResourceLimit)
    }

    /// Skips a length-prefixed byte string and returns its length.
    fn blob(&mut self, max: usize) -> Result<usize, PqError> {
        let length = self.count(max)?;
        self.take(length)?;
        Ok(length)
    }

    /// The caller decides whether the output may declare a user address.
    fn pq_output_prefix(&mut self) -> Result<(), PqError> {
        self.varint()?; // value
        self.take(2)?; // format, scheme
        self.take(32)?; // commitment
        if self.option()? && self.blob(SINGLE_KEY_BODY_BYTES)? != SINGLE_KEY_BODY_BYTES {
            return Err(PqError::Unsupported); // body
        }
        for _ in 0..self.count(MAX_OUTPUT_KEY_ORIGINS)? {
            self.take(PQ_PUBLIC_KEY_BYTES)?;
            self.key_origin()?;
        }
        Ok(())
    }

    fn final_sequence(&mut self) -> Result<(), PqError> {
        if self.option()? && self.varint()? != u64::from(u32::MAX) {
            return Err(PqError::Unsupported);
        }
        Ok(())
    }

    /// Skips one unsigned P2PKH coin and the one path of its key.
    fn transparent_input(&mut self) -> Result<(), PqError> {
        self.take(32)?; // prevout_txid
        self.varint()?; // prevout_index
        self.final_sequence()?;
        self.absent_option()?; // required_time_lock_time
        self.absent_option()?; // required_height_lock_time
        self.absent_option()?; // script_sig
        self.varint()?; // value
        if self.varint()? != P2PKH_SCRIPT_BYTES as u64 {
            return Err(PqError::Unsupported);
        }
        self.take(P2PKH_SCRIPT_BYTES)?; // script_pubkey
        self.absent_option()?; // redeem_script
        self.absent_collection()?; // partial_signatures
        if self.byte()? != SIGHASH_ALL {
            return Err(PqError::Unsupported);
        }
        if self.varint()? != 1 {
            return Err(PqError::KeyOrigin);
        }
        self.bip32_derivation()?;
        self.absent_collection()?; // ripemd160_preimages
        self.absent_collection()?; // sha256_preimages
        self.absent_collection()?; // hash160_preimages
        self.absent_collection()?; // hash256_preimages
        self.absent_collection() // proprietary
    }

    /// Skips a transparent key and its path.
    fn bip32_derivation(&mut self) -> Result<(), PqError> {
        self.take(PUBLIC_KEY_BYTES)?;
        self.take(32)?; // seed_fingerprint
        if self.varint()? != BIP44_PATH_STEPS {
            return Err(PqError::KeyOrigin);
        }
        for _ in 0..BIP44_PATH_STEPS {
            self.varint()?;
        }
        Ok(())
    }

    /// Skips one unsigned post-quantum coin and the origin of its one key.
    fn pq_input(&mut self) -> Result<(), PqError> {
        self.take(32)?; // prevout_txid
        self.varint()?; // prevout_index
        self.final_sequence()?;
        self.absent_option()?; // required_time_lock_time
        self.absent_option()?; // required_height_lock_time
        self.absent_option()?; // input_script
        self.varint()?; // value
        self.take(2)?; // format, scheme
        self.take(32)?; // commitment
        self.required()?; // body
        if self.blob(SINGLE_KEY_BODY_BYTES)? != SINGLE_KEY_BODY_BYTES {
            return Err(PqError::Unsupported);
        }
        self.absent_collection()?; // partial_signatures
        if self.varint()? != 1 {
            return Err(PqError::KeyOrigin);
        }
        self.take(PQ_PUBLIC_KEY_BYTES)?;
        self.key_origin()?;
        self.absent_collection() // proprietary
    }

    /// Reads a bundle that the wallet built and whose dummy spends it signed, which
    /// removes their keys. It has no proof yet.
    fn ironwood(&mut self, member_bytes: usize) -> Result<[SealedNote<'a>; ACTIONS], PqError> {
        if self.varint()? != ACTIONS as u64 {
            return Err(PqError::ResourceLimit);
        }
        // The wallet proves with the originals. Both dummy witnesses may
        // be omitted from the signing copy, but never just one. Reserve
        // the omitted paths and maximum-width u32 positions so the same
        // byte budget still bounds the full coin member.
        let (first, present) = self.ironwood_action(None)?;
        let (second, _) = self.ironwood_action(Some(present))?;
        let omitted = if present {
            0
        } else {
            ACTIONS * (WITNESS_BYTES + 5)
        };
        if member_bytes > vizor_vault_protocol::signing_limits::MAX_PQ_PCZT_BYTES - omitted {
            return Err(PqError::ResourceLimit);
        }
        let notes = [first, second];
        if self.byte()? != IRONWOOD_FLAGS {
            return Err(PqError::Unsupported);
        }
        self.varint()?; // value_sum magnitude
        self.option()?; // value_sum sign
        self.required_array::<32>()?; // anchor
        if self.varint()? != NOTE_VERSION_3 {
            return Err(PqError::Unsupported);
        }
        self.absent_option()?; // zkproof
        self.required_array::<32>()?; // bsk
        Ok(notes)
    }

    fn ironwood_action(
        &mut self,
        expected_witness: Option<bool>,
    ) -> Result<(SealedNote<'a>, bool), PqError> {
        self.array::<32>()?; // cv_net

        // Shielding review verifies the parsed dummy identity and signature.
        let nullifier = self.array()?;
        self.array::<32>()?; // rk
        self.required_array::<64>()?; // spend_auth_sig
        self.required_array::<ORCHARD_ADDRESS_BYTES>()?; // recipient
        self.required()?;
        self.varint()?; // value
        self.required_array::<32>()?; // rho
        self.required_array::<32>()?; // rseed
        self.required_array::<ORCHARD_VIEWING_KEY_BYTES>()?; // fvk
        let present = self.option()?;
        if expected_witness.is_some_and(|expected| expected != present) {
            return Err(PqError::Unsupported);
        }
        if present {
            self.varint()?; // witness position
            self.take(WITNESS_BYTES)?;
        }
        self.required_array::<32>()?; // alpha
        self.absent_option()?; // zip32_derivation
        self.absent_option()?; // dummy_sk, which upstream tells signers to refuse
        self.absent_collection()?; // proprietary

        // Output.
        let cmx = self.array()?;
        let ephemeral_key = self.array()?;
        if self.varint()? != ENC_CIPHERTEXT_SIZE as u64 {
            return Err(PqError::Unsupported);
        }
        let enc_ciphertext = self.array()?;
        if self.varint()? != OUT_CIPHERTEXT_SIZE as u64 {
            return Err(PqError::Unsupported);
        }
        self.take(OUT_CIPHERTEXT_SIZE)?;
        self.required_array::<ORCHARD_ADDRESS_BYTES>()?; // recipient
        self.required()?;
        self.varint()?; // value
        self.required_array::<32>()?; // rseed
        self.absent_option()?; // ock
        self.absent_option()?; // zip32_derivation
        if self.option()? {
            self.blob(crate::MAX_REVIEW_ADDRESS_BYTES)?; // user_address
        }
        self.absent_collection()?; // proprietary

        self.required_array::<32>()?; // rcv
        Ok((
            SealedNote {
                nullifier,
                cmx,
                ephemeral_key,
                enc_ciphertext,
            },
            present,
        ))
    }

    fn optional_array<const N: usize>(&mut self) -> Result<(), PqError> {
        if self.option()? {
            self.array::<N>()?;
        }
        Ok(())
    }

    fn optional_varint(&mut self) -> Result<(), PqError> {
        if self.option()? {
            self.varint()?;
        }
        Ok(())
    }

    /// Skips an optional ZIP 32 derivation: a seed fingerprint and a bounded path.
    fn optional_zip32_derivation(&mut self) -> Result<(), PqError> {
        if self.option()? {
            self.take(32)?; // seed_fingerprint
            for _ in 0..self.count(MAX_KEY_ORIGIN_PATH)? {
                u32::try_from(self.varint()?).map_err(|_| PqError::Malformed)?;
            }
        }
        Ok(())
    }

    /// Skips one Ironwood action of an ordinary payment. Spends may be unsigned
    /// with their disclosed note, or signed padding without it.
    /// Returns the bytes left at an unsigned spend's absent viewing key.
    fn round_action(&mut self) -> Result<Option<usize>, PqError> {
        self.array::<32>()?; // cv_net

        // Spend.
        self.array::<32>()?; // nullifier
        self.array::<32>()?; // rk
        let signed = self.option()?; // spend_auth_sig
        if signed {
            self.array::<64>()?;
        }
        self.optional_array::<ORCHARD_ADDRESS_BYTES>()?; // recipient
        self.optional_varint()?; // value
        self.optional_array::<32>()?; // rho
        self.optional_array::<32>()?; // rseed
        let at_key = self.bytes.len();
        let stated = self.option()?; // fvk
        if stated {
            self.array::<ORCHARD_VIEWING_KEY_BYTES>()?;
        }
        if self.option()? {
            self.varint()?; // witness position
            self.take(WITNESS_BYTES)?;
        }
        self.optional_array::<32>()?; // alpha
        self.optional_zip32_derivation()?;
        self.absent_option()?; // dummy_sk, which upstream tells signers to refuse
        self.absent_collection()?; // proprietary

        // Output.
        self.array::<32>()?; // cmx
        self.array::<32>()?; // ephemeral_key
        if self.varint()? != ENC_CIPHERTEXT_SIZE as u64 {
            return Err(PqError::Unsupported);
        }
        self.take(ENC_CIPHERTEXT_SIZE)?;
        if self.varint()? != OUT_CIPHERTEXT_SIZE as u64 {
            return Err(PqError::Unsupported);
        }
        self.take(OUT_CIPHERTEXT_SIZE)?;
        self.optional_array::<ORCHARD_ADDRESS_BYTES>()?; // recipient
        self.optional_varint()?; // value
        self.optional_array::<32>()?; // rseed
        self.optional_array::<32>()?; // ock
        self.optional_zip32_derivation()?;
        if self.option()? {
            self.blob(crate::MAX_REVIEW_ADDRESS_BYTES)?; // user_address
        }
        self.absent_collection()?; // proprietary

        self.optional_array::<32>()?; // rcv
        Ok((!signed && !stated).then_some(at_key))
    }

    /// Skips a key origin. Whether the account can derive the key is decided later.
    fn key_origin(&mut self) -> Result<(), PqError> {
        self.take(32)?; // seed_fingerprint
        self.varint()?; // zip_number
        for _ in 0..self.count(MAX_KEY_ORIGIN_PATH)? {
            u32::try_from(self.varint()?).map_err(|_| PqError::Malformed)?;
        }
        self.take(2)?; // scheme, mode
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HUGE: [u8; 5] = [0xff, 0xff, 0xff, 0xff, 0x0f];
    const HEADER: &[u8] = b"PCZT\x03\0\0\0";

    fn pczt(bytes: &[u8]) -> Result<Preflight<'_>, PqError> {
        super::pczt(bytes, zcash_protocol::constants::testnet::COIN_TYPE)
    }

    fn bytes_of(fields: &[(&str, Vec<u8>)]) -> Vec<u8> {
        fields.iter().flat_map(|(_, bytes)| bytes.clone()).collect()
    }

    /// Replaces one named field.
    fn with(
        mut fields: Vec<(&'static str, Vec<u8>)>,
        name: &str,
        bytes: &[u8],
    ) -> Vec<(&'static str, Vec<u8>)> {
        let at = fields.iter().position(|(field, _)| *field == name).unwrap();
        fields[at].1 = bytes.to_vec();
        fields
    }

    /// The fields up to one, then a claim in its place and nothing after it.
    fn until(fields: &[(&str, Vec<u8>)], name: &str, claim: &[u8]) -> Vec<u8> {
        let at = fields.iter().position(|(field, _)| *field == name).unwrap();
        [bytes_of(&fields[..at]), claim.to_vec()].concat()
    }

    /// The fields of a Testnet global, in wire order.
    fn global() -> Vec<(&'static str, Vec<u8>)> {
        vec![
            ("version", vec![7]),
            ("version group", vec![1]),
            ("branch", vec![1]),
            ("lock time", vec![0]),
            ("expiry", vec![9]),
            ("fee", vec![2]),
            ("burn", vec![0]),
            ("coin type", vec![1]),
            ("modifiable", vec![0]),
            ("proprietary", vec![0]),
        ]
    }

    /// A Testnet PCZT whose transparent bundle starts with `bundle`.
    fn testnet(bundle: &[u8]) -> Vec<u8> {
        [HEADER, &bytes_of(&global()), &[1], bundle].concat()
    }

    /// No Sapling bundle, no Orchard bundle, and the Ironwood option.
    const NO_OTHER_BUNDLE: [u8; 2] = [0, 0];

    /// A ZIP 374 key origin: seed, ZIP 333, Testnet, account 0, external branch, key 0,
    /// Bonsai, single key.
    fn origin(seed: u8) -> Vec<u8> {
        [&[seed; 32][..], &[0xcd, 0x02, 4, 1, 0, 0, 0, 1, 0]].concat()
    }

    /// The fields of one unsigned post-quantum input, in wire order.
    fn pq_input() -> Vec<(&'static str, Vec<u8>)> {
        let absent = |name| (name, vec![0]);
        vec![
            ("outpoint", [&[7; 32][..], &[1]].concat()),
            absent("sequence"),
            absent("time lock"),
            absent("height lock"),
            absent("input script"),
            ("value", vec![9]),
            ("format and scheme", vec![0, 1]),
            ("commitment", vec![7; 32]),
            ("body", [vec![1, 42], vec![7; 42]].concat()),
            absent("signatures"),
            ("origins", vec![1]),
            ("origin key", vec![7; 40]),
            ("origin", origin(7)),
            absent("proprietary"),
        ]
    }

    /// The fields of one post-quantum output with the origin of its key, in wire order.
    fn pq_output() -> Vec<(&'static str, Vec<u8>)> {
        let absent = |name| (name, vec![0]);
        vec![
            ("value", vec![5]),
            ("format and scheme", vec![0, 1]),
            ("commitment", vec![8; 32]),
            absent("body"),
            ("origins", vec![1]),
            ("origin key", vec![8; 40]),
            ("origin", origin(7)),
            absent("user address"),
            absent("proprietary"),
        ]
    }

    /// No ordinary coin: these post-quantum inputs and outputs, then no other bundle.
    fn payment(input: &[(&str, Vec<u8>)], output: &[(&str, Vec<u8>)]) -> Vec<u8> {
        let bundle = [&[0, 0, 1][..], &bytes_of(input), &[1], &bytes_of(output)].concat();
        testnet(&[&bundle[..], &NO_OTHER_BUNDLE, &[0]].concat())
    }

    fn expiry(bytes: &[u8]) -> Result<u64, PqError> {
        pczt(bytes).map(|preflight| preflight.expiry_height)
    }

    #[test]
    fn the_global_coin_type_is_checked_before_reading_bundles() {
        let main = with(global(), "coin type", &[0x85, 0x01]);
        for (fields, expected, other) in [(main, 133, 1), (global(), 1, 133)] {
            let bytes = [HEADER, &bytes_of(&fields)].concat();
            assert_eq!(super::pczt(&bytes, other), Err(PqError::WrongNetwork));
            assert_eq!(super::pczt(&bytes, expected), Err(PqError::Malformed));
        }
    }

    #[test]
    fn a_version_3_payment_is_read() {
        assert_eq!(expiry(&payment(&pq_input(), &pq_output())), Ok(9));
        // An output may carry its key's body, no origin, or the origins of a few keys.
        let body = [vec![1, 42], vec![8; 42]].concat();
        let none = with(with(pq_output(), "origins", &[0]), "origin key", &[]);
        let others = [vec![9; 40], origin(9)].concat().repeat(3);
        let four = with(pq_output(), "origins", &[4]);
        let four = with(four.clone(), "origin", &[origin(7), others].concat());
        for output in [
            with(pq_output(), "body", &body),
            with(none, "origin", &[]),
            four,
        ] {
            assert_eq!(expiry(&payment(&pq_input(), &output)), Ok(9));
        }
        let longer = [payment(&pq_input(), &pq_output()), vec![0]].concat();
        assert_eq!(pczt(&longer), Err(PqError::Malformed));
    }

    #[test]
    fn path_list_origins_are_bounded_before_reading_the_path() {
        let read = |count: u8, path: &[u8]| {
            let bytes = [&[7; 32][..], &[0xcd, 0x02, count], path, &[1, 0]].concat();
            let mut reader = Reader { bytes: &bytes };
            reader.key_origin().map(|()| reader.bytes.len())
        };
        assert_eq!(read(4, &[1, 0, 0, 0]), Ok(0));
        assert_eq!(read(8, &[0; 8]), Ok(0));
        assert_eq!(read(9, &[]), Err(PqError::ResourceLimit));
    }

    #[test]
    fn version_three_ironwood_uses_fixed_commitments_and_byte_ciphertexts() {
        let mut fields = ironwood_action();
        for name in ["cv_net", "nullifier", "rk", "cmx"] {
            fields = with(fields, name, &[3; 32]);
        }
        fields = with(
            fields,
            "ciphertext",
            &[vec![0xc4, 0x04], vec![5; 580]].concat(),
        );
        let bytes = bytes_of(&fields);
        let mut reader = Reader { bytes: &bytes };
        let (note, present) = reader.ironwood_action(None).unwrap();
        assert!(present);
        assert_eq!(note.nullifier, &[3; 32]);
        assert_eq!(note.cmx, &[3; 32]);
        assert_eq!(note.enc_ciphertext, &[5; 580]);
        assert!(reader.bytes.is_empty());
    }

    #[test]
    fn the_global_admits_no_lock_time_burn_or_modifiable_flag() {
        let read = |name: &str, claim: &[u8]| {
            let bundle = [
                &[0, 0, 1][..],
                &bytes_of(&pq_input()),
                &[1],
                &bytes_of(&pq_output()),
            ]
            .concat();
            let bytes = [
                HEADER,
                &bytes_of(&with(global(), name, claim)),
                &[1],
                &bundle,
                &NO_OTHER_BUNDLE,
                &[0],
            ]
            .concat();
            expiry(&bytes)
        };
        assert_eq!(read("lock time", &[1, 0]), Ok(9));
        for (name, claim, expected) in [
            ("lock time", vec![1, 5], PqError::Unsupported),
            (
                "lock time",
                [vec![1], HUGE.to_vec()].concat(),
                PqError::Unsupported,
            ),
            ("burn", vec![1], PqError::Unsupported),
            ("burn", HUGE.to_vec(), PqError::Unsupported),
            ("modifiable", vec![1], PqError::Unsupported),
            ("modifiable", vec![2], PqError::Unsupported),
            ("modifiable", vec![0x80], PqError::Unsupported),
            ("coin type", vec![0], PqError::WrongNetwork),
            ("coin type", vec![0x85, 0x01], PqError::WrongNetwork),
            ("proprietary", HUGE.to_vec(), PqError::Unsupported),
        ] {
            assert_eq!(read(name, &claim), Err(expected), "{name}");
        }
        // No transparent bundle has no coin to spend.
        let bytes = [HEADER, &bytes_of(&global()), &[0], &NO_OTHER_BUNDLE, &[0]].concat();
        assert_eq!(expiry(&bytes), Err(PqError::InputCount));
    }

    #[test]
    fn sapling_and_orchard_bundles_are_refused() {
        let bundle = [
            &[0, 0, 1][..],
            &bytes_of(&pq_input()),
            &[1],
            &bytes_of(&pq_output()),
        ]
        .concat();
        for others in [vec![1], vec![0, 1]] {
            let bytes = testnet(&[&bundle[..], &others].concat());
            assert_eq!(expiry(&bytes), Err(PqError::Unsupported), "{others:?}");
        }
    }

    #[test]
    fn a_post_quantum_input_is_walked_field_by_field() {
        let read = |name: &str, claim: &[u8]| {
            let bytes = testnet(&[&[0, 0, 1][..], &until(&pq_input(), name, claim)].concat());
            expiry(&bytes)
        };
        let body = |length: u8| [vec![1, length], vec![7; length.into()]].concat();
        let unsupported = PqError::Unsupported;
        for (name, claim, expected) in [
            ("sequence", vec![1, 0], unsupported),
            ("time lock", vec![1], unsupported),
            ("height lock", vec![1], unsupported),
            ("input script", vec![1], unsupported),
            ("body", vec![0], unsupported),
            ("body", body(41), unsupported),
            (
                "body",
                [vec![1], HUGE.to_vec()].concat(),
                PqError::ResourceLimit,
            ),
            ("signatures", vec![1], unsupported),
            ("signatures", HUGE.to_vec(), unsupported),
            ("origins", vec![0], PqError::KeyOrigin),
            ("origins", vec![2], PqError::KeyOrigin),
            ("origins", HUGE.to_vec(), PqError::KeyOrigin),
            ("proprietary", HUGE.to_vec(), unsupported),
        ] {
            assert_eq!(read(name, &claim), Err(expected), "{name}");
        }
    }

    #[test]
    fn a_post_quantum_output_is_walked_field_by_field() {
        let read = |name: &str, claim: &[u8]| {
            let head = [&[0, 0, 1][..], &bytes_of(&pq_input()), &[1]].concat();
            expiry(&testnet(&[head, until(&pq_output(), name, claim)].concat()))
        };
        for (name, claim, expected) in [
            (
                "body",
                [vec![1], HUGE.to_vec()].concat(),
                PqError::ResourceLimit,
            ),
            (
                "body",
                [vec![1, 41], vec![8; 41]].concat(),
                PqError::Unsupported,
            ),
            ("origins", vec![5], PqError::ResourceLimit),
            ("origins", HUGE.to_vec(), PqError::ResourceLimit),
            // Upstream checks a user address only when it signs, which a move-in never does.
            ("user address", vec![1], PqError::Unsupported),
            ("proprietary", HUGE.to_vec(), PqError::Unsupported),
        ] {
            assert_eq!(read(name, &claim), Err(expected), "{name}");
        }
    }

    #[test]
    fn claimed_lengths_are_refused_without_the_claimed_bytes() {
        // No transparent inputs.
        let head = |tail: &[u8]| testnet(&[&[0][..], tail].concat());
        let huge = HUGE;
        // Transparent outputs, then one output's script, then PQ inputs.
        assert_eq!(pczt(&head(&huge)), Err(PqError::ResourceLimit));
        let script = [&[1, 5][..], &huge].concat();
        assert_eq!(pczt(&head(&script)), Err(PqError::ResourceLimit));
        let inputs = [&[0][..], &huge].concat();
        assert_eq!(pczt(&head(&inputs)), Err(PqError::InputCount));
        assert_eq!(pczt(&head(&[17])), Err(PqError::ResourceLimit));
    }

    /// The fields of one ordinary input, in wire order.
    fn transparent_input() -> Vec<(&'static str, Vec<u8>)> {
        let absent = |name| (name, vec![0]);
        vec![
            ("outpoint", [&[7; 32][..], &[1]].concat()),
            absent("sequence"),
            absent("time lock"),
            absent("height lock"),
            absent("script_sig"),
            ("value", vec![9]),
            ("script length", vec![25]),
            ("script", vec![0x76; 25]),
            absent("redeem script"),
            absent("signatures"),
            ("sighash", vec![SIGHASH_ALL]),
            ("derivations", vec![1]),
            ("key and seed", vec![2; 65]),
            ("path length", vec![5]),
            ("path", vec![44, 1, 0, 0, 3]),
            absent("ripemd160"),
            absent("sha256"),
            absent("hash160"),
            absent("hash256"),
            absent("proprietary"),
        ]
    }

    #[test]
    fn ordinary_inputs_are_walked_field_by_field() {
        let one = bytes_of(&transparent_input());
        // No transparent output, no PQ input, one unclaimed PQ output, no other bundle.
        let output = with(
            with(with(pq_output(), "origins", &[0]), "origin key", &[]),
            "origin",
            &[],
        );
        let rest = [&[0, 0, 1][..], &bytes_of(&output), &NO_OTHER_BUNDLE, &[0]].concat();
        let with = |count: usize| {
            let inputs = one.repeat(count);
            let bytes = testnet(&[&[count as u8][..], &inputs, &rest].concat());
            expiry(&bytes)
        };
        for count in [1, 20] {
            assert_eq!(with(count), Ok(9));
        }
        assert_eq!(with(21), Err(PqError::ResourceLimit));
        assert_eq!(with(0), Err(PqError::InputCount));

        // Each field claims a long collection, and none of its bytes follow.
        assert_eq!(pczt(&testnet(&HUGE)), Err(PqError::ResourceLimit));
        let unsupported = PqError::Unsupported;
        for (name, claim, expected) in [
            ("sequence", vec![1, 0], unsupported),
            ("time lock", vec![1], unsupported),
            ("height lock", vec![1], unsupported),
            ("script_sig", vec![1], unsupported),
            ("script length", HUGE.to_vec(), unsupported),
            ("script length", vec![23], unsupported),
            ("redeem script", vec![1], unsupported),
            ("signatures", HUGE.to_vec(), unsupported),
            ("sighash", vec![2], unsupported),
            ("sighash", vec![0x81], unsupported),
            ("derivations", vec![0], PqError::KeyOrigin),
            ("derivations", HUGE.to_vec(), PqError::KeyOrigin),
            ("path length", vec![4], PqError::KeyOrigin),
            ("path length", HUGE.to_vec(), PqError::KeyOrigin),
            ("ripemd160", HUGE.to_vec(), unsupported),
            ("sha256", HUGE.to_vec(), unsupported),
            ("hash160", HUGE.to_vec(), unsupported),
            ("hash256", HUGE.to_vec(), unsupported),
            ("proprietary", HUGE.to_vec(), unsupported),
        ] {
            let bytes = [&[1][..], &until(&transparent_input(), name, &claim)].concat();
            assert_eq!(pczt(&testnet(&bytes)), Err(expected), "{name}");
        }
    }

    #[test]
    fn a_transparent_output_has_at_most_one_path() {
        // No PQ input follows, which is refused only once the output is read.
        let read = |inputs: &[u8], paths: &[u8]| {
            let output = [&[1, 5, 1, 0x51, 0][..], paths, &[0, 0]].concat();
            pczt(&testnet(&[inputs, &output, &[0]].concat())).map(|_| ())
        };
        let path = |steps: u8| [&[1][..], &[2; 65], &[steps], &[0; 5]].concat();
        for paths in [vec![0], path(5)] {
            assert_eq!(read(&[0], &paths), Err(PqError::InputCount));
        }
        for paths in [vec![2], HUGE.to_vec()] {
            assert_eq!(read(&[0], &paths), Err(PqError::Unsupported));
        }
        let long = [&[1][..], &[2; 65], &HUGE].concat();
        for paths in [path(4), path(6), long] {
            assert_eq!(read(&[0], &paths), Err(PqError::KeyOrigin));
        }
        // Not beside ordinary inputs.
        let input = [&[1][..], &bytes_of(&transparent_input())].concat();
        assert_eq!(read(&input, &path(5)), Err(PqError::Unsupported));
    }

    #[test]
    fn one_request_spends_one_kind_of_coin() {
        let one = bytes_of(&transparent_input());
        // An ordinary input, no transparent output, then this many PQ inputs.
        for pq_inputs in [vec![1], vec![2], HUGE.to_vec()] {
            let bytes = [&[1][..], &one, &[0], &pq_inputs].concat();
            assert_eq!(pczt(&testnet(&bytes)), Err(PqError::InputCount));
        }
        // An ordinary input and no PQ output.
        let bytes = [&[1][..], &one, &[0, 0, 0]].concat();
        assert_eq!(pczt(&testnet(&bytes)), Err(PqError::Unsupported));
    }

    /// No transparent part, some post-quantum inputs and no such output.
    fn pq_inputs(count: u8) -> Vec<u8> {
        let one = bytes_of(&pq_input());
        [&[0, 0, count][..], &one.repeat(count.into()), &[0]].concat()
    }

    #[test]
    fn post_quantum_inputs_are_counted() {
        // Inputs alone pay nothing, which is refused only once they are read.
        for count in 1..=16 {
            let bytes = testnet(&[pq_inputs(count), NO_OTHER_BUNDLE.to_vec(), vec![0]].concat());
            assert_eq!(pczt(&bytes), Err(PqError::Amounts), "{count}");
            let short = &bytes[..bytes.len() - 2];
            assert_eq!(pczt(short), Err(PqError::Malformed), "{count}");
        }
        for count in [0, 17] {
            let bytes = testnet(&[pq_inputs(count), NO_OTHER_BUNDLE.to_vec(), vec![0]].concat());
            assert_eq!(pczt(&bytes), Err(PqError::InputCount), "{count}");
        }
    }

    /// The fields of one Ironwood action, in wire order.
    fn ironwood_action() -> Vec<(&'static str, Vec<u8>)> {
        let absent = |name| (name, vec![0]);
        let present = |name, bytes: usize| (name, [vec![1], vec![3; bytes]].concat());
        vec![
            ("cv_net", vec![3; 32]),
            ("nullifier", vec![3; 32]),
            ("rk", vec![3; 32]),
            present("spend signature", 64),
            present("spend recipient", 43),
            ("spend value", vec![1, 0]),
            present("rho", 32),
            present("spend rseed", 32),
            present("viewing key", 96),
            ("witness", [vec![1, 5], vec![3; 32 * 32]].concat()),
            present("alpha", 32),
            absent("spend path"),
            absent("dummy key"),
            absent("spend proprietary"),
            ("cmx", vec![3; 32]),
            ("ephemeral key", vec![4; 32]),
            ("ciphertext", [vec![0xc4, 0x04], vec![5; 580]].concat()),
            ("outgoing ciphertext", [vec![80], vec![3; 80]].concat()),
            present("recipient", 43),
            ("value", vec![1, 9]),
            present("rseed", 32),
            absent("outgoing key"),
            absent("path"),
            absent("user address"),
            absent("proprietary"),
            present("rcv", 32),
        ]
    }

    #[test]
    fn an_ironwood_bundle_is_walked_field_by_field() {
        let first = bytes_of(&ironwood_action());
        let head = [&pq_inputs(1)[..], &NO_OTHER_BUNDLE, &[1, 2], &first].concat();
        let mut fields = ironwood_action();
        fields.extend([
            ("flags", vec![7]),
            ("value sum", vec![9, 1]),
            ("anchor", [vec![1], vec![3; 32]].concat()),
            ("note version", vec![1]),
            ("proof", vec![0]),
            ("binding key", [vec![1], vec![3; 32]].concat()),
        ]);
        // Removing both paths must not expand the budget for other fields.
        let short_first = bytes_of(&with(ironwood_action(), "witness", &[0]));
        let short_second = bytes_of(&with(fields.clone(), "witness", &[0]));
        let compact = [&[2][..], &short_first, &short_second].concat();
        let full = [&[2][..], &first, &bytes_of(&fields)].concat();
        let limit = vizor_vault_protocol::signing_limits::MAX_PQ_PCZT_BYTES;
        for (bytes, limit) in [(&full, limit), (&compact, limit - 2058)] {
            assert!(Reader { bytes }.ironwood(limit).is_ok());
            assert_eq!(
                Reader { bytes }.ironwood(limit + 1),
                Err(PqError::ResourceLimit)
            );
        }
        let mixed = [&[2][..], &short_first, &bytes_of(&fields)].concat();
        assert_eq!(
            Reader { bytes: &mixed }.ironwood(mixed.len()),
            Err(PqError::Unsupported)
        );

        let whole = testnet(&[&head[..], &bytes_of(&fields)].concat());
        for note in pczt(&whole).unwrap().ironwood.unwrap() {
            assert_eq!((note.nullifier, note.cmx), (&[3; 32], &[3; 32]));
            assert_eq!(note.ephemeral_key, &[4; 32]);
            assert_eq!(note.enc_ciphertext, &[5; 580]);
        }
        let longer = [&whole[..], &[0]].concat();
        assert_eq!(pczt(&longer), Err(PqError::Malformed));

        // Any other number of actions, none of which follow.
        for count in [vec![0], vec![1], vec![3], HUGE.to_vec()] {
            let bytes = [&pq_inputs(1)[..], &NO_OTHER_BUNDLE, &[1], &count].concat();
            assert_eq!(pczt(&testnet(&bytes)), Err(PqError::ResourceLimit));
        }
        // Each field up to one that claims something else, and nothing after it.
        let until = |name: &str, claim: &[u8]| {
            let at = fields.iter().position(|(field, _)| *field == name).unwrap();
            let bytes = [&head[..], &bytes_of(&fields[..at]), claim].concat();
            pczt(&testnet(&bytes)).map(|_| ())
        };
        for &(name, ref bytes) in &fields {
            if name == "user address" {
                assert_eq!(until(name, &[1, 0xff, 0x7f]), Err(PqError::ResourceLimit));
                continue;
            }
            // Present where it must be absent, or absent where it must be present.
            let claim = match bytes[0] {
                0 => 1,
                1 => 0,
                _ => continue,
            };
            assert_eq!(until(name, &[claim]), Err(PqError::Unsupported), "{name}");
        }
        for (name, claim) in [
            ("spend proprietary", HUGE.to_vec()),
            ("proprietary", HUGE.to_vec()),
            ("ciphertext", HUGE.to_vec()),
            ("ciphertext", vec![52]),
            ("outgoing ciphertext", HUGE.to_vec()),
            ("outgoing ciphertext", vec![0]),
            ("flags", vec![3]),
            ("flags", vec![6]),
            ("flags", vec![0x87]),
        ] {
            assert_eq!(until(name, &claim), Err(PqError::Unsupported), "{name}");
        }
    }

    #[test]
    fn headers_and_overlong_integers_are_refused() {
        assert_eq!(pczt(b""), Err(PqError::Malformed));
        assert_eq!(pczt(b"PCZX\x03\0\0\0"), Err(PqError::Malformed));
        // Version 4 was the format before ZIP 374.
        for version in [1u8, 2, 4, 5] {
            let bytes = [b"PCZT", &[version, 0, 0, 0][..]].concat();
            assert_eq!(pczt(&bytes), Err(PqError::Unsupported));
        }
        let overlong = [HEADER, &[0xff; 10]].concat();
        assert_eq!(pczt(&overlong), Err(PqError::Malformed));
    }

    #[test]
    fn a_key_origin_is_read_whatever_it_names() {
        // The account decides which origins it can derive from.
        let read = |bytes: &[u8]| {
            let mut reader = Reader { bytes };
            reader.key_origin().map(|()| reader.bytes.len())
        };
        assert_eq!(read(&origin(7)), Ok(0));
        let other = [
            &[7; 32][..],
            &[0xcd, 0x02, 4, 0x85, 0x01, 5, 1, 0x80, 0x01, 2, 1],
        ]
        .concat();
        assert_eq!(read(&other), Ok(0));
        let short = origin(7);
        assert_eq!(read(&short[..short.len() - 1]), Err(PqError::Malformed));
    }
}
