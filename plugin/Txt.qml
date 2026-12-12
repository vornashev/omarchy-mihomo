import QtQuick
import qs.Commons
import qs.Commons as Commons

// Text with the panel's font and three emphasis levels.
Text {
  textFormat: Text.PlainText
  property bool dim: false
  property bool faint: false
  property bool bold: false
  property bool mono: true
  color: faint ? Tone.faint : (dim ? Tone.dim : Commons.Color.popups.text)
  font.family: Style.font.family
  font.pixelSize: Style.font.body
  font.bold: bold
  elide: Text.ElideRight
  verticalAlignment: Text.AlignVCenter
}
