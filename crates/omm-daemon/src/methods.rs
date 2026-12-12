//! RPC method table.

use std::sync::Arc;

use mihomo_api::model::{Mode, Proxies};
use omm_config::rules::{MatchKind, UserRule};
use omm_proto::{ErrorCode, ProxyGroup, ProxyMember, RpcError};
use serde::Deserialize;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};

use crate::state::State;


/// URL used for latency tests unless the caller names one.
pub const DEFAULT_TEST_URL: &str = "https://www.gstatic.com/generate_204";
pub const DEFAULT_TEST_TIMEOUT_MS: u32 = 5000;

type Reply = Result<Value, RpcError>;

pub async fn dispatch(state: &Arc<State>, method: &str, params: Value) -> Reply {
    match method {
        "ping" => Ok(json!({ "pong": true })),
        "status" => to_value(state.status()),

        "proxy_providers.get" | "proxy_catalog.get" | "proxy_nodes.list" | "proxy_nodes.get" | "proxy_groups.list" | "proxy_groups.get" => {
            state.config.proxy_read(state, method, params).await
        }
        "proxy_providers.list" => {
            let r = state.core.proxy_providers().await.map_err(core_err)?;
            let items: Vec<Value> = r
                .providers
                .into_values()
                .filter(|p| p.vehicle_type != "Compatible")
                .map(|p| {
                    let alive = p.proxies.iter().filter(|n| n.last_delay().is_some_and(|d| d > 0)).count();
                    let failed = p.proxies.iter().filter(|n| n.last_delay() == Some(0)).count();
                    json!({
                        "name": p.name,
                        "vehicle": p.vehicle_type,
                        "updated_at": p.updated_at,
                        "test_url": p.test_url,
                        "count": p.proxies.len(),
                        "alive": alive,
                        "failed": failed,
                        "usage": p.subscription_info.map(|u| json!({
                            "upload": u.upload,
                            "download": u.download,
                            "total": u.total,
                            "expire": (u.expire > 0).then_some(u.expire),
                        })),
                    })
                })
                .collect();
            Ok(json!({ "items": items }))
        }
        "proxy_providers.refresh" => {
            #[derive(Deserialize)]
            struct P { name: String }
            let p: P = parse(params)?;
            state.core.update_proxy_provider(&p.name).await.map_err(core_err)?;
            Ok(json!({ "ok": true, "name": p.name }))
        }
        "proxy_providers.healthcheck" => {
            #[derive(Deserialize)]
            struct P { name: String }
            let p: P = parse(params)?;
            state.core.healthcheck_proxy_provider(&p.name).await.map_err(core_err)?;
            Ok(json!({ "ok": true, "name": p.name }))
        }
        "proxy_nodes.history" | "proxy_groups.history" => state.config.proxy_history(method, params).await,
        "proxy_config.convert" => {
            let definition = if let Some(text) = params.get("yaml").and_then(Value::as_str) {
                omm_config::yaml::parse_mapping(text, "editor")
                    .map_err(|_| RpcError::new(ErrorCode::BadRequest, "Invalid YAML; check syntax and anchors"))?
            } else {
                let value = params.get("definition").cloned()
                    .ok_or_else(|| RpcError::new(ErrorCode::BadRequest, "Supply definition or yaml"))?;
                serde_json::from_value::<omm_config::yaml::Mapping>(value)
                    .map_err(|_| RpcError::new(ErrorCode::BadRequest, "Expected a mapping"))?
            };
            let yaml = omm_config::yaml::to_string(&definition).map_err(crate::config::cfg_err)?;
            Ok(json!({ "yaml": yaml, "definition": definition }))
        }
        "proxy_import.preview" => {
            #[derive(Deserialize)]
            struct P { content: Option<String>, path: Option<std::path::PathBuf> }
            let p: P = parse(params)?;
            let content = match (p.content, p.path) {
                (Some(text), None) => text,
                (None, Some(path)) => {
                    let meta = std::fs::metadata(&path)
                        .map_err(|_| RpcError::new(ErrorCode::BadRequest, "Cannot open import file"))?;
                    if !meta.is_file() || meta.len() > 1024 * 1024 {
                        return Err(RpcError::new(ErrorCode::BadRequest, "Choose a file no larger than 1 MiB"));
                    }
                    std::fs::read_to_string(path)
                        .map_err(|_| RpcError::new(ErrorCode::BadRequest, "Cannot read import file"))?
                }
                _ => return Err(RpcError::new(ErrorCode::BadRequest, "Supply content or path")),
            };
            to_value(omm_config::proxy_import::preview(&content).map_err(crate::config::cfg_err)?)
        }
        "proxy_providers.save" | "proxy_nodes.save" | "proxy_nodes.remove" | "proxy_nodes.reset" | "proxy_groups.save" | "proxy_groups.remove" | "proxy_groups.reset" | "proxy_groups.order" | "proxy_config.preview" | "proxy_import.commit" => {
            state.config.proxy_change(state, method, params).await
        }

        "mode.set" => {
            #[derive(Deserialize)]
            struct P {
                mode: Mode,
            }
            let p: P = parse(params)?;
            state.core.patch_configs(json!({ "mode": p.mode })).await.map_err(core_err)?;
            let mode = crate::core::mode_name(p.mode).to_owned();
            state.config.persist(|s| s.mode = mode).await?;
            refreshed(state)
        }
        "tun.set" => {
            #[derive(Deserialize)]
            struct P {
                enable: bool,
            }
            let p: P = parse(params)?;
            state.core.patch_configs(json!({ "tun": { "enable": p.enable } })).await.map_err(core_err)?;
            state.config.persist(|s| s.tun.enable = p.enable).await?;
            refreshed(state)
        }

        "system_proxy.set" => {
            #[derive(Deserialize)]
            struct P { enable: bool }
            let p: P = parse(params)?;
            let mut proxy = state.system_proxy.lock().await;
            // Fetch live configs; cached status may still refer to a stopped
            // core or to a port that was just changed.
            let port = if p.enable {
                state.core.configs().await.map_err(core_err)?.mixed_port
            } else {
                state.status().core.mixed_port
            };
            match proxy.set(p.enable, port).await {
                Ok(status) => {
                    state.set_system_proxy_status(status.clone());
                    to_value(status)
                }
                Err(error) => {
                    state.request_refresh();
                    Err(RpcError::new(ErrorCode::Config, error.to_string()))
                }
            }
        }

        "proxies.list" => {
            let proxies = state.core.proxies().await.map_err(core_err)?;
            to_value(groups(&proxies))
        }
        "proxies.targets" => {
            let proxies = state.core.proxies().await.map_err(core_err)?;
            to_value(targets(&proxies))
        }
        "proxies.select" => {
            #[derive(Deserialize)]
            struct P {
                group: String,
                name: String,
            }
            let p: P = parse(params)?;
            state.core.select(&p.group, &p.name).await.map_err(core_err)?;
            Ok(json!({ "ok": true }))
        }
        "proxies.delay" => {
            let p: DelayParams = parse(params)?;
            match state.core.proxy_delay(&p.name, p.url(), p.timeout()).await {
                Ok(d) => Ok(json!({ "delay": d.delay })),
                // Timeouts and dial failures are results, not RPC errors.
                Err(mihomo_api::Error::Status { status: 503 | 504, message }) => Ok(json!({ "delay": 0, "error": message })),
                Err(mihomo_api::Error::Timeout(_)) => Ok(json!({ "delay": 0, "error": "timeout" })),
                Err(e) => Err(core_err(e)),
            }
        }
        "group.delay" => {
            let p: DelayParams = parse(params)?;
            let r = state.core.group_delay(&p.name, p.url(), p.timeout()).await.map_err(core_err)?;
            to_value(r)
        }
        "proxies.exit_ip" => to_value(crate::route_check::exit_ip(state).await?),

        "connections.list" => to_value(state.core.connections().await.map_err(core_err)?),
        "connections.close" => {
            #[derive(Deserialize)]
            struct P {
                id: Option<String>,
            }
            let p: P = parse(params)?;
            match p.id {
                Some(id) => state.core.close_connection(&id).await,
                None => state.core.close_all_connections().await,
            }
            .map_err(core_err)?;
            Ok(json!({ "ok": true }))
        }

        "latency.query" => {
            let q: crate::latency::Query = parse(params)?;
            to_value(state.latency.lock().unwrap().query(&q, crate::problems::now_ms()).map_err(db_err)?)
        }

        "traffic.query" => {
            let q: crate::traffic::Query = parse(params)?;
            to_value(state.traffic.lock().unwrap().query(&q, crate::problems::now_ms()).map_err(db_err)?)
        }
        "traffic.totals" => {
            #[derive(Deserialize)]
            struct P { by: String, from: Option<i64> }
            let p: P = parse(params)?;
            let now = crate::problems::now_ms();
            to_value(state.traffic.lock().unwrap().totals(&p.by, p.from.unwrap_or(now - 7 * crate::traffic::DAY), now).map_err(db_err)?)
        }
        "traffic.status" => to_value(state.traffic.lock().unwrap().status().map_err(db_err)?),
        "traffic.set" => {
            #[derive(Deserialize)]
            struct P { enabled: bool }
            let p: P = parse(params)?;
            let mut t = state.traffic.lock().unwrap();
            t.set_enabled(p.enabled).map_err(db_err)?;
            to_value(t.status().map_err(db_err)?)
        }
        "traffic.clear" => {
            let mut t = state.traffic.lock().unwrap();
            t.clear().map_err(db_err)?;
            to_value(t.status().map_err(db_err)?)
        }

        "config.apply" => to_value(state.config.apply(state).await?),
        "config.snapshots" => to_value(state.config.snapshots()?),
        "config.rollback" => {
            #[derive(Deserialize)]
            struct P {
                name: Option<String>,
            }
            let p: P = parse(params)?;
            state.config.rollback(state, p.name).await
        }
        "settings.get" => to_value(state.config.settings().await),
        "settings.set" => {
            if !params.is_object() {
                return Err(RpcError::new(ErrorCode::BadRequest, "settings.set expects an object"));
            }
            to_value(state.config.set_settings(state, params).await?)
        }

        "health.fix" => {
            #[derive(Deserialize)]
            struct P {
                id: String,
            }
            crate::health::run(state, &parse::<P>(params)?.id).await
        }
        // After `omm fix` changed the system behind the daemon's back.
        "health.refresh" => refreshed(state),
        "migrate.autotune" => state.config.migrate_autotune(state).await,
        "migrate.cvr_import" => state.config.import_cvr(state).await,

        "profiles.read" => state.config.read_profile(&parse::<IdParam>(params)?.id).await,
        "profiles.save" => {
            #[derive(Deserialize)]
            struct P { id: String, expected: String, content: String }
            let p:P = parse(params)?;
            state.config.save_profile(state, &p.id, &p.expected, &p.content).await
        }
        "profiles.list" => Ok(state.config.list().await),
        "profiles.export" => {
            #[derive(Deserialize)]
            struct P {
                id: String,
                mode: crate::config::ProfileExportMode,
                path: std::path::PathBuf,
            }
            let p: P = parse(params)?;
            state.config.export_profile(&p.id, p.mode, &p.path).await
        }
        "profiles.add" => {
            #[derive(Deserialize)]
            struct P {
                url: Option<String>,
                name: Option<String>,
                user_agent: Option<String>,
                /// Local profile: YAML text or a file to read.
                content: Option<String>,
                path: Option<std::path::PathBuf>,
            }
            let p: P = parse(params)?;
            match (p.url, p.content, p.path) {
                (Some(url), None, None) => state.config.add_remote(state, url, p.name, p.user_agent).await,
                (None, content, path) if content.is_some() != path.is_some() => {
                    let text = match (content, &path) {
                        (Some(c), _) => c,
                        (None, Some(path)) => {
                            let meta = std::fs::metadata(path).map_err(|e| RpcError::new(ErrorCode::BadRequest, format!("{}: {e}", path.display())))?;
                            if !meta.is_file() || meta.len() > 16 * 1024 * 1024 {
                                return Err(RpcError::new(ErrorCode::BadRequest, "profile file must be a regular file no larger than 16 MiB"));
                            }
                            std::fs::read_to_string(path).map_err(|e| RpcError::new(ErrorCode::BadRequest, format!("{}: {e}", path.display())))?
                        }
                        _ => unreachable!(),
                    };
                    let name = p.name.or_else(|| path.as_ref().and_then(|p| p.file_stem()).map(|s| s.to_string_lossy().into_owned())).unwrap_or_else(|| "local".into());
                    state.config.add_local(state, name, text).await
                }
                _ => Err(RpcError::new(ErrorCode::BadRequest, "give exactly one of url, content, path")),
            }
        }
        "profiles.create" => {
            #[derive(Deserialize)]
            struct P {
                name: Option<String>,
            }
            let p: P = parse(params)?;
            let name = p.name.map(|n| n.trim().to_owned()).filter(|n| !n.is_empty()).unwrap_or_else(|| "local".into());
            state.config.create(name).await
        }
        "profiles.update" => {
            #[derive(Deserialize)]
            struct P {
                id: Option<String>,
                #[serde(default)]
                force: bool,
            }
            let p: P = parse(params)?;
            to_value(state.config.update(state, p.id, p.force).await)
        }
        "profiles.select" => to_value(state.config.select(state, &parse::<IdParam>(params)?.id).await?),
        "profiles.edit" => {
            #[derive(Deserialize)]
            struct P {
                id: String,
                #[serde(default)]
                name: Option<String>,
                #[serde(default)]
                url: Option<String>,
                #[serde(default, deserialize_with = "opt_opt")]
                user_agent: Option<Option<String>>,
                #[serde(default, deserialize_with = "opt_opt")]
                interval_hours: Option<Option<u32>>,
            }
            let p: P = parse(params)?;
            state.config.edit_profile(state, &p.id, p.name, p.url, p.user_agent, p.interval_hours).await
        }
        "profiles.remove" => state.config.remove(state, &parse::<IdParam>(params)?.id).await,

        "problems.list" => {
            let query: omm_problems::Query = parse(params)?;
            let c = state.problems.lock().unwrap();
            let (apps, targets) = c.facets();
            Ok(json!({ "items": c.list(&query), "counts": c.counts(), "apps": apps, "targets": targets }))
        }
        "problems.get" => {
            #[derive(Deserialize)]
            struct P {
                host: String,
            }
            let p: P = parse(params)?;
            let c = state.problems.lock().unwrap();
            let view = c.get(&p.host).ok_or_else(|| RpcError::new(ErrorCode::NotFound, format!("no problem for {}", p.host)))?;
            to_value(view)
        }
        "problems.mark_seen" => {
            state.problems.lock().unwrap().mark_seen(crate::problems::now_ms()).map_err(db_err)?;
            crate::problems::announce(state);
            Ok(json!({ "ok": true }))
        }
        "problems.hide" => {
            #[derive(Deserialize)]
            struct P {
                kind: omm_problems::IgnoreKind,
                value: String,
            }
            let p: P = parse(params)?;
            if p.value.trim().is_empty() {
                return Err(RpcError::new(ErrorCode::BadRequest, "value is empty"));
            }
            let ignore = state.problems.lock().unwrap().hide(p.kind, &p.value, crate::problems::now_ms()).map_err(db_err)?;
            crate::problems::announce(state);
            to_value(ignore)
        }
        "problems.unhide" => {
            #[derive(Deserialize)]
            struct P {
                id: i64,
            }
            let p: P = parse(params)?;
            let removed = state.problems.lock().unwrap().unhide(p.id).map_err(db_err)?;
            crate::problems::announce(state);
            Ok(json!({ "removed": removed }))
        }
        "problems.ignores" => to_value(state.problems.lock().unwrap().ignores()),
        "problems.clear" => {
            #[derive(Deserialize)]
            struct P {
                host: Option<String>,
            }
            let p: P = parse(params)?;
            let n = state.problems.lock().unwrap().clear(p.host.as_deref()).map_err(db_err)?;
            crate::problems::announce(state);
            Ok(json!({ "removed": n }))
        }

        "rules.list" => {
            let (rules, orphans) = state.config.rules().await?;
            let redirects = state.config.rule_redirects().await?;
            // Hit counters from the core, for rules it has loaded.
            let hits: std::collections::HashMap<(String, String, String), u64> = match state.core.rules().await {
                Ok(r) => r.rules.into_iter().map(|x| ((x.kind.clone(), x.payload.to_lowercase(), x.proxy.clone()), x.hits())).collect(),
                Err(_) => Default::default(),
            };
            // Bytes each rule sent over the last week.
            let traffic = {
                let now = crate::problems::now_ms();
                state.traffic.lock().unwrap().totals("rule", now - 7 * crate::traffic::DAY, now).unwrap_or_default()
            };
            let items: Vec<Value> = rules
                .into_iter()
                .map(|s| {
                    let mut effective = s.rule.clone();
                    effective.target = redirects.target(&s.rule.target);
                    let key = (effective.core_type().to_owned(), effective.value.to_lowercase(), effective.target.clone());
                    let mut v = serde_json::to_value(&s).unwrap_or_default();
                    if s.rule.kind.is_logic() {
                        v["parts"] = json!(omm_config::rules::logic_parts(&s.rule.value).unwrap_or_default());
                    }
                    v["orphan"] = json!(orphans.contains(&s.rule.id));
                    v["effective_target"] = json!(effective.target);
                    v["line"] = json!(effective.line());
                    v["hits"] = json!(hits.get(&key));
                    let line = format!("{},{}", key.0, key.1).to_lowercase();
                    v["traffic"] = json!(traffic.get(&line));
                    v
                })
                .collect();
            Ok(json!({ "items": items, "orphans": orphans }))
        }
        "rules.preview" => {
            let p: RuleInput = parse(params)?;
            let value = normalize(p.kind, &p.value)?;
            let rule = UserRule { id: 0, kind: p.kind, value: value.clone(), target: p.target.unwrap_or_else(|| "DIRECT".into()), enabled: true };
            let (rules, _) = state.config.rules().await?;
            let existing = rules.iter().find(|s| s.rule.kind == p.kind && s.rule.value == value);
            let conns = state.core.connections().await.map(|c| c.connections).unwrap_or_default();
            let seen = state.seen.lock().unwrap().hosts(crate::problems::now_ms());
            let coverage = crate::suggest::coverage(&rule, &conns, &seen);
            let parts = if p.kind.is_logic() { omm_config::rules::logic_parts(&value).unwrap_or_default() } else { Vec::new() };
            Ok(json!({ "value": value, "line": rule.line(), "existing": existing, "coverage": coverage, "parts": parts }))
        }
        "rules.suggest" => {
            #[derive(Deserialize)]
            struct P {
                kind: MatchKind,
                #[serde(default)]
                query: String,
            }
            let p: P = parse(params)?;
            to_value(crate::suggest::suggest(state, p.kind, &p.query).await)
        }
        "rules.scopes" => {
            let o: crate::suggest::Origin = parse(params)?;
            let conns = state.core.connections().await.map(|c| c.connections).unwrap_or_default();
            let seen = state.seen.lock().unwrap().hosts(crate::problems::now_ms());
            to_value(crate::suggest::scopes(&o, &conns, &seen))
        }
        "processes.tree" => {
            #[derive(Deserialize)]
            struct P {
                pid: u32,
            }
            let p: P = parse(params)?;
            let mut nodes = crate::procs::tree(std::path::Path::new("/proc"), p.pid);
            let conns = state.core.connections().await.map(|c| c.connections).unwrap_or_default();
            for n in &mut nodes {
                n.connections = conns.iter().filter(|c| c.metadata.process_path == n.path || (c.metadata.process_path.is_empty() && c.metadata.process == n.name)).count();
            }
            // One entry per program: a browser has dozens of helpers.
            let mut seen = std::collections::HashMap::new();
            nodes.retain(|n| seen.insert(n.path.clone(), ()).is_none());
            to_value(nodes)
        }
        "rules.test" => {
            #[derive(Deserialize)]
            struct P {
                host: String,
                port: Option<u16>,
                targets: Vec<String>,
            }
            let p: P = parse(params)?;
            if p.targets.is_empty() || p.targets.len() > 64 {
                return Err(RpcError::new(ErrorCode::BadRequest, "give 1 to 64 targets"));
            }
            let probe = crate::route_check::probe_for(p.host.trim(), p.port);
            let results = crate::route_check::check(state, &probe, &p.targets).await;
            Ok(json!({ "probe": probe, "results": results }))
        }
        "rules.explain" => {
            let q: crate::route_check::ExplainQuery = parse(params)?;
            let rules = state.core.rules().await.map_err(core_err)?;
            let mode = state.status().core.mode.unwrap_or_else(|| "rule".into());
            to_value(crate::route_check::explain(&rules.rules, &mode, &q)?)
        }
        "rules.save" => {
            #[derive(Deserialize)]
            struct P {
                #[serde(flatten)]
                input: RuleInput,
                note: Option<String>,
                test: Option<crate::user_rules::Check>,
                #[serde(default = "user_source")]
                source: String,
                #[serde(default)]
                lifetime: crate::user_rules::Lifetime,
                /// Close the connections the rule covers so they reconnect
                /// through the new route.
                #[serde(default = "yes")]
                reconnect: bool,
                /// Rule this one replaces (its match was edited).
                replace: Option<i64>,
            }
            let p: P = parse(params)?;
            let value = normalize(p.input.kind, &p.input.value)?;
            let target = p.input.target.filter(|t| !t.trim().is_empty()).ok_or_else(|| RpcError::new(ErrorCode::BadRequest, "target is required"))?;
            let new = crate::user_rules::NewRule { kind: p.input.kind, value, target, note: p.note, source: p.source, test: p.test, lifetime: p.lifetime };
            let now = crate::problems::now_ms();
            let (stored, report) = state
                .config
                .change_rules(state, true, |store| {
                    let mut changes = Vec::new();
                    if let Some(old) = p.replace.filter(|id| store.find(new.kind, &new.value).ok().flatten().is_none_or(|s| s.rule.id != *id)) {
                        changes.extend(store.delete(old, now).map_err(crate::config::db_err)?);
                    }
                    let (stored, change) = store.upsert(new, now).map_err(crate::config::db_err)?;
                    changes.push(change);
                    Ok((stored, changes))
                })
                .await?;
            let closed = if report.reloaded && p.reconnect { crate::route_check::close_matching(state, &stored.rule).await } else { 0 };
            Ok(json!({ "rule": stored, "apply": report, "closed": closed }))
        }
        "rules.save_many" => {
            #[derive(Deserialize)]
            struct P {
                rules: Vec<RuleInput>,
                target: String,
            }
            let p: P = parse(params)?;
            if p.rules.is_empty() || p.rules.len() > 300 || p.target.trim().is_empty() {
                return Err(RpcError::new(ErrorCode::BadRequest, "give 1 to 300 rules and a target"));
            }
            // Validate every match before changing the store. A group never
            // introduces a catch-all rule; it consists of explicit resources.
            let rules = p
                .rules
                .into_iter()
                .map(|r| {
                    Ok(crate::user_rules::NewRule {
                        kind: r.kind,
                        value: normalize(r.kind, &r.value)?,
                        target: p.target.clone(),
                        note: None,
                        source: user_source(),
                        test: None,
                        lifetime: Default::default(),
                    })
                })
                .collect::<Result<Vec<_>, RpcError>>()?;
            let (stored, report) = state
                .config
                .change_rules(state, true, |store| store.upsert_many(rules, crate::problems::now_ms()).map_err(crate::config::db_err))
                .await?;
            let mut closed = 0;
            if report.reloaded {
                for s in &stored {
                    closed += crate::route_check::close_matching(state, &s.rule).await;
                }
            }
            Ok(json!({ "rules": stored, "apply": report, "closed": closed }))
        }
        "rules.update" => {
            #[derive(Deserialize)]
            struct P {
                id: i64,
                #[serde(flatten)]
                patch: crate::user_rules::Patch,
                #[serde(default = "yes")]
                reconnect: bool,
            }
            let p: P = parse(params)?;
            let now = crate::problems::now_ms();
            let (stored, report) = state
                .config
                .change_rules(state, true, |store| match store.update(p.id, p.patch, now).map_err(crate::config::db_err)? {
                    Some((s, c)) => Ok((s, vec![c])),
                    None => Err(RpcError::new(ErrorCode::NotFound, format!("no rule #{}", p.id))),
                })
                .await?;
            let closed = if report.reloaded && p.reconnect { crate::route_check::close_matching(state, &stored.rule).await } else { 0 };
            Ok(json!({ "rule": stored, "apply": report, "closed": closed }))
        }
        "rules.delete" => {
            let id = parse::<NumId>(params)?.id;
            let now = crate::problems::now_ms();
            let (rule, report) = state
                .config
                .change_rules(state, false, |store| match store.delete(id, now).map_err(crate::config::db_err)? {
                    Some(c) => Ok((c.before.clone(), vec![c])),
                    None => Err(RpcError::new(ErrorCode::NotFound, format!("no rule #{id}"))),
                })
                .await?;
            let closed = match (&rule, report.reloaded) {
                (Some(r), true) => crate::route_check::close_matching(state, &r.rule).await,
                _ => 0,
            };
            Ok(json!({ "apply": report, "closed": closed }))
        }
        "rules.history" => {
            #[derive(Deserialize)]
            struct P {
                limit: Option<usize>,
            }
            let p: P = parse(params)?;
            to_value(state.config.rule_history(p.limit.unwrap_or(50).min(500)).await?)
        }
        "rules.rollback" => {
            #[derive(Deserialize)]
            struct P {
                /// Undo every change after this one; 0 undoes all.
                to: i64,
            }
            let p: P = parse(params)?;
            let now = crate::problems::now_ms();
            let (undone, report) = state
                .config
                .change_rules(state, false, |store| {
                    let undone = store.rollback_to(p.to, now).map_err(crate::config::db_err)?;
                    Ok((undone.len(), undone))
                })
                .await?;
            Ok(json!({ "undone": undone, "apply": report }))
        }

        "session.start" => crate::session::start(state).await,
        "session.stop" => crate::session::stop(state).await,
        "core.start" | "core.stop" | "core.restart" => {
            let result = crate::session::command(state, method.trim_start_matches("core.")).await;
            state.request_refresh();
            result
        }

        "backup.export" | "backup.import" => crate::config::backup::rpc(state, method, params).await,
        m if m.starts_with("rule_sets.") => crate::rule_sets::rpc(state, m, params).await,
        m if m.starts_with("sites.") => crate::sites::rpc(state, m, params).await,
        m if m.starts_with("dns.") => crate::dns::rpc(state, m, params).await,

        "core.updates" | "core.check_updates" | "core.update_geo" | "core.rollback" => crate::updates::rpc(state, method).await,

        "core.rules" => {
            let q: CoreRulesQuery = parse(params)?;
            let loaded = state.core.rules().await.map_err(core_err)?;
            let user_keys: std::collections::HashSet<(String, String, String)> = match (state.config.rules().await, state.config.rule_redirects().await) {
                (Ok((rules, _)), Ok(redirects)) => rules
                    .into_iter()
                    .filter(|s| s.rule.enabled)
                    .map(|s| {
                        let target = redirects.target(&s.rule.target);
                        (s.rule.core_type().to_owned(), s.rule.value.to_lowercase(), target)
                    })
                    .collect(),
                _ => Default::default(),
            };
            Ok(query_core_rules(&loaded.rules, &user_keys, &q))
        }

        m if m.starts_with("autofix.") || m.starts_with("automation.") => crate::autofix::rpc(state, m, params).await,
        "notices.get" => {
            #[derive(Deserialize)]
            struct P {
                key: String,
            }
            to_value(state.notice(&parse::<P>(params)?.key))
        }
        "notices.list" => Ok(json!({
            "items": state.notices_list(),
            "unread": state.notices_unread(),
            "seen_at": state.notices_seen_at(),
        })),
        "notices.mark_seen" => {
            let seen_at = state.mark_notices_seen(crate::problems::now_ms());
            Ok(json!({ "ok": true, "unread": 0, "seen_at": seen_at }))
        }
        "notices.clear" => {
            state.clear_notices();
            Ok(json!({ "ok": true }))
        }
        "notices.mute" => {
            #[derive(Default, Deserialize)]
            #[serde(default)]
            struct P {
                off: bool,
                minutes: Option<i64>,
                until: Option<i64>,
            }
            let p: P = parse(params)?;
            let muted_until = if p.off {
                None
            } else if let Some(u) = p.until {
                (u >= 0).then_some(u)
            } else if let Some(m) = p.minutes {
                if m <= 0 {
                    Some(0)
                } else {
                    Some(crate::problems::now_ms() + m.clamp(1, 24 * 60 * 7) * 60_000)
                }
            } else {
                None
            };
            let mut a = state.autofix.lock().unwrap();
            let mut s = a.settings.clone();
            s.notify.muted_until = muted_until;
            let saved = a.set_settings(s)?;
            to_value(saved)
        }

        _ => Err(RpcError::new(ErrorCode::UnknownMethod, format!("unknown method {method}"))),
    }
}

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
struct CoreRulesQuery {
    search: Option<String>,
    target: Option<String>,
    only_hits: bool,
    offset: usize,
    limit: Option<usize>,
}

