//! Unix-socket server speaking the newline-delimited JSON protocol.

use std::fs;
use std::os::unix::fs::{DirBuilderExt, MetadataExt, PermissionsExt};
use std::path::Path;
use std::sync::Arc;

use anyhow::{Context, Result, bail};
use omm_proto::{ErrorCode, Request, Response, RpcError, topic};
use serde_json::Value;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::{UnixListener, UnixStream};
use tokio::sync::{Semaphore, broadcast, mpsc};

use crate::methods;
use crate::state::{State, Subscription};

const MAX_CLIENTS: usize = 64;
const MAX_INFLIGHT: usize = 32;
const MAX_LINE_BYTES: usize = 8 * 1024 * 1024;

/// Bind the socket in a private directory, refusing to steal it from a live
/// daemon but cleaning up after a dead one.
pub fn bind(path: &Path) -> Result<UnixListener> {
    omm_platform::validate_socket(path)?;
    if let Some(dir) = path.parent() {
        fs::DirBuilder::new().recursive(true).mode(0o700).create(dir).with_context(|| format!("create {}", dir.display()))?;
        let metadata = fs::symlink_metadata(dir)?;
        if metadata.file_type().is_symlink() || metadata.uid() != omm_platform::uid() {
            bail!("socket directory must belong to the current user and must not be a symlink");
        }
        fs::set_permissions(dir, fs::Permissions::from_mode(0o700))?;
    }
    if path.exists() {
        if std::os::unix::net::UnixStream::connect(path).is_ok() {
            bail!("another omarchy-mihomod is already listening on {}", path.display());
        }
        fs::remove_file(path).with_context(|| format!("remove stale {}", path.display()))?;
    }
    let listener = UnixListener::bind(path).with_context(|| format!("bind {}", path.display()))?;
    fs::set_permissions(path, fs::Permissions::from_mode(0o600))?;
    tracing::info!(socket = %path.display(), "listening");
    Ok(listener)
}

pub async fn serve(listener: UnixListener, state: Arc<State>) {
    let clients = Arc::new(Semaphore::new(MAX_CLIENTS));
    loop {
        match listener.accept().await {
            Ok((stream, _)) => {
                let Ok(permit) = Arc::clone(&clients).try_acquire_owned() else {
                    tracing::warn!("rejecting IPC client: too many concurrent connections");
                    continue;
                };
                let state = state.clone();
                tokio::spawn(async move {
                    let _permit = permit;
                    client(stream, state).await;
                });
            }
            Err(e) => tracing::warn!("accept: {e}"),
        }
    }
}

/// Read one newline-delimited frame without exceeding `MAX_LINE_BYTES`.
async fn read_line_bounded(reader: &mut BufReader<tokio::net::unix::OwnedReadHalf>, buf: &mut Vec<u8>) -> std::io::Result<Option<bool>> {
    buf.clear();
    let mut limited = reader.take((MAX_LINE_BYTES + 1) as u64);
    let n = limited.read_until(b'\n', buf).await?;
    if n == 0 {
        return Ok(None);
    }
    if buf.len() > MAX_LINE_BYTES && !buf.ends_with(b"\n") {
        // Drain until newline or EOF so the connection can respond cleanly.
        let mut discard = Vec::new();
        loop {
            discard.clear();
            let got = reader.read_until(b'\n', &mut discard).await?;
            if got == 0 || discard.ends_with(b"\n") {
                break;
            }
        }
        return Ok(Some(true));
    }
    Ok(Some(false))
}

