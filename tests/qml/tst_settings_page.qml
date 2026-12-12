import QtQuick
import QtTest
import "../../plugin" as Plugin

Rectangle {
  id: scene
  width: 860; height: 660
  color: "#1e1e2e"
  QtObject {
    id: service
    property var status: ({})
    property var issues: []
    property var fixing: ({})
    property var automation: ({ autofix: true, mode: "trial", failures: 3, window_min: 5, trial_min: 60, exclude_groups: [], strict_groups: [], ignore: [], notify: {}, probe_nodes: true })
    property color red: "#f38ba8"
    property color green: "#a6e3a1"
    property color yellow: "#f9e2af"
    property color peach: "#fab387"
    property var calls: []
    property bool rejectSettings: false
    function formatBytes(n) { return n + " B" }
    function clock(ms) { return "12:00" }
    function runFix(f) {}
    function request(m, params, cb) {
      calls = calls.concat([{ method: m, params: params }])
      if (!cb) return
      if (m === "settings.get") cb({ "mixed-port": 7897, "update-interval-hours": 12, "allow-lan": false, ipv6: false, "find-process-mode": "always",
        tun: { enable: true, stack: "gvisor" }, "geo-auto-update": true, "geo-update-interval": 24, dns: {}, "rule-sets": [] }, null)
      else if (m === "settings.set" && rejectSettings) cb(null, { message: "Failed" })
      else if (m === "backup.export") cb({ path: "/home/u/omarchy-mihomo-2026-10-27.json", rules: 12, profiles: 2 }, null)
      else if (m === "backup.import") cb({ rules: 12, profiles_added: ["Home"], profiles_kept: [], kept_tun: false, before: "/x" }, null)
      else if (m === "traffic.status") cb({ enabled: true, rows: 10, bytes: 4096 }, null)
      else if (m === "dns.get") cb({ settings: { policy: [], "fake-ip-filter": [] }, effective: { dns: {}, sniffer: false }, doh: "https://1.1.1.1/dns-query" }, null)
      else if (m === "core.updates") cb({ supported: true, current: "v1.19.32", geo: [] }, null)
      else cb([], null)
    }
  }
  QtObject {
    id: panel
    property string settingsTab: "main"
    property string moduleName: "mihomo"
    property var settings: ({})
    property var bar: null
    property string leftClick: "normal"
    property string rightClick: "large"
    property string notification: ""
    function notify(t) { notification = t }
    function forceKeys() {}
    function showPage(p) {}
  }
  Plugin.SettingsPage {
    id: page
    anchors.fill: parent
    anchors.margins: 20
    svc: service
    panel: panel
  }
  TestCase {
    name: "SettingsPage"
    when: windowShown
    function init() {
      Plugin.MihomoI18n.language = "ru"
      panel.settingsTab = "main"
      service.calls = []
      panel.notification = ""
      waitForRendering(page)
    }
    function test_port_validation_escape_and_refusal() {
      var field = findChild(page, "portField")
      compare(field.text, "7897")
      field.input.forceActiveFocus()
      var cases = ["0", "65536", "7897abc", "", "2.5", "-1"]
      for (var i = 0; i < cases.length; i++) {
        field.text = cases[i]
        keyClick(Qt.Key_Return)
        verify(!field.valid && field.input.activeFocus)
      }
      verify(!service.calls.some(c => c.method === "settings.set"))
      keyClick(Qt.Key_Escape)
      compare(field.text, "7897")
      verify(!field.input.activeFocus)
      service.rejectSettings = true
      field.input.forceActiveFocus()
      field.text = "8888"
      keyClick(Qt.Key_Return)
      service.rejectSettings = false
      compare(panel.notification, "Failed")
      verify(field.input.parent.dirty)
      field.input.forceActiveFocus()
      keyClick(Qt.Key_Escape)
      compare(field.text, "7897")
    }
    function test_keyboard_dns() {
      page.move(-1, 0)
      compare(panel.settingsTab, "dns")
      var field = findChild(page, "dnsServers")
      field.input.forceActiveFocus()
      field.text = "9.9.9.9"
      keyClick(Qt.Key_Escape)
      compare(field.text, "")
      verify(!field.input.activeFocus)
      verify(!service.calls.some(c => c.method === "dns.set"))
    }
    function flickableOf(item) {
      for (var f = item.parent; f; f = f.parent) if (f.contentHeight !== undefined && f.flick) return f
      return null
    }
    function last() { return service.calls[service.calls.length - 1] }

    function test_backup_export_then_import() {
      var exp = findChild(page, "backupExport")
      verify(exp.visible)
      // The main tab scrolls: bring the backup row into view.
      var f = flickableOf(exp)
      f.contentY = f.contentHeight - f.height
      waitForRendering(page)
      mouseClick(exp)
      compare(last().method, "backup.export")
      compare(last().params.path, null, "empty field: the daemon picks the path")
      compare(last().params.profiles, true)
      compare(findChild(page, "backupPath").text, "/home/u/omarchy-mihomo-2026-10-27.json")
      compare(panel.notification, "Сохранено: 12 правил, 2 профилей → /home/u/omarchy-mihomo-2026-10-27.json")
      // Toggle off profiles export.
      mouseClick(findChild(page, "backupProfilesSwitch"))
      mouseClick(exp)
      compare(last().params.profiles, false)
      // Import requires two-step confirmation.
      var imp = findChild(page, "backupImport")
      mouseClick(imp)
      compare(service.calls.filter(function(c) { return c.method === "backup.import" }).length, 0)
      mouseClick(imp)
      compare(service.calls.filter(function(c) { return c.method === "backup.import" })[0].params.path, "/home/u/omarchy-mihomo-2026-10-27.json")
      compare(panel.notification, "Загружено: 12 правил; профилей добавлено 1, оставлено как было 0")
      grabImage(scene).save("/tmp/omm-settings-main.png")
    }

    function test_left_click_writes_the_shell_entry() {
      var written = null
      panel.settings = { id: "mihomo", locale: "ru" }
      panel.bar = { shell: { updateEntryInline: function(id, entry) { written = { id: id, entry: entry } } } }
      var seg = findChild(page, "leftClickSetting")
      flickableOf(seg).contentY = 0
      waitForRendering(page)
      compare(seg.current, "normal")
      mouseClick(seg, 20, seg.height / 2)
      compare(written.id, "mihomo")
      compare(written.entry.leftClick, "compact")
      compare(written.entry.locale, "ru", "other settings are kept")
      panel.bar = null
      panel.settings = {}
    }

    function test_every_tab_opens() {
      var tabs = ["auto", "notify", "core", "dns", "main"]
      for (var i = 0; i < tabs.length; i++) {
        panel.settingsTab = tabs[i]
        waitForRendering(page)
      }
      verify(findChild(page, "backupExport").visible)
    }
  }
}
