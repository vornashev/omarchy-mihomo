//! `omm`: thin client for `omarchy-mihomod`.

#[cfg_attr(target_os = "macos", path = "fix_macos.rs")]
mod fix;
mod native_host;
#[cfg_attr(target_os = "macos", path = "system_macos.rs")]
mod system;

use std::collections::VecDeque;
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;

use anyhow::{Context, Result, bail};
use clap::{Parser, Subcommand, ValueEnum};
use omm_proto::{ProxyGroup, Request, ServerFrame, Status};
use serde::de::DeserializeOwned;
use serde_json::{Value, json};

#[derive(Debug, Parser)]
#[command(name = "omm", version, about = "Control omarchy-mihomo")]
struct Cli {
    /// Daemon socket.
    #[arg(long, global = true, env = "OMM_SOCKET", default_value_os_t = omm_proto::default_socket_path())]
    socket: PathBuf,

    /// Print raw JSON instead of a summary.
    #[arg(long, global = true)]
    json: bool,

    #[command(subcommand)]
    cmd: Option<Cmd>,
}

#[derive(Debug, Subcommand)]
enum Cmd {
    /// Daemon and core state (default).
    Status,
    /// List proxy groups, or the members of one group.
    Proxies { group: Option<String> },
    /// Select a member of a selector group.
    Select { group: String, name: String },
    /// Measure latency of a proxy or group.
    Delay {
        name: String,
        #[arg(long)]
        url: Option<String>,
        /// Test every member of the group.
        #[arg(long)]
        group: bool,
    },
    /// Switch routing mode.
    Mode { mode: ModeArg },
    /// Toggle TUN.
    Tun { state: OnOff },
    /// Toggle the desktop HTTP/HTTPS/SOCKS proxy.
    SystemProxy { state: OnOff },
    /// List active connections.
    Conns,
    /// Manage profiles (subscriptions and local configs).
    #[command(subcommand)]
    Profile(ProfileCmd),
    /// Failed connections, merged per resource.
    #[command(subcommand)]
    Problems(ProblemsCmd),
    /// Your own routing rules (above the profile's).
    #[command(subcommand)]
    Rules(RulesCmd),
    /// DNS cache flush and lookup via mihomo.
    #[command(subcommand)]
    Dns(DnsCmd),
    /// Inspect and refresh runtime proxy providers.
    #[command(subcommand)]
    Providers(ProvidersCmd),
    /// Explain which merged runtime rule matches a host, IP, port, or process.
    Explain {
        host: String,
        #[arg(long)]
        ip: Option<String>,
        #[arg(long)]
        port: Option<u16>,
        #[arg(long)]
        process: Option<String>,
        /// tcp or udp.
        #[arg(long)]
        network: Option<String>,
    },
    /// Show the current outbound exit IP through the core's mixed port.
    ExitIp,
    /// Rebuild the runtime config and hot-reload the core.
    Apply,
    /// Restore a previous runtime config (the latest by default).
    Rollback { name: Option<String> },
    /// List saved runtime configs.
    Snapshots,
    /// Show settings, or change them: `omm settings '{"tun":{"stack":"system"}}'`.
    Settings { patch: Option<String> },
    /// Stream events (status, traffic) as JSON lines.
    Watch { topics: Vec<String> },
    /// Install or control the mihomo core.
    #[command(subcommand)]
    Core(CoreCmd),
    /// Check the installation and say how to fix what is wrong.
    Doctor,
    /// List setup issues, or run the fix with this id (some ask for sudo).
    Fix { id: Option<String> },
    /// Move over from another proxy client.
    #[command(subcommand)]
    Migrate(MigrateCmd),
    /// Save the setup to one file, or bring one in (another machine, a reinstall).
    #[command(subcommand)]
    Backup(BackupCmd),
    /// Call any daemon method: `omm call proxies.delay '{"name":"AI"}'`.
    Call { method: String, params: Option<String> },
    /// Open the rule editor for the focused window's program (bind it to a
    /// key: `bindd = SUPER ALT, P, Mihomo rule for window, exec, omm rule-for-window`).
    RuleForWindow,
    /// Manage the browser extension Native Messaging host.
    #[command(subcommand)]
    Browser(BrowserCmd),
    /// Run as a browser Native Messaging host on stdin/stdout.
    #[command(hide = true)]
    NativeHost {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true, hide = true)]
        _args: Vec<String>,
    },
}

#[derive(Debug, Subcommand)]
enum BrowserCmd {
    /// Install Native Messaging host manifests for Chromium and Firefox.
    Install {
        /// Chromium extension ID(s) from chrome://extensions.
        #[arg(long = "chrome-id")]
        chrome_id: Vec<String>,
        /// Create host directories even for browsers not currently detected.
        #[arg(long)]
        all: bool,
    },
    /// Remove installed Native Messaging host manifests and wrapper script.
    Uninstall,
    /// Show which browsers have the Native Messaging host installed.
    Status,
}

#[derive(Debug, Subcommand)]
enum MigrateCmd {
    /// Import Clash Verge Rev's profiles, switch it off (service, app,
    /// autostart; nothing is deleted) and start our core. Asks for sudo.
    Cvr {
        /// Switch Clash Verge back on and stop our core.
        #[arg(long)]
        undo: bool,
    },
    /// Turn site-autotune's AUTO-* rules into your own rules and switch
    /// site-autotune off.
    Autotune,
}

#[derive(Debug, Subcommand)]
enum BackupCmd {
    /// Settings, automation, your rules and profiles into one private file
    /// (default ~/omarchy-mihomo-<date>.json).
    Export {
        path: Option<String>,
        /// Leave profiles out: they hold subscription links with tokens.
        #[arg(long)]
        no_profiles: bool,
    },
    /// Merge a backup in: nothing is deleted, existing profiles are kept,
    /// and the state before is saved first.
    Import { path: String },
}

