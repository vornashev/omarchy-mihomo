import QtQml
QtObject {
  property string path
  property bool connected
  property QtObject parser
  signal connectionStateChanged()
  function write(data) {}
  function flush() {}
}
