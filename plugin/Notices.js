.pragma library

// Desktop notification text for a daemon notice. The daemon says what
// happened; wording lives here so it follows the panel's language.
// `t` is I18n.t, `clock(ms)` formats a time of day.

function delayOf(fix, target) {
  var r = (fix.results || []).filter(function(o) { return o.target === target })[0]
  return r && r.delay ? r.delay : 0
}

function minutesLeft(fix, now) {
  return Math.max(1, Math.round(((fix.ends_at || now) - now) / 60000))
}

function autofix(fix, t, clock) {
  var host = fix.host
  if (fix.error) return { title: t("afTitleError").arg(host), body: fix.error, click: t("afClickDefault") }
  switch (fix.state) {
  case "trial":
    return {
      title: t("afTitleTrial").arg(host).arg(fix.target),
      body: t("afBodyTrial").arg(fix.was || "DIRECT").arg(fix.failures).arg(fix.target).arg(delayOf(fix, fix.target)).arg(clock(fix.ends_at)),
      click: t("afClickTrial")
    }
  case "found":
    return {
      title: t("afTitleFound").arg(host).arg(fix.was || "DIRECT"),
      body: t("afBodyFound").arg(fix.target).arg(delayOf(fix, fix.target)),
      click: t("afClickFound")
    }
  case "pinned":
    return { title: t("afTitlePinned").arg(host).arg(fix.target), body: t("afBodyPinned").arg(fix.trial_ok), click: t("afClickDefault"), transient: true, timeout: 5000 }
  case "rolled_back":
    var failed = (fix.tried || [])[(fix.tried || []).length - 1] || ""
    return {
      title: t("afTitleRolled").arg(host).arg(failed),
      body: fix.target ? t("afBodyRolled").arg(fix.target) : t("afBodyRolledNone"),
      click: fix.target ? t("afClickRolled") : t("afClickDefault")
    }
  case "unreachable":
    return { title: t("afTitleUnreachable").arg(host), body: t("afBodyUnreachable"), click: t("afClickDefault") }
  case "reverted":
    return { title: t("afTitleReverted").arg(host).arg(fix.was), body: t("afBodyReverted").arg(fix.target), click: t("afClickDefault"), transient: true, timeout: 5000 }
  }
  return null
}

// 1.2 ГБ, without the panel's Service at hand.
function bytes(n, t) {
  var u = ["B", "KB", "MB", "GB", "TB"], i = 0
  n = Number(n) || 0
  while (n >= 1024 && i < u.length - 1) { n /= 1024; i++ }
  return (i === 0 ? n.toFixed(0) : n.toFixed(1)) + " " + t("unit" + u[i])
}

function names(list) { return (list || []).map(function(p) { return p[0] }).join(", ") }

function listPreview(items, max, t) {
  var list = items || []
  if (list.length <= max) return list.join(", ")
  return t("nAndMore").arg(list.slice(0, max).join(", ")).arg(list.length - max)
}

