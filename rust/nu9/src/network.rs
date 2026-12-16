//! Only the supervisor can change the topology. All wallet reads and broadcasts
//! go through Ziggura RPC or the three public loopback HTTP APIs.
use crate::host::Endpoint;
use anyhow::{Context, Result, ensure};
use ironwood_regtest::{
    node::{ACTIVATION, Node},
    publisher::anchor,
    transaction::Hash,
};
use serde::Deserialize;
use serde_json::Value;
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
};

#[derive(Deserialize)]
struct Reply {
    primary: Endpoint,
    url: String,
    result: Value,
}

async fn call(action: &str) -> Result<Reply> {
    let path = std::env::var_os("VIZOR_NU9_SOCKET").context("missing supervisor")?;
    let mut socket = UnixStream::connect(path).await?;
    socket.write_all(format!("{action}\n").as_bytes()).await?;
    let mut line = String::new();
    BufReader::new(socket).read_line(&mut line).await?;
    Ok(serde_json::from_str(&line)?)
}

pub struct Network {
    pub node: Node,
    pub url: String,
}

impl Network {
    pub async fn open() -> Result<Self> {
        let reply = call("attach").await?;
        let url = reqwest::Url::parse(&reply.url)?;
        ensure!(
            url.scheme() == "http" && url.host_str() == Some("127.0.0.1") && url.port().is_some()
        );
        Ok(Self {
            node: reply.primary.connect().await?,
            url: reply.url,
        })
    }
    pub async fn control(&mut self, action: &str) -> Result<Value> {
        let response = call(action).await?;
        ensure!(response.url == self.url);
        if matches!(action, "winner" | "rejoin" | "parity") {
            let new = response.primary.connect().await?;
            ensure!(new.genesis == self.node.genesis);
            self.node = new;
        }
        Ok(response.result)
    }
    pub async fn view(&self) -> Result<(u32, Hash)> {
        let tip = self.node.tip().await?;
        Ok((tip, self.node.hash(anchor(tip)?).await?))
    }
    pub async fn publish(&mut self) -> Result<u32> {
        let tip = self.node.tip().await?;
        let goal = ACTIVATION + (tip - ACTIVATION).next_multiple_of(4) + 2;
        self.node.mine(goal - tip).await?;
        self.control("publish").await?;
        Ok(goal)
    }
    pub async fn extend(&mut self, height: u32) -> Result<()> {
        let mut tip = self.node.tip().await?;
        while tip < height {
            tip = self.node.mine((height - tip).min(200)).await?;
        }
        ensure!(tip == height);
        Ok(())
    }
}
