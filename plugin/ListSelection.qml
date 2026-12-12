import QtQuick

// Keep the identity independent of the model binding. A removed row must
// never silently hand its keyboard actions to the next row.
QtObject {
  id: root
  required property var items
  property string key: "id"
  property int index: 0
  property var selectedId
  signal reveal(int row)

  function select(row) {
    index = row
    selectedId = items[row] ? items[row][key] : (row >= 0 ? undefined : null)
    if (row >= 0) Qt.callLater(showCurrent)
  }
  function showCurrent() {
    if (items[index]) reveal(index)
  }
  onIndexChanged: selectedId = items[index] ? items[index][key] : (index >= 0 ? undefined : null)
  onItemsChanged: {
    if (!items) return
    if (selectedId === undefined) {
      if (items.length) select(0)
      return
    }
    var id = selectedId
    var next = items.findIndex(function(it) { return it[root.key] === id })
    if (next !== index) select(next)
  }
}
