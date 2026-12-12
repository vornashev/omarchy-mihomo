//! Profiles, settings and the generated runtime config.
#[path = "proxy_config.rs"]
mod proxy_config;
#[path = "backup.rs"]
pub mod backup;

use std::collections::HashMap;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, SystemTime};

use omm_config::build::{self, Inputs};
use omm_config::fetch::{self, Fetched};
use omm_config::paths::Paths;
use omm_config::profiles::{self, GLOBAL, Overrides, Profile, Source, Store};
use omm_config::runtime::{Runtime, Snapshot};
use omm_config::settings::Settings;
use omm_config::yaml::parse_mapping;
use omm_proto::{ConfigStatus, ErrorCode, ProfileRef, RpcError, topic};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use tokio::sync::Mutex;

use crate::state::State;

const AUTO_UPDATE_EVERY: Duration = Duration::from_secs(10 * 60);
/// Re-notify about the same failing remote subscription at most once per 6 hours.
const SUB_FAIL_COOLDOWN_MS: i64 = 6 * 3_600_000;
/// How often local profile files are checked for saves from an editor.
const FILE_POLL_EVERY: Duration = Duration::from_secs(1);
/// Drafts never filled in are dropped on startup after this long.
const DRAFT_TTL: Duration = Duration::from_secs(24 * 3600);

pub struct Manager {
    paths: Paths,
    /// Validates configs; set later when the core gets installed.
    binary: std::sync::RwLock<Option<PathBuf>>,
    inner: Mutex<Inner>,
}

struct Inner {
    store: Store,
    settings: Settings,
    rules: crate::user_rules::Store,
    status: ConfigStatus,
    /// Names rules may target, from the last successful build.
    targets: Vec<String>,
    /// File stamps written via `save_profile` so `watch_files` does not apply twice.
    rpc_stamps: HashMap<String, FileStamp>,
}

impl Inner {
    fn build_profile(&self, profile: &Profile) -> Result<build::Output, RpcError> {
        let text = self.store.text(&profile.id).map_err(cfg_err)?;
        self.build_profile_with_text(profile, &text)
    }

    fn build_profile_with_text(&self, profile: &Profile, text: &str) -> Result<build::Output, RpcError> {
        let paths = self.store.paths();
        let global = Overrides::load(paths, GLOBAL).map_err(cfg_err)?;
        let overrides = Overrides::load(paths, &profile.id).map_err(cfg_err)?;
        let user_rules = self.rules.rules().map_err(db_err)?;
        build::build(&Inputs {
            profile: text,
            profile_name: &profile.name,
            global: &global,
            overrides: &overrides,
            user_rules: &user_rules,
            settings: &self.settings,
        })
        .map_err(cfg_err)
    }
}

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ProfileExportMode {
    Original,
    Effective,
}

#[derive(Debug, Serialize)]
pub struct ApplyReport {
    pub profile: Option<ProfileRef>,
    /// Valid rule targets: `DIRECT` and the profile's groups.
    pub groups: Vec<String>,
    pub orphans: Vec<i64>,
    /// False when the core is not ours or not running.
    pub reloaded: bool,
}

#[derive(Debug, Serialize)]
pub struct UpdateResult {
    pub id: String,
    pub name: String,
    /// `updated`, `unchanged` or `failed`.
    pub outcome: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

impl Manager {
    pub fn open(paths: Paths, binary: Option<PathBuf>) -> anyhow::Result<Self> {
        paths.ensure()?;
        let store = Store::open(paths.clone())?;
        let settings = Settings::load(&paths.settings())?;
        let rules = crate::user_rules::Store::open(&paths.root.join("state.db"))?;
        Ok(Self {
            paths,
            binary: std::sync::RwLock::new(binary),
            inner: Mutex::new(Inner { store, settings, rules, status: ConfigStatus::default(), targets: Vec::new(), rpc_stamps: HashMap::new() }),
        })
    }

    // ------------------------------------------------------------ apply

    /// Rebuild, validate, install and hot-reload the runtime config.
    pub async fn apply(&self, state: &State) -> Result<ApplyReport, RpcError> {
        let mut inner = self.inner.lock().await;
        let result = self.apply_locked(&mut inner, state).await;
        if let Err(e) = &result {
            inner.status.error = Some(e.message.clone());
        }
        state.set_config_status(inner.status.clone());
        result
    }

    async fn apply_locked(&self, inner: &mut Inner, state: &State) -> Result<ApplyReport, RpcError> {
        let profile = inner.store.current().cloned().ok_or_else(|| RpcError::new(ErrorCode::NotFound, "no profile yet: add one first"))?;
        let _operation = state.begin_operation("applying", &profile.name);
        let out = inner.build_profile(&profile)?;
        let yaml = out.yaml().map_err(cfg_err)?;

        let runtime = self.runtime()?;
        runtime.validate(&yaml).await.map_err(cfg_err)?;
        let live = runtime.install(&yaml).map_err(cfg_err)?;
        let reloaded = self.reload(state, &runtime, &live).await?;

        let profile = Some(ProfileRef { id: profile.id, name: profile.name });
        inner.status = ConfigStatus { profile: profile.clone(), applied_at: Some(profiles::now()), orphans: out.orphans.clone(), error: None };
        inner.targets = out.targets;
        tracing::info!(reloaded, orphans = out.orphans.len(), "config applied");
        Ok(ApplyReport { profile, groups: out.groups, orphans: out.orphans, reloaded })
    }

    /// Hot-reload our core; on failure put the previous config back.
    async fn reload(&self, state: &State, runtime: &Runtime, live: &std::path::Path) -> Result<bool, RpcError> {
        if !self.owns_core(state) || !state.core_running() {
            return Ok(false);
        }
        let Err(e) = state.core.reload_config(live, false).await else {
            state.request_refresh();
            return Ok(true);
        };
        tracing::warn!("reload failed, restoring previous config: {e}");
        if let Some(prev) = runtime.snapshots().ok().and_then(|s| s.into_iter().next())
            && let Ok(text) = runtime.snapshot_text(&prev.name)
            && runtime.install(&text).is_ok()
        {
            let _ = state.core.reload_config(live, false).await;
        }
        Err(RpcError::new(ErrorCode::Core, format!("core rejected the new config: {e}")))
    }

    /// TUN is on in the settings of a core we run.
    pub async fn tun_wanted(&self, state: &State) -> bool {
        self.owns_core(state) && self.inner.lock().await.settings.tun.enable
    }

    pub fn set_binary(&self, path: PathBuf) {
        *self.binary.write().unwrap() = Some(path);
    }

    pub fn paths(&self) -> &Paths {
        &self.paths
    }

    pub async fn has_profile(&self) -> bool {
        self.inner.lock().await.store.current().is_some()
    }

    /// Only the core living in our runtime directory is ever reloaded.
    /// Pointing the daemon at someone else's core (Clash Verge during
    /// migration) must never replace that core's config.
    pub fn owns_core(&self, state: &State) -> bool {
        state.core.socket() == self.paths.controller_socket() || (omm_platform::IS_MACOS && state.core.socket() == omm_platform::core_socket())
    }

