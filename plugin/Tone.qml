pragma Singleton
import QtQuick
import qs.Commons
import qs.Commons as Commons

// Keep the theme's foreground hue. Allow for the slightly tinted card fill.
QtObject {
  readonly property color ink: Commons.Color.popups.text
  readonly property color surface: Qt.tint(Commons.Color.popups.background, alpha(ink, 0.06))
  readonly property color selection: Qt.tint(surface, Style.selectedFillFor(ink, Commons.Color.accent))
  readonly property color faint: alpha(ink, opacityFor(4.6))
  readonly property color dim: alpha(ink, opacityFor(6.1))
  readonly property color focusRing: contrast(Commons.Color.accent, surface) >= 3 ? Commons.Color.accent : ink
  readonly property color outline: alpha(ink, opacityFor(3))

  function alpha(c, a) { return Qt.rgba(c.r, c.g, c.b, a) }
  function linear(x) { return x <= 0.04045 ? x / 12.92 : Math.pow((x + 0.055) / 1.055, 2.4) }
  function luminance(c) { return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b) }
  function contrast(a, b) {
    var x = luminance(a), y = luminance(b)
    return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05)
  }
  // Keep the theme's hue where possible, including on pale popup themes.
  function readable(color) {
    var c = color
    for (var i = 1; i <= 10; i++) {
      if (contrast(c, surface) >= 4.5) return c
      c = Qt.tint(color, alpha(ink, i / 10))
    }
    return ink
  }
  function opacityFor(ratio) {
    var lo = 0, hi = 1
    for (var i = 0; i < 9; i++) {
      var mid = (lo + hi) / 2
      var fg = alpha(ink, mid)
      if (Math.min(contrast(Qt.tint(surface, fg), surface), contrast(Qt.tint(selection, fg), selection)) < ratio) lo = mid
      else hi = mid
    }
    return hi
  }
}