#[derive(Debug, Subcommand)]
enum CoreCmd {
    /// Download, verify (sha256) and install the core binary.
    Install {
        /// Release tag, or `latest`. Default: the pinned, tested version.
        #[arg(long)]
        version: Option<String>,
        /// Download through a proxy, e.g. http://127.0.0.1:7897.
        #[arg(long)]
        proxy: Option<String>,
        /// Install there instead of the core's usual place (tests, CI).
        #[arg(long)]
        dest: Option<std::path::PathBuf>,
    },
    /// Give the core the capabilities TUN needs (asks for sudo).
    Setcap,
    /// Put back the binary the last install replaced, and restart it.
    Rollback,
    Start,
    Stop,
    Restart,
}

#[derive(Debug, Subcommand)]
enum ProfileCmd {
    /// List profiles (default).
    List,
    /// Add a subscription URL or a local file.
    Add {
        /// `https://...` subscription or path to a YAML file.
        source: String,
        #[arg(long)]
        name: Option<String>,
        #[arg(long)]
        user_agent: Option<String>,
    },
    /// Create an empty local profile and open it in $VISUAL/$EDITOR;
    /// paste a config and save, the daemon takes it in.
    New {
        #[arg(long)]
        name: Option<String>,
    },
    /// Open a local profile's file in $VISUAL/$EDITOR.
    Edit { profile: String },
    /// Rename a profile or edit a subscription's URL, user-agent, or refresh interval.
    EditMeta {
        profile: String,
        #[arg(long)]
        name: Option<String>,
        #[arg(long)]
        url: Option<String>,
        #[arg(long, conflicts_with = "clear_user_agent")]
        user_agent: Option<String>,
        /// Remove the custom User-Agent override.
        #[arg(long)]
        clear_user_agent: bool,
        /// Auto-refresh interval in hours.
        #[arg(long, conflicts_with = "clear_interval")]
        interval: Option<u32>,
        /// Remove the custom refresh interval.
        #[arg(long)]
        clear_interval: bool,
    },
    /// Refresh one profile, or all remote ones.
    Update {
        profile: Option<String>,
        /// Ignore ETag and refresh intervals.
        #[arg(long)]
        force: bool,
    },
    /// Make a profile current.
    Use { profile: String },
    /// Save a profile to a YAML file without applying it.
    Export {
        profile: String,
        path: String,
        /// Export the effective config with overrides and active rules instead of the original YAML.
        #[arg(long)]
        effective: bool,
    },
    /// Delete a profile and its overrides.
    Rm { profile: String },
}

#[derive(Debug, Subcommand)]
enum ProblemsCmd {
    /// List problems, newest first.
    List {
        /// Only those since the last `omm problems seen`.
        #[arg(long)]
        new: bool,
        /// Show hidden problems instead.
        #[arg(long)]
        hidden: bool,
        /// timeout, reset, refused, dns_fail, dns_stub, no_route, tls, proxy, other
        #[arg(long)]
        kind: Option<String>,
        #[arg(long)]
        app: Option<String>,
        /// Substring of host or app.
        search: Option<String>,
        #[arg(long, default_value_t = 50)]
        limit: usize,
    },
    /// Mark everything as seen (resets the bar badge).
    Seen,
    /// Hide a host, a domain with subdomains (--suffix) or an app (--app).
    Hide {
        value: String,
        #[arg(long, conflicts_with = "app")]
        suffix: bool,
        #[arg(long)]
        app: bool,
    },
    /// Show what is hidden.
    Ignores,
    /// Stop hiding (id from `omm problems ignores`).
    Unhide { id: i64 },
    /// Forget one host, or everything.
    Clear { host: Option<String> },
}

#[derive(Debug, Subcommand)]
enum RulesCmd {
    /// List rules (default order is the order they apply in).
    List,
    /// Route a domain, URL or IP: `omm rules add claude.ai --via AI`.
    Add {
        value: String,
        /// DIRECT or a group of the current profile.
        #[arg(long)]
        via: String,
        /// Only this exact host, not its subdomains.
        #[arg(long)]
        exact: bool,
        /// Any rule type: process-name, dst-port, geosite, and, ...
        /// (`omm rules add firefox --kind process-name --via PROXY`).
        #[arg(long, conflicts_with = "exact")]
        kind: Option<String>,
        /// Check the route first and refuse to save if it fails.
        #[arg(long)]
        check: bool,
        #[arg(long)]
        note: Option<String>,
    },
    /// Check how a host behaves through some targets.
    Test {
        host: String,
        #[arg(required = true)]
        targets: Vec<String>,
        #[arg(long)]
        port: Option<u16>,
    },
    /// Change a rule's target or switch it on/off.
    Set {
        id: i64,
        #[arg(long)]
        via: Option<String>,
        #[arg(long, conflicts_with = "off")]
        on: bool,
        #[arg(long)]
        off: bool,
    },
    Rm { id: i64 },
    /// Journal of rule changes.
    History {
        #[arg(long, default_value_t = 20)]
        limit: usize,
    },
    /// Undo every change after journal entry <to> (0 = undo all).
    Rollback { to: i64 },
}

#[derive(Debug, Subcommand)]
enum DnsCmd {
    /// Flush the core's DNS cache (and optionally Fake-IP pool).
    Flush {
        /// Also flush the Fake-IP mapping cache.
        #[arg(long)]
        fakeip: bool,
        /// Skip flushing the regular DNS cache (use with --fakeip).
        #[arg(long)]
        no_dns: bool,
    },
    /// Resolve a name through mihomo's DNS stack.
    Query {
        name: String,
        /// DNS record type (A, AAAA, TXT, CNAME, ...).
        #[arg(long = "type", default_value = "A")]
        qtype: String,
    },
}

