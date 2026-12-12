import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "Notices.js" as Notices

// In-panel history of recent events (alerts, autofixes, muted & silent items).
Item {
  id: root
  property var svc
  property var panel

  readonly property bool typing: false
  property string clearError: ""
  property string filter: "all"
  property alias cursor: selection.index
  ListSelection {
    id: selection
    key: "key"
    items: root.items
    onReveal: function(row) {
      listView.forceLayout()
      if (row === listView.count - 1) listView.positionViewAtEnd()
      else listView.positionViewAtIndex(row, ListView.Contain)
    }
  }

  readonly property var allItems: Array.isArray(svc.noticeList) ? svc.noticeList : []
  readonly property var items: allItems.filter(function(n) {
    if (filter === "all") return true
    if (filter === "autofix") return n.kind === "autofix" || n.kind === "autofix_batch"
    return ["core_down", "dead_group", "dead_groups", "strict_down", "subscription", "subscription_quota", "subscription_expiry", "orphans"].indexOf(n.kind) !== -1
  })
  readonly property bool muted: !!(svc.automation && Notices.isMuted(svc.automation.notify, svc.muteClock || Date.now()))
  readonly property var mutedUntil: svc.automation && svc.automation.notify ? svc.automation.notify.muted_until : null

  function pickFilter(value) { filter = value; selection.select(0); confirmTimer.stop() }
  property bool clearing: false
  Timer { id: confirmTimer; interval: 4000 }

  Component.onCompleted: {
    if (svc.loadNotices) svc.loadNotices()
    if (svc.markNoticesSeen) svc.markNoticesSeen()
  }

  function toggleMute() {
    var params = muted ? { off: true } : { minutes: 60 }
    svc.request("notices.mute", params, function(r, err) {
      if (err) { panel.notify(err.message); return }
      if (r && r.notify) svc.automation = r
      if (svc.muteClock !== undefined) svc.muteClock = Date.now()
      panel.notify(params.off ? MihomoI18n.t("notifActive") : MihomoI18n.t("notifMutedUntil").arg(svc.clock(r.notify.muted_until)))
    }, true)
  }

  function clearAll() {
    if (!allItems.length || clearing) return
    if (!confirmTimer.running) { confirmTimer.start(); return }
    confirmTimer.stop()
    clearError = ""
    clearing = true
    svc.clearNotices(function(err) {
      root.clearing = false
      root.clearError = err ? err.message : ""
      root.panel.notify(err ? err.message : MihomoI18n.t("nInboxCleared"))
    })
  }

  function move(dx, dy) {
    if (dy !== 0 && items.length > 0) selection.select(Math.max(0, Math.min(items.length - 1, cursor + dy)))
  }
  function activate() {
    if (cursor >= 0 && cursor < items.length) panel.openNotice(items[cursor].key)
  }
  function textKey(t) {
    if (t === "m") toggleMute()
    else if (t === "c") clearAll()
  }

  function iconOf(n) {
    return Notices.glyph(n, Icons) || Icons.info
  }

  function colorOf(n) {
    var d = n.data || {}
    switch (n.kind) {
    case "core_down": case "strict_down": return svc.red
    case "core_up": case "group_alive": case "groups_alive": case "strict_up": case "saved": return svc.green
    case "dead_groups": return (d.all_nodes || (d.strict || []).length > 0) ? svc.red : svc.peach
    case "dead_group": case "traffic_spike": case "traffic_route": return svc.peach
    case "subscription": case "orphans": return svc.yellow
    case "subscription_quota": case "subscription_expiry": return (d.exhausted || d.expired) ? svc.red : svc.yellow
    case "autofix":
      if (d.state === "rolled_back" || d.error) return svc.red
      if (d.state === "unreachable") return svc.peach
      if (d.state === "found") return Commons.Color.accent
      return svc.green
    case "autofix_batch": case "core_update": return Commons.Color.accent
    }
    return Commons.Color.muted
  }

  Column {
    anchors.fill: parent
    spacing: Style.space(12)

    Row {
      id: headerRow
      width: parent.width
      spacing: Style.space(8)
      Row {
        width: parent.width - actionsRow.width - Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(8)
        Txt { text: Icons.bell; color: Commons.Color.accent; font.pixelSize: Style.font.heading; anchors.verticalCenter: parent.verticalCenter }
        Txt { text: MihomoI18n.t("nInboxTitle"); bold: true; font.pixelSize: Style.font.heading; anchors.verticalCenter: parent.verticalCenter }
        Txt {
          visible: root.allItems.length > 0
          text: String(root.allItems.length)
          faint: true; font.pixelSize: Style.font.bodySmall
          anchors.verticalCenter: parent.verticalCenter
        }
      }
      Row {
        id: actionsRow
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(6)
        Btn {
          objectName: "inboxMuteBtn"
          icon: root.muted ? Icons.bellOff : Icons.bell
          text: root.muted ? MihomoI18n.t("nResumeToasts") : MihomoI18n.t("mute1h")
          tooltip: root.muted ? MihomoI18n.t("nResumeToasts") : MihomoI18n.t("nMuteToggleHint")
          keyHint: "m"
          onClicked: root.toggleMute()
        }
        Btn {
          objectName: "inboxSettingsBtn"
          ghost: true
          icon: Icons.settings
          tooltip: MihomoI18n.t("nInboxSettingsHint")
          onClicked: { root.panel.settingsTab = "notify"; root.panel.showPage("settings") }
        }
        Btn {
          objectName: "inboxClearBtn"
          ghost: !confirmTimer.running
          text: confirmTimer.running ? MihomoI18n.t("clearEvents").arg(root.allItems.length) : ""
          busy: root.clearing
          icon: Icons.remove
          tooltip: MihomoI18n.t("clearEvents").arg(root.allItems.length)
          keyHint: "c"
          enabled: !root.clearing && root.allItems.length > 0
          onClicked: root.clearAll()
        }
      }
    }

    Banner {
      id: failed
      width: parent.width
      visible: !!text
      text: root.clearError || (root.items.length ? root.svc.noticesError || "" : "")
      tone: "error"
      toneColor: root.svc.red
      action: MihomoI18n.t("retryLoad")
      onActionClicked: root.clearError ? root.clearAll() : root.svc.loadNotices()
    }

    Rectangle {
      id: mutedBanner
      visible: root.muted
      width: parent.width
      height: mutedRow.implicitHeight + Style.space(12)
      radius: Style.cornerRadius
      color: Util.alpha(root.svc.yellow, 0.1)
      border.width: 1
      border.color: Util.alpha(root.svc.yellow, 0.35)
      Row {
        id: mutedRow
        anchors.fill: parent
        anchors.margins: Style.space(6)
        anchors.leftMargin: Style.space(10)
        anchors.rightMargin: Style.space(10)
        spacing: Style.space(8)
        Txt { text: Icons.bellOff; color: root.svc.yellow; font.pixelSize: Style.font.icon; anchors.verticalCenter: parent.verticalCenter }
        Txt {
          width: parent.width - resumeBtn.width - Style.space(34)
          anchors.verticalCenter: parent.verticalCenter
          text: root.mutedUntil === 0 ? MihomoI18n.t("notifMutedForever") : MihomoI18n.t("notifMutedUntil").arg(root.svc.clock(root.mutedUntil))
          color: root.svc.yellow
          wrapMode: Text.Wrap
        }
        Btn { id: resumeBtn; ghost: true; text: MihomoI18n.t("nResumeToasts"); onClicked: root.toggleMute() }
      }
    }

    Seg {
      id: filterSeg
      objectName: "inboxFilterSeg"
      current: root.filter
      model: [
        { key: "all", label: MihomoI18n.t("nFilterAll") },
        { key: "alerts", label: MihomoI18n.t("nFilterAlerts") },
        { key: "autofix", label: MihomoI18n.t("nFilterAutofix") }
      ]
      onPicked: function(k) { root.pickFilter(k) }
    }

    Item {
      width: parent.width
      height: parent.height - headerRow.height - filterSeg.height - (failed.visible ? failed.height + Style.space(12) : 0) - (mutedBanner.visible ? mutedBanner.height + Style.space(12) : 0) - Style.space(24)

      ListMessage {
        visible: !root.items.length && !root.svc.noticesLoading
        icon: Icons.bell
        title: MihomoI18n.t("nInboxEmpty")
        hint: MihomoI18n.t("nInboxEmptyHint")
        filtered: root.filter !== "all"
        error: root.svc.noticesError || ""
        onReset: root.pickFilter("all")
        onRetry: root.svc.loadNotices()
      }

      ListView {
        id: listView
        objectName: "noticeRows"
        visible: root.items.length > 0
        anchors.fill: parent
        clip: true
        spacing: Style.space(6)
        boundsBehavior: Flickable.StopAtBounds
        model: root.items
        onCountChanged: Qt.callLater(selection.showCurrent)
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        delegate: Rectangle {
          id: rowCard
          required property var modelData
          required property int index
          readonly property var rendered: Notices.text(modelData, MihomoI18n.t, root.svc.clock) || ({ title: modelData.kind, body: "" })
          readonly property bool hot: rowMouse.containsMouse || index === root.cursor
          readonly property bool unread: modelData.at > (root.svc.noticesSeenAt || 0)

          width: listView.width - Style.space(4)
          height: rowContent.implicitHeight + Style.space(14)
          onHeightChanged: if (index === root.cursor) Qt.callLater(selection.showCurrent)
          radius: Style.cornerRadius
          color: hot ? Style.hoverFillFor(Commons.Color.popups.text, Commons.Color.accent) : Util.alpha(Commons.Color.popups.text, 0.04)
          border.width: index === root.cursor ? 1 : 0
          border.color: Util.alpha(Commons.Color.accent, 0.45)

          Row {
            id: rowContent
            anchors.fill: parent
            anchors.margins: Style.space(7)
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(10)
            spacing: Style.space(10)

            Txt {
              text: root.iconOf(rowCard.modelData)
              color: root.colorOf(rowCard.modelData)
              font.pixelSize: Style.font.icon
              anchors.verticalCenter: parent.verticalCenter
            }

            Column {
              width: parent.width - rightMeta.width - Style.space(36)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)
              Row {
                width: parent.width
                spacing: Style.space(6)
                Rectangle {
                  visible: rowCard.unread
                  width: Style.space(6); height: width; radius: width / 2
                  color: Commons.Color.accent
                  anchors.verticalCenter: parent.verticalCenter
                }
                Txt {
                  width: parent.width - (rowCard.unread ? Style.space(12) : 0)
                  text: rowCard.rendered.title || ""
                  bold: true
                  elide: Text.ElideRight
                }
              }
              Txt {
                visible: text !== ""
                width: parent.width
                text: rowCard.rendered.body || ""
                dim: true
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
              }
            }

            Column {
              id: rightMeta
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(3)
              Txt {
                anchors.right: parent.right
                text: root.svc.ago ? root.svc.ago(rowCard.modelData.at) : root.svc.clock(rowCard.modelData.at)
                faint: true
                font.pixelSize: Style.font.bodySmall
              }
              Rectangle {
                visible: !!rowCard.modelData.silent
                anchors.right: parent.right
                width: quietTxt.implicitWidth + Style.space(8)
                height: quietTxt.implicitHeight + Style.space(2)
                radius: Style.space(3)
                color: Util.alpha(Commons.Color.popups.text, 0.08)
                Txt {
                  id: quietTxt
                  anchors.centerIn: parent
                  text: MihomoI18n.t("nQuietTag")
                  faint: true
                  font.pixelSize: Style.font.caption
                }
              }
            }
          }

          MouseArea {
            id: rowMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onPositionChanged: root.cursor = rowCard.index
            onClicked: root.panel.openNotice(rowCard.modelData.key)
          }
        }
      }
    }
  }
}
