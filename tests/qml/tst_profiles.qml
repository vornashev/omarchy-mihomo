import QtQuick
import QtTest
import "../../plugin" as Plugin

Rectangle {
  id: scene
  width: 720; height: 520
  color: "#1e1e2e"

  QtObject {
    id: mockPanel
    property string toast: ""
    property int forceKeysCount: 0
    function notify(msg) { toast = msg }
    function forceKeys() { forceKeysCount++ }
  }

  QtObject {
    id: mockService
    property var calls: []
    property color green: "#a6e3a1"
    property color yellow: "#f9e2af"
    property color red: "#f38ba8"
    signal profileSaved(var info)
    function ago(ms) { return "5m ago" }
    function formatBytes(n) { return n + " B" }
    function request(method, params, cb) {
      calls.push({ method: method, params: params })
      if (method === "profiles.list") {
        cb({
          current: "p1",
          root: "/tmp/omm-test",
          global_overrides: ["merge.yaml"],
          items: [
            { id: "p1", name: "Local Config", source: { type: "local" }, updated: 1700000000, draft: false, overrides: ["merge.yaml", "rules.yaml"] },
            { id: "p2", name: "My Sub", source: { type: "remote", url: "https://example.test/sub" }, updated: 1700000000, draft: false, overrides: [] }
          ]
        }, null)
      } else if (method === "profiles.export") {
        cb({ path: params.path, skipped_rules: params.mode === "effective" ? 2 : 0 }, null)
      } else if (method === "profiles.update") {
        cb([{ id: params.id, name: "My Sub", outcome: "updated" }], null)
      } else if (cb) {
        cb({ ok: true }, null)
      }
    }
  }

  Component {
    id: pageComponent
    Plugin.ProfilesPage {
      anchors.fill: parent
      anchors.margins: 16
      svc: mockService
      panel: mockPanel
    }
  }

  TestCase {
    name: "Profiles"
    when: windowShown

    function init() {
      mockService.calls = []
      mockPanel.toast = ""
      mockPanel.forceKeysCount = 0
    }

    function test_export_url_decoding_and_error_recovery() {
      var page = createTemporaryObject(pageComponent, scene)
      verify(page)
      tryCompare(page.items, "length", 2)

      // Malformed percent encoding must not throw or leave exportingId stuck.
      page.saveExport("p1", "original", "file:///tmp/bad%ZZ.yaml")
      compare(page.exportingId, "")
      verify(mockPanel.toast.length > 0)
      compare(mockService.calls.filter(function(c) { return c.method === "profiles.export" }).length, 0)

      // Standard file:/// URL with spaces and UTF-8.
      page.saveExport("p2", "effective", "file:///tmp/My%20Sub%20%D0%9F.yaml")
      compare(page.exportingId, "")
      var exp = mockService.calls.filter(function(c) { return c.method === "profiles.export" })
      compare(exp.length, 1)
      compare(exp[0].params.path, "/tmp/My Sub П.yaml")
      compare(exp[0].params.mode, "effective")

      // file://localhost/... URL is accepted too.
      page.saveExport("p1", "original", "file://localhost/tmp/local.yaml")
      exp = mockService.calls.filter(function(c) { return c.method === "profiles.export" })
      compare(exp.length, 2)
      compare(exp[1].params.path, "/tmp/local.yaml")
    }

    function test_update_shortcut_skips_local_profile() {
      var page = createTemporaryObject(pageComponent, scene)
      tryCompare(page.items, "length", 2)
      page.cursor = 0 // local profile
      page.textKey("u")
      compare(mockService.calls.filter(function(c) { return c.method === "profiles.update" }).length, 0)
      page.move(0, 1) // remote profile
      page.textKey("u")
      compare(mockService.calls.filter(function(c) { return c.method === "profiles.update" }).length, 1)
    }

    function test_profile_menu() {
      var page = createTemporaryObject(pageComponent, scene)
      wait(30)
      var menu = findChild(page, "profileActions")
      mouseClick(findChild(page, "profileActionsBtn0"))
      tryVerify(function() { return menu.opened })
      verify(!menu.itemAt(menu.count - 1).enabled)
      menu.close()
      mouseClick(findChild(page, "profileActionsBtn1"))
      tryVerify(function() { return menu.opened })
      verify(menu.itemAt(menu.count - 1).enabled)
      compare(menu.itemAt(0).text, Plugin.MihomoI18n.t("profileSubscription"))
      menu.close()
    }

    function test_edit_meta_and_two_step_delete() {
      var page = createTemporaryObject(pageComponent, scene)
      tryCompare(page.items, "length", 2)
      page.openEditMeta(page.items[1])
      verify(page.typing)
      findChild(page, "profileEditName").text = "Renamed Sub"
      findChild(page, "profileEditUrl").text = "https://new.example/sub"
      findChild(page, "profileEditInterval").text = "6"
      page.saveEditMeta()
      var edits = mockService.calls.filter(function(c) { return c.method === "profiles.edit" })
      compare(edits.length, 1)
      compare(edits[0].params.id, "p2")
      compare(edits[0].params.name, "Renamed Sub")
      compare(edits[0].params.url, "https://new.example/sub")
      compare(edits[0].params.interval_hours, 6)
      compare(edits[0].params.user_agent, null)

      // First delete press only arms confirmation; second deletes.
      page.requestDelete(page.items[1])
      compare(page.confirmDeleteId, "p2")
      compare(mockService.calls.filter(function(c) { return c.method === "profiles.remove" }).length, 0)
      page.requestDelete(page.items[1])
      compare(mockService.calls.filter(function(c) { return c.method === "profiles.remove" }).length, 1)
    }

    function test_override_badges_reflect_non_empty_files() {
      var page = createTemporaryObject(pageComponent, scene)
      tryCompare(page.items, "length", 2)
      waitForRendering(page)
      compare(page.globalOverrides.length, 1)
      verify(findChild(page, "globalOverridesBtn").text.indexOf("1") !== -1)
      verify(findChild(page, "profileOverridesChip0").visible)
      verify(!findChild(page, "profileOverridesChip1").visible)
    }
  }
}
