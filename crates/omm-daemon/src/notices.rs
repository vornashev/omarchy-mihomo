//! Turning state changes into notices: the core went down or came back,
//! rules lost their group, a group has no working node left.

use std::collections::{BTreeSet, HashMap};
use std::sync::Arc;
use std::time::Duration;

use futures_util::future::join_all;
use futures_util::stream::{self, StreamExt};
use mihomo_api::model::Proxies;
use serde_json::{Value, json};

use crate::state::State;

const GROUPS_EVERY: Duration = Duration::from_secs(60);
/// Minimum time between repeated outage alerts for the same scope.
const GROUP_ALERT_COOLDOWN_MS: i64 = 15 * 60_000;
/// When DIRECT connectivity itself fails, wait before re-probing proxies.
const OFFLINE_RECHECK_MS: i64 = 3 * 60_000;
const CONFIRM_CONCURRENCY: usize = 6;
const DIRECT_CHECK_TIMEOUT_MS: u32 = 3_000;
const MAX_GROUPS_IN_NOTICE: usize = 20;
const BUILTIN_NAMES: &[&str] = &["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE"];
const BUILTIN_TYPES: &[&str] = &["Direct", "Reject", "RejectDrop", "Pass", "PassRule", "Compatible", "Dns"];
/// Diverse lightweight endpoints to distinguish a local/ISP outage from a proxy outage.
const DIRECT_PROBES: &[&str] = &[
    crate::methods::DEFAULT_TEST_URL,
    "http://captive.apple.com/hotspot-detect.html",
    "https://ya.ru",
];

pub async fn watch(state: Arc<State>) {
    let mut rx = state.watch_status();
    let mut prev = rx.borrow().clone();
    // Announced a crash; the next start says so too.
    let mut down = false;
    while rx.changed().await.is_ok() {
        let now = rx.borrow_and_update().clone();
        let core = &now.core;
        // A stop or restart we run ourselves shows as an operation.
        let ours = now.core_operation.is_some() || prev.core_operation.is_some();
        let crashed = core.restarting || core.crashed_at.is_some() || core.error.is_some();
        let just_crashed = prev.core.running;
        let gave_up = down && prev.core.restarting && !core.restarting;
        if !core.running && crashed && !ours && (just_crashed || gave_up) {
            down = true;
            let log: Vec<String> = state.logs.lock().unwrap().snapshot().iter().rev().filter(|e| e.line.level == "error" || e.line.level == "fatal").take(3).map(|e| e.line.payload.clone()).collect();
            state.notify("core", "core_down", "critical", json!({ "restarting": core.restarting, "restart_count": core.restart_count, "error": core.error, "log": log }));
        } else if core.running && down {
            down = false;
            state.notify("core", "core_up", "normal", json!({ "version": core.version }));
        }

        let before: BTreeSet<i64> = prev.config.orphans.iter().copied().collect();
        let added: Vec<i64> = now.config.orphans.iter().copied().filter(|o| !before.contains(o)).collect();
        if !added.is_empty() {
            orphans(&state, &now.config.orphans).await;
        }
        prev = now;
    }
}

/// Rules whose group is gone, each with a likely replacement: `TELEGRAM`
/// for a vanished `TELEGRAM[DE]`.
async fn orphans(state: &State, ids: &[i64]) {
    let Ok((rules, _)) = state.config.rules().await else {
        return;
    };
    let groups = state
        .core
        .proxies()
        .await
        .map(|p| crate::methods::targets(&p))
        .unwrap_or_default();
    let items: Vec<_> = rules
        .iter()
        .filter(|s| ids.contains(&s.rule.id))
        .map(|s| json!({ "id": s.rule.id, "line": s.rule.line(), "target": s.rule.target, "suggest": replacement(&s.rule.target, &groups) }))
        .collect();
    if items.is_empty() {
        return;
    }
    let profile = state.status().config.profile.map(|p| p.name);
    state.notify(
        "orphans",
        "orphans",
        "normal",
        json!({ "rules": items, "profile": profile }),
    );
}

fn replacement(gone: &str, groups: &[String]) -> Option<String> {
    let base = gone.split(['[', '(']).next().unwrap_or(gone).trim();
    if base.is_empty() {
        return None;
    }
    let lower = base.to_lowercase();
    groups
        .iter()
        .find(|g| g.to_lowercase() == lower)
        .or_else(|| groups.iter().find(|g| g.to_lowercase().starts_with(&lower)))
        .cloned()
}

fn is_builtin(name: &str, proxy: Option<&mihomo_api::model::Proxy>) -> bool {
    BUILTIN_NAMES.contains(&name)
        || proxy.is_some_and(|px| BUILTIN_TYPES.contains(&px.kind.as_str()))
}

