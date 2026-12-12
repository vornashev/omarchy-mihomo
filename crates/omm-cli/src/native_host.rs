//! Native Messaging bridge between Chromium/Firefox extensions and `omarchy-mihomod`.
//!
//! Browsers speak 4-byte little-endian length-prefixed UTF-8 JSON on stdio;
//! `omarchy-mihomod` speaks newline-delimited JSON on a local Unix socket.

use std::fs;
use std::io::{self, Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use anyhow::{Context, Result, bail};
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::UnixStream;
use tokio::sync::mpsc;

pub const HOST_NAME: &str = "io.github.vornashev.omarchy_mihomo";
pub const FIREFOX_EXTENSION_ID: &str = "omarchy-mihomo@vornashev.github.io";

/// Chrome caps native-host -> browser messages at 1 MiB.
const MAX_NATIVE_OUT_BYTES: usize = 1024 * 1024 - 4;
const MAX_NATIVE_IN_BYTES: usize = 4 * 1024 * 1024;

/// Run the stdio <-> Unix-socket bridge until the browser closes stdin.
pub fn run(socket: &Path) -> Result<()> {
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .context("building tokio runtime")?;
    rt.block_on(serve(socket))
}

fn read_frame<R: Read>(reader: &mut R) -> io::Result<Option<Vec<u8>>> {
    let mut len_buf = [0u8; 4];
    match reader.read_exact(&mut len_buf) {
        Ok(_) => {}
        Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => return Ok(None),
        Err(e) => return Err(e),
    }
    let len = u32::from_le_bytes(len_buf) as usize;
    if len == 0 {
        return Ok(Some(Vec::new()));
    }
    if len > MAX_NATIVE_IN_BYTES {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            format!("native message too large: {len} bytes"),
        ));
    }
    let mut buf = vec![0u8; len];
    reader.read_exact(&mut buf)?;
    Ok(Some(buf))
}

fn write_frame<W: Write>(writer: &mut W, payload: &[u8]) -> io::Result<()> {
    if payload.len() > MAX_NATIVE_OUT_BYTES {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            format!("outgoing native message exceeds 1 MiB limit ({} bytes)", payload.len()),
        ));
    }
    let len = (payload.len() as u32).to_le_bytes();
    writer.write_all(&len)?;
    writer.write_all(payload)?;
    writer.flush()
}

fn daemon_event(connected: bool, error: Option<&str>) -> Vec<u8> {
    let data = match error {
        Some(err) => json!({ "connected": connected, "error": err }),
        None => json!({ "connected": connected }),
    };
    serde_json::to_vec(&json!({ "event": "host.daemon", "data": data })).unwrap_or_default()
}

fn unavailable_reply(raw_request: &str, reason: &str) -> Option<Vec<u8>> {
    let req: Value = serde_json::from_str(raw_request).ok()?;
    let id = req.get("id")?.as_u64()?;
    let resp = json!({
        "id": id,
        "error": {
            "code": "core_unavailable",
            "message": format!("omarchy-mihomod is not reachable: {reason}")
        }
    });
    serde_json::to_vec(&resp).ok()
}

