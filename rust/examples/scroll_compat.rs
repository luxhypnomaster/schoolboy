use std::io::Write;
use std::time::Duration;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let endpoint = std::env::args()
        .nth(1)
        .ok_or_else(|| anyhow::anyhow!("expected the test server's Endpoint ID"))?;
    let port = iroh_ssh::bridge::connect(endpoint, Default::default()).await?;
    println!("{port}");
    std::io::stdout().flush()?;
    tokio::time::sleep(Duration::from_secs(90)).await;
    iroh_ssh::bridge::disconnect(port).await
}
