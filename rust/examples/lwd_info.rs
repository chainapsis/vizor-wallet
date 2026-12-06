//! Disposable probe: prints the lightwalletd fields Bonsai discovery checks.
use zcash_client_backend::proto::service::{compact_tx_streamer_client::CompactTxStreamerClient, Empty};

#[tokio::main]
async fn main() {
    let url = std::env::args().nth(1).unwrap_or("http://127.0.0.1:9067".into());
    let mut client = CompactTxStreamerClient::connect(url).await.expect("connect");
    let i = client.get_lightd_info(Empty {}).await.expect("GetLightdInfo").into_inner();
    println!("chain_name={:?} pq_transparent_support={} vendor={:?} version={:?} height={} branch={}",
        i.chain_name, i.pq_transparent_support, i.vendor, i.version, i.block_height, i.consensus_branch_id);
}
