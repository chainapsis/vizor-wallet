//! Wallet-side PIR and relay operations. Neither publisher state nor relay
//! receipts are trusted for assigning a rank, an amount or a confirmation.
use crate::{network::Network, payment::Chain};
use anyhow::{Context, Result, ensure};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use chacha20poly1305::{
    ChaCha20Poly1305, KeyInit,
    aead::{Aead, Payload},
};
use ironwood_pki_discovery::{
    DiscoveryError, DiscoveryPirClient, DiscoveryPirEngine, DiscoveryQueryHeader,
    chain::rpc_delivery, encode_query_frame, parse_reply_frame,
};
use ironwood_pki_pir::{HttpTransport, NativeP8Backend, PirError, PkiPirClient};
use ironwood_pki_protocol::{
    CONFIRMATION_DEPTH_BLOCKS, DiscoveryEntry, DiscoveryTag, KeyDigest, ProtocolError,
    REGISTRATION_ACTION_BYTES, ROW_BYTES, RegistrationActionOutcome, ShortReceiver,
    decode_discovery_row, discovery_row_index, parse_registration_action,
};
use ironwood_pki_relay::{
    HttpSubmitRequest, HttpSubmitResponse, PowChallenge, SHORT_ADDRESS_CONFIRMATIONS_MIN,
    encode_ek_base64url, solve_pow_challenge,
};
use ironwood_regtest::{
    hybrid::{Recipient, Wallet},
    node::{Node, bytes},
    transaction::Hash,
};
use orchard::{Note, keys::SpendingKey};
use reqwest::StatusCode;
use serde::Serialize;
use serde_json::{Value, json};
use std::collections::BTreeSet;

pub type Registry = PkiPirClient<NativeP8Backend, HttpTransport>;
pub fn registry(net: &Network) -> Result<Registry> {
    let genesis = net.node.genesis;
    Ok(PkiPirClient::new(
        genesis,
        NativeP8Backend::new(genesis),
        HttpTransport::new(&net.url)?,
    ))
}

fn discovery(net: &Network) -> Result<DiscoveryPirClient> {
    Ok(DiscoveryPirClient::new_http(
        &net.url,
        DiscoveryPirEngine::native_p8(net.node.genesis),
    )?)
}

pub fn decode_short(encoded: &str) -> Result<ShortReceiver> {
    let raw = URL_SAFE_NO_PAD.decode(encoded)?;
    Ok(ShortReceiver::from_slice(&raw)?)
}

pub fn full_request(genesis: &Hash, uri: &str, expected: KeyDigest) -> Result<Recipient> {
    let to = Recipient::from_uri(uri)?;
    ensure!(
        to.ek.digest(genesis) == expected,
        "request KeyDigest mismatch"
    );
    Ok(to)
}

pub async fn resolve(
    net: &Network,
    client: &mut Registry,
    short: &ShortReceiver,
) -> Result<(Recipient, u64)> {
    let (tip, hash) = net.view().await?;
    let previous = client.stats();
    let ek = client.lookup_short_receiver(short, tip, &hash).await?;
    let queries = client.stats().pir_queries_count - previous.pir_queries_count;
    if queries == 0 {
        ensure!(client.stats().key_cache_hits_count == previous.key_cache_hits_count + 1);
        ensure!(client.stats().map_fetches_count == previous.map_fetches_count);
    }
    Ok((
        Recipient::from_short(&net.node.genesis, short, ek)?,
        queries,
    ))
}

async fn application(
    net: &Network,
    wallet: &Wallet,
    client_id: &str,
) -> Result<(reqwest::Response, KeyDigest, u32)> {
    let client = reqwest::Client::new();
    let digest = wallet.identity.ek_digest(&net.node.genesis);
    let challenge: PowChallenge = client
        .get(format!(
            "{}/relay/v1/challenge?digest={}",
            net.url,
            digest.to_hex()
        ))
        .send()
        .await?
        .error_for_status()?
        .json()
        .await?;
    let bits = challenge.difficulty_bits;
    ensure!(challenge.digest == digest && bits == 20);
    let (challenge, nonce) = tokio::task::spawn_blocking(move || {
        let nonce = solve_pow_challenge(&challenge, 40_000_000);
        (challenge, nonce)
    })
    .await?;
    let request = HttpSubmitRequest {
        ek: encode_ek_base64url(wallet.identity.ek()),
        challenge,
        nonce: nonce.context("PoW budget")?,
    };
    let response = client
        .post(format!("{}/relay/v1/submit", net.url))
        .header(ironwood_pki_relay::CLIENT_ID_HEADER_NAME, client_id)
        .json(&request)
        .send()
        .await?;
    Ok((response, digest, bits))
}

