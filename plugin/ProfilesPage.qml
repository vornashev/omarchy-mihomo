import QtCore
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import Quickshell
import qs.Commons
import qs.Commons as Commons

// Subscriptions and local configs; overrides are plain files opened in the editor.
Item {
  id: root
  property var svc
  property var panel

  property var items: []
  property var globalOverrides: []
  property string current: ""
  // Daemon's data directory, for opening profile and override files.
  property string dataRoot: Quickshell.env("HOME") + "/.local/share/omarchy-mihomo"
  property int cursor: 0
  property var busy: ({})
  property bool adding: false
  property string exportingId: ""
  property string confirmDeleteId: ""
  property var editing: null
  property bool savingMeta: false
  property string editError: ""
  readonly property bool typing: urlField.input.activeFocus || exportMenu.visible || exportDialog.visible || editDialog.visible

  function reload() {
    svc.request("profiles.list", null, function(r) {
      if (!r) return
      items = r.items
      globalOverrides = Array.isArray(r.global_overrides) ? r.global_overrides : []
      current = r.current || ""
      if (r.root) dataRoot = r.root
      cursor = Math.min(cursor, Math.max(0, items.length - 1))
    })
  }

  function setBusy(id, on) { var b = Object.assign({}, busy); if (on) b[id] = true; else delete b[id]; busy = b }

  function update(p) {
    setBusy(p ? p.id : "*", true)
    svc.request("profiles.update", p ? { id: p.id } : { force: true }, function(r, err) {
      setBusy(p ? p.id : "*", false)
      if (err) panel.notify(err.message)
      else {
        var failed = (r || []).filter(function(x) { return x.error })
        panel.notify(failed.length ? failed[0].name + ": " + failed[0].error : MihomoI18n.t("profileUpdated"))
      }
      reload()
    })
  }
  function use(p) {
    svc.request("profiles.select", { id: p.id }, function(r, err) { panel.notify(err ? err.message : MihomoI18n.t("profileSelected").arg(p.name)); reload() })
  }
  function del(p) {
    confirmDeleteId = ""
    confirmDeleteTimer.stop()
    svc.request("profiles.remove", { id: p.id }, function(r, err) { if (err) panel.notify(err.message); reload() })
  }
  function requestDelete(p) {
    if (!p || p.id === current) return
    if (confirmDeleteId === p.id) { del(p); return }
    confirmDeleteId = p.id
    confirmDeleteTimer.restart()
  }
  Timer { id: confirmDeleteTimer; interval: 4000; onTriggered: root.confirmDeleteId = "" }

  function openEditMeta(p) {
    if (!p) return
    editing = p
    editError = ""
    editName.text = p.name || ""
    editUrl.text = p.source && p.source.type === "remote" ? (p.source.url || "") : ""
    editUserAgent.text = p.source && p.source.type === "remote" ? (p.source.user_agent || "") : ""
    editInterval.text = p.interval_hours ? String(p.interval_hours) : ""
    editDialog.open()
    Qt.callLater(function() { editName.input.forceActiveFocus() })
  }
  function saveEditMeta() {
    if (!editing || savingMeta) return
    var name = editName.text.trim()
    if (!name) { editError = MihomoI18n.t("profileNameRequired"); return }
    var params = { id: editing.id, name: name }
    if (editing.source && editing.source.type === "remote") {
      var url = editUrl.text.trim()
      if (!url) { editError = MihomoI18n.t("profileUrlRequired"); return }
      params.url = url
      var ua = editUserAgent.text.trim()
      params.user_agent = ua === "" ? null : ua
      var rawInt = editInterval.text.trim()
      if (rawInt === "") {
        params.interval_hours = null
      } else {
        var parsed = parseInt(rawInt, 10)
        if (isNaN(parsed) || parsed < 1 || String(parsed) !== rawInt) {
          editError = MihomoI18n.t("profileIntervalInvalid")
          return
        }
        params.interval_hours = parsed
      }
    }
    savingMeta = true
    editError = ""
    svc.request("profiles.edit", params, function(r, err) {
      root.savingMeta = false
      if (err) { root.editError = err.message; return }
      editDialog.close()
      root.editing = null
      root.panel.notify(MihomoI18n.t("profileMetaSaved"))
      root.reload()
    })
  }
  function add() {
    var src = urlField.text.trim()
    if (src === "") return
    adding = true
    var params = src.indexOf("://") > 0 ? { url: src } : { path: src.replace(/^~/, Quickshell.env("HOME")) }
    svc.request("profiles.add", params, function(r, err) {
      adding = false
      if (err) { panel.notify(err.message); return }
      urlField.text = ""
      panel.notify(MihomoI18n.t("profileAdded"))
      reload()
    })
  }
  function openInEditor(path) {
    Quickshell.execDetached(["bash", "-c", "omarchy-launch-editor \"$1\" || xdg-open \"$1\"", "omm", path])
  }
  function editOverrides(p) {
    var dir = dataRoot + "/overrides/" + (p ? p.id : "global")
    Quickshell.execDetached(["bash", "-c", "mkdir -p \"$1\" && cd \"$1\" && touch merge.yaml rules.yaml proxies.yaml groups.yaml && omarchy-launch-editor \"$1\" || xdg-open \"$1\"", "omm", dir])
    panel.notify(MihomoI18n.t("overridesHint"))
  }
  // An empty local profile opened in the editor; the daemon notices each
  // save, so pasting a config and pressing Ctrl+S is all it takes.
  function newFile() {
    var typed = urlField.text.trim()
    var looksLikeSource = typed.indexOf("://") > 0 || typed.indexOf("/") === 0 || typed.indexOf("~") === 0
    var name = typed !== "" && !looksLikeSource ? typed : MihomoI18n.t("newFileName")
    svc.request("profiles.create", { name: name }, function(r, err) {
      if (err) { panel.notify(err.message); return }
      if (!looksLikeSource) urlField.text = ""
      openInEditor(r.path)
      panel.notify(MihomoI18n.t("newFileHint"))
      reload()
    })
  }
  function editFile(p) { openInEditor(dataRoot + "/profiles/" + p.id + ".yaml") }

  function chooseExport(profile, mode) {
    exportDialog.profileId = profile.id
    exportDialog.mode = mode
    var folder = String(exportDialog.currentFolder) || String(StandardPaths.writableLocation(StandardPaths.DownloadLocation))
    var name = profile.name.trim().replace(/\.ya?ml$/i, "").replace(/[\/\\\x00-\x1f]/g, "_").replace(/^\.+/, "").trim()
    var filename = (name || "mihomo-profile") + (mode === "effective" ? "-effective.yaml" : ".yaml")
    exportDialog.selectedFile = folder.replace(/\/$/, "") + "/" + encodeURIComponent(filename)
    exportDialog.open()
  }

  function fileUrlToPath(fileUrl) {
    var url = String(fileUrl || "")
    var raw = ""
    if (url.indexOf("file:///") === 0) raw = url.slice(7)
    else if (url.indexOf("file://localhost/") === 0) raw = url.slice(16)
    else return null
    try { return decodeURIComponent(raw) } catch (e) { return null }
  }

  function saveExport(id, mode, fileUrl) {
    var path = fileUrlToPath(fileUrl)
    if (!path) {
      panel.notify(MihomoI18n.t("profileExportLocalPath"))
      return
    }
    exportingId = id
    svc.request("profiles.export", { id: id, mode: mode, path: path }, function(r, err) {
      root.exportingId = ""
      if (err) { root.panel.notify(err.message); return }
      var message = MihomoI18n.t("profileExportSaved").arg(r.path)
      if (r.skipped_rules > 0) message += " · " + MihomoI18n.t("profileExportSkipped").arg(r.skipped_rules)
      root.panel.notify(message)
    })
  }

  ActionMenu {
    id: exportMenu
    objectName: "profileActions"
    width: Math.min(root.width - Style.space(16), Style.space(302))
    property var profile: ({})
    readonly property bool remote: !!profile.source && profile.source.type === "remote"
    onClosed: if (!exportDialog.visible) root.panel.forceKeys()
    ActionMenuItem {
      glyph: Icons.settings
      text: MihomoI18n.t(exportMenu.remote ? "profileSubscription" : "hintProfileEditMeta")
      onTriggered: Qt.callLater(root.openEditMeta, exportMenu.profile)
    }
    ActionMenuItem {
      glyph: Icons.edit
      text: MihomoI18n.t("profileOverridesMenu")
      onTriggered: root.editOverrides(exportMenu.profile)
    }
    ActionMenuItem {
      glyph: Icons.file
      visible: !exportMenu.remote
      height: visible ? implicitHeight : 0
      enabled: visible
      text: MihomoI18n.t("profileFileMenu")
      onTriggered: root.editFile(exportMenu.profile)
    }
    ActionMenuSeparator {}
    ActionMenuItem {
      glyph: Icons.down
      text: MihomoI18n.t("profileExportOriginal")
      hint: MihomoI18n.t("profileExportOriginalHint")
      enabled: !root.exportingId
      onTriggered: Qt.callLater(root.chooseExport, exportMenu.profile, "original")
    }
    ActionMenuItem {
      glyph: Icons.rules
      text: MihomoI18n.t("profileExportEffective")
      hint: MihomoI18n.t("profileExportEffectiveHint")
      enabled: !exportMenu.profile.draft && !root.exportingId
      onTriggered: Qt.callLater(root.chooseExport, exportMenu.profile, "effective")
    }
    ActionMenuSeparator {}
    ActionMenuItem {
      glyph: Icons.remove
      text: MihomoI18n.t("hintProfileDelete")
      enabled: exportMenu.profile.id !== root.current
      hint: enabled ? "" : MihomoI18n.t("hintActiveProfileDelete")
      dangerous: true
      onTriggered: root.requestDelete(exportMenu.profile)
    }
  }

  FileDialog {
    id: exportDialog
    property string profileId: ""
    property string mode: "original"
    title: MihomoI18n.t(mode === "effective" ? "profileExportEffective" : "profileExportOriginal")
    fileMode: FileDialog.SaveFile
    options: FileDialog.DontUseNativeDialog
    popupType: Popup.Item
    nameFilters: ["YAML (*.yaml *.yml)"]
    currentFolder: StandardPaths.writableLocation(StandardPaths.DownloadLocation) || StandardPaths.writableLocation(StandardPaths.HomeLocation)
    onAccepted: { root.saveExport(profileId, mode, selectedFile); root.panel.forceKeys() }
    onRejected: root.panel.forceKeys()
  }

  ProxyDialog {
    id: editDialog
    objectName: "profileEditDialog"
    title: MihomoI18n.t("profileEditTitle")
    busy: root.savingMeta
    onConfirmRequested: root.saveEditMeta()
    onClosed: { root.editing = null; root.editError = ""; root.panel.forceKeys() }
    Column {
      width: parent.width
      spacing: Style.space(4)
      Txt { text: MihomoI18n.t("profileFieldName"); dim: true; font.pixelSize: Style.font.bodySmall }
      Field { id: editName; objectName: "profileEditName"; width: parent.width; onAccepted: root.saveEditMeta(); onEscaped: editDialog.close() }
    }
    Column {
      visible: !!root.editing && root.editing.source && root.editing.source.type === "remote"
      width: parent.width
      spacing: Style.space(4)
      Txt { text: MihomoI18n.t("profileFieldUrl"); dim: true; font.pixelSize: Style.font.bodySmall }
      Field { id: editUrl; objectName: "profileEditUrl"; width: parent.width; placeholder: "https://..."; onAccepted: root.saveEditMeta(); onEscaped: editDialog.close() }
    }
    Column {
      visible: !!root.editing && root.editing.source && root.editing.source.type === "remote"
      width: parent.width
      spacing: Style.space(4)
      Txt { text: MihomoI18n.t("profileFieldUserAgent"); dim: true; font.pixelSize: Style.font.bodySmall }
      Field { id: editUserAgent; objectName: "profileEditUa"; width: parent.width; placeholder: MihomoI18n.t("profileFieldDefault"); onAccepted: root.saveEditMeta(); onEscaped: editDialog.close() }
    }
    Column {
      visible: !!root.editing && root.editing.source && root.editing.source.type === "remote"
      width: parent.width
      spacing: Style.space(4)
      Txt { text: MihomoI18n.t("profileFieldInterval"); dim: true; font.pixelSize: Style.font.bodySmall }
      Field { id: editInterval; objectName: "profileEditInterval"; width: Style.space(140); placeholder: MihomoI18n.t("profileFieldDefault"); onAccepted: root.saveEditMeta(); onEscaped: editDialog.close() }
    }
    Txt {
      visible: root.editError !== ""
      width: parent.width
      text: root.editError
      color: root.svc.red
      font.pixelSize: Style.font.bodySmall
      wrapMode: Text.Wrap
    }
    Row {
      spacing: Style.space(8)
      Btn { text: MihomoI18n.t("cancel"); enabled: !root.savingMeta; onClicked: editDialog.close() }
      Btn { objectName: "profileEditSave"; primary: true; text: MihomoI18n.t("save"); busy: root.savingMeta; enabled: !root.savingMeta; onClicked: root.saveEditMeta() }
    }
  }

  Connections {
    target: root.svc
    function onProfileSaved(info) { root.reload() }
  }

  function move(dx, dy) {
    cursor = Math.max(0, Math.min(items.length - 1, cursor + dy))
    list.positionViewAtIndex(cursor, ListView.Contain)
  }
  function activate() { if (items[cursor] && !items[cursor].draft) use(items[cursor]) }
  function remove() { if (items[cursor] && items[cursor].id !== current) requestDelete(items[cursor]) }
  function textKey(t) {
    if (t === "u" && items[cursor] && items[cursor].source.type === "remote") update(items[cursor])
    else if (t === "a" || t === "/") urlField.input.forceActiveFocus()
    else if (t === "e" && items[cursor]) editOverrides(items[cursor])
    else if (t === "r" && items[cursor]) openEditMeta(items[cursor])
    else if (t === "n") newFile()
    else if (t === "o" && items[cursor] && items[cursor].source.type === "local") editFile(items[cursor])
  }

  Component.onCompleted: reload()

  Column {
    id: head
    width: parent.width
    spacing: Style.space(12)
    Row {
      width: parent.width
      Column {
        width: parent.width - updAll.width - globalBtn.width - Style.space(8)
        spacing: Style.space(3)
        Txt { text: MihomoI18n.t("profilesTitle"); bold: true; font.pixelSize: Style.font.heading }
        Txt { text: MihomoI18n.t("profilesSubtitle"); dim: true; font.pixelSize: Style.font.body }
      }
      Btn {
        id: globalBtn
        objectName: "globalOverridesBtn"
        icon: Icons.edit
        text: MihomoI18n.t("globalOverrides") + (root.globalOverrides.length > 0 ? " · " + root.globalOverrides.length : "")
        tooltip: root.globalOverrides.length > 0
          ? MihomoI18n.t("overridesBadgeHint").arg(root.globalOverrides.join(", "))
          : MihomoI18n.t("hintGlobalOverrides")
        onClicked: root.editOverrides(null)
      }
      Item { width: Style.space(8); height: 1 }
      Btn { id: updAll; icon: Icons.refresh; text: MihomoI18n.t("updateAll"); busy: !!root.busy["*"]; onClicked: root.update(null) }
    }
    Row {
      width: parent.width
      spacing: Style.space(8)
      Field {
        id: urlField
        width: parent.width - addBtn.width - newBtn.width - Style.space(16)
        icon: Icons.add
        placeholder: MihomoI18n.t("addPlaceholder")
        onAccepted: root.add()
        onEscaped: { text = ""; input.focus = false; root.panel.forceKeys() }
      }
      Btn { id: addBtn; primary: true; text: MihomoI18n.t("add"); busy: root.adding; onClicked: root.add() }
      Btn { id: newBtn; icon: Icons.file; text: MihomoI18n.t("newFile"); tooltip: MihomoI18n.t("newFileHint"); onClicked: root.newFile() }
    }
  }

  ListView {
    id: list
    anchors.top: head.bottom
    anchors.topMargin: Style.space(12)
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    clip: true
    spacing: Style.space(6)
    model: root.items
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
    delegate: Rectangle {
      id: profileDelegate
      required property var modelData
      required property int index
      readonly property bool isCurrent: modelData.id === root.current
      readonly property var u: modelData.usage
      readonly property var activeOverrides: modelData && modelData.overrides ? modelData.overrides : []
      width: list.width - Style.space(6)
      height: col.implicitHeight + Style.space(20)
      radius: Style.cornerRadius
      color: isCurrent ? Style.selectedFillFor(Commons.Color.popups.text, Commons.Color.accent) : (index === root.cursor ? Style.hoverFillFor(Commons.Color.popups.text, Commons.Color.accent) : Util.alpha(Commons.Color.popups.text, 0.03))
      border.width: 1
      border.color: isCurrent ? Commons.Color.accent : Util.alpha(Commons.Color.popups.text, 0.12)
      MouseArea { anchors.fill: parent; onClicked: root.cursor = index; onDoubleClicked: if (!modelData.draft) root.use(modelData) }
      Column {
        id: col
        anchors.left: parent.left; anchors.leftMargin: Style.space(12)
        anchors.right: actions.left; anchors.rightMargin: Style.space(10)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(5)
        Row {
          width: parent.width
          spacing: Style.space(8)
          Txt {
            text: modelData.name
            bold: true
            width: Math.min(implicitWidth, Math.max(Style.space(80), parent.width - sourceChip.width - (activeChip.visible ? activeChip.width + parent.spacing : 0) - (draftChip.visible ? draftChip.width + parent.spacing : 0) - (overrideChip.visible ? overrideChip.width + parent.spacing : 0) - parent.spacing))
            elide: Text.ElideRight
          }
          Chip { id: sourceChip; showDot: false; text: modelData.source.type === "remote" ? MihomoI18n.t("remote") : MihomoI18n.t("local") }
          Chip { id: activeChip; visible: isCurrent; dot: root.svc.green; text: MihomoI18n.t("active") }
          Chip { id: draftChip; visible: !!modelData.draft; dot: root.svc.yellow; text: MihomoI18n.t("draft") }
          Chip {
            id: overrideChip
            objectName: "profileOverridesChip" + index
            visible: activeOverrides.length > 0
            dot: Commons.Color.accent
            text: MihomoI18n.t("overridesBadge").arg(activeOverrides.length)
            Hint {
              visible: ovHover.containsMouse && !ovHover.pressed
              text: MihomoI18n.t("overridesBadgeHint").arg(activeOverrides.join(", "))
            }
            MouseArea {
              id: ovHover
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.editOverrides(modelData)
            }
          }
        }
        Txt {
          width: parent.width
          text: modelData.draft ? MihomoI18n.t("newFileHint") : MihomoI18n.t("updatedAgo").arg(root.svc.ago(modelData.updated * 1000)) + (u && u.total > 0 ? " · " + MihomoI18n.t("usage").arg(root.svc.formatBytes(u.upload + u.download)).arg(root.svc.formatBytes(u.total)) : "") + (u && u.expire ? " · " + MihomoI18n.t("until").arg(new Date(u.expire * 1000).toLocaleDateString()) : "")
          dim: true; font.pixelSize: Style.font.bodySmall
        }
        Txt { visible: !!modelData.last_error; width: parent.width; text: modelData.last_error || ""; color: root.svc.red; font.pixelSize: Style.font.bodySmall; wrapMode: Text.Wrap; maximumLineCount: 2 }
      }
      Row {
        id: actions
        anchors.right: parent.right; anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(4)
        Btn { visible: !isCurrent && !modelData.draft; text: MihomoI18n.t("use"); onClicked: root.use(modelData) }
        Btn { visible: modelData.source.type === "remote"; ghost: true; icon: Icons.refresh; tooltip: MihomoI18n.t("hintProfileUpdate"); busy: !!root.busy[modelData.id]; onClicked: root.update(modelData) }
        Btn {
          objectName: "profileDeleteBtn" + index
          visible: !isCurrent && root.confirmDeleteId === modelData.id
          icon: Icons.remove
          text: MihomoI18n.t("confirmAction")
          tooltip: MihomoI18n.t("confirmDeleteHint")
          onClicked: root.requestDelete(modelData)
        }
        Btn {
          id: moreButton
          objectName: "profileActionsBtn" + index
          ghost: true
          icon: Icons.more
          tooltip: MihomoI18n.t("profileActions")
          busy: root.exportingId === modelData.id
          onClicked: {
            root.cursor = index
            exportMenu.profile = modelData
            exportMenu.popup(moreButton, Qt.point(moreButton.width - exportMenu.width, moreButton.height + Style.space(4)))
          }
        }
      }
    }
    Txt { visible: root.items.length === 0; anchors.centerIn: parent; text: MihomoI18n.t("noProfiles"); dim: true }
  }
}