function text(n, t, clock) {
  var d = n.data || {}
  switch (n.kind) {
  case "autofix":
    return autofix(d, t, clock)
  case "autofix_batch":
    var afItems = d.items || []
    var afParts = afItems.map(function(i) { return i.target ? i.host + " → " + i.target : i.host })
    return {
      title: t("nAutofixBatch").arg(d.count || afItems.length),
      body: listPreview(afParts, 3, t),
      click: t("afClickDefault")
    }
  case "core_down":
    return {
      title: d.restarting ? t("nCoreRestarting").arg(d.restart_count + 1) : t("nCoreDown"),
      body: t("nCoreDownBody"),
      click: t("nClickCore")
    }
  case "core_up":
    return { title: t("nCoreUp"), body: t("nCoreUpBody"), click: "", transient: true, timeout: 5000 }
  case "dead_group":
    return { title: t("nDeadGroup").arg(d.group), body: t("nDeadGroupBody").arg(d.nodes).arg(d.group).arg(d.rules).arg(d.connections), click: t("nClickGroup") }
  case "dead_groups":
    var gList = (d.groups || []).map(function(g) { return g.name })
    var gTotal = d.total_groups || gList.length
    var strictList = d.strict || []
    if (d.all_nodes) {
      var allBody = t("nAllNodesDownBody").arg(d.total_nodes || d.dead_nodes || 0).arg(gTotal)
      if (strictList.length > 0) allBody += " " + t("nAllNodesStrict").arg(listPreview(strictList, 3, t))
      return { title: t("nAllNodesDown"), body: allBody, click: t("nClickGroup") }
    }
    var summary = listPreview(gList, 3, t)
    var gBody = (d.connections || 0) > 0 ? t("nDeadGroupsBody").arg(summary).arg(d.connections) : summary
    return { title: t("nDeadGroups").arg(gTotal), body: gBody, click: t("nClickGroup") }
  case "strict_down":
    var hostCount = (d.hosts || []).length
    return {
      title: t("nStrictDown").arg(d.group),
      body: hostCount > 0 ? t("nStrictDownBody").arg(d.nodes).arg(hostCount) : t("nStrictDownBodyIdle").arg(d.nodes),
      click: t("nClickStrict")
    }
  case "strict_up":
    return { title: t("nStrictUp").arg(d.group), body: t("nStrictUpBody").arg(Math.max(1, Math.round((d.down_ms || 0) / 60000))), click: "", transient: true, timeout: 5000 }
  case "group_alive":
    return {
      title: t("nGroupAlive").arg(d.group),
      body: (d.down_ms || 0) >= 60000 ? t("nDownFor").arg(Math.max(1, Math.round(d.down_ms / 60000))) : "",
      click: "",
      transient: true,
      timeout: 4500
    }
  case "groups_alive":
    return {
      title: d.all_nodes ? t("nAllNodesUp") : t("nGroupsAlive"),
      body: (d.down_ms || 0) >= 60000 ? t("nDownFor").arg(Math.max(1, Math.round(d.down_ms / 60000))) : "",
      click: "",
      transient: true,
      timeout: 4500
    }
  case "subscription":
    return { title: t("nSubFailed").arg(d.name), body: t("nSubFailedBody").arg(d.error || ""), click: t("afClickDefault") }
  case "subscription_quota":
    return {
      title: (d.exhausted ? t("nSubExhausted") : t("nSubQuota")).arg(d.name),
      body: t("nSubQuotaBody").arg(bytes(d.used, t)).arg(bytes(d.total, t)).arg(d.percent || 0),
      click: t("afClickDefault")
    }
  case "subscription_expiry":
    return {
      title: (d.expired ? t("nSubExpired") : t("nSubExpiry")).arg(d.name),
      body: d.expired ? t("nSubExpiredBody") : t("nSubExpiryBody").arg(d.days_left || 0),
      click: t("afClickDefault")
    }
  case "orphans":
    var gone = []
    ;(d.rules || []).forEach(function(r) { if (gone.indexOf(r.target) === -1) gone.push(r.target) })
    return { title: t("nOrphans").arg((d.rules || []).length), body: t("nOrphansBody").arg(gone.join(", ")), click: t("nClickFix") }
  case "saved":
    return { title: t("nSaved"), body: d.line || "", click: t("nClickSaved"), transient: true, timeout: 5000 }
  case "traffic_spike":
    return {
      title: t("nTrafficSpike").arg(d.app).arg(bytes(d.bytes, t)),
      body: d.new ? t("nTrafficSpikeNew").arg(names(d.domains)) : t("nTrafficSpikeBody").arg(bytes(d.usual_per_hour, t)).arg(Math.round(d.bytes / Math.max(d.usual_per_hour, 1))).arg(names(d.domains)),
      click: t("afClickDefault")
    }
  case "traffic_route":
    return { title: t("nTrafficRoute").arg(d.app).arg(bytes(d.proxied, t)), body: t("nTrafficRouteBody").arg(names(d.groups)), click: t("afClickDefault") }
  case "core_update":
    return { title: t("nCoreUpdate").arg(d.latest), body: t("nCoreUpdateBody").arg(d.current || "—"), click: t("nOpenCoreSettings"), transient: true, timeout: 7000 }
  case "window_unknown":
    return { title: t("nWindowUnknown"), body: t("nWindowUnknownBody"), click: "", transient: true, timeout: 5000 }
  }
  return null
}

// Notification volume presets (keys match Automation.notify fields).
var PRESETS = {
  critical: { core: true, strict: true, dead_group: false, subscription: true, orphans: false, autofix: false, saved: false, traffic: false, updates: false, verbose_autofix: false },
  balanced: { core: true, strict: true, dead_group: true, subscription: true, orphans: true, autofix: true, saved: true, traffic: false, updates: true, verbose_autofix: false },
  detailed: { core: true, strict: true, dead_group: true, subscription: true, orphans: true, autofix: true, saved: true, traffic: true, updates: true, verbose_autofix: true },
  off:      { core: false, strict: false, dead_group: false, subscription: false, orphans: false, autofix: false, saved: false, traffic: false, updates: false, verbose_autofix: false }
}

var PRESET_KEYS = ["core", "strict", "dead_group", "subscription", "orphans", "autofix", "saved", "traffic", "updates", "verbose_autofix"]

function presetValues(name, currentNotify) {
  var p = PRESETS[name]
  if (!p) return null
  var out = Object.assign({}, p)
  if (currentNotify && currentNotify.muted_until !== undefined) out.muted_until = currentNotify.muted_until
  return out
}

