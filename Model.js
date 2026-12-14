.pragma library

var HISTORY_LIMIT = 60
var BAR_MODES = ["meters", "vitals", "power", "minimal"]

// Neutralize HTML/markup characters before handing dynamic strings to shared
// Omarchy components whose internal Text.textFormat we don't control.
function safeTooltip(raw) {
  return String(raw === undefined || raw === null ? "" : raw)
    .replace(/&/g, "")
    .replace(/</g, "")
    .replace(/>/g, "")
    .replace(/[\r\n\t]+/g, " ")
    .replace(/\s{2,}/g, " ")
    .trim()
}

function clamp(v, lo, hi) {
  var n = Number(v)
  if (!isFinite(n)) return lo
  return Math.max(lo, Math.min(hi, n))
}

function pushHistory(arr, value, maxLen) {
  var limit = maxLen || HISTORY_LIMIT
  var next = Array.isArray(arr) ? arr.slice() : []
  var n = Number(value)
  next.push(isFinite(n) ? n : 0)
  if (next.length > limit) next = next.slice(next.length - limit)
  return next
}

function seriesStats(arr) {
  if (!Array.isArray(arr) || arr.length === 0) return { min: 0, max: 0, avg: 0, last: 0 }
  var lo = Infinity
  var hi = -Infinity
  var sum = 0
  for (var i = 0; i < arr.length; i++) {
    var v = Number(arr[i]) || 0
    if (v < lo) lo = v
    if (v > hi) hi = v
    sum += v
  }
  return {
    min: lo,
    max: hi,
    avg: sum / arr.length,
    last: Number(arr[arr.length - 1]) || 0
  }
}

function nextBarMode(current, step) {
  var idx = BAR_MODES.indexOf(current)
  if (idx < 0) idx = 0
  var delta = step === undefined ? 1 : step
  var next = ((idx + delta) % BAR_MODES.length + BAR_MODES.length) % BAR_MODES.length
  return BAR_MODES[next]
}

function barModeLabel(mode) {
  switch (mode) {
    case "meters": return "Meters + Temp"
    case "vitals": return "Temp + CPU"
    case "power": return "Temp + Watts"
    case "minimal": return "Temp Only"
    default: return "Meters + Temp"
  }
}

function shortCpuModel(raw) {
  var s = safeTooltip(raw)
  if (!s) return ""
  s = s.replace(/\s+with\s+Radeon.*$/i, "")
    .replace(/\s+w\/\s+Radeon.*$/i, "")
    .replace(/\s+\d+-Core\s+Processor$/i, "")
    .replace(/\(R\)|\(TM\)|CPU\s*@.*$/gi, "")
    .replace(/^AMD\s+/i, "")
    .replace(/^Intel\s+/i, "")
    .replace(/\s{2,}/g, " ")
    .trim()
  return s.length > 26 ? s.slice(0, 26) : s
}

function formatUptime(seconds) {
  var s = Math.floor(Number(seconds) || 0)
  if (s <= 0) return "—"
  var d = Math.floor(s / 86400)
  var h = Math.floor((s % 86400) / 3600)
  var m = Math.floor((s % 3600) / 60)
  if (d > 0) return d + "d " + h + "h"
  if (h > 0) return h + "h " + m + "m"
  return m + "m"
}

function formatGiB(kb) {
  var n = Number(kb) || 0
  if (n <= 0) return "0.0"
  return (n / (1024 * 1024)).toFixed(1)
}

function formatBytesShort(bytes) {
  var b = Math.max(0, Number(bytes) || 0)
  if (b >= 1024 * 1024 * 1024) return (b / (1024 * 1024 * 1024)).toFixed(1) + "G"
  if (b >= 1024 * 1024) return (b / (1024 * 1024)).toFixed(0) + "M"
  if (b >= 1024) return (b / 1024).toFixed(0) + "K"
  return Math.round(b) + "B"
}

function formatRate(bytesPerSec) {
  var b = Math.max(0, Number(bytesPerSec) || 0)
  if (b >= 1024 * 1024 * 1024) return (b / (1024 * 1024 * 1024)).toFixed(1) + " GB/s"
  if (b >= 10 * 1024 * 1024) return (b / (1024 * 1024)).toFixed(1) + " MB/s"
  if (b >= 1024 * 1024) return (b / (1024 * 1024)).toFixed(2) + " MB/s"
  if (b >= 1024) return (b / 1024).toFixed(0) + " KB/s"
  return Math.round(b) + " B/s"
}