    fn runtime(&self) -> Result<Runtime, RpcError> {
        let binary = self.binary.read().unwrap().clone().ok_or_else(|| {
            RpcError::new(ErrorCode::Config, "mihomo binary not found: install it to ~/.local/lib/omarchy-mihomo/mihomo or set OMM_CORE_BIN")
        })?;
        Ok(Runtime::new(self.paths.clone(), binary))
    }

    pub async fn read_profile(&self, id: &str) -> Result<Value, RpcError> {
        let inner = self.inner.lock().await;
        inner.store.get(id).map_err(cfg_err)?;
        let content = inner.store.text(id).map_err(cfg_err)?;
        Ok(serde_json::json!({"content":content}))
    }
    pub async fn save_profile(&self, state: &State, id: &str, expected: &str, content: &str) -> Result<Value, RpcError> {
        let mut inner = self.inner.lock().await;
        let profile = inner.store.get(id).map_err(cfg_err)?.clone();
        if !profile.is_local() {
            return Err(RpcError::new(ErrorCode::BadRequest, "subscription profiles cannot be edited directly; edit their overrides instead"));
        }
        if inner.store.text(id).map_err(cfg_err)? != expected {
            return Err(RpcError::new(ErrorCode::Conflict, "Profile changed on disk; reopen it before saving"));
        }
        let parsed = parse_mapping(content, "profile editor").map_err(cfg_err)?;
        if parsed.is_empty() {
            return Err(RpcError::new(ErrorCode::Config, "the file holds no config"));
        }
        let out = inner.build_profile_with_text(&profile, content)?;
        let yaml = out.yaml().map_err(cfg_err)?;
        self.runtime()?.validate(&yaml).await.map_err(cfg_err)?;

        let old_profile = profile.clone();
        let old_current = inner.store.index.current.clone();
        omm_config::paths::write_atomic(&self.paths.profile(id), content.as_bytes()).map_err(cfg_err)?;
        if let Some(st) = stamp(&self.paths.profile(id)) {
            inner.rpc_stamps.insert(id.to_owned(), st);
        }
        if let Ok(p) = inner.store.get_mut(id) {
            if let Some(name) = profiles::name_hint(content) {
                p.name = name;
            }
            p.draft = false;
            p.last_error = None;
            p.updated = Some(profiles::now());
        }
        if inner.store.index.current.is_none() {
            inner.store.index.current = Some(id.to_owned());
        }
        let should_apply = inner.store.index.current.as_deref() == Some(id);
        if should_apply
            && let Err(e) = self.apply_locked(&mut inner, state).await
        {
            let _ = omm_config::paths::write_atomic(&self.paths.profile(id), expected.as_bytes());
            if let Some(st) = stamp(&self.paths.profile(id)) {
                inner.rpc_stamps.insert(id.to_owned(), st);
            }
            if let Ok(p) = inner.store.get_mut(id) {
                *p = old_profile;
            }
            inner.store.index.current = old_current;
            return Err(e);
        }
        inner.store.save().map_err(cfg_err)?;
        state.set_config_status(inner.status.clone());
        let saved = inner.store.get(id).map_err(cfg_err)?.clone();
        drop(inner);
        if should_apply {
            crate::health::start_core_if_free(state).await;
        }
        state.publish(topic::PROFILES, &serde_json::json!({ "id": saved.id, "name": saved.name, "draft": saved.draft, "error": saved.last_error }));
        Ok(serde_json::json!({"ok":true}))
    }

    // ------------------------------------------------------------ profiles

    pub async fn profiles_snapshot(&self) -> Vec<Profile> {
        self.inner.lock().await.store.index.items.clone()
    }

    /// Rename a profile or update a remote subscription's URL, user-agent, or
    /// refresh interval without deleting it or discarding its overrides.
    pub async fn edit_profile(
        &self,
        state: &State,
        id: &str,
        name: Option<String>,
        url: Option<String>,
        user_agent: Option<Option<String>>,
        interval_hours: Option<Option<u32>>,
    ) -> Result<Value, RpcError> {
        let mut inner = self.inner.lock().await;
        let is_current = inner.store.index.current.as_deref() == Some(id);
        let p = inner.store.get_mut(id).map_err(cfg_err)?;
        if let Some(raw_name) = name {
            let trimmed = raw_name.trim();
            if trimmed.is_empty() {
                return Err(RpcError::new(ErrorCode::BadRequest, "profile name cannot be empty"));
            }
            p.name = trimmed.to_owned();
        }
        if url.is_some() || user_agent.is_some() || interval_hours.is_some() {
            match &mut p.source {
                Source::Remote { url: cur_url, user_agent: cur_ua } => {
                    if let Some(new_url) = url {
                        let trimmed = new_url.trim();
                        if !(trimmed.starts_with("http://") || trimmed.starts_with("https://")) {
                            return Err(RpcError::new(ErrorCode::BadRequest, "subscription URL must start with http:// or https://"));
                        }
                        if *cur_url != trimmed {
                            *cur_url = trimmed.to_owned();
                            p.etag = None;
                        }
                    }
                    if let Some(new_ua) = user_agent {
                        *cur_ua = new_ua.map(|s| s.trim().to_owned()).filter(|s| !s.is_empty());
                    }
                    if let Some(new_interval) = interval_hours {
                        p.interval_hours = new_interval;
                    }
                }
                Source::Local => {
                    return Err(RpcError::new(ErrorCode::BadRequest, "only subscription profiles have URL, user-agent, or update interval"));
                }
            }
        }
        let updated = p.clone();
        inner.store.save().map_err(cfg_err)?;
        if is_current {
            inner.status.profile = Some(ProfileRef { id: updated.id.clone(), name: updated.name.clone() });
            state.set_config_status(inner.status.clone());
        }
        serde_json::to_value(updated).map_err(internal)
    }

    pub async fn list(&self) -> Value {
        let inner = self.inner.lock().await;
        let items: Vec<Value> = inner
            .store
            .index
            .items
            .iter()
            .map(|p| {
                let mut v = serde_json::to_value(p).unwrap_or_default();
                v["overrides"] = serde_json::json!(active_overrides(&self.paths.overrides(&p.id)));
                v
            })
            .collect();
        let global_overrides = active_overrides(&self.paths.overrides(GLOBAL));
        // `root` lets clients open profile and override files in an editor.
        serde_json::json!({
            "current": inner.store.index.current,
            "items": items,
            "global_overrides": global_overrides,
            "root": self.paths.root,
        })
    }

