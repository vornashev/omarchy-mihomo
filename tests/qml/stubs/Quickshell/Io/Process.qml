import QtQml
QtObject {
  property bool running
  property var command
  property QtObject stdout
  property QtObject stderr
  signal exited(int code, int status)
  function exec(args) { command = args }
}
