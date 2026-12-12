import QtQuick
import QtTest
import "../../plugin" as Plugin

Rectangle {
  id: scene
  width: 720; height: 480
  color: "#1e1e2e"

  QtObject {
    id: mockPanel
    property string toast: ""
    function notify(msg) { toast = msg }
    function forceKeys() {}
  }

  QtObject {
    id: mockService
    property var calls: []
    property color red: "#f38ba8"
    property color yellow: "#f9e2af"
    property color green: "#a6e3a1"
    function ago(ms) { return "5m ago" }
    function formatBytes(n) { return n + " B" }
    function request(method, params, cb) {
      calls.push({ method: method, params: params })
      if (method === "proxy_providers.get") {
        cb({ profile_id: "p1", revision: "r1", definition: { url: "https://sub.test/p.yaml", interval: 3600 } }, null)
      } else if (cb) {
        cb({ ok: true }, null)
      }
    }
  }

  Plugin.ProxyProvidersPanel {
    id: panelView
    anchors.fill: parent
    anchors.margins: 16
    svc: mockService
    panel: mockPanel
    profileId: "p1"
    property int refreshCount: 0
    onRefreshed: refreshCount++
    items: [
      { name: "main-sub", vehicle: "HTTP", count: 12, alive: 10, failed: 2, updated_at: "2026-12-01T10:00:00Z", usage: { upload: 100, download: 850, total: 1000, expire: 1900000000 } },
      { name: "broken-sub", vehicle: "HTTP", count: 0, alive: 0, failed: 0, updated_at: "0001-01-01T00:00:00Z", usage: null }
    ]
  }

  TestCase {
    name: "ProxyProvidersPanel"
    when: windowShown

    function init() {
      mockService.calls = []
      mockPanel.toast = ""
      panelView.refreshCount = 0
      panelView.editingSub = null
      waitForRendering(panelView)
    }

    function test_refresh_healthcheck_and_empty_provider() {
      // Empty provider still renders with Refresh enabled, Healthcheck disabled.
      var brokenRefresh = findChild(panelView, "providerListRefresh1")
      var brokenCheck = findChild(panelView, "providerListCheck1")
      verify(brokenRefresh && brokenRefresh.enabled)
      verify(brokenCheck && !brokenCheck.enabled)

      mouseClick(brokenRefresh)
      compare(mockService.calls[0].method, "proxy_providers.refresh")
      compare(mockService.calls[0].params.name, "broken-sub")
      compare(panelView.refreshCount, 1)

      var mainCheck = findChild(panelView, "providerListCheck0")
      verify(mainCheck && mainCheck.enabled)
      mouseClick(mainCheck)
      compare(mockService.calls[1].method, "proxy_providers.healthcheck")
      compare(mockService.calls[1].params.name, "main-sub")
      compare(panelView.refreshCount, 2)
    }

    function test_edit_provider_settings() {
      panelView.openEdit("main-sub")
      verify(panelView.typing)
      compare(panelView.draft.url, "https://sub.test/p.yaml")
      panelView.saveEdit()
      var saves = mockService.calls.filter(function(c) { return c.method === "proxy_providers.save" })
      compare(saves.length, 1)
      compare(saves[0].params.name, "main-sub")
      compare(saves[0].params.profile_id, "p1")
      verify(!panelView.typing)
    }
  }
}