pub async fn submit(net: &Network, wallet: &Wallet, client_id: &str) -> Result<u32> {
    let (response, digest, bits) = application(net, wallet, client_id).await?;
    ensure!(
        response.status() == StatusCode::ACCEPTED,
        "relay status {}",
        response.status()
    );
    let receipt: HttpSubmitResponse = response.json().await?;
    ensure!(receipt.status == "queued" && receipt.digest == digest);
    Ok(bits)
}

/// A valid application for a key mined only on the winning branch must hit
/// the relay's duplicate check. A disconnected relay instead returns 503.
pub async fn check_rejoined_relay(net: &Network, winner: &Wallet) -> Result<()> {
    let (response, _, _) = application(net, winner, "vizor").await?;
    ensure!(
        response.status() == StatusCode::CONFLICT,
        "expected the relay to recognize the winning registration, got {}",
        response.status()
    );
    Ok(())
}

#[derive(Serialize, Clone)]
pub struct Registration {
    pub height: u32,
    pub variant: u64,
    #[serde(rename = "keyActionBytes")]
    pub key_action_bytes: usize,
    pub txid: String,
    pub digest: KeyDigest,
    pub rank: u32,
    pub keys: usize,
    pub padding: usize,
    pub fee: u64,
}

impl Registration {
    pub async fn read(
        node: &Node,
        height: u32,
        previous_keys: u32,
        owner: &Wallet,
    ) -> Result<Self> {
        let block = node.block(height).await?;
        let tx = &block["tx"][1];
        let entries = rpc_delivery(&tx["ironwood"])?;
        ensure!(
            entries.len() == 2
                && entries
                    .iter()
                    .all(|e| e.len() == REGISTRATION_ACTION_BYTES as usize)
        );
        let price = crate::payment::Fee::quote(2, REGISTRATION_ACTION_BYTES);
        ensure!(tx["vin"] == json!([]) && tx["ironwood"]["valueBalanceZat"] == price.fee);
        let mut keys = BTreeSet::new();
        for entry in &entries {
            match parse_registration_action(entry) {
                RegistrationActionOutcome::Valid(key) => {
                    ensure!(keys.insert(key.digest(&node.genesis)));
                }
                RegistrationActionOutcome::Ignored => (),
                _ => anyhow::bail!("malformed registration"),
            }
        }
        let digest = owner.identity.ek_digest(&node.genesis);
        let position = keys
            .iter()
            .position(|k| *k == digest)
            .context("missing key")?;
        Ok(Self {
            height,
            variant: tx["ironwood"]["bundleVariant"]
                .as_u64()
                .context("bundle variant")?,
            key_action_bytes: entries[0].len(),
            txid: tx["txid"].as_str().context("missing id")?.to_owned(),
            digest,
            rank: previous_keys + u32::try_from(position)?,
            keys: keys.len(),
            padding: entries.len() - keys.len(),
            fee: tx["ironwood"]["valueBalanceZat"].as_u64().context("fee")?,
        })
    }

    pub async fn verify(&self, net: &Network, owner: &Wallet, unlock: bool) -> Result<Value> {
        let tx = net
            .node
            .call("getrawtransaction", json!([self.txid, 1]))
            .await?;
        let confirmations = net.node.tip().await? - self.height + 1;
        ensure!(
            tx["confirmations"] == confirmations
                && confirmations
                    >= if unlock {
                        SHORT_ADDRESS_CONFIRMATIONS_MIN
                    } else {
                        2
                    }
        );
        let mut status = json!(self);
        status["confirmations"] = json!(confirmations);
        status["depth"] = json!(confirmations - 1);
        if confirmations > CONFIRMATION_DEPTH_BLOCKS {
            let short = owner.identity.short_receiver(&net.node.genesis, self.rank);
            let (resolved, queries) = resolve(net, &mut registry(net)?, &short).await?;
            ensure!(
                queries == 1 && resolved.ek == *owner.identity.ek() && short.digest == self.digest
            );
            status["selfCheck"] = json!(queries);
            if unlock {
                status["short"] = json!(URL_SAFE_NO_PAD.encode(short.to_bytes()));
                status["bytes"] = json!(short.to_bytes().len());
            }
        } else {
            // Inclusive transaction confirmations are one more than depth.
            let (tip, anchor) = net.view().await?;
            let map = registry(net)?.fetch_verified_map(tip, &anchor).await?;
            ensure!(map.anchor_height < self.height && map.total_entries_count <= self.rank);
        }
        Ok(status)
    }
}

