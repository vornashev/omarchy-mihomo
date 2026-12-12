pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "ProxyModels.js" as Models

// Runtime proxy-providers tab: shows every non-Compatible provider (even if
// 0 nodes loaded), quota/freshness, Refresh/Healthcheck and definition edit.
Item {
  id: root
  property var svc
  property var panel
  property string profileId: ""
  property var items: []
  property var busy: ({})
  property var editingSub: null
  property string editingName: ""
  property var draft: ({})
  property var issues: ({})
  property bool saving: false
  property string editError: ""
  readonly property bool typing: !!editingSub
  signal refreshed

  function setBusy(key, on) {
    var next = Object.assign({}, busy);
    if (on) next[key] = true;
    else delete next[key];
    busy = next;
  }

  function runAction(name, method, doneKey) {
    if (!svc || !name) return;
    var key = method + ":" + name;
    setBusy(key, true);
    svc.request(method, { name: name }, function (r, e) {
      root.setBusy(key, false);
      if (root.panel && root.panel.notify)
        root.panel.notify(e ? e.message : MihomoI18n.t(doneKey));
      if (!e)
        root.refreshed();
    });
  }

  function openEdit(name) {
    if (!svc || !profileId || !name) return;
    editingName = name;
    editError = "";
    issues = {};
    svc.request("proxy_providers.get", { profile_id: profileId, name: name }, function (r, e) {
      if (e) {
        if (root.panel && root.panel.notify) root.panel.notify(e.message);
        return;
      }
      root.editingSub = r;
      root.draft = r.definition || {};
    });
  }

  function saveEdit() {
    if (!editingSub || saving) return;
    if (Object.values(issues).some(function (e) { return !!e; })) return;
    saving = true;
    editError = "";
    svc.request("proxy_providers.save", {
      profile_id: editingSub.profile_id,
      revision: editingSub.revision,
      name: editingName,
      definition: draft
    }, function (r, e) {
      root.saving = false;
      if (e) {
        root.editError = e.message;
        return;
      }
      root.editingSub = null;
      if (root.panel && root.panel.notify)
        root.panel.notify(MihomoI18n.t("providerSaved"));
      root.refreshed();
    });
  }

  function formatUpdated(iso) {
    if (!iso || String(iso).indexOf("0001") === 0) return "";
    var ts = Date.parse(iso);
    if (isNaN(ts) || ts <= 0) return "";
    return svc && svc.ago ? MihomoI18n.t("updatedAgo").arg(svc.ago(ts)) : "";
  }

  function usageRatio(u) {
    if (!u || !u.total || u.total <= 0) return 0;
    return Math.min(1, ((u.upload || 0) + (u.download || 0)) / u.total);
  }

  function metaLine(p) {
    var parts = [MihomoI18n.t("providerSummary").arg(p.vehicle || "HTTP").arg(p.count || 0).arg(p.alive || 0).arg(p.failed || 0)];
    var u = p.usage;
    if (u && u.total > 0 && svc && svc.formatBytes)
      parts.push(MihomoI18n.t("usage").arg(svc.formatBytes((u.upload || 0) + (u.download || 0))).arg(svc.formatBytes(u.total)));
    if (u && u.expire && u.expire > 0)
      parts.push(MihomoI18n.t("until").arg(new Date(u.expire * 1000).toLocaleDateString()));
    var upd = formatUpdated(p.updated_at);
    if (upd) parts.push(upd);
    return parts.join(" · ");
  }

  ListView {
    id: list
    objectName: "proxyProvidersList"
    anchors.fill: parent
    clip: true
    spacing: Style.space(8)
    model: root.items
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

    delegate: Rectangle {
      id: card
      required property var modelData
      required property int index
      readonly property var u: modelData.usage || null
      readonly property real ratio: root.usageRatio(u)
      width: list.width - Style.space(6)
      height: col.implicitHeight + Style.space(20)
      radius: Style.cornerRadius
      color: Util.alpha(Commons.Color.popups.text, 0.035)
      border.width: 1
      border.color: Util.alpha(Commons.Color.popups.text, 0.12)

      Column {
        id: col
        anchors.left: parent.left; anchors.leftMargin: Style.space(12)
        anchors.right: actions.left; anchors.rightMargin: Style.space(10)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(5)

        Row {
          width: parent.width
          spacing: Style.space(8)
          Txt {
            text: card.modelData.name || ""
            bold: true
            elide: Text.ElideRight
            width: Math.min(implicitWidth, Math.max(Style.space(80), parent.width - vehicleChip.width - (emptyChip.visible ? emptyChip.width + parent.spacing : 0) - parent.spacing))
          }
          Chip {
            id: vehicleChip
            showDot: false
            text: card.modelData.vehicle || "HTTP"
          }
          Chip {
            id: emptyChip
            visible: (card.modelData.count || 0) === 0
            dot: root.svc ? root.svc.yellow : Commons.Color.urgent
            text: MihomoI18n.t("providerEmpty")
          }
        }

        Txt {
          width: parent.width
          text: root.metaLine(card.modelData)
          dim: true
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.Wrap
        }

        Rectangle {
          visible: !!card.u && (card.u.total || 0) > 0
          width: Math.min(parent.width, Style.space(280))
          height: Style.space(4)
          radius: height / 2
          color: Util.alpha(Commons.Color.popups.text, 0.12)
          Rectangle {
            width: parent.width * card.ratio
            height: parent.height
            radius: parent.radius
            color: card.ratio >= 1 ? (root.svc ? root.svc.red : Commons.Color.urgent)
              : (card.ratio >= 0.9 ? (root.svc ? root.svc.yellow : Commons.Color.accent) : Commons.Color.accent)
          }
        }
      }

      Row {
        id: actions
        anchors.right: parent.right; anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(6)
        Btn {
          objectName: "providerListRefresh" + card.index
          icon: Icons.refresh
          text: MihomoI18n.t("providerRefresh")
          busy: !!root.busy["proxy_providers.refresh:" + card.modelData.name]
          enabled: !busy
          onClicked: root.runAction(card.modelData.name, "proxy_providers.refresh", "providerRefreshed")
        }
        Btn {
          objectName: "providerListCheck" + card.index
          ghost: true
          icon: Icons.test
          tooltip: MihomoI18n.t("providerHealthcheck")
          busy: !!root.busy["proxy_providers.healthcheck:" + card.modelData.name]
          enabled: !busy && (card.modelData.count || 0) > 0
          onClicked: root.runAction(card.modelData.name, "proxy_providers.healthcheck", "providerChecked")
        }
        Btn {
          objectName: "providerListEdit" + card.index
          visible: root.profileId !== ""
          ghost: true
          icon: Icons.settings
          tooltip: MihomoI18n.t("providerSettings")
          onClicked: root.openEdit(card.modelData.name)
        }
      }
    }

    Txt {
      visible: root.items.length === 0
      anchors.centerIn: parent
      text: MihomoI18n.t("providerNone")
      dim: true
    }
  }

  ProxyDialog {
    visible: !!root.editingSub
    title: MihomoI18n.t("nodeSubscription") + " · " + root.editingName
    busy: root.saving
    onConfirmRequested: root.saveEdit()
    onClosed: { root.editingSub = null; if (root.panel && root.panel.forceKeys) root.panel.forceKeys() }
    Repeater {
      model: [
        { key: "url", kind: "string" },
        { key: "interval", kind: "number" },
        { key: "filter", kind: "string" },
        { key: "exclude-filter", kind: "string" }
      ]
      ProviderField {
        required property var modelData
        width: parent.width
        field: modelData
        value: root.draft[field.key]
        onIssue: function (e) { root.issues = Models.put(root.issues, field.key, e); }
        onEdited: function (v) { root.draft = Models.put(root.draft, field.key, v); }
      }
    }
    Txt {
      visible: root.editError !== ""
      width: parent.width
      text: root.editError
      wrapMode: Text.Wrap
      color: Commons.Color.urgent
    }
    Row {
      spacing: Style.space(8)
      Btn { text: MihomoI18n.t("cancel"); enabled: !root.saving; onClicked: root.editingSub = null }
      Btn { text: MihomoI18n.t("saveApply"); primary: true; busy: root.saving; enabled: !root.saving; onClicked: root.saveEdit() }
    }
  }
}
