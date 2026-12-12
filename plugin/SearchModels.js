.pragma library

// Search in the large window's title bar: sections, problem hosts, active
// connections and own rules, in that order, each matched by a
// case-insensitive substring.

function has(text, query) {
  return String(text || "").toLowerCase().indexOf(query) >= 0
}

// A connection by host, sniffed host, IP, process or proxy chain; `query`
// is lower case. Shared with the connections page filter.
function connMatches(c, query) {
  var m = c.metadata
  return has(m.host + " " + m.sniffHost + " " + m.destinationIP + " " + m.process + " " + c.chains.join(" "), query)
}

// [{ kind: "page" | "host" | "conn" | "rule" | "group" | "proxy" | "site", label, detail, page?, problem?, query?, rule?, site? }]
// Connections are grouped by host, at most three of them.
function results(query, pages, hosts, conns, rules, limit, proxies, sites) {
  var q = String(query || "").trim().toLowerCase()
  if (!q) return []
  var out = []
  ;(pages || []).forEach(function(p) {
    if (has(p.label, q) || has(p.key, q)) out.push({ kind: "page", label: p.label, detail: "", page: p.key, icon: p.icon })
  })
  ;(hosts || []).forEach(function(h) {
    if (!has(h.host, q)) return
    var route = h.route || {}
    out.push({ kind: "host", label: h.host, detail: route.rule ? route.rule + " → " + route.target : (route.target || ""), problem: h })
  })
  var groups = []
  ;(conns || []).forEach(function(c) {
    if (!connMatches(c, q)) return
    var m = c.metadata, host = m.host || m.sniffHost || m.destinationIP
    for (var i = 0; i < groups.length; i++) if (groups[i].query === host) { groups[i].count++; return }
    if (groups.length >= 3) return
    groups.push({ kind: "conn", label: host, query: host, count: 1,
      route: c.chains.slice().reverse().join(" → ") + " · " + c.rule + (c.rulePayload ? "(" + c.rulePayload + ")" : "") })
  })
  groups.forEach(function(g) {
    out.push({ kind: "conn", label: g.label, query: g.query, detail: g.route + (g.count > 1 ? " · ×" + g.count : "") })
  })
  ;(rules || []).forEach(function(r) {
    if (has(r.value, q) || has(r.target, q) || has(r.note, q)) out.push({ kind: "rule", label: r.value, detail: r.kind + " → " + r.target, rule: r })
  })
  var groupNames = (proxies || []).filter(Boolean).map(function(g) { return g.name })
  var groupHits = 0
  var seenNodes = {}
  var nodeHits = 0
  ;(proxies || []).forEach(function(g) {
    if (!g) return
    if (groupHits < 3 && has(g.name, q)) {
      groupHits++
      out.push({ kind: "group", label: g.name, detail: (g.kind || "") + (g.now ? " → " + g.now : ""), query: g.name })
    }
    ;(g.members || []).forEach(function(m) {
      if (nodeHits >= 4 || !m || !m.name || seenNodes[m.name] || groupNames.indexOf(m.name) >= 0 || m.name === "DIRECT" || m.name === "REJECT") return
      if (has(m.name, q)) {
        seenNodes[m.name] = true
        nodeHits++
        out.push({ kind: "proxy", label: m.name, detail: g.name + (m.delay > 0 ? " · " + m.delay + " ms" : ""), query: m.name })
      }
    })
  })
  var siteHits = 0
  ;(sites || []).forEach(function(s) {
    if (siteHits >= 3 || !s) return
    if (has(s.name, q) || has(s.url, q)) {
      siteHits++
      out.push({ kind: "site", label: s.name || s.url, detail: s.url || "", query: s.name || s.url, site: s })
    }
  })
  return out.slice(0, limit || 8)
}