async fn client(stream: UnixStream, state: Arc<State>) {
    let (read, mut write) = stream.into_split();
    let (tx, mut rx) = mpsc::channel::<String>(64);

    let writer = tokio::spawn(async move {
        while let Some(mut line) = rx.recv().await {
            line.push('\n');
            if write.write_all(line.as_bytes()).await.is_err() {
                break;
            }
        }
    });

    let mut attached = false;
    let mut requests = tokio::task::JoinSet::new();
    let mut reader = BufReader::new(read);
    let mut buf = Vec::new();
    let mut events: Option<tokio::task::JoinHandle<()>> = None;
    while let Ok(Some(too_large)) = read_line_bounded(&mut reader, &mut buf).await {
        while requests.try_join_next().is_some() {}
        if too_large {
            let resp = Response::err(0, RpcError::new(ErrorCode::BadRequest, "request exceeds maximum frame size"));
            let _ = tx.send(encode(&resp)).await;
            continue;
        }
        let line = match std::str::from_utf8(&buf) {
            Ok(s) => s.trim(),
            Err(e) => {
                let resp = Response::err(0, RpcError::new(ErrorCode::BadRequest, format!("invalid UTF-8: {e}")));
                let _ = tx.send(encode(&resp)).await;
                continue;
            }
        };
        if line.is_empty() {
            continue;
        }
        let req: Request = match serde_json::from_str(line) {
            Ok(r) => r,
            Err(e) => {
                let resp = Response::err(0, RpcError::new(ErrorCode::BadRequest, e.to_string()));
                let _ = tx.send(encode(&resp)).await;
                continue;
            }
        };

        if req.method == "session.open" {
            let result = if attached { Ok(serde_json::json!({"ok": true})) }
            else if state.session.ui_attached.compare_exchange(false, true, std::sync::atomic::Ordering::AcqRel, std::sync::atomic::Ordering::Acquire).is_err() {
                Err(RpcError::new(ErrorCode::Conflict, "another application owns the session"))
            } else {
                // Attach even if the helper is missing: the UI can display installation instructions.
                attached = true;
                Ok(serde_json::json!({"ok":true}))
            };
            let response = match result { Ok(v) => Response::ok(req.id, v), Err(e) => Response::err(req.id, e) };
            let _ = tx.send(encode(&response)).await;
            continue;
        }

        // Subscriptions are per-connection state, so they are handled here.
        if req.method == "events.subscribe" {
            let resp = match parse_topics(&req.params) {
                Ok(topics) => {
                    if let Some(old) = events.take() {
                        old.abort();
                    }
                    let sub = state.subscribe(topics.clone());
                    // Capture all initial snapshots before spawning the live
                    // forwarder so live events cannot overtake initial state.
                    let mut initial = Vec::new();
                    if topics.contains(&topic::LOGS) {
                        initial.push(encode(&serde_json::json!({
                            "event": topic::LOGS,
                            "data": { "lines": state.logs.lock().unwrap().snapshot() }
                        })));
                    }
                    if topics.contains(&topic::STATUS) {
                        let status = omm_proto::Event { event: topic::STATUS.into(), data: serde_json::to_value(state.status()).unwrap_or_default() };
                        initial.push(encode(&status));
                    }
                    if topics.contains(&topic::PROBLEMS) {
                        let counts = state.problems.lock().unwrap().counts();
                        let update = crate::problems::Update { counts, recorded: 0 };
                        let ev = omm_proto::Event { event: topic::PROBLEMS.into(), data: serde_json::to_value(update).unwrap_or_default() };
                        initial.push(encode(&ev));
                    }
                    for frame in initial {
                        let _ = tx.send(frame).await;
                    }
                    events = Some(tokio::spawn(forward(sub, tx.clone())));
                    Response::ok(req.id, serde_json::json!({ "topics": topics }))
                }
                Err(e) => Response::err(req.id, e),
            };
            let _ = tx.send(encode(&resp)).await;
            continue;
        }

        if requests.len() >= MAX_INFLIGHT {
            let resp = Response::err(req.id, RpcError::new(ErrorCode::Conflict, "too many concurrent requests"));
            let _ = tx.send(encode(&resp)).await;
            continue;
        }
        // Requests run concurrently: a 5 s delay test must not block the UI.
        let (state, tx) = (state.clone(), tx.clone());
        requests.spawn(async move {
            let resp = match methods::dispatch(&state, &req.method, req.params).await {
                Ok(v) => Response::ok(req.id, v),
                Err(e) => Response::err(req.id, e),
            };
            let _ = tx.send(encode(&resp)).await;
        });
    }

    if attached {
        requests.abort_all();
        while requests.join_next().await.is_some() {}
        crate::session::detached(&state).await;
    } else {
        // Existing CLI requests may finish after their client disconnects.
        requests.detach_all();
    }
    if let Some(h) = events {
        h.abort();
    }
    drop(tx);
    let _ = writer.await;
}

async fn forward(mut sub: Subscription, tx: mpsc::Sender<String>) {
    loop {
        match sub.rx.recv().await {
            Ok(ev) if sub.wants(ev.topic) => {
                if tx.send(ev.line.clone()).await.is_err() {
                    return;
                }
            }
            Ok(_) => {}
            Err(broadcast::error::RecvError::Lagged(n)) => tracing::debug!("client lagged, dropped {n} events"),
            Err(broadcast::error::RecvError::Closed) => return,
        }
    }
}

fn parse_topics(params: &Value) -> Result<Vec<&'static str>, RpcError> {
    let names = match params.get("topics") {
        None | Some(Value::Null) => return Ok(topic::ALL.to_vec()),
        Some(Value::Array(a)) => a,
        Some(_) => return Err(RpcError::new(ErrorCode::BadRequest, "topics must be an array")),
    };
    names
        .iter()
        .map(|v| {
            v.as_str()
                .and_then(topic::resolve)
                .ok_or_else(|| RpcError::new(ErrorCode::BadRequest, format!("unknown topic {v}")))
        })
        .collect()
}

fn encode(v: &impl serde::Serialize) -> String {
    serde_json::to_string(v).expect("frame serializes")
}

#[cfg(test)]
mod tests {
    use super::*;
    use mihomo_api::model::LogLine;

