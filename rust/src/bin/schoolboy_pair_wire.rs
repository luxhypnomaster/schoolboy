use std::io::{BufRead, Write};
use std::time::Duration;

use anyhow::{bail, Context, Result};
use iroh::endpoint::{presets, Connection};
use iroh::Endpoint;
use subtle::ConstantTimeEq;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, BufReader};
use tokio::time::{timeout, timeout_at, Instant};

const LIFETIME: Duration = Duration::from_secs(300);
const STUDENT_LIFETIME: Duration = Duration::from_secs(900);
const ATTEMPT_TIME: Duration = Duration::from_secs(8);
const ATTEMPTS: usize = 5;

fn token_shape(token: &[u8]) -> bool {
    token.len() == 43
        && token.iter().all(|c| c.is_ascii_alphanumeric() || matches!(*c, b'_' | b'-'))
}

fn validate_request<'a>(token: &[u8], request: &'a [u8]) -> Option<&'a str> {
    let (secret, tail) = request.split_at_checked(44)?;
    let secret = secret.strip_suffix(b"\n")?;
    if !token_shape(secret) || !bool::from(token.ct_eq(secret)) {
        return None;
    }
    let key = std::str::from_utf8(tail.strip_suffix(b"\n")?).ok()?;
    let encoded = key.strip_prefix("ssh-ed25519 ")?;
    if encoded.len() != 68 || !encoded.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'+' || c == b'/') {
        return None;
    }
    Some(key)
}

async fn attempt(
    connection: Connection,
    token: &[u8],
    input: &mut impl BufRead,
    attempt_time: Duration,
    ack_time: Duration,
) -> Result<bool> {
    let (mut send, recv) = timeout(attempt_time, connection.accept_bi()).await.context("waiting for bidirectional stream")??;
    let mut reader = BufReader::new(recv.take(256));
    let mut request = Vec::new();
    let received = timeout(attempt_time, async {
        reader.read_until(b'\n', &mut request).await?;
        reader.read_until(b'\n', &mut request).await
    }).await;
    let accepted = if received.is_ok_and(|read| matches!(read, Ok(n) if n > 0)) {
        if let Some(key) = validate_request(token, &request) {
            // The parent receives the public key only. It validates the binary
            // key and commits authorized_keys before replying on this pipe.
            println!("KEY {key}");
            std::io::stdout().flush()?;
            let mut result = String::new();
            input.read_line(&mut result)?;
            result == "OK\n"
        } else {
            false
        }
    } else {
        false
    };
    if accepted {
        // Registration is committed even if the acknowledgement is lost.
        send.write_all(b"OK\n").await?;
        send.finish()?;
        let _ = timeout(ack_time, send.stopped()).await;
    } else {
        let _ = send.write_all(b"NO\n").await;
        let _ = send.finish();
        let _ = timeout(Duration::from_secs(1), send.stopped()).await;
    }
    Ok(accepted)
}

async fn run() -> Result<()> {
    let lifetime = match std::env::args().skip(1).collect::<Vec<_>>().as_slice() {
        [] => LIFETIME,
        [mode] if mode == "--student" => STUDENT_LIFETIME,
        _ => bail!("invalid pairing mode"),
    };
    let mut input = std::io::stdin().lock();
    let mut secret = String::new();
    input.read_line(&mut secret)?;
    let token = secret.strip_suffix('\n').context("missing secret")?.as_bytes();
    if !token_shape(token) {
        bail!("invalid local pairing secret");
    }

    // Only the stream transport is reused here. This temporary endpoint has
    // its own identity and never forwards to the regular SSH daemon.
    let student = lifetime == STUDENT_LIFETIME;
    let attempt_time = if student { STUDENT_LIFETIME } else { ATTEMPT_TIME };
    let ack_time = Duration::from_secs(if student { 60 } else { 2 });
    let endpoint = Endpoint::builder(presets::N0)
        .alpns(vec![iroh_ssh::IrohSsh::ALPN()])
        .bind()
        .await?;
    timeout(Duration::from_secs(if student { 120 } else { 25 }), endpoint.online())
        .await
        .context("Iroh relay did not become ready")?;
    let deadline = Instant::now() + lifetime;
    println!("ENDPOINT {}", endpoint.id());
    std::io::stdout().flush()?;

    let mut attempts = 0;
    while Instant::now() < deadline && (student || attempts < ATTEMPTS) {
        attempts += 1;
        let incoming = match timeout_at(deadline, endpoint.accept()).await {
            Ok(Some(incoming)) => incoming,
            _ => break,
        };
        let Ok(Ok(connection)) =
            timeout_at(deadline.min(Instant::now() + attempt_time), incoming).await
        else {
            continue;
        };
        match timeout_at(deadline, attempt(connection, token, &mut input, attempt_time, ack_time)).await {
            Ok(Ok(true)) => { endpoint.close().await; return Ok(()); }
            Ok(Ok(false)) | Err(_) => {},
            Ok(Err(error)) => { eprintln!("Pair attempt failed: {error}"); }
        }
    }
    endpoint.close().await;
    bail!("registration expired or attempts exhausted")
}

#[tokio::main(flavor = "current_thread")]
async fn main() {
    if let Err(error) = run().await {
        eprintln!("Schoolboy pairing: {error}");
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_other_secrets_and_extra_lines() {
        let token = b"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
        let key = format!("ssh-ed25519 {}", "A".repeat(68));
        let request = format!("{}\n{key}\n", std::str::from_utf8(token).unwrap());
        assert_eq!(validate_request(token, request.as_bytes()), Some(key.as_str()));
        assert!(validate_request(&[b'B'; 43], request.as_bytes()).is_none());
        assert!(validate_request(token, format!("{request}extra\n").as_bytes()).is_none());
        assert!(validate_request(token, b"short\n").is_none());
    }
}
