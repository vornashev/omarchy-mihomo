.pragma library

// Destinations used only for an on-demand comparison.
var telegramTargets = ["149.154.175.50", "149.154.167.51", "149.154.175.100",
                       "149.154.167.220", "91.108.56.130"].map(function(ip, index) {
  return { label: "DC" + (index + 1), url: "http://" + ip + "/" }
})

function customTargets(text) {
  var urls = text.trim().split(/\s+/)
  if (!urls.every(function(url) { return /^https?:\/\/[^\s/?#]+([/?#].*)?$/i.test(url) }))
    return []
  return urls.filter(function(url, index) { return urls.indexOf(url) === index })
             .map(function(url) { return { label: url, url: url } })
}

function stats(values) {
  if (!values || !values.length) return { ms: null, failed: 0, percent: 0 }
  var ok = values.filter(function(ms) { return ms > 0 }).sort(function(a, b) { return a - b })
  var mid = Math.floor(ok.length / 2)
  var median = null
  if (ok.length) median = ok.length % 2 ? ok[mid] : Math.round((ok[mid - 1] + ok[mid]) / 2)
  return { ms: median, failed: values.length - ok.length,
           percent: Math.round(100 * (values.length - ok.length) / values.length) }
}

function rank(rows, telegram) {
  var reports = rows.map(function(row, index) {
    var cells = row.values.map(stats)
    var total = stats([].concat.apply([], row.values))
    var rank = [total.failed, total.ms === null ? Infinity : total.ms, index]
    if (telegram) {
      var main = cells[1], media = cells[3]
      rank = [main.failed, media.failed, (main.ms || 9000) + (media.ms || 9000), index]
    }
    return { name: row.name, cells: cells, rank: rank }
  })
  return reports.sort(function(a, b) {
    for (var i = 0; i < a.rank.length; ++i)
      if (a.rank[i] !== b.rank[i]) return a.rank[i] - b.rank[i]
    return 0
  })
}
