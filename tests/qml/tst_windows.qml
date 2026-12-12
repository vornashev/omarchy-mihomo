import QtQuick
import QtTest
import qs.Commons as Commons
import "../../plugin" as Plugin
import "../../plugin/SearchModels.js" as SM

// The compact window and the large window's title bar and footer.
Rectangle {
  id: scene
  width: 2520; height: 1200
  color: "#1e1e2e"
  QtObject {
    id: service
    signal systemProxyFailed(string message)
    property bool connected: true
    property bool coreRunning: true
    property string mode: "rule"
    property bool tun: true
    property int newProblems: 12
    property var traffic: ({ down: 6553, up: 1024 })
    property var status: ({ daemon_version: "0.2.0", core: { version: "v1.19.33", mixed_port: 7897, tun_stack: "gVisor" } })
    property var issues: []
    property string configError: ""
    property var problemCounts: ({ visible: 487 })
    property bool systemProxy: true
    property bool systemProxyWanted: true
    property bool systemProxyAvailable: true
    property bool systemProxyBusy: false
    property string systemProxyError: ""
    property color red: "#f38ba8"
    property color green: "#a6e3a1"
    property color yellow: "#f9e2af"
    property color peach: "#fab387"
    property color mauve: "#cba6f7"
    property var calls: []
    property string globalNow: "DIRECT"
    property bool rejectSelection: false
    property bool missingGlobal: false
    function kindColor(k) { return red }
    function formatBytes(n) { return n + " B" }
    function formatRate(n) { return n + " B/s" }
    function ago(ms) { return "10 d" }
    function clock(ms) { return "14.10 22:54" }
    function toggleSystemProxy() {}
    function request(m, params, cb) {
      calls = calls.concat([{ method: m, params: params }])
      if (!cb) return
      if (m === "problems.list") cb({ items: [
        { host: "chatgpt.com", kinds: { other: 3, refused: 1 }, route: { rule: "DomainSuffix", target: "AI" }, count: 1437, "new": true },
        { host: "openrouter.ai", kinds: { reset: 2 }, route: { rule: "DomainSuffix", target: "AI" } }
      ] }, null)
      else if (m === "proxies.select") {
        if (rejectSelection) { cb(null, { message: "Selection failed" }); return }
        if (params.group === "GLOBAL") globalNow = params.name
        cb({ ok: true }, null)
      }
      else if (m === "proxies.list") cb(missingGlobal ? [] : [
        { name: "GLOBAL", kind: "Selector", now: globalNow, members: [{ name: "DIRECT" }, { name: "PROXY" }, { name: "FI" }, { name: "DE" }, { name: "NL" }, { name: "ES" }, { name: "FR" }, { name: "SE" }, { name: "NO" }] },
        { name: "PROXY", kind: "Selector", now: "Amsterdam-02", members: [{ name: "Amsterdam-02", delay: 42 }, { name: "Paris", delay: 0 }] },
        { name: "AUTO", kind: "URLTest", now: "Paris", members: [] },
        { name: "AI", kind: "Selector", now: "Frankfurt-01", members: [{ name: "Frankfurt-01", delay: 61 }] }
      ], null)
      else if (m === "traffic.query") cb({ from: Date.now() - 3600000, step: 60000, total: { down: 347, up: 19, conns: 1204 },
        all: { up: [1, 3, 2, 5, 1], down: [40, 90, 60, 120, 80] },
        rows: [{ key: "zen-bin", label: "zen-bin", up: 10, down: 140 }, { key: "Telegram", label: "Telegram", up: 30, down: 90 }] }, null)
      else if (m === "rules.list") cb({ items: [{ id: 1, kind: "DOMAIN-SUFFIX", value: "youtube.com", target: "PROXY", hits: 12 }] }, null)
      else if (m === "profiles.list") cb({ current: "a", items: [{ id: "a", name: "Config.yml", updated: 0, source: { type: "local" } }] }, null)
      else if (m === "connections.list") cb({ connections: [
        { id: "1", metadata: { host: "neartoken.cc", destinationPort: "443", process: "node" }, chains: ["FI", "AI"], rule: "RuleSet", rulePayload: "cloudflare" },
        { id: "2", metadata: { host: "neartoken.cc", destinationPort: "443", process: "node" }, chains: ["FI", "AI"], rule: "RuleSet", rulePayload: "cloudflare" },
        { id: "3", metadata: { host: "", destinationIP: "1.1.1.1", destinationPort: "53", process: "" }, chains: ["DIRECT"], rule: "Match", rulePayload: "" }
      ] }, null)
      else cb(null, null)
    }
  }
  QtObject {
    id: panel
    property bool large: true
    property var pages: [{ key: "overview", label: "Обзор", icon: "" }, { key: "proxies", label: "Прокси", icon: "" }]
    property var shown: []
    property int fulls: 0
    property var edited: null
    property var ruled: null
    property string siteId: ""
    property string appKey: ""
    property bool shortScreen: false
    function openTraffic(key) { appKey = key; showPage("traffic") }
    property string connectionsFilter: ""
    property string notification: ""
    function showPage(p) { shown = shown.concat([p]) }
    function openFull() { fulls++ }
    function openEditor(t) { edited = t }
    function openRule(s) { ruled = s }
    property var proxyResult: null
    function showProxy(q, group) { proxyResult = [q, group]; showPage("proxies") }
    function showConnections(q) { connectionsFilter = q; showPage("connections") }
    function notify(t) { notification = t }
    function forceKeys() {}
  }

  Plugin.CompactPage {
    id: compact
    x: 15; y: 15
    width: 370
    svc: service
    panel: panel
  }
  Plugin.WindowTitleBar {
    id: titleBar
    x: 420; y: 0
    width: 1408
    height: implicitHeight
    svc: service
    panel: panel
  }
  Plugin.OverviewPage {
    id: overview
    x: 1100; y: 60
    width: 1360; height: 1100
    svc: service
    panel: panel
  }
  Plugin.WindowFooter {
    id: footer
    x: 420; y: 700
    width: 640
    height: implicitHeight
    svc: service
  }

  TestCase {
    name: "Windows"
    when: windowShown

    function init() {
      Plugin.MihomoI18n.language = "ru"
      panel.shown = []; panel.fulls = 0; panel.edited = null; panel.ruled = null; panel.connectionsFilter = ""
      service.globalNow = "DIRECT"
      service.missingGlobal = false
      service.rejectSelection = false
      service.mode = "rule"
      panel.large = true
      panel.notification = ""
      compact.routing.reload()
      overview.routing.reload()
      service.calls = []
    }

    function test_compact_short_screen() {
      panel.shortScreen = true
      compact.height = 506
      wait(30)
      var full = findChild(compact, "compactOpenFull")
      var viewport = findChild(compact, "compactScroll")
      verify(viewport.contentHeight <= viewport.height + 1, 'Summary fits 70% of a 768px screen')
      compact.height = 415
      wait(30)
      verify(viewport.contentHeight > viewport.height)
      var y = full.mapToItem(compact, 0, 0).y
      verify(y + full.height <= compact.height)
      viewport.contentY = viewport.contentHeight - viewport.height
      compare(full.mapToItem(compact, 0, 0).y, y)
      viewport.contentY = 0
      panel.shortScreen = false
      compact.height = Qt.binding(function() { return compact.implicitHeight })
    }

    function test_open_search_site_and_application() {
      titleBar.pick({ kind: "site", site: { id: "second" } })
      compare(panel.siteId, "second")
      compare(panel.shown, ["sites"])
      var app = findChild(overview, "overviewApp-Telegram")
      verify(app)
      mouseClick(app)
      compare(panel.appKey, "Telegram")
      compare(panel.shown, ["sites", "traffic"])
    }

    function test_readable_captions_in_both_themes() {
      var palette = Commons.Color.popups
      var ink = palette.text, bg = palette.background, accent = Commons.Color.accent
      try {
        for (var theme of [["#cdd6f4", "#1e1e2e", "#89b4fa"], ["#4c4f69", "#eff1f5", "#1e66f5"]]) {
          palette.text = theme[0]
          palette.background = theme[1]
          Commons.Color.accent = theme[2]
          for (var surface of [palette.background, Plugin.Tone.surface, Plugin.Tone.selection]) {
            for (var caption of [Plugin.Tone.faint, Plugin.Tone.dim]) {
              var ratio = Plugin.Tone.contrast(Qt.tint(surface, caption), surface)
              verify(ratio >= 4.5, "Contrast " + ratio + " on " + surface)
            }
          }
        }
      } finally {
        palette.text = ink
        palette.background = bg
        Commons.Color.accent = accent
      }
    }

    function test_search_models() {
      var pages = [{ key: "rules", label: "Правила" }, { key: "proxies", label: "Прокси" }]
      var hosts = [{ host: "youtube.com", route: { rule: "DomainSuffix", target: "PROXY" } }]
      var rules = [{ kind: "DOMAIN-SUFFIX", value: "youtube.com", target: "PROXY" }, { kind: "DOMAIN", value: "a.ru", target: "DIRECT" }]
      compare(SM.results("", pages, hosts, [], rules).length, 0)
      var r = SM.results("YouTube", pages, hosts, [], rules)
      compare(r.length, 2)
      compare(r[0].kind, "host")
      compare(r[0].detail, "DomainSuffix → PROXY")
      compare(r[1].kind, "rule")
      compare(SM.results("прав", pages, hosts, [], rules)[0].page, "rules")
      compare(SM.results("direct", pages, hosts, [], rules)[0].label, "a.ru", "rules match by target too")
      compare(SM.results("o", pages, hosts, [], rules, 1).length, 1)

      var conn = function(host, process, chains) {
        return { metadata: { host: host, sniffHost: "", destinationIP: "1.2.3.4", process: process }, chains: chains, rule: "RuleSet", rulePayload: "cf" }
      }
      var conns = [conn("near.cc", "node", ["FI", "PROXY"]), conn("near.cc", "node", ["FI", "PROXY"]), conn("b.cc", "zen", ["DIRECT"])]
      r = SM.results("near", pages, hosts, conns, rules)
      compare(r.length, 1, "connections to one host are one row")
      compare(r[0].kind, "conn")
      compare(r[0].query, "near.cc")
      compare(r[0].detail, "PROXY → FI · RuleSet(cf) · ×2")
      compare(SM.results("zen", pages, hosts, conns, rules)[0].label, "b.cc", "by process")
      compare(SM.results("fi", pages, hosts, conns, rules)[0].label, "near.cc", "by chain")
      var many = ["a", "b", "c", "d"].map(function(h) { return conn(h + ".x", "", ["DIRECT"]) })
      compare(SM.results(".x", [], [], many, []).length, 3, "at most three hosts")

      var proxies = [{ name: "PROXY", kind: "Selector", now: "Amsterdam-02", members: [{ name: "Amsterdam-02", delay: 42 }] }]
      var sites = [{ id: "s1", name: "Claude", url: "https://claude.ai/" }]
      var pr = SM.results("amster", [], [], [], [], 8, proxies, sites)
      compare(pr.length, 1)
      compare(pr[0].kind, "proxy")
      var sr = SM.results("claude", [], [], [], [], 8, proxies, sites)
      compare(sr.length, 1)
      compare(sr[0].kind, "site")
    }

    function test_compact_shows_selector_groups_and_problems() {
      waitForRendering(compact)
      var proxies = findChild(compact, "compactProxies")
      verify(proxies.visible)
      compare(compact.groups.map(function(g) { return g.name }).join(","), "PROXY,AI", "selectors only, without GLOBAL")
      verify(findChild(compact, "compactProblems").visible)
      compare(compact.recent.length, 2)
      verify(compact.implicitHeight < 760)
      grabImage(scene).save("/tmp/omm-compact.png")
    }

    function test_global_requires_choice() {
      var seg = findChild(compact, "compactMode")
      mouseClick(seg, seg.width / 2, seg.height / 2)
      verify(!service.calls.some(function(c) { return c.method === "mode.set" }), "Choose a GLOBAL target before switching mode")
      var picker = findChild(seg, "proxyQuickSwitch")
      tryCompare(picker, "opened", true)
      compare(picker.groupName, "GLOBAL")
      compare(picker.current, "DIRECT")
      keyClick(Qt.Key_Down)
      keyClick(Qt.Key_Return)
      var changes = service.calls.filter(function(c) { return c.method === "mode.set" || c.method === "proxies.select" })
      compare(changes.map(function(c) { return c.method }).join(","), "proxies.select,mode.set")
      compare(changes[0].params.group, "GLOBAL")
      compare(changes[0].params.name, "PROXY")
      compare(changes[1].params.mode, "global")
    }

    function test_global_cancel_and_errors() {
      overview.textKey("g")
      var picker = findChild(overview.routing, "proxyQuickSwitch")
      tryCompare(picker, "opened", true)
      verify(overview.typing)
      keyClick(Qt.Key_Escape)
      tryCompare(picker, "visible", false)
      verify(!service.calls.some(function(c) { return c.method === "proxies.select" || c.method === "mode.set" }))
      service.rejectSelection = true
      overview.textKey("g")
      tryCompare(picker, "opened", true)
      keyClick(Qt.Key_Return)
      compare(panel.notification, "Selection failed")
      service.missingGlobal = true
      overview.textKey("g")
      compare(panel.notification, Plugin.MihomoI18n.t("globalUnavailable"))
      verify(!service.calls.some(function(c) { return c.method === "mode.set" }))
    }

    function test_global_route_and_filter() {
      service.mode = "global"
      compare(overview.groups[0].name, "GLOBAL")
      compare(compact.groups.length, 0)
      verify(findChild(compact, "globalRoute").text.indexOf("без прокси") >= 0)
      panel.large = false
      var seg = findChild(overview, "normalMode")
      overview.textKey("g")
      var picker = findChild(seg, "proxyQuickSwitch")
      tryCompare(picker, "opened", true)
      keyClick("p"); keyClick("r")
      compare(picker.filtered.length, 1)
      keyClick(Qt.Key_Return)
      compare(service.globalNow, "PROXY")
      compare(findChild(seg, "globalRoute").text, "GLOBAL → PROXY → Amsterdam-02")
      verify(!service.calls.some(function(c) { return c.method === "mode.set" }))
      service.mode = "direct"
      compare(overview.groups.length, 0)
      compare(compact.groups.length, 0)
      verify(!findChild(seg, "globalRoute").visible)
    }

    function test_search_proxy_target() {
      var hits = SM.results("global", [], [], [], [], 8, compact.routing.groups, [])
      compare(hits.length, 1)
      titleBar.pick(hits[0])
      compare(panel.proxyResult, ["GLOBAL", true])
      hits = SM.results("amsterdam", [], [], [], [], 8, compact.routing.groups, [])
      titleBar.pick(hits[0])
      compare(panel.proxyResult, ["Amsterdam-02", false])
    }

    function test_compact_actions() {
      mouseClick(findChild(compact, "compactOpenFull"))
      compare(panel.fulls, 1)
      compact.activate()
      compare(panel.fulls, 2)
      mouseClick(findChild(compact, "compactSettings"))
      compare(panel.shown[0], "settings")
      var seg = findChild(compact, "compactMode")
      mouseClick(seg, seg.width - 20, seg.height / 2)
      compare(service.calls[service.calls.length - 1].method, "mode.set")
      compare(service.calls[service.calls.length - 1].params.mode, "direct")
    }

    function test_title_search_opens_a_section_or_rule() {
      titleBar.focusSearch()
      verify(titleBar.typing)
      keyClick("p"); keyClick("r"); keyClick("o")
      compare(titleBar.results.length, 3, "the section, the rule to PROXY, and the PROXY group")
      compare(titleBar.results[0].page, "proxies")
      compare(titleBar.results[2].kind, "group")
      verify(findChild(titleBar, "titleResults").visible)
      keyClick(Qt.Key_Return)
      compare(panel.shown[0], "proxies")
      verify(!titleBar.typing)

      titleBar.focusSearch()
      keyClick("y"); keyClick("o"); keyClick("u")
      wait(300)
      compare(titleBar.results.length, 1, "hosts from the daemon that do not match stay out")
      compare(titleBar.results[0].kind, "rule")
      keyClick(Qt.Key_Return)
      compare(panel.ruled.rule.value, "youtube.com")

      titleBar.focusSearch()
      keyClick("n"); keyClick("e"); keyClick("a"); keyClick("r")
      wait(300)
      compare(titleBar.results.length, 1)
      compare(titleBar.results[0].kind, "conn")
      keyClick(Qt.Key_Return)
      compare(panel.shown[panel.shown.length - 1], "connections")
      compare(panel.connectionsFilter, "neartoken.cc")
    }

    function test_large_overview_is_a_dashboard() {
      var dash = findChild(overview, "overviewChart")
      verify(dash && dash.visible, "the large window gets the dashboard")
      tryVerify(function() { return findChild(overview, "overviewApps") !== null && overview.rules !== null })
      compare(overview.rules.count, 1)
      compare(overview.rules.hits, 12)
      compare(overview.groups.map(function(g) { return g.name }).join(","), "PROXY,AI")
      verify(findChild(overview, "overviewSubtitle").text.indexOf("Config.yml") > 0)
      var problems = findChild(overview, "overviewProblems")
      verify(problems.y + problems.height <= overview.height + 1, "fits the window")
      waitForRendering(overview)
      grabImage(scene).save("/tmp/omm-overview.png")
    }

    function test_title_apply_and_footer_version() {
      mouseClick(findChild(titleBar, "titleApply"))
      compare(service.calls[service.calls.length - 1].method, "config.apply")
      compare(findChild(footer, "footerVersion").text, "omarchy-mihomo 0.2.0")
    }
  }
}
