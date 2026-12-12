import QtQuick
import qs.Commons
import qs.Commons as Commons

// Segmented control. `model` is [{key, label}]; emits picked(key).
Rectangle {
  id: root
  property var model: []
  property string current: ""
  // Options share the given width equally instead of fitting their labels.
  property bool stretch: false
  signal picked(string key)
  readonly property int selected: model.findIndex(function(it) { return it.key === root.current })
  activeFocusOnTab: true
  Accessible.role: Accessible.Grouping
  Accessible.name: selected < 0 ? "" : model[selected].label
  border.width: activeFocus ? 1 : 0
  border.color: Tone.focusRing
  function step(direction) {
    if (model.length) picked(model[(Math.max(0, selected) + model.length + direction) % model.length].key)
  }
  Keys.onLeftPressed: step(-1)
  Keys.onRightPressed: step(1)
  Keys.onSpacePressed: step(1)
  Keys.onReturnPressed: step(1)
  Keys.onEnterPressed: step(1)

  implicitWidth: row.implicitWidth + Style.space(4)
  implicitHeight: row.implicitHeight + Style.space(4)
  radius: Style.cornerRadius
  color: Util.alpha(Commons.Color.popups.text, 0.04)

  Row {
    id: row
    anchors.centerIn: parent
    spacing: Style.space(2)
    Repeater {
      model: root.model
      Rectangle {
        required property var modelData
        Accessible.role: Accessible.RadioButton
        Accessible.name: modelData.label
        Accessible.checkable: true
        Accessible.checked: on
        Accessible.onPressAction: if (enabled) root.picked(modelData.key)
        readonly property bool on: modelData.key === root.current
        implicitWidth: root.stretch ? (root.width - Style.space(4) - row.spacing * (root.model.length - 1)) / root.model.length : t.implicitWidth + Style.space(18)
        implicitHeight: t.implicitHeight + Style.space(9)
        radius: Style.cornerRadius
        color: on ? Style.selectedFillFor(Commons.Color.popups.text, Commons.Color.accent) : (ma.containsMouse ? Style.hoverFillFor(Commons.Color.popups.text, Commons.Color.accent) : "transparent")
        Txt { id: t; anchors.centerIn: parent; text: modelData.label; dim: !parent.on; bold: parent.on }
        MouseArea { id: ma; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.picked(modelData.key) }
      }
    }
  }
}
