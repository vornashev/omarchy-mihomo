import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

Rectangle {
  id: root
  required property var svc
  property string line: ""
  property string details: ""
  property string tone: "ok"
  property int reconnects: -1
  implicitHeight: Math.min(Style.space(86), lines.implicitHeight + Style.space(18))
  radius: Style.cornerRadius
  color: Qt.darker(Commons.Color.popups.background, 1.15)
  border.width: 1
  border.color: tone === "error" ? Util.alpha(svc.red, 0.5) : Util.alpha(Commons.Color.popups.text, 0.15)
  Flickable {
    id: scroll
    anchors.fill: parent
    anchors.margins: Style.space(9)
    contentHeight: lines.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar {}
    Column {
      id: lines
      width: scroll.width - Style.space(8)
      spacing: Style.space(4)
      Txt {
        visible: text !== ""
        width: parent.width
        text: root.line
        onTextChanged: scroll.contentY = 0
        color: root.svc.green; bold: true; wrapMode: Text.WrapAnywhere
      }
      Txt {
        width: parent.width
        text: (root.reconnects < 0 ? "" : MihomoI18n.t("routeConnections").arg(root.reconnects) + " · ") + root.details
        color: root.tone === "error" ? root.svc.red : root.tone === "warn" ? root.svc.yellow : Tone.dim
        wrapMode: Text.Wrap
        font.pixelSize: Style.font.bodySmall
      }
    }
  }
}