    /// Save the selected profile without applying it or contacting the core.
    pub async fn export_profile(&self, id: &str, mode: ProfileExportMode, path: &Path) -> Result<Value, RpcError> {
        let dir = path.parent().filter(|_| path.is_absolute() && path.file_name().is_some())
            .ok_or_else(|| RpcError::new(ErrorCode::BadRequest, "an absolute file path is required"))?;
        if !dir.is_dir() {
            return Err(RpcError::new(ErrorCode::BadRequest, format!("directory does not exist: {}", dir.display())));
        }
        if path.is_dir() {
            return Err(RpcError::new(ErrorCode::BadRequest, format!("path is a directory: {}", path.display())));
        }
        let (text, skipped_rules) = {
            let inner = self.inner.lock().await;
            let profile = inner.store.get(id).map_err(cfg_err)?;
            match mode {
                ProfileExportMode::Original => (inner.store.text(id).map_err(cfg_err)?, 0),
                ProfileExportMode::Effective => {
                    if profile.draft {
                        return Err(RpcError::new(ErrorCode::Config, "save a config into this profile first"));
                    }
                    let out = inner.build_profile(profile)?;
                    (out.yaml().map_err(cfg_err)?, out.orphans.len())
                }
            }
        };
        let io = |err| cfg_err(omm_config::Error::io(path, err));
        // Exports can live in shared directories and contain proxy credentials.
        let mut file = tempfile::NamedTempFile::new_in(dir).map_err(io)?;
        file.write_all(text.as_bytes()).and_then(|_| file.as_file().sync_all()).map_err(io)?;
        file.persist(path).map_err(|err| io(err.error))?;
        Ok(serde_json::json!({ "path": path, "skipped_rules": skipped_rules }))
    }

    /// An empty local profile to be filled in an editor; [`watch_files`]
    /// picks up every save.
    pub async fn create(&self, name: String) -> Result<Value, RpcError> {
        let mut inner = self.inner.lock().await;
        let p = inner.store.create_draft(&name).map_err(cfg_err)?;
        inner.store.save().map_err(cfg_err)?;
        Ok(serde_json::json!({ "id": p.id, "path": self.paths.profile(&p.id) }))
    }

    /// A local profile's file changed on disk: take its name, check it, and
    /// apply it when it is (or just became) the current profile.
    async fn file_saved(&self, state: &State, id: &str) {
        let apply = {
            let mut inner = self.inner.lock().await;
            let Ok(text) = inner.store.text(id) else { return };
            let had_current = inner.store.index.current.is_some();
            let Ok(p) = inner.store.get_mut(id) else { return };
            if let Some(name) = profiles::name_hint(&text) {
                p.name = name;
            }
            let usable = match parse_mapping(&text, &p.name) {
                Ok(m) if m.is_empty() => {
                    // Still the bare template: nothing to report for a draft.
                    p.last_error = (!p.draft).then(|| "the file holds no config".into());
                    false
                }
                Ok(_) => {
                    p.draft = false;
                    p.last_error = None;
                    p.updated = Some(profiles::now());
                    true
                }
                Err(e) => {
                    p.last_error = Some(e.to_string());
                    false
                }
            };
            if usable && !had_current {
                inner.store.index.current = Some(id.into());
            }
            if let Err(e) = inner.store.save() {
                tracing::warn!("saving profiles: {e}");
            }
            usable && inner.store.index.current.as_deref() == Some(id)
        };

        if apply {
            match self.apply(state).await {
                Ok(_) => crate::health::start_core_if_free(state).await,
                // Shown on the profile, where the user is looking.
                Err(e) => {
                    let mut inner = self.inner.lock().await;
                    if let Ok(p) = inner.store.get_mut(id) {
                        p.last_error = Some(e.message);
                    }
                    let _ = inner.store.save();
                }
            }
        }
        let inner = self.inner.lock().await;
        // A draft still holding its template has nothing to report.
        if let Ok(p) = inner.store.get(id)
            && !(p.draft && p.last_error.is_none())
        {
            tracing::info!(profile = %p.name, error = p.last_error.as_deref(), "local profile saved");
            state.publish(topic::PROFILES, &serde_json::json!({ "id": p.id, "name": p.name, "draft": p.draft, "error": p.last_error }));
        }
    }

    /// Size and mtime of every local profile file, plus whether the current
    /// stamp was already handled by `save_profile`.
    async fn local_files(&self) -> Vec<(String, bool, Option<FileStamp>, bool)> {
        let inner = self.inner.lock().await;
        inner
            .store
            .index
            .items
            .iter()
            .filter(|p| p.is_local())
            .map(|p| {
                let st = stamp(&self.paths.profile(&p.id));
                let from_rpc = st.is_some() && inner.rpc_stamps.get(&p.id) == st.as_ref();
                (p.id.clone(), p.draft, st, from_rpc)
            })
            .collect()
    }

    /// Forget drafts left empty for a day (an editor closed without saving).
    async fn drop_stale_drafts(&self) {
        let mut inner = self.inner.lock().await;
        let stale: Vec<String> = inner
            .store
            .index
            .items
            .iter()
            .filter(|p| p.draft)
            .filter(|p| stamp(&self.paths.profile(&p.id)).is_none_or(|s| s.mtime.elapsed().is_ok_and(|age| age > DRAFT_TTL)))
            .map(|p| p.id.clone())
            .collect();
        for id in &stale {
            let _ = inner.store.remove(id);
        }
        if !stale.is_empty() {
            tracing::info!(count = stale.len(), "dropped empty drafts");
            if let Err(e) = inner.store.save() {
                tracing::warn!("saving profiles: {e}");
            }
        }
    }

    pub async fn add_remote(&self, state: &State, url: String, name: Option<String>, user_agent: Option<String>) -> Result<Value, RpcError> {
        if !(url.starts_with("http://") || url.starts_with("https://")) {
            return Err(RpcError::new(ErrorCode::BadRequest, "subscription URL must start with http:// or https://"));
        }
        let req = fetch::Request { url: &url, user_agent: user_agent.as_deref(), etag: None, fallback_proxy: proxy_of(state) };
        let Fetched::New(dl) = fetch::fetch(&req).await.map_err(cfg_err)? else {
            return Err(RpcError::new(ErrorCode::Fetch, "server answered 304 to a first download"));
        };
        let name = name.filter(|n| !n.trim().is_empty()).or(dl.filename.clone()).unwrap_or_else(|| host_of(&url));

        let mut inner = self.inner.lock().await;
        let id = inner.store.new_id();
        inner.store.write_text(&id, &dl.body).map_err(cfg_err)?;
        let became_current = inner.store.index.current.is_none();
        inner.store.insert(Profile {
            id: id.clone(),
            name,
            source: Source::Remote { url, user_agent },
            updated: Some(profiles::now()),
            interval_hours: dl.interval_hours,
            usage: dl.usage,
            etag: dl.etag,
            last_error: None,
            draft: false,
        });
        inner.store.save().map_err(cfg_err)?;
        drop(inner);
        self.after_profile_change(state, became_current).await?;
        Ok(serde_json::json!({ "id": id }))
    }

    pub async fn add_local(&self, state: &State, name: String, text: String) -> Result<Value, RpcError> {
        let mut inner = self.inner.lock().await;
        let id = inner.store.new_id();
        inner.store.write_text(&id, &text).map_err(cfg_err)?;
        let became_current = inner.store.index.current.is_none();
        inner.store.insert(Profile {
            id: id.clone(),
            name,
            source: Source::Local,
            updated: Some(profiles::now()),
            interval_hours: None,
            usage: None,
            etag: None,
            last_error: None,
            draft: false,
        });
        inner.store.save().map_err(cfg_err)?;
        drop(inner);
        self.after_profile_change(state, became_current).await?;
        Ok(serde_json::json!({ "id": id }))
    }