fn collect_leaf_nodes(
    p: &Proxies,
    name: &str,
    depth: u8,
    seen_groups: &mut BTreeSet<String>,
    out: &mut BTreeSet<String>,
) {
    if depth == 0 {
        return;
    }
    let Some(px) = p.proxies.get(name) else {
        if !is_builtin(name, None) {
            out.insert(name.to_owned());
        }
        return;
    };
    if is_builtin(name, Some(px)) {
        return;
    }
    if px.is_group() {
        if !seen_groups.insert(name.to_owned()) {
            return;
        }
        for member in px.all.iter().flatten() {
            collect_leaf_nodes(p, member, depth - 1, seen_groups, out);
        }
    } else {
        out.insert(name.to_owned());
    }
}

fn leaf_nodes(p: &Proxies, group: &str) -> Vec<String> {
    let mut seen_groups = BTreeSet::new();
    let mut leaves = BTreeSet::new();
    collect_leaf_nodes(p, group, 8, &mut seen_groups, &mut leaves);
    leaves.into_iter().collect()
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct DeadGroup {
    name: String,
    nodes: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct DeadSnapshot {
    total_nodes: usize,
    tested_nodes: usize,
    dead_nodes: usize,
    live_groups: usize,
    ignored_dead_groups: usize,
    groups: Vec<DeadGroup>,
}

impl DeadSnapshot {
    /// True when every tested proxy node across the profile failed, and either
    /// every node was tested or no user-facing group has a working node left.
    fn all_nodes_dead(&self) -> bool {
        self.tested_nodes > 0
            && self.dead_nodes == self.tested_nodes
            && (self.dead_nodes == self.total_nodes || self.live_groups == 0)
    }

    fn names(&self) -> BTreeSet<String> {
        self.groups.iter().map(|g| g.name.clone()).collect()
    }

    /// Unique dead leaf nodes across `target_groups` (or all dead nodes on a global outage).
    fn nodes_to_confirm(&self, target_groups: &BTreeSet<String>) -> Vec<String> {
        let mut nodes = BTreeSet::new();
        for g in &self.groups {
            if self.all_nodes_dead() || target_groups.contains(&g.name) {
                nodes.extend(g.nodes.iter().cloned());
            }
        }
        nodes.into_iter().collect()
    }
}

/// Inspect all proxy groups and leaf nodes for failures.
/// Skips `GLOBAL`, hidden groups, and non-strict `AUTO-*` per-host groups.
fn dead_snapshot(p: &Proxies, strict: &[String]) -> DeadSnapshot {
    let mut total_nodes = 0usize;
    let mut tested_nodes = 0usize;
    let mut dead_nodes = 0usize;
    for (name, px) in &p.proxies {
        if px.is_group() || is_builtin(name, Some(px)) {
            continue;
        }
        total_nodes += 1;
        if let Some(d) = px.last_delay() {
            tested_nodes += 1;
            if d == 0 {
                dead_nodes += 1;
            }
        }
    }

    let mut groups = Vec::new();
    let mut live_groups = 0usize;
    let mut ignored_dead_groups = 0usize;
    for g in crate::methods::groups(p) {
        if g.name == "GLOBAL" {
            continue;
        }
        let is_strict = strict.iter().any(|s| s == &g.name);
        let is_hidden = p.proxies.get(&g.name).and_then(|px| px.hidden) == Some(true);
        let is_auto = g.name.starts_with("AUTO-");
        let leaves = leaf_nodes(p, &g.name);
        if leaves.is_empty() {
            continue;
        }
        // Never tested is unknown, not dead.
        let dead = leaves
            .iter()
            .all(|n| p.proxies.get(n).and_then(|x| x.last_delay()) == Some(0));
        if dead {
            if !is_strict && (is_hidden || is_auto) {
                ignored_dead_groups += 1;
            } else {
                groups.push(DeadGroup { name: g.name, nodes: leaves });
            }
        } else if is_strict || (!is_hidden && !is_auto) {
            live_groups += 1;
        }
    }

    DeadSnapshot {
        total_nodes,
        tested_nodes,
        dead_nodes,
        live_groups,
        ignored_dead_groups,
        groups,
    }
}

/// Groups whose every node failed its latest health check.
#[cfg(test)]
fn dead_groups(p: &Proxies) -> Vec<(String, usize)> {
    dead_snapshot(p, &[])
        .groups
        .into_iter()
        .map(|g| (g.name, g.nodes.len()))
        .collect()
}

#[derive(Debug, Clone)]
struct GroupUsage {
    name: String,
    nodes: usize,
    rules: usize,
    connections: usize,
    strict: bool,
    hosts: Vec<Value>,
}

#[derive(Debug, Clone)]
struct OutageAlert {
    at: i64,
    all_nodes: bool,
    single_group: Option<String>,
    alerted_groups: BTreeSet<String>,
    strict: Vec<String>,
}

#[derive(Debug, Clone, PartialEq)]
struct PendingNotice {
    key: String,
    kind: &'static str,
    urgency: &'static str,
    data: Value,
}

#[derive(Debug, Default)]
struct GroupMonitor {
    primed: bool,
    known_dead: BTreeSet<String>,
    outage_alert: Option<OutageAlert>,
    last_outage_alert_at: Option<i64>,
    strict_alerted: HashMap<String, i64>,
    last_strict_alert_at: HashMap<String, i64>,
    offline_until: i64,
}

impl GroupMonitor {
    /// Handle the start of a tick: baseline on first run, emit recovery notices
    /// for groups that came back, and return newly dead group names that need
    /// confirmation before alerting.
    fn begin_tick(&mut self, snap: &DeadSnapshot, p: &Proxies, now: i64) -> (Vec<PendingNotice>, BTreeSet<String>) {
        let names = snap.names();
        if !self.primed {
            self.primed = true;
            self.known_dead = names;
            return (Vec::new(), BTreeSet::new());
        }

        let mut actions = Vec::new();

        // Recoveries for individual strict groups.
        let recovered_strict: Vec<String> = self
            .strict_alerted
            .keys()
            .filter(|g| !names.contains(*g))
            .cloned()
            .collect();
        for gone in recovered_strict {
            if let Some(at) = self.strict_alerted.remove(&gone) {
                let node = p.proxies.get(&gone).and_then(|g| g.now.clone());
                let delay = node
                    .as_deref()
                    .and_then(|n| p.proxies.get(n))
                    .and_then(|n| n.last_delay());
                actions.push(PendingNotice {
                    key: format!("group:{gone}"),
                    kind: "strict_up",
                    urgency: "low",
                    data: json!({
                        "group": gone,
                        "down_ms": (now - at).max(0),
                        "node": node,
                        "delay": delay,
                    }),
                });
            }
        }

        // Recovery for the collapsed non-strict / global outage card.
        if let Some(oa) = &self.outage_alert
            && oa.alerted_groups.is_disjoint(&names)
        {
            let oa = self.outage_alert.take().unwrap();
            let down_ms = (now - oa.at).max(0);
            if let Some(group) = oa.single_group {
                actions.push(PendingNotice {
                    key: "groups:down".into(),
                    kind: "group_alive",
                    urgency: "low",
                    data: json!({ "group": group, "down_ms": down_ms }),
                });
            } else {
                actions.push(PendingNotice {
                    key: "groups:down".into(),
                    kind: "groups_alive",
                    urgency: "low",
                    data: json!({
                        "count": oa.alerted_groups.len(),
                        "all_nodes": oa.all_nodes,
                        "down_ms": down_ms,
                        "strict": oa.strict,
                    }),
                });
            }
        }

        // Drop groups that recovered from `known_dead`.
        self.known_dead.retain(|g| names.contains(g));

        if now < self.offline_until {
            return (actions, BTreeSet::new());
        }

        let fresh: BTreeSet<String> = names
            .iter()
            .filter(|n| !self.known_dead.contains(*n))
            .cloned()
            .collect();
        (actions, fresh)
    }

    fn mark_offline(&mut self, now: i64) {
        self.offline_until = now + OFFLINE_RECHECK_MS;
    }

    /// Turn a post-reprobe snapshot and group usage stats into at most one
    /// collapsed non-strict/global outage alert plus any standalone strict alerts.
    fn finish_confirmed(
        &mut self,
        snap: &DeadSnapshot,
        usage: &[GroupUsage],
        now: i64,
    ) -> Vec<PendingNotice> {
        let names = snap.names();
        let fresh: BTreeSet<String> = names
            .iter()
            .filter(|n| !self.known_dead.contains(*n))
            .cloned()
            .collect();
        self.known_dead = names;

        if fresh.is_empty() {
            return Vec::new();
        }

        let mut actions = Vec::new();

        // Branch A: Every tested proxy node in the profile is dead (with internet up).
        // Collapse everything (including strict groups) into ONE single card.
        if snap.all_nodes_dead() {
            let mut sorted: Vec<&GroupUsage> = usage.iter().collect();
            sorted.sort_by(|a, b| {
                b.strict
                    .cmp(&a.strict)
                    .then_with(|| b.connections.cmp(&a.connections))
                    .then_with(|| b.rules.cmp(&a.rules))
                    .then_with(|| a.name.cmp(&b.name))
            });
            let strict_names: Vec<String> = sorted
                .iter()
                .filter(|g| g.strict)
                .map(|g| g.name.clone())
                .collect();
            let total_conns: usize = sorted.iter().map(|g| g.connections).sum();
            let cooled = self
                .last_outage_alert_at
                .is_none_or(|t| now - t >= GROUP_ALERT_COOLDOWN_MS);
            let escalating = self.outage_alert.as_ref().is_some_and(|oa| !oa.all_nodes);

            if (self.outage_alert.is_none() && cooled) || escalating {
                let items: Vec<Value> = sorted
                    .iter()
                    .take(MAX_GROUPS_IN_NOTICE)
                    .map(|g| {
                        json!({
                            "name": g.name,
                            "nodes": g.nodes,
                            "rules": g.rules,
                            "connections": g.connections,
                            "strict": g.strict,
                            "hosts": g.hosts,
                        })
                    })
                    .collect();
                let urgency = if !strict_names.is_empty() { "critical" } else { "normal" };
                actions.push(PendingNotice {
                    key: "groups:down".into(),
                    kind: "dead_groups",
                    urgency,
                    data: json!({
                        "all_nodes": true,
                        "dead_nodes": snap.dead_nodes,
                        "total_nodes": snap.total_nodes,
                        "groups": items,
                        "total_groups": sorted.len(),
                        "strict": strict_names,
                        "connections": total_conns,
                        "ignored_groups": snap.ignored_dead_groups,
                    }),
                });
                self.outage_alert = Some(OutageAlert {
                    at: now,
                    all_nodes: true,
                    single_group: None,
                    alerted_groups: sorted.iter().map(|g| g.name.clone()).collect(),
                    strict: strict_names,
                });
                self.last_outage_alert_at = Some(now);
            }
            return actions;
        }

        // Branch B: Partial outage — some nodes are alive, some groups failed.
        for g in usage.iter().filter(|g| g.strict && fresh.contains(&g.name)) {
            let cooled = self
                .last_strict_alert_at
                .get(&g.name)
                .is_none_or(|t| now - t >= GROUP_ALERT_COOLDOWN_MS);
            if !self.strict_alerted.contains_key(&g.name) && cooled {
                actions.push(PendingNotice {
                    key: format!("group:{}", g.name),
                    kind: "strict_down",
                    urgency: "critical",
                    data: json!({
                        "group": g.name,
                        "nodes": g.nodes,
                        "hosts": g.hosts,
                    }),
                });
                self.strict_alerted.insert(g.name.clone(), now);
                self.last_strict_alert_at.insert(g.name.clone(), now);
            }
        }

        // Non-strict groups: only alert about groups with active connections or recent failures.
        let mut active: Vec<&GroupUsage> = usage
            .iter()
            .filter(|g| !g.strict && (g.connections > 0 || !g.hosts.is_empty()))
            .collect();
        let has_fresh_active = active.iter().any(|g| fresh.contains(&g.name));
        let cooled = self
            .last_outage_alert_at
            .is_none_or(|t| now - t >= GROUP_ALERT_COOLDOWN_MS);

        if has_fresh_active && self.outage_alert.is_none() && cooled {
            active.sort_by(|a, b| {
                b.connections
                    .cmp(&a.connections)
                    .then_with(|| b.hosts.len().cmp(&a.hosts.len()))
                    .then_with(|| b.rules.cmp(&a.rules))
                    .then_with(|| a.name.cmp(&b.name))
            });
            if active.len() == 1 {
                let g = active[0];
                actions.push(PendingNotice {
                    key: "groups:down".into(),
                    kind: "dead_group",
                    urgency: "normal",
                    data: json!({
                        "group": g.name,
                        "nodes": g.nodes,
                        "rules": g.rules,
                        "connections": g.connections,
                    }),
                });
                self.outage_alert = Some(OutageAlert {
                    at: now,
                    all_nodes: false,
                    single_group: Some(g.name.clone()),
                    alerted_groups: [g.name.clone()].into_iter().collect(),
                    strict: Vec::new(),
                });
            } else {
                let total_conns: usize = active.iter().map(|g| g.connections).sum();
                let items: Vec<Value> = active
                    .iter()
                    .take(MAX_GROUPS_IN_NOTICE)
                    .map(|g| {
                        json!({
                            "name": g.name,
                            "nodes": g.nodes,
                            "rules": g.rules,
                            "connections": g.connections,
                            "strict": false,
                            "hosts": g.hosts,
                        })
                    })
                    .collect();
                actions.push(PendingNotice {
                    key: "groups:down".into(),
                    kind: "dead_groups",
                    urgency: "normal",
                    data: json!({
                        "all_nodes": false,
                        "dead_nodes": snap.dead_nodes,
                        "total_nodes": snap.total_nodes,
                        "groups": items,
                        "total_groups": active.len(),
                        "strict": [],
                        "connections": total_conns,
                        "ignored_groups": snap.ignored_dead_groups,
                    }),
                });
                self.outage_alert = Some(OutageAlert {
                    at: now,
                    all_nodes: false,
                    single_group: None,
                    alerted_groups: active.iter().map(|g| g.name.clone()).collect(),
                    strict: Vec::new(),
                });
            }
            self.last_outage_alert_at = Some(now);
        }

        actions
    }
}

async fn confirm_dead_nodes(state: &State, nodes: Vec<String>) {
    stream::iter(nodes)
        .for_each_concurrent(CONFIRM_CONCURRENCY, |node| async move {
            let _ = state
                .core
                .proxy_delay(
                    &node,
                    crate::methods::DEFAULT_TEST_URL,
                    crate::methods::DEFAULT_TEST_TIMEOUT_MS,
                )
                .await;
        })
        .await;
}

/// True when at least one lightweight endpoint responds over DIRECT.
/// Prevents blaming proxy groups when the router/ISP has lost internet.
async fn direct_online(state: &State) -> bool {
    let probes = DIRECT_PROBES.iter().map(|url| {
        state
            .core
            .proxy_delay("DIRECT", url, DIRECT_CHECK_TIMEOUT_MS)
    });
    join_all(probes)
        .await
        .into_iter()
        .any(|r| r.is_ok_and(|d| d.delay > 0))
}

async fn collect_usage(state: &State, snap: &DeadSnapshot, strict: &[String]) -> Vec<GroupUsage> {
    // Prefer mihomo's active rules (profile + user rules); fall back to user rules.
    let rule_targets: Vec<String> = match state.core.rules().await {
        Ok(r) => r.rules.into_iter().map(|rule| rule.proxy).collect(),
        Err(_) => state
            .config
            .rules()
            .await
            .map(|(r, _)| {
                r.into_iter()
                    .filter(|s| s.rule.enabled)
                    .map(|s| s.rule.target)
                    .collect()
            })
            .unwrap_or_default(),
    };
    let conns = state
        .core
        .connections()
        .await
        .map(|c| c.connections)
        .unwrap_or_default();

    snap.groups
        .iter()
        .map(|g| {
            let n_rules = rule_targets.iter().filter(|t| *t == &g.name).count();
            let n_conns = conns
                .iter()
                .filter(|c| c.chains.iter().any(|x| x == &g.name))
                .count();
            GroupUsage {
                name: g.name.clone(),
                nodes: g.nodes.len(),
                rules: n_rules,
                connections: n_conns,
                strict: strict.iter().any(|s| s == &g.name),
                hosts: failing_hosts(state, &g.name),
            }
        })
        .collect()
}

pub async fn watch_groups(state: Arc<State>) {
    let mut monitor = GroupMonitor::default();
    let mut tick = tokio::time::interval(GROUPS_EVERY);
    loop {
        tick.tick().await;
        // Health checks run while offline fail everywhere; wait for fresh ones.
        if !state.core_running() || state.network_quiet() {
            continue;
        }
        let Ok(p) = state.core.proxies().await else {
            continue;
        };
        let strict = state.autofix.lock().unwrap().settings.strict_groups.clone();
        let snap = dead_snapshot(&p, &strict);
        let now = crate::problems::now_ms();
        let (recoveries, fresh) = monitor.begin_tick(&snap, &p, now);
        for n in recoveries {
            state.notify(&n.key, n.kind, n.urgency, n.data);
        }
        if fresh.is_empty() {
            continue;
        }

        // Actively re-probe the failing leaf nodes once before alerting so a
        // transient hiccup or stale post-sleep probe never spams the user.
        let to_confirm = snap.nodes_to_confirm(&fresh);
        confirm_dead_nodes(&state, to_confirm).await;
        if !state.core_running() || state.network_quiet() {
            continue;
        }
        let Ok(p2) = state.core.proxies().await else {
            continue;
        };
        let confirmed = dead_snapshot(&p2, &strict);
        let now = crate::problems::now_ms();

        if confirmed.all_nodes_dead() && !direct_online(&state).await {
            tracing::debug!("all proxy nodes failed and DIRECT is offline; suppressing alerts");
            monitor.mark_offline(now);
            continue;
        }

        let usage = collect_usage(&state, &confirmed, &strict).await;
        for n in monitor.finish_confirmed(&confirmed, &usage, now) {
            state.notify(&n.key, n.kind, n.urgency, n.data);
        }
    }
}

/// Alert once per 24h when a remote subscription approaches quota (<10% left)
/// or expiry (<= 3 days), or immediately when crossing into exhausted/expired.
pub const SUB_WARN_DAYS: u64 = 3;
const SUB_ALERT_COOLDOWN_MS: i64 = 24 * 3_600_000;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SubAlert {
    Quota { id: String, name: String, used: u64, total: u64, percent: u64, exhausted: bool },
    Expiry { id: String, name: String, expire: u64, days_left: u64, expired: bool },
}

pub fn subscription_alerts(profiles: &[omm_config::profiles::Profile], now_secs: u64) -> Vec<SubAlert> {
    let mut out = Vec::new();
    for p in profiles.iter().filter(|p| p.is_remote() && !p.draft) {
        let Some(u) = p.usage else { continue };
        if u.total > 0 {
            let used = u.upload.saturating_add(u.download);
            let exhausted = used >= u.total;
            let percent = ((u128::from(used) * 100) / u128::from(u.total)).min(100) as u64;
            if exhausted || u128::from(used) * 10 >= u128::from(u.total) * 9 {
                out.push(SubAlert::Quota { id: p.id.clone(), name: p.name.clone(), used, total: u.total, percent, exhausted });
            }
        }
        if let Some(expire) = u.expire.filter(|&e| e > 0) {
            let expired = expire <= now_secs;
            let left_secs = expire.saturating_sub(now_secs);
            if expired || left_secs <= SUB_WARN_DAYS * 86_400 {
                let days_left = if expired { 0 } else { left_secs.div_ceil(86_400) };
                out.push(SubAlert::Expiry { id: p.id.clone(), name: p.name.clone(), expire, days_left, expired });
            }
        }
    }
    out
}

pub async fn check_subscriptions(state: &State) {
    let profiles = state.config.profiles_snapshot().await;
    let now_secs = omm_config::profiles::now();
    let now_ms = crate::problems::now_ms();
    for alert in subscription_alerts(&profiles, now_secs) {
        match alert {
            SubAlert::Quota { id, name, used, total, percent, exhausted } => {
                let key = format!("sub_quota:{id}");
                let recent = state.notice(&key).is_some_and(|n| {
                    now_ms - n.at < SUB_ALERT_COOLDOWN_MS && n.data["exhausted"].as_bool() == Some(exhausted)
                });
                if !recent {
                    let urgency = if exhausted { "critical" } else { "normal" };
                    state.notify(&key, "subscription_quota", urgency, json!({
                        "id": id, "name": name, "used": used, "total": total, "percent": percent, "exhausted": exhausted
                    }));
                }
            }
            SubAlert::Expiry { id, name, expire, days_left, expired } => {
                let key = format!("sub_expiry:{id}");
                let recent = state.notice(&key).is_some_and(|n| {
                    now_ms - n.at < SUB_ALERT_COOLDOWN_MS && n.data["expired"].as_bool() == Some(expired)
                });
                if !recent {
                    let urgency = if expired { "critical" } else { "normal" };
                    state.notify(&key, "subscription_expiry", urgency, json!({
                        "id": id, "name": name, "expire": expire, "days_left": days_left, "expired": expired
                    }));
                }
            }
        }
    }
}

/// Hosts failing through `group` in the last half hour, busiest first.
fn failing_hosts(state: &State, group: &str) -> Vec<serde_json::Value> {
    let since = crate::problems::now_ms() - 30 * 60_000;
    let c = state.problems.lock().unwrap();
    let q = omm_problems::Query {
        target: Some(group.to_owned()),
        since: Some(since),
        ..Default::default()
    };
    let mut items: Vec<_> = c.list(&q).into_iter().map(|v| v.problem.clone()).collect();
    items.sort_by_key(|p| std::cmp::Reverse(p.count));
    items
        .iter()
        .take(8)
        .map(|p| json!({ "host": p.host, "count": p.count, "app": p.apps.iter().max_by_key(|(_, n)| **n).map(|(a, _)| a.clone()) }))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn replacement_groups() {
        let groups = vec!["DIRECT".to_owned(), "TELEGRAM".to_owned(), "AI".to_owned(), "Streaming EU".to_owned()];
        assert_eq!(replacement("TELEGRAM[DE]", &groups).as_deref(), Some("TELEGRAM"));
        assert_eq!(replacement("streaming", &groups).as_deref(), Some("Streaming EU"));
        assert_eq!(replacement("GONE", &groups), None);
    }

    #[test]
    fn only_fully_failed_groups_are_dead() {
        let p: mihomo_api::model::Proxies = serde_json::from_value(json!({ "proxies": {
            "AI": { "name": "AI", "type": "Selector", "all": ["a", "b"] },
            "FAST": { "name": "FAST", "type": "URLTest", "all": ["a", "c"] },
            "NEW": { "name": "NEW", "type": "Selector", "all": ["d"] },
            "a": { "name": "a", "type": "Vless", "history": [{ "delay": 0 }] },
            "b": { "name": "b", "type": "Vless", "history": [{ "delay": 0 }] },
            "c": { "name": "c", "type": "Vless", "history": [{ "delay": 120 }] },
            "d": { "name": "d", "type": "Vless" }
        }}))
        .unwrap();
        assert_eq!(dead_groups(&p), vec![("AI".to_owned(), 2)]);
    }

    #[test]
    fn skips_auto_and_hidden_and_resolves_nested_groups() {
        let p: Proxies = serde_json::from_value(json!({ "proxies": {
            "PROXY": { "name": "PROXY", "type": "Selector", "all": ["SUB"] },
            "SUB": { "name": "SUB", "type": "URLTest", "all": ["a", "b"], "hidden": true },
            "AUTO-wttr-in": { "name": "AUTO-wttr-in", "type": "URLTest", "all": ["a", "b"] },
            "AUTO-strict": { "name": "AUTO-strict", "type": "URLTest", "all": ["a", "b"] },
            "a": { "name": "a", "type": "Vless", "history": [{ "delay": 0 }] },
            "b": { "name": "b", "type": "Vless", "history": [{ "delay": 0 }] }
        }}))
        .unwrap();
        let snap = dead_snapshot(&p, &["AUTO-strict".to_owned()]);
        let names: Vec<&str> = snap.groups.iter().map(|g| g.name.as_str()).collect();
        assert_eq!(names, vec!["AUTO-strict", "PROXY"]);
        assert_eq!(snap.ignored_dead_groups, 2, "hidden SUB and non-strict AUTO-wttr-in ignored");
        assert!(snap.all_nodes_dead());
        assert_eq!(snap.groups[1].nodes, vec!["a", "b"]);
    }

    #[test]
    fn all_nodes_dead_collapses_into_one_card_and_recovers_once() {
        let alive_p: Proxies = serde_json::from_value(json!({ "proxies": {
            "AI": { "name": "AI", "type": "Selector", "all": ["n1"] },
            "PROXY": { "name": "PROXY", "type": "Selector", "all": ["n2", "n3"] },
            "YOUTUBE": { "name": "YOUTUBE", "type": "Selector", "all": ["n2", "n3"] },
            "AUTO-wttr-in": { "name": "AUTO-wttr-in", "type": "URLTest", "all": ["n2", "n3"] },
            "n1": { "name": "n1", "type": "Vless", "history": [{ "delay": 50 }] },
            "n2": { "name": "n2", "type": "Vless", "history": [{ "delay": 60 }] },
            "n3": { "name": "n3", "type": "Vless", "history": [{ "delay": 70 }] }
        }}))
        .unwrap();
        let dead_p: Proxies = serde_json::from_value(json!({ "proxies": {
            "AI": { "name": "AI", "type": "Selector", "all": ["n1"] },
            "PROXY": { "name": "PROXY", "type": "Selector", "all": ["n2", "n3"] },
            "YOUTUBE": { "name": "YOUTUBE", "type": "Selector", "all": ["n2", "n3"] },
            "AUTO-wttr-in": { "name": "AUTO-wttr-in", "type": "URLTest", "all": ["n2", "n3"] },
            "n1": { "name": "n1", "type": "Vless", "history": [{ "delay": 0 }] },
            "n2": { "name": "n2", "type": "Vless", "history": [{ "delay": 0 }] },
            "n3": { "name": "n3", "type": "Vless", "history": [{ "delay": 0 }] }
        }}))
        .unwrap();
        let strict = vec!["AI".to_owned()];
        let mut m = GroupMonitor::default();
        // Prime on healthy state.
        let (rec, fresh) = m.begin_tick(&dead_snapshot(&alive_p, &strict), &alive_p, 1_000);
        assert!(rec.is_empty() && fresh.is_empty());

        // Total outage: all 3 nodes die.
        let snap = dead_snapshot(&dead_p, &strict);
        let (rec, fresh) = m.begin_tick(&snap, &dead_p, 61_000);
        assert!(rec.is_empty());
        assert_eq!(fresh.len(), 3);
        let usage = vec![
            GroupUsage { name: "AI".into(), nodes: 1, rules: 1, connections: 0, strict: true, hosts: vec![] },
            GroupUsage { name: "PROXY".into(), nodes: 2, rules: 10, connections: 20, strict: false, hosts: vec![] },
            GroupUsage { name: "YOUTUBE".into(), nodes: 2, rules: 2, connections: 11, strict: false, hosts: vec![] },
        ];
        let alerts = m.finish_confirmed(&snap, &usage, 62_000);
        assert_eq!(alerts.len(), 1, "must collapse all groups + strict into 1 card");
        assert_eq!(alerts[0].key, "groups:down");
        assert_eq!(alerts[0].kind, "dead_groups");
        assert_eq!(alerts[0].urgency, "critical");
        assert_eq!(alerts[0].data["all_nodes"], json!(true));
        assert_eq!(alerts[0].data["strict"], json!(["AI"]));
        assert_eq!(alerts[0].data["ignored_groups"], json!(1));

        // Recovery: single groups_alive card replaces groups:down.
        let (rec, fresh) = m.begin_tick(&dead_snapshot(&alive_p, &strict), &alive_p, 182_000);
        assert!(fresh.is_empty());
        assert_eq!(rec.len(), 1);
        assert_eq!(rec[0].key, "groups:down");
        assert_eq!(rec[0].kind, "groups_alive");
        assert_eq!(rec[0].data["all_nodes"], json!(true));
    }

    #[test]
    fn partial_outage_skips_idle_groups_and_flaps_within_cooldown() {
        let alive_p: Proxies = serde_json::from_value(json!({ "proxies": {
            "OK": { "name": "OK", "type": "Selector", "all": ["live"] },
            "TikTok": { "name": "TikTok", "type": "Selector", "all": ["dead"] },
            "PROXY": { "name": "PROXY", "type": "Selector", "all": ["dead"] },
            "YOUTUBE": { "name": "YOUTUBE", "type": "Selector", "all": ["dead"] },
            "live": { "name": "live", "type": "Vless", "history": [{ "delay": 50 }] },
            "dead": { "name": "dead", "type": "Vless", "history": [{ "delay": 60 }] }
        }}))
        .unwrap();
        let partial_p: Proxies = serde_json::from_value(json!({ "proxies": {
            "OK": { "name": "OK", "type": "Selector", "all": ["live"] },
            "TikTok": { "name": "TikTok", "type": "Selector", "all": ["dead"] },
            "PROXY": { "name": "PROXY", "type": "Selector", "all": ["dead"] },
            "YOUTUBE": { "name": "YOUTUBE", "type": "Selector", "all": ["dead"] },
            "live": { "name": "live", "type": "Vless", "history": [{ "delay": 50 }] },
            "dead": { "name": "dead", "type": "Vless", "history": [{ "delay": 0 }] }
        }}))
        .unwrap();
        let mut m = GroupMonitor::default();
        m.begin_tick(&dead_snapshot(&alive_p, &[]), &alive_p, 0);

        // Idle groups only -> zero notifications.
        let snap = dead_snapshot(&partial_p, &[]);
        assert!(!snap.all_nodes_dead());
        m.begin_tick(&snap, &partial_p, 60_000);
        let idle = vec![
            GroupUsage { name: "TikTok".into(), nodes: 1, rules: 0, connections: 0, strict: false, hosts: vec![] },
            GroupUsage { name: "PROXY".into(), nodes: 1, rules: 1, connections: 0, strict: false, hosts: vec![] },
            GroupUsage { name: "YOUTUBE".into(), nodes: 1, rules: 1, connections: 0, strict: false, hosts: vec![] },
        ];
        assert!(m.finish_confirmed(&snap, &idle, 61_000).is_empty(), "idle non-strict groups stay quiet");

        // Recover, then drop with 2 active groups -> 1 collapsed dead_groups card.
        m.begin_tick(&dead_snapshot(&alive_p, &[]), &alive_p, 120_000);
        m.begin_tick(&snap, &partial_p, 180_000);
        let active = vec![
            GroupUsage { name: "TikTok".into(), nodes: 1, rules: 0, connections: 0, strict: false, hosts: vec![] },
            GroupUsage { name: "PROXY".into(), nodes: 1, rules: 1, connections: 5, strict: false, hosts: vec![] },
            GroupUsage { name: "YOUTUBE".into(), nodes: 1, rules: 1, connections: 3, strict: false, hosts: vec![] },
        ];
        let alerts = m.finish_confirmed(&snap, &active, 181_000);
        assert_eq!(alerts.len(), 1);
        assert_eq!(alerts[0].kind, "dead_groups");
        assert_eq!(alerts[0].data["total_groups"], json!(2));

        // Flap back up and down within 15-min cooldown -> suppressed.
        let (rec, _) = m.begin_tick(&dead_snapshot(&alive_p, &[]), &alive_p, 240_000);
        assert_eq!(rec.len(), 1);
        m.begin_tick(&snap, &partial_p, 300_000);
        assert!(m.finish_confirmed(&snap, &active, 301_000).is_empty(), "cooldown suppresses flap");

        // After cooldown elapses -> alerts again.
        m.begin_tick(&dead_snapshot(&alive_p, &[]), &alive_p, 360_000);
        m.begin_tick(&snap, &partial_p, 181_000 + GROUP_ALERT_COOLDOWN_MS);
        let again = m.finish_confirmed(&snap, &active, 181_000 + GROUP_ALERT_COOLDOWN_MS);
        assert_eq!(again.len(), 1);
    }

    #[test]
    fn subscription_quota_and_expiry_alerts() {
        use omm_config::profiles::{Profile, Source, Usage};
        let now = 1_800_000_000;
        let mk = |id: &str, remote: bool, draft: bool, usage: Option<Usage>| Profile {
            id: id.into(),
            name: id.into(),
            source: if remote { Source::Remote { url: "https://example.test/sub".into(), user_agent: None } } else { Source::Local },
            updated: Some(now),
            interval_hours: None,
            usage,
            etag: None,
            last_error: None,
            draft,
        };
        let profiles = vec![
            // Healthy: 50% used, 10 days left → no alert.
            mk("ok", true, false, Some(Usage { upload: 25, download: 25, total: 100, expire: Some(now + 10 * 86_400) })),
            // Unlimited (total=0), no expiry → no alert.
            mk("unlim", true, false, Some(Usage { upload: 999, download: 999, total: 0, expire: None })),
            // Draft remote ignored.
            mk("draft", true, true, Some(Usage { upload: 100, download: 0, total: 100, expire: Some(now - 10) })),
            // Local profile ignored.
            mk("local", false, false, Some(Usage { upload: 100, download: 0, total: 100, expire: Some(now - 10) })),
            // Low quota (92% used) + expiring in 2 days.
            mk("warn", true, false, Some(Usage { upload: 40, download: 52, total: 100, expire: Some(now + 2 * 86_400 - 100) })),
            // Exhausted (>100%) + already expired.
            mk("done", true, false, Some(Usage { upload: 60, download: 55, total: 100, expire: Some(now - 1) })),
        ];
        let alerts = subscription_alerts(&profiles, now);
        assert_eq!(alerts, vec![
            SubAlert::Quota { id: "warn".into(), name: "warn".into(), used: 92, total: 100, percent: 92, exhausted: false },
            SubAlert::Expiry { id: "warn".into(), name: "warn".into(), expire: now + 2 * 86_400 - 100, days_left: 2, expired: false },
            SubAlert::Quota { id: "done".into(), name: "done".into(), used: 115, total: 100, percent: 100, exhausted: true },
            SubAlert::Expiry { id: "done".into(), name: "done".into(), expire: now - 1, days_left: 0, expired: true },
        ]);
    }
}