async fn serve(socket: &Path) -> Result<()> {
    let (in_tx, mut in_rx) = mpsc::channel::<String>(64);
    let (out_tx, mut out_rx) = mpsc::channel::<Vec<u8>>(128);

    // Read length-prefixed JSON frames from browser stdin on a dedicated blocking thread.
    std::thread::spawn(move || {
        let stdin = io::stdin();
        let mut lock = stdin.lock();
        while let Ok(Some(bytes)) = read_frame(&mut lock) {
            if bytes.is_empty() {
                continue;
            }
            if let Ok(text) = String::from_utf8(bytes)
                && in_tx.blocking_send(text).is_err()
            {
                break;
            }
        }
    });

    // Write length-prefixed JSON frames to browser stdout on a dedicated blocking thread.
    let writer_handle = std::thread::spawn(move || {
        let stdout = io::stdout();
        let mut lock = stdout.lock();
        while let Some(payload) = out_rx.blocking_recv() {
            if write_frame(&mut lock, &payload).is_err() {
                break;
            }
        }
    });

    let mut backoff_ms: u64 = 1000;
    let mut last_error = String::new();

    'outer: loop {
        match UnixStream::connect(socket).await {
            Ok(stream) => {
                backoff_ms = 1000;
                last_error.clear();
                if out_tx.send(daemon_event(true, None)).await.is_err() {
                    break 'outer;
                }
                let (read_half, mut write_half) = stream.into_split();
                let mut reader = BufReader::new(read_half);
                let mut line = String::new();

                loop {
                    line.clear();
                    tokio::select! {
                        biased;
                        msg = in_rx.recv() => {
                            let Some(raw) = msg else {
                                break 'outer;
                            };
                            let mut frame = raw.trim().to_owned();
                            if frame.is_empty() {
                                continue;
                            }
                            frame.push('\n');
                            if let Err(e) = write_half.write_all(frame.as_bytes()).await {
                                last_error = e.to_string();
                                let _ = out_tx.send(daemon_event(false, Some(&last_error))).await;
                                break;
                            }
                        }
                        res = reader.read_line(&mut line) => {
                            match res {
                                Ok(0) => {
                                    last_error = "daemon closed connection".into();
                                    let _ = out_tx.send(daemon_event(false, Some(&last_error))).await;
                                    break;
                                }
                                Ok(_) => {
                                    let trimmed = line.trim();
                                    if trimmed.is_empty() {
                                        continue;
                                    }
                                    let bytes = trimmed.as_bytes();
                                    if bytes.len() > MAX_NATIVE_OUT_BYTES {
                                        // If a response exceeds Chrome's 1 MiB native messaging cap,
                                        // send a structured error for its request id instead of crashing the port.
                                        if let Ok(v) = serde_json::from_str::<Value>(trimmed)
                                            && let Some(id) = v.get("id").and_then(Value::as_u64)
                                        {
                                            let err_frame = serde_json::to_vec(&json!({
                                                "id": id,
                                                "error": {
                                                    "code": "internal",
                                                    "message": "response exceeded browser 1 MiB native messaging limit"
                                                }
                                            })).unwrap_or_default();
                                            let _ = out_tx.send(err_frame).await;
                                        }
                                        continue;
                                    }
                                    if out_tx.send(bytes.to_vec()).await.is_err() {
                                        break 'outer;
                                    }
                                }
                                Err(e) => {
                                    last_error = e.to_string();
                                    let _ = out_tx.send(daemon_event(false, Some(&last_error))).await;
                                    break;
                                }
                            }
                        }
                    }
                }
            }
            Err(e) => {
                let err_str = e.to_string();
                if err_str != last_error {
                    last_error = err_str;
                    if out_tx.send(daemon_event(false, Some(&last_error))).await.is_err() {
                        break 'outer;
                    }
                }
            }
        }

        // Wait before reconnecting, while still answering incoming browser requests with an error
        // and exiting promptly if the browser closes the port.
        let sleep = tokio::time::sleep(Duration::from_millis(backoff_ms));
        tokio::pin!(sleep);
        loop {
            tokio::select! {
                biased;
                msg = in_rx.recv() => {
                    let Some(raw) = msg else {
                        break 'outer;
                    };
                    if let Some(reply) = unavailable_reply(&raw, &last_error)
                        && out_tx.send(reply).await.is_err()
                    {
                        break 'outer;
                    }
                }
                () = &mut sleep => {
                    backoff_ms = (backoff_ms + 1000).min(5000);
                    break;
                }
            }
        }
    }

    drop(out_tx);
    let _ = writer_handle.join();
    Ok(())
}

// ---------------------------------------------------------------- installer

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BrowserKind {
    Chromium,
    Firefox,
}

#[derive(Debug, Clone)]
pub struct BrowserTarget {
    pub label: &'static str,
    pub kind: BrowserKind,
    pub host_dir: PathBuf,
}

fn home_dir() -> Result<PathBuf> {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .filter(|p| !p.as_os_str().is_empty())
        .ok_or_else(|| anyhow::anyhow!("HOME is not set"))
}

pub fn wrapper_path() -> Result<PathBuf> {
    Ok(home_dir()?.join(".local/lib/omarchy-mihomo/omm-native-host"))
}