fn query_core_rules(
    rules: &[mihomo_api::model::Rule],
    user_keys: &std::collections::HashSet<(String, String, String)>,
    q: &CoreRulesQuery,
) -> Value {
    let mut target_counts: std::collections::HashMap<&str, usize> = std::collections::HashMap::new();
    for r in rules {
        if !r.proxy.is_empty() {
            *target_counts.entry(r.proxy.as_str()).or_insert(0) += 1;
        }
    }
    let mut targets: Vec<(&str, usize)> = target_counts.into_iter().collect();
    targets.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(b.0)));
    let targets: Vec<String> = targets.into_iter().map(|(t, _)| t.to_owned()).collect();

    let search = q.search.as_deref().map(str::trim).filter(|s| !s.is_empty()).map(str::to_lowercase);
    let target = q.target.as_deref().map(str::trim).filter(|s| !s.is_empty());

    let matched: Vec<(usize, &mihomo_api::model::Rule)> = rules
        .iter()
        .enumerate()
        .filter(|(_, r)| {
            if q.only_hits && r.hits() == 0 {
                return false;
            }
            if let Some(t) = target
                && r.proxy != t
            {
                return false;
            }
            if let Some(ref needle) = search {
                let hay_hit = r.payload.to_lowercase().contains(needle)
                    || r.kind.to_lowercase().contains(needle)
                    || r.proxy.to_lowercase().contains(needle);
                if !hay_hit {
                    return false;
                }
            }
            true
        })
        .collect();

    let total = rules.len();
    let filtered = matched.len();
    let offset = q.offset.min(filtered);
    let take = q.limit.map(|l| l.clamp(1, 1000)).unwrap_or(filtered.saturating_sub(offset));

    let items: Vec<Value> = matched
        .into_iter()
        .skip(offset)
        .take(take)
        .map(|(idx, r)| {
            let match_kind = if r.kind.eq_ignore_ascii_case("Match") || r.payload.is_empty() {
                None
            } else {
                MatchKind::from_core_type(&r.kind)
            };
            let override_value = match_kind.map(|k| match k {
                MatchKind::IpCidr | MatchKind::SrcIpCidr | MatchKind::IpSuffix | MatchKind::Geoip | MatchKind::IpAsn => {
                    r.payload.split(',').next().unwrap_or(&r.payload).trim().to_owned()
                }
                _ => r.payload.trim().to_owned(),
            });
            let key_val = override_value.as_deref().unwrap_or(&r.payload).to_lowercase();
            let user = user_keys.contains(&(r.kind.clone(), key_val, r.proxy.clone()));
            json!({
                "index": idx,
                "type": r.kind,
                "payload": r.payload,
                "proxy": r.proxy,
                "extra": r.extra,
                "hits": r.hits(),
                "disabled": r.extra.disabled,
                "user": user,
                "match_kind": match_kind.map(MatchKind::as_str),
                "override_value": override_value,
            })
        })
        .collect();

    json!({
        "rules": items,
        "total": total,
        "filtered": filtered,
        "offset": offset,
        "targets": targets,
    })
}

