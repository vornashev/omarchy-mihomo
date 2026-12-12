import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons as Commons
import "Notices.js" as Notices

// Connection to omarchy-mihomod: one unix socket, newline-delimited JSON.
// Requests carry an id and get a callback; the daemon pushes `status`,
// `problems`, and (while a page needs them) `traffic` and `logs` events.
// All routing logic lives in the daemon; this object only mirrors state.
Item {
  id: root

  property var settings: ({})
  property bool panelVisible: false
  onPanelVisibleChanged: {
    if (panelVisible) probeRuntime()
    if (connected) subscribe()
    if (!panelVisible) traffic = { up: 0, down: 0 }
  }

  readonly property string socketPath: {
    var custom = settings && settings.socketPath ? String(settings.socketPath) : ""
    if (custom !== "") return custom
    var runtime = Quickshell.env("XDG_RUNTIME_DIR") || ("/run/user/" + (Quickshell.env("UID") || "1000"))
    return runtime + "/omarchy-mihomo/daemon.sock"
  }

  // ---------------------------------------------------------------- state

  readonly property bool connected: sock.connected
  property var status: null
  property string pluginVersion: ""
  readonly property string daemonVersion: status && status.daemon_version ? String(status.daemon_version) : ""
  readonly property bool versionSkew: pluginVersion !== "" && daemonVersion !== "" && pluginVersion !== daemonVersion
  readonly property bool coreRunning: !!(status && status.core && status.core.running)
  onCoreRunningChanged: if (!coreRunning) traffic = { up: 0, down: 0 }
  readonly property string mode: status && status.core && status.core.mode ? status.core.mode : ""
  readonly property bool tun: !!(status && status.core && status.core.tun)
  readonly property var systemProxyStatus: status && status.system_proxy ? status.system_proxy : null
  readonly property bool systemProxy: !!(systemProxyStatus && systemProxyStatus.enabled)
  readonly property bool systemProxyWanted: !!(systemProxyStatus && systemProxyStatus.wanted)
  readonly property bool systemProxyAvailable: !!(systemProxyStatus && systemProxyStatus.available)
  readonly property string systemProxyError: systemProxyStatus && systemProxyStatus.error ? systemProxyStatus.error : ""
  property bool systemProxyBusy: false
  signal systemProxyFailed(string message)

  function toggleSystemProxy() {
    if (systemProxyBusy || !connected) return
    systemProxyBusy = true
    request("system_proxy.set", { enable: !(systemProxy || systemProxyWanted) }, function(r, err) {
      systemProxyBusy = false
      if (r && root.status) {
        var next = Object.assign({}, root.status)
        next.system_proxy = r
        root.status = next
      }
      if (err) root.systemProxyFailed(err.message)
    }, true)
  }
  // TUN is on in the settings, yet the core runs without it.
  readonly property var tunIssue: status && status.core && status.core.tun_issue ? status.core.tun_issue : null
  // Setup problems, each with the fix the daemon offers.
  readonly property var issues: status && status.issues ? status.issues : []
  // Fix ids running now.
  property var fixing: ({})

  function setFixing(id, on) { var f = Object.assign({}, fixing); if (on) f[id] = true; else delete f[id]; fixing = f }

  // Unprivileged fixes run in the daemon; the others need sudo, so they run
  // as `omm fix` in Omarchy's floating terminal, where sudo can ask.
  function runFix(fix) {
    if (fix.privileged) {
      // A source install lives in ~/.local/bin, a package in the PATH.
      var findOmm = 'omm="$HOME/.local/bin/omm"; [[ -x $omm ]] || omm=omm; '
      var args = fix.id === "migrate_cvr" ? "migrate cvr" : "fix " + fix.id
      var command = '"$omm" ' + args
      if (fix.id === "setcap") {
        var setup = '"$HOME/.config/omarchy/plugins/vornashev.omarchy-mihomo/packaging/tun-dns.sh"'
        command = 'setup=' + setup + '; if [[ -f $setup ]]; then bash "$setup" panel "$omm"; else ' + command + '; fi'
      }
      Quickshell.execDetached(["omarchy-launch-floating-terminal-with-presentation", findOmm + command])
      return
    }
    setFixing(fix.id, true)
    request("health.fix", { id: fix.id }, function(r, err) {
      setFixing(fix.id, false)
      Quickshell.execDetached(["notify-send", "-a", "Mihomo", "-u", err ? "critical" : "normal", MihomoI18n.t("fix_" + fix.id), err ? err.message : MihomoI18n.t("fixDone")])
    }, true)
  }
  readonly property string profileName: status && status.config && status.config.profile ? status.config.profile.name : ""
  readonly property var orphans: status && status.config && status.config.orphans ? status.config.orphans : []
  readonly property string configError: status && status.config && status.config.error ? status.config.error : ""

  property var problemCounts: ({ "new": 0, "visible": 0, "hidden": 0 })
  readonly property int newProblems: problemCounts && problemCounts["new"] ? problemCounts["new"] : 0
  // Bumped whenever the daemon recorded failures, so open lists refresh.
  property int problemsRevision: 0

  property var traffic: ({ up: 0, down: 0 })
  property var logLines: []
  readonly property int maxLogLines: 400

  // Extra topics wanted by open pages (traffic, logs).
  property var extraTopics: []

  // Autofixes by host (`autofix.list` shape), kept live by `autofix` events.
  property var fixes: ({})
  // Fixes that want attention: on trial, found, rolled back.
  readonly property int autofixActive: {
    var n = 0
    for (var h in fixes) if (["trial", "found", "rolled_back"].indexOf(fixes[h].state) !== -1) n++
    return n
  }
  property var automation: null
  // Latest notices by key; the popup opened from a notification reads them.
  property var notices: ({})
  // Ordered notice history (newest first) for the in-panel inbox.
  property var noticeList: []
  property int unreadNotices: 0
  property real noticesSeenAt: 0
  property real muteClock: Date.now()
  readonly property bool noticesMuted: !!automation && Notices.isMuted(automation.notify, muteClock)
  // The panel shows this notice right now; no toast for it.
  property string noticeOnScreen: ""
  readonly property string watching: panelVisible ? noticeOnScreen : ""
  property string watched: ""
  onWatchingChanged: { Toasts.watch(watched, watching); watched = watching }
  Component.onDestruction: Toasts.watch(watched, "")
  signal noticeArrived(var notice)

  Timer {
    interval: 60000
    running: !!(root.automation && root.automation.notify && root.automation.notify.muted_until > 0)
    repeat: true
    onTriggered: root.muteClock = Date.now()
  }

  function loadAutofix() {
    request("autofix.list", null, function(r) {
      if (!r) return
      var next = {}
      for (var i = 0; i < r.length; i++) next[r[i].host] = r[i]
      root.fixes = next
    }, true)
    request("automation.get", null, function(r) {
      if (r) {
        root.muteClock = Date.now()
        root.automation = r
      }
    }, true)
    loadNotices()
  }

  property string noticesError: ""
  property bool noticesLoading: false
  property int noticesRequest: 0
  function loadNotices() {
    var serial = ++noticesRequest
    noticesLoading = true
    request("notices.list", null, function(r, err) {
      if (serial !== root.noticesRequest) return
      root.noticesLoading = false
      root.noticesError = err ? err.message : (!r ? MihomoI18n.t("loadFailed") : "")
      if (!r) return
      var items = Array.isArray(r.items) ? r.items : []
      root.noticeList = items
      root.unreadNotices = r.unread || 0
      root.noticesSeenAt = r.seen_at || 0
      var map = Object.assign({}, root.notices)
      for (var i = 0; i < items.length; i++) map[items[i].key] = items[i]
      root.notices = map
    }, true)
  }

  function markNoticesSeen() {
    request("notices.mark_seen", null, function(r) {
      if (!r) return
      root.unreadNotices = 0
      root.noticesSeenAt = r.seen_at || Date.now()
    }, true)
  }

  function clearNotices(done) {
    request("notices.clear", null, function(r, err) {
      if (!err) {
        root.noticesRequest++
        root.noticesLoading = false
        root.noticesError = ""
        root.noticeList = []
        root.unreadNotices = 0
        root.noticesSeenAt = Date.now()
      }
      if (done) done(err)
    })
  }

  function muteNotices(params, callback) {
    request("notices.mute", params, function(r, err) {
      if (!err && r) {
        root.muteClock = Date.now()
        root.automation = r
      }
      if (callback) callback(r, err)
    }, true)
  }

  // Short transient desktop confirmation for actions triggered from a toast button.
  function quickToast(title, body, glyph) {
    var cmd = ["omarchy-notification-send", "--app-name", "Mihomo", "-u", "low", "--transient", "-t", "3500"]
    if (glyph) cmd.push("-g", glyph)
    cmd.push(title, body || "")
    Quickshell.execDetached(cmd)
  }

  function setFix(fix) {
    var next = Object.assign({}, fixes)
    if (fix.state === "dismissed") delete next[fix.host]
    else next[fix.host] = fix
    fixes = next
  }

  // Notices the plugin raises itself (saved rule, unknown window).
  function raise(key, kind, urgency, data) {
    handleNotice({ key: key, kind: kind, urgency: urgency, data: data, at: Date.now(), silent: false })
  }

  function toastCommand(n, text, replace) {
    return Notices.command(n, text, replace, Icons, MihomoI18n.t)
  }

  function handleNotice(n) {
    var next = Object.assign({}, notices)
    next[n.key] = n
    notices = next
    var list = noticeList.filter(function(x) { return x.key !== n.key })
    list.unshift(n)
    if (list.length > 50) list = list.slice(0, 50)
    noticeList = list
    if (n.at > noticesSeenAt && !Toasts.onScreen("__inbox__") && !Toasts.onScreen(n.key)) {
      var u = 0
      for (var i = 0; i < list.length; i++) if (list[i].at > noticesSeenAt) u++
      unreadNotices = u
    }
    noticeArrived(n)
    if (n.silent) return
    if (!Toasts.claim("notice:" + n.key + "@" + n.at) || Toasts.onScreen(n.key)) return
    var text = Notices.text(n, MihomoI18n.t, root.clock)
    if (!text) return
    var replace = Toasts.ids[n.key] || 0
    toastProc.createObject(root, {
      key: n.key,
      command: toastCommand(n, text, replace)
    })
  }

  Component {
    id: toastProc
    Process {
      id: proc
      property string key: ""
      running: true
      stdout: StdioCollector {
        onStreamFinished: {
          var m = String(text).match(/(\d+)/)
          if (m) { var ids = Object.assign({}, Toasts.ids); ids[proc.key] = parseInt(m[1]); Toasts.ids = ids }
        }
      }
      onExited: proc.destroy()
    }
  }

  signal logLine(var line)
  // A local profile's file was saved in an editor and checked by the daemon.
  signal profileSaved(var info)

  // ---------------------------------------------------------------- palette
  // The shell exposes only foreground/background/accent/urgent/muted; the
  // problem kinds need the theme's red/yellow/green too.

  property var themeColors: ({})
  function themeColor(name, fallback) {
    var v = themeColors[name]
    return v ? v : fallback
  }
  readonly property color red: themeColor("red", Commons.Color.urgent)
  readonly property color yellow: themeColor("yellow", Commons.Color.accent)
  readonly property color green: themeColor("green", Commons.Color.accent)
  readonly property color peach: themeColor("bright_red", red)
  readonly property color mauve: themeColor("magenta", Commons.Color.accent)

  FileView {
    id: colorsFile
    path: Commons.Color.currentThemePath + "/colors.toml"
    printErrors: false
    onLoaded: {
      var out = {}
      var lines = text().split("\n")
      for (var i = 0; i < lines.length; i++) {
        var m = lines[i].match(/^\s*([a-z_]+)\s*=\s*"(#[0-9a-fA-F]{6,8})"/)
        if (m) out[m[1]] = m[2]
      }
      root.themeColors = out
    }
  }

  FileView {
    id: manifestFile
    path: {
      var u = String(Qt.resolvedUrl("../manifest.json"))
      if (u.indexOf("file://") === 0) u = u.slice(7)
      try { return decodeURIComponent(u) } catch (e) { return u }
    }
    printErrors: false
    onLoaded: {
      try {
        var m = JSON.parse(text())
        if (m && m.version) root.pluginVersion = String(m.version)
      } catch (e) {}
    }
  }

  // Theme switches push new colors into Color; re-read ours alongside.
  Connections {
    target: Commons.Color
    function onAccentChanged() { colorsFile.reload() }
    function onBackgroundChanged() { colorsFile.reload() }
  }

  // ---------------------------------------------------------------- transport

  property int nextId: 1
  property var pending: ({})
  // Bumped by the panel whenever it swaps pages or closes; replies to a page
  // that is gone are dropped instead of writing into a destroyed object.
  property int pageGeneration: 0
  onPageGenerationChanged: {
    for (var id in pending) {
      if (pending[id].gen !== -1 && pending[id].gen !== pageGeneration) delete pending[id]
    }
  }

  // `keep`: deliver the reply even if the panel changed pages meanwhile.
  function request(method, params, callback, keep) {
    if (!sock.connected) {
      if (callback) callback(null, { code: "core_unavailable", message: MihomoI18n.t("daemonDown") })
      return
    }
    var id = nextId++
    if (callback) pending[id] = { cb: callback, gen: keep ? -1 : pageGeneration }
    var frame = { id: id, method: method }
    if (params !== undefined && params !== null) frame.params = params
    sock.write(JSON.stringify(frame) + "\n")
    sock.flush()
  }

  function subscribe() {
    var topics = ["status", "problems", "profiles", "autofix", "notices"].concat(extraTopics)
    if (panelVisible && topics.indexOf("traffic") === -1) topics.push("traffic")
    request("events.subscribe", { topics: topics }, null)
  }

  function want(topic, on) {
    var list = extraTopics.slice()
    var i = list.indexOf(topic)
    if (on && i === -1) list.push(topic)
    else if (!on && i !== -1) list.splice(i, 1)
    else return
    extraTopics = list
    if (sock.connected) subscribe()
  }

  function handleFrame(line) {
    var msg
    try { msg = JSON.parse(line) } catch (e) { return }
    if (msg.event !== undefined) {
      if (msg.event === "status") root.status = msg.data
      else if (msg.event === "problems") {
        root.problemCounts = msg.data.counts
        if (msg.data.recorded > 0) root.problemsRevision++
      } else if (msg.event === "profiles") {
        // The panel is usually closed while the editor is in front.
        var p = msg.data
        if (Toasts.claim("profile:" + JSON.stringify(p))) {
          var pcmd = ["omarchy-notification-send", "--app-name", "Mihomo", "-u", p.error ? "critical" : "normal"]
          if (!p.error) pcmd.push("--transient", "-t", "4000")
          pcmd.push(p.error ? MihomoI18n.t("profileSaveFailed").arg(p.name) : MihomoI18n.t("profileSaved").arg(p.name), p.error || "")
          Quickshell.execDetached(pcmd)
        }
        root.profileSaved(p)
      }
      else if (msg.event === "autofix") root.setFix(msg.data)
      else if (msg.event === "notices") root.handleNotice(msg.data)
      else if (msg.event === "traffic" && connected && coreRunning && panelVisible) root.traffic = msg.data
      else if (msg.event === "logs") {
        if (Array.isArray(msg.data.lines)) {
          root.logLines = msg.data.lines.slice(-root.maxLogLines)
          return
        }
        var lines = root.logLines.slice(Math.max(0, root.logLines.length - root.maxLogLines + 1))
        lines.push(msg.data)
        root.logLines = lines
        root.logLine(msg.data)
      }
      return
    }
    var entry = pending[msg.id]
    if (entry) {
      delete pending[msg.id]
      if (entry.gen === -1 || entry.gen === root.pageGeneration) entry.cb(msg.result === undefined ? null : msg.result, msg.error || null)
    }
  }

  Socket {
    id: sock
    path: root.socketPath
    connected: true
    parser: SplitParser {
      onRead: function(data) { root.handleFrame(data) }
    }
    onConnectionStateChanged: {
      if (connected) {
        retry.stop()
        retry.interval = 500
        root.subscribe()
        root.loadAutofix()
      } else {
        // Fail outstanding calls instead of leaving the UI waiting.
        var calls = root.pending
        root.pending = {}
        for (var id in calls) if (calls[id].gen === -1 || calls[id].gen === root.pageGeneration) calls[id].cb(null, { code: "core_unavailable", message: MihomoI18n.t("daemonDown") })
        root.status = null
        root.fixes = {}
        root.problemCounts = { "new": 0, "visible": 0, "hidden": 0 }
        root.logLines = []
        root.automation = null
        root.noticeList = []
        root.unreadNotices = 0
        root.traffic = { up: 0, down: 0 }
        retry.start()
      }
    }
  }

  // Reconnect with backoff while the daemon is down (e.g. restarting).
  Timer {
    id: retry
    interval: 500
    onTriggered: {
      if (sock.connected) return
      sock.connected = false
      sock.connected = true
      interval = Math.min(interval * 2, 10000)
      start()
    }
  }
  Component.onCompleted: if (!sock.connected) retry.start()
  // Settings arrive after creation; a changed path needs a new connection.
  onSocketPathChanged: {
    sock.connected = false
    retry.interval = 100
    retry.restart()
  }

  // ---------------------------------------------------------------- helpers

  readonly property string installerPath: Quickshell.env("HOME") + "/.config/omarchy/plugins/vornashev.omarchy-mihomo/packaging/install.sh"
  readonly property bool customSocket: !!(settings && settings.socketPath)
  property string releaseAction: "start"
  readonly property bool needsRelease: !customSocket && (releaseAction === "install" || releaseAction === "update")
  readonly property bool runtimeBusy: runtimeAction.running || runtimeProbe.running
  readonly property string runtimeLabel: MihomoI18n.t(needsRelease ? (releaseAction === "install" ? "installRuntime" : "updateRuntime") : "startDaemon")
  property string runtimeError: ""

  function probeRuntime() {
    if (!customSocket && !runtimeBusy) runtimeProbe.running = true
  }

  Process {
    id: runtimeProbe
    command: ["bash", root.installerPath, "--release-status"]
    stdout: SplitParser {
      onRead: function(line) {
        if (["install", "update", "start"].indexOf(line) >= 0) root.releaseAction = line
      }
    }
    // A package or a local development copy may only contain the QML files.
    onExited: function(code) { if (code !== 0) root.releaseAction = "start" }
  }

  Process {
    id: runtimeAction
    property string detail: ""
    stderr: SplitParser { onRead: function(line) { if (line.trim()) runtimeAction.detail = line.trim() } }
    onExited: function(code) {
      if (code !== 0) root.runtimeError = detail || MihomoI18n.t("runtimeFailed").arg(code)
      Qt.callLater(root.probeRuntime)
      retry.interval = 500
      if (!sock.connected) retry.restart()
    }
  }

  function startDaemon() {
    if (runtimeBusy) return
    runtimeError = ""
    runtimeAction.detail = ""
    runtimeAction.exec(needsRelease ? ["bash", installerPath, "--release"]
                                   : ["systemctl", "--user", "start", "omarchy-mihomod.service"])
  }

  function formatBytes(n) {
    n = Number(n) || 0
    var units = ["B", "KB", "MB", "GB", "TB"]
    var i = 0
    while (n >= 1024 && i < units.length - 1) { n /= 1024; i++ }
    return (i === 0 ? n.toFixed(0) : n.toFixed(1)) + " " + MihomoI18n.t("unit" + units[i])
  }

  function formatRate(n) {
    return formatBytes(n) + MihomoI18n.t("perSec")
  }

  function ago(ms) {
    if (!ms) return MihomoI18n.t("never")
    var s = Math.max(0, Math.floor((Date.now() - ms) / 1000))
    if (s < 45) return MihomoI18n.t("justNow")
    if (s < 3600) return MihomoI18n.t("minAgo").arg(Math.round(s / 60))
    if (s < 86400) return MihomoI18n.t("hAgo").arg(Math.round(s / 3600))
    return MihomoI18n.t("dAgo").arg(Math.round(s / 86400))
  }

  function clock(ms) {
    if (!ms) return ""
    var d = new Date(ms)
    var today = new Date()
    var hm = ("0" + d.getHours()).slice(-2) + ":" + ("0" + d.getMinutes()).slice(-2)
    if (d.toDateString() === today.toDateString()) return hm
    return d.getDate() + "." + ("0" + (d.getMonth() + 1)).slice(-2) + " " + hm
  }

  function kindColor(kind) {
    if (kind === "timeout") return red
    if (kind === "reset" || kind === "refused" || kind === "no_route") return peach
    if (kind === "dns_fail" || kind === "dns_stub") return yellow
    if (kind === "tls" || kind === "proxy") return mauve
    return Commons.Color.muted
  }
}