    #[tokio::test]
    async fn logs_subscription_delivers_history_then_live_and_reopens_without_duplicates() {
        let dir = tempfile::tempdir().unwrap();
        let paths = omm_config::paths::Paths::new(dir.path());
        paths.ensure().unwrap();
        let state = Arc::new(State::new(
            mihomo_api::Client::new(dir.path().join("core.sock")),
            crate::config::Manager::open(paths, None).unwrap(),
            omm_problems::Collector::open(&dir.path().join("state.db")).unwrap(),
            crate::system_proxy::Manager::open(dir.path().join("proxy.json")).unwrap(),
        ));
        state.logs.lock().unwrap().push(LogLine { level: "info".into(), payload: "before opening".into() }, 1);
        let (peer, server) = UnixStream::pair().unwrap();
        let task = tokio::spawn(client(server, state.clone()));
        let (read, mut write) = peer.into_split();
        let mut frames = BufReader::new(read).lines();
        write.write_all(b"{\"id\":1,\"method\":\"events.subscribe\",\"params\":{\"topics\":[\"logs\"]}}\n").await.unwrap();
        let first = next(&mut frames).await;
        assert_eq!(first["data"]["lines"][0]["payload"], "before opening");
        assert_eq!(next(&mut frames).await["id"], 1);

        let entry = state.logs.lock().unwrap().push(LogLine { level: "warning".into(), payload: "live".into() }, 2);
        state.publish(topic::LOGS, &entry);
        let live = next(&mut frames).await;
        assert_eq!(live["data"]["payload"], "live");
        assert_eq!(live["data"]["timestamp"], 2);

        write.write_all(b"{\"id\":2,\"method\":\"events.subscribe\",\"params\":{\"topics\":[]}}\n").await.unwrap();
        assert_eq!(next(&mut frames).await["id"], 2);
        write.write_all(b"{\"id\":3,\"method\":\"events.subscribe\",\"params\":{\"topics\":[\"logs\"]}}\n").await.unwrap();
        let reopened = next(&mut frames).await;
        assert_eq!(reopened["data"]["lines"].as_array().unwrap().len(), 2);
        assert_eq!(next(&mut frames).await["id"], 3);
        task.abort();
    }

    #[tokio::test]
    async fn ui_ownership_is_exclusive_and_released_on_disconnect() {
        let dir = tempfile::tempdir().unwrap();
        let paths = omm_config::paths::Paths::new(dir.path());
        let state = Arc::new(State::new(
            mihomo_api::Client::new(dir.path().join("core.sock")),
            crate::config::Manager::open(paths, None).unwrap(),
            omm_problems::Collector::open(&dir.path().join("state.db")).unwrap(),
            crate::system_proxy::Manager::open(dir.path().join("proxy.json")).unwrap(),
        ));
        let (one, server) = UnixStream::pair().unwrap();
        let task = tokio::spawn(client(server, state.clone()));
        let (read, mut write) = one.into_split();
        let mut frames = BufReader::new(read).lines();
        write.write_all(b"{\"id\":1,\"method\":\"session.open\"}\n").await.unwrap();
        assert_eq!(next(&mut frames).await["result"]["ok"], true);
        let (two, server) = UnixStream::pair().unwrap();
        let task2 = tokio::spawn(client(server, state.clone()));
        let (read2, mut write2) = two.into_split();
        let mut frames2 = BufReader::new(read2).lines();
        write2.write_all(b"{\"id\":2,\"method\":\"session.open\"}\n").await.unwrap();
        assert_eq!(next(&mut frames2).await["error"]["code"], "conflict");
        drop(write); drop(frames);
        tokio::time::timeout(std::time::Duration::from_secs(3), task).await.unwrap().unwrap();
        write2.write_all(b"{\"id\":3,\"method\":\"session.open\"}\n").await.unwrap();
        assert_eq!(next(&mut frames2).await["result"]["ok"], true);
        task2.abort();
    }

    #[tokio::test]
    async fn oversized_frame_returns_bad_request_without_closing() {
        let dir = tempfile::tempdir().unwrap();
        let paths = omm_config::paths::Paths::new(dir.path());
        let state = Arc::new(State::new(
            mihomo_api::Client::new(dir.path().join("core.sock")),
            crate::config::Manager::open(paths, None).unwrap(),
            omm_problems::Collector::open(&dir.path().join("state.db")).unwrap(),
            crate::system_proxy::Manager::open(dir.path().join("proxy.json")).unwrap(),
        ));
        let (peer, server) = UnixStream::pair().unwrap();
        let task = tokio::spawn(client(server, state));
        let (read, mut write) = peer.into_split();
        let mut frames = BufReader::new(read).lines();
        let mut huge = vec![b'x'; MAX_LINE_BYTES + 128];
        huge.push(b'\n');
        write.write_all(&huge).await.unwrap();
        assert_eq!(next(&mut frames).await["error"]["code"], "bad_request");
        write.write_all(b"{\"id\":7,\"method\":\"ping\"}\n").await.unwrap();
        assert_eq!(next(&mut frames).await["result"]["pong"], true);
        task.abort();
    }

    async fn next(frames: &mut tokio::io::Lines<BufReader<tokio::net::unix::OwnedReadHalf>>) -> Value {
        let line = tokio::time::timeout(std::time::Duration::from_secs(2), frames.next_line()).await.unwrap().unwrap().unwrap();
        serde_json::from_str(&line).unwrap()
    }
}