function formatRssKb(kb) {
  var n = Math.max(0, Number(kb) || 0)
  if (n >= 1024 * 1024) return (n / (1024 * 1024)).toFixed(1) + "G"
  if (n >= 1024) return Math.round(n / 1024) + "M"
  return Math.round(n) + "K"
}

function formatFreqGhz(khz) {
  var n = Number(khz) || 0
  if (n <= 0) return "—"
  return (n / 1000000).toFixed(2) + " GHz"
}

// Returns "urgent", "warning", or "normal"
function tempLevel(tempC, warnAt, critAt) {
  var t = Number(tempC)
  if (!isFinite(t) || t <= 0) return "normal"
  if (t >= (critAt || 88)) return "urgent"
  if (t >= (warnAt || 74)) return "warning"
  return "normal"
}

function utilLevel(pct, warnAt, critAt) {
  var p = Number(pct)
  if (!isFinite(p) || p <= 0) return "normal"
  if (p >= (critAt || 90)) return "urgent"
  if (p >= (warnAt || 75)) return "warning"
  return "normal"
}

function parseSample(rawText, prevState) {
  var prev = prevState || {}
  var lines = String(rawText || "").split("\n")

  var out = {
    uptimeSec: prev.uptimeSec || 0,
    cpuTot: null,
    cpuPct: prev.cpuPct || 0,
    coresRaw: {},
    corePcts: prev.corePcts ? prev.corePcts.slice() : [],
    cpuModel: prev.cpuModel || "",
    cpuAvgKhz: prev.cpuAvgKhz || 0,
    cpuMaxKhz: prev.cpuMaxKhz || 0,
    cpuGov: prev.cpuGov || "",
    memTotalKb: prev.memTotalKb || 0,
    memAvailKb: prev.memAvailKb || 0,
    memUsedKb: prev.memUsedKb || 0,
    memCachedKb: prev.memCachedKb || 0,
    memPct: prev.memPct || 0,
    swapTotalKb: prev.swapTotalKb || 0,
    swapUsedKb: prev.swapUsedKb || 0,
    swapPct: prev.swapPct || 0,
    cpuTemp: prev.cpuTemp || 0,
    gpuTemp: prev.gpuTemp || 0,
    nvmeTemp: prev.nvmeTemp || 0,
    ramTemp: prev.ramTemp || 0,
    wifiTemp: prev.wifiTemp || 0,
    fanRpm: prev.fanRpm !== undefined ? prev.fanRpm : -1,
    gpuPowerW: prev.gpuPowerW || 0,
    gpuFreqMhz: prev.gpuFreqMhz || 0,
    gpuBusyPct: prev.gpuBusyPct || 0,
    vramUsedBytes: prev.vramUsedBytes || 0,
    vramTotalBytes: prev.vramTotalBytes || 0,
    gttUsedBytes: prev.gttUsedBytes || 0,
    gttTotalBytes: prev.gttTotalBytes || 0,
    load1: prev.load1 || "—",
    load5: prev.load5 || "—",
    load15: prev.load15 || "—",
    procCount: prev.procCount || "",
    diskPctStr: prev.diskPctStr || "—",
    diskPct: prev.diskPct || 0,
    diskUsedKb: prev.diskUsedKb || 0,
    diskTotalKb: prev.diskTotalKb || 0,
    diskReadBps: prev.diskReadBps || 0,
    diskWriteBps: prev.diskWriteBps || 0,
    diskRaw: prev.diskRaw || null,
    netIface: prev.netIface || "",
    netRxBps: prev.netRxBps || 0,
    netTxBps: prev.netTxBps || 0,
    netRaw: prev.netRaw || null,
    procsCpu: prev.procsCpu || [],
    procsMem: prev.procsMem || [],
    hasFullSample: false
  }

  var parsedProcsCpu = []
  var parsedProcsMem = []
  var parsedDiskRaw = null
  var parsedNetRaw = null
  var coreList = []

  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (!line) continue
    var p = line.split("\t")
    var tag = p[0]

    if (tag === "uptime" && p.length >= 2) {
      var up = parseFloat(p[1])
      if (isFinite(up) && up > 0) out.uptimeSec = up
    } else if (tag === "cpu_tot" && p.length >= 3) {
      out.cpuTot = { idle: parseFloat(p[1]) || 0, total: parseFloat(p[2]) || 0 }
    } else if (tag === "cpu_core" && p.length >= 4) {
      var idx = parseInt(p[1], 10)
      if (isFinite(idx) && idx >= 0 && idx < 256) {
        out.coresRaw[idx] = { idle: parseFloat(p[2]) || 0, total: parseFloat(p[3]) || 0 }
        coreList.push(idx)
        out.hasFullSample = true
      }
    } else if (tag === "cpu_model" && p.length >= 2) {
      out.cpuModel = shortCpuModel(p[1])
    } else if (tag === "cpu_freq" && p.length >= 3) {
      out.cpuAvgKhz = parseFloat(p[1]) || 0
      out.cpuMaxKhz = parseFloat(p[2]) || 0
    } else if (tag === "cpu_gov" && p.length >= 2) {
      out.cpuGov = safeTooltip(p[1])
    } else if (tag === "mem" && p.length >= 6) {
      var mt = parseFloat(p[1]) || 0
      var ma = parseFloat(p[2]) || 0
      var mc = parseFloat(p[3]) || 0
      var st = parseFloat(p[4]) || 0
      var sf = parseFloat(p[5]) || 0
      if (mt > 0) {
        out.memTotalKb = mt
        out.memAvailKb = ma
        out.memUsedKb = Math.max(0, mt - ma)
        out.memCachedKb = mc
        out.memPct = clamp((out.memUsedKb / mt) * 100, 0, 100)
      }
      out.swapTotalKb = st
      out.swapUsedKb = Math.max(0, st - sf)
      out.swapPct = st > 0 ? clamp((out.swapUsedKb / st) * 100, 0, 100) : 0
    } else if (tag === "load" && p.length >= 5) {
      out.load1 = p[1]
      out.load5 = p[2]
      out.load15 = p[3]
      out.procCount = p[4]
    } else if (tag === "hw" && p.length >= 3) {
      var k = p[1]
      var v = parseFloat(p[2])
      if (!isFinite(v)) continue
      if (k === "cpu_temp") out.cpuTemp = Math.round(v / 1000)
      else if (k === "gpu_temp") out.gpuTemp = Math.round(v / 1000)
      else if (k === "nvme_temp") out.nvmeTemp = Math.round(v / 1000)
      else if (k === "ram_temp") out.ramTemp = Math.round(v / 1000)
      else if (k === "wifi_temp") out.wifiTemp = Math.round(v / 1000)
      else if (k === "fan_rpm") out.fanRpm = Math.round(v)
      else if (k === "gpu_power") out.gpuPowerW = v / 1000000
      else if (k === "gpu_freq") out.gpuFreqMhz = Math.round(v / 1000000)
    } else if (tag === "gpu" && p.length >= 4) {
      out.gpuBusyPct = clamp(parseFloat(p[1]) || 0, 0, 100)
      out.vramUsedBytes = Math.max(0, parseFloat(p[2]) || 0)
      out.vramTotalBytes = Math.max(0, parseFloat(p[3]) || 0)
      if (p.length >= 6) {
        out.gttUsedBytes = Math.max(0, parseFloat(p[4]) || 0)
        out.gttTotalBytes = Math.max(0, parseFloat(p[5]) || 0)
      }
    } else if (tag === "disk_df" && p.length >= 4) {
      out.diskPctStr = safeTooltip(p[1])
      out.diskPct = clamp(parseFloat(String(p[1]).replace("%", "")) || 0, 0, 100)
      out.diskUsedKb = parseFloat(p[2]) || 0
      out.diskTotalKb = parseFloat(p[3]) || 0
      out.hasFullSample = true
    } else if (tag === "disk_io" && p.length >= 3) {
      parsedDiskRaw = { rSec: parseFloat(p[1]) || 0, wSec: parseFloat(p[2]) || 0 }
      out.hasFullSample = true
    } else if (tag === "net" && p.length >= 4) {
      parsedNetRaw = { iface: safeTooltip(p[1]), rx: parseFloat(p[2]) || 0, tx: parseFloat(p[3]) || 0 }
      out.netIface = parsedNetRaw.iface
      out.hasFullSample = true
    } else if (tag === "proc_cpu" && p.length >= 6) {
      var pidC = parseInt(p[1], 10)
      if (isFinite(pidC) && pidC > 0) {
        parsedProcsCpu.push({
          pid: pidC,
          cpu: clamp(parseFloat(p[2]) || 0, 0, 1600),
          mem: clamp(parseFloat(p[3]) || 0, 0, 100),
          rssKb: Math.max(0, parseFloat(p[4]) || 0),
          name: String(p.slice(5).join(" ")).slice(0, 32)
        })
      }
      out.hasFullSample = true
    } else if (tag === "proc_mem" && p.length >= 6) {
      var pidM = parseInt(p[1], 10)
      if (isFinite(pidM) && pidM > 0) {
        parsedProcsMem.push({
          pid: pidM,
          cpu: clamp(parseFloat(p[2]) || 0, 0, 1600),
          mem: clamp(parseFloat(p[3]) || 0, 0, 100),
          rssKb: Math.max(0, parseFloat(p[4]) || 0),
          name: String(p.slice(5).join(" ")).slice(0, 32)
        })
      }
      out.hasFullSample = true
    }
  }

  // Delta time in seconds (monotonic via /proc/uptime)
  var dt = (prev.uptimeSec > 0 && out.uptimeSec > prev.uptimeSec)
    ? (out.uptimeSec - prev.uptimeSec)
    : 0

  // Total CPU %
  if (out.cpuTot && prev.cpuTot) {
    var dTotal = out.cpuTot.total - prev.cpuTot.total
    var dIdle = out.cpuTot.idle - prev.cpuTot.idle
    if (dTotal > 0) {
      out.cpuPct = clamp(((dTotal - dIdle) / dTotal) * 100, 0, 100)
    }
  } else if (!out.cpuTot) {
    out.cpuTot = prev.cpuTot || null
  }

  // Per-core CPU %
  if (coreList.length > 0) {
    coreList.sort(function(a, b) { return a - b })
    var nextCores = []
    var prevCores = prev.coresRaw || {}
    for (var c = 0; c < coreList.length; c++) {
      var ci = coreList[c]
      var curC = out.coresRaw[ci]
      var oldC = prevCores[ci]
      var pct = prev.corePcts && prev.corePcts[c] !== undefined ? prev.corePcts[c] : out.cpuPct
      if (curC && oldC) {
        var dtC = curC.total - oldC.total
        var diC = curC.idle - oldC.idle
        if (dtC > 0) pct = clamp(((dtC - diC) / dtC) * 100, 0, 100)
      }
      nextCores.push(pct)
    }
    out.corePcts = nextCores
  } else {
    out.coresRaw = prev.coresRaw || {}
  }

  // Disk I/O bytes/sec (512-byte sectors)
  if (parsedDiskRaw) {
    if (prev.diskRaw && dt > 0.1) {
      var dr = Math.max(0, parsedDiskRaw.rSec - prev.diskRaw.rSec)
      var dw = Math.max(0, parsedDiskRaw.wSec - prev.diskRaw.wSec)
      out.diskReadBps = (dr * 512) / dt
      out.diskWriteBps = (dw * 512) / dt
    }
    out.diskRaw = parsedDiskRaw
  }

  // Network RX/TX bytes/sec
  if (parsedNetRaw) {
    if (prev.netRaw && prev.netRaw.iface === parsedNetRaw.iface && dt > 0.1) {
      var drx = Math.max(0, parsedNetRaw.rx - prev.netRaw.rx)
      var dtx = Math.max(0, parsedNetRaw.tx - prev.netRaw.tx)
      out.netRxBps = drx / dt
      out.netTxBps = dtx / dt
    }
    out.netRaw = parsedNetRaw
  }

  if (parsedProcsCpu.length > 0) out.procsCpu = parsedProcsCpu
  if (parsedProcsMem.length > 0) out.procsMem = parsedProcsMem

  return out
}
