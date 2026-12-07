pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import "ProxyComparison.js" as Comparison

Column {
  id: root
  objectName: "proxy-group-compare"
  required property var form
  property bool expanded: false
  property string preset: "custom"
  property int samples: 3
  property bool addressesEdited: false
  readonly property string defaultAddresses: form.draft.url || "https://www.gstatic.com/generate_204"
  property string addresses: defaultAddresses
  onDefaultAddressesChanged: if (!addressesEdited) addresses = defaultAddresses
  readonly property var targets: preset === "telegram" ? Comparison.telegramTargets : Comparison.customTargets(addresses)
  readonly property var names: form.members.concat(form.preview.items.filter(n => !n.reason).map(n => n.name))
                                          .filter((name, i, all) => all.indexOf(name) === i)
  // Sort names in the cache key so applying the ranked order keeps the result table visible.
  readonly property string inputs: JSON.stringify([form.editor.metadata.profile_id, form.editor.metadata.revision,
    form.editor.original, form.draft.name, form.draft.type, form.draft.timeout, names.slice().sort(), preset, targets, samples])
  property var job: null
  property int completed: 0
  property var results: []
  property string error: ""
  readonly property bool canReorder: results.length > 1 && names.length === form.members.length
    && results.some((row, index) => row.name !== form.members[index])
  spacing: Style.space(8)

  function clear() {
    job = null
    results = []
    error = ""
    completed = 0
  }
  onInputsChanged: clear()
  onVisibleChanged: if (!visible && job) clear()
  Component.onDestruction: job = null

  function start() {
    if (job || !names.length || !targets.length) return
    clear()
    var rows = names.map(name => ({ name: name, values: targets.map(() => []) }))
    job = { rows: rows, next: 0, active: 0, total: rows.length * targets.length * samples }
    pump()
  }

  // Interleave members and targets before starting the next repeat.
  function pump() {
    var run = job
    while (run && job === run && run.active < 4 && run.next < run.total) {
      var index = run.next++
      var row = run.rows[index % run.rows.length]
      var target = Math.floor(index / run.rows.length) % targets.length
      ++run.active
      probe(run, row, target)
    }
  }
  function probe(run, row, target) {
    form.editor.svc.request("proxies.delay", {
      name: row.name, url: targets[target].url, timeout: form.draft.timeout || 5000
    }, function(reply, err) {
      if (job !== run) return
      if (err) {
        if (err.code === "core_unavailable") {
          job = null
          error = err.message
          return
        }
        // Per-node errors (e.g. unsaved node not in the core yet) fail only this probe.
        row.values[target].push(0)
        if (!error) error = row.name + ": " + err.message
      } else {
        row.values[target].push(reply ? (reply.delay || 0) : 0)
      }
      --run.active
      ++completed
      if (completed === run.total) {
        results = Comparison.rank(run.rows, preset === "telegram")
        job = null
      } else {
        Qt.callLater(root.pump)
      }
    })
  }
  function useOrder() {
    if (canReorder) form.editor.setField("proxies", results.map(row => row.name))
  }

  Btn {
    text: MihomoI18n.t("compareNodes")
    icon: root.expanded ? Icons.expanded : Icons.collapsed
    onClicked: {
      root.expanded = !root.expanded
      if (!root.expanded && root.job) root.clear()
    }
  }
  Column {
    width: parent.width
    visible: root.expanded
    spacing: Style.space(8)
    Seg {
      model: [{ key: "custom", label: MihomoI18n.t("compareUrls") }, { key: "telegram", label: "Telegram DC1–DC5" }]
      current: root.preset
      onPicked: key => root.preset = key
    }
    Txt {
      width: parent.width
      wrapMode: Text.Wrap
      text: MihomoI18n.t(root.preset === "custom" ? "compareUrlsHint" : "compareDcHint")
      dim: !(root.preset === "custom" && root.targets.length === 0)
      color: root.preset === "custom" && root.targets.length === 0 && root.form.editor.svc && root.form.editor.svc.yellow ? root.form.editor.svc.yellow : Commons.Color.popups.text
    }
    Field {
      visible: root.preset === "custom"
      width: parent.width
      text: root.addresses
      placeholder: root.defaultAddresses
      input.onTextEdited: {
        root.addressesEdited = text.trim() !== ""
        root.addresses = text
      }
      onEscaped: { input.focus = false; if (root.form.editor.panel) root.form.editor.panel.forceKeys() }
    }
    Flow {
      width: parent.width
      spacing: Style.space(8)
      Txt { text: MihomoI18n.t("compareRepeats"); height: repeats.height }
      Seg {
        id: repeats
        model: [1, 3, 5].map(n => ({ key: String(n), label: String(n) }))
        current: String(root.samples)
        onPicked: key => root.samples = Number(key)
      }
      Btn {
        text: root.job ? String(root.completed) + " / " + root.job.total : MihomoI18n.t("proxyCheckNow")
        icon: Icons.test
        busy: !!root.job
        enabled: root.names.length > 0 && root.targets.length > 0
        onClicked: root.start()
      }
      Btn { visible: !!root.job; text: MihomoI18n.t("cancel"); onClicked: root.clear() }
    }
    Txt {
      visible: root.error !== ""
      width: parent.width
      text: root.error
      textFormat: Text.PlainText
      wrapMode: Text.Wrap
    }
    Txt {
      visible: root.results.length > 0
      text: MihomoI18n.t("compareResultLegend")
      dim: true
    }
    Repeater {
      model: root.results
      Column {
        id: resultRow
        required property var modelData
        width: parent.width
        Txt { width: parent.width; bold: true; text: resultRow.modelData.name; textFormat: Text.PlainText }
        Flow {
          width: parent.width
          spacing: Style.space(12)
          Repeater {
            model: resultRow.modelData.cells
            Txt {
              required property int index
              required property var modelData
              width: Math.min(implicitWidth, resultRow.width)
              text: (root.targets[index]?.label || "") + "   " +
                (modelData.ms === null ? "—" : modelData.ms + " " + MihomoI18n.t("ms")) + " / " + modelData.percent + "%"
              textFormat: Text.PlainText
              wrapMode: Text.WrapAnywhere
            }
          }
        }
      }
    }
    Btn {
      visible: root.results.length > 0 && root.names.length === root.form.members.length
      enabled: root.canReorder
      text: MihomoI18n.t("compareUseOrder")
      onClicked: root.useOrder()
    }
  }
}
