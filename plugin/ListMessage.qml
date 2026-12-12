import QtQuick
import qs.Commons
import qs.Commons as Commons

Column {
  id: root
  property string error: ""
  property string query: ""
  property bool filtered: query.trim() !== ""
  property string title: ""
  property string hint: ""
  property string icon: ""
  property color iconColor: Commons.Color.accent
  signal reset()
  signal retry()
  anchors.centerIn: parent
  width: Math.min(parent.width, Style.space(440))
  spacing: Style.space(8)
  Txt {
    visible: !!root.icon && !root.filtered && !root.error
    anchors.horizontalCenter: parent.horizontalCenter
    text: root.icon; color: root.iconColor; font.pixelSize: Style.font.display
  }
  Txt {
    objectName: "listMessage"
    width: parent.width; horizontalAlignment: Text.AlignHCenter
    wrapMode: Text.Wrap; maximumLineCount: 3
    text: root.error ? MihomoI18n.t("loadFailed") : !root.filtered ? root.title
      : root.query.trim() ? MihomoI18n.t("emptySearch").arg(root.query.trim()) : MihomoI18n.t("emptyFiltered")
    bold: true
  }
  Txt {
    width: parent.width; horizontalAlignment: Text.AlignHCenter
    wrapMode: Text.Wrap; maximumLineCount: 3
    visible: text !== ""
    text: root.error || (root.filtered ? "" : root.hint)
    dim: true
  }
  Btn {
    objectName: "listRecovery"
    visible: root.filtered || !!root.error
    anchors.horizontalCenter: parent.horizontalCenter
    text: MihomoI18n.t(root.error ? "retryLoad" : "clearFilters")
    onClicked: root.error ? root.retry() : root.reset()
  }
}
