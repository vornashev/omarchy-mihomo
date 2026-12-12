import QtCore
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import qs.Commons
import "." as Mihomo

// Managed settings: applied on top of every profile.
Item {
  id: root
  property var svc
  property var panel

  property var s: null
  property bool saving: false
  property bool includeProfiles: true
  property bool confirmTrafficClear: false
  property bool confirmBackupImport: false
  readonly property bool typing: portField.input.activeFocus || intervalField.input.activeFocus || automation.typing || core.typing || dnsPage.typing || backupPath.input.activeFocus || backupSaveDialog.visible || backupOpenDialog.visible

  function move(dx, dy) { if (dx) pageTabs.step(dx) }
  function reload() { svc.request("settings.get", null, function(r) { if (r) s = r }) }

  function save(patch) {
    saving = true
    svc.request("settings.set", patch, function(r, err) {
      saving = false
      panel.notify(err ? err.message : MihomoI18n.t("settingsSaved"))
      reload()
    })
  }

  // The plugin's own entry in shell.json, as the shell's settings form writes it.
  function setSetting(key, value) {
    var bar = panel.bar
    if (!bar || !bar.shell || typeof bar.shell.updateEntryInline !== "function") {
      if (key === "locale") MihomoI18n.language = MihomoI18n.resolve(value)
      return
    }
    var entry = { id: panel.moduleName }
    for (var k in panel.settings) if (k !== "id") entry[k] = panel.settings[k]
    entry[key] = value
    bar.shell.updateEntryInline(panel.moduleName, entry)
  }

  property string backupBusy: ""
  function fileUrlToPath(fileUrl) {
    var url = String(fileUrl || "")
    var raw = ""
    if (url.indexOf("file:///") === 0) raw = url.slice(7)
    else if (url.indexOf("file://localhost/") === 0) raw = url.slice(16)
    else return null
    try { return decodeURIComponent(raw) } catch (e) { return null }
  }
  function backup(method, params) {
    backupBusy = method === "backup.export" ? "export" : "import"
    confirmBackupImport = false
    backupImportTimer.stop()
    svc.request(method, params, function(r, err) {
      root.backupBusy = ""
      if (err) { root.panel.notify(err.message); return }
      if (method === "backup.export") {
        backupPath.text = r.path
        root.panel.notify(MihomoI18n.t("backupSaved").arg(r.rules).arg(r.profiles).arg(r.path))
      } else {
        root.panel.notify(MihomoI18n.t("backupLoaded").arg(r.rules).arg((r.profiles_added || []).length).arg((r.profiles_kept || []).length))
        root.reload()
      }
    }, true)
  }
  function requestBackupImport() {
    var path = backupPath.text.trim()
    if (!path || backupBusy !== "") return
    if (!confirmBackupImport) {
      confirmBackupImport = true
      backupImportTimer.restart()
      return
    }
    backup("backup.import", { path: path })
  }
  function requestTrafficClear() {
    if (!traffic || traffic.rows <= 0) return
    if (!confirmTrafficClear) {
      confirmTrafficClear = true
      trafficClearTimer.restart()
      return
    }
    confirmTrafficClear = false
    trafficClearTimer.stop()
    svc.request("traffic.clear", null, function(r, err) {
      if (r) root.traffic = r
      root.panel.notify(err ? err.message : MihomoI18n.t("trafficCleared"))
    })
  }
  Timer { id: backupImportTimer; interval: 4000; onTriggered: root.confirmBackupImport = false }
  Timer { id: trafficClearTimer; interval: 4000; onTriggered: root.confirmTrafficClear = false }

  FileDialog {
    id: backupSaveDialog
    objectName: "backupSaveDialog"
    title: MihomoI18n.t("backupExport")
    fileMode: FileDialog.SaveFile
    options: FileDialog.DontUseNativeDialog
    popupType: Popup.Item
    nameFilters: ["JSON (*.json)"]
    currentFolder: StandardPaths.writableLocation(StandardPaths.HomeLocation)
    onAccepted: {
      var p = root.fileUrlToPath(selectedFile)
      if (!p) root.panel.notify(MihomoI18n.t("backupLocalPath"))
      else root.backup("backup.export", { path: p, profiles: root.includeProfiles })
      root.panel.forceKeys()
    }
    onRejected: root.panel.forceKeys()
  }

  FileDialog {
    id: backupOpenDialog
    objectName: "backupOpenDialog"
    title: MihomoI18n.t("backupImport")
    fileMode: FileDialog.OpenFile
    options: FileDialog.DontUseNativeDialog
    popupType: Popup.Item
    nameFilters: ["JSON (*.json)"]
    currentFolder: StandardPaths.writableLocation(StandardPaths.HomeLocation)
    onAccepted: {
      var p = root.fileUrlToPath(selectedFile)
      if (!p) root.panel.notify(MihomoI18n.t("backupLocalPath"))
      else { backupPath.text = p; root.confirmBackupImport = false }
      root.panel.forceKeys()
    }
    onRejected: root.panel.forceKeys()
  }

  property var traffic: null
  function reloadTraffic() { svc.request("traffic.status", null, function(r) { if (r) traffic = r }) }

  Component.onCompleted: { reload(); reloadTraffic() }

  Column {
    id: header
    width: parent.width
    spacing: Style.space(12)
    Column {
      spacing: Style.space(3)
      Txt { text: MihomoI18n.t("settingsTitle"); bold: true; font.pixelSize: Style.font.heading }
      Txt { text: MihomoI18n.t("settingsSubtitle"); dim: true; font.pixelSize: Style.font.body }
    }
    Seg {
      id: pageTabs
      current: root.panel.settingsTab
      model: [{ key: "main", label: MihomoI18n.t("settingsTabMain") }, { key: "auto", label: MihomoI18n.t("settingsTabAuto") }, { key: "notify", label: MihomoI18n.t("settingsTabNotify") }, { key: "core", label: MihomoI18n.t("settingsTabCore") }, { key: "dns", label: "DNS" }]
      onPicked: function(k) { root.panel.settingsTab = k }
    }
  }

  AutomationSettings {
    id: automation
    visible: root.panel.settingsTab === "auto" || root.panel.settingsTab === "notify"
    section: root.panel.settingsTab
    anchors.top: header.bottom
    anchors.topMargin: Style.space(16)
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    svc: root.svc
    panel: root.panel
  }

  DnsSettings {
    id: dnsPage
    objectName: "dnsSettings"
    visible: root.panel.settingsTab === "dns"
    anchors.top: header.bottom
    anchors.topMargin: Style.space(16)
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    svc: root.svc
    panel: root.panel
  }

  Flickable {
    visible: root.panel.settingsTab === "core"
    anchors.top: header.bottom
    anchors.topMargin: Style.space(16)
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    contentHeight: core.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

    CoreSettings {
      id: core
      objectName: "coreSettings"
      width: parent.width - Style.space(8)
      svc: root.svc
      panel: root.panel
      settings: root.s
      onSave: function(patch) { root.save(patch) }
    }
  }

  Flickable {
    visible: root.s !== null && root.panel.settingsTab === "main"
    anchors.top: header.bottom
    anchors.topMargin: Style.space(16)
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    contentHeight: mainCol.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

  Column {
    id: mainCol
    width: parent.width - Style.space(8)
    spacing: Style.space(16)

    Banner {
      width: parent.width
      visible: !!root.svc && root.svc.releaseAction === "update" && !!root.svc.needsRelease
      text: root.svc && root.svc.runtimeError || MihomoI18n.t("runtimeHint")
      action: visible && !root.svc.runtimeBusy ? MihomoI18n.t("updateRuntime") : ""
      onActionClicked: root.svc.startDaemon()
    }

    Banner {
      objectName: "versionSkewBanner"
      width: parent.width
      visible: !!root.svc && !!root.svc.versionSkew && !(root.svc.releaseAction === "update" && !!root.svc.needsRelease)
      tone: "warn"
      toneColor: root.svc.yellow
      text: MihomoI18n.t("versionSkewBanner").arg(root.svc && root.svc.pluginVersion ? root.svc.pluginVersion : "").arg(root.svc && root.svc.daemonVersion ? root.svc.daemonVersion : "")
    }

    IssueList { width: parent.width; svc: root.svc; only: ["other_core", "core_no_caps", "tun_failed", "core_stopped"] }

    // Which window each mouse button opens on the bar icon.
    Repeater {
      model: [
        { key: "leftClick", label: MihomoI18n.t("leftClick"), hint: MihomoI18n.t("leftClickHint") },
        { key: "rightClick", label: MihomoI18n.t("rightClick"), hint: MihomoI18n.t("rightClickHint") }
      ]
      Row {
        required property var modelData
        width: parent.width
        Column {
          width: parent.width - clickSeg.width
          spacing: Style.space(2)
          Txt { text: modelData.label }
          Txt { width: parent.width - Style.space(16); text: modelData.hint; dim: true; font.pixelSize: Style.font.bodySmall; wrapMode: Text.WordWrap }
        }
        Seg {
          id: clickSeg
          objectName: modelData.key + "Setting"
          anchors.verticalCenter: parent.verticalCenter
          current: root.panel[modelData.key]
          model: [{ key: "compact", label: MihomoI18n.t("windowCompact") }, { key: "normal", label: MihomoI18n.t("windowNormal") }, { key: "large", label: MihomoI18n.t("windowLarge") }]
          onPicked: function(k) { root.setSetting(modelData.key, k) }
        }
      }
    }

    Repeater {
      model: root.s ? [
        { label: "TUN", hint: MihomoI18n.t("tunHint"), key: "tun", on: root.s.tun.enable },
        { label: MihomoI18n.t("allowLan"), hint: MihomoI18n.t("allowLanHint"), key: "allow-lan", on: root.s["allow-lan"] },
        { label: "IPv6", hint: MihomoI18n.t("ipv6Hint"), key: "ipv6", on: root.s.ipv6 },
        { label: MihomoI18n.t("processNames"), hint: MihomoI18n.t("processNamesHint"), key: "find-process-mode", on: root.s["find-process-mode"] === "always" }
      ] : []
      Row {
        required property var modelData
        width: parent.width
        Column {
          width: parent.width - sw.width
          spacing: Style.space(2)
          Txt { text: modelData.label }
          Txt { text: modelData.hint; dim: true; font.pixelSize: Style.font.bodySmall }
        }
        Mihomo.Switch {
          id: sw
          Accessible.name: modelData.label
          anchors.verticalCenter: parent.verticalCenter
          enabled: !root.saving
          checked: !!modelData.on
          onToggled: {
            var p = {}
            if (modelData.key === "tun") p.tun = { enable: !modelData.on }
            else if (modelData.key === "find-process-mode") p["find-process-mode"] = modelData.on ? "strict" : "always"
            else p[modelData.key] = !modelData.on
            root.save(p)
          }
        }
      }
    }

    Row {
      objectName: "trafficSetting"
      width: parent.width
      Column {
        width: parent.width - trafficClear.width - trafficSwitch.width - Style.space(12)
        spacing: Style.space(2)
        Txt { text: MihomoI18n.t("trafficSettings") }
        Txt {
          width: parent.width
          text: MihomoI18n.t("trafficSettingsHint") + (root.traffic && root.traffic.rows ? "  " + MihomoI18n.t("trafficSettingsSize").arg(root.traffic.rows).arg(root.svc.formatBytes(root.traffic.bytes)) : "")
          dim: true; font.pixelSize: Style.font.bodySmall
        }
      }
      Btn {
        id: trafficClear
        objectName: "trafficClearBtn"
        ghost: !root.confirmTrafficClear
        anchors.verticalCenter: parent.verticalCenter
        text: root.confirmTrafficClear ? MihomoI18n.t("confirmAction") : MihomoI18n.t("trafficClear")
        enabled: root.traffic !== null && root.traffic.rows > 0
        onClicked: root.requestTrafficClear()
      }
      Item { width: Style.space(12); height: 1 }
      Mihomo.Switch {
        id: trafficSwitch
        Accessible.name: MihomoI18n.t("trafficSettings")
        anchors.verticalCenter: parent.verticalCenter
        checked: root.traffic === null || root.traffic.enabled
        onToggled: root.svc.request("traffic.set", { enabled: !(root.traffic === null || root.traffic.enabled) }, function(r) { if (r) root.traffic = r })
      }
    }

    Row {
      spacing: Style.space(16)
      Txt { text: MihomoI18n.t("tunStack"); width: Style.space(200); anchors.verticalCenter: parent.verticalCenter }
      Seg {
        current: root.s ? root.s.tun.stack : ""
        model: [{ key: "gvisor", label: "gVisor" }, { key: "system", label: "system" }, { key: "mixed", label: "mixed" }]
        onPicked: function(k) { root.save({ tun: { stack: k } }) }
      }
    }

    Row {
      spacing: Style.space(16)
      Txt { text: MihomoI18n.t("mixedPort"); width: Style.space(200); anchors.verticalCenter: parent.verticalCenter }
      NumberSetting {
        id: portField
        objectName: "portField"
        Accessible.name: MihomoI18n.t("mixedPort")
        width: Style.space(126)
        panel: root.panel
        applied: root.s ? root.s["mixed-port"] : null
        minimum: 1
        maximum: 65535
        onSubmit: function(n) { root.save({ "mixed-port": n }) }
      }
      Txt { text: MihomoI18n.t("enterToSave"); faint: true; font.pixelSize: Style.font.bodySmall; anchors.verticalCenter: parent.verticalCenter }
    }

    Row {
      spacing: Style.space(16)
      Txt { text: MihomoI18n.t("updateInterval"); width: Style.space(200); anchors.verticalCenter: parent.verticalCenter }
      NumberSetting {
        id: intervalField
        objectName: "intervalField"
        Accessible.name: MihomoI18n.t("updateInterval")
        width: Style.space(150)
        panel: root.panel
        applied: root.s ? root.s["update-interval-hours"] : null
        minimum: 0
        onSubmit: function(n) { root.save({ "update-interval-hours": n }) }
      }
      Txt { text: MihomoI18n.t("hours0off"); faint: true; font.pixelSize: Style.font.bodySmall; anchors.verticalCenter: parent.verticalCenter }
    }

    Row {
      spacing: Style.space(16)
      Txt { text: MihomoI18n.t("language"); width: Style.space(200); anchors.verticalCenter: parent.verticalCenter }
      Seg {
        current: { var s = String((root.panel.settings || {}).locale || "auto"); return s === "ru" || s === "en" ? s : "auto" }
        model: [{ key: "auto", label: MihomoI18n.t("languageAuto") }, { key: "ru", label: "Русский" }, { key: "en", label: "English" }]
        onPicked: function(k) { root.setSetting("locale", k) }
      }
    }

    Rectangle { width: parent.width; height: 1; color: Tone.outline }

    // One file for another machine or a reinstall.
    Column {
      width: parent.width
      spacing: Style.space(8)
      Txt { text: MihomoI18n.t("backupTitle"); bold: true }
      Txt { width: parent.width; text: MihomoI18n.t("backupHint"); dim: true; font.pixelSize: Style.font.bodySmall; wrapMode: Text.Wrap }
      Row {
        width: parent.width
        Column {
          width: parent.width - backupProfilesSwitch.width
          spacing: Style.space(2)
          Txt { text: MihomoI18n.t("backupIncludeProfiles"); font.pixelSize: Style.font.body }
          Txt { width: parent.width - Style.space(12); text: MihomoI18n.t("backupIncludeProfilesHint"); dim: true; font.pixelSize: Style.font.bodySmall; wrapMode: Text.Wrap }
        }
        Mihomo.Switch {
          id: backupProfilesSwitch
          Accessible.name: MihomoI18n.t("backupIncludeProfiles")
          objectName: "backupProfilesSwitch"
          anchors.verticalCenter: parent.verticalCenter
          checked: root.includeProfiles
          onToggled: root.includeProfiles = !root.includeProfiles
        }
      }
      Row {
        width: parent.width
        spacing: Style.space(8)
        Field {
          id: backupPath
          objectName: "backupPath"
          width: Math.max(Style.space(120), parent.width - browseBtn.width - saveAsBtn.width - exportBtn.width - importBtn.width - parent.spacing * 4)
          placeholder: MihomoI18n.t("backupPathHint")
          onTextChanged: root.confirmBackupImport = false
          onEscaped: { input.focus = false; root.panel.forceKeys() }
        }
        Btn {
          id: browseBtn
          objectName: "backupBrowse"
          ghost: true
          icon: Icons.file
          tooltip: MihomoI18n.t("backupBrowse")
          enabled: root.backupBusy === ""
          onClicked: backupOpenDialog.open()
        }
        Btn {
          id: saveAsBtn
          objectName: "backupSaveAs"
          ghost: true
          icon: Icons.disk
          tooltip: MihomoI18n.t("backupSaveAs")
          enabled: root.backupBusy === ""
          onClicked: {
            var d = new Date()
            var stamp = d.getFullYear() + "-" + ("0" + (d.getMonth() + 1)).slice(-2) + "-" + ("0" + d.getDate()).slice(-2)
            var folder = String(backupSaveDialog.currentFolder || StandardPaths.writableLocation(StandardPaths.HomeLocation)).replace(/\/$/, "")
            backupSaveDialog.selectedFile = folder + "/omarchy-mihomo-" + stamp + ".json"
            backupSaveDialog.open()
          }
        }
        Btn {
          id: exportBtn
          objectName: "backupExport"
          icon: Icons.down
          text: MihomoI18n.t("backupExport")
          busy: root.backupBusy === "export"
          enabled: root.backupBusy === ""
          onClicked: root.backup("backup.export", { path: backupPath.text.trim() || null, profiles: root.includeProfiles })
        }
        Btn {
          id: importBtn
          objectName: "backupImport"
          primary: root.confirmBackupImport
          icon: Icons.up
          text: root.confirmBackupImport ? MihomoI18n.t("confirmAction") : MihomoI18n.t("backupImport")
          busy: root.backupBusy === "import"
          enabled: root.backupBusy === "" && backupPath.text.trim() !== ""
          onClicked: root.requestBackupImport()
        }
      }
    }

    Txt { width: parent.width; text: MihomoI18n.t("settingsFootnote"); faint: true; font.pixelSize: Style.font.bodySmall; wrapMode: Text.Wrap }
  }
  }
}