    /// Refresh one profile, or every due remote profile when `id` is None.
    pub async fn update(&self, state: &State, id: Option<String>, force: bool) -> Vec<UpdateResult> {
        let targets: Vec<Profile> = {
            let inner = self.inner.lock().await;
            let now = profiles::now();
            let hours = inner.settings.update_interval_hours;
            inner
                .store
                .index
                .items
                .iter()
                .filter(|p| p.is_remote())
                .filter(|p| match &id {
                    Some(id) => &p.id == id,
                    None => force || p.is_due(hours, now),
                })
                .cloned()
                .collect()
        };

        let mut results = Vec::new();
        for p in targets {
            let Source::Remote { url, user_agent } = &p.source else { continue };
            // A forced update re-downloads even if the server says unchanged.
            let etag = if force || id.is_some() { None } else { p.etag.as_deref() };
            let req = fetch::Request { url, user_agent: user_agent.as_deref(), etag, fallback_proxy: proxy_of(state) };
            let fetched = fetch::fetch(&req).await;

            let mut inner = self.inner.lock().await;
            let is_current = inner.store.index.current.as_deref() == Some(p.id.as_str());
            let old_text = inner.store.text(&p.id).ok();
            let old_meta = inner.store.get(&p.id).ok().cloned();
            let outcome = match fetched {
                Ok(Fetched::NotModified { usage, interval_hours }) => {
                    if let Ok(e) = inner.store.get_mut(&p.id) {
                        e.usage = usage.or(e.usage);
                        e.interval_hours = interval_hours.or(e.interval_hours);
                    }
                    Ok("unchanged")
                }
                Ok(Fetched::New(dl)) => inner.store.write_text(&p.id, &dl.body).map(|_| {
                    if let Ok(e) = inner.store.get_mut(&p.id) {
                        e.etag = dl.etag;
                        e.usage = dl.usage.or(e.usage);
                        e.interval_hours = dl.interval_hours.or(e.interval_hours);
                    }
                    "updated"
                }),
                Err(e) => Err(e),
            };
            let mut result = match (outcome, inner.store.get_mut(&p.id)) {
                (Ok(outcome), Ok(e)) => {
                    e.updated = Some(profiles::now());
                    e.last_error = None;
                    UpdateResult { id: p.id.clone(), name: p.name.clone(), outcome, error: None }
                }
                (Err(err), Ok(e)) => {
                    e.last_error = Some(err.to_string());
                    UpdateResult { id: p.id.clone(), name: p.name.clone(), outcome: "failed", error: Some(err.to_string()) }
                }
                // Removed while we were downloading.
                (_, Err(_)) => continue,
            };
            if result.outcome == "updated" && is_current {
                match self.apply_locked(&mut inner, state).await {
                    Ok(_) => state.set_config_status(inner.status.clone()),
                    Err(e) => {
                        tracing::warn!(profile = %result.name, "apply after update failed, rolling back: {}", e.message);
                        if let Some(prev) = old_text {
                            let _ = inner.store.write_text(&p.id, &prev);
                        }
                        if let (Some(prev), Ok(entry)) = (old_meta, inner.store.get_mut(&p.id)) {
                            *entry = prev;
                            entry.last_error = Some(e.message.clone());
                        }
                        inner.status.error = Some(e.message.clone());
                        state.set_config_status(inner.status.clone());
                        result.outcome = "failed";
                        result.error = Some(e.message);
                    }
                }
            }
            if let Err(e) = inner.store.save() {
                tracing::warn!("saving profiles: {e}");
            }
            tracing::info!(profile = %result.name, outcome = result.outcome, "profile update");
            results.push(result);
        }
        crate::notices::check_subscriptions(state).await;
        results
    }

    pub async fn select(&self, state: &State, id: &str) -> Result<ApplyReport, RpcError> {
        let mut inner = self.inner.lock().await;
        let old_current = inner.store.index.current.clone();
        inner.store.select(id).map_err(cfg_err)?;
        match self.apply_locked(&mut inner, state).await {
            Ok(report) => {
                inner.store.save().map_err(cfg_err)?;
                state.set_config_status(inner.status.clone());
                Ok(report)
            }
            Err(e) => {
                inner.store.index.current = old_current;
                inner.status.error = Some(e.message.clone());
                state.set_config_status(inner.status.clone());
                Err(e)
            }
        }
    }

    pub async fn remove(&self, state: &State, id: &str) -> Result<Value, RpcError> {
        let current_changed = {
            let mut inner = self.inner.lock().await;
            let was_current = inner.store.index.current.as_deref() == Some(id);
            inner.store.remove(id).map_err(cfg_err)?;
            inner.store.save().map_err(cfg_err)?;
            was_current && inner.store.index.current.is_some()
        };
        if current_changed {
            self.apply(state).await?;
        }
        Ok(serde_json::json!({ "ok": true }))
    }

    async fn after_profile_change(&self, state: &State, became_current: bool) -> Result<(), RpcError> {
        if became_current {
            self.apply(state).await?;
            crate::health::start_core_if_free(state).await;
        }
        Ok(())
    }