function detectPreset(notify) {
  if (!notify) return "balanced"
  var names = ["critical", "balanced", "detailed", "off"]
  for (var i = 0; i < names.length; i++) {
    var p = PRESETS[names[i]]
    var same = true
    for (var k = 0; k < PRESET_KEYS.length; k++) {
      var key = PRESET_KEYS[k]
      var defVal = PRESETS.balanced[key]
      var curVal = notify[key] === undefined ? defVal : !!notify[key]
      if (curVal !== p[key]) { same = false; break }
    }
    if (same) return names[i]
  }
  return ""
}

function isMuted(notify, nowMs) {
  if (!notify || notify.muted_until === null || notify.muted_until === undefined) return false
  if (notify.muted_until === 0) return true
  var now = nowMs === undefined ? Date.now() : nowMs
  return now < notify.muted_until
}

function glyph(n, icons) {
  if (!icons) return ""
  switch (n.kind) {
  case "core_down": return icons.shieldAlert || ""
  case "core_up": return icons.statusCheck || icons.shield || ""
  case "dead_group": case "dead_groups": case "group_alive": case "groups_alive": return icons.unplug || ""
  case "strict_down": return icons.lock || ""
  case "strict_up": return icons.lockOpen || ""
  case "autofix": case "autofix_batch": return icons.sparkles || ""
  case "subscription": case "subscription_quota": case "subscription_expiry": return icons.profiles || ""
  case "orphans": return icons.orphan || ""
  case "traffic_spike": case "traffic_route": return icons.traffic || ""
  case "core_update": return icons.down || ""
  case "saved": return icons.check || ""
  default: return icons.shield || ""
  }
}

// Inline buttons for `omarchy-notification-send --action` (at most 3; #1 runs on card click).
function actions(n, t) {
  var d = n.data || {}
  var open = { label: t("nActOpen"), ipc: ["openNotice", n.key] }
  switch (n.kind) {
  case "dead_groups":
  case "dead_group":
  case "strict_down":
    return [
      open,
      { label: t("nActRecheck"), ipc: ["noticeAction", "recheck", n.key] },
      { label: t("nActMute1h"), ipc: ["noticeAction", "mute60", n.key] }
    ]
  case "autofix":
    if (!d.host) return []
    if (d.state === "trial") {
      return [
        open,
        { label: t("afPin"), ipc: ["noticeAction", "pin", d.host] },
        { label: t("afUndo"), ipc: ["noticeAction", "undo", d.host] }
      ]
    }
    if (d.state === "found" && d.target) {
      return [
        open,
        { label: t("nActApply"), ipc: ["noticeAction", "apply", d.host] },
        { label: t("afNotNow"), ipc: ["noticeAction", "dismiss", d.host] }
      ]
    }
    return []
  case "autofix_batch":
    return [
      open,
      { label: t("nActMute1h"), ipc: ["noticeAction", "mute60", n.key] }
    ]
  case "core_down":
    return [
      open,
      { label: t("nRestart"), ipc: ["noticeAction", "restart_core", "core"] }
    ]
  case "subscription":
    if (!d.id) return [open]
    return [
      open,
      { label: t("nRetry"), ipc: ["noticeAction", "retry_sub", String(d.id)] },
      { label: t("nActMute1h"), ipc: ["noticeAction", "mute60", n.key] }
    ]
  case "saved":
    if (!d.rule_id) return []
    return [
      open,
      { label: t("afUndo"), ipc: ["noticeAction", "undo_saved", String(d.rule_id)] }
    ]
  }
  return []
}

// Build `omarchy-notification-send` argv with glyph, transient/timeout and inline actions.
function command(n, txt, replace, icons, t) {
  var cmd = ["omarchy-notification-send", "--app-name", "Mihomo", "-u", n.urgency || "normal", "-r", String(replace || 0), "-p"]
  var g = glyph(n, icons)
  if (g) cmd.push("-g", g)
  if (txt.transient) cmd.push("--transient")
  if (txt.timeout > 0) cmd.push("-t", String(txt.timeout))
  var acts = t ? actions(n, t) : []
  var body = txt.body || ""
  if (acts.length === 0 && txt.click) body = body ? body + "\n" + txt.click : txt.click
  cmd.push(txt.title, body)
  if (acts.length > 0) {
    for (var i = 0; i < acts.length; i++) {
      cmd.push("--action", acts[i].label, "omarchy-shell", "-q", "vornashev.omarchy-mihomo")
      for (var j = 0; j < acts[i].ipc.length; j++) cmd.push(acts[i].ipc[j])
    }
  } else {
    cmd.push("--exec", "omarchy-shell", "-q", "vornashev.omarchy-mihomo", "openNotice", n.key)
  }
  return cmd
}