pub fn browser_targets() -> Result<Vec<BrowserTarget>> {
    let home = home_dir()?;
    #[cfg(target_os = "macos")]
    let targets = {
        let app_support = home.join("Library/Application Support");
        vec![
            BrowserTarget { label: "Google Chrome", kind: BrowserKind::Chromium, host_dir: app_support.join("Google/Chrome/NativeMessagingHosts") },
            BrowserTarget { label: "Chromium", kind: BrowserKind::Chromium, host_dir: app_support.join("Chromium/NativeMessagingHosts") },
            BrowserTarget { label: "Brave", kind: BrowserKind::Chromium, host_dir: app_support.join("BraveSoftware/Brave-Browser/NativeMessagingHosts") },
            BrowserTarget { label: "Vivaldi", kind: BrowserKind::Chromium, host_dir: app_support.join("Vivaldi/NativeMessagingHosts") },
            BrowserTarget { label: "Microsoft Edge", kind: BrowserKind::Chromium, host_dir: app_support.join("Microsoft Edge/NativeMessagingHosts") },
            BrowserTarget { label: "Firefox", kind: BrowserKind::Firefox, host_dir: app_support.join("Mozilla/NativeMessagingHosts") },
        ]
    };
    #[cfg(not(target_os = "macos"))]
    let targets = {
        let cfg = std::env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or_else(|| home.join(".config"));
        vec![
            BrowserTarget { label: "Google Chrome", kind: BrowserKind::Chromium, host_dir: cfg.join("google-chrome/NativeMessagingHosts") },
            BrowserTarget { label: "Chromium", kind: BrowserKind::Chromium, host_dir: cfg.join("chromium/NativeMessagingHosts") },
            BrowserTarget { label: "Brave", kind: BrowserKind::Chromium, host_dir: cfg.join("BraveSoftware/Brave-Browser/NativeMessagingHosts") },
            BrowserTarget { label: "Vivaldi", kind: BrowserKind::Chromium, host_dir: cfg.join("vivaldi/NativeMessagingHosts") },
            BrowserTarget { label: "Microsoft Edge", kind: BrowserKind::Chromium, host_dir: cfg.join("microsoft-edge/NativeMessagingHosts") },
            BrowserTarget { label: "Firefox", kind: BrowserKind::Firefox, host_dir: home.join(".mozilla/native-messaging-hosts") },
        ]
    };
    Ok(targets)
}

fn shell_quote(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('\'');
    for ch in s.chars() {
        if ch == '\'' {
            out.push_str("'\\''");
        } else {
            out.push(ch);
        }
    }
    out.push('\'');
    out
}

pub fn build_manifest(kind: BrowserKind, wrapper: &Path, chrome_ids: &[String]) -> Value {
    let base_desc = "Omarchy Mihomo native messaging bridge";
    match kind {
        BrowserKind::Chromium => {
            let origins: Vec<String> = chrome_ids
                .iter()
                .map(|id| {
                    let clean = id
                        .trim()
                        .trim_start_matches("chrome-extension://")
                        .trim_end_matches('/');
                    format!("chrome-extension://{clean}/")
                })
                .collect();
            json!({
                "name": HOST_NAME,
                "description": base_desc,
                "path": wrapper.to_string_lossy(),
                "type": "stdio",
                "allowed_origins": origins,
            })
        }
        BrowserKind::Firefox => {
            json!({
                "name": HOST_NAME,
                "description": base_desc,
                "path": wrapper.to_string_lossy(),
                "type": "stdio",
                "allowed_extensions": [FIREFOX_EXTENSION_ID],
            })
        }
    }
}

