//! Checking a route before a rule is saved, and moving live connections
//! onto a new rule afterwards.

use std::net::IpAddr;
use std::time::{Duration, Instant};

use futures_util::future::join_all;
use mihomo_api::model::Rule as CoreRule;
use omm_config::rules::{Conn, MatchKind, UserRule};
use omm_proto::{ErrorCode, RpcError};
use serde::{Deserialize, Serialize};

use crate::state::State;

pub const CHECK_TIMEOUT_MS: u32 = 5000;
const EXIT_IP_TIMEOUT: Duration = Duration::from_secs(6);
const EXIT_IP_ENDPOINTS: &[&str] = &["https://api.ipify.org?format=text", "https://ifconfig.me/ip"];

#[derive(Debug, Clone, Serialize)]
pub struct Probe {
    pub url: String,
    /// The URL check may fail even when the service works: raw IPs (no
    /// matching certificate) and non-web ports.
    pub inconclusive: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Outcome {
    pub target: String,
    pub ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub delay: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// URL that exercises the real resource rather than a generic test page.
pub fn probe_for(host: &str, port: Option<u16>) -> Probe {
    let ip = host.parse::<IpAddr>().ok();
    let shown = match ip {
        Some(IpAddr::V6(_)) => format!("[{host}]"),
        _ => host.to_owned(),
    };
    let (url, odd_port) = match port {
        Some(80) => (format!("http://{shown}/"), false),
        None | Some(443) => (format!("https://{shown}/"), false),
        Some(p) => (format!("https://{shown}:{p}/"), true),
    };
    Probe { url, inconclusive: ip.is_some() || odd_port }
}

/// Measure every target in parallel through mihomo's delay API.
pub async fn check(state: &State, probe: &Probe, targets: &[String]) -> Vec<Outcome> {
    let runs = targets.iter().map(|t| async move {
        match state.core.proxy_delay(t, &probe.url, CHECK_TIMEOUT_MS).await {
            Ok(d) if d.delay > 0 => Outcome { target: t.clone(), ok: true, delay: Some(d.delay), error: None },
            Ok(_) => Outcome { target: t.clone(), ok: false, delay: None, error: Some("no response".into()) },
            Err(mihomo_api::Error::Status { status: 504, .. }) => Outcome { target: t.clone(), ok: false, delay: None, error: Some("timeout".into()) },
            Err(mihomo_api::Error::Status { message, .. }) => Outcome { target: t.clone(), ok: false, delay: None, error: Some(message) },
            Err(e) => Outcome { target: t.clone(), ok: false, delay: None, error: Some(e.to_string()) },
        }
    });
    join_all(runs).await
}

/// Close live connections the rule now covers, so apps reconnect through
/// the new route instead of keeping the old one until they idle out.
pub async fn close_matching(state: &State, rule: &UserRule) -> usize {
    let Ok(conns) = state.core.connections().await else { return 0 };
    let ids: Vec<String> = conns
        .connections
        .into_iter()
        .filter(|c| {
            let m = &c.metadata;
            let conn = crate::suggest::conn(m);
            rule.matches(&conn) == Some(true) || (!m.sniff_host.is_empty() && rule.matches(&omm_config::rules::Conn { host: &m.sniff_host, ..conn }) == Some(true))
        })
        .map(|c| c.id)
        .collect();
    let closes = ids.iter().map(|id| state.core.close_connection(id));
    join_all(closes).await.into_iter().filter(Result::is_ok).count()
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct ExplainQuery {
    pub host: String,
    pub ip: Option<String>,
    pub port: Option<u16>,
    pub process: Option<String>,
    pub process_path: Option<String>,
    pub network: Option<String>,
    pub uid: Option<u32>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct ExplainRule {
    pub index: usize,
    #[serde(rename = "type")]
    pub kind: String,
    pub payload: String,
    pub target: String,
    pub line: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct ExplainResult {
    pub mode: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub host: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ip: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub port: Option<u16>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub matched: Option<ExplainRule>,
    /// Preceding rules whose evaluation needs runtime data the daemon does not
    /// inspect locally (e.g. `RuleSet`, `GeoSite`, `GeoIP`, `IPASN`).
    pub unknown_before: Vec<ExplainRule>,
    pub total_rules: usize,
}

fn explain_rule(index: usize, r: &CoreRule) -> ExplainRule {
    let line = if r.payload.is_empty() {
        format!("{},{}", r.kind, r.proxy)
    } else {
        format!("{},{},{}", r.kind, r.payload, r.proxy)
    };
    ExplainRule { index, kind: r.kind.clone(), payload: r.payload.clone(), target: r.proxy.clone(), line }
}

fn normalize_explain_host(raw: &str, port: &mut Option<u16>) -> (String, Option<IpAddr>) {
    let s = raw.trim();
    if s.is_empty() {
        return (String::new(), None);
    }
    if let Ok(ip) = s.trim_matches(['[', ']']).parse::<IpAddr>() {
        return (String::new(), Some(ip));
    }
    if s.contains("://")
        && let Ok(url) = reqwest::Url::parse(s)
        && let Some(h) = url.host_str()
    {
        if port.is_none() {
            *port = url.port_or_known_default();
        }
        if let Ok(ip) = h.trim_matches(['[', ']']).parse::<IpAddr>() {
            return (String::new(), Some(ip));
        }
        return (h.trim_end_matches('.').to_ascii_lowercase(), None);
    }
    let head = s.split('/').next().unwrap_or(s);
    if let Some(rest) = head.strip_prefix('[')
        && let Some((addr, after)) = rest.split_once(']')
        && let Ok(ip) = addr.parse::<IpAddr>()
    {
        if port.is_none()
            && let Some(p) = after.strip_prefix(':').and_then(|p| p.parse::<u16>().ok())
        {
            *port = Some(p);
        }
        return (String::new(), Some(ip));
    }
    let host_part = if let Some((h, p)) = head.rsplit_once(':')
        && !h.contains(':')
        && let Ok(parsed) = p.parse::<u16>()
    {
        if port.is_none() {
            *port = Some(parsed);
        }
        h
    } else {
        head
    };
    if let Ok(ip) = host_part.parse::<IpAddr>() {
        return (String::new(), Some(ip));
    }
    (host_part.trim_end_matches('.').to_ascii_lowercase(), None)
}

/// Evaluate the core's merged runtime rules in order for a hypothetical connection.
pub fn explain(rules: &[CoreRule], mode: &str, query: &ExplainQuery) -> Result<ExplainResult, RpcError> {
    let mut port = query.port;
    let (host, host_ip) = normalize_explain_host(&query.host, &mut port);
    let ip = match query.ip.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        Some(raw) => Some(raw.trim_matches(['[', ']']).parse::<IpAddr>().map_err(|_| RpcError::new(ErrorCode::BadRequest, format!("invalid IP address: {raw}")))?),
        None => host_ip,
    };
    let process = query.process.as_deref().map(str::trim).unwrap_or("");
    let process_path = query.process_path.as_deref().map(str::trim).unwrap_or("");
    let network = query.network.as_deref().map(str::trim).unwrap_or("");
    if !network.is_empty() && !network.eq_ignore_ascii_case("tcp") && !network.eq_ignore_ascii_case("udp") {
        return Err(RpcError::new(ErrorCode::BadRequest, format!("network must be tcp or udp, got {network}")));
    }
    if host.is_empty() && ip.is_none() && port.is_none() && process.is_empty() && process_path.is_empty() && query.uid.is_none() {
        return Err(RpcError::new(ErrorCode::BadRequest, "provide a host, IP, port, process, or uid to explain"));
    }

    let conn = Conn {
        host: &host,
        ip,
        src_ip: None,
        dst_port: port,
        src_port: None,
        network,
        process,
        process_path,
        uid: query.uid,
    };

    let mut matched = None;
    let mut unknown_before = Vec::new();
    for (idx, r) in rules.iter().enumerate() {
        if r.extra.disabled {
            continue;
        }
        if r.kind.eq_ignore_ascii_case("Match") {
            matched = Some(explain_rule(idx, r));
            break;
        }
        let Some(kind) = MatchKind::from_core_type(&r.kind) else {
            unknown_before.push(explain_rule(idx, r));
            continue;
        };
        if r.payload.is_empty() {
            continue;
        }
        let value = match kind {
            MatchKind::Domain | MatchKind::DomainSuffix | MatchKind::DomainKeyword | MatchKind::DomainWildcard => {
                r.payload.trim().trim_end_matches('.').to_ascii_lowercase()
            }
            MatchKind::IpCidr | MatchKind::SrcIpCidr | MatchKind::IpSuffix => {
                r.payload.split(',').next().unwrap_or(&r.payload).trim().to_owned()
            }
            _ => r.payload.trim().to_owned(),
        };
        let rule = UserRule { id: 0, kind, value, target: r.proxy.clone(), enabled: true };
        match rule.matches(&conn) {
            Some(true) => {
                matched = Some(explain_rule(idx, r));
                break;
            }
            Some(false) => {}
            None => unknown_before.push(explain_rule(idx, r)),
        }
    }

    Ok(ExplainResult {
        mode: mode.to_owned(),
        host: (!host.is_empty()).then_some(host),
        ip: ip.map(|a| a.to_string()),
        port,
        matched,
        unknown_before,
        total_rules: rules.len(),
    })
}

#[derive(Debug, Clone, Serialize)]
pub struct ExitIp {
    pub ip: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub country: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub asn: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub org: Option<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub chain: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub rule: Option<String>,
    pub delay: u32,
    pub endpoint: String,
}

/// Probe the current outbound exit IP through the core's mixed port.
pub async fn exit_ip(state: &State) -> Result<ExitIp, RpcError> {
    let Some(proxy) = crate::config::proxy_of(state) else {
        return Err(RpcError::new(ErrorCode::CoreUnavailable, "core is not running or has no mixed-port"));
    };
    let client = reqwest::Proxy::all(&proxy)
        .and_then(|p| reqwest::Client::builder().no_proxy().proxy(p).timeout(EXIT_IP_TIMEOUT).redirect(reqwest::redirect::Policy::none()).build())
        .map_err(|e| RpcError::new(ErrorCode::Internal, e.to_string()))?;

    let mut last_err = String::from("exit IP lookup failed");
    for &url in EXIT_IP_ENDPOINTS {
        let host = reqwest::Url::parse(url).ok().and_then(|u| u.host_str().map(str::to_owned)).unwrap_or_default();
        let started = Instant::now();
        let resp = match client
            .get(url)
            .header(reqwest::header::ACCEPT, "text/plain")
            .header(reqwest::header::USER_AGENT, "curl/8.0")
            .send()
            .await
        {
            Ok(r) => r,
            Err(e) => {
                last_err = if e.is_timeout() { "timeout".into() } else { e.to_string() };
                continue;
            }
        };
        if !resp.status().is_success() {
            last_err = format!("HTTP {}", resp.status().as_u16());
            continue;
        }
        let mut chain = Vec::new();
        let mut rule = None;
        if let Ok(conns) = state.core.connections().await
            && let Some(c) = crate::sites::probe_connection(&conns.connections, &host)
        {
            chain = c.chains.iter().rev().cloned().collect();
            rule = crate::sites::rule_of(c);
        }
        let delay = u32::try_from(started.elapsed().as_millis()).unwrap_or(u32::MAX).max(1);
        let body = match resp.text().await {
            Ok(b) => b,
            Err(e) => {
                last_err = e.to_string();
                continue;
            }
        };
        let raw = body.trim();
        if raw.len() > 64 {
            last_err = "unexpected response body".into();
            continue;
        }
        let Ok(addr) = raw.parse::<IpAddr>() else {
            last_err = format!("invalid IP in response: {raw}");
            continue;
        };
        let ip = addr.to_string();
        let (asn, org, country) = state.traffic.lock().unwrap().lookup_geo(&ip);
        return Ok(ExitIp {
            ip,
            country: (!country.is_empty()).then_some(country),
            asn: (asn > 0).then_some(asn),
            org: (!org.is_empty()).then_some(org),
            chain,
            rule,
            delay,
            endpoint: url.to_owned(),
        });
    }
    Err(RpcError::new(ErrorCode::Core, last_err))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn probes() {
        let p = probe_for("api.anthropic.com", Some(443));
        assert_eq!((p.url.as_str(), p.inconclusive), ("https://api.anthropic.com/", false));
        assert_eq!(probe_for("example.org", Some(80)).url, "http://example.org/");
        let p = probe_for("149.154.167.51", Some(443));
        assert!(p.inconclusive);
        let p = probe_for("2001:db8::1", Some(8443));
        assert_eq!((p.url.as_str(), p.inconclusive), ("https://[2001:db8::1]:8443/", true));
        assert_eq!(probe_for("x.com", None).url, "https://x.com/");
    }

    fn core_rule(kind: &str, payload: &str, proxy: &str, disabled: bool) -> CoreRule {
        CoreRule {
            index: 0,
            kind: kind.into(),
            payload: payload.into(),
            proxy: proxy.into(),
            extra: mihomo_api::model::RuleExtra { disabled, hit_count: 0, miss_count: 0 },
        }
    }

    #[test]
    fn explain_respects_order_disabled_and_unknown_before() {
        let rules = vec![
            core_rule("Domain", "api.claude.ai", "DISABLED", true),
            core_rule("RuleSet", "openai", "AI", false),
            core_rule("GeoSite", "cn", "DIRECT", false),
            core_rule("DomainSuffix", "claude.ai", "PROXY", false),
            core_rule("Match", "", "DIRECT", false),
        ];
        let r = explain(&rules, "rule", &ExplainQuery { host: "https://api.claude.ai:443/v1".into(), ..Default::default() }).unwrap();
        assert_eq!(r.host.as_deref(), Some("api.claude.ai"));
        assert_eq!(r.port, Some(443));
        assert_eq!(r.matched.as_ref().map(|m| (m.index, m.target.as_str())), Some((3, "PROXY")));
        assert_eq!(r.unknown_before.len(), 2);
        assert_eq!(r.unknown_before[0].kind, "RuleSet");
        assert_eq!(r.unknown_before[1].kind, "GeoSite");

        let fallback = explain(&rules, "direct", &ExplainQuery { host: "example.org".into(), ..Default::default() }).unwrap();
        assert_eq!(fallback.mode, "direct");
        assert_eq!(fallback.matched.as_ref().map(|m| m.kind.as_str()), Some("Match"));

        let ip_rules = vec![
            core_rule("IPCIDR", "149.154.160.0/20,no-resolve", "TG", false),
            core_rule("Match", "", "DIRECT", false),
        ];
        let ip_hit = explain(&ip_rules, "rule", &ExplainQuery { host: "149.154.167.51".into(), ..Default::default() }).unwrap();
        assert_eq!(ip_hit.ip.as_deref(), Some("149.154.167.51"));
        assert_eq!(ip_hit.matched.as_ref().map(|m| m.target.as_str()), Some("TG"));

        // Rejects empty query and invalid IP / network.
        assert!(explain(&rules, "rule", &ExplainQuery::default()).is_err());
        assert!(explain(&rules, "rule", &ExplainQuery { ip: Some("not-an-ip".into()), ..Default::default() }).is_err());
        assert!(explain(&rules, "rule", &ExplainQuery { host: "a.com".into(), network: Some("icmp".into()), ..Default::default() }).is_err());
    }
}