#[derive(Debug, Subcommand)]
enum ProvidersCmd {
    /// List runtime proxy providers (default).
    List,
    /// Download the latest nodes for a proxy provider.
    Refresh { name: String },
    /// Run a health check on a proxy provider.
    Check { name: String },
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum ModeArg {
    Rule,
    Global,
    Direct,
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum OnOff {
    On,
    Off,
}

fn main() {
    // Die quietly on a closed pipe (`omm conns | head`) like other unix tools.
    // SAFETY: called before any other thread exists.
    unsafe { libc::signal(libc::SIGPIPE, libc::SIG_DFL) };
    let cli = Cli::parse();
    if let Err(e) = run(cli) {
        eprintln!("omm: {e:#}");
        std::process::exit(1);
    }
}

fn run(cli: Cli) -> Result<()> {
    // These work without the daemon.
    match &cli.cmd {
        Some(Cmd::Core(c)) => {
            return match c {
                CoreCmd::Install { version, proxy, dest } => system::core_install(version.as_deref(), proxy.as_deref(), dest.clone()),
                CoreCmd::Setcap => system::core_setcap(),
                CoreCmd::Rollback => system::core_rollback(),
                CoreCmd::Start => system::core_unit("start"),
                CoreCmd::Stop => system::core_unit("stop"),
                CoreCmd::Restart => system::core_unit("restart"),
            };
        }
        Some(Cmd::Fix { id }) => return fix::run(&cli.socket, id.as_deref()),
        Some(Cmd::Migrate(MigrateCmd::Autotune)) => return fix::migrate_autotune(&cli.socket),
        Some(Cmd::Migrate(MigrateCmd::Cvr { undo })) => {
            return if *undo { fix::undo_cvr(&cli.socket) } else { fix::migrate_cvr(&cli.socket) };
        }
        Some(Cmd::RuleForWindow) => {
            // The panel lives in the shell; ask it over the shell's IPC.
            let status = std::process::Command::new("omarchy-shell")
                .args(["vornashev.omarchy-mihomo", "ruleForWindow"])
                .status()
                .context("running omarchy-shell")?;
            if !status.success() {
                bail!("omarchy-shell could not reach the Mihomo widget; is it on the bar?");
            }
            return Ok(());
        }
        Some(Cmd::Doctor) => {
            let status = Conn::open(&cli.socket).ok().and_then(|mut c| c.call::<Value>("status", Value::Null).ok());
            if !system::doctor(status)? {
                std::process::exit(1);
            }
            return Ok(());
        }
        Some(Cmd::NativeHost { .. }) => return native_host::run(&cli.socket),
        Some(Cmd::Browser(b)) => {
            return match b {
                BrowserCmd::Install { chrome_id, all } => native_host::install(chrome_id, *all),
                BrowserCmd::Uninstall => native_host::uninstall(),
                BrowserCmd::Status => native_host::status(),
            };
        }
        _ => {}
    }
    let mut conn = Conn::open(&cli.socket)?;
    let json = cli.json;
    match cli.cmd.unwrap_or(Cmd::Status) {
        Cmd::Status => {
            let s: Status = conn.call("status", Value::Null)?;
            if json {
                return print_json(&s);
            }
            let c = &s.core;
            println!("daemon  {} (protocol {})", s.daemon_version, s.protocol);
            if c.running {
                println!(
                    "core    running · {} · mode {} · tun {} · mixed-port {}",
                    c.version.as_deref().unwrap_or("?"),
                    c.mode.as_deref().unwrap_or("?"),
                    if c.tun { "on" } else { "off" },
                    c.mixed_port
                );
                if let Some(t) = &c.tun_issue {
                    println!("tun     wanted but off: {}", tun_reasons(t).join("; "));
                }
            } else {
                println!("core    not running ({})", c.error.as_deref().unwrap_or(&c.socket));
            }
            let proxy = &s.system_proxy;
            if let Some(error) = &proxy.error {
                println!("proxy   unavailable: {error}");
            } else if proxy.enabled {
                println!("proxy   on · 127.0.0.1:{}", proxy.port);
            } else {
                println!("proxy   {}", if proxy.wanted { "waiting for core" } else { "off" });
            }
        }
        Cmd::Proxies { group } => {
            let groups: Vec<ProxyGroup> = conn.call("proxies.list", Value::Null)?;
            let groups: Vec<_> = match &group {
                Some(g) => groups.into_iter().filter(|x| &x.name == g).collect(),
                None => groups,
            };
            if group.is_some() && groups.is_empty() {
                bail!("no such group");
            }
            if json {
                return print_json(&groups);
            }
            for g in &groups {
                println!("{:<24} {:<11} → {}", g.name, g.kind, g.now.as_deref().unwrap_or("-"));
                if group.is_some() {
                    for m in &g.members {
                        let mark = if g.now.as_deref() == Some(&m.name) { "*" } else { " " };
                        println!("  {mark} {:<28} {:<10} {}", m.name, m.kind, fmt_delay(m.delay));
                    }
                }
            }
        }
        Cmd::Select { group, name } => {
            conn.call::<Value>("proxies.select", json!({ "group": group, "name": name }))?;
        }
        Cmd::Delay { name, url, group } => {
            let method = if group { "group.delay" } else { "proxies.delay" };
            let r: Value = conn.call(method, json!({ "name": name, "url": url }))?;
            if json || group {
                return print_json(&r);
            }
            match r.get("error").and_then(Value::as_str) {
                Some(err) => println!("{name}: failed ({err})"),
                None => println!("{name}: {}", fmt_delay(r["delay"].as_u64().map(|d| d as u32))),
            }
        }
        Cmd::Mode { mode } => {
            let mode = format!("{mode:?}").to_lowercase();
            conn.call::<Value>("mode.set", json!({ "mode": mode }))?;
        }
        Cmd::Tun { state } => {
            conn.call::<Value>("tun.set", json!({ "enable": matches!(state, OnOff::On) }))?;
        }
        Cmd::SystemProxy { state } => {
            conn.call::<Value>("system_proxy.set", json!({ "enable": matches!(state, OnOff::On) }))?;
        }
        Cmd::Conns => {
            let r: Value = conn.call("connections.list", Value::Null)?;
            if json {
                return print_json(&r);
            }
            for c in r["connections"].as_array().into_iter().flatten() {
                let m = &c["metadata"];
                let host = [&m["host"], &m["sniffHost"], &m["destinationIP"]]
                    .into_iter()
                    .filter_map(Value::as_str)
                    .find(|s| !s.is_empty())
                    .unwrap_or("?");
                let chain: Vec<_> = c["chains"].as_array().into_iter().flatten().rev().filter_map(Value::as_str).collect();
                println!(
                    "{:<40} {:<18} {}",
                    format!("{host}:{}", m["destinationPort"].as_str().unwrap_or("")),
                    m["process"].as_str().filter(|s| !s.is_empty()).unwrap_or("-"),
                    chain.join(" → ")
                );
            }
        }
        Cmd::Profile(cmd) => profile(&mut conn, cmd, json)?,
        Cmd::Problems(cmd) => problems(&mut conn, cmd, json)?,
        Cmd::Rules(cmd) => rules(&mut conn, cmd, json)?,
        Cmd::Dns(cmd) => match cmd {
            DnsCmd::Flush { fakeip, no_dns } => {
                let r: Value = conn.call("dns.flush", json!({ "dns": !no_dns, "fakeip": fakeip }))?;
                if json {
                    return print_json(&r);
                }
                let mut what = Vec::new();
                if r["dns"] == true {
                    what.push("DNS cache");
                }
                if r["fakeip"] == true {
                    what.push("Fake-IP cache");
                }
                println!("flushed {}", what.join(" and "));
            }
            DnsCmd::Query { name, qtype } => {
                let r: Value = conn.call("dns.query", json!({ "name": name, "type": qtype }))?;
                if json {
                    return print_json(&r);
                }
                let answers = r["Answer"].as_array().cloned().unwrap_or_default();
                if answers.is_empty() {
                    println!("no answers (status {})", r["Status"]);
                } else {
                    for a in answers {
                        println!("{:<32} TTL {:<6} {}", a["name"].as_str().unwrap_or(&name), a["TTL"], a["data"].as_str().unwrap_or(""));
                    }
                }
            }
        },
        Cmd::Providers(cmd) => match cmd {
            ProvidersCmd::List => {
                let r: Value = conn.call("proxy_providers.list", Value::Null)?;
                if json {
                    return print_json(&r);
                }
                let items = r["items"].as_array().cloned().unwrap_or_default();
                if items.is_empty() {
                    println!("no runtime proxy providers");
                }
                for p in items {
                    let mut line = format!(
                        "{:<24} {:<6} {} nodes ({} ok, {} failed)",
                        p["name"].as_str().unwrap_or("?"),
                        p["vehicle"].as_str().unwrap_or("?"),
                        p["count"],
                        p["alive"],
                        p["failed"]
                    );
                    if let Some(u) = p.get("usage").filter(|u| !u.is_null()) {
                        line += &fmt_usage(u);
                    }
                    println!("{line}");
                }
            }
            ProvidersCmd::Refresh { name } => {
                let r: Value = conn.call("proxy_providers.refresh", json!({ "name": name }))?;
                if json {
                    return print_json(&r);
                }
                println!("refreshed {name}");
            }
            ProvidersCmd::Check { name } => {
                let r: Value = conn.call("proxy_providers.healthcheck", json!({ "name": name }))?;
                if json {
                    return print_json(&r);
                }
                println!("checked {name}");
            }
        },
        Cmd::Explain { host, ip, port, process, network } => {
            let r: Value = conn.call("rules.explain", json!({ "host": host, "ip": ip, "port": port, "process": process, "network": network }))?;
            if json {
                return print_json(&r);
            }
            let mode = r["mode"].as_str().unwrap_or("rule");
            if mode != "rule" {
                println!("note: core mode is {mode} (rules below apply in rule mode)");
            }
            let unknown = r["unknown_before"].as_array().map(Vec::len).unwrap_or(0);
            if let Some(m) = r.get("matched").filter(|m| !m.is_null()) {
                println!("#{}  {}  →  {}", m["index"], m["line"].as_str().unwrap_or(""), m["target"].as_str().unwrap_or(""));
            } else {
                println!("no deterministic match ({} rules checked)", r["total_rules"]);
            }
            if unknown > 0 {
                println!("warning: {unknown} rule-set/geo rule(s) appear earlier and could match at runtime:");
                for u in r["unknown_before"].as_array().into_iter().flatten().take(8) {
                    println!("  #{}  {}", u["index"], u["line"].as_str().unwrap_or(""));
                }
                if unknown > 8 {
                    println!("  … and {} more", unknown - 8);
                }
            }
        }
        Cmd::ExitIp => {
            let r: Value = conn.call("proxies.exit_ip", Value::Null)?;
            if json {
                return print_json(&r);
            }
            let mut parts = vec![r["ip"].as_str().unwrap_or("?").to_owned()];
            if let Some(c) = r["country"].as_str() {
                parts.push(c.to_owned());
            }
            if let Some(org) = r["org"].as_str() {
                let asn = r["asn"].as_u64().map(|a| format!("AS{a} ")).unwrap_or_default();
                parts.push(format!("{asn}{org}"));
            }
            if let Some(ms) = r["delay"].as_u64() {
                parts.push(format!("{ms} ms"));
            }
            println!("{}", parts.join(" · "));
            let chain: Vec<_> = r["chain"].as_array().into_iter().flatten().filter_map(Value::as_str).collect();
            if !chain.is_empty() {
                let rule = r["rule"].as_str().map(|x| format!(" ({x})")).unwrap_or_default();
                println!("via {}{rule}", chain.join(" → "));
            }
        }
        Cmd::Apply => {
            let r: Value = conn.call("config.apply", Value::Null)?;
            if json {
                return print_json(&r);
            }
            println!(
                "applied {} · {} groups · {}",
                r["profile"]["name"].as_str().unwrap_or("?"),
                r["groups"].as_array().map_or(0, Vec::len),
                if r["reloaded"] == true { "core reloaded" } else { "core not reloaded (not running or not ours)" }
            );
            if let Some(o) = r["orphans"].as_array().filter(|o| !o.is_empty()) {
                println!("skipped {} rule(s) whose group is gone", o.len());
            }
        }
        Cmd::Rollback { name } => {
            let r: Value = conn.call("config.rollback", json!({ "name": name }))?;
            print_json(&r)?;
        }
        Cmd::Backup(BackupCmd::Export { path, no_profiles }) => {
            let path = path.map(|p| absolutize_path(&p)).transpose()?;
            let r: Value = conn.call("backup.export", serde_json::json!({ "path": path, "profiles": !no_profiles }))?;
            if json {
                return print_json(&r);
            }
            println!("saved {} rules and {} profiles to {}", r["rules"], r["profiles"], r["path"].as_str().unwrap_or(""));
            if !no_profiles && r["profiles"].as_u64().unwrap_or(0) > 0 {
                println!("the file holds subscription links: keep it private");
            }
        }
        Cmd::Backup(BackupCmd::Import { path }) => {
            let path = std::fs::canonicalize(&path).with_context(|| format!("reading {path}"))?;
            let r: Value = conn.call("backup.import", serde_json::json!({ "path": path }))?;
            if json {
                return print_json(&r);
            }
            println!("rules added or updated: {}", r["rules"]);
            let names = |k: &str| r[k].as_array().map(|a| a.iter().filter_map(Value::as_str).collect::<Vec<_>>().join(", ")).unwrap_or_default();
            if !names("profiles_added").is_empty() {
                println!("profiles added: {}", names("profiles_added"));
            }
            if !names("profiles_kept").is_empty() {
                println!("profiles kept as they were: {}", names("profiles_kept"));
            }
            if r["kept_tun"] == true {
                println!("TUN settings kept: the backup comes from another platform");
            }
            println!("the state before: {}", r["before"].as_str().unwrap_or(""));
        }
        Cmd::Snapshots => {
            let r: Value = conn.call("config.snapshots", Value::Null)?;
            if json {
                return print_json(&r);
            }
            for s in r.as_array().into_iter().flatten() {
                println!("{}  {}", s["name"].as_str().unwrap_or(""), ago(s["time"].as_u64()));
            }
        }
        Cmd::Settings { patch } => {
            let r: Value = match patch {
                Some(p) => conn.call("settings.set", serde_json::from_str(&p).context("settings patch must be JSON")?)?,
                None => conn.call("settings.get", Value::Null)?,
            };
            print_json(&r)?;
        }
        Cmd::Watch { topics } => {
            let params = if topics.is_empty() { Value::Null } else { json!({ "topics": topics }) };
            conn.call::<Value>("events.subscribe", params)?;
            let stdout = std::io::stdout();
            loop {
                let line = match conn.pending.pop_front() {
                    Some(l) => l,
                    None => conn.read_line()?,
                };
                let mut out = stdout.lock();
                writeln!(out, "{line}")?;
                out.flush()?;
            }
        }
        Cmd::Core(_)
        | Cmd::Doctor
        | Cmd::Fix { .. }
        | Cmd::Migrate(_)
        | Cmd::RuleForWindow
        | Cmd::Browser(_)
        | Cmd::NativeHost { .. } => unreachable!("handled above"),
        Cmd::Call { method, params } => {
            let params = match params {
                Some(p) => serde_json::from_str(&p).context("params must be JSON")?,
                None => Value::Null,
            };
            let r: Value = conn.call(&method, params)?;
            print_json(&r)?;
        }
    }
    Ok(())
}

fn profile(conn: &mut Conn, cmd: ProfileCmd, json: bool) -> Result<()> {
    // Profiles can be named by id or by (unique) name.
    let resolve = |conn: &mut Conn, key: &str| -> Result<String> {
        let list: Value = conn.call("profiles.list", Value::Null)?;
        let items = list["items"].as_array().cloned().unwrap_or_default();
        let hits: Vec<_> = items.iter().filter(|p| p["id"] == key || p["name"] == key).collect();
        match hits.as_slice() {
            [one] => Ok(one["id"].as_str().unwrap_or_default().to_owned()),
            [] => bail!("no profile {key:?}"),
            _ => bail!("several profiles are named {key:?}; use the id"),
        }
    };
    match cmd {
        ProfileCmd::List => {
            let r: Value = conn.call("profiles.list", Value::Null)?;
            if json {
                return print_json(&r);
            }
            for p in r["items"].as_array().into_iter().flatten() {
                let cur = if p["id"] == r["current"] { "*" } else { " " };
                let kind = p["source"]["type"].as_str().unwrap_or("?");
                let mut line = format!("{cur} {:<10} {:<24} {:<7} updated {}", p["id"].as_str().unwrap_or(""), p["name"].as_str().unwrap_or(""), kind, ago(p["updated"].as_u64()));
                if let Some(u) = p.get("usage").filter(|u| !u.is_null()) {
                    line += &fmt_usage(u);
                }
                if p["draft"] == true {
                    line += " · draft: paste a config and save";
                }
                if let Some(e) = p["last_error"].as_str() {
                    line += &format!(" · error: {e}");
                }
                println!("{line}");
            }
        }
        ProfileCmd::Add { source, name, user_agent } => {
            let params = if source.starts_with("http://") || source.starts_with("https://") {
                json!({ "url": source, "name": name, "user_agent": user_agent })
            } else {
                let path = std::fs::canonicalize(&source).with_context(|| format!("no such file {source}"))?;
                json!({ "path": path, "name": name })
            };
            let r: Value = conn.call("profiles.add", params)?;
            println!("added {}", r["id"].as_str().unwrap_or("?"));
        }
        ProfileCmd::New { name } => {
            let r: Value = conn.call("profiles.create", json!({ "name": name }))?;
            let path = r["path"].as_str().context("daemon sent no path")?;
            println!("created {} at {path}", r["id"].as_str().unwrap_or("?"));
            edit(path)?;
        }
        ProfileCmd::Edit { profile } => {
            let id = resolve(conn, &profile)?;
            let list: Value = conn.call("profiles.list", Value::Null)?;
            let p = list["items"].as_array().into_iter().flatten().find(|p| p["id"] == id.as_str()).context("profile vanished")?;
            if p["source"]["type"] != "local" {
                bail!("{profile} is a subscription: its file is replaced on every update; edit its overrides instead");
            }
            let root = list["root"].as_str().context("daemon sent no data root")?;
            edit(&format!("{root}/profiles/{id}.yaml"))?;
        }
        ProfileCmd::EditMeta { profile, name, url, user_agent, clear_user_agent, interval, clear_interval } => {
            let id = resolve(conn, &profile)?;
            let mut params = serde_json::Map::new();
            params.insert("id".into(), json!(id));
            if let Some(n) = name {
                params.insert("name".into(), json!(n));
            }
            if let Some(u) = url {
                params.insert("url".into(), json!(u));
            }
            if clear_user_agent {
                params.insert("user_agent".into(), Value::Null);
            } else if let Some(ua) = user_agent {
                params.insert("user_agent".into(), json!(ua));
            }
            if clear_interval {
                params.insert("interval_hours".into(), Value::Null);
            } else if let Some(h) = interval {
                params.insert("interval_hours".into(), json!(h));
            }
            if params.len() == 1 {
                bail!("pass at least one field to update (--name, --url, --user-agent, --interval)");
            }
            let r: Value = conn.call("profiles.edit", Value::Object(params))?;
            if json {
                return print_json(&r);
            }
            println!("updated {}", r["name"].as_str().unwrap_or(&id));
        }
        ProfileCmd::Update { profile, force } => {
            let id = profile.map(|p| resolve(conn, &p)).transpose()?;
            let r: Value = conn.call("profiles.update", json!({ "id": id, "force": force }))?;
            if json {
                return print_json(&r);
            }
            let list = r.as_array().cloned().unwrap_or_default();
            if list.is_empty() {
                println!("nothing to update");
            }
            for u in list {
                let err = u["error"].as_str().map(|e| format!(": {e}")).unwrap_or_default();
                println!("{} {}{err}", u["name"].as_str().unwrap_or("?"), u["outcome"].as_str().unwrap_or("?"));
            }
        }
        ProfileCmd::Use { profile } => {
            let id = resolve(conn, &profile)?;
            conn.call::<Value>("profiles.select", json!({ "id": id }))?;
        }
        ProfileCmd::Export { profile, path, effective } => {
            let id = resolve(conn, &profile)?;
            let path = absolutize_path(&path)?;
            let mode = if effective { "effective" } else { "original" };
            let r: Value = conn.call("profiles.export", json!({ "id": id, "mode": mode, "path": path }))?;
            if json {
                return print_json(&r);
            }
            println!("saved to {}", r["path"].as_str().unwrap_or(&path));
            let skipped = r["skipped_rules"].as_u64().unwrap_or(0);
            if skipped > 0 {
                println!("skipped {skipped} rule(s) whose target is missing");
            }
        }
        ProfileCmd::Rm { profile } => {
            let id = resolve(conn, &profile)?;
            conn.call::<Value>("profiles.remove", json!({ "id": id }))?;
        }
    }
    Ok(())
}

/// Why TUN is off, with what to do about it.
fn tun_reasons(t: &omm_proto::TunIssue) -> Vec<String> {
    let mut out = Vec::new();
    if t.no_capabilities {
        out.push("the core lacks capabilities (omm fix setcap)".into());
    }
    if let Some(app) = &t.other_core {
        out.push(format!("{app} runs its own core: turn its TUN off or omm migrate cvr"));
    }
    if let Some(m) = &t.message {
        out.push(format!("core: {m}"));
    }
    if out.is_empty() {
        out.push("see journalctl --user -u omarchy-mihomo-core".into());
    }
    out
}

/// Run the user's editor on `path` and wait for it.
fn edit(path: &str) -> Result<()> {
    let editor = std::env::var("VISUAL").or_else(|_| std::env::var("EDITOR")).unwrap_or_else(|_| "nvim".into());
    let status = std::process::Command::new("sh")
        .args(["-c", &format!("{editor} \"$1\""), "omm", path])
        .status()
        .with_context(|| format!("running {editor}"))?;
    if !status.success() {
        bail!("{editor} exited with {status}");
    }
    println!("saved changes are picked up by the daemon; see `omm profile`");
    Ok(())
}

fn problems(conn: &mut Conn, cmd: ProblemsCmd, json: bool) -> Result<()> {
    match cmd {
        ProblemsCmd::List { new, hidden, kind, app, search, limit } => {
            let r: Value = conn.call("problems.list", json!({ "only_new": new, "hidden": hidden, "kind": kind, "app": app, "search": search, "limit": limit }))?;
            if json {
                return print_json(&r);
            }
            let c = &r["counts"];
            println!("{} new · {} visible · {} hidden", c["new"], c["visible"], c["hidden"]);
            for p in r["items"].as_array().into_iter().flatten() {
                let kinds: Vec<String> = p["kinds"].as_object().into_iter().flatten().map(|(k, n)| format!("{k}×{n}")).collect();
                let apps: Vec<&str> = p["apps"].as_object().into_iter().flatten().map(|(a, _)| a.as_str()).collect();
                let route = &p["route"];
                let rule = route["rule"].as_str().filter(|r| !r.is_empty()).map(|r| format!("{r} → ")).unwrap_or_default();
                let ok = p["ok_since_error"].as_u64().filter(|n| *n > 0).map(|n| format!(" · ok×{n} since")).unwrap_or_default();
                let host = match p["name"].as_str().or(p["domain_hint"].as_str()) {
                    Some(h) => format!("{} ({h})", p["host"].as_str().unwrap_or("")),
                    None => p["host"].as_str().unwrap_or("").to_owned(),
                };
                println!(
                    "{} {:<34} ×{:<5} {:<22} {:<20} {}{}  {}{ok}",
                    if p["new"] == true { "●" } else { " " },
                    host,
                    p["count"],
                    kinds.join(","),
                    if apps.is_empty() { "-".into() } else { apps.join(",") },
                    rule,
                    route["target"].as_str().unwrap_or(""),
                    ago(p["last_seen"].as_u64().map(|ms| ms / 1000)),
                );
            }
        }
        ProblemsCmd::Seen => {
            conn.call::<Value>("problems.mark_seen", Value::Null)?;
        }
        ProblemsCmd::Hide { value, suffix, app } => {
            let kind = if app { "app" } else if suffix { "suffix" } else { "host" };
            let r: Value = conn.call("problems.hide", json!({ "kind": kind, "value": value }))?;
            println!("hidden #{}", r["id"]);
        }
        ProblemsCmd::Ignores => {
            let r: Value = conn.call("problems.ignores", Value::Null)?;
            if json {
                return print_json(&r);
            }
            for i in r.as_array().into_iter().flatten() {
                println!("#{:<4} {:<7} {}", i["id"], i["kind"].as_str().unwrap_or(""), i["value"].as_str().unwrap_or(""));
            }
        }
        ProblemsCmd::Unhide { id } => {
            conn.call::<Value>("problems.unhide", json!({ "id": id }))?;
        }
        ProblemsCmd::Clear { host } => {
            let r: Value = conn.call("problems.clear", json!({ "host": host }))?;
            println!("removed {}", r["removed"]);
        }
    }
    Ok(())
}

fn rules(conn: &mut Conn, cmd: RulesCmd, json: bool) -> Result<()> {
    let applied = |r: &Value| {
        let mut s = String::new();
        if r["apply"]["reloaded"] == true {
            s += "applied";
        } else {
            s += "saved (core not reloaded)";
        }
        if let Some(n) = r["closed"].as_u64().filter(|n| *n > 0) {
            s += &format!(", closed {n} connection(s)");
        }
        s
    };
    match cmd {
        RulesCmd::List => {
            let r: Value = conn.call("rules.list", Value::Null)?;
            if json {
                return print_json(&r);
            }
            for x in r["items"].as_array().into_iter().flatten() {
                let state = if x["orphan"] == true {
                    "orphan"
                } else if x["enabled"] == true {
                    "on"
                } else {
                    "off"
                };
                let hits = x["hits"].as_u64().map(|h| format!("{h} hits")).unwrap_or_default();
                println!("#{:<4} {:<6} {:<48} {:<10} {}", x["id"], state, x["line"].as_str().unwrap_or(""), hits, x["source"].as_str().filter(|s| *s != "user").unwrap_or(""));
            }
        }
        RulesCmd::Add { value, via, exact, kind, check, note } => {
            let is_ip = value.trim_matches(['[', ']']).split('/').next().is_some_and(|v| v.parse::<std::net::IpAddr>().is_ok());
            let kind = match kind.as_deref() {
                Some(k) => k,
                None if is_ip => "ip-cidr",
                None if exact => "domain",
                None => "domain-suffix",
            };
            if check && !matches!(kind, "domain" | "domain-suffix" | "ip-cidr") {
                bail!("--check needs a domain or an address");
            }
            let preview: Value = conn.call("rules.preview", json!({ "kind": kind, "value": value, "target": via }))?;
            let mut test = Value::Null;
            if check {
                let host = preview["value"].as_str().unwrap_or("").split('/').next().unwrap_or("").to_owned();
                let r: Value = conn.call("rules.test", json!({ "host": host, "targets": [via] }))?;
                let o = &r["results"][0];
                if o["ok"] != true {
                    bail!("{} via {via} failed: {} — not saved", r["probe"]["url"].as_str().unwrap_or(""), o["error"].as_str().unwrap_or("?"));
                }
                println!("check ok: {} ms", o["delay"]);
                let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0);
                test = json!({ "target": via, "ok": true, "delay": o["delay"], "at": now });
            }
            let r: Value = conn.call("rules.save", json!({ "kind": kind, "value": value, "target": via, "note": note, "test": test }))?;
            println!("{} — {}", preview["line"].as_str().unwrap_or(""), applied(&r));
        }
        RulesCmd::Test { host, targets, port } => {
            let r: Value = conn.call("rules.test", json!({ "host": host, "port": port, "targets": targets }))?;
            if json {
                return print_json(&r);
            }
            println!("{}{}", r["probe"]["url"].as_str().unwrap_or(""), if r["probe"]["inconclusive"] == true { "  (a failure here may not mean the service is down)" } else { "" });
            for o in r["results"].as_array().into_iter().flatten() {
                match o["ok"].as_bool() {
                    Some(true) => println!("  {:<24} {} ms", o["target"].as_str().unwrap_or(""), o["delay"]),
                    _ => println!("  {:<24} failed: {}", o["target"].as_str().unwrap_or(""), o["error"].as_str().unwrap_or("?")),
                }
            }
        }
        RulesCmd::Set { id, via, on, off } => {
            let enabled = if on { Some(true) } else if off { Some(false) } else { None };
            let r: Value = conn.call("rules.update", json!({ "id": id, "target": via, "enabled": enabled }))?;
            println!("{} — {}", r["rule"]["value"].as_str().unwrap_or(""), applied(&r));
        }
        RulesCmd::Rm { id } => {
            let r: Value = conn.call("rules.delete", json!({ "id": id }))?;
            println!("deleted — {}", applied(&r));
        }
        RulesCmd::History { limit } => {
            let r: Value = conn.call("rules.history", json!({ "limit": limit }))?;
            if json {
                return print_json(&r);
            }
            for c in r.as_array().into_iter().flatten() {
                let describe = |s: &Value| if s.is_null() { "—".to_owned() } else { format!("{} → {}{}", s["value"].as_str().unwrap_or(""), s["target"].as_str().unwrap_or(""), if s["enabled"] == false { " (off)" } else { "" }) };
                let reverts = c["reverts"].as_i64().map(|r| format!(" (undo #{r})")).unwrap_or_default();
                println!("#{:<4} {:<7} {:<12} {}  ⇒  {}{reverts}", c["id"], c["action"].as_str().unwrap_or(""), ago(c["at"].as_u64().map(|ms| ms / 1000)), describe(&c["before"]), describe(&c["after"]));
            }
        }
        RulesCmd::Rollback { to } => {
            let r: Value = conn.call("rules.rollback", json!({ "to": to }))?;
            println!("undid {} change(s) — {}", r["undone"], applied(&r));
        }
    }
    Ok(())
}

/// Resolve a user-supplied output path against the CLI's current directory so
/// the daemon does not interpret relative paths against its own working dir.
fn absolutize_path(raw: &str) -> Result<String> {
    if let Some(rest) = raw.strip_prefix("~/") {
        return Ok(omm_platform::home().join(rest).to_string_lossy().into_owned());
    }
    let p = std::path::Path::new(raw);
    let abs = if p.is_absolute() { p.to_path_buf() } else { std::env::current_dir()?.join(p) };
    Ok(abs.to_string_lossy().into_owned())
}

fn ago(t: Option<u64>) -> String {
    let Some(t) = t else { return "never".into() };
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    match now.saturating_sub(t) {
        s if s < 90 => "just now".into(),
        s if s < 5400 => format!("{} min ago", s / 60),
        s if s < 172_800 => format!("{} h ago", s / 3600),
        s => format!("{} days ago", s / 86400),
    }
}

fn bytes(n: u64) -> String {
    const UNITS: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut v = n as f64;
    let mut i = 0;
    while v >= 1024.0 && i < UNITS.len() - 1 {
        v /= 1024.0;
        i += 1;
    }
    if i == 0 { format!("{n} B") } else { format!("{v:.1} {}", UNITS[i]) }
}

fn fmt_usage(u: &Value) -> String {
    let used = u["upload"].as_u64().unwrap_or(0).saturating_add(u["download"].as_u64().unwrap_or(0));
    let total = u["total"].as_u64().unwrap_or(0);
    let mut out = String::new();
    if total > 0 {
        out += &format!(" · {} / {}", bytes(used), bytes(total));
    } else if used > 0 {
        out += &format!(" · {} used", bytes(used));
    }
    if let Some(exp) = u["expire"].as_u64().filter(|&t| t > 0) {
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
        if exp <= now {
            let days = (now - exp) / 86_400;
            out += &if days == 0 { " · expired today".into() } else { format!(" · expired {days}d ago") };
        } else {
            let days = (exp - now).div_ceil(86_400);
            out += &format!(" · expires in {days}d");
        }
    }
    out
}

fn fmt_delay(d: Option<u32>) -> String {
    match d {
        None => "—".into(),
        Some(0) => "timeout".into(),
        Some(ms) => format!("{ms} ms"),
    }
}

fn print_json(v: &impl serde::Serialize) -> Result<()> {
    println!("{}", serde_json::to_string_pretty(v)?);
    Ok(())
}

struct Conn {
    reader: BufReader<UnixStream>,
    writer: UnixStream,
    next_id: u64,
    /// Events that arrived while waiting for a response.
    pending: VecDeque<String>,
}

impl Conn {
    fn open(path: &PathBuf) -> Result<Self> {
        let stream = UnixStream::connect(path).with_context(|| {
            format!("cannot connect to {} — {}", path.display(), if omm_platform::IS_MACOS { "run the macOS installer and open Mihomo" } else { "start omarchy-mihomod with systemctl --user" })
        })?;
        Ok(Self { reader: BufReader::new(stream.try_clone()?), writer: stream, next_id: 1, pending: VecDeque::new() })
    }

    fn read_line(&mut self) -> Result<String> {
        let mut line = String::new();
        if self.reader.read_line(&mut line)? == 0 {
            bail!("daemon closed the connection");
        }
        Ok(line.trim_end().to_owned())
    }

    fn call<T: DeserializeOwned>(&mut self, method: &str, params: Value) -> Result<T> {
        let id = self.next_id;
        self.next_id += 1;
        let mut frame = serde_json::to_vec(&Request { id, method: method.into(), params })?;
        frame.push(b'\n');
        self.writer.write_all(&frame)?;

        loop {
            let line = self.read_line()?;
            match serde_json::from_str::<ServerFrame>(&line)? {
                ServerFrame::Response(r) if r.id == id => {
                    if let Some(e) = r.error {
                        bail!("{}", e.message);
                    }
                    return Ok(serde_json::from_value(r.result.unwrap_or(Value::Null))?);
                }
                ServerFrame::Event(_) => self.pending.push_back(line),
                ServerFrame::Response(_) => {}
            }
        }
    }
}
