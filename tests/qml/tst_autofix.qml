import QtQuick
import QtTest
import "../../plugin" as Plugin
import "../../plugin/Notices.js" as Notices

Rectangle {
  id: scene
  width: 420; height: 660
  color: "#1e1e2e"
  QtObject {
    id: mockPanel
    property string page: "notice"
    property string noticeKey: "autofix:chatgpt.com"
    property string settingsTab: "auto"
    property string toast: ""
    property bool closed: false
    property string openedNotice: ""
    function showPage(value) { page = value }
    function openNotice(key) { openedNotice = key; noticeKey = key; page = "notice" }
    function notify(value) { toast = value }
    function close() { closed = true }
    function forceKeys() {}
  }
  QtObject {
    id: mockService
    property var calls: []
    property color red: "#f38ba8"
    property color green: "#a6e3a1"
    property color yellow: "#f9e2af"
    property color peach: "#fab387"
    property var fixes: ({})
    property var notices: ({})
    property var noticeList: []
    property int unreadNotices: 0
    property real noticesSeenAt: 0
    property real muteClock: Date.now()
    property var automation: ({ autofix: true, mode: "trial", failures: 3, window_min: 5, trial_min: 60, exclude_groups: [], ignore: [], notify: { core: true, dead_group: true, subscription: true, orphans: true, autofix: true, saved: true } })
    function clock(ms) { return "17:42" }
    function ago(ms) { return "1m" }
    function markNoticesSeen() { calls.push({ method: "notices.mark_seen", params: null }); unreadNotices = 0 }
    property bool clearFails: false
    function clearNotices(done) {
      calls.push({ method: "notices.clear", params: null })
      if (clearFails) { done({ message: "Failed" }); return }
      noticeList = []
      done(null)
    }
    function setFix(f) { var n = Object.assign({}, fixes); n[f.host] = f; fixes = n }
    function last(method) { var c = calls.filter(function(x) { return x.method === method }); return c.length ? c[c.length - 1].params : null }
    function request(method, params, callback) {
      calls.push({ method: method, params: params })
      var r = {}
      if (method === "automation.set") r = params
      else if (method === "notices.mute") {
        var n = Object.assign({}, automation.notify || {})
        n.muted_until = params && params.off ? null : (params && params.minutes === 0 ? 0 : Date.now() + ((params && params.minutes) || 60) * 60000)
        r = Object.assign({}, automation, { notify: n })
      }
      else if (method === "proxies.targets") r = ["DIRECT", "AI", "PROXY"]
      else if (method.indexOf("autofix.") === 0) r = Object.assign({}, fixes[params.host], { state: method === "autofix.pin" ? "pinned" : "trial" })
      if (callback) callback(r, null)
    }
  }

  function fix(state) {
    return {
      host: "chatgpt.com", port: 443, apps: ["firefox"], kind: "timeout", failures: 4, was: "DIRECT", was_rule: "Match",
      state: state, target: "AI", rule_id: 7, rule: "DOMAIN-SUFFIX,chatgpt.com,AI",
      results: [{ target: "AI", ok: true, delay: 212 }, { target: "PROXY", ok: true, delay: 348 }, { target: "DIRECT", ok: false, error: "timeout" }],
      checked_at: 1, applied_at: 1, ends_at: Date.now() + 52 * 60000, trial_ok: 37, trial_failed: 0, tried: [], updated: 1
    }
  }

  Component { id: noticeComponent; Plugin.NoticePage { width: 380; svc: mockService; panel: mockPanel } }
  Component { id: inboxComponent; Plugin.NoticesPage { width: 560; height: 500; svc: mockService; panel: mockPanel } }
  Component { id: stripComponent; Plugin.AutofixStrip { width: 560; svc: mockService; panel: mockPanel } }
  Component { id: settingsComponent; Plugin.AutomationSettings { width: 600; height: 600; svc: mockService; panel: mockPanel } }

  TestCase {
    name: "Autofix"
    when: windowShown

    function init() {
      mockService.automation = { autofix: true, mode: "trial", failures: 3, window_min: 5, trial_min: 60, exclude_groups: [], strict_groups: [], ignore: [], notify: {} }
      mockService.calls = []
      mockService.fixes = {}
      mockService.notices = {}
      mockService.noticeList = []
      mockService.unreadNotices = 0
      mockService.noticesSeenAt = 0
      mockPanel.page = "notice"
      mockPanel.noticeKey = "autofix:chatgpt.com"
      mockPanel.openedNotice = ""
      mockPanel.closed = false
      mockPanel.toast = ""
    }

    function findText(item, text) {
      if (item.text !== undefined && String(item.text).indexOf(text) !== -1 && item.visible) return item
      for (var i = 0; i < item.children.length; i++) {
        var found = findText(item.children[i], text)
        if (found) return found
      }
      return null
    }

    function test_notice_texts() {
      var t = function(k) { return Plugin.MihomoI18n.t(k) }
      var trial = Notices.text({ kind: "autofix", data: fix("trial") }, t, function() { return "18:42" })
      verify(trial.title.indexOf("chatgpt.com") !== -1 && trial.title.indexOf("AI") !== -1, trial.title)
      verify(trial.body.indexOf("212") !== -1 && trial.body.indexOf("18:42") !== -1, trial.body)
      verify(trial.click !== "")
      var down = Notices.text({ kind: "core_down", data: { restarting: true, restart_count: 1 } }, t, function() { return "" })
      verify(down.title.indexOf("2") !== -1, down.title)
      var orphans = Notices.text({ kind: "orphans", data: { rules: [{ target: "TG[DE]" }, { target: "TG[DE]" }] } }, t, function() { return "" })
      verify(orphans.body.indexOf("TG[DE]") !== -1 && orphans.body.indexOf("TG[DE], TG[DE]") === -1, orphans.body)
      compare(Notices.text({ kind: "nope", data: {} }, t, function() { return "" }), null)
    }

    function test_trial_popup_pins_and_undoes() {
      var f = fix("trial")
      mockService.fixes = { "chatgpt.com": f }
      mockService.notices = { "autofix:chatgpt.com": { key: "autofix:chatgpt.com", kind: "autofix", urgency: "normal", data: f, at: 1 } }
      var page = createTemporaryObject(noticeComponent, scene)
      waitForPolish(page)
      wait(20)
      verify(page.implicitHeight > 100)
      verify(findText(page, "212"), "results are listed")
      var pin = findText(page, Plugin.MihomoI18n.t("afPin"))
      verify(pin)
      pin.clicked()
      compare(mockService.last("autofix.pin").host, "chatgpt.com")
      compare(mockService.fixes["chatgpt.com"].state, "pinned")
    }

    function test_long_target_and_scroll() {
      var f = fix("found")
      f.target = "Frankfurt · " + "LongGroupName".repeat(4)
      f.results[0].target = f.target
      for (var i = 0; i < 10; i++) f.results.push({ target: f.target + i, ok: true, delay: 120 })
      mockService.fixes = { "chatgpt.com": f }
      mockService.notices = { "autofix:chatgpt.com": { key: "autofix:chatgpt.com", kind: "autofix", data: f, at: 1 } }
      var page = createTemporaryObject(noticeComponent, scene, { width: 348, height: 480 })
      wait(30)
      verify(page.contentHeight > page.height)
      var action = findText(page, Plugin.MihomoI18n.t("afTry"))
      verify(action && action.width <= page.width)
      verify(findText(page, Plugin.MihomoI18n.t("afNotNow")))
      verify(findText(page, Plugin.MihomoI18n.t("afTarget").arg(f.target)))
    }

    function test_found_popup_offers_alternatives() {
      var f = fix("found")
      mockService.fixes = { "chatgpt.com": f }
      mockService.notices = { "autofix:chatgpt.com": { key: "autofix:chatgpt.com", kind: "autofix", urgency: "normal", data: f, at: 1 } }
      var page = createTemporaryObject(noticeComponent, scene)
      waitForPolish(page)
      wait(20)
      var alt = findText(page, "PROXY  348")
      verify(alt, "the other working group is offered")
      alt.clicked()
      compare(mockService.last("autofix.apply").target, "PROXY")
      compare(mockService.fixes["chatgpt.com"].state, "trial", "the popup follows the live fix")
      mockService.fixes = { "chatgpt.com": f }
      var notNow = findText(page, Plugin.MihomoI18n.t("afNotNow"))
      notNow.clicked()
      compare(mockService.last("autofix.dismiss").host, "chatgpt.com")
      verify(mockPanel.closed)
    }

    function test_strip_states() {
      var strip = createTemporaryObject(stripComponent, scene, { fix: fix("found") })
      wait(20)
      verify(strip.visible && strip.implicitHeight > 0)
      verify(findText(strip, "212"))
      strip.fix = fix("pinned")
      verify(!strip.visible, "a pinned fix needs no strip")
      strip.fix = fix("trial")
      wait(20)
      verify(findText(strip, "37"), "trial shows connections so far")
      strip.fix = Object.assign({}, strip.fix, { paused_at: Date.now() })
      compare(strip.view.title, Plugin.MihomoI18n.t("afPaused").arg("AI"))
      var undo = findText(strip, Plugin.MihomoI18n.t("afUndo"))
      undo.clicked()
      compare(mockService.last("autofix.undo").host, "chatgpt.com")
    }

    function test_settings_save_whole_object() {
      var page = createTemporaryObject(settingsComponent, scene)
      wait(20)
      var suggest = findText(page, Plugin.MihomoI18n.t("autoMode_suggest"))
      verify(suggest)
      mouseClick(suggest)
      var saved = mockService.last("automation.set")
      compare(saved.mode, "suggest")
      compare(saved.failures, 3, "unchanged fields are sent along")
      var ai = find(page, "exclude_AI")
      verify(ai)
      mouseClick(ai)
      compare(mockService.last("automation.set").exclude_groups, ["AI"])
    }

    function find(item, name) {
      if (item.objectName === name) return item
      for (var i = 0; i < item.children.length; i++) { var f = find(item.children[i], name); if (f) return f }
      return null
    }

    function test_strict_groups_and_protected_strip() {
      var page = createTemporaryObject(settingsComponent, scene)
      wait(20)
      var chip = find(page, "strict_PROXY")
      verify(chip, "every group can be made strict")
      mouseClick(chip)
      compare(mockService.last("automation.set").strict_groups, ["PROXY"])
      var f = fix("protected")
      f.protect = { reason: "strict", by: "WORK" }
      var strip = createTemporaryObject(stripComponent, scene, { fix: f })
      wait(20)
      verify(strip.visible)
      verify(findText(strip, "WORK"), "names the strict group")
      f = fix("protected")
      f.protect = { reason: "rule", by: "PROCESS-NAME,slack,PROXY" }
      strip.fix = f
      verify(findText(strip, "PROCESS-NAME,slack,PROXY"))
    }

    function test_reverted_and_strict_notices() {
      var t = function(k) { return Plugin.MihomoI18n.t(k) }
      var f = fix("reverted")
      var r = Notices.text({ kind: "autofix", data: f }, t, function() { return "" })
      verify(r.title.indexOf("DIRECT") !== -1 && r.body.indexOf("AI") !== -1, r.title + " / " + r.body)
      var down = Notices.text({ kind: "strict_down", data: { group: "WORK", nodes: 2, hosts: [{ host: "jira.corp.com", count: 12 }] } }, t, function() { return "" })
      verify(down.title.indexOf("WORK") !== -1 && down.body.indexOf("1") !== -1, down.body)
      mockPanel.noticeKey = "group:WORK"
      mockService.notices = { "group:WORK": { key: "group:WORK", kind: "strict_down", urgency: "critical", data: { group: "WORK", nodes: 2, hosts: [{ host: "jira.corp.com", count: 12, app: "slack-work" }] }, at: 1 } }
      var page = createTemporaryObject(noticeComponent, scene)
      wait(20)
      verify(findText(page, "jira.corp.com · slack-work"), "failing hosts are listed")
      findText(page, Plugin.MihomoI18n.t("nCheckNodes")).clicked()
      compare(mockService.last("group.delay").name, "WORK")
      mockPanel.noticeKey = "autofix:chatgpt.com"
    }

    function test_collapsed_outage_and_autofix_batch_notices() {
      var t = function(k) { return Plugin.MihomoI18n.t(k) }

      // Strict down with 0 failing hosts uses idle copy (no "failing hosts: 0").
      var idleStrict = Notices.text({ kind: "strict_down", data: { group: "AI", nodes: 2, hosts: [] } }, t, function() { return "" })
      compare(idleStrict.body, t("nStrictDownBodyIdle").arg(2))

      // Total outage collapsed into one notice.
      var allDown = Notices.text({
        kind: "dead_groups",
        data: {
          all_nodes: true, dead_nodes: 5, total_nodes: 5, total_groups: 4, strict: ["AI"], connections: 31,
          groups: [
            { name: "AI", nodes: 2, rules: 1, connections: 0, strict: true },
            { name: "PROXY", nodes: 3, rules: 5, connections: 20, strict: false }
          ]
        }
      }, t, function() { return "" })
      compare(allDown.title, t("nAllNodesDown"))
      verify(allDown.body.indexOf("5") !== -1 && allDown.body.indexOf("AI") !== -1, allDown.body)

      // Recovery & ephemeral notices carry transient + timeout.
      var up = Notices.text({ kind: "groups_alive", data: { all_nodes: true, down_ms: 180000 } }, t, function() { return "" })
      compare(up.title, t("nAllNodesUp"))
      verify(up.transient === true && up.timeout > 0, "groups_alive is transient")
      verify(up.body.indexOf("3") !== -1, up.body)
      var coreUp = Notices.text({ kind: "core_up", data: {} }, t, function() { return "" })
      verify(coreUp.transient === true && coreUp.timeout > 0, "core_up is transient")

      // NoticePage renders dead_groups list and recheck calls group.delay.
      mockPanel.noticeKey = "groups:down"
      mockService.notices = {
        "groups:down": {
          key: "groups:down", kind: "dead_groups", urgency: "critical", at: 1,
          data: {
            all_nodes: true, dead_nodes: 5, total_nodes: 5, total_groups: 2, strict: ["AI"], connections: 20,
            groups: [
              { name: "AI", nodes: 2, rules: 1, connections: 0, strict: true },
              { name: "PROXY", nodes: 3, rules: 5, connections: 20, strict: false }
            ]
          }
        }
      }
      var page = createTemporaryObject(noticeComponent, scene)
      wait(20)
      verify(findText(page, "AI · " + t("nStrictTag")), "strict group listed")
      verify(findText(page, "PROXY"), "non-strict group listed")
      findText(page, t("nCheckNodes")).clicked()
      compare(mockService.last("group.delay").name, "PROXY")

      // Autofix batch notice & NoticePage.
      var batch = Notices.text({
        kind: "autofix_batch",
        data: { count: 4, items: [{ host: "a.com", state: "trial", target: "AI" }, { host: "b.com", state: "trial", target: "PROXY" }, { host: "c.com", state: "found", target: "AI" }, { host: "d.com", state: "rolled_back", target: null }] }
      }, t, function() { return "" })
      compare(batch.title, t("nAutofixBatch").arg(4))
      compare(batch.body, t("nAndMore").arg("a.com → AI, b.com → PROXY, c.com → AI").arg(1))

      mockPanel.noticeKey = "autofix:batch"
      mockService.notices = {
        "autofix:batch": {
          key: "autofix:batch", kind: "autofix_batch", urgency: "normal", at: 2,
          data: { count: 2, items: [{ host: "a.com", state: "trial", target: "AI" }, { host: "b.com", state: "rolled_back", target: null }] }
        }
      }
      var batchPage = createTemporaryObject(noticeComponent, scene)
      wait(20)
      verify(findText(batchPage, "a.com → AI"), "batch item rendered")
      findText(batchPage, t("afInProblems")).clicked()
      compare(mockPanel.page, "problems")
      mockPanel.noticeKey = "autofix:chatgpt.com"
    }

    function test_presets_mute_and_command_actions() {
      var t = function(k) { return Plugin.MihomoI18n.t(k) }

      compare(Notices.detectPreset(Notices.PRESETS.balanced), "balanced")
      compare(Notices.detectPreset(Notices.PRESETS.critical), "critical")
      compare(Notices.detectPreset(Notices.PRESETS.detailed), "detailed")
      compare(Notices.detectPreset(Notices.PRESETS.off), "off")
      compare(Notices.detectPreset(Object.assign({}, Notices.PRESETS.balanced, { orphans: false })), "")

      var withMute = Notices.presetValues("critical", { muted_until: 12345 })
      compare(withMute.muted_until, 12345, "preset switch preserves mute")
      compare(withMute.dead_group, false)
      compare(withMute.core, true)

      verify(!Notices.isMuted({ muted_until: null }, 1000))
      verify(Notices.isMuted({ muted_until: 0 }, 1000))
      verify(Notices.isMuted({ muted_until: 2000 }, 1000))
      verify(!Notices.isMuted({ muted_until: 500 }, 1000))

      // dead_groups gets glyph + 3 inline --action buttons (Open, Check, Mute 1h), no --exec.
      var n = { key: "groups:down", kind: "dead_groups", urgency: "critical", data: { all_nodes: true, total_nodes: 5, total_groups: 2, groups: [] } }
      var txt = Notices.text(n, t, function() { return "" })
      var cmd = Notices.command(n, txt, 7, Plugin.Icons, t)
      verify(cmd.indexOf("-g") !== -1, "includes glyph")
      verify(cmd.indexOf("--exec") === -1, "actions replace --exec")
      var actionCount = cmd.filter(function(x) { return x === "--action" }).length
      compare(actionCount, 3)
      verify(cmd.indexOf("mute60") !== -1)

      // groups_alive is transient and uses --exec without action buttons.
      var up = { key: "groups:down", kind: "groups_alive", urgency: "low", data: { all_nodes: true, down_ms: 120000 } }
      var upCmd = Notices.command(up, Notices.text(up, t, function() { return "" }), 7, Plugin.Icons, t)
      verify(upCmd.indexOf("--transient") !== -1)
      verify(upCmd.indexOf("-t") !== -1)
      verify(upCmd.indexOf("--exec") !== -1)
      compare(upCmd.filter(function(x) { return x === "--action" }).length, 0)
    }

    function test_notify_settings_presets_and_mute() {
      var page = createTemporaryObject(settingsComponent, scene, { section: "notify" })
      wait(20)
      var crit = findText(page, Plugin.MihomoI18n.t("preset_critical"))
      verify(crit)
      mouseClick(crit)
      var saved = mockService.last("automation.set")
      compare(saved.notify.core, true)
      compare(saved.notify.dead_group, false)
      compare(saved.notify.traffic, false)

      var mute1h = findText(page, Plugin.MihomoI18n.t("mute1h"))
      verify(mute1h)
      mouseClick(mute1h)
      compare(mockService.last("notices.mute").minutes, 60)
    }

    function test_inbox_scroll_and_insert() {
      var notices = []
      for (var i = 0; i < 30; i++) notices.push({ key: "notice" + i, at: i + 1, kind: "core_up", data: {} })
      mockService.noticeList = notices
      var inbox = createTemporaryObject(inboxComponent, scene)
      var list = findChild(inbox, "noticeRows")
      wait(30)
      for (var j = 0; j < 29; j++) inbox.move(0, 1)
      tryVerify(function() { return list.atYEnd })
      mockService.noticeList = [{ key: "fresh", at: 34, kind: "core_up", data: {} }].concat(notices)
      tryCompare(inbox, "cursor", 30)
      tryVerify(function() { return list.atYEnd })
      inbox.activate()
      compare(mockPanel.openedNotice, "notice29")
      for (var k = 0; k < 30; k++) inbox.move(0, -1)
      tryVerify(function() { return list.atYBeginning })
    }

    function test_notices_inbox_page() {
      mockService.automation = Object.assign({}, mockService.automation, { notify: Object.assign({}, Notices.PRESETS.balanced, { muted_until: 0 }) })
      mockService.noticeList = [
        { key: "groups:down", kind: "dead_groups", urgency: "critical", at: 200, silent: false, data: { all_nodes: true, total_nodes: 3, total_groups: 2, groups: [] } },
        { key: "autofix:chatgpt.com", kind: "autofix", urgency: "low", at: 100, silent: true, data: fix("pinned") }
      ]
      mockService.unreadNotices = 2
      var inbox = createTemporaryObject(inboxComponent, scene)
      wait(20)
      verify(mockService.calls.some(function(c) { return c.method === "notices.mark_seen" }), "opening inbox marks notices seen")
      compare(inbox.items.length, 2)
      verify(findText(inbox, Plugin.MihomoI18n.t("notifMutedForever")), "muted banner visible")
      verify(findText(inbox, Plugin.MihomoI18n.t("nQuietTag")), "silent item displays quiet badge")

      // Filter to autofix only.
      var afTab = findText(inbox, Plugin.MihomoI18n.t("nFilterAutofix"))
      mouseClick(afTab)
      compare(inbox.items.length, 1)
      compare(inbox.items[0].key, "autofix:chatgpt.com")

      // Enter opens the selected notice.
      inbox.activate()
      compare(mockPanel.openedNotice, "autofix:chatgpt.com")

      // Confirm clearing the entire history even in a filtered view.
      var clear = find(inbox, "inboxClearBtn")
      mouseClick(clear)
      compare(mockService.noticeList.length, 2)
      mockService.clearFails = true
      mouseClick(clear)
      compare(mockPanel.toast, "Failed")
      compare(mockService.noticeList.length, 2)
      mockService.clearFails = false
      mouseClick(clear)
      mouseClick(clear)
      verify(mockService.calls.some(function(c) { return c.method === "notices.clear" }))
      compare(mockService.noticeList.length, 0)
    }
  }
}
