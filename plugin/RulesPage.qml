import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

// The user's own rules: they sit above the profile's rules and survive
// profile updates. Journal + rollback for every change.
Item {
  id: root
  property var svc
  property var panel

  property string tab: "all"   // all | direct | proxy | off
  property string search: ""
  property var rules: []
  property var history: []
  property bool showHistory: false
  property bool showSets: false
  property bool showExplain: false
  property bool explaining: false
  property var explainResult: null
  onShowHistoryChanged: if (showHistory) showSets = false
  onShowSetsChanged: if (showSets) showHistory = false
  property int cursor: 0
  readonly property bool typing: (showSets && ruleSetsPanel.typing) || searchField.input.activeFocus || (showExplain && explainField.input.activeFocus)

  readonly property var shown: rules.filter(function(r) {
    if (tab === "direct" && !(r.enabled && (r.effective_target || r.target) === "DIRECT")) return false
    if (tab === "proxy" && !(r.enabled && (r.effective_target || r.target) !== "DIRECT")) return false
    if (tab === "off" && r.enabled) return false
    if (search.trim() !== "") {
      var q = search.trim().toLowerCase()
      var hay = [r.value, r.target, r.effective_target, r.line, r.kind, r.note].filter(Boolean).join(" ").toLowerCase()
      if (hay.indexOf(q) === -1) return false
    }
    return true
  })
  readonly property var orphanRules: rules.filter(function(r) { return r.orphan })

  function reload() {
    svc.request("rules.list", null, function(r, err) {
      if (err || !r) return
      rules = r.items
      cursor = Math.min(cursor, Math.max(0, shown.length - 1))
    })
    svc.request("rules.history", { limit: 30 }, function(h) { if (h) history = h })
  }

  function after(r, err) {
    if (err) { panel.notify(err.message); reload(); return }
    if (r && r.closed > 0) panel.notify(MihomoI18n.t("closedConns").arg(r.closed))
    reload()
  }
  function toggle(rule) { svc.request("rules.update", { id: rule.id, enabled: !rule.enabled }, after) }
  function del(rule) { svc.request("rules.delete", { id: rule.id }, function(r, err) { if (!err) panel.notify(MihomoI18n.t("deletedToast").arg(rule.value)); after(r, err) }) }
  function undoLast() {
    if (history.length === 0) return
    svc.request("rules.rollback", { to: history[0].id - 1 }, function(r, err) { if (!err) panel.notify(MihomoI18n.t("undoneToast")); after(null, err) })
  }
  function rollbackTo(change) {
    svc.request("rules.rollback", { to: change.id }, function(r, err) { if (!err) panel.notify(MihomoI18n.t("rolledBack").arg(r.undone)); after(null, err) })
  }
  function runExplain() {
    var q = explainField.text.trim()
    if (!q || explaining) return
    explaining = true
    svc.request("rules.explain", { host: q }, function(r, err) {
      root.explaining = false
      root.explainResult = err ? { error: err.message } : r
    })
  }
  function explainSummary(r) {
    if (!r) return ""
    if (r.error) return r.error
    var parts = []
    if (r.mode && r.mode !== "rule") parts.push(MihomoI18n.t("explainModeNote").arg(r.mode))
    if (r.matched) parts.push("#" + r.matched.index + " " + r.matched.line + " → " + r.matched.target)
    else parts.push(MihomoI18n.t("explainNoMatch").arg(r.total_rules || 0))
    var u = r.unknown_before ? r.unknown_before.length : 0
    if (u > 0) parts.push(MihomoI18n.t("explainUnknownBefore").arg(u))
    return parts.join(" · ")
  }

  function move(dx, dy) {
    if (showHistory || showSets) return
    if (dx !== 0) {
      var tabs = ["all", "direct", "proxy", "off"]
      tab = tabs[(tabs.indexOf(tab) + dx + tabs.length) % tabs.length]
      return
    }
    cursor = Math.max(0, Math.min(shown.length - 1, cursor + dy))
    list.positionViewAtIndex(cursor, ListView.Contain)
  }
  function edit(rule) { panel.openRule({ from: "rules", rule: rule }) }
  function add() { panel.openRule({ from: "rules" }) }
  function duplicate(rule) { panel.openRule({ from: "rules", rule: rule, duplicate: true }) }
  function activate() { if (!showHistory && !showSets && shown[cursor]) edit(shown[cursor]) }
  function remove() { if (!showHistory && !showSets && shown[cursor]) del(shown[cursor]) }
  function textKey(t) {
    if (t === "H") { showHistory = !showHistory; return }
    if (t === "?") { showExplain = !showExplain; if (showExplain) explainField.input.forceActiveFocus(); return }
    if (showHistory || showSets) return
    if (t === "/") searchField.input.forceActiveFocus()
    else if (t === " " || t === "o") { if (shown[cursor]) toggle(shown[cursor]) }
    else if (t === "u") undoLast()
    else if (t === "n" || t === "a") add()
    else if (t === "d" && shown[cursor]) duplicate(shown[cursor])
  }

  onTabChanged: cursor = 0
  Component.onCompleted: reload()
  Connections {
    target: root.svc
    function onStatusChanged() { reloadTimer.restart() }
  }
  Timer { id: reloadTimer; interval: 300; onTriggered: root.reload() }

  Column {
    id: head
    anchors.left: parent.left
    anchors.right: parent.right
    spacing: Style.space(12)

    Row {
      width: parent.width
      spacing: Style.space(10)
      Column {
        width: parent.width - explainBtn.width - histBtn.width - setsBtn.width - Style.space(30)
        spacing: Style.space(3)
        Txt { text: MihomoI18n.t("rulesTitle"); bold: true; font.pixelSize: Style.font.heading }
        Txt { text: MihomoI18n.t("rulesSubtitle").arg(root.rules.length); dim: true; font.pixelSize: Style.font.body }
      }
      Btn {
        id: explainBtn
        objectName: "explainToggleBtn"
        anchors.verticalCenter: parent.verticalCenter
        icon: Icons.route
        text: MihomoI18n.t("explainBtn")
        keyHint: "?"
        primary: root.showExplain
        onClicked: {
          root.showExplain = !root.showExplain
          if (root.showExplain) Qt.callLater(function() { explainField.input.forceActiveFocus() })
        }
      }
      Btn { id: setsBtn; objectName: "ruleSetsBtn"; anchors.verticalCenter: parent.verticalCenter; icon: Icons.sets; text: MihomoI18n.t("ruleSets"); primary: root.showSets; onClicked: root.showSets = !root.showSets }
      Btn { id: histBtn; anchors.verticalCenter: parent.verticalCenter; icon: Icons.history; text: MihomoI18n.t("history"); onClicked: root.showHistory = !root.showHistory }
    }

    Item {
      width: parent.width
      height: Math.max(seg.height, addBtn.height)
    Seg {
      id: seg
      anchors.verticalCenter: parent.verticalCenter
      current: root.tab
      model: [
        { key: "all", label: MihomoI18n.t("tabAll") + " " + root.rules.length },
        { key: "direct", label: "DIRECT " + root.rules.filter(function(r) { return r.enabled && (r.effective_target || r.target) === "DIRECT" }).length },
        { key: "proxy", label: MihomoI18n.t("tabProxy") + " " + root.rules.filter(function(r) { return r.enabled && (r.effective_target || r.target) !== "DIRECT" }).length },
        { key: "off", label: MihomoI18n.t("tabOff") + " " + root.rules.filter(function(r) { return !r.enabled }).length }
      ]
      onPicked: function(k) { root.tab = k }
    }
    Field {
      id: searchField
      objectName: "rulesSearchField"
      visible: !root.showHistory && !root.showSets
      anchors.right: addBtn.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      width: Math.max(Style.space(100), Math.min(Style.space(180), parent.width - seg.width - addBtn.width - Style.space(16)))
      icon: Icons.search
      placeholder: MihomoI18n.t("filter")
      onTextChanged: { root.search = text; root.cursor = 0 }
      onAccepted: { input.focus = false; root.panel.forceKeys() }
      onEscaped: { text = ""; input.focus = false; root.panel.forceKeys() }
    }
    Btn {
      id: addBtn
      objectName: "addRule"
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      icon: Icons.add
      text: MihomoI18n.t("addRule")
      keyHint: "N"
      onClicked: root.add()
    }
    }

    Rectangle {
      visible: root.showExplain
      width: parent.width
      height: visible ? explainCol.implicitHeight + Style.space(14) : 0
      radius: Style.cornerRadius
      color: Util.alpha(Commons.Color.popups.text, 0.04)
      border.width: 1
      border.color: Util.alpha(Commons.Color.popups.text, 0.12)
      Column {
        id: explainCol
        anchors.left: parent.left; anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter
        anchors.margins: Style.space(10)
        spacing: Style.space(6)
        Row {
          width: parent.width
          spacing: Style.space(8)
          Field {
            id: explainField
            objectName: "explainField"
            width: parent.width - explainRunBtn.width - Style.space(8)
            icon: Icons.route
            placeholder: MihomoI18n.t("explainPlaceholder")
            onAccepted: root.runExplain()
            onEscaped: { input.focus = false; root.showExplain = false; root.panel.forceKeys() }
          }
          Btn {
            id: explainRunBtn
            objectName: "explainRunBtn"
            primary: true
            icon: Icons.search
            text: MihomoI18n.t("check")
            busy: root.explaining
            enabled: explainField.text.trim() !== ""
            onClicked: root.runExplain()
          }
        }
        Txt {
          objectName: "explainResult"
          visible: root.explainResult !== null
          width: parent.width
          text: root.explainSummary(root.explainResult)
          color: root.explainResult && root.explainResult.error ? root.svc.red : Commons.Color.popups.text
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.Wrap
        }
      }
    }

    Banner {
      visible: root.orphanRules.length > 0
      width: parent.width
      tone: "warn"
      toneColor: root.svc.yellow
      icon: Icons.orphan
      text: MihomoI18n.t("orphanBanner").arg(root.orphanRules.map(function(r) { return r.target }).filter(function(v, i, a) { return a.indexOf(v) === i }).join(", ")).arg(root.orphanRules.length)
      action: MihomoI18n.t("fix")
      onActionClicked: root.edit(root.orphanRules[0])
    }
  }

  ListView {
    id: list
    visible: !root.showHistory && !root.showSets
    anchors.top: head.bottom
    anchors.topMargin: Style.space(10)
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: footer.top
    anchors.bottomMargin: Style.space(8)
    clip: true
    spacing: Style.space(2)
    model: root.shown
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
    delegate: RuleRow {
      required property var modelData
      required property int index
      width: list.width - Style.space(6)
      rule: modelData
      svc: root.svc
      selected: index === root.cursor
      onClicked: root.cursor = index
      onToggled: root.toggle(modelData)
      onEditClicked: root.edit(modelData)
      onRemoveClicked: root.del(modelData)
    }
    Column {
      visible: root.shown.length === 0
      anchors.centerIn: parent
      spacing: Style.space(6)
      Txt { anchors.horizontalCenter: parent.horizontalCenter; text: MihomoI18n.t("noRules"); dim: true }
      Txt { anchors.horizontalCenter: parent.horizontalCenter; text: MihomoI18n.t("noRulesHint"); faint: true; font.pixelSize: Style.font.body }
    }
  }

  RuleSetsPanel {
    id: ruleSetsPanel
    objectName: "ruleSetsPanel"
    visible: root.showSets
    anchors.fill: list
    svc: root.svc
    panel: root.panel
  }

  ListView {
    id: historyList
    visible: root.showHistory
    anchors.fill: list
    clip: true
    spacing: Style.space(2)
    model: root.history
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
    delegate: Rectangle {
      required property var modelData
      width: historyList.width - Style.space(6)
      height: Style.space(34)
      radius: Style.cornerRadius
      color: hm.containsMouse ? Util.alpha(Commons.Color.popups.text, 0.04) : "transparent"
      function describe(s) {
        if (!s) return "—"
        return s.value + " → " + s.target + (s.enabled === false ? " (" + MihomoI18n.t("off") + ")" : "")
      }
      Row {
        anchors.left: parent.left; anchors.leftMargin: Style.space(10)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(10)
        Txt { text: "#" + modelData.id; faint: true; width: Style.space(36) }
        Txt { text: MihomoI18n.action(modelData.action); bold: true; width: Style.space(90) }
        Txt { text: root.svc.ago(modelData.at); dim: true; width: Style.space(90); font.pixelSize: Style.font.body }
        Txt { text: parent.parent.describe(modelData.before) + "  ⇒  " + parent.parent.describe(modelData.after); width: historyList.width - Style.space(380); font.pixelSize: Style.font.body }
      }
      Btn {
        anchors.right: parent.right; anchors.rightMargin: Style.space(6)
        anchors.verticalCenter: parent.verticalCenter
        visible: hm.containsMouse
        icon: Icons.undo
        text: MihomoI18n.t("rollbackHere")
        onClicked: root.rollbackTo(modelData)
      }
      MouseArea { id: hm; anchors.fill: parent; hoverEnabled: true; acceptedButtons: Qt.NoButton }
    }
  }

  Row {
    id: footer
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    spacing: Style.space(10)
    Txt { text: Icons.history; faint: true; anchors.verticalCenter: parent.verticalCenter }
    Txt {
      anchors.verticalCenter: parent.verticalCenter
      width: parent.width - undoBtn.width - Style.space(40)
      text: root.history.length ? MihomoI18n.t("lastChange").arg(MihomoI18n.action(root.history[0].action)).arg((root.history[0].after || root.history[0].before || {}).value || "").arg(root.svc.ago(root.history[0].at)) : MihomoI18n.t("noChanges")
      dim: true; font.pixelSize: Style.font.body
    }
    Btn { id: undoBtn; icon: Icons.undo; text: MihomoI18n.t("undo"); enabled: root.history.length > 0; onClicked: root.undoLast() }
  }
}
