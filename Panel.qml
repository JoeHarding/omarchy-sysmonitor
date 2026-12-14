import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Cracked System Monitor for the Omarchy bar:
// - Bar: live CPU/RAM/GPU micro-bars + thermal-tinted readout.
//   Left-click opens HUD, right-click/scroll cycles bar mode, middle-click opens btop.
// - Panel: interactive history sparkline, 3-up vital tiles, full thermal/fan/power
//   sensors, live storage & network I/O, per-core live equalizer, and top processes.
Panel {
  id: root
  moduleName: "jwh.sysmonitor"
  ipcTarget: "jwh.sysmonitor"

  readonly property string collectorPath: Qt.resolvedUrl("collect.sh").toString().replace(/^file:\/\//, "")

  // Persisted bar display mode ("meters" | "vitals" | "power" | "minimal")
  readonly property string barMode: {
    var m = String(setting("barMode", "meters"))
    return Model.BAR_MODES.indexOf(m) >= 0 ? m : "meters"
  }

  // Tell the bar's open-panel underline to span our full custom widget width.
  readonly property real openPanelIndicatorWidth: !button.vertical ? button.paintedWidth : 0

  // Telemetry state
  property var telemetry: Model.parseSample("", null)
  property var cpuHistory: []
  property var tempHistory: []
  property var gpuHistory: []
  property var memHistory: []
  property var powerHistory: []
  property bool hasSample: false

  // Panel UI state
  property string activeTab: "overview"       // "overview" | "cores" | "procs"
  property string chartMetric: "cpu"          // "cpu" | "temp" | "gpu" | "mem" | "power"
  property string procSort: "cpu"             // "cpu" | "mem"
  property bool paused: false
  property int armedKillPid: -1
  property string statusBanner: ""

  // Derived color helpers
  function levelColor(level) {
    if (level === "urgent") return Commons.Color.urgent
    if (level === "warning") return Commons.Color.warning
    return root.bar ? root.bar.foreground : Commons.Color.foreground
  }

  function tempTint(t, warnAt, critAt) {
    return levelColor(Model.tempLevel(t, warnAt, critAt))
  }

  function utilTint(p, warnAt, critAt) {
    return levelColor(Model.utilLevel(p, warnAt, critAt))
  }

  readonly property color barTempColor: {
    var tl = Model.tempLevel(telemetry.cpuTemp, 74, 88)
    var ul = Model.utilLevel(telemetry.cpuPct, 82, 94)
    if (tl === "urgent" || ul === "urgent") return Commons.Color.urgent
    if (tl === "warning" || ul === "warning") return Commons.Color.warning
    return root.bar ? root.bar.barForeground : Commons.Color.foreground
  }

  readonly property string barReadout: {
    var t = telemetry.cpuTemp > 0 ? (telemetry.cpuTemp + "°") : "—"
    if (barMode === "vitals") return t + " " + Math.round(telemetry.cpuPct) + "%"
    if (barMode === "power") return t + " " + (telemetry.gpuPowerW > 0 ? telemetry.gpuPowerW.toFixed(1) + "W" : "—")
    return t
  }

  readonly property string barTooltip: {
    var parts = []
    var cpuStr = "CPU " + (telemetry.cpuTemp > 0 ? telemetry.cpuTemp + "°C" : "—")
      + " (" + Math.round(telemetry.cpuPct) + "%"
      + (telemetry.cpuAvgKhz > 0 ? " · " + (telemetry.cpuAvgKhz / 1000000).toFixed(1) + "GHz" : "") + ")"
    parts.push(cpuStr)
    if (telemetry.gpuTemp > 0 || telemetry.gpuBusyPct > 0) {
      var gpuStr = "GPU " + (telemetry.gpuTemp > 0 ? telemetry.gpuTemp + "°C" : "—")
        + " (" + Math.round(telemetry.gpuBusyPct) + "%"
        + (telemetry.gpuPowerW > 0 ? " · " + telemetry.gpuPowerW.toFixed(1) + "W" : "") + ")"
      parts.push(gpuStr)
    }
    if (telemetry.memTotalKb > 0) {
      parts.push("RAM " + Model.formatGiB(telemetry.memUsedKb) + "/" + Model.formatGiB(telemetry.memTotalKb) + "G")
    }
    if (telemetry.fanRpm >= 0) {
      parts.push("Fan " + telemetry.fanRpm + " RPM")
    }
    return Model.safeTooltip(parts.join("  ·  "))
  }

  // Active sparkline configuration
  readonly property var activeSeries: {
    if (chartMetric === "temp") return tempHistory
    if (chartMetric === "gpu") return gpuHistory
    if (chartMetric === "mem") return memHistory
    if (chartMetric === "power") return powerHistory
    return cpuHistory
  }

  readonly property var activeSeriesStats: Model.seriesStats(activeSeries)

  readonly property string activeSeriesUnit: {
    if (chartMetric === "temp") return "°C"
    if (chartMetric === "power") return "W"
    return "%"
  }

  readonly property int activeSeriesDecimals: chartMetric === "power" ? 1 : 0

  readonly property real activeSeriesMax: {
    if (chartMetric === "temp") return 100
    if (chartMetric === "power") return 35
    return 100
  }

  readonly property real activeSeriesWarn: {
    if (chartMetric === "temp") return 75
    if (chartMetric === "power") return 25
    return 80
  }

  readonly property color activeSeriesColor: {
    var last = activeSeriesStats.last
    if (chartMetric === "temp") return tempTint(last, 74, 88) === (root.bar ? root.bar.foreground : Commons.Color.foreground) ? Commons.Color.accent : tempTint(last, 74, 88)
    if (chartMetric === "power") return last >= 25 ? Commons.Color.warning : Commons.Color.accent
    if (last >= 90) return Commons.Color.urgent
    if (last >= 75) return Commons.Color.warning
    return Commons.Color.accent
  }

  function formatMetricValue(val, metric) {
    var n = Number(val) || 0
    if (metric === "temp") return Math.round(n) + "°C"
    if (metric === "power") return n.toFixed(1) + "W"
    return Math.round(n) + "%"
  }

  function cycleBarMode(step) {
    var next = Model.nextBarMode(root.barMode, step === undefined ? 1 : step)
    root.settings = Object.assign({}, root.settings, { barMode: next })
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function") {
      root.bar.shell.updateEntryInline(root.moduleName, root.settings)
    }
    showBanner("Bar: " + Model.barModeLabel(next))
  }

  function launchBtop() {
    root.close()
    if (root.bar && typeof root.bar.run === "function") {
      root.bar.run("omarchy-launch-tui btop")
    } else {
      Quickshell.execDetached(["omarchy-launch-tui", "btop"])
    }
  }

  function showBanner(msg) {
    statusBanner = msg
    bannerTimer.restart()
  }

  function requestKillPid(pid, procName) {
    var safePid = parseInt(pid, 10)
    if (!isFinite(safePid) || safePid <= 1) return
    if (armedKillPid === safePid) {
      armedKillPid = -1
      killArmTimer.stop()
      killProc.command = ["kill", "-TERM", String(safePid)]
      killProc.running = true
      showBanner("Sent SIGTERM to " + String(procName || safePid).slice(0, 20))
    } else {
      armedKillPid = safePid
      killArmTimer.restart()
    }
  }

  function sampleNow(fullMode) {
    if (paused && hasSample) return
    if (sampleProc.running) return
    sampleProc.command = ["sh", root.collectorPath, fullMode ? "full" : "light"]
    sampleProc.running = true
  }

  onOpenedChanged: {
    if (opened) {
      armedKillPid = -1
      sampleNow(true)
    }
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Component.onCompleted: {
    // Take two quick initial samples 350ms apart so CPU% delta is populated immediately.
    sampleNow(false)
    warmupTimer.start()
  }

  Timer {
    id: warmupTimer
    interval: 350
    repeat: false
    onTriggered: root.sampleNow(root.opened)
  }

  Timer {
    id: pollTimer
    interval: root.opened ? 1500 : 2500
    running: !root.paused
    repeat: true
    onTriggered: root.sampleNow(root.opened)
  }

  Timer {
    id: killArmTimer
    interval: 4000
    repeat: false
    onTriggered: root.armedKillPid = -1
  }

  Timer {
    id: bannerTimer
    interval: 2200
    repeat: false
    onTriggered: root.statusBanner = ""
  }

  Process {
    id: sampleProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var hadPrev = root.hasSample
        var next = Model.parseSample(text, root.telemetry)
        root.telemetry = next
        root.hasSample = true
        // Wait for the second sample so CPU delta is real (not 0) before pushing first point
        if (hadPrev) {
          root.cpuHistory = Model.pushHistory(root.cpuHistory, next.cpuPct)
          root.tempHistory = Model.pushHistory(root.tempHistory, next.cpuTemp)
          root.gpuHistory = Model.pushHistory(root.gpuHistory, next.gpuBusyPct)
          root.memHistory = Model.pushHistory(root.memHistory, next.memPct)
          root.powerHistory = Model.pushHistory(root.powerHistory, next.gpuPowerW)
        }
      }
    }
  }

  Process {
    id: killProc
    onExited: {
      if (root.opened) root.sampleNow(true)
    }
  }

  // ==================== BAR WIDGET ====================
  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    labelVisible: false
    hasVisualContent: true
    horizontalMargin: 7
    fixedWidth: vertical ? -1 : Math.round(barContent.implicitWidth + scaledHorizontalMargin * 2)
    fixedHeight: vertical ? Math.round(barContent.implicitHeight + scaledVerticalPadding * 2) : -1
    tooltipText: root.barTooltip

    readonly property real paintedWidth: barContent.implicitWidth

    onPressed: function(mouseBtn) {
      if (mouseBtn === Qt.RightButton) root.cycleBarMode(1)
      else if (mouseBtn === Qt.MiddleButton) root.launchBtop()
      else root.toggle()
    }
    onWheelMoved: function(delta) {
      root.cycleBarMode(delta > 0 ? -1 : 1)
    }

    Row {
      id: barContent
      anchors.centerIn: parent
      spacing: Style.space(6)
      scale: button.pressScale

      // 3 crisp vertical micro-bars: CPU · RAM · GPU
      Row {
        visible: root.barMode !== "minimal" && !button.vertical
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2

        BarMicroMeter {
          value: root.telemetry.cpuPct / 100
          fillColor: root.utilTint(root.telemetry.cpuPct, 75, 90)
          trackColor: root.bar ? root.bar.barForeground : Commons.Color.foreground
        }
        BarMicroMeter {
          value: root.telemetry.memPct / 100
          fillColor: root.utilTint(root.telemetry.memPct, 80, 92)
          trackColor: root.bar ? root.bar.barForeground : Commons.Color.foreground
        }
        BarMicroMeter {
          value: root.telemetry.gpuBusyPct / 100
          fillColor: root.utilTint(root.telemetry.gpuBusyPct, 80, 92)
          trackColor: root.bar ? root.bar.barForeground : Commons.Color.foreground
        }
      }

      Text {
        id: barLabel
        textFormat: Text.PlainText
        anchors.verticalCenter: parent.verticalCenter
        text: root.barReadout
        color: root.barTempColor
        font.family: root.bar ? root.bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.caption
        font.bold: Model.tempLevel(root.telemetry.cpuTemp, 74, 88) !== "normal"
        renderType: Text.NativeRendering

        Behavior on color { ColorAnimation { duration: Style.duration(220) } }
      }
    }
  }

  component BarMicroMeter: Item {
    property real value: 0
    property color fillColor: Commons.Color.foreground
    property color trackColor: Commons.Color.foreground

    width: 2.5
    height: Math.max(10, Math.min(14, (root.bar ? root.bar.barSize : Style.bar.sizeHorizontal) - 12))

    Rectangle {
      anchors.fill: parent
      radius: width / 2
      color: Qt.rgba(trackColor.r, trackColor.g, trackColor.b, 0.18)
    }

    Rectangle {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      radius: width / 2
      height: Math.max(2, Math.round(parent.height * Math.max(0, Math.min(1, value))))
      color: fillColor
      opacity: 0.92

      Behavior on height {
        NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic }
      }
      Behavior on color { ColorAnimation { duration: Style.duration(220) } }
    }
  }

  // ==================== CRACKED HUD PANEL ====================
  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(420))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      implicitHeight: mainColumn.implicitHeight
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Keys.onPressed: function(event) {
        if (event.key === Qt.Key_1) {
          root.activeTab = "overview"
          event.accepted = true
        } else if (event.key === Qt.Key_2) {
          root.activeTab = "cores"
          event.accepted = true
        } else if (event.key === Qt.Key_3) {
          root.activeTab = "procs"
          event.accepted = true
        } else if (event.key === Qt.Key_P || event.key === Qt.Key_Space) {
          root.paused = !root.paused
          if (!root.paused) root.sampleNow(true)
          event.accepted = true
        } else if (event.key === Qt.Key_B) {
          root.launchBtop()
          event.accepted = true
        } else if (event.key === Qt.Key_M) {
          root.cycleBarMode(1)
          event.accepted = true
        } else if (event.key === Qt.Key_S && root.activeTab === "procs") {
          root.procSort = root.procSort === "cpu" ? "mem" : "cpu"
          event.accepted = true
        } else if (event.key === Qt.Key_Left || event.key === Qt.Key_H) {
          var tabs = ["overview", "cores", "procs"]
          var idxL = tabs.indexOf(root.activeTab)
          root.activeTab = tabs[(idxL + tabs.length - 1) % tabs.length]
          event.accepted = true
        } else if (event.key === Qt.Key_Right || event.key === Qt.Key_L) {
          var tabsR = ["overview", "cores", "procs"]
          var idxR = tabsR.indexOf(root.activeTab)
          root.activeTab = tabsR[(idxR + 1) % tabsR.length]
          event.accepted = true
        }
      }

      Column {
        id: mainColumn
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(12)

        // ---------- Hero Header ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroMetaCol.implicitHeight, heroActions.implicitHeight)

          Text {
            id: heroIcon
            textFormat: Text.PlainText
            text: "󰓅"
            color: root.paused ? Commons.Color.warning : root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.display
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            Behavior on color { ColorAnimation { duration: Style.duration(180) } }
          }

          Column {
            id: heroMetaCol
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.heroTitleInset(heroIcon.width)
            anchors.right: heroActions.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Row {
              width: parent.width
              spacing: Style.space(8)

              Text {
                textFormat: Text.PlainText
                text: "System Monitor"
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.title
                font.bold: true
              }

              BorderSurface {
                visible: root.paused || root.statusBanner !== ""
                anchors.verticalCenter: parent.verticalCenter
                implicitWidth: badgeTxt.implicitWidth + Style.space(8)
                implicitHeight: badgeTxt.implicitHeight + Style.space(2)
                radius: Style.cornerRadius
                color: Util.alpha(root.paused ? Commons.Color.warning : Commons.Color.accent, 0.14)
                borderSpec: Border.controlSpec("normal", root.paused ? Commons.Color.warning : Commons.Color.accent, Commons.Color.accent)

                Text {
                  id: badgeTxt
                  textFormat: Text.PlainText
                  anchors.centerIn: parent
                  text: root.statusBanner !== "" ? root.statusBanner : "PAUSED"
                  color: root.paused ? Commons.Color.warning : Commons.Color.accent
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
              }
            }

            Text {
              textFormat: Text.PlainText
              width: parent.width
              elide: Text.ElideRight
              text: {
                var bits = []
                if (root.telemetry.cpuModel) bits.push(root.telemetry.cpuModel)
                if (root.telemetry.uptimeSec > 0) bits.push("UP " + Model.formatUptime(root.telemetry.uptimeSec))
                if (root.telemetry.load1 !== "—") bits.push("LOAD " + root.telemetry.load1)
                return bits.join(" · ").toUpperCase()
              }
              color: Qt.darker(root.bar.foreground, 1.4)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 0.9
            }
          }

          Row {
            id: heroActions
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)

            PanelActionButton {
              iconText: root.paused ? "󰐊" : "󰏤"
              tooltipText: root.paused ? "Resume live updates (P)" : "Pause live updates (P)"
              foreground: root.paused ? Commons.Color.warning : root.bar.foreground
              fontFamily: root.bar.fontFamily
              bordered: true
              onClicked: {
                root.paused = !root.paused
                if (!root.paused) root.sampleNow(true)
              }
            }

            PanelActionButton {
              iconText: "󰕮"
              tooltipText: Model.safeTooltip("Bar mode: " + Model.barModeLabel(root.barMode) + " (M)")
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              bordered: true
              onClicked: root.cycleBarMode(1)
            }

            PanelActionButton {
              iconText: "󰆍"
              tooltipText: "Open btop (B)"
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              bordered: true
              onClicked: root.launchBtop()
            }
          }
        }

        // ---------- View Tabs ----------
        Row {
          width: parent.width
          spacing: Style.space(8)

          ButtonGroup {
            id: tabGroup
            focusable: false
            foreground: root.bar.foreground
            background: Commons.Color.popups.background
            accent: Commons.Color.accent
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.bodySmall
            value: root.activeTab
            options: [
              { value: "overview", label: "Overview" },
              { value: "cores", label: "Cores" },
              { value: "procs", label: "Procs" }
            ]
            onChanged: function(v) { root.activeTab = v }
          }

          Item {
            width: Math.max(0, parent.width - tabGroup.implicitWidth - tabHint.implicitWidth - parent.spacing * 2)
            height: 1
          }

          Text {
            id: tabHint
            textFormat: Text.PlainText
            anchors.verticalCenter: parent.verticalCenter
            text: root.telemetry.fanRpm > 0
              ? ("󰈐 " + root.telemetry.fanRpm + " RPM")
              : (root.telemetry.gpuPowerW > 0 ? (root.telemetry.gpuPowerW.toFixed(1) + "W") : "")
            color: Qt.darker(root.bar.foreground, 1.35)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }
        }

        // ==================== TAB 1: OVERVIEW ====================
        Column {
          visible: root.activeTab === "overview"
          width: parent.width
          spacing: Style.space(12)

          // ---------- Interactive Live Sparkline Card ----------
          BorderSurface {
            width: parent.width
            implicitHeight: sparkInner.implicitHeight + Style.space(18)
            radius: Style.cornerRadius
            color: Style.normalFillFor(root.bar.foreground, Commons.Color.accent)
            borderSpec: Border.controlSpec("normal", root.bar.foreground, Commons.Color.accent)

            Column {
              id: sparkInner
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.top: parent.top
              anchors.margins: Style.space(9)
              spacing: Style.space(6)

              // Metric chips + live/scrubbed reading
              Item {
                width: parent.width
                implicitHeight: Math.max(chipRow.implicitHeight, sparkReadout.implicitHeight)

                Row {
                  id: chipRow
                  anchors.left: parent.left
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(4)

                  MetricChip { idKey: "cpu"; label: "CPU" }
                  MetricChip { idKey: "temp"; label: "TEMP" }
                  MetricChip { idKey: "gpu"; label: "GPU" }
                  MetricChip { idKey: "mem"; label: "RAM" }
                  MetricChip { idKey: "power"; label: "PWR" }
                }

                Row {
                  id: sparkReadout
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(6)

                  Text {
                    textFormat: Text.PlainText
                    anchors.baseline: bigVal.baseline
                    text: sparkCanvas.hasHover
                      ? ("-" + Math.round((root.activeSeries.length - 1 - sparkCanvas.hoveredIndex) * 1.5) + "s")
                      : ("MAX " + root.formatMetricValue(root.activeSeriesStats.max, root.chartMetric))
                    color: Qt.darker(root.bar.foreground, 1.45)
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.caption
                  }

                  Text {
                    id: bigVal
                    textFormat: Text.PlainText
                    text: root.formatMetricValue(
                      sparkCanvas.hasHover ? sparkCanvas.hoveredValue : root.activeSeriesStats.last,
                      root.chartMetric
                    )
                    color: root.activeSeriesColor
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.subtitle
                    font.bold: true
                  }
                }
              }

              SparklineChart {
                id: sparkCanvas
                width: parent.width
                height: Style.space(74)
                values: root.activeSeries
                minValue: 0
                maxValue: root.activeSeriesMax
                autoScale: root.chartMetric === "power"
                strokeColor: root.activeSeriesColor
                gridColor: root.bar.foreground
                warningThreshold: root.activeSeriesWarn
                warningColor: Commons.Color.warning
                unit: root.activeSeriesUnit
                decimals: root.activeSeriesDecimals
              }
            }
          }

          // ---------- 3-Up Vital Telemetry Tiles ----------
          Row {
            width: parent.width
            spacing: Style.space(8)

            readonly property real tileW: Math.floor((width - spacing * 2) / 3)

            VitalTile {
              width: parent.tileW
              title: "CPU"
              value: Math.round(root.telemetry.cpuPct) + "%"
              fraction: root.telemetry.cpuPct / 100
              accentColor: root.utilTint(root.telemetry.cpuPct, 75, 90)
              selected: root.chartMetric === "cpu"
              subline: (root.telemetry.cpuTemp > 0 ? root.telemetry.cpuTemp + "°C" : "—")
                + (root.telemetry.cpuAvgKhz > 0 ? " · " + (root.telemetry.cpuAvgKhz / 1000000).toFixed(1) + "G" : "")
              onClicked: root.chartMetric = "cpu"
            }

            VitalTile {
              width: parent.tileW
              title: "GPU"
              value: Math.round(root.telemetry.gpuBusyPct) + "%"
              fraction: root.telemetry.gpuBusyPct / 100
              accentColor: root.utilTint(root.telemetry.gpuBusyPct, 80, 92)
              selected: root.chartMetric === "gpu"
              subline: (root.telemetry.gpuTemp > 0 ? root.telemetry.gpuTemp + "°C" : "—")
                + ((root.telemetry.vramTotalBytes + root.telemetry.gttTotalBytes) > 0
                  ? " · " + Model.formatBytesShort(root.telemetry.vramUsedBytes + root.telemetry.gttUsedBytes)
                  : (root.telemetry.gpuFreqMhz > 0 ? " · " + root.telemetry.gpuFreqMhz + "M" : ""))
              onClicked: root.chartMetric = "gpu"
            }

            VitalTile {
              width: parent.width - parent.tileW * 2 - parent.spacing * 2
              title: "RAM"
              value: Math.round(root.telemetry.memPct) + "%"
              fraction: root.telemetry.memPct / 100
              accentColor: root.utilTint(root.telemetry.memPct, 80, 92)
              selected: root.chartMetric === "mem"
              subline: root.telemetry.memTotalKb > 0
                ? (Model.formatGiB(root.telemetry.memUsedKb) + "/" + Model.formatGiB(root.telemetry.memTotalKb) + "G")
                : "—"
              onClicked: root.chartMetric = "mem"
            }
          }

          PanelSeparator { foreground: root.bar.foreground }

          // ---------- Thermals & Cooling Grid ----------
          Column {
            width: parent.width
            spacing: Style.space(8)

            PanelSectionHeader {
              text: "THERMALS & POWER"
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
            }

            Row {
              width: parent.width
              spacing: Style.space(18)

              Column {
                width: (parent.width - parent.spacing) / 2
                spacing: Style.spacing.labelGap

                SensorRow {
                  label: "CPU die"
                  value: root.telemetry.cpuTemp > 0 ? root.telemetry.cpuTemp + "°C" : "—"
                  valueColor: root.tempTint(root.telemetry.cpuTemp, 74, 88)
                  fraction: root.telemetry.cpuTemp / 100
                }
                SensorRow {
                  visible: root.telemetry.gpuTemp > 0
                  label: "GPU edge"
                  value: root.telemetry.gpuTemp + "°C"
                  valueColor: root.tempTint(root.telemetry.gpuTemp, 74, 88)
                  fraction: root.telemetry.gpuTemp / 100
                }
                SensorRow {
                  visible: root.telemetry.nvmeTemp > 0
                  label: "NVMe SSD"
                  value: root.telemetry.nvmeTemp + "°C"
                  valueColor: root.tempTint(root.telemetry.nvmeTemp, 62, 74)
                  fraction: root.telemetry.nvmeTemp / 85
                }
                SensorRow {
                  visible: root.telemetry.ramTemp > 0
                  label: "RAM DIMM"
                  value: root.telemetry.ramTemp + "°C"
                  valueColor: root.tempTint(root.telemetry.ramTemp, 58, 70)
                  fraction: root.telemetry.ramTemp / 85
                }
              }

              Column {
                width: (parent.width - parent.spacing) / 2
                spacing: Style.spacing.labelGap

                SensorRow {
                  visible: root.telemetry.wifiTemp > 0
                  label: "Wi-Fi"
                  value: root.telemetry.wifiTemp + "°C"
                  valueColor: root.tempTint(root.telemetry.wifiTemp, 65, 78)
                  fraction: root.telemetry.wifiTemp / 85
                }
                SensorRow {
                  visible: root.telemetry.fanRpm >= 0
                  label: "Fan"
                  value: root.telemetry.fanRpm > 0 ? (root.telemetry.fanRpm + " RPM") : "Silent"
                  valueColor: root.telemetry.fanRpm >= 4200 ? Commons.Color.warning : root.bar.foreground
                  fraction: Math.min(1, Math.max(0, root.telemetry.fanRpm / 5000))
                }
                SensorRow {
                  visible: root.telemetry.gpuPowerW > 0
                  label: "SoC power"
                  value: root.telemetry.gpuPowerW.toFixed(1) + " W"
                  valueColor: root.telemetry.gpuPowerW >= 25 ? Commons.Color.warning : root.bar.foreground
                  fraction: Math.min(1, root.telemetry.gpuPowerW / 35)
                }
                SensorRow {
                  visible: root.telemetry.gpuFreqMhz > 0
                  label: "GPU clock"
                  value: root.telemetry.gpuFreqMhz + " MHz"
                  valueColor: root.bar.foreground
                  fraction: Math.min(1, root.telemetry.gpuFreqMhz / 2000)
                }
              }
            }
          }

          PanelSeparator { foreground: root.bar.foreground }

          // ---------- Live Storage & Network I/O ----------
          Row {
            width: parent.width
            spacing: Style.space(18)

            // Storage column
            Column {
              width: (parent.width - parent.spacing) / 2
              spacing: Style.space(5)

              Row {
                width: parent.width
                Text {
                  textFormat: Text.PlainText
                  text: "STORAGE /"
                  color: Qt.darker(root.bar.foreground, 1.4)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
                Item { width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth); height: 1 }
                Text {
                  textFormat: Text.PlainText
                  text: root.telemetry.diskPctStr
                  color: root.utilTint(root.telemetry.diskPct, 82, 92)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
              }

              ProgressBarSlim {
                width: parent.width
                fraction: root.telemetry.diskPct / 100
                fillColor: root.utilTint(root.telemetry.diskPct, 82, 92)
              }

              Text {
                textFormat: Text.PlainText
                width: parent.width
                elide: Text.ElideRight
                text: root.telemetry.diskTotalKb > 0
                  ? (Model.formatGiB(root.telemetry.diskUsedKb) + " / " + Model.formatGiB(root.telemetry.diskTotalKb) + " GiB")
                  : "—"
                color: Qt.darker(root.bar.foreground, 1.35)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
              }

              Text {
                textFormat: Text.PlainText
                width: parent.width
                elide: Text.ElideRight
                text: "R " + Model.formatRate(root.telemetry.diskReadBps) + " · W " + Model.formatRate(root.telemetry.diskWriteBps)
                color: root.bar.foreground
                opacity: 0.85
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
              }
            }

            // Network column
            Column {
              width: (parent.width - parent.spacing) / 2
              spacing: Style.space(5)

              Row {
                width: parent.width
                Text {
                  textFormat: Text.PlainText
                  text: "NETWORK"
                  color: Qt.darker(root.bar.foreground, 1.4)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
                Item { width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth); height: 1 }
                Text {
                  textFormat: Text.PlainText
                  text: root.telemetry.netIface || "—"
                  color: Commons.Color.accent
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
              }

              // Downlink row
              Row {
                width: parent.width
                Text {
                  textFormat: Text.PlainText
                  text: "↓ Down"
                  color: Qt.darker(root.bar.foreground, 1.4)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                }
                Item { width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth); height: 1 }
                Text {
                  textFormat: Text.PlainText
                  text: Model.formatRate(root.telemetry.netRxBps)
                  color: root.telemetry.netRxBps > 512 * 1024 ? Commons.Color.accent : root.bar.foreground
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: root.telemetry.netRxBps > 512 * 1024
                }
              }

              // Uplink row
              Row {
                width: parent.width
                Text {
                  textFormat: Text.PlainText
                  text: "↑ Up"
                  color: Qt.darker(root.bar.foreground, 1.4)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                }
                Item { width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth); height: 1 }
                Text {
                  textFormat: Text.PlainText
                  text: Model.formatRate(root.telemetry.netTxBps)
                  color: root.bar.foreground
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }

              // Swap / Load summary
              Text {
                textFormat: Text.PlainText
                width: parent.width
                elide: Text.ElideRight
                text: root.telemetry.swapTotalKb > 0
                  ? ("Swap " + Model.formatRssKb(root.telemetry.swapUsedKb) + " / " + Model.formatRssKb(root.telemetry.swapTotalKb))
                  : ("Load " + root.telemetry.load1 + " " + root.telemetry.load5 + " " + root.telemetry.load15)
                color: Qt.darker(root.bar.foreground, 1.35)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
          }
        }

        // ==================== TAB 2: CORES & MEMORY ====================
        Column {
          visible: root.activeTab === "cores"
          width: parent.width
          spacing: Style.space(12)

          // Live frequency & governor stats
          Row {
            width: parent.width
            spacing: Style.space(18)

            Column {
              width: (parent.width - parent.spacing) / 2
              spacing: Style.spacing.labelGap
              InfoPair { label: "Avg clock"; value: Model.formatFreqGhz(root.telemetry.cpuAvgKhz) }
              InfoPair { label: "Peak clock"; value: Model.formatFreqGhz(root.telemetry.cpuMaxKhz) }
            }
            Column {
              width: (parent.width - parent.spacing) / 2
              spacing: Style.spacing.labelGap
              InfoPair { label: "Governor"; value: root.telemetry.cpuGov || "—" }
              InfoPair { label: "Load avg"; value: root.telemetry.load1 + " · " + root.telemetry.load5 + " · " + root.telemetry.load15 }
            }
          }

          // Live Per-Core Equalizer Bar Visualizer
          BorderSurface {
            width: parent.width
            implicitHeight: eqCol.implicitHeight + Style.space(18)
            radius: Style.cornerRadius
            color: Style.normalFillFor(root.bar.foreground, Commons.Color.accent)
            borderSpec: Border.controlSpec("normal", root.bar.foreground, Commons.Color.accent)

            Column {
              id: eqCol
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.top: parent.top
              anchors.margins: Style.space(9)
              spacing: Style.space(8)

              Row {
                width: parent.width
                Text {
                  textFormat: Text.PlainText
                  text: "PER-THREAD LOAD (" + root.telemetry.corePcts.length + ")"
                  color: Qt.darker(root.bar.foreground, 1.4)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
                Item { width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth); height: 1 }
                Text {
                  textFormat: Text.PlainText
                  text: Math.round(root.telemetry.cpuPct) + "% TOTAL"
                  color: root.utilTint(root.telemetry.cpuPct, 75, 90)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
              }

              Item {
                id: eqArea
                width: parent.width
                height: Style.space(84)

                Row {
                  anchors.fill: parent
                  spacing: Style.space(5)

                  Repeater {
                    model: root.telemetry.corePcts

                    Item {
                      required property real modelData
                      required property int index

                      readonly property int count: Math.max(1, root.telemetry.corePcts.length)
                      width: Math.max(8, (eqArea.width - (count - 1) * Style.space(5)) / count)
                      height: eqArea.height

                      readonly property real pct: Math.max(0, Math.min(100, modelData))
                      readonly property color barCol: pct >= 88 ? Commons.Color.urgent
                        : (pct >= 68 ? Commons.Color.warning : Commons.Color.accent)

                      // Track + bar
                      Item {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.bottom: coreIdxText.top
                        anchors.bottomMargin: Style.space(4)

                        Rectangle {
                          anchors.fill: parent
                          radius: 2
                          color: Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.1)
                        }

                        Rectangle {
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.bottom: parent.bottom
                          height: Math.max(2, Math.round(parent.height * (pct / 100)))
                          radius: 2
                          color: barCol
                          opacity: 0.45 + 0.55 * (pct / 100)

                          Behavior on height {
                            NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic }
                          }
                          Behavior on color { ColorAnimation { duration: Style.duration(220) } }
                        }
                      }

                      Text {
                        id: coreIdxText
                        textFormat: Text.PlainText
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.bottom: parent.bottom
                        text: String(index)
                        color: Qt.darker(root.bar.foreground, 1.45)
                        font.family: root.bar.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                    }
                  }
                }
              }
            }
          }

          // Compact 2-column numeric per-thread breakdown
          Grid {
            width: parent.width
            columns: 3
            columnSpacing: Style.space(12)
            rowSpacing: Style.space(4)

            Repeater {
              model: root.telemetry.corePcts

              Row {
                required property real modelData
                required property int index
                width: (parent.width - parent.columnSpacing * 2) / 3

                Text {
                  textFormat: Text.PlainText
                  text: "C" + (index < 10 ? "0" + index : index)
                  color: Qt.darker(root.bar.foreground, 1.45)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                }
                Item { width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth); height: 1 }
                Text {
                  textFormat: Text.PlainText
                  text: Math.round(modelData) + "%"
                  color: root.utilTint(modelData, 70, 88)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: modelData >= 50
                }
              }
            }
          }

          PanelSeparator { foreground: root.bar.foreground }

          // Memory breakdown (Used + Cached + Swap)
          Column {
            width: parent.width
            spacing: Style.space(6)

            Row {
              width: parent.width
              PanelSectionHeader {
                text: "MEMORY & SWAP"
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
              }
              Item { width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth); height: 1 }
              Text {
                textFormat: Text.PlainText
                anchors.verticalCenter: parent.verticalCenter
                text: Model.formatGiB(root.telemetry.memUsedKb) + " / " + Model.formatGiB(root.telemetry.memTotalKb) + " GiB"
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }
            }

            // Stacked RAM bar (Used + Cached)
            Rectangle {
              width: parent.width
              height: Style.space(7)
              radius: height / 2
              color: Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.12)
              clip: true

              readonly property real usedFrac: root.telemetry.memTotalKb > 0
                ? Math.min(1, root.telemetry.memUsedKb / root.telemetry.memTotalKb) : 0
              readonly property real cachedFrac: root.telemetry.memTotalKb > 0
                ? Math.min(1 - usedFrac, root.telemetry.memCachedKb / root.telemetry.memTotalKb) : 0

              Rectangle {
                id: memUsedSeg
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: Math.round(parent.width * parent.usedFrac)
                color: root.utilTint(root.telemetry.memPct, 80, 92)
                Behavior on width { NumberAnimation { duration: Style.duration(240); easing.type: Easing.OutCubic } }
              }

              Rectangle {
                anchors.left: memUsedSeg.right
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: Math.round(parent.width * parent.cachedFrac)
                color: Commons.Color.accent
                opacity: 0.35
                Behavior on width { NumberAnimation { duration: Style.duration(240); easing.type: Easing.OutCubic } }
              }
            }

            Row {
              width: parent.width
              spacing: Style.space(18)

              Column {
                width: (parent.width - parent.spacing) / 2
                spacing: Style.spacing.labelGap
                InfoPair { label: "Cached"; value: Model.formatGiB(root.telemetry.memCachedKb) + " GiB" }
                InfoPair { label: "Available"; value: Model.formatGiB(root.telemetry.memAvailKb) + " GiB" }
                InfoPair {
                  label: "Swap"
                  value: root.telemetry.swapTotalKb > 0
                    ? (Model.formatRssKb(root.telemetry.swapUsedKb) + " / " + Model.formatRssKb(root.telemetry.swapTotalKb))
                    : "None"
                }
              }
              Column {
                width: (parent.width - parent.spacing) / 2
                spacing: Style.spacing.labelGap
                InfoPair {
                  label: "VRAM"
                  value: root.telemetry.vramTotalBytes > 0
                    ? (Model.formatBytesShort(root.telemetry.vramUsedBytes) + " / " + Model.formatBytesShort(root.telemetry.vramTotalBytes))
                    : "—"
                }
                InfoPair {
                  visible: root.telemetry.gttTotalBytes > 0
                  label: "GTT"
                  value: Model.formatBytesShort(root.telemetry.gttUsedBytes) + " / " + Model.formatBytesShort(root.telemetry.gttTotalBytes)
                }
                InfoPair {
                  visible: root.telemetry.vramTotalBytes > 0 && root.telemetry.gttTotalBytes > 0
                  label: "GPU mem"
                  value: Model.formatBytesShort(root.telemetry.vramUsedBytes + root.telemetry.gttUsedBytes)
                    + " / " + Model.formatBytesShort(root.telemetry.vramTotalBytes + root.telemetry.gttTotalBytes)
                }
              }
            }
          }
        }

        // ==================== TAB 3: TOP PROCESSES ====================
        Column {
          visible: root.activeTab === "procs"
          width: parent.width
          spacing: Style.space(8)

          Row {
            width: parent.width
            spacing: Style.space(8)

            PanelSectionHeader {
              anchors.verticalCenter: parent.verticalCenter
              text: "TOP PROCESSES"
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
            }

            Item {
              width: Math.max(0, parent.width - parent.children[0].implicitWidth - sortGroup.implicitWidth - parent.spacing * 2)
              height: 1
            }

            ButtonGroup {
              id: sortGroup
              focusable: false
              foreground: root.bar.foreground
              background: Commons.Color.popups.background
              accent: Commons.Color.accent
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.caption
              value: root.procSort
              options: [
                { value: "cpu", label: "CPU" },
                { value: "mem", label: "MEM" }
              ]
              onChanged: function(v) { root.procSort = v }
            }
          }

          Column {
            width: parent.width
            spacing: Style.space(4)

            Repeater {
              model: root.procSort === "mem" ? root.telemetry.procsMem : root.telemetry.procsCpu

              BorderSurface {
                id: procRow
                required property var modelData
                required property int index

                readonly property bool isArmed: root.armedKillPid === modelData.pid
                readonly property real barFrac: root.procSort === "mem"
                  ? Math.min(1, modelData.mem / 40)
                  : Math.min(1, modelData.cpu / 100)

                width: parent.width
                implicitHeight: Style.space(30)
                radius: Style.cornerRadius
                color: procMouse.containsMouse || isArmed
                  ? Style.hoverFillFor(isArmed ? Commons.Color.urgent : root.bar.foreground, Commons.Color.accent)
                  : Style.normalFillFor(root.bar.foreground, Commons.Color.accent)
                borderSpec: isArmed
                  ? Border.controlSpec("hover-cursor", Commons.Color.urgent, Commons.Color.urgent)
                  : Border.controlSpec("normal", root.bar.foreground, Commons.Color.accent)

                Behavior on color { ColorAnimation { duration: Style.duration(100) } }

                // Subtle utilization progress strip along bottom edge
                Rectangle {
                  anchors.left: parent.left
                  anchors.bottom: parent.bottom
                  height: 2
                  width: Math.round(parent.width * procRow.barFrac)
                  color: root.procSort === "mem"
                    ? root.utilTint(modelData.mem * 2.5, 60, 85)
                    : root.utilTint(modelData.cpu, 65, 95)
                  opacity: 0.7

                  Behavior on width { NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic } }
                }

                MouseArea {
                  id: procMouse
                  anchors.fill: parent
                  hoverEnabled: true
                }

                Row {
                  anchors.fill: parent
                  anchors.leftMargin: Style.space(8)
                  anchors.rightMargin: Style.space(6)
                  spacing: Style.space(6)

                  // Process name
                  Text {
                    textFormat: Text.PlainText
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(60, parent.width - pidCol.width - rssCol.width - cpuCol.width - killBtn.width - parent.spacing * 4)
                    elide: Text.ElideRight
                    text: modelData.name
                    color: root.bar.foreground
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.bold: index === 0
                  }

                  // PID
                  Text {
                    id: pidCol
                    textFormat: Text.PlainText
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(44)
                    horizontalAlignment: Text.AlignRight
                    text: String(modelData.pid)
                    color: Qt.darker(root.bar.foreground, 1.55)
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.caption
                  }

                  // RSS Memory
                  Text {
                    id: rssCol
                    textFormat: Text.PlainText
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(44)
                    horizontalAlignment: Text.AlignRight
                    text: Model.formatRssKb(modelData.rssKb)
                    color: root.procSort === "mem" ? Commons.Color.accent : Qt.darker(root.bar.foreground, 1.25)
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: root.procSort === "mem"
                  }

                  // CPU %
                  Text {
                    id: cpuCol
                    textFormat: Text.PlainText
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(44)
                    horizontalAlignment: Text.AlignRight
                    text: modelData.cpu.toFixed(1) + "%"
                    color: root.procSort === "cpu"
                      ? root.utilTint(modelData.cpu, 50, 90)
                      : Qt.darker(root.bar.foreground, 1.25)
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: root.procSort === "cpu"
                  }

                  // Safe 2-click SIGTERM button
                  PanelActionButton {
                    id: killBtn
                    anchors.verticalCenter: parent.verticalCenter
                    size: Style.space(20)
                    fontSize: Style.font.caption
                    iconText: procRow.isArmed ? "!" : "󰅖"
                    tooltipText: procRow.isArmed
                      ? Model.safeTooltip("Click again to SIGTERM PID " + modelData.pid)
                      : Model.safeTooltip("Terminate " + modelData.name + " (click twice)")
                    foreground: procRow.isArmed ? Commons.Color.urgent : Qt.darker(root.bar.foreground, 1.4)
                    hoverColor: Commons.Color.urgent
                    fontFamily: root.bar.fontFamily
                    onClicked: root.requestKillPid(modelData.pid, modelData.name)
                  }
                }
              }
            }
          }

          Text {
            textFormat: Text.PlainText
            width: parent.width
            text: root.armedKillPid > 0
              ? ("Click ! again to send SIGTERM to PID " + root.armedKillPid)
              : "1/2/3 tabs · S sort · P pause · B open btop"
            color: root.armedKillPid > 0 ? Commons.Color.urgent : Qt.darker(root.bar.foreground, 1.5)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }
    }
  }

  // ==================== REUSABLE SUBCOMPONENTS ====================
  component MetricChip: BorderSurface {
    property string idKey: ""
    property string label: ""
    readonly property bool activeChip: root.chartMetric === idKey

    implicitWidth: chipTxt.implicitWidth + Style.space(10)
    implicitHeight: chipTxt.implicitHeight + Style.space(4)
    radius: Style.cornerRadius
    color: activeChip
      ? Style.selectedFillFor(root.bar.foreground, Commons.Color.accent)
      : (chipMouse.containsMouse ? Style.hoverFillFor(root.bar.foreground, Commons.Color.accent) : "transparent")
    borderSpec: activeChip
      ? Border.controlSpec("selected", root.bar.foreground, Commons.Color.accent)
      : Border.none()

    Behavior on color { ColorAnimation { duration: Style.duration(120) } }

    Text {
      id: chipTxt
      textFormat: Text.PlainText
      anchors.centerIn: parent
      text: label
      color: activeChip ? Commons.Color.accent : Qt.darker(root.bar.foreground, 1.35)
      font.family: root.bar.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: activeChip
    }

    MouseArea {
      id: chipMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: root.chartMetric = idKey
    }
  }

  component VitalTile: BorderSurface {
    property string title: ""
    property string value: "—"
    property real fraction: 0
    property color accentColor: Commons.Color.foreground
    property string subline: ""
    property bool selected: false
    signal clicked()

    implicitHeight: tileCol.implicitHeight + Style.space(16)
    radius: Style.cornerRadius
    color: selected
      ? Style.selectedFillFor(root.bar.foreground, Commons.Color.accent)
      : (tileMouse.containsMouse
        ? Style.hoverFillFor(root.bar.foreground, Commons.Color.accent)
        : Style.normalFillFor(root.bar.foreground, Commons.Color.accent))
    borderSpec: selected
      ? Border.controlSpec("selected", root.bar.foreground, Commons.Color.accent)
      : Border.controlSpec("normal", root.bar.foreground, Commons.Color.accent)

    Behavior on color { ColorAnimation { duration: Style.duration(140) } }

    Column {
      id: tileCol
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: Style.space(8)
      spacing: Style.space(5)

      Row {
        width: parent.width
        Text {
          textFormat: Text.PlainText
          anchors.baseline: valTxt.baseline
          text: title
          color: Qt.darker(root.bar.foreground, 1.4)
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
        }
        Item { width: Math.max(0, parent.width - parent.children[0].implicitWidth - valTxt.implicitWidth); height: 1 }
        Text {
          id: valTxt
          textFormat: Text.PlainText
          text: value
          color: accentColor
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.heading
          font.bold: true
          Behavior on color { ColorAnimation { duration: Style.duration(200) } }
        }
      }

      ProgressBarSlim {
        width: parent.width
        fraction: parent.parent.fraction
        fillColor: parent.parent.accentColor
      }

      Text {
        textFormat: Text.PlainText
        width: parent.width
        elide: Text.ElideRight
        text: subline
        color: Qt.darker(root.bar.foreground, 1.35)
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    MouseArea {
      id: tileMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: parent.clicked()
    }
  }

  component ProgressBarSlim: Rectangle {
    property real fraction: 0
    property color fillColor: Commons.Color.accent

    height: Style.space(4)
    radius: height / 2
    color: Qt.rgba(root.bar.foreground.r, root.bar.foreground.g, root.bar.foreground.b, 0.14)
    clip: true

    Rectangle {
      anchors.left: parent.left
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      radius: parent.radius
      width: Math.max(fraction > 0.01 ? parent.height : 0, Math.round(parent.width * Math.max(0, Math.min(1, fraction))))
      color: fillColor

      Behavior on width { NumberAnimation { duration: Style.duration(240); easing.type: Easing.OutCubic } }
      Behavior on color { ColorAnimation { duration: Style.duration(200) } }
    }
  }

  component SensorRow: Column {
    property string label: ""
    property string value: "—"
    property color valueColor: root.bar.foreground
    property real fraction: 0

    width: parent.width
    spacing: Style.space(2)

    Row {
      width: parent.width
      Text {
        textFormat: Text.PlainText
        text: label
        color: Qt.darker(root.bar.foreground, 1.35)
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      Item { width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth); height: 1 }
      Text {
        textFormat: Text.PlainText
        text: value
        color: valueColor
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: valueColor !== root.bar.foreground
        Behavior on color { ColorAnimation { duration: Style.duration(200) } }
      }
    }

    ProgressBarSlim {
      width: parent.width
      height: Style.space(2)
      fraction: parent.fraction
      fillColor: parent.valueColor
    }
  }

  component InfoPair: Row {
    property string label: ""
    property string value: ""

    width: parent.width
    spacing: Style.space(8)

    Text {
      textFormat: Text.PlainText
      text: label
      color: Qt.darker(root.bar.foreground, 1.35)
      font.family: root.bar.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
    Item { width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth - parent.spacing * 2); height: 1 }
    Text {
      textFormat: Text.PlainText
      text: value
      color: root.bar.foreground
      font.family: root.bar.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }
}