pub fn install(chrome_ids: &[String], all: bool) -> Result<()> {
    let exe = std::env::current_exe().context("locating omm binary")?;
    let exe = fs::canonicalize(&exe).unwrap_or(exe);
    let wrapper = wrapper_path()?;
    if let Some(parent) = wrapper.parent() {
        fs::create_dir_all(parent).with_context(|| format!("creating {}", parent.display()))?;
    }
    let script = format!("#!/bin/sh\nexec {} native-host\n", shell_quote(&exe.to_string_lossy()));
    fs::write(&wrapper, script).with_context(|| format!("writing {}", wrapper.display()))?;
    fs::set_permissions(&wrapper, fs::Permissions::from_mode(0o755))
        .with_context(|| format!("chmod {}", wrapper.display()))?;

    let targets = browser_targets()?;
    let mut installed = Vec::new();
    let mut skipped_chromium = false;

    for t in &targets {
        let parent_exists = t.host_dir.parent().is_some_and(Path::exists);
        if !all && !parent_exists {
            continue;
        }
        if t.kind == BrowserKind::Chromium && chrome_ids.is_empty() {
            skipped_chromium = true;
            continue;
        }
        fs::create_dir_all(&t.host_dir)
            .with_context(|| format!("creating {}", t.host_dir.display()))?;
        let manifest_path = t.host_dir.join(format!("{HOST_NAME}.json"));
        let manifest = build_manifest(t.kind, &wrapper, chrome_ids);
        let text = serde_json::to_string_pretty(&manifest)? + "\n";
        fs::write(&manifest_path, text)
            .with_context(|| format!("writing {}", manifest_path.display()))?;
        installed.push((t.label, manifest_path));
    }

    if installed.is_empty() {
        if skipped_chromium {
            bail!(
                "pass --chrome-id <EXTENSION_ID> for Chromium browsers (copy the ID from chrome://extensions), or use --all for Firefox"
            );
        }
        bail!("no supported browser profile directories found; pass --all to create them");
    }

    println!("wrapper  {}", wrapper.display());
    for (label, path) in installed {
        println!("{label:<14} {}", path.display());
    }
    if skipped_chromium {
        println!("\nnote: Chromium browsers skipped because no --chrome-id was provided.");
        println!("      Re-run with: omm browser install --chrome-id <ID>");
    }
    Ok(())
}

pub fn uninstall() -> Result<()> {
    let mut removed = 0usize;
    for t in browser_targets()? {
        let path = t.host_dir.join(format!("{HOST_NAME}.json"));
        if path.exists() {
            fs::remove_file(&path).with_context(|| format!("removing {}", path.display()))?;
            println!("removed  {} ({})", path.display(), t.label);
            removed += 1;
        }
    }
    let wrapper = wrapper_path()?;
    if wrapper.exists() {
        fs::remove_file(&wrapper).with_context(|| format!("removing {}", wrapper.display()))?;
        println!("removed  {}", wrapper.display());
        removed += 1;
    }
    if removed == 0 {
        println!("nothing to remove");
    }
    Ok(())
}

pub fn status() -> Result<()> {
    let wrapper = wrapper_path()?;
    println!(
        "wrapper        {} ({})",
        wrapper.display(),
        if wrapper.exists() { "present" } else { "missing" }
    );
    for t in browser_targets()? {
        let path = t.host_dir.join(format!("{HOST_NAME}.json"));
        let state = if path.exists() {
            "installed"
        } else if t.host_dir.parent().is_some_and(Path::exists) {
            "not installed"
        } else {
            "browser not detected"
        };
        println!("{:<14} {}", t.label, state);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn framing_roundtrip() {
        let mut buf = Vec::new();
        let payload = br#"{"id":1,"method":"ping"}"#;
        write_frame(&mut buf, payload).unwrap();
        assert_eq!(&buf[..4], &(payload.len() as u32).to_le_bytes());

        let mut cursor = std::io::Cursor::new(buf);
        let decoded = read_frame(&mut cursor).unwrap().unwrap();
        assert_eq!(decoded, payload);
        assert!(read_frame(&mut cursor).unwrap().is_none());
    }

    #[test]
    fn framing_rejects_oversized() {
        let mut buf = Vec::new();
        let big = (MAX_NATIVE_IN_BYTES as u32 + 1).to_le_bytes();
        buf.extend_from_slice(&big);
        let mut cursor = std::io::Cursor::new(buf);
        assert!(read_frame(&mut cursor).is_err());
    }

    #[test]
    fn manifests_match_browser_specs() {
        let wrapper = Path::new("/home/test/.local/lib/omarchy-mihomo/omm-native-host");
        let chrome = build_manifest(
            BrowserKind::Chromium,
            wrapper,
            &["abcdefghijklmnopabcdefghijklmnop".into()],
        );
        assert_eq!(chrome["name"], HOST_NAME);
        assert_eq!(chrome["type"], "stdio");
        assert_eq!(
            chrome["allowed_origins"][0],
            "chrome-extension://abcdefghijklmnopabcdefghijklmnop/"
        );

        let ff = build_manifest(BrowserKind::Firefox, wrapper, &[]);
        assert_eq!(ff["allowed_extensions"][0], FIREFOX_EXTENSION_ID);
    }

    #[test]
    fn shell_quote_escapes_single_quotes() {
        assert_eq!(shell_quote("/a/b c/omm"), "'/a/b c/omm'");
        assert_eq!(shell_quote("/a/b'c/omm"), "'/a/b'\\''c/omm'");
    }
}
