pragma Singleton
import QtQuick

QtObject {
  property var launched: []
  function env(name) { return name === "HOME" ? "/tmp" : "" }
  function execDetached(cmd) { launched.push(cmd) }
}
