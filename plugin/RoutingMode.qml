import QtQuick
import qs.Commons
import qs.Commons as Commons

Column {
  id: root
  required property var svc
  required property var panel
  property bool stretch: false
  property var groups: []
  property bool busy: false
  property int generation: 0
  readonly property bool picking: picker.visible
  readonly property var globalGroup: groups.find(function(g) { return g.name === "GLOBAL" }) || null
  readonly property var selectors: {
    if (svc.mode === "direct") return []
    if (svc.mode === "global") return globalGroup ? [globalGroup] : []
    return groups.filter(function(g) { return g.kind === "Selector" && g.name !== "GLOBAL" })
  }
  readonly property string route: {
    var path = []
    var group = globalGroup
    while (group && group.now && path.indexOf(group.now) < 0) {
      path.push(group.now)
      group = groups.find(function(g) { return g.name === group.now })
    }
    if (!path.length) return MihomoI18n.t("globalUnavailable")
    if (path[path.length - 1] === "DIRECT") path.push(MihomoI18n.t("withoutProxy"))
    if (path[path.length - 1] === "REJECT") path.push(MihomoI18n.t("blockTraffic"))
    return path.join(" → ")
  }
  spacing: Style.space(5)
  enabled: svc.coreRunning && !busy
  opacity: enabled ? 1 : 0.55

  function reload(openPicker) {
    var requestId = ++generation
    if (!svc.coreRunning) {
      groups = []
      busy = false
      picker.close()
      return
    }
    if (openPicker) busy = true
    svc.request("proxies.list", null, function(r, err) {
      if (requestId !== root.generation) return
      root.groups = r || []
      if (!openPicker) return
      root.busy = false
      var g = root.globalGroup
      if (err || !g || g.kind !== "Selector" || !g.members || !g.members.length) {
        root.panel.notify(err ? err.message : MihomoI18n.t("globalUnavailable"))
        return
      }
      picker.open()
    })
  }

  function switchMode(mode) {
    busy = true
    svc.request("mode.set", { mode: mode }, function(r, err) {
      root.busy = false
      if (err) root.panel.notify(err.message)
    })
  }

  function pick(mode) {
    if (!enabled || picking) return
    if (mode === "global") reload(true)
    else switchMode(mode)
  }

  function textKey(t) {
    if (t === "r") pick("rule")
    else if (t === "g") pick("global")
    else if (t === "d") pick("direct")
  }

  Component.onCompleted: if (visible) reload()
  onVisibleChanged: if (visible && svc && !busy) reload()
  Connections {
    target: root.svc
    function onCoreRunningChanged() { if (root.visible || !root.svc.coreRunning) root.reload() }
    function onModeChanged() { if (root.visible && !root.busy && !root.picking) root.reload() }
  }
  Timer {
    interval: 15000
    running: root.visible && root.enabled && !root.picking
    repeat: true
    onTriggered: root.reload()
  }

  Seg {
    id: modes
    width: root.stretch ? root.width : implicitWidth
    stretch: root.stretch
    current: root.svc.mode
    model: [{ key: "rule", label: MihomoI18n.mode("rule") },
            { key: "global", label: MihomoI18n.mode("global") + " " + Icons.expanded },
            { key: "direct", label: MihomoI18n.mode("direct") }]
    onPicked: function(k) { root.pick(k) }
  }
  Txt {
    objectName: "globalRoute"
    visible: root.svc.mode === "global"
    width: modes.width
    text: "GLOBAL → " + root.route
    textFormat: Text.PlainText
    font.pixelSize: Style.font.bodySmall
    color: Commons.Color.accent
    horizontalAlignment: Text.AlignHCenter
    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.pick("global") }
  }
  ProxyQuickSwitch {
    id: picker
    x: (modes.width - width) / 2
    y: root.height + Style.space(4)
    width: modes.width
    groupName: "GLOBAL"
    title: MihomoI18n.t("globalChoose")
    members: root.globalGroup ? root.globalGroup.members : []
    current: root.globalGroup ? root.globalGroup.now || "" : ""
    editable: false
    svc: root.svc
    onSelected: function(name) {
      root.busy = true
      root.svc.request("proxies.select", { group: "GLOBAL", name: name }, function(r, err) {
        root.busy = false
        if (err) root.panel.notify(err.message)
        else if (root.svc.mode !== "global") root.switchMode("global")
        root.reload()
      })
    }
    onTestRequested: {
      testing = true
      root.svc.request("group.delay", { name: "GLOBAL" }, function(r, err) {
        picker.testing = false
        if (err) root.panel.notify(err.message)
        else if (!root.busy) root.reload()
      })
    }
    onClosed: root.panel.forceKeys()
  }
}
