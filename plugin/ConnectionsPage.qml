import QtQuick
import QtQml
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "RuleModels.js" as RuleModels
import "SearchModels.js" as SM

// Live connections, polled only while this page is open.
Item {
  id: root
  property var svc
  property var panel

  property var conns: []
  property string search: ""
  property alias cursor: selection.index
  ListSelection {
    id: selection
    items: root.shown
    onReveal: function(row) { list.positionViewAtIndex(row, ListView.Contain) }
  }
  property bool paused: false
  property bool confirmCloseAll: false
  readonly property bool typing: filter.input.activeFocus || connMenu.visible
  readonly property bool hasSubsetFilter: search.trim() !== "" && shown.length > 0 && shown.length < conns.length

  readonly property var shown: conns.filter(function(c) {
    return search === "" || SM.connMatches(c, search.toLowerCase())
  })

  property string loadError: ""
  property bool loaded: false
  function reload() {
    svc.request("connections.list", null, function(r, err) {
      loaded = true
      loadError = err ? err.message : (!r ? MihomoI18n.t("loadFailed") : "")
      if (!r) { conns = []; return }
      var list = r.connections || []
      list.sort(function(a, b) { return (b.download + b.upload) - (a.download + a.upload) })
      conns = list
      if (cursor >= 0) Qt.callLater(selection.showCurrent)
    })
  }
  function closeConn(c) { svc.request("connections.close", { id: c.id }, function() { reload() }) }
  function closeFiltered() {
    var ids = shown.map(function(c) { return c.id })
    if (ids.length === 0) return
    var left = ids.length
    var closed = 0
    ids.forEach(function(id) {
      svc.request("connections.close", { id: id }, function(r, err) {
        if (!err) closed++
        if (--left === 0) {
          if (root.panel && closed > 0) root.panel.notify(MihomoI18n.t("closedConns").arg(closed))
          root.reload()
        }
      })
    })
  }
  function requestCloseAll() {
    if (!confirmCloseAll) {
      confirmCloseAll = true
      closeAllConfirmTimer.restart()
      return
    }
    confirmCloseAll = false
    closeAllConfirmTimer.stop()
    svc.request("connections.close", null, function(r, err) {
      if (err && root.panel) root.panel.notify(err.message)
      root.reload()
    })
  }
  Timer { id: closeAllConfirmTimer; interval: 4000; onTriggered: root.confirmCloseAll = false }
  function togglePause() {
    paused = !paused
    if (!paused) reload()
  }

  function move(dx, dy) { cursor = Math.max(0, Math.min(shown.length - 1, cursor + dy)); list.positionViewAtIndex(cursor, ListView.Contain) }
  function remove() { if (shown[cursor]) closeConn(shown[cursor]) }
  function textKey(t) {
    if (t === "/") filter.input.forceActiveFocus()
    else if (t === "p") togglePause()
    else if (t === "r" && shown[cursor]) ruleFor(shown[cursor], RuleModels.quickDefault(RuleModels.origin(shown[cursor])), false)
    else if (t === "R" && shown[cursor]) ruleFor(shown[cursor], RuleModels.quickDefault(RuleModels.origin(shown[cursor])), true)
    else if (t === "m" && shown[cursor]) openMenu(shown[cursor], null)
  }

  // Rule editor for a connection, with `scope` ({kind, value}) chosen.
  function ruleFor(conn, scope, full) {
    var spec = { from: "connections", origin: RuleModels.origin(conn), full: full }
    if (scope) { spec.kind = scope.kind; spec.value = scope.value }
    panel.openRule(spec)
  }
  function openMenu(conn, anchor) {
    connMenu.conn = conn
    if (anchor) connMenu.popup(anchor, anchor.width - connMenu.width, anchor.height + Style.space(4))
    else connMenu.popup()
  }
  function copyHost(conn) {
    var o = RuleModels.origin(conn)
    clipboard.text = o.host || o.ip
    clipboard.selectAll(); clipboard.copy(); clipboard.deselect()
    panel.notify(MihomoI18n.t("copiedToast").arg(clipboard.text))
  }
  TextEdit { id: clipboard; visible: false }

  // A host picked in the title bar search.
  function takeFilter() {
    if (!panel.connectionsFilter) return
    filter.text = panel.connectionsFilter
    panel.connectionsFilter = ""
    cursor = 0
  }
  Connections { target: root.panel; function onConnectionsFilterChanged() { root.takeFilter() } }

  Component.onCompleted: { takeFilter(); reload() }
  Timer { id: pollTimer; interval: 2000; running: !root.paused; repeat: true; onTriggered: root.reload() }

  Row {
    id: head
    width: parent.width
    spacing: Style.space(8)
    Column {
      width: Math.max(Style.space(120), parent.width - filter.width - pauseBtn.width - (closeFilteredBtn.visible ? closeFilteredBtn.width + parent.spacing : 0) - closeAll.width - parent.spacing * 3)
      spacing: Style.space(3)
      Txt { text: MihomoI18n.t("connectionsTitle"); bold: true; font.pixelSize: Style.font.heading }
      Txt {
        width: parent.width
        elide: Text.ElideRight
        text: MihomoI18n.t("connectionsSubtitle").arg(root.conns.length) + (root.paused ? " · " + MihomoI18n.t("pausedTag") : "")
        dim: true; font.pixelSize: Style.font.body
      }
    }
    Field {
      id: filter
      width: Style.space(160)
      anchors.verticalCenter: parent.verticalCenter
      icon: Icons.search
      placeholder: MihomoI18n.t("filter")
      onTextChanged: { root.search = text; selection.select(0) }
      onAccepted: { input.focus = false; root.panel.forceKeys() }
      onEscaped: { text = ""; input.focus = false; root.panel.forceKeys() }
    }
    Btn {
      id: pauseBtn
      objectName: "pauseConnsBtn"
      anchors.verticalCenter: parent.verticalCenter
      ghost: !root.paused
      icon: root.paused ? Icons.play : Icons.timer
      text: root.paused ? MihomoI18n.t("resume") : MihomoI18n.t("pause")
      keyHint: "p"
      onClicked: root.togglePause()
    }
    Btn {
      id: closeFilteredBtn
      objectName: "closeFilteredBtn"
      visible: root.hasSubsetFilter
      anchors.verticalCenter: parent.verticalCenter
      icon: Icons.close
      text: MihomoI18n.t("closeFiltered").arg(root.shown.length)
      onClicked: root.closeFiltered()
    }
    Btn {
      id: closeAll
      objectName: "closeAllConnsBtn"
      anchors.verticalCenter: parent.verticalCenter
      primary: root.confirmCloseAll
      icon: Icons.close
      text: root.confirmCloseAll ? MihomoI18n.t("confirmAction") : MihomoI18n.t("closeAll")
      enabled: root.conns.length > 0
      onClicked: root.requestCloseAll()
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
    spacing: Style.space(1)
    model: root.shown
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
    delegate: Rectangle {
      required property var modelData
      required property int index
      readonly property var m: modelData.metadata
      width: list.width - Style.space(6)
      height: Style.space(40)
      radius: Style.cornerRadius
      color: index === root.cursor ? Style.hoverFillFor(Commons.Color.popups.text, Commons.Color.accent) : (cma.containsMouse ? Util.alpha(Commons.Color.popups.text, 0.04) : "transparent")
      HoverHandler { id: rowHover }
      MouseArea {
        id: cma
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onClicked: function(mouse) {
          root.cursor = index
          if (mouse.button === Qt.RightButton) root.openMenu(modelData, null)
        }
      }
      Column {
        anchors.left: parent.left; anchors.leftMargin: Style.space(10)
        anchors.right: right.left; anchors.rightMargin: Style.space(10)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(2)
        Txt { width: parent.width; text: (m.host || m.sniffHost || m.destinationIP) + ":" + m.destinationPort; bold: true; font.pixelSize: Style.font.body }
        Txt {
          width: parent.width
          text: (m.process ? Icons.app + " " + m.process + "  ·  " : "") + Icons.route + " " + modelData.chains.slice().reverse().join(" → ") + "  ·  " + modelData.rule + (modelData.rulePayload ? "(" + modelData.rulePayload + ")" : "")
          dim: true; font.pixelSize: Style.font.bodySmall
        }
      }
      Row {
        id: right
        anchors.right: parent.right; anchors.rightMargin: Style.space(6)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(10)
        Txt { anchors.verticalCenter: parent.verticalCenter; text: Icons.down + " " + root.svc.formatBytes(modelData.download) + "  " + Icons.up + " " + root.svc.formatBytes(modelData.upload); faint: true; font.pixelSize: Style.font.bodySmall }
        Btn {
          id: ruleBtn
          objectName: "connRuleButton"
          ghost: true
          opacity: rowHover.hovered || index === root.cursor ? 1 : 0
          icon: Icons.ruleAdd
          tooltip: MihomoI18n.t("hintAddRule")
          keyHint: "R"
          onClicked: root.openMenu(modelData, ruleBtn)
        }
        Btn { ghost: true; icon: Icons.close; tooltip: MihomoI18n.t("hintCloseConnection"); onClicked: root.closeConn(modelData) }
      }
    }
    ListMessage {
      visible: root.loaded && !root.shown.length
      title: MihomoI18n.t("noConnections")
      query: root.search
      error: root.loadError
      onReset: filter.text = ""
      onRetry: root.reload()
    }
  }

  ActionMenu {
    id: connMenu
    objectName: "connectionMenu"
    width: Style.space(276)
    property var conn: null
    readonly property var origin: conn ? RuleModels.origin(conn) : ({})
    readonly property var quick: conn ? RuleModels.quickScopes(origin) : []
    Column {
      width: connMenu.availableWidth
      leftPadding: Style.space(8); topPadding: Style.space(4); bottomPadding: Style.space(4)
      spacing: Style.space(2)
      Txt { width: parent.width - Style.space(16); text: (connMenu.origin.host || connMenu.origin.ip || "") + (connMenu.origin.port ? ":" + connMenu.origin.port : ""); bold: true; font.pixelSize: Style.font.body }
      Txt { width: parent.width - Style.space(16); text: [connMenu.origin.process, connMenu.origin.route].filter(function(s) { return s }).join(" · "); faint: true; font.pixelSize: Style.font.bodySmall }
    }
    ActionMenuSeparator {}
    Txt { leftPadding: Style.space(8); topPadding: Style.space(3); bottomPadding: Style.space(2); text: MihomoI18n.t("connRuleSection"); faint: true; bold: true; font.pixelSize: Style.font.bodySmall; font.letterSpacing: 1 }
    Instantiator {
      model: connMenu.quick
      delegate: ActionMenuItem {
        required property var modelData
        objectName: "quick_" + modelData.kind
        glyph: modelData.kind === "process-name" ? Icons.cpu : (modelData.kind === "ip-cidr" ? Icons.ip : Icons.globe)
        text: (modelData.kind === "process-name" ? MihomoI18n.t("processPrefix") + " " : "") + modelData.title
        keyHint: MihomoI18n.t("quick_" + modelData.kind) + (modelData.kind === RuleModels.quickDefault(connMenu.origin).kind ? "  R" : "")
        onTriggered: root.ruleFor(connMenu.conn, modelData, false)
      }
      onObjectAdded: function(index, object) { connMenu.insertItem(3 + index, object) }
      onObjectRemoved: function(index, object) { connMenu.removeItem(object) }
    }
    ActionMenuItem {
      objectName: "quick_custom"
      glyph: Icons.settings
      text: MihomoI18n.t("connRuleCustom")
      keyHint: "Shift+R"
      onTriggered: root.ruleFor(connMenu.conn, RuleModels.quickDefault(connMenu.origin), true)
    }
    ActionMenuSeparator {}
    ActionMenuItem { glyph: Icons.copy; text: MihomoI18n.t("copyHost"); keyHint: "Ctrl+C"; onTriggered: root.copyHost(connMenu.conn) }
    ActionMenuItem { glyph: Icons.logs; text: MihomoI18n.t("showInLogs"); keyHint: "L"; onTriggered: root.panel.showLogs(connMenu.origin.host || connMenu.origin.ip) }
    ActionMenuSeparator {}
    ActionMenuItem { glyph: Icons.close; dangerous: true; text: MihomoI18n.t("closeConnection"); keyHint: "Del"; onTriggered: root.closeConn(connMenu.conn) }
    Txt {
      visible: connMenu.origin.rule !== undefined && connMenu.origin.rule !== ""
      width: connMenu.availableWidth
      leftPadding: Style.space(8); topPadding: Style.space(4); bottomPadding: Style.space(3)
      text: Icons.info + " " + MihomoI18n.t("connRuleNow").arg(connMenu.origin.rule || "").arg((connMenu.conn && connMenu.conn.chains.length ? connMenu.conn.chains[connMenu.conn.chains.length - 1] : ""))
      faint: true; font.pixelSize: Style.font.bodySmall
    }
    Shortcut { sequence: "R"; enabled: connMenu.visible; onActivated: { connMenu.close(); root.ruleFor(connMenu.conn, RuleModels.quickDefault(connMenu.origin), false) } }
    Shortcut { sequence: "Shift+R"; enabled: connMenu.visible; onActivated: { connMenu.close(); root.ruleFor(connMenu.conn, RuleModels.quickDefault(connMenu.origin), true) } }
    Shortcut { sequence: "L"; enabled: connMenu.visible; onActivated: { connMenu.close(); root.panel.showLogs(connMenu.origin.host || connMenu.origin.ip) } }
    Shortcut { sequence: "Ctrl+C"; enabled: connMenu.visible; onActivated: { connMenu.close(); root.copyHost(connMenu.conn) } }
    Shortcut { sequence: "Delete"; enabled: connMenu.visible; onActivated: { connMenu.close(); root.closeConn(connMenu.conn) } }
  }
}
