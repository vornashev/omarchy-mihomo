import QtQuick
import QtQuick.Controls
import qs.Commons
import "." as Mihomo
import qs.Commons as Commons
import "Notices.js" as Notices

// Settings → Automation (autofix, groups) and Settings → Notifications.
Item {
  id: root
  property var svc
  property var panel
  // auto | notify
  property string section: "auto"

  property var a: svc.automation
  property var groups: []
  readonly property bool on: !!a && a.autofix
  readonly property bool typing: failuresField.input.activeFocus || windowField.input.activeFocus || ignoreField.input.activeFocus

  function save(patch) {
    var next = Object.assign({}, a || {}, patch)
    svc.request("automation.set", next, function(r, err) {
      if (err) { panel.notify(err.message); return }
      svc.automation = r
      panel.notify(MihomoI18n.t("settingsSaved"))
    }, true)
  }

  // Add or remove `name` in the list setting `key`.
  function toggleIn(key, name) {
    var list = ((a && a[key]) || []).slice()
    var i = list.indexOf(name)
    if (i === -1) list.push(name); else list.splice(i, 1)
    var patch = {}
    patch[key] = list
    save(patch)
  }

  function sync() {
    if (!a) return
    ignoreField.text = (a.ignore || []).join(", ")
  }

  onAChanged: sync()
  Component.onCompleted: {
    sync()
    svc.request("proxies.targets", null, function(r) { if (r) groups = r.filter(function(g) { return g !== "DIRECT" }) })
  }

  component Label: Txt {
    width: Style.space(190)
    wrapMode: Text.Wrap
    anchors.verticalCenter: parent.verticalCenter
  }
  component Caption: Txt {
    faint: true; bold: true; font.pixelSize: Style.font.bodySmall
  }

  Flickable {
    anchors.fill: parent
    contentHeight: root.section === "auto" ? autoCol.implicitHeight : notifyCol.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

    // ------------------------------------------------------------ autofix
    Column {
      id: autoCol
      visible: root.a !== null && root.section === "auto"
      width: parent.width - Style.space(6)
      spacing: Style.space(12)

      Caption { text: MihomoI18n.t("autoSection") }

      Row {
        width: parent.width
        Column {
          width: parent.width - enableSwitch.width
          spacing: Style.space(2)
          Txt { text: MihomoI18n.t("autoEnable") }
          Txt { width: parent.width - Style.space(16); text: MihomoI18n.t("autoEnableHint"); dim: true; font.pixelSize: Style.font.bodySmall; wrapMode: Text.Wrap }
        }
        Mihomo.Switch {
          id: enableSwitch
          Accessible.name: MihomoI18n.t("autoEnable")
          anchors.verticalCenter: parent.verticalCenter
          checked: root.on
          onToggled: root.save({ autofix: !root.a.autofix })
        }
      }

      Column {
        width: parent.width
        spacing: Style.space(12)
        enabled: root.on
        opacity: enabled ? 1 : 0.45

        Row {
          spacing: Style.space(12)
          Label { text: MihomoI18n.t("autoMode") }
          Seg {
            current: root.a ? root.a.mode : ""
            model: ["show", "suggest", "trial"].map(function(k) { return { key: k, label: MihomoI18n.t("autoMode_" + k) } })
            onPicked: function(k) { root.save({ mode: k }) }
          }
        }

        Row {
          spacing: Style.space(10)
          Label { text: MihomoI18n.t("autoThreshold") }
          NumberSetting {
            id: failuresField
            objectName: "failuresField"
            Accessible.name: MihomoI18n.t("autoThreshold")
            width: Style.space(82)
            panel: root.panel
            applied: root.a ? root.a["failures"] : null
            minimum: 1
            maximum: 50
            onSubmit: function(n) { root.save({ "failures": n }) }
          }
          Txt { text: MihomoI18n.t("autoFailuresIn"); dim: true; anchors.verticalCenter: parent.verticalCenter }
          NumberSetting {
            id: windowField
            objectName: "windowField"
            Accessible.name: MihomoI18n.t("autoMinutes")
            width: Style.space(82)
            panel: root.panel
            applied: root.a ? root.a["window_min"] : null
            minimum: 1
            maximum: 120
            onSubmit: function(n) { root.save({ "window_min": n }) }
          }
          Txt { text: MihomoI18n.t("autoMinutes") + " · " + MihomoI18n.t("autoThresholdHint"); faint: true; font.pixelSize: Style.font.bodySmall; anchors.verticalCenter: parent.verticalCenter }
        }

        Column {
          width: parent.width
          spacing: Style.space(6)
          enabled: root.a && root.a.mode !== "show"
          opacity: enabled ? 1 : 0.45
          Row {
            spacing: Style.space(12)
            Label { text: MihomoI18n.t("autoTrial") }
            Seg {
              current: root.a ? String(root.a.trial_min) : ""
              model: [{ key: "30", label: MihomoI18n.t("autoTrial30") }, { key: "60", label: MihomoI18n.t("autoTrial60") }, { key: "180", label: MihomoI18n.t("autoTrial180") }]
              onPicked: function(k) { root.save({ trial_min: parseInt(k) }) }
            }
          }
          Txt {
            x: Style.space(202)
            width: parent.width - x
            text: MihomoI18n.t("autoTrialHint")
            faint: true; font.pixelSize: Style.font.bodySmall; wrapMode: Text.Wrap
          }
        }

        // What autofix never overrides: not a setting, a promise.
        Rectangle {
          width: parent.width
          height: scope.implicitHeight + Style.space(16)
          radius: Style.cornerRadius
          color: Util.alpha(Commons.Color.accent, 0.09)
          Txt { id: scopeIcon; x: Style.space(10); y: Style.space(8); text: Icons.shield; color: Commons.Color.accent; font.pixelSize: Style.font.icon }
          Column {
            id: scope
            x: scopeIcon.x + scopeIcon.width + Style.space(8); y: Style.space(8)
            width: parent.width - x - Style.space(10)
            spacing: Style.space(3)
            Txt { width: parent.width; text: MihomoI18n.t("autoScopeTitle"); bold: true; font.pixelSize: Style.font.body; wrapMode: Text.Wrap }
            Txt { width: parent.width; text: MihomoI18n.t("autoScopeBody"); dim: true; font.pixelSize: Style.font.bodySmall; wrapMode: Text.Wrap }
          }
        }
      }

      Rectangle { width: parent.width; height: 1; color: Util.alpha(Commons.Color.popups.text, 0.12) }
      Caption { text: MihomoI18n.t("groupsSection") }

      Row {
        width: parent.width
        spacing: Style.space(12)
        Label { text: MihomoI18n.t("autoStrict"); anchors.verticalCenter: undefined }
        Column {
          width: parent.width - Style.space(202)
          spacing: Style.space(6)
          Flow {
            width: parent.width
            spacing: Style.space(6)
            Repeater {
              model: root.groups
              Rectangle {
                id: strictChip
                required property string modelData
                readonly property bool strict: !!root.a && (root.a.strict_groups || []).indexOf(modelData) !== -1
                objectName: "strict_" + modelData
                activeFocusOnTab: true
                Accessible.role: Accessible.CheckBox
                Accessible.name: MihomoI18n.t("autoStrict") + " " + modelData
                Accessible.checkable: true
                Accessible.checked: strict
                Accessible.onPressAction: root.toggleIn("strict_groups", modelData)
                Keys.onSpacePressed: root.toggleIn("strict_groups", modelData)
                Keys.onReturnPressed: root.toggleIn("strict_groups", modelData)
                implicitWidth: strictRow.implicitWidth + Style.space(16)
                implicitHeight: strictRow.implicitHeight + Style.space(6)
                radius: Style.cornerRadius
                color: strict ? Util.alpha(root.svc.yellow, 0.12) : Util.alpha(Commons.Color.popups.text, 0.04)
                border.width: 1
                border.color: activeFocus ? Tone.focusRing : strict ? root.svc.yellow : Util.alpha(Commons.Color.popups.text, 0.15)
                Row {
                  id: strictRow
                  anchors.centerIn: parent
                  spacing: Style.space(5)
                  Txt { text: strictChip.strict ? Icons.lock : Icons.lockOpen; color: strictChip.strict ? root.svc.yellow : Commons.Color.muted; font.pixelSize: Style.font.bodySmall }
                  Txt { text: strictChip.modelData; bold: strictChip.strict; dim: !strictChip.strict; font.pixelSize: Style.font.bodySmall }
                }
                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.toggleIn("strict_groups", strictChip.modelData) }
              }
            }
          }
          Txt { width: parent.width; text: MihomoI18n.t("autoStrictHint"); faint: true; font.pixelSize: Style.font.bodySmall; wrapMode: Text.Wrap }
        }
      }

      Row {
        width: parent.width
        spacing: Style.space(12)
        enabled: root.on
        opacity: enabled ? 1 : 0.45
        Label { text: MihomoI18n.t("autoExclude"); anchors.verticalCenter: undefined }
        Flow {
          width: parent.width - Style.space(202)
          spacing: Style.space(6)
          Repeater {
            model: root.groups.filter(function(g) { return !root.a || (root.a.strict_groups || []).indexOf(g) === -1 })
            Chip {
              required property string modelData
              readonly property bool excluded: !!root.a && (root.a.exclude_groups || []).indexOf(modelData) !== -1
              objectName: "exclude_" + modelData
              activeFocusOnTab: true
              Accessible.role: Accessible.CheckBox
              Accessible.name: MihomoI18n.t("autoExclude") + " " + modelData
              Accessible.checkable: true
              Accessible.checked: excluded
              Accessible.onPressAction: root.toggleIn("exclude_groups", modelData)
              Keys.onSpacePressed: root.toggleIn("exclude_groups", modelData)
              Keys.onReturnPressed: root.toggleIn("exclude_groups", modelData)
              border.color: activeFocus ? Tone.focusRing : Util.alpha(Commons.Color.popups.text, 0.15)
              text: modelData
              dot: excluded ? Commons.Color.muted : root.svc.green
              opacity: excluded && !activeFocus ? 0.75 : 1
              MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.toggleIn("exclude_groups", parent.modelData) }
            }
          }
          Txt { text: MihomoI18n.t("autoExcludeHint"); faint: true; font.pixelSize: Style.font.bodySmall; height: Style.space(20) }
        }
      }

      Row {
        width: parent.width
        spacing: Style.space(12)
        enabled: root.on
        opacity: enabled ? 1 : 0.45
        Label { text: MihomoI18n.t("autoIgnore") }
        Field {
          id: ignoreField
          width: parent.width - Style.space(202)
          dirty: text !== ((root.a && root.a.ignore) || []).join(", ")
          placeholder: MihomoI18n.t("autoIgnoreHint")
          onAccepted: {
            var list = text.split(",").map(function(x) { return x.trim() }).filter(function(x) { return x !== "" })
            root.save({ ignore: list })
            input.focus = false
            root.panel.forceKeys()
          }
          onEscaped: { root.sync(); input.focus = false; root.panel.forceKeys() }
        }
      }

      // Outside the autofix block: the history serves the proxy cards too.
      Row {
        width: parent.width
        Column {
          width: parent.width - probeSwitch.width
          spacing: Style.space(2)
          Txt { text: MihomoI18n.t("probeNodes") }
          Txt { width: parent.width - Style.space(16); text: MihomoI18n.t("probeNodesHint"); dim: true; font.pixelSize: Style.font.bodySmall; wrapMode: Text.Wrap }
        }
        Mihomo.Switch {
          id: probeSwitch
          Accessible.name: MihomoI18n.t("probeNodes")
          objectName: "probeNodesSwitch"
          anchors.verticalCenter: parent.verticalCenter
          checked: !!root.a && root.a.probe_nodes !== false
          onToggled: root.save({ probe_nodes: !(root.a && root.a.probe_nodes !== false) })
        }
      }
    }

    // ------------------------------------------------------------ notifications
    Column {
      id: notifyCol
      visible: root.a !== null && root.section === "notify"
      width: parent.width - Style.space(6)
      spacing: Style.space(14)

      readonly property var nObj: root.a && root.a.notify ? root.a.notify : ({})
      readonly property string activePreset: Notices.detectPreset(nObj)
      readonly property bool isMuted: Notices.isMuted(nObj)
      readonly property string muteKey: {
        if (!isMuted) return "off"
        if (nObj.muted_until === 0) return "forever"
        return (nObj.muted_until - Date.now()) > 90 * 60000 ? "4h" : "1h"
      }

      function applyMute(key) {
        var params = key === "off" ? { off: true }
          : (key === "1h" ? { minutes: 60 }
          : (key === "4h" ? { minutes: 240 } : { minutes: 0 }))
        root.svc.request("notices.mute", params, function(r, err) {
          if (err) { root.panel.notify(err.message); return }
          if (r && r.notify) root.svc.automation = r
          if (root.svc.muteClock !== undefined) root.svc.muteClock = Date.now()
          root.panel.notify(MihomoI18n.t("settingsSaved"))
        }, true)
      }

      function applyPreset(key) {
        var next = Notices.presetValues(key, nObj)
        if (next) root.save({ notify: next })
      }

      Caption { text: MihomoI18n.t("notifQuietSection") }

      Row {
        width: parent.width
        spacing: Style.space(12)
        Column {
          width: Style.space(190)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(2)
          Txt {
            text: notifyCol.isMuted ? Icons.bellOff + "  " + MihomoI18n.t("notifMuted") : Icons.bell + "  " + MihomoI18n.t("notifActive")
            color: notifyCol.isMuted ? root.svc.yellow : Commons.Color.popups.text
            bold: notifyCol.isMuted
          }
          Txt {
            width: parent.width
            text: !notifyCol.isMuted ? MihomoI18n.t("notifQuietHint")
              : (notifyCol.nObj.muted_until === 0 ? MihomoI18n.t("notifMutedForever")
                : MihomoI18n.t("notifMutedUntil").arg(root.svc.clock(notifyCol.nObj.muted_until)))
            faint: true; font.pixelSize: Style.font.bodySmall; wrapMode: Text.Wrap
          }
        }
        Seg {
          objectName: "notifyMuteSeg"
          anchors.verticalCenter: parent.verticalCenter
          current: notifyCol.muteKey
          model: [
            { key: "off", label: MihomoI18n.t("muteOff") },
            { key: "1h", label: MihomoI18n.t("mute1h") },
            { key: "4h", label: MihomoI18n.t("mute4h") },
            { key: "forever", label: MihomoI18n.t("muteForever") }
          ]
          onPicked: function(k) { notifyCol.applyMute(k) }
        }
      }

      Rectangle { width: parent.width; height: 1; color: Util.alpha(Commons.Color.popups.text, 0.12) }

      Column {
        width: parent.width
        spacing: Style.space(6)
        Row {
          spacing: Style.space(12)
          Label { text: MihomoI18n.t("notifPreset") }
          Seg {
            objectName: "notifyPresetSeg"
            current: notifyCol.activePreset
            model: ["critical", "balanced", "detailed", "off"].map(function(k) { return { key: k, label: MihomoI18n.t("preset_" + k) } })
            onPicked: function(k) { notifyCol.applyPreset(k) }
          }
        }
        Txt {
          x: Style.space(202)
          width: parent.width - x
          text: notifyCol.activePreset ? MihomoI18n.t("presetHint_" + notifyCol.activePreset) : MihomoI18n.t("presetHint_custom")
          faint: true; font.pixelSize: Style.font.bodySmall; wrapMode: Text.Wrap
        }
      }

      Column {
        width: parent.width
        spacing: Style.space(4)
        Caption { text: MihomoI18n.t("notifSection") }
        Txt { width: parent.width; wrapMode: Text.Wrap; text: MihomoI18n.t("notifSectionHint"); faint: true; font.pixelSize: Style.font.bodySmall }
      }

      Grid {
        width: parent.width
        columns: 2
        columnSpacing: Style.space(24)
        rowSpacing: Style.space(12)
        Repeater {
          model: ["core", "strict", "dead_group", "subscription", "orphans", "autofix", "verbose_autofix", "saved", "traffic", "updates"]
          Item {
            id: notifyItem
            required property string modelData
            objectName: "notify_" + modelData
            activeFocusOnTab: true
            Accessible.role: Accessible.CheckBox
            Accessible.name: MihomoI18n.t("notify_" + modelData)
            Accessible.checkable: true
            Accessible.checked: on
            Accessible.onPressAction: toggle()
            Keys.onReturnPressed: toggle()
            Keys.onSpacePressed: toggle()
            function toggle() {
              var n = Object.assign({}, root.a.notify || {})
              n[modelData] = !on
              root.save({ notify: n })
            }
            Rectangle {
              visible: notifyItem.activeFocus
              anchors.fill: parent
              anchors.margins: -Style.space(3)
              radius: Style.cornerRadius
              border.color: Tone.focusRing
              color: "transparent"
            }
            readonly property bool on: !!root.a && !!root.a.notify && (root.a.notify[modelData] === undefined ? !!Notices.PRESETS.balanced[modelData] : !!root.a.notify[modelData])
            width: (notifyCol.width - Style.space(24)) / 2
            height: notifyRow.implicitHeight
            Row {
              id: notifyRow
              width: parent.width
              spacing: Style.space(8)
              Rectangle {
                width: Style.space(14); height: width
                radius: Style.space(3)
                color: notifyItem.on ? Commons.Color.accent : "transparent"
                border.width: notifyItem.on ? 0 : 1
                border.color: Util.alpha(Commons.Color.popups.text, 0.4)
                Txt { anchors.centerIn: parent; visible: notifyItem.on; text: Icons.check; color: Commons.Color.background; font.pixelSize: Style.font.bodySmall }
              }
              Column {
                width: parent.width - Style.space(22)
                spacing: Style.space(1)
                Txt { width: parent.width; text: MihomoI18n.t("notify_" + notifyItem.modelData); dim: !notifyItem.on; font.pixelSize: Style.font.body }
                Txt { width: parent.width; text: MihomoI18n.t("notifyHint_" + notifyItem.modelData); faint: true; font.pixelSize: Style.font.bodySmall; wrapMode: Text.Wrap }
              }
            }
            MouseArea {
              anchors.fill: parent
              cursorShape: Qt.PointingHandCursor
              onClicked: notifyItem.toggle()
            }
          }
        }
      }
    }
  }
}
