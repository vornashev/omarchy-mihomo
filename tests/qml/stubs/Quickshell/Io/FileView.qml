import QtQml
QtObject {
  property string path
  property bool printErrors
  signal loaded()
  function text() { return "" }
}
