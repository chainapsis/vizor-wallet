//! Test infrastructure. Run in its own process. Wallet material never enters this protocol.
use anyhow::{Context, Result, ensure};
use axum::{
    Router,
    extract::Request,
    middleware::{self, Next},
};
use ironwood_regtest::{
    benefactor::Relay,
    node::{ACTIVATION, Node},
    publisher::Publisher,
    wallet::Purse,
};
use serde::Deserialize;
use serde_json::json;
use std::{
    io::{self, BufRead, Write},
    path::PathBuf,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::{net::TcpListener, sync::watch};
use tower::{ServiceExt, service_fn};

#[derive(Deserialize)]
pub struct Endpoint {
    port: u16,
    cookie: PathBuf,
}

impl Endpoint {
    pub async fn connect(&self) -> Result<Node> {
        Node::connect(self.port, &self.cookie).await?.with_archive(
            self.cookie
                .parent()
                .context("socket directory")?
                .join("blocks"),
        )
    }
}

#[derive(Deserialize)]
struct Operation {
    action: String,
    primary: Endpoint,
    peer: Option<Endpoint>,
}

#[derive(Default)]
struct Traffic {
    registry_http: AtomicU64,
    relay_submissions: AtomicU64,
    registry: AtomicU64,
    discovery: AtomicU64,
    overflow: AtomicU64,
}

async fn serve(router: Router) -> Result<(String, tokio::task::JoinHandle<()>)> {
    let listener = TcpListener::bind("127.0.0.1:0").await?;
    let url = format!("http://{}", listener.local_addr()?);
    Ok((
        url,
        tokio::spawn(async move {
            axum::serve(listener, router)
                .await
                .expect("loopback server");
        }),
    ))
}

async fn parity(publisher: &Publisher, url: &str, peer: &Node) -> Result<()> {
    let mut independent = Publisher::new(peer.genesis)?;
    independent.sync(peer).await?;
    publisher.compare(&independent)?;
    let (other, handle) = serve(independent.router()).await?;
    for route in ["registry", "discovery"] {
        let map = |base: &str| format!("{base}/{route}/v1/map");
        let left = reqwest::get(map(url))
            .await?
            .error_for_status()?
            .bytes()
            .await?;
        let right = reqwest::get(map(&other))
            .await?
            .error_for_status()?
            .bytes()
            .await?;
        ensure!(left == right, "{route} maps disagree");
    }
    handle.abort();
    Ok(())
}

pub async fn run() -> Result<()> {
    let mut input = io::stdin().lock().lines();
    let start: Operation =
        serde_json::from_str(&input.next().context("missing host configuration")??)?;
    let node = start.primary.connect().await?;
    ensure!(start.action == "start" && node.tip().await? == ACTIVATION - 1);
    let funds = Purse::shield(&node, 1).await?;
    ensure!(node.tip().await? == ACTIVATION);
    let mut relay = Relay::new(&node, funds)?;
    let mut publisher = Publisher::new(node.genesis)?;
    let traffic = Arc::new(Traffic::default());
    let stats = traffic.clone();
    // Rejoining the fork restarts one daemon with a new RPC port. Keep the
    // HTTP listener, application queue, quotas and sponsor's purse intact.
    let (intake, route) = watch::channel(relay.router(node.clone()));
    let router = publisher
        .router()
        .fallback_service(service_fn(move |request: Request| {
            route.borrow().clone().oneshot(request)
        }))
        .layer(middleware::from_fn(move |request: Request, next: Next| {
            let stats = stats.clone();
            async move {
                let path = request.uri().path();
                if path.starts_with("/registry/v1/") {
                    stats.registry_http.fetch_add(1, Ordering::Relaxed);
                }
                let counter = match path {
                    "/relay/v1/submit" => Some(&stats.relay_submissions),
                    "/registry/v1/query" => Some(&stats.registry),
                    p if p.starts_with("/discovery/v1/query/") => Some(&stats.discovery),
                    p if p.starts_with("/discovery/v1/overflow/") => Some(&stats.overflow),
                    _ => None,
                };
                let response = next.run(request).await;
                if response.status().is_success()
                    && let Some(n) = counter
                {
                    n.fetch_add(1, Ordering::Relaxed);
                }
                response
            }
        }));
    let (url, _server) = serve(router).await?;
    node.mine(2).await?;
    publisher.sync(&node).await?;
    println!("{}", json!({"url":url,"activation":ACTIVATION}));
    io::stdout().flush()?;
    for line in input {
        let op: Operation = serde_json::from_str(&line?)?;
        let current = op.primary.connect().await?;
        ensure!(current.genesis == node.genesis);
        let mut result = json!({});
        match op.action.as_str() {
            "publish" => publisher.sync(&current).await?,
            "batch" => {
                tokio::time::sleep(Duration::from_millis(1100)).await;
                let mined = relay
                    .flush(&current)
                    .await?
                    .context("no applications queued")?;
                result["height"] = json!(mined);
            }
            "rewind" => {
                let height = publisher
                    .rewind(&current)
                    .await?
                    .context("expected competing chain")?;
                ensure!(
                    publisher.registry.is_catching_up() && publisher.discovery.is_catching_up()
                );
                result["fork"] = json!(height);
            }
            "parity" => {
                let peer = op.peer.context("missing peer")?.connect().await?;
                publisher.sync(&current).await?;
                parity(&publisher, &url, &peer).await?;
                let _ = intake.send_replace(relay.router(peer));
                result["parity"] = json!(true);
            }
            "stats" => (),
            _ => anyhow::bail!("unknown host operation"),
        }
        result["traffic"] = json!({
            "registryHttp":traffic.registry_http.load(Ordering::Relaxed),
            "relaySubmissions":traffic.relay_submissions.load(Ordering::Relaxed),
            "registry":traffic.registry.load(Ordering::Relaxed),
            "discovery":traffic.discovery.load(Ordering::Relaxed),
            "overflow":traffic.overflow.load(Ordering::Relaxed),
        });
        println!("{result}");
        io::stdout().flush()?;
    }
    Ok(())
}