#[derive(Deserialize)]
struct RuleInput {
    kind: MatchKind,
    value: String,
    target: Option<String>,
}

#[derive(Deserialize)]
struct NumId {
    id: i64,
}

fn user_source() -> String {
    "user".into()
}

fn yes() -> bool {
    true
}

/// Distinguish an omitted field (`None`) from an explicit JSON `null` (`Some(None)`).
fn opt_opt<'de, D, T>(d: D) -> Result<Option<Option<T>>, D::Error>
where
    D: serde::Deserializer<'de>,
    T: Deserialize<'de>,
{
    Deserialize::deserialize(d).map(Some)
}

fn normalize(kind: MatchKind, value: &str) -> Result<String, RpcError> {
    omm_config::rules::normalize(kind, value).map_err(|e| RpcError::new(ErrorCode::BadRequest, e.to_string()))
}

#[derive(Deserialize)]
struct IdParam {
    id: String,
}

#[derive(Deserialize)]
struct DelayParams {
    /// Proxy or group name.
    #[serde(alias = "group")]
    name: String,
    url: Option<String>,
    timeout: Option<u32>,
}

impl DelayParams {
    fn url(&self) -> &str {
        self.url.as_deref().unwrap_or(DEFAULT_TEST_URL)
    }
    fn timeout(&self) -> u32 {
        self.timeout.unwrap_or(DEFAULT_TEST_TIMEOUT_MS).clamp(500, 30_000)
    }
}

