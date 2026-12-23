//! Experimental software wallet for a disposable NU9 chain. No public endpoints.
use http_body_util::{BodyExt, Full, Limited};
use hybrid_primitives::block::Block;
use hybrid_protocol::{consensus::BranchId, local_consensus::LocalNetwork};
use hybrid_wallet::regtest_hybrid::{Account, History};
use hyper_util::{
    client::legacy::{connect::HttpConnector, Client},
    rt::TokioExecutor,
};
use serde_json::{json, Value};
use std::time::Duration;

type Rpc = Client<HttpConnector, Full<bytes::Bytes>>;

async fn call(client: &Rpc, method: &str, params: Value) -> Result<Value, String> {
    let body = json!({"jsonrpc":"2.0","id":1,"method":method,"params":params}).to_string();
    let request = http::Request::post("http://127.0.0.1:48239/")
        .header("Content-Type", "application/json")
        .body(Full::from(body))
        .map_err(|_| "Invalid node request")?;
    tokio::time::timeout(Duration::from_secs(30), async {
        let response = client
            .request(request)
            .await
            .map_err(|_| "Local node unavailable")?;
        if !response.status().is_success() {
            return Err("Local RPC request failed".to_string());
        }
        let bytes = Limited::new(response.into_body(), 16 * 1024 * 1024)
            .collect()
            .await
            .map_err(|_| "Incomplete RPC response")?
            .to_bytes();
        let reply: Value = serde_json::from_slice(&bytes).map_err(|_| "Invalid node response")?;
        if !reply["error"].is_null() || reply["result"].is_null() {
            return Err(format!("Regtest rejected {method}"));
        }
        Ok(reply["result"].clone())
    })
    .await
    .map_err(|_| "Regtest timed out")?
}

fn network() -> LocalNetwork {
    let at = Some(1u32.into());
    LocalNetwork {
        overwinter: at,
        sapling: at,
        blossom: at,
        heartwood: at,
        canopy: at,
        nu5: at,
        nu6: at,
        nu6_1: at,
        nu6_2: at,
        nu6_3: at,
        nu7: at,
        nu8: at,
        nu9: Some(2u32.into()),
    }
}

async fn tip(client: &Rpc) -> Result<(u32, String), String> {
    let info = call(client, "getblockchaininfo", json!([])).await?;
    let height = info["blocks"]
        .as_u64()
        .and_then(|v| u32::try_from(v).ok())
        .ok_or("Missing chain height")?;
    let branch = format!("{:08x}", u32::from(BranchId::Nu9));
    if !matches!(info["chain"].as_str(), Some("test" | "regtest"))
        || height < 2
        || info["consensus"]["nextblock"] != branch
        || info["consensus"]["chaintip"] != branch
    {
        return Err("Expected the NU9 Regtest chain".into());
    }
    Ok((
        height,
        info["bestblockhash"]
            .as_str()
            .ok_or("Missing chain tip")?
            .to_owned(),
    ))
}

/// Fetch every block, independent of matches, and refuse to mix chain tips.
pub(crate) async fn refresh(
    account: &Account,
    payment: Option<(&str, u64, &str)>,
) -> Result<(u64, Vec<String>, Option<String>), String> {
    let rpc = Client::builder(TokioExecutor::new()).build_http();
    let start = tip(&rpc).await?;
    let mut history = History::default();
    let mut parent = call(&rpc, "getblockhash", json!([0]))
        .await?
        .as_str()
        .ok_or("Missing genesis")?
        .to_owned();
    // Zakura also reports "test" on a private chain. Pin the Regtest genesis.
    if parent != "029f11d80ef9765602235e1bc9727e3eb6ba20839319f761fee920d63401e327" {
        return Err("Expected Regtest genesis".into());
    }
    for height in 1..=start.0 {
        let value = call(&rpc, "getblock", json!([height.to_string(), 0])).await?;
        let bytes =
            hex::decode(value.as_str().ok_or("Missing block")?).map_err(|_| "Malformed block")?;
        let mut raw = &bytes[..];
        let block = Block::read(&mut raw, &network())
            .map_err(|_| format!("Could not decode Regtest block {height}"))?;
        if !raw.is_empty()
            || u32::from(block.claimed_height()) != height
            || block.header().prev_block.to_string() != parent
        {
            return Err("Discontinuous Regtest history".into());
        }
        parent = block.header().hash().to_string();
        for tx in block.vtx().iter() {
            history.append(account, tx)?;
        }
    }
    if parent != start.1 || tip(&rpc).await? != start {
        return Err("Chain tip changed. Refresh again.".into());
    }
    let memos = history
        .memos()
        .filter_map(|m| std::str::from_utf8(m.as_slice()).ok().map(str::to_owned))
        .collect();
    let txid = if let Some((address, value, memo)) = payment {
        let next = start.0.checked_add(1).ok_or("Invalid chain height")?;
        let tx = history.pay(
            account,
            network(),
            next.into(),
            address,
            value,
            memo.as_bytes(),
        )?;
        let mut bytes = Vec::new();
        tx.write(&mut bytes)
            .map_err(|_| "Failed to encode payment")?;
        if tip(&rpc).await? != start {
            return Err("Chain tip changed before submission".into());
        }
        let id = call(&rpc, "sendrawtransaction", json!([hex::encode(bytes)])).await?;
        if id != tx.txid().to_string() {
            return Err("Unexpected submission response. Refresh before retrying.".into());
        }
        Some(tx.txid().to_string())
    } else {
        None
    };
    Ok((history.balance(), memos, txid))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    #[ignore = "requires the disposable Zakura desktop chain"]
    async fn live_hybrid_return() {
        let load = |n| {
            Account::restore(
                hybrid_protocol::consensus::NetworkType::Regtest,
                &[n; 32],
                0,
            )
            .unwrap()
        };
        let alice = load(11);
        let bob = load(22);
        let receive = |a: &Account| a.receiver(hybrid_orchard::keys::Scope::External, 0);
        let (_, _, id) = refresh(&alice, Some((&receive(&bob), 100_000_000, "hello bob")))
            .await
            .unwrap();
        assert!(id.is_some());
        drop(bob);
        let restored = load(22);
        for _ in 0..30 {
            let (balance, memos, _) = refresh(&restored, None).await.unwrap();
            if balance == 100_000_000 {
                assert_eq!(memos, ["hello bob"]);
                let (_, _, id) = refresh(&restored, Some((&receive(&alice), 50_000_000, "return")))
                    .await
                    .unwrap();
                assert!(id.is_some());
                for _ in 0..30 {
                    tokio::time::sleep(Duration::from_secs(1)).await;
                    let (balance, memos, _) = refresh(&alice, None).await.unwrap();
                    if balance == 149_950_000 {
                        assert!(memos.iter().any(|memo| memo == "return"));
                        assert_eq!(refresh(&restored, None).await.unwrap().0, 49_950_000);
                        return;
                    }
                }
                panic!("return was not mined");
            }
            tokio::time::sleep(Duration::from_secs(1)).await;
        }
        panic!("recipient never saw the mined payment");
    }
}
