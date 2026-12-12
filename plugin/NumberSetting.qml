import QtQuick
import qs.Commons
import qs.Commons as Commons

Column {
  id: root
  required property var panel
  required property var applied
  required property real minimum
  property real maximum: 4294967295
  property alias input: field.input
  property alias text: field.text
  readonly property string original: applied == null ? "" : String(applied)
  readonly property bool valid: /^\d+$/.test(text) && Number(text) >= minimum && Number(text) <= maximum
  signal submit(real value)
  spacing: Style.space(3)

  property bool ready: false
  onOriginalChanged: if (ready) text = original
  Component.onCompleted: { text = original; ready = true }
  function leave() { field.input.focus = false; panel.forceKeys() }
  Field {
    id: field
    width: parent.width
    dirty: text !== root.original
    invalid: dirty && !root.valid
    input.inputMethodHints: Qt.ImhDigitsOnly
    Accessible.name: root.Accessible.name
    onAccepted: {
      if (!root.valid) return
      text = String(Number(text))
      if (dirty) root.submit(Number(text))
      root.leave()
    }
    onEscaped: { text = root.original; root.leave() }
  }
  Txt {
    visible: field.dirty
    width: parent.width
    wrapMode: Text.Wrap
    font.pixelSize: Style.font.bodySmall
    color: field.invalid ? Tone.readable(Commons.Color.urgent) : Tone.dim
    text: field.invalid ? MihomoI18n.t("numberRange").arg(root.minimum).arg(root.maximum) : MihomoI18n.t("notSaved")
  }
}