    /// Bring over Clash Verge Rev's profiles with their enhancements, make
    /// its current profile ours and apply it. Profiles imported before
    /// (same subscription URL, or same name and text) are not duplicated.
    pub async fn import_cvr(&self, state: &State) -> Result<Value, RpcError> {
        let dir = omm_config::host::cvr_data_dir().ok_or_else(|| RpcError::new(ErrorCode::NotFound, "no Clash Verge Rev profiles found"))?;
        let found = omm_config::cvr::read(&dir).map_err(cfg_err)?;
        let mut warnings = found.warnings;
        let (mut imported, mut skipped) = (Vec::new(), Vec::new());
        let mut autotune = Vec::new();
        let had_current = {
            let mut inner = self.inner.lock().await;
            let had_current = inner.store.current().is_some();
            let mut current = None;
            for p in found.profiles {
                let store = &inner.store;
                let dup = store.index.items.iter().find(|e| match (&e.source, &p.source) {
                    (Source::Remote { url: a, .. }, Source::Remote { url: b, .. }) => a == b,
                    (Source::Local, Source::Local) => e.name == p.name && store.text(&e.id).is_ok_and(|t| t == p.body),
                    _ => false,
                });
                if let Some(e) = dup {
                    if p.current {
                        current = Some(e.id.clone());
                    }
                    skipped.push(p.name);
                    continue;
                }
                autotune.extend(p.autotune_rules.iter().cloned());
                let id = inner.store.new_id();
                inner.store.write_text(&id, &p.body).map_err(cfg_err)?;
                for (file, text) in &p.overrides {
                    omm_config::paths::write_atomic(&self.paths.overrides(&id).join(file), text.as_bytes()).map_err(cfg_err)?;
                }
                inner.store.insert(Profile {
                    id: id.clone(),
                    name: p.name.clone(),
                    source: p.source,
                    updated: Some(profiles::now()),
                    interval_hours: p.interval_hours,
                    usage: None,
                    etag: None,
                    last_error: None,
                    draft: false,
                });
                if p.current {
                    current = Some(id);
                }
                imported.push(p.name);
            }
            if let Some(text) = found.global_merge {
                let path = self.paths.overrides(GLOBAL).join("merge.yaml");
                let ours = omm_config::paths::read_optional(&path).map_err(cfg_err)?.unwrap_or_default();
                if parse_mapping(&ours, "global/merge.yaml").is_ok_and(|m| m.is_empty()) {
                    omm_config::paths::write_atomic(&path, text.as_bytes()).map_err(cfg_err)?;
                } else {
                    warnings.push("global merge.yaml already has content; Clash Verge's global Merge was not copied over it".into());
                }
            }
            if let Some(id) = current {
                inner.store.index.current = Some(id);
            }
            inner.store.save().map_err(cfg_err)?;
            // site-autotune's picks become ordinary user rules: visible,
            // editable, and undoable through the journal like any other.
            let now = crate::problems::now_ms();
            for r in &autotune {
                let new = crate::user_rules::NewRule {
                    kind: r.kind,
                    value: r.value.clone(),
                    target: r.target.clone(),
                    note: None,
                    source: "site-autotune".into(),
                    test: None,
                    lifetime: Default::default(),
                };
                if inner.rules.find(r.kind, &r.value).map_err(db_err)?.is_none() {
                    inner.rules.upsert(new, now).map_err(db_err)?;
                }
            }
            had_current
        };
        tracing::info!(imported = imported.len(), skipped = skipped.len(), rules = autotune.len(), "imported Clash Verge profiles");
        if self.has_profile().await {
            if let Err(e) = self.apply(state).await {
                warnings.push(format!("apply: {}", e.message));
            } else if !had_current {
                crate::health::start_core_if_free(state).await;
            }
        }
        state.request_refresh();
        Ok(serde_json::json!({ "imported": imported, "skipped": skipped, "rules": autotune.len(), "warnings": warnings }))
    }

    /// Move site-autotune's `AUTO-*` rules out of every profile's rules
    /// override into the user's rules, then apply. For profiles imported
    /// before the import learned to do this; a second run finds nothing.
    pub async fn migrate_autotune(&self, state: &State) -> Result<Value, RpcError> {
        let moved = {
            let mut inner = self.inner.lock().await;
            let ids: Vec<String> = inner.store.index.items.iter().map(|p| p.id.clone()).collect();
            let now = crate::problems::now_ms();
            let mut moved = 0;
            for id in ids {
                let path = self.paths.overrides(&id).join("rules.yaml");
                let Some(text) = omm_config::paths::read_optional(&path).map_err(cfg_err)? else { continue };
                let (rest, rules) = omm_config::cvr::split_autotune(&text).map_err(cfg_err)?;
                if rules.is_empty() {
                    continue;
                }
                for r in &rules {
                    if inner.rules.find(r.kind, &r.value).map_err(db_err)?.is_none() {
                        let new = crate::user_rules::NewRule { kind: r.kind, value: r.value.clone(), target: r.target.clone(), note: None, source: "site-autotune".into(), test: None, lifetime: Default::default() };
                        inner.rules.upsert(new, now).map_err(db_err)?;
                        moved += 1;
                    }
                }
                omm_config::paths::write_atomic(&path, rest.unwrap_or_default().as_bytes()).map_err(cfg_err)?;
            }
            moved
        };
        if moved > 0 {
            self.apply(state).await?;
        }
        Ok(serde_json::json!({ "moved": moved }))
    }

    // ------------------------------------------------------------ user rules

    pub async fn rules(&self) -> Result<(Vec<crate::user_rules::Stored>, Vec<i64>), RpcError> {
        let inner = self.inner.lock().await;
        Ok((inner.rules.all().map_err(db_err)?, inner.status.orphans.clone()))
    }

    pub async fn rule_redirects(&self) -> Result<omm_config::nodes::Managed, RpcError> {
        let inner = self.inner.lock().await;
        inner.store.current().map(|p| omm_config::nodes::Managed::load(&self.paths, &p.id).map_err(cfg_err)).transpose().map(Option::unwrap_or_default)
    }

    pub async fn rule_history(&self, limit: usize) -> Result<Vec<crate::user_rules::Change>, RpcError> {
        self.inner.lock().await.rules.history(limit).map_err(db_err)
    }

    /// Change rules and apply. If the config cannot be applied, or a rule
    /// this change touched ends up without its target, the change is undone
    /// and nothing reaches the core.
    ///
    /// `strict` (save, edit) refuses targets the profile lacks; rollback and
    /// delete may leave orphans, which are skipped and flagged instead.
    pub async fn change_rules<T>(
        &self,
        state: &State,
        strict: bool,
        f: impl FnOnce(&mut crate::user_rules::Store) -> Result<(T, Vec<crate::user_rules::Change>), RpcError>,
    ) -> Result<(T, ApplyReport), RpcError> {
        let mut inner = self.inner.lock().await;
        let known = inner.targets.clone();
        let managed = inner.store.current().map(|p| omm_config::nodes::Managed::load(&self.paths, &p.id).map_err(cfg_err)).transpose()?.unwrap_or_default();
        let (value, changes) = f(&mut inner.rules)?;
        // Refuse unknown targets up front when we know the current profile.
        let unknown: Vec<&str> = changes
            .iter()
            .filter_map(|c| c.after.as_ref())
            .filter(|a| strict && a.rule.enabled)
            .map(|a| a.rule.target.as_str())
            .filter(|t| !known.is_empty() && !known.contains(&managed.target(t)))
            .collect();
        if !unknown.is_empty() {
            let msg = format!("no group or proxy named {} in the current profile", unknown.join(", "));
            if let Some(first) = changes.iter().map(|c| c.id).min() {
                inner.rules.discard_since(first).map_err(db_err)?;
            }
            return Err(RpcError::new(ErrorCode::NotFound, msg));
        }
        let first = changes.iter().map(|c| c.id).min();
        let touched: Vec<i64> = if strict { changes.iter().filter(|c| c.after.as_ref().is_some_and(|a| a.rule.enabled)).map(|c| c.rule_id).collect() } else { Vec::new() };

        let result = match self.apply_locked(&mut inner, state).await {
            Ok(r) if r.orphans.iter().any(|o| touched.contains(o)) => {
                let bad: Vec<String> = changes.iter().filter_map(|c| c.after.as_ref()).filter(|a| r.orphans.contains(&a.rule.id)).map(|a| a.rule.target.clone()).collect();
                Err(RpcError::new(ErrorCode::NotFound, format!("no group or proxy named {} in the current profile", bad.join(", "))))
            }
            other => other,
        };
        match result {
            Ok(report) => {
                state.set_config_status(inner.status.clone());
                Ok((value, report))
            }
            Err(e) => {
                if let Some(first) = first {
                    inner.rules.discard_since(first).map_err(db_err)?;
                    // Put the previous state back into the live config as well.
                    if let Err(again) = self.apply_locked(&mut inner, state).await {
                        tracing::warn!("re-apply after undo: {}", again.message);
                    }
                }
                inner.status.error = Some(e.message.clone());
                state.set_config_status(inner.status.clone());
                Err(e)
            }
        }
    }