/// Groups in config order. mihomo keeps that order in `GLOBAL.all`;
/// `GLOBAL` itself goes last, as dashboards show it.
pub fn groups(p: &Proxies) -> Vec<ProxyGroup> {
    let order = p.proxies.get("GLOBAL").and_then(|g| g.all.clone()).unwrap_or_default();
    let mut names: Vec<&str> = order
        .iter()
        .map(String::as_str)
        .filter(|n| p.proxies.get(*n).is_some_and(|x| x.is_group()))
        .collect();
    // Groups hidden from GLOBAL (or a core without it) still belong in the list.
    for (name, proxy) in &p.proxies {
        if proxy.is_group() && name != "GLOBAL" && !names.contains(&name.as_str()) {
            names.push(name);
        }
    }
    if p.proxies.contains_key("GLOBAL") {
        names.push("GLOBAL");
    }

    names
        .into_iter()
        .filter_map(|n| p.proxies.get(n))
        .map(|g| ProxyGroup {
            name: g.name.clone(),
            kind: g.kind.clone(),
            now: g.now.clone(),
            members: g
                .all
                .iter()
                .flatten()
                .map(|m| {
                    let px = p.proxies.get(m);
                    ProxyMember {
                        name: m.clone(),
                        kind: px.map(|x| x.kind.clone()).unwrap_or_default(),
                        delay: px.and_then(|x| x.last_delay()),
                        alive: px.and_then(|x| x.alive),
                    }
                })
                .collect(),
        })
        .collect()
}

