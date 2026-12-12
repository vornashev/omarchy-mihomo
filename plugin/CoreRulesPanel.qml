import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

// Read-only view of every runtime rule currently loaded in mihomo
// (user rules + overrides + profile rules), paginated on the daemon so
// large subscriptions stay responsive.
Item {
  id: root
  property var svc
  property var panel

  property var rules: []
  property int total: 0
  property int filtered: 0
  property var targets: []
  property string search: ""
  property string targetFilter: ""
  property bool onlyHits: false
  property bool loading: false
  property string error: ""
  property int pageSize: 200
  property int requestRev: 0
  readonly property bool typing: searchField.input.activeFocus

  function focusSearch() { searchField.input.forceActiveFocus() }

  function reload(append) {
    if (!svc) return
    var offset = append ? rules.length : 0
    var rev = ++requestRev
    loading = true
    if (!append) error = ""
    svc.request("core.rules", {
      search: search.trim() || null,
      target: targetFilter || null,
      only_hits: onlyHits,
      offset: offset,
      limit: pageSize
    }, function(r, err) {
      if (rev !== root.requestRev) return
      root.loading = false
      if (err || !r) {
        root.error = err ? err.message : MihomoI18n.t("coreRulesUnavailable")
        if (!append) { root.rules = []; root.total = 0; root.filtered = 0 }
        return
      }
      var batch = Array.isArray(r.rules) ? r.rules : []
      root.rules = append ? root.rules.concat(batch) : batch
      root.total = r.total !== undefined ? r.total : root.rules.length
      root.filtered = r.filtered !== undefined ? r.filtered : root.rules.length
      if (Array.isArray(r.targets)) root.targets = r.targets
      root.error = ""
    })
  }

  function overrideRule(r) {
    if (!r || !r.match_kind || !panel || !panel.openRule) return
    var val = r.override_value || r.payload || ""
    panel.openRule({
      from: "rules",
      kind: r.match_kind,
      value: val,
      full: true,
      origin: {
        host: (r.match_kind === "domain" || r.match_kind === "domain-suffix") ? val : "",
        ip: r.match_kind === "ip-cidr" ? val : "",
        process: r.match_kind === "process-name" ? val : "",
        process_path: r.match_kind === "process-path" ? val : "",
        port: r.match_kind === "dst-port" ? val : "",
        network: r.match_kind === "network" ? val : "",
        route: r.proxy || "",
        rule: r.type + (r.payload ? "," + r.payload : "")
      }
    })
  }

  Component.onCompleted: if (visible) reload(false)
  onVisibleChanged: if (visible) reload(false)
  onTargetFilterChanged: if (visible) reload(false)
  onOnlyHitsChanged: if (visible) reload(false)

  Column {
    id: controls
    width: parent.width
    spacing: Style.space(8)

    Row {
      width: parent.width
      spacing: Style.space(8)
      Txt {
        width: parent.width - refreshBtn.width - Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        elide: Text.ElideRight
        dim: true
        font.pixelSize: Style.font.bodySmall
        text: root.total > 0
          ? (root.filtered === root.total
              ? MihomoI18n.t("coreRulesCount").arg(root.total)
              : MihomoI18n.t("coreRulesFiltered").arg(root.filtered).arg(root.total))
            + " · " + MihomoI18n.t("coreRulesHint")
          : MihomoI18n.t("coreRulesHint")
      }
      Btn {
        id: refreshBtn
        objectName: "coreRulesRefresh"
        ghost: true
        icon: Icons.refresh
        tooltip: MihomoI18n.t("update")
        busy: root.loading
        onClicked: root.reload(false)
      }
    }

    Row {
      width: parent.width
      spacing: Style.space(8)
      Field {
        id: searchField
        objectName: "coreRulesSearch"
        width: parent.width - hitsBtn.width - Style.space(8)
        icon: Icons.search
        placeholder: MihomoI18n.t("coreRulesSearch")
        onTextChanged: { root.search = text; searchTimer.restart() }
        onAccepted: { searchTimer.stop(); root.reload(false); input.focus = false; if (root.panel) root.panel.forceKeys() }
        onEscaped: { text = ""; input.focus = false; if (root.panel) root.panel.forceKeys() }
        Timer { id: searchTimer; interval: 220; onTriggered: if (root.visible) root.reload(false) }
      }
      Btn {
        id: hitsBtn
        objectName: "coreRulesHitsBtn"
        primary: root.onlyHits
        icon: Icons.pulse
        text: MihomoI18n.t("coreRulesOnlyHits")
        onClicked: root.onlyHits = !root.onlyHits
      }
    }

    Flow {
      visible: root.targets.length > 0
      width: parent.width
      spacing: Style.space(6)
      Chip {
        showDot: false
        text: MihomoI18n.t("tabAll")
        color: root.targetFilter === "" ? Style.selectedFillFor(Commons.Color.popups.text, Commons.Color.accent) : Util.alpha(Commons.Color.popups.text, 0.04)
        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.targetFilter = "" }
      }
      Repeater {
        model: root.targets.slice(0, 12)
        Chip {
          required property string modelData
          showDot: false
          text: modelData
          color: root.targetFilter === modelData ? Style.selectedFillFor(Commons.Color.popups.text, Commons.Color.accent) : Util.alpha(Commons.Color.popups.text, 0.04)
          MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.targetFilter = root.targetFilter === modelData ? "" : modelData }
        }
      }
    }
  }

  ListView {
    id: list
    objectName: "coreRulesList"
    anchors.top: controls.bottom
    anchors.topMargin: Style.space(8)
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    clip: true
    spacing: Style.space(2)
    model: root.rules
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

    delegate: Rectangle {
      id: row
      required property var modelData
      required property int index
      readonly property bool canOverride: !modelData.user && !!modelData.match_kind
      width: list.width - Style.space(6)
      height: Style.space(34)
      radius: Style.cornerRadius
      opacity: modelData.disabled ? 0.5 : 1.0
      color: rowHover.hovered ? Util.alpha(Commons.Color.popups.text, 0.05) : (modelData.user ? Util.alpha(Commons.Color.accent, 0.05) : "transparent")
      HoverHandler { id: rowHover }

      Row {
        anchors.left: parent.left; anchors.leftMargin: Style.space(8)
        anchors.right: rightBox.left; anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(8)
        clip: true
        Txt {
          width: Style.space(42)
          anchors.verticalCenter: parent.verticalCenter
          text: "#" + row.modelData.index
          faint: true
          font.pixelSize: Style.font.bodySmall
        }
        Chip {
          id: typeChip
          anchors.verticalCenter: parent.verticalCenter
          showDot: false
          text: row.modelData.type || ""
        }
        Chip {
          id: mineChip
          visible: !!row.modelData.user
          anchors.verticalCenter: parent.verticalCenter
          dot: Commons.Color.accent
          text: MihomoI18n.t("coreRuleMine")
        }
        Txt {
          width: Math.max(Style.space(40), parent.width - Style.space(42) - typeChip.width - (mineChip.visible ? mineChip.width + parent.spacing : 0) - parent.spacing * 2)
          anchors.verticalCenter: parent.verticalCenter
          text: row.modelData.payload || "—"
          elide: Text.ElideMiddle
          font.pixelSize: Style.font.body
        }
      }

      Row {
        id: rightBox
        anchors.right: parent.right; anchors.rightMargin: Style.space(6)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(8)
        Txt {
          visible: (row.modelData.hits || 0) > 0
          anchors.verticalCenter: parent.verticalCenter
          text: MihomoI18n.t("hits").arg(row.modelData.hits)
          faint: true
          font.pixelSize: Style.font.bodySmall
        }
        Txt {
          anchors.verticalCenter: parent.verticalCenter
          text: "→ " + (row.modelData.proxy || "")
          dim: true
          font.pixelSize: Style.font.bodySmall
        }
        Btn {
          objectName: "coreRuleOverride" + row.index
          visible: row.canOverride
          opacity: rowHover.hovered ? 1 : 0.7
          ghost: true
          icon: Icons.ruleAdd
          text: rowHover.hovered ? MihomoI18n.t("coreRuleOverride") : ""
          tooltip: MihomoI18n.t("coreRuleOverrideHint")
          onClicked: root.overrideRule(row.modelData)
        }
      }
    }

    footer: Item {
      width: list.width
      height: root.rules.length < root.filtered ? Style.space(44) : 0
      visible: root.rules.length < root.filtered
      Btn {
        objectName: "coreRulesLoadMore"
        anchors.centerIn: parent
        icon: Icons.down
        busy: root.loading
        text: MihomoI18n.t("coreRulesLoadMore").arg(root.filtered - root.rules.length)
        onClicked: root.reload(true)
      }
    }

    ListMessage {
      visible: !root.loading && !searchTimer.running && root.rules.length === 0
      title: MihomoI18n.t("coreRulesEmpty")
      query: root.search
      filtered: !!root.search.trim() || !!root.targetFilter || root.onlyHits
      error: root.error
      onRetry: root.reload(false)
      onReset: {
        searchField.text = ""
        root.targetFilter = ""
        root.onlyHits = false
      }
    }
  }
}
