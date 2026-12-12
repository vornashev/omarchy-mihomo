import QtQuick
import qs.Commons
import qs.Commons as Commons

// Footer of the large window: the keys that work everywhere and the version.
Rectangle {
  id: root
  property var svc
  property var page
  property string view: ""
  property bool typing: false
  readonly property var hints: {
    var t = MihomoI18n.t
    var items = [["Ctrl+K", t("footerSearch")]]
    if (typing) return items.concat([["Tab", t("footerControls")], ["Esc", t("footerBack")]])
    items.unshift(["1–9, 0", t("footerSection")])
    var providers = view === "proxies" && page && page.showProviders
    var myRules = view === "rules" && page && !page.showHistory && !page.showSets && !page.showCore
    if (["problems", "connections", "traffic", "logs"].indexOf(view) >= 0
        || (view === "proxies" && !providers) || myRules || (view === "rules" && page && page.showCore))
      items.push(["/", t("footerLocal")])
    switch (view) {
    case "editor":
    case "rule":
      var dns = view === "editor" && page && page.dnsFirst
      items.push(["Enter", dns ? t(page.dnsServer ? "dnsApply" : "dnsRetry") : t("footerSave")])
      break
    case "problems": items.push(["Enter", t("keyRoute")], ["X", t("keyHide")]); break
    case "traffic":
      items.push(["X", t("footerExclude")])
      if (page && page.filters && page.filters.length) items.push(["Del", t("footerFilterRemove")])
      break
    case "profiles": items.push(["Enter", t("use")], ["R", t("hintProfileEditMeta")]); break
    case "sites": items.push(["Enter", t("keyCheck")], ["R", t("keyRoute")], ["T", t("keyCheckAll")]); break
    case "connections": items.push(["R", t("keyRoute")], ["P", t("footerPause")]); break
    case "logs": items.push(["F", t("logsFooterFollow")], ["Y", t("logsCopy")]); break
    case "rules":
      if (page && page.showHistory) items.push(["↑↓", t("footerPick")], ["Enter", t("undo")])
      else if (myRules) items.push(["Enter", t("keyEdit")], ["N", t("addRule")])
      else items.push(["Tab", t("footerControls")])
      break
    case "proxies":
      if (!providers) { items.push(["↑↓", t("footerPick")], ["Enter", t("keyEdit")]); break }
      items.push(["Tab", t("footerControls")])
      break
    case "notices": items.push(["↑↓", t("footerPick")], ["Enter", t("footerOpen")]); break
    default: items.push(["Tab", t("footerControls")])
    }
    items.push(["Esc", t(view === "rule" || view === "editor" ? "footerBack" : "footerClose")])
    return items
  }

  implicitHeight: Style.space(36)
  color: Util.alpha(Commons.Color.popups.background, 0.6)

  Rectangle {
    anchors.left: parent.left; anchors.right: parent.right; anchors.top: parent.top
    height: 1
    color: Util.alpha(Commons.Color.popups.text, 0.1)
  }

  Row {
    id: keyRow
    anchors.left: parent.left
    anchors.leftMargin: Style.space(16)
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.space(16)
    Repeater {
      model: root.hints
      KeyHint {
        required property var modelData
        key: modelData[0]
        label: modelData[1]
      }
    }
  }

  Txt {
    id: version
    objectName: "footerVersion"
    visible: keyRow.implicitWidth + implicitWidth + Style.space(48) < root.width
    anchors.right: parent.right
    anchors.rightMargin: Style.space(16)
    anchors.verticalCenter: parent.verticalCenter
    text: root.svc.status && root.svc.status.daemon_version ? "omarchy-mihomo " + root.svc.status.daemon_version : ""
    faint: true; font.pixelSize: Style.font.bodySmall
  }
}
