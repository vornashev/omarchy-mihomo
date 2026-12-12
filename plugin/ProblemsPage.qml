import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "ProblemModels.js" as ProblemModels

// Problem resources: failed connections merged per host.
Item {
  id: root
  property var svc
  property var panel

  property string tab: "new"     // new | all | hidden
  property string kind: ""       // error kind filter
  property string search: ""
  property var items: []
  property var counts: ({ "new": 0, "visible": 0, "hidden": 0 })
  property var ignores: []
  property int cursor: 0
  property string loadError: ""
  property bool loading: false
  property int requestRevision: 0
  property bool ready: false
  property string viewMode: panel ? panel.problemsView : "table"
  property var collapsedGroups: ({})
  property string selectedKey: ""
  property bool confirmClear: false
  readonly property var rows: ProblemModels.rows(items, viewMode === "groups", collapsedGroups)
  readonly property bool typing: searchField.input.activeFocus

  readonly property var kindFilters: ["", "timeout", "reset", "refused", "dns_fail", "dns_stub", "no_route", "tls", "proxy", "other"]

  function reload() {
    if (!ready || !svc) return
    var revision = ++requestRevision
    loading = true
    var q = { only_new: tab === "new", hidden: tab === "hidden", search: search || null, kind: kind || null, limit: 300 }
    svc.request("problems.list", q, function(r, err) {
      if (revision !== requestRevision) return
      loading = false
      loadError = err ? err.message : (!r ? MihomoI18n.t("loadFailed") : "")
      if (!r || err) { items = []; return }
      items = r.items
      counts = r.counts
    })
    if (tab === "hidden") svc.request("problems.ignores", null, function(r) { if (r) ignores = r })
  }

  function move(dx, dy) {
    if (dx !== 0) {
      var tabs = ["new", "all", "hidden"]
      tab = tabs[(tabs.indexOf(tab) + dx + tabs.length) % tabs.length]
      return
    }
    select(Math.max(0, Math.min(rows.length - 1, cursor + dy)))
    list.positionViewAtIndex(cursor, ListView.Contain)
  }
  function select(index) {
    cursor = index
    selectedKey = rows[index] ? rows[index].key : ""
  }
  function restoreSelection() {
    var index = rows.findIndex(function(r) { return r.key === selectedKey })
    select(index >= 0 ? index : Math.min(cursor, Math.max(0, rows.length - 1)))
    Qt.callLater(function() { if (rows.length) list.positionViewAtIndex(cursor, ListView.Contain) })
  }
  function openGroup(group) { panel.openEditor({ group: group, problem: group.items[0] }) }
  function activate() {
    var row = rows[cursor]
    if (!row) return
    if (row.group) openGroup(row.group)
    else panel.openEditor({ problem: row.problem })
  }
  function remove() { if (rows[cursor] && rows[cursor].problem) hide(rows[cursor].problem) }
  function toggleGroup(group) {
    selectedKey = "group:" + group.key
    var next = Object.assign({}, collapsedGroups)
    next[group.key] = !next[group.key]
    collapsedGroups = next
  }
  function textKey(t) {
    if (t === "/") searchField.input.forceActiveFocus()
    else if (t === "s") markSeen()
    else if (t === "r") reload()
    else if (t === "g" && rows[cursor] && rows[cursor].group) toggleGroup(rows[cursor].group)
  }

  function matchingIgnore(p) {
    var host = (p.host || "").toLowerCase()
    for (var i = 0; i < ignores.length; i++) {
      var ig = ignores[i]
      var val = (ig.value || "").toLowerCase()
      if (ig.kind === "host" && host === val) return ig
      if (ig.kind === "suffix" && (host === val || host.endsWith("." + val))) return ig
      if (ig.kind === "app" && p.apps && p.apps[ig.value] !== undefined) return ig
    }
    return null
  }

  function hide(p) {
    if (p.hidden) {
      var ig = matchingIgnore(p)
      if (!ig) { tab = "hidden"; return }
      svc.request("problems.unhide", { id: ig.id }, function(r, err) {
        if (err) panel.notify(err.message)
        reload()
      })
      return
    }
    svc.request("problems.hide", { kind: "host", value: p.host }, function(r, err) {
      if (err) panel.notify(err.message)
      else panel.notify(MihomoI18n.t("hiddenToast").arg(p.host))
      reload()
    })
  }

  function markSeen() {
    svc.request("problems.mark_seen", null, function() { reload() })
  }
  function clearAll() {
    if (!confirmClear) {
      confirmClear = true
      clearConfirmTimer.restart()
      return
    }
    confirmClear = false
    clearConfirmTimer.stop()
    svc.request("problems.clear", {}, function(r, err) {
      if (err) panel.notify(err.message)
      else panel.notify(MihomoI18n.t("problemsCleared").arg(r && r.removed !== undefined ? r.removed : 0))
      reload()
    })
  }
  Timer { id: clearConfirmTimer; interval: 4000; onTriggered: root.confirmClear = false }

  onTabChanged: { cursor = 0; selectedKey = ""; reload() }
  onKindChanged: reload()
  onRowsChanged: restoreSelection()
  Component.onCompleted: { ready = true; reload() }
  Connections {
    target: root.svc
    function onProblemsRevisionChanged() { if (!root.loading) refreshTimer.restart() }
  }
  // Coalesce bursts of new failures into one refresh.
  Timer { id: refreshTimer; interval: 800; onTriggered: root.reload() }

  Column {
    id: head
    anchors.left: parent.left
    anchors.right: parent.right
    spacing: Style.space(12)

    Row {
      width: parent.width
      spacing: Style.space(10)
      Column {
        width: parent.width - searchField.width - seenBtn.width - clearBtn.width - Style.space(30)
        spacing: Style.space(3)
        Txt { text: MihomoI18n.t("problemsTitle"); bold: true; font.pixelSize: Style.font.heading }
        Txt {
          text: MihomoI18n.t("problemsSubtitle").arg(root.counts.visible).arg(root.counts["new"]).arg(root.counts.hidden)
          dim: true; font.pixelSize: Style.font.body
        }
      }
      Field {
        id: searchField
        width: Style.space(180)
        anchors.verticalCenter: parent.verticalCenter
        icon: Icons.search
        placeholder: MihomoI18n.t("searchHint")
        onTextChanged: { root.search = text; searchTimer.restart() }
        onEscaped: { text = ""; input.focus = false; root.panel.forceKeys() }
        onAccepted: { input.focus = false; root.panel.forceKeys() }
        Timer { id: searchTimer; interval: 250; onTriggered: root.reload() }
      }
      Btn { id: seenBtn; anchors.verticalCenter: parent.verticalCenter; icon: Icons.seen; text: MihomoI18n.t("markSeen"); enabled: root.counts["new"] > 0; onClicked: root.markSeen() }
      Btn {
        id: clearBtn
        objectName: "clearProblemsBtn"
        anchors.verticalCenter: parent.verticalCenter
        ghost: !root.confirmClear
        icon: Icons.remove
        text: root.confirmClear ? MihomoI18n.t("confirmAction") : MihomoI18n.t("clear")
        tooltip: MihomoI18n.t("problemsClearHint")
        enabled: (root.counts.visible + root.counts.hidden) > 0
        onClicked: root.clearAll()
      }
    }

    Row {
      width: parent.width
      spacing: Style.space(10)
      Seg {
        current: root.tab
        model: [
          { key: "new", label: MihomoI18n.t("tabNew") + " " + root.counts["new"] },
          { key: "all", label: MihomoI18n.t("tabAll") + " " + root.counts.visible },
          { key: "hidden", label: MihomoI18n.t("tabHidden") + " " + root.counts.hidden }
        ]
        onPicked: function(k) { root.tab = k }
      }
      Seg {
        current: root.viewMode
        model: [{ key: "table", label: MihomoI18n.t("problemTable") }, { key: "groups", label: MihomoI18n.t("problemGroups") }]
        onPicked: function(k) { root.panel.problemsView = k }
      }
    }

    Flow {
      width: parent.width
      spacing: Style.space(6)
      Repeater {
        model: root.kindFilters.slice(1)
        Chip {
          required property string modelData
          text: MihomoI18n.kind(modelData)
          dot: root.svc.kindColor(modelData)
          color: root.kind === modelData ? Style.selectedFillFor(Commons.Color.popups.text, Commons.Color.accent) : Util.alpha(Commons.Color.popups.text, 0.04)
          MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.kind = root.kind === modelData ? "" : modelData }
        }
      }
    }

    Banner {
      width: parent.width
      tone: "info"
      text: root.svc.mode === "global" || root.svc.mode === "direct" ? MihomoI18n.t("rulesInactive")
        : root.svc.automation && root.svc.automation.autofix && root.svc.automation.mode === "trial" ? MihomoI18n.t("autofixHint") : MihomoI18n.t("diagnosisHint")
      action: root.svc.automation ? MihomoI18n.t("navSettings") : ""
      onActionClicked: { root.panel.settingsTab = "auto"; root.panel.showPage("settings") }
    }

    // What is hidden, with a way back.
    Flow {
      visible: root.tab === "hidden" && root.ignores.length > 0
      width: parent.width
      spacing: Style.space(6)
      Repeater {
        model: root.ignores
        Chip {
          required property var modelData
          showDot: false
          text: MihomoI18n.ignoreKind(modelData.kind) + ": " + modelData.value + "  " + Icons.close
          Hint {
            visible: unhideHover.containsMouse && !unhideHover.pressed
            text: MihomoI18n.t("hintShowProblem")
          }
          MouseArea {
            id: unhideHover
            hoverEnabled: true
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: root.svc.request("problems.unhide", { id: modelData.id }, function() { root.reload() })
          }
        }
      }
    }
  }

  ProblemTableRow {
    id: tableHeader
    visible: root.viewMode === "table"
    anchors.top: head.bottom
    anchors.topMargin: Style.space(10)
    width: list.width - Style.space(6)
    height: visible ? implicitHeight : 0
    header: true
    svc: root.svc
  }

  ListView {
    id: list
    anchors.top: tableHeader.bottom
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: footer.top
    anchors.bottomMargin: Style.space(8)
    clip: true
    spacing: 0
    model: root.rows
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
    delegate: Item {
      id: entry
      required property var modelData
      required property int index
      width: list.width - Style.space(6)
      height: content.height + (modelData.last ? Style.space(10) : 0)
      Item {
        visible: root.viewMode === "groups"
        width: parent.width; height: content.height
        clip: true
        Rectangle {
          width: parent.width
          y: entry.modelData.group ? 0 : -radius
          height: parent.height + (entry.modelData.group ? 0 : radius) + (entry.modelData.last ? 0 : radius)
          radius: Style.cornerRadius
          color: Util.alpha(Commons.Color.popups.text, 0.04)
          border.width: 1
          border.color: Util.alpha(Commons.Color.popups.text, 0.15)
        }
        Rectangle {
          visible: !!entry.modelData.group && entry.index === root.cursor
          anchors.fill: parent
          radius: Style.cornerRadius
          color: Style.hoverFillFor(Commons.Color.popups.text, Commons.Color.accent)
        }
      }
      Loader {
        id: content
        width: parent.width
        sourceComponent: entry.modelData.group ? groupHeader : problemRow
      }
      Component {
        id: groupHeader
        ProblemGroupHeader {
          group: entry.modelData.group
          svc: root.svc
          collapsed: entry.modelData.closed
          onToggled: root.toggleGroup(group)
          onRouteClicked: root.openGroup(group)
        }
      }
      Component {
        id: problemRow
        Column {
          spacing: Style.space(2)
          ProblemTableRow {
            width: parent.width
            problem: entry.modelData.problem
            svc: root.svc
            grouped: root.viewMode === "groups"
            selected: entry.index === root.cursor
            onClicked: root.select(entry.index)
            onRouteClicked: root.panel.openEditor({ problem: problem })
            onHideClicked: root.hide(problem)
          }
          AutofixStrip {
            id: strip
            x: Style.space(root.viewMode === "groups" ? 33 : 24)
            width: parent.width - x - Style.space(4)
            fix: root.svc.fixes ? root.svc.fixes[entry.modelData.problem.host] || null : null
            svc: root.svc
            panel: root.panel
          }
          Item { visible: strip.visible; width: 1; height: Style.space(4) }
        }
      }
    }

    ListMessage {
      visible: !root.items.length && !root.loading && !searchTimer.running
      title: MihomoI18n.t(root.tab === "new" ? "noNewProblems" : "noProblems")
      filtered: !!root.kind || !!root.search || root.tab === "hidden"
      query: root.search
      error: root.loadError
      icon: Icons.check
      iconColor: root.svc.green
      onReset: {
        searchField.text = ""
        root.kind = ""
        if (root.tab === "hidden") root.tab = "all"
      }
      onRetry: root.reload()
    }
  }

  Column {
    id: footer
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    spacing: Style.space(10)
    Row {
      spacing: Style.space(5)
      Rectangle { anchors.verticalCenter: parent.verticalCenter; width: Style.space(6); height: width; radius: width / 2; color: root.svc.green }
      Txt { text: MihomoI18n.t("problemRecovered"); faint: true; font.pixelSize: Style.font.bodySmall }
    }
    Flow {
      visible: !root.panel.large
      width: parent.width
      spacing: Style.space(14)
      Repeater {
        model: [["j/k", MihomoI18n.t("keyNav")], ["Enter", MihomoI18n.t("keyRoute")], ["x", MihomoI18n.t("keyHide")], ["/", MihomoI18n.t("keySearch")], ["s", MihomoI18n.t("keySeen")]].concat(root.viewMode === "groups" ? [["g", MihomoI18n.t("keyGroup")]] : [])
        Row {
          required property var modelData
          spacing: Style.space(5)
          Rectangle {
            width: k.implicitWidth + Style.space(8); height: k.implicitHeight + Style.space(2)
            radius: Style.space(3)
            color: "transparent"
            border.width: 1
            border.color: Util.alpha(Commons.Color.popups.text, 0.18)
            Txt { id: k; anchors.centerIn: parent; text: modelData[0]; dim: true; font.pixelSize: Style.font.bodySmall }
          }
          Txt { text: modelData[1]; faint: true; font.pixelSize: Style.font.bodySmall }
        }
      }
    }
  }
}