    // ------------------------------------------------------------ settings

    pub async fn settings(&self) -> Settings {
        self.inner.lock().await.settings.clone()
    }

    /// Merge a JSON patch into the settings, save and apply (rolling back if
    /// the resulting config fails validation or reload).
    pub async fn set_settings(&self, state: &State, patch: Value) -> Result<ApplyReport, RpcError> {
        self.update_settings(state, |settings| {
            let mut current = serde_json::to_value(&*settings).map_err(internal)?;
            json_merge(&mut current, patch);
            *settings = serde_json::from_value(current).map_err(|e| RpcError::new(ErrorCode::BadRequest, e.to_string()))?;
            Ok(())
        })
        .await
    }

    /// Atomically read-modify-write `Settings`, apply, and roll back on failure.
    pub async fn update_settings(&self, state: &State, mutate: impl FnOnce(&mut Settings) -> Result<(), RpcError>) -> Result<ApplyReport, RpcError> {
        let mut inner = self.inner.lock().await;
        let old = inner.settings.clone();
        let mut next = old.clone();
        mutate(&mut next)?;
        next.save(&self.paths.settings()).map_err(cfg_err)?;
        inner.settings = next;
        if inner.store.current().is_none() {
            return Ok(ApplyReport { profile: None, groups: Vec::new(), orphans: Vec::new(), reloaded: false });
        }
        match self.apply_locked(&mut inner, state).await {
            Ok(report) => {
                state.set_config_status(inner.status.clone());
                Ok(report)
            }
            Err(e) => {
                inner.settings = old;
                let _ = inner.settings.save(&self.paths.settings());
                inner.status.error = Some(e.message.clone());
                state.set_config_status(inner.status.clone());
                Err(e)
            }
        }
    }

    /// Remember a runtime change so the next rebuild keeps it.
    pub async fn persist(&self, f: impl FnOnce(&mut Settings)) -> Result<(), RpcError> {
        let mut inner = self.inner.lock().await;
        f(&mut inner.settings);
        inner.settings.save(&self.paths.settings()).map_err(cfg_err)
    }

    // ------------------------------------------------------------ rollback

    pub fn snapshots(&self) -> Result<Vec<Snapshot>, RpcError> {
        self.runtime()?.snapshots().map_err(cfg_err)
    }

    /// Put a previous runtime config back (the newest when `name` is None).
    pub async fn rollback(&self, state: &State, name: Option<String>) -> Result<Value, RpcError> {
        let _guard = self.inner.lock().await;
        let runtime = self.runtime()?;
        let name = match name {
            Some(n) => n,
            None => runtime.snapshots().map_err(cfg_err)?.into_iter().next().map(|s| s.name).ok_or_else(|| RpcError::new(ErrorCode::NotFound, "no snapshots"))?,
        };
        let text = runtime.snapshot_text(&name).map_err(cfg_err)?;
        runtime.validate(&text).await.map_err(cfg_err)?;
        let live = runtime.install(&text).map_err(cfg_err)?;
        let reloaded = self.reload(state, &runtime, &live).await?;
        Ok(serde_json::json!({ "restored": name, "reloaded": reloaded }))
    }

    // ------------------------------------------------------------ startup