#[derive(Serialize)]
pub struct Credit {
    pub height: u32,
    pub txid: String,
    pub action: u32,
    pub value: u64,
    pub span: u32,
    #[serde(skip)]
    pub note: Note,
    #[serde(skip)]
    pub kem: Hash,
    #[serde(skip)]
    pub entry: DiscoveryEntry,
}

pub async fn scan(
    net: &Network,
    chain: &mut Chain,
    sk: &SpendingKey,
    wallet: &Wallet,
    tags: &[DiscoveryTag],
) -> Result<Vec<Credit>> {
    let (tip, hash) = net.view().await?;
    let mut client = discovery(net)?;
    let map = client.fetch_verified_map(tip, &hash).await?;
    let mut credits = Vec::new();
    let mut seen = BTreeSet::new();
    ensure!(tip == chain.update(&net.node).await?);
    for epoch in &map.epochs {
        for tag in tags {
            let entries = client
                .query_verified_tag(epoch.epoch_id, *tag, tip, &hash)
                .await?;
            for entry in entries {
                ensure!(
                    (epoch.start_height..=epoch.end_height).contains(&entry.height)
                        && entry.tag == *tag
                );
                ensure!(
                    seen.insert((entry.height, entry.tx_index, entry.action_index)),
                    "duplicate payment"
                );
                let (note, secret) = wallet.receive_note(&net.node, &entry).await?;
                chain.witness(sk, &note)?;
                let block = net.node.block(entry.height).await?;
                let txid = block["tx"][entry.tx_index as usize]["txid"]
                    .as_str()
                    .context("payment id")?
                    .to_owned();
                credits.push(Credit {
                    height: entry.height,
                    action: entry.action_index,
                    txid,
                    value: note.value().inner(),
                    span: epoch.epoch_id,
                    note,
                    kem: secret.kem,
                    entry,
                });
            }
        }
    }
    ensure!(net.view().await? == (tip, hash), "changed anchor");
    credits.sort_by_key(|c| (c.height, c.entry.tx_index, c.action));
    Ok(credits)
}

pub fn balance(credits: &[Credit]) -> u64 {
    credits.iter().map(|c| c.value).sum()
}

/// Count real same-tag overflow before restoring. The cold wallet uses its own
/// client, setup and overflow cache, independent of this sender-side check.
pub async fn overflow_count(net: &Network, tag: DiscoveryTag, height: u32) -> Result<usize> {
    let (tip, hash) = net.view().await?;
    let mut client = discovery(net)?;
    let map = client.fetch_verified_map(tip, &hash).await?;
    let epoch = map.epoch(1).context("missing second span")?;
    ensure!(epoch.start_height == height);
    let entries = client.fetch_overflow(epoch).await?;
    Ok(entries
        .iter()
        .filter(|e| e.tag == tag && e.height == height)
        .count())
}

pub async fn reject_stale(net: &mut Network) -> Result<u32> {
    let (_, hash) = net.view().await?;
    let tip = net.node.mine(8).await?;
    ensure!(matches!(registry(net)?.fetch_verified_map(tip,&hash).await,
        Err(PirError::Protocol(ProtocolError::MapFreshnessError{reason})) if reason.contains("stale")));
    ensure!(matches!(
        discovery(net)?.fetch_verified_map(tip, &hash).await,
        Err(DiscoveryError::IntegrityMismatch {
            context: "discovery map anchor_height outside freshness window"
        })
    ));
    net.control("publish").await?;
    Ok(tip)
}

