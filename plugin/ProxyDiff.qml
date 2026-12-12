pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import "ProxyNodeModels.js" as Nodes

Column {
  id: root
  property var rows: []
  property string leftTitle: ""
  property string rightTitle: ""
  spacing: Style.space(4)
  Row {
    width: parent.width
    visible: root.leftTitle !== ""
    Txt {
      width: parent.width * 0.34
      text: MihomoI18n.t("nodeField")
      faint: true
      font.pixelSize: Style.font.bodySmall
    }
    Txt {
      width: parent.width * 0.33
      text: root.leftTitle
      faint: true
      font.pixelSize: Style.font.bodySmall
    }
    Txt {
      width: parent.width * 0.33
      text: root.rightTitle
      faint: true
      font.pixelSize: Style.font.bodySmall
    }
  }
  Repeater {
    model: root.rows
    Rectangle {
      id: row
      required property var modelData
      width: parent.width
      property bool expanded: false
      readonly property bool canExpand: expanded || before.truncated || after.truncated || fieldName.truncated
      height: Math.max(Style.space(34), values.implicitHeight + Style.space(12))
      activeFocusOnTab: canExpand
      Accessible.role: Accessible.Button
      Accessible.name: MihomoI18n.t(expanded ? "hintCollapse" : "hintExpand") + " " + modelData.key
      Accessible.onPressAction: expanded = !expanded
      Keys.onReturnPressed: expanded = !expanded
      Keys.onSpacePressed: expanded = !expanded
      border.width: activeFocus ? 1 : 0
      border.color: Tone.focusRing
      MouseArea { anchors.fill: parent; enabled: row.canExpand; cursorShape: Qt.PointingHandCursor; onClicked: row.expanded = !row.expanded }
      Txt { anchors.right: parent.right; anchors.rightMargin: Style.space(4); text: row.expanded ? "−" : "+"; visible: row.canExpand }
      radius: Style.cornerRadius
      color: Util.alpha(Commons.Color.popups.text, 0.04)
      Row {
        id: values
        anchors.fill: parent
        anchors.rightMargin: Style.space(20)
        anchors.margins: Style.space(6)
        spacing: Style.space(6)
        Txt {
          width: (parent.width - Style.space(12)) * 0.34
          id: fieldName
          text: row.modelData.key
          wrapMode: row.expanded ? Text.WrapAnywhere : Text.NoWrap
          elide: row.expanded ? Text.ElideNone : Text.ElideRight
          dim: true
          font.pixelSize: Style.font.bodySmall
          anchors.verticalCenter: parent.verticalCenter
        }
        Txt {
          width: (parent.width - Style.space(12)) * 0.33
          id: before
          text: Nodes.display(row.modelData.before, row.modelData.key)
          wrapMode: row.expanded ? Text.WrapAnywhere : Text.NoWrap
          elide: row.expanded ? Text.ElideNone : Text.ElideRight
          font.pixelSize: Style.font.bodySmall
          anchors.verticalCenter: parent.verticalCenter
        }
        Txt {
          width: (parent.width - Style.space(12)) * 0.33
          id: after
          text: Nodes.display(row.modelData.after, row.modelData.key)
          wrapMode: row.expanded ? Text.WrapAnywhere : Text.NoWrap
          elide: row.expanded ? Text.ElideNone : Text.ElideRight
          color: Commons.Color.accent
          font.pixelSize: Style.font.bodySmall
          anchors.verticalCenter: parent.verticalCenter
        }
      }
    }
  }
}