    /// Publish what we know on startup and generate a config if none exists.
    pub async fn init(&self, state: &State) {
        self.drop_stale_drafts().await;
        let has_profile = {
            let mut inner = self.inner.lock().await;
            inner.status.profile = inner.store.current().map(|p| ProfileRef { id: p.id.clone(), name: p.name.clone() });
            state.set_config_status(inner.status.clone());
            inner.store.current().is_some()
        };
        if has_profile && !self.paths.runtime_config().exists() && let Err(e) = self.apply(state).await {
            tracing::warn!("initial apply: {}", e.message);
        }
    }
}

fn should_notify_sub_fail(last: &mut HashMap<String, i64>, id: &str, ok: bool, now: i64) -> bool {
    if ok {
        last.remove(id);
        return false;
    }
    if last.get(id).is_some_and(|&t| now - t < SUB_FAIL_COOLDOWN_MS) {
        return false;
    }
    last.insert(id.to_owned(), now);
    true
}

/// Periodically refresh due subscriptions.
pub async fn auto_update(state: Arc<State>) {
    tokio::time::sleep(Duration::from_secs(30)).await;
    let mut last_fail_notice: HashMap<String, i64> = HashMap::new();
    loop {
        if !state.network_quiet() {
            let now = crate::problems::now_ms();
            for r in state.config.update(&state, None, false).await {
                if let Some(e) = r.error {
                    tracing::warn!(profile = %r.name, "auto-update failed: {e}");
                    if should_notify_sub_fail(&mut last_fail_notice, &r.id, false, now) {
                        state.notify(&format!("subscription:{}", r.id), "subscription", "normal", serde_json::json!({ "id": r.id, "name": r.name, "error": e }));
                    }
                } else {
                    should_notify_sub_fail(&mut last_fail_notice, &r.id, true, now);
                }
            }
            crate::notices::check_subscriptions(&state).await;
        }
        tokio::time::sleep(AUTO_UPDATE_EVERY).await;
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
struct FileStamp {
    mtime: SystemTime,
    len: u64,
}

fn stamp(path: &std::path::Path) -> Option<FileStamp> {
    let m = std::fs::metadata(path).ok()?;
    Some(FileStamp { mtime: m.modified().ok()?, len: m.len() })
}

/// Notice saves of local profile files (pasted into an editor, Ctrl+S) and
/// take them in without any further action from the user.
///
/// Polling keeps this free of inotify plumbing and copes with every way
/// editors save: in place, or a new file renamed over the old one.
/// Switch off temporary rules whose time is up (or whose boot is over),
/// then let the affected connections reconnect through the usual route.
pub async fn expire_rules(state: Arc<State>) {
    let boot = crate::user_rules::boot_id();
    let mut tick = tokio::time::interval(Duration::from_secs(30));
    loop {
        tick.tick().await;
        let now = crate::problems::now_ms();
        let Ok((rules, _)) = state.config.rules().await else { continue };
        let trials = state.autofix.lock().unwrap().trial_rules();
        let due: Vec<crate::user_rules::Stored> = rules.into_iter().filter(|s| s.expired(now, &boot) && !trials.contains(&s.rule.id)).collect();
        if due.is_empty() {
            continue;
        }
        let result = state
            .config
            .change_rules(&state, false, |store| {
                let mut changes = Vec::new();
                for s in &due {
                    let patch = crate::user_rules::Patch { enabled: Some(false), ..Default::default() };
                    if let Some((_, c)) = store.update(s.rule.id, patch, now).map_err(db_err)? {
                        changes.push(c);
                    }
                }
                Ok(((), changes))
            })
            .await;
        match result {
            Ok(((), report)) => {
                tracing::info!("switched off {} expired rule(s)", due.len());
                if report.reloaded {
                    for s in &due {
                        crate::route_check::close_matching(&state, &s.rule).await;
                    }
                }
            }
            Err(e) => tracing::warn!("expiring rules: {}", e.message),
        }
    }
}

pub async fn watch_files(state: Arc<State>) {
    let mut seen: HashMap<String, FileStamp> = HashMap::new();
    loop {
        let files = state.config.local_files().await;
        seen.retain(|id, _| files.iter().any(|(f, ..)| f == id));
        for (id, draft, stamp, from_rpc) in files {
            let Some(stamp) = stamp else { continue };
            // A draft saved before its first poll still counts as a save;
            // other files seen for the first time are just remembered.
            let changed = match seen.insert(id.clone(), stamp) {
                Some(old) => old != stamp && !from_rpc,
                None => draft && !from_rpc,
            };
            if changed {
                state.config.file_saved(&state, &id).await;
            }
        }
        tokio::time::sleep(FILE_POLL_EVERY).await;
    }
}

/// Download through our own core when it runs: the subscription host may be
/// unreachable directly.
pub(crate) fn proxy_of(state: &State) -> Option<String> {
    let s = state.status();
    (s.core.running && s.core.mixed_port > 0).then(|| format!("http://127.0.0.1:{}", s.core.mixed_port))
}

fn host_of(url: &str) -> String {
    url.split_once("://").map_or(url, |(_, r)| r).split(['/', '?', '#', ':']).next().unwrap_or("profile").to_owned()
}

pub(crate) fn json_merge(dst: &mut Value, src: Value) {
    match (dst, src) {
        (Value::Object(d), Value::Object(s)) => {
            for (k, v) in s {
                json_merge(d.entry(k).or_insert(Value::Null), v);
            }
        }
        (d, s) => *d = s,
    }
}

/// Manual YAML override files inside `dir` that contain actual content
/// (ignoring missing, empty, comment-only, or `{}` stubs created by `touch`).
fn active_overrides(dir: &std::path::Path) -> Vec<String> {
    const FILES: &[&str] = &["merge.yaml", "rules.yaml", "proxies.yaml", "groups.yaml"];
    FILES
        .iter()
        .filter(|name| {
            let Ok(text) = std::fs::read_to_string(dir.join(name)) else { return false };
            let trimmed = text.trim();
            !trimmed.is_empty() && !parse_mapping(trimmed, name).is_ok_and(|m| m.is_empty())
        })
        .map(|name| (*name).to_owned())
        .collect()
}

pub fn cfg_err(e: omm_config::Error) -> RpcError {
    use omm_config::Error as E;
    let code = match &e {
        E::Rejected(_) | E::Yaml { .. } => ErrorCode::Config,
        E::Fetch(_) => ErrorCode::Fetch,
        E::NoProfile(_) => ErrorCode::NotFound,
        E::Invalid(_) => ErrorCode::BadRequest,
        E::Io { .. } => ErrorCode::Internal,
    };
    RpcError::new(code, e.to_string())
}

pub fn db_err(e: impl std::fmt::Display) -> RpcError {
    RpcError::new(ErrorCode::Internal, format!("database: {e}"))
}

fn internal(e: impl std::fmt::Display) -> RpcError {
    RpcError::new(ErrorCode::Internal, e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn host_names() {
        assert_eq!(host_of("https://sub.example.com:8443/api?token=x"), "sub.example.com");
        assert_eq!(host_of("http://a.b/c"), "a.b");
    }

    #[test]
    fn settings_patch_merges_nested() {
        let mut v = serde_json::json!({"tun": {"enable": true, "stack": "gvisor"}, "mixed-port": 7897});
        json_merge(&mut v, serde_json::json!({"tun": {"enable": false}}));
        assert_eq!(v, serde_json::json!({"tun": {"enable": false, "stack": "gvisor"}, "mixed-port": 7897}));
    }

    #[tokio::test]
    async fn exports_the_chosen_profile_without_applying_it() {
        use omm_config::rules::MatchKind;

        let dir = tempfile::tempdir().unwrap();
        let paths = Paths::new(dir.path().join("data"));
        let manager = Manager::open(paths.clone(), None).unwrap();
        let original = "# Original subscription\nproxy-groups: [{name: chosen, type: select, proxies: [DIRECT]}]\nrules: ['MATCH,chosen']\n";
        let chosen = {
            let mut inner = manager.inner.lock().await;
            let active = inner.store.create_draft("Active").unwrap();
            inner.store.write_text(&active.id, "rules: ['MATCH,REJECT']\n").unwrap();
            inner.store.get_mut(&active.id).unwrap().draft = false;
            inner.store.select(&active.id).unwrap();

            let chosen = inner.store.create_draft("Chosen").unwrap().id;
            inner.store.write_text(&chosen, original).unwrap();
            let profile = inner.store.get_mut(&chosen).unwrap();
            profile.draft = false;
            profile.source = Source::Remote { url: "https://example.test/subscription".into(), user_agent: None };
            inner.settings.rule_sets.push(omm_config::rule_sets::catalog("geosite:telegram").unwrap());
            for (value, target, source) in [
                ("manual.example", "chosen", "user"),
                ("auto.example", "chosen", crate::autofix::SOURCE),
                ("missing.example", "missing-group", "user"),
            ] {
                inner.rules.upsert(crate::user_rules::NewRule {
                    kind: MatchKind::Domain,
                    value: value.into(),
                    target: target.into(),
                    source: source.into(),
                    note: None,
                    test: None,
                    lifetime: Default::default(),
                }, 1).unwrap();
            }
            chosen
        };
        let scope = paths.overrides(&chosen);
        std::fs::create_dir(&scope).unwrap();
        std::fs::write(paths.overrides(GLOBAL).join("merge.yaml"), "dns: {enable: true}\n").unwrap();
        std::fs::write(scope.join("merge.yaml"), "dns: {nameserver: [1.1.1.1]}\n").unwrap();
        std::fs::write(scope.join("rules.yaml"), "prepend: ['DOMAIN,override.example,chosen']\n").unwrap();

        let before = manager.list().await;
        let dest = dir.path().join("Профиль с пробелом.yaml");
        manager.export_profile(&chosen, ProfileExportMode::Original, &dest).await.unwrap();
        assert_eq!(std::fs::read_to_string(&dest).unwrap(), original);

        let report = manager.export_profile(&chosen, ProfileExportMode::Effective, &dest).await.unwrap();
        assert_eq!(report["skipped_rules"], 1);
        let text = std::fs::read_to_string(&dest).unwrap();
        let config = parse_mapping(&text, "exported").unwrap();
        assert_eq!(config["dns"]["enable"].as_bool(), Some(true));
        assert_eq!(config["dns"]["nameserver"][0].as_str(), Some("1.1.1.1"));
        assert_eq!(config["rule-providers"]["geosite-telegram"]["type"].as_str(), Some("http"));
        let rules: Vec<_> = config["rules"].as_sequence().unwrap().iter().filter_map(omm_config::yaml::Value::as_str).collect();
        assert_eq!(rules, ["DOMAIN,manual.example,chosen", "DOMAIN,auto.example,chosen", "DOMAIN,override.example,chosen", "MATCH,chosen"]);
        assert_eq!(std::fs::metadata(&dest).unwrap().permissions().mode() & 0o777, 0o600);
        assert_eq!(manager.list().await, before);
        assert_eq!(std::fs::read_to_string(paths.profile(&chosen)).unwrap(), original);
        assert!(!paths.runtime_config().exists());

        // Missing directory or directory path returns BadRequest, not Internal.
        let missing = dir.path().join("no-such-dir").join("out.yaml");
        assert_eq!(manager.export_profile(&chosen, ProfileExportMode::Original, &missing).await.unwrap_err().code, ErrorCode::BadRequest);
        assert_eq!(manager.export_profile(&chosen, ProfileExportMode::Original, dir.path()).await.unwrap_err().code, ErrorCode::BadRequest);
    }

    #[tokio::test]
    async fn set_settings_and_select_roll_back_when_validation_fails() {
        let dir = tempfile::tempdir().unwrap();
        let bin = dir.path().join("fake-mihomo");
        std::fs::write(&bin, "#!/bin/sh\nexit 1\n").unwrap();
        std::fs::set_permissions(&bin, std::fs::Permissions::from_mode(0o755)).unwrap();
        let paths = Paths::new(dir.path().join("data"));
        paths.ensure().unwrap();
        let state = State::new(
            mihomo_api::Client::new(dir.path().join("core.sock")),
            Manager::open(paths.clone(), Some(bin)).unwrap(),
            omm_problems::Collector::open(&dir.path().join("problems.db")).unwrap(),
            crate::system_proxy::Manager::open(dir.path().join("proxy.json")).unwrap(),
        );
        let (a_id, b_id) = {
            let mut inner = state.config.inner.lock().await;
            let a = inner.store.create_draft("A").unwrap().id;
            inner.store.write_text(&a, "rules: ['MATCH,DIRECT']\n").unwrap();
            inner.store.get_mut(&a).unwrap().draft = false;
            inner.store.select(&a).unwrap();
            let b = inner.store.create_draft("B").unwrap().id;
            inner.store.write_text(&b, "rules: ['MATCH,DIRECT']\n").unwrap();
            inner.store.get_mut(&b).unwrap().draft = false;
            inner.store.save().unwrap();
            (a, b)
        };

        // set_settings must restore both memory and settings.yaml when mihomo -t rejects.
        assert!(state.config.set_settings(&state, serde_json::json!({ "mixed-port": 9999 })).await.is_err());
        assert_eq!(state.config.settings().await.mixed_port, Settings::default().mixed_port);
        assert_eq!(Settings::load(&paths.settings()).unwrap().mixed_port, Settings::default().mixed_port);

        // select must restore previous active profile when mihomo -t rejects.
        assert!(state.config.select(&state, &b_id).await.is_err());
        assert_eq!(state.config.inner.lock().await.store.index.current.as_deref(), Some(a_id.as_str()));
    }

    #[tokio::test]
    async fn edit_profile_updates_meta_clears_etag_and_rejects_local_url() {
        let dir = tempfile::tempdir().unwrap();
        let paths = Paths::new(dir.path().join("data"));
        paths.ensure().unwrap();
        let state = State::new(
            mihomo_api::Client::new(dir.path().join("core.sock")),
            Manager::open(paths, None).unwrap(),
            omm_problems::Collector::open(&dir.path().join("problems.db")).unwrap(),
            crate::system_proxy::Manager::open(dir.path().join("proxy.json")).unwrap(),
        );
        let (local_id, remote_id) = {
            let mut inner = state.config.inner.lock().await;
            let lid = inner.store.create_draft("Local").unwrap().id;
            inner.store.get_mut(&lid).unwrap().draft = false;
            inner.store.select(&lid).unwrap();
            let rid = "sub1".to_owned();
            inner.store.index.items.push(profiles::Profile {
                id: rid.clone(),
                name: "Sub".into(),
                source: profiles::Source::Remote { url: "https://old.example/sub".into(), user_agent: Some("old-ua".into()) },
                updated: Some(100),
                interval_hours: Some(12),
                usage: None,
                etag: Some("\"v1\"".into()),
                last_error: None,
                draft: false,
            });
            inner.store.save().unwrap();
            (lid, rid)
        };

        // Local profile: rename works and updates active status; URL edit is rejected.
        state.config.edit_profile(&state, &local_id, Some("Renamed Local".into()), None, None, None).await.unwrap();
        assert_eq!(state.status().config.profile.as_ref().map(|p| p.name.as_str()), Some("Renamed Local"));
        let err = state.config.edit_profile(&state, &local_id, None, Some("https://bad.example".into()), None, None).await.unwrap_err();
        assert_eq!(err.code, ErrorCode::BadRequest);

        // Remote profile: URL change clears etag, explicit None clears user_agent and interval_hours.
        state.config.edit_profile(&state, &remote_id, Some("New Sub".into()), Some("https://new.example/sub".into()), Some(None), Some(None)).await.unwrap();
        let snap = state.config.profiles_snapshot().await;
        let sub = snap.into_iter().find(|p| p.id == remote_id).unwrap();
        assert_eq!(sub.name, "New Sub");
        assert_eq!(sub.etag, None);
        assert_eq!(sub.interval_hours, None);
        assert_eq!(sub.source, profiles::Source::Remote { url: "https://new.example/sub".into(), user_agent: None });

        // Empty name rejected.
        let err = state.config.edit_profile(&state, &remote_id, Some("   ".into()), None, None, None).await.unwrap_err();
        assert_eq!(err.code, ErrorCode::BadRequest);
    }

    #[test]
    fn active_overrides_ignores_empty_and_comment_only_files() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("merge.yaml"), "").unwrap();
        std::fs::write(dir.path().join("rules.yaml"), "# comment only\n   \n").unwrap();
        std::fs::write(dir.path().join("proxies.yaml"), "{}\n").unwrap();
        std::fs::write(dir.path().join("nodes.yaml"), "nodes:\n  a: {}\n").unwrap();
        assert!(active_overrides(dir.path()).is_empty());

        std::fs::write(dir.path().join("merge.yaml"), "dns:\n  enable: true\n").unwrap();
        std::fs::write(dir.path().join("groups.yaml"), "invalid: [yaml").unwrap();
        assert_eq!(active_overrides(dir.path()), vec!["merge.yaml", "groups.yaml"]);
    }

    #[test]
    fn sub_fail_cooldown_throttles_and_resets_on_success() {
        let mut last = HashMap::new();
        assert!(should_notify_sub_fail(&mut last, "p1", false, 1_000));
        assert!(!should_notify_sub_fail(&mut last, "p1", false, 1_000 + 10 * 60_000));
        assert!(should_notify_sub_fail(&mut last, "p1", false, 1_000 + SUB_FAIL_COOLDOWN_MS));
        // Success resets the cooldown so a later failure alerts right away.
        assert!(!should_notify_sub_fail(&mut last, "p1", true, 2_000 + SUB_FAIL_COOLDOWN_MS));
        assert!(should_notify_sub_fail(&mut last, "p1", false, 3_000 + SUB_FAIL_COOLDOWN_MS));
    }
}