pub async fn reject_key(net: &Network, mut short: ShortReceiver) -> Result<u32> {
    // Keep the intended recipient's digest. Select the other member of the
    // two-key first batch, so P8 returns an authentic, different ML-KEM key.
    ensure!(short.rank_index < 2);
    short.rank_index ^= 1;
    let mut client = registry(net)?;
    let (tip, hash) = net.view().await?;
    ensure!(matches!(
        client.lookup_short_receiver(&short, tip, &hash).await,
        Err(PirError::Protocol(ProtocolError::DigestMismatch { .. }))
    ));
    ensure!(client.stats().pir_queries_count == 1 && client.cached_keys_count() == 0);
    Ok(short.rank_index)
}

pub async fn reject_hint(net: &Network, owner: &Wallet, credit: &Credit) -> Result<()> {
    // Retain the actual plaintext row at the P8 decode boundary to exercise
    // strict padding and hint checks independently, before accepting a credit.
    let mut bad = credit.entry.clone();
    let mut client = discovery(net)?;
    let (tip, hash) = net.view().await?;
    let map = client.fetch_verified_map(tip, &hash).await?;
    let epoch = map.epoch(credit.span).context("missing span")?;
    let setup = client
        .fetch_setup(epoch.session_id, epoch.public_sha256)
        .await?;
    let engine = DiscoveryPirEngine::native_p8(net.node.genesis);
    let index = discovery_row_index(&net.node.genesis, credit.span, bad.tag);
    let (secret, payload) = engine.prepare_client_query(index)?;
    let header = DiscoveryQueryHeader::new(epoch.session_id, rand::random());
    let reply = reqwest::Client::new()
        .post(format!(
            "{}/discovery/v1/query/{}",
            net.url, epoch.session_id
        ))
        .body(encode_query_frame(&header, &payload))
        .send()
        .await?
        .error_for_status()?
        .bytes()
        .await?;
    let mut row =
        engine.decode_client_reply(&secret, &setup, parse_reply_frame(&reply, &header)?)?;
    ensure!(
        decode_discovery_row(&row)?
            .matching_entries(bad.tag)
            .any(|e| e == &bad)
    );
    row[ROW_BYTES as usize - 1] = 1;
    ensure!(matches!(
        decode_discovery_row(&row),
        Err(ProtocolError::NonZeroPadding { .. })
    ));
    let block = net.node.block(bad.height).await?;
    let a = &block["tx"][bad.tx_index as usize]["ironwood"]["actions"][bad.action_index as usize];
    let aad = [bytes::<32>(&a["cmx"])?, bytes::<32>(&a["ephemeralKey"])?].concat();
    let key = owner.identity.decapsulate(&bad.kem_ciphertext)?;
    let verify = |tag: &[u8]| {
        ChaCha20Poly1305::new((&key).into()).decrypt(
            &[0; 12].into(),
            Payload {
                msg: tag,
                aad: &aad,
            },
        )
    };
    ensure!(verify(&bad.hint).is_ok());
    bad.hint[0] ^= 1;
    ensure!(verify(&bad.hint).is_err());
    ensure!(owner.receive_note(&net.node, &bad).await.is_err());
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use ironwood_pki_protocol::KemDerivationScope;

    #[test]
    fn full_request_requires_the_expected_network_and_key() -> Result<()> {
        let network = [1; 32];
        let wallet = Wallet::restore([11; 32], &network, KemDerivationScope::External, 0)?;
        let other = Wallet::restore([11; 32], &network, KemDerivationScope::External, 1)?;
        let digest = wallet.identity.ek_digest(&network);
        let uri = wallet.request()?;
        let (bare, _) = uri.split_once("?req-pqek=").context("missing key")?;
        let to = full_request(&network, &uri, digest)?;
        assert_eq!(&to.ek, wallet.identity.ek());
        assert!(full_request(&network, bare, digest).is_err());
        assert!(full_request(&[2; 32], &uri, digest).is_err());
        assert!(full_request(&network, &other.request()?, digest).is_err());
        let short = wallet.identity.short_receiver(&network, 42);
        let decoded = decode_short(&URL_SAFE_NO_PAD.encode(short.to_bytes()))?;
        assert_eq!(decoded.to_bytes(), short.to_bytes());
        assert!(Recipient::from_short(&network, &decoded, other.identity.ek().clone()).is_err());
        Ok(())
    }

    #[test]
    fn short_encoding_requires_exact_length() {
        for n in [0, 43, 78, 79, 80, 1184] {
            let bytes = vec![42; n];
            assert_eq!(
                decode_short(&URL_SAFE_NO_PAD.encode(&bytes)).is_ok(),
                n == 79
            );
        }
    }
}
