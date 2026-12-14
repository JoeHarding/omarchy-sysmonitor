import QtQuick
import qs.Commons

// Interactive area+spline sparkline for live telemetry history.
Item {
  id: root

  property var values: []
  property real minValue: 0
  property real maxValue: 100
  property bool autoScale: false
  property color strokeColor: Color.accent
  property color gridColor: Color.foreground
  property real warningThreshold: -1
  property color warningColor: Color.warning
  property string unit: "%"
  property int decimals: 0
  property int hoveredIndex: -1

  readonly property bool hasHover: hoveredIndex >= 0 && hoveredIndex < values.length
  readonly property real hoveredValue: hasHover ? Number(values[hoveredIndex]) || 0 : 0

  onValuesChanged: canvas.requestPaint()
  onStrokeColorChanged: canvas.requestPaint()
  onGridColorChanged: canvas.requestPaint()
  onHoveredIndexChanged: canvas.requestPaint()
  onWidthChanged: canvas.requestPaint()
  onHeightChanged: canvas.requestPaint()

  Canvas {
    id: canvas
    anchors.fill: parent
    antialiasing: true

    onPaint: {
      var ctx = getContext("2d")
      var w = width
      var h = height
      ctx.clearRect(0, 0, w, h)
      if (w <= 4 || h <= 4) return

      var padTop = 6
      var padBot = 4
      var padX = 2
      var plotW = Math.max(1, w - padX * 2)
      var plotH = Math.max(1, h - padTop - padBot)

      var pts = root.values || []
      var lo = root.minValue
      var hi = root.maxValue
      if (root.autoScale && pts.length > 0) {
        var dataMax = 0
        for (var k = 0; k < pts.length; k++) {
          var vk = Number(pts[k]) || 0
          if (vk > dataMax) dataMax = vk
        }
        hi = Math.max(root.maxValue, dataMax * 1.15)
        if (hi <= lo) hi = lo + 1
      }
      var span = Math.max(0.001, hi - lo)

      // Horizontal subtle gridlines (25%, 50%, 75%)
      ctx.save()
      ctx.strokeStyle = Qt.rgba(root.gridColor.r, root.gridColor.g, root.gridColor.b, 0.09)
      ctx.lineWidth = 1
      for (var g = 1; g <= 3; g++) {
        var gy = Math.round(padTop + plotH * (g / 4)) + 0.5
        ctx.beginPath()
        ctx.moveTo(padX, gy)
        ctx.lineTo(w - padX, gy)
        ctx.stroke()
      }

      // Optional warning threshold hairline
      if (root.warningThreshold > lo && root.warningThreshold < hi) {
        var wy = padTop + plotH * (1 - (root.warningThreshold - lo) / span)
        ctx.strokeStyle = Qt.rgba(root.warningColor.r, root.warningColor.g, root.warningColor.b, 0.28)
        ctx.setLineDash([3, 3])
        ctx.beginPath()
        ctx.moveTo(padX, wy)
        ctx.lineTo(w - padX, wy)
        ctx.stroke()
        ctx.setLineDash([])
      }
      ctx.restore()

      if (pts.length === 0) return

      var maxSlots = Math.max(2, pts.length)
      var coords = []
      for (var i = 0; i < pts.length; i++) {
        var raw = Number(pts[i]) || 0
        var norm = Math.max(0, Math.min(1, (raw - lo) / span))
        var px = pts.length === 1
          ? (padX + plotW)
          : (padX + (i / (maxSlots - 1)) * plotW)
        var py = padTop + plotH * (1 - norm)
        coords.push({ x: px, y: py })
      }

      function traceCurve() {
        ctx.beginPath()
        ctx.moveTo(coords[0].x, coords[0].y)
        if (coords.length === 2) {
          ctx.lineTo(coords[1].x, coords[1].y)
        } else {
          for (var j = 1; j < coords.length - 1; j++) {
            var midX = (coords[j].x + coords[j + 1].x) / 2
            var midY = (coords[j].y + coords[j + 1].y) / 2
            ctx.quadraticCurveTo(coords[j].x, coords[j].y, midX, midY)
          }
          var last = coords[coords.length - 1]
          ctx.lineTo(last.x, last.y)
        }
      }

      // Area gradient fill under curve
      if (coords.length >= 2) {
        ctx.save()
        traceCurve()
        ctx.lineTo(coords[coords.length - 1].x, padTop + plotH)
        ctx.lineTo(coords[0].x, padTop + plotH)
        ctx.closePath()
        var grad = ctx.createLinearGradient(0, padTop, 0, padTop + plotH)
        grad.addColorStop(0, Qt.rgba(root.strokeColor.r, root.strokeColor.g, root.strokeColor.b, 0.28))
        grad.addColorStop(1, Qt.rgba(root.strokeColor.r, root.strokeColor.g, root.strokeColor.b, 0.01))
        ctx.fillStyle = grad
        ctx.fill()
        ctx.restore()

        // Smooth foreground stroke
        ctx.save()
        traceCurve()
        ctx.strokeStyle = root.strokeColor
        ctx.lineWidth = 1.8
        ctx.lineCap = "round"
        ctx.lineJoin = "round"
        ctx.stroke()
        ctx.restore()
      }

      // Live endpoint dot (when not scrubbing) or hover crosshair + point
      if (root.hasHover && coords[root.hoveredIndex]) {
        var hp = coords[root.hoveredIndex]
        ctx.save()
        ctx.strokeStyle = Qt.rgba(root.gridColor.r, root.gridColor.g, root.gridColor.b, 0.32)
        ctx.lineWidth = 1
        ctx.beginPath()
        ctx.moveTo(Math.round(hp.x) + 0.5, padTop)
        ctx.lineTo(Math.round(hp.x) + 0.5, padTop + plotH)
        ctx.stroke()

        ctx.fillStyle = Qt.rgba(root.strokeColor.r, root.strokeColor.g, root.strokeColor.b, 0.28)
        ctx.beginPath()
        ctx.arc(hp.x, hp.y, 6, 0, Math.PI * 2)
        ctx.fill()

        ctx.fillStyle = root.strokeColor
        ctx.beginPath()
        ctx.arc(hp.x, hp.y, 3, 0, Math.PI * 2)
        ctx.fill()
        ctx.restore()
      } else {
        var lp = coords[coords.length - 1]
        ctx.save()
        ctx.fillStyle = Qt.rgba(root.strokeColor.r, root.strokeColor.g, root.strokeColor.b, 0.25)
        ctx.beginPath()
        ctx.arc(lp.x, lp.y, 5, 0, Math.PI * 2)
        ctx.fill()
        ctx.fillStyle = root.strokeColor
        ctx.beginPath()
        ctx.arc(lp.x, lp.y, 2.5, 0, Math.PI * 2)
        ctx.fill()
        ctx.restore()
      }
    }
  }

  MouseArea {
    id: hoverArea
    anchors.fill: parent
    hoverEnabled: true
    onPositionChanged: function(mouse) {
      var n = root.values ? root.values.length : 0
      if (n <= 1 || width <= 4) {
        root.hoveredIndex = -1
        return
      }
      var frac = Math.max(0, Math.min(1, (mouse.x - 2) / Math.max(1, width - 4)))
      root.hoveredIndex = Math.round(frac * (n - 1))
    }
    onExited: root.hoveredIndex = -1
  }
}
