import QtQuick
import qs.Commons
import qs.Commons as Commons

// Button: `primary` filled with the accent, `ghost` without a border.
Rectangle {
  id: root
  property string text: ""
  property real labelLimit: 0
  property string icon: ""
  property bool primary: false
  property bool ghost: false
  property bool busy: false
  property bool hasCursor: false
  property string tooltip: text
  property string disabledTooltip: ""
  property string keyHint: ""
  HoverHandler { id: hintHover; enabled: true }
  Hint {
    visible: hintHover.hovered && !ma.pressed && root.visible && text !== ""
    text: !root.enabled && root.disabledTooltip ? root.disabledTooltip : root.tooltip
    keyHint: root.keyHint
  }
  Accessible.role: Accessible.Button
  Accessible.name: tooltip || text
  Accessible.onPressAction: if (enabled && !busy) clicked()
  signal clicked()
  activeFocusOnTab: true
  Keys.onReturnPressed: if (enabled && !busy) clicked()
  Keys.onSpacePressed: if (enabled && !busy) clicked()

  readonly property color fg: primary ? Commons.Color.background : Commons.Color.popups.text
  readonly property bool hot: (ma.containsMouse || hasCursor || activeFocus) && enabled

  implicitWidth: row.implicitWidth + Style.space(text === "" ? 12 : 22)
  implicitHeight: labelLimit > 0 ? Math.max(Style.space(28), row.implicitHeight + Style.space(10)) : Style.space(28)
  radius: Style.cornerRadius
  opacity: enabled ? 1 : 0.45
  color: primary ? (hot ? Qt.lighter(Commons.Color.accent, 1.1) : Commons.Color.accent) : (hot ? Style.hoverFillFor(Commons.Color.popups.text, Commons.Color.accent) : (ghost ? "transparent" : Util.alpha(Commons.Color.popups.text, 0.04)))
  border.width: activeFocus ? 2 : primary || ghost ? 0 : 1
  border.color: activeFocus ? (primary ? Commons.Color.popups.text : Tone.focusRing) : hot ? Util.alpha(Commons.Color.popups.text, 0.5) : Util.alpha(Commons.Color.popups.text, 0.3)

  Row {
    id: row
    anchors.centerIn: parent
    spacing: Style.space(6)
    Txt {
      id: iconText
      visible: root.icon !== ""
      text: root.busy ? Icons.refresh : root.icon
      color: root.fg
      font.pixelSize: Style.font.icon
      RotationAnimation on rotation { running: root.busy; loops: Animation.Infinite; from: 0; to: 360; duration: 900 }
      Connections {
        target: root
        function onBusyChanged() { if (!root.busy) iconText.rotation = 0 }
      }
      onVisibleChanged: if (!root.busy) rotation = 0
    }
    Txt {
      visible: root.text !== ""
      width: root.labelLimit > 0 ? Math.min(implicitWidth, root.labelLimit) : implicitWidth
      wrapMode: root.labelLimit > 0 ? Text.Wrap : Text.NoWrap
      text: root.text; color: root.fg; bold: root.primary
    }
  }
  MouseArea {
    id: ma
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
    onClicked: if (root.enabled && !root.busy) root.clicked()
  }
}