/// Valid targets for a user rule: `DIRECT` plus every group except `GLOBAL`.
pub fn targets(p: &Proxies) -> Vec<String> {
    std::iter::once("DIRECT".to_owned())
        .chain(groups(p).into_iter().map(|g| g.name).filter(|n| n != "GLOBAL"))
        .collect()
}

fn refreshed(state: &State) -> Reply {
    state.request_refresh();
    Ok(json!({ "ok": true }))
}

fn parse<T: DeserializeOwned>(params: Value) -> Result<T, RpcError> {
    let params = if params.is_null() { json!({}) } else { params };
    serde_json::from_value(params).map_err(|e| RpcError::new(ErrorCode::BadRequest, e.to_string()))
}

fn to_value(v: impl serde::Serialize) -> Reply {
    serde_json::to_value(v).map_err(|e| RpcError::new(ErrorCode::Internal, e.to_string()))
}

fn db_err(e: impl std::fmt::Display) -> RpcError {
    RpcError::new(ErrorCode::Internal, format!("database: {e}"))
}

pub(crate) fn core_err(e: mihomo_api::Error) -> RpcError {
    let code = match &e {
        mihomo_api::Error::Connect { .. } => ErrorCode::CoreUnavailable,
        mihomo_api::Error::Status { status: 404, .. } => ErrorCode::NotFound,
        _ => ErrorCode::Core,
    };
    RpcError::new(code, e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> Proxies {
        serde_json::from_value(json!({"proxies": {
            "GLOBAL": {"name": "GLOBAL", "type": "Selector", "now": "DIRECT", "all": ["DIRECT", "PROXY", "AI", "FI"]},
            "AI": {"name": "AI", "type": "Selector", "now": "FI", "all": ["FI"]},
            "PROXY": {"name": "PROXY", "type": "Fallback", "now": "FI", "all": ["FI"]},
            "Hidden": {"name": "Hidden", "type": "URLTest", "now": "FI", "all": ["FI"]},
            "FI": {"name": "FI", "type": "Vless", "history": [{"time": "t", "delay": 212}]},
            "DIRECT": {"name": "DIRECT", "type": "Direct"}
        }}))
        .unwrap()
    }

    #[test]
    fn groups_follow_global_order() {
        let names: Vec<_> = groups(&sample()).into_iter().map(|g| g.name).collect();
        assert_eq!(names, ["PROXY", "AI", "Hidden", "GLOBAL"]);
    }

    #[test]
    fn member_delay_comes_from_history() {
        let g = groups(&sample()).into_iter().find(|g| g.name == "AI").unwrap();
        assert_eq!(g.members[0].delay, Some(212));
        assert_eq!(g.members[0].kind, "Vless");
    }

    #[test]
    fn targets_exclude_global() {
        assert_eq!(targets(&sample()), ["DIRECT", "PROXY", "AI", "Hidden"]);
    }

    #[test]
    fn query_core_rules_filters_paginates_and_marks_user_rules() {
        use mihomo_api::model::{Rule, RuleExtra};
        let mk = |kind: &str, payload: &str, proxy: &str, hits: u64, disabled: bool| Rule {
            index: 0,
            kind: kind.into(),
            payload: payload.into(),
            proxy: proxy.into(),
            extra: RuleExtra { disabled, hit_count: hits, miss_count: 0 },
        };
        let rules = vec![
            mk("DomainSuffix", "claude.ai", "AI", 12, false),
            mk("IPCIDR", "149.154.160.0/20,no-resolve", "PROXY", 0, false),
            mk("RuleSet", "youtube", "PROXY", 5, true),
            mk("Match", "", "DIRECT", 100, false),
        ];
        let mut user_keys = std::collections::HashSet::new();
        user_keys.insert(("DomainSuffix".into(), "claude.ai".into(), "AI".into()));

        // All rules paginated (limit 2, offset 0).
        let page1 = query_core_rules(&rules, &user_keys, &CoreRulesQuery { limit: Some(2), ..Default::default() });
        assert_eq!(page1["total"], 4);
        assert_eq!(page1["filtered"], 4);
        assert_eq!(page1["targets"], json!(["PROXY", "AI", "DIRECT"]));
        let r1 = page1["rules"].as_array().unwrap();
        assert_eq!(r1.len(), 2);
        assert_eq!(r1[0]["user"], true);
        assert_eq!(r1[0]["match_kind"], "domain-suffix");
        assert_eq!(r1[1]["user"], false);
        assert_eq!(r1[1]["match_kind"], "ip-cidr");
        assert_eq!(r1[1]["override_value"], "149.154.160.0/20");

        // Filter by target + only_hits.
        let hit = query_core_rules(&rules, &user_keys, &CoreRulesQuery { target: Some("PROXY".into()), only_hits: true, ..Default::default() });
        assert_eq!(hit["filtered"], 1);
        assert_eq!(hit["rules"][0]["index"], 2);
        assert_eq!(hit["rules"][0]["disabled"], true);

        // Match rule is not overridable (match_kind is null).
        let m = query_core_rules(&rules, &user_keys, &CoreRulesQuery { search: Some("match".into()), ..Default::default() });
        assert_eq!(m["filtered"], 1);
        assert!(m["rules"][0]["match_kind"].is_null());
    }
}
