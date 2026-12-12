.pragma library

// Pure parsing and formatting for the system monitor. No QML here, so
// tests/model.test.js can run every function under node.

var ICONS = {
  cpu: "\u{F0EE0}",          // md-cpu_64_bit
  memory: "\u{F035B}",       // md-memory
  swap: "\u{F04E1}",         // md-swap_horizontal
  temperature: "\u{F050F}",  // md-thermometer
  gpu: "\u{F08AE}",          // md-expansion_card
  network: "\u{F06F3}",      // md-network
  down: "\u{F0045}",         // md-arrow_down
  up: "\u{F005D}",           // md-arrow_up
  disk: "\u{F01BC}",         // md-database
  storage: "\u{F02CA}",      // md-harddisk
  power: "\u{F140B}",        // md-lightning_bolt
  fan: "\u{F0210}",          // md-fan
  load: "\u{F029A}",         // md-gauge
  monitor: "\u{F04C5}",      // md-speedometer
  processes: "\u{F0279}",    // md-format_list_bulleted
  sensors: "\u{F050F}",      // md-thermometer
  overview: "\u{F0128}",     // md-chart_areaspline
  terminal: "\u{F018D}",     // md-console
  refresh: "\u{F0450}"       // md-refresh
}

var METRICS = ["cpu", "memory", "swap", "temperature", "gpu", "network", "disk", "storage", "power", "fan", "load"]

var LABELS = {
  cpu: "CPU", memory: "Memory", swap: "Swap", temperature: "CPU temperature", gpu: "GPU",
  network: "Network", disk: "Disk I/O", storage: "Storage", power: "Power draw", fan: "Fan", load: "Load average"
}

// ---- /proc parsers.

// "/proc/stat" -> [{ busy, total }] with index 0 the aggregate, then each core.
function parseCpuStat(text) {
  var out = []
  var lines = String(text || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (line.indexOf("cpu") !== 0) break
    var f = line.split(/\s+/)
    // user nice system idle iowait irq softirq steal (guest is already in user)
    var idle = Number(f[4]) + Number(f[5] || 0)
    var total = 0
    for (var j = 1; j <= 8 && j < f.length; j++) total += Number(f[j])
    out.push({ busy: total - idle, total: total })
  }
  return out
}

// Percent busy between two parseCpuStat results, per entry.
function cpuUsage(prev, cur) {
  var out = []
  for (var i = 0; i < cur.length; i++) {
    var p = prev && prev[i]
    var dt = p ? cur[i].total - p.total : 0
    out.push(dt > 0 ? clamp(100 * (cur[i].busy - p.busy) / dt, 0, 100) : 0)
  }
  return out
}

// "/proc/meminfo" -> { MemTotal: bytes, ... }
function parseMeminfo(text) {
  var out = {}
  var lines = String(text || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var m = lines[i].match(/^(\w+(?:\(\w+\))?):\s+(\d+)(\s+kB)?/)
    if (m) out[m[1]] = Number(m[2]) * (m[3] ? 1024 : 1)
  }
  return out
}

// Used = what can't be reclaimed (total - MemAvailable), as free(1) and btop
// count it. Cached is the reclaimable rest of MemAvailable, so used + cached +
// free always adds up to the total.
function memorySummary(mi) {
  var total = mi.MemTotal || 0
  var free = mi.MemFree || 0
  var available = mi.MemAvailable !== undefined ? mi.MemAvailable : free
  var used = Math.max(0, total - available)
  var swapTotal = mi.SwapTotal || 0
  var swapUsed = Math.max(0, swapTotal - (mi.SwapFree || 0))
  return {
    total: total, used: used, available: available, free: free,
    cache: Math.max(0, available - free),
    percent: total > 0 ? 100 * used / total : 0,
    swapTotal: swapTotal, swapUsed: swapUsed,
    swapPercent: swapTotal > 0 ? 100 * swapUsed / swapTotal : 0
  }
}

// "/proc/net/dev" -> { iface: { rx, tx } } in bytes.
function parseNetDev(text) {
  var out = {}
  var lines = String(text || "").split("\n")
  for (var i = 2; i < lines.length; i++) {
    var m = lines[i].match(/^\s*([^:\s]+):\s*(.*)$/)
    if (!m) continue
    var f = m[2].trim().split(/\s+/)
    out[m[1]] = { rx: Number(f[0]), tx: Number(f[8]) }
  }
  return out
}

// "/proc/diskstats" -> { dev: { read, write } } in bytes (sectors are 512 B
// in this file whatever the device's own sector size).
function parseDiskstats(text) {
  var out = {}
  var lines = String(text || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var f = lines[i].trim().split(/\s+/)
    if (f.length < 10) continue
    out[f[2]] = { read: Number(f[5]) * 512, write: Number(f[9]) * 512 }
  }
  return out
}

// Sum the named counters of two snapshots into a per-second rate.
// `names` empty means every entry. Counters that went backwards (a device
// re-appeared) count as zero rather than a huge negative rate.
function rates(prev, cur, names, keys, seconds) {
  var out = {}
  for (var k = 0; k < keys.length; k++) out[keys[k]] = 0
  if (!prev || seconds <= 0) return out
  var list = names && names.length ? names : Object.keys(cur)
  for (var i = 0; i < list.length; i++) {
    var a = prev[list[i]], b = cur[list[i]]
    if (!a || !b) continue
    for (var j = 0; j < keys.length; j++) {
      var d = b[keys[j]] - a[keys[j]]
      if (d > 0) out[keys[j]] += d / seconds
    }
  }
  return out
}

// "/proc/loadavg" -> { one, five, fifteen, running, tasks }
function parseLoadavg(text) {
  var f = String(text || "").trim().split(/\s+/)
  var tasks = String(f[3] || "0/0").split("/")
  return { one: Number(f[0]) || 0, five: Number(f[1]) || 0, fifteen: Number(f[2]) || 0,
           running: Number(tasks[0]) || 0, tasks: Number(tasks[1]) || 0 }
}

// "/proc/cpuinfo" -> { avg, max } MHz
function parseCpuFreq(text) {
  var re = /^cpu MHz\s*:\s*([\d.]+)/gm
  var m, sum = 0, n = 0, max = 0
  while ((m = re.exec(String(text || ""))) !== null) {
    var v = Number(m[1]); sum += v; n++; if (v > max) max = v
  }
  return { avg: n ? sum / n : 0, max: max }
}

// `top -b -n 1 -e k -w 512` -> [{ pid, user, cpu, mem, rss, name }]
// The column layout is top's default: PID USER PR NI VIRT RES SHR S %CPU %MEM TIME+ COMMAND.
function parseTop(text, limit) {
  var rows = []
  var lines = String(text || "").split("\n")
  var started = false
  for (var i = 0; i < lines.length && rows.length < limit; i++) {
    var line = lines[i].trim()
    if (!started) { started = line.indexOf("PID") === 0; continue }
    if (line === "") continue
    var f = line.split(/\s+/)
    if (f.length < 12) continue
    var name = f.slice(11).join(" ")
    if (name === "top") continue
    rows.push({ pid: Number(f[0]), user: f[1], rss: kib(f[5]), cpu: Number(f[8]) || 0, mem: Number(f[9]) || 0, name: name })
  }
  return rows
}

// top prints RES in KiB unless it no longer fits ("1.2g", "512.3m").
function kib(s) {
  var m = String(s).match(/^([\d.]+)([kmgtp]?)$/i)
  if (!m) return 0
  var mult = { "": 1, k: 1, m: 1024, g: 1048576, t: 1073741824, p: 1099511627776 }[m[2].toLowerCase()]
  return Number(m[1]) * mult * 1024
}

// `df -B1 --output=source,target,fstype,size,used,avail`
//   -> [{ mount, fstype, size, used, avail, percent }]
// One row per filesystem: btrfs subvolumes and bind mounts share a source,
// and df lists them in mount order, so "/" wins over "/home" on the same disk.
function parseDf(text) {
  var out = []
  var seen = {}
  var lines = String(text || "").split("\n")
  for (var i = 1; i < lines.length; i++) {
    var f = lines[i].trim().split(/\s+/)
    if (f.length < 6) continue
    var size = Number(f[3]), used = Number(f[4]), avail = Number(f[5])
    if (!(size > 0) || seen[f[0]]) continue
    seen[f[0]] = true
    out.push({ mount: f[1], fstype: f[2], size: size, used: used, avail: avail,
               percent: storagePercent(used, avail) })
  }
  return out
}

// df --output=size,used,avail,target -- path can report the parent filesystem
// for a directory that is not a mount. Only accept the exact requested target.
function parseStorageMount(text, mount) {
  var fields = /\n[ \t]*(\d+)[ \t]+(\d+)[ \t]+(-?\d+)[ \t]+([^\n]+)\n?$/.exec(String(text || ""))
  if (!fields || fields[4] !== mount || Number(fields[1]) <= 0) return null
  var used = Number(fields[2]), avail = Number(fields[3])
  return { mount: mount, used: used, avail: avail, percent: storagePercent(used, avail) }
}

// Percent of what a user can actually fill, as df's own Use% counts it.
function storagePercent(used, avail) {
  return used + avail > 0 ? 100 * used / (used + avail) : 0
}

// hwmon chip + label -> something a person recognises.
var CHIPS = {
  coretemp: "CPU", k10temp: "CPU", zenpower: "CPU", cpu_thermal: "CPU", acpitz: "Motherboard",
  nvme: "NVMe", amdgpu: "GPU", nouveau: "GPU", radeon: "GPU", iwlwifi_1: "Wi-Fi", pch_cannonlake: "Chipset",
  spd5118: "Memory", jc42: "Memory", asus: "ASUS", thinkpad: "ThinkPad", dell_smm: "Dell"
}

function sensorLabel(chip, label) {
  chip = String(chip || "")
  label = String(label || "")
  var name = CHIPS[chip] || (/^(mt7|iwl|ath|rtw)/.test(chip) ? "Wi-Fi" : /^BAT/.test(chip) ? "Battery" : chip)
  if (label === "" || label === "temp1") return name
  if (/^Package id/.test(label) || label === "Tctl" || label === "Tdie") return name + " package"
  if (name === "NVMe" && label === "Composite") return name
  return name + " " + label.replace(/_/g, " ")
}

// ---- Formatting. Bar text keeps a fixed width so the bar never jitters.

function clamp(v, lo, hi) { return Math.max(lo, Math.min(hi, v)) }

function pad(s, width) {
  s = String(s)
  while (s.length < width) s = " " + s
  return s
}

function percent(v) { return Math.round(clamp(v, 0, 100)) + "%" }

var BYTE_UNITS = ["B", "KiB", "MiB", "GiB", "TiB", "PiB"]

function bytes(n) {
  n = Number(n) || 0
  var i = 0
  while (Math.abs(n) >= 1024 && i < BYTE_UNITS.length - 1) { n /= 1024; i++ }
  return (i === 0 ? Math.round(n) : n >= 100 ? n.toFixed(0) : n.toFixed(1)) + " " + BYTE_UNITS[i]
}

// A rate for the popup: "1.2 MB/s" or, with bits, "9.6 Mb/s".
function rate(bytesPerSec, bits) {
  var n = (Number(bytesPerSec) || 0) * (bits ? 8 : 1)
  var units = bits ? ["b/s", "Kb/s", "Mb/s", "Gb/s"] : ["B/s", "KB/s", "MB/s", "GB/s"]
  var i = 0
  while (n >= 1000 && i < units.length - 1) { n /= 1000; i++ }
  return (i === 0 ? Math.round(n) : n >= 100 ? n.toFixed(0) : n.toFixed(1)) + " " + units[i]
}

// Four characters for the bar: "  0B", "512K", "1.2M", " 48M".
function compactRate(bytesPerSec, bits) {
  var n = (Number(bytesPerSec) || 0) * (bits ? 8 : 1)
  var units = bits ? ["b", "k", "m", "g"] : ["B", "K", "M", "G"]
  var i = 0
  while (n >= 999.5 && i < units.length - 1) { n /= 1000; i++ }
  var s = i > 0 && n < 9.95 ? n.toFixed(1) : String(Math.round(n))
  return pad(s + units[i], 4)
}

// Four characters for the bar: "512M", "6.1G", " 29G".
function compactBytes(n) {
  n = Number(n) || 0
  var units = ["B", "K", "M", "G", "T"]
  var i = 0
  while (n >= 1023.5 && i < units.length - 1) { n /= 1024; i++ }
  var s = i > 0 && n < 9.95 ? n.toFixed(1) : String(Math.round(n))
  return pad(s + units[i], 4)
}

function temperature(celsius, unit) {
  if (!(celsius > -100)) return "--"
  return unit === "fahrenheit" ? Math.round(celsius * 9 / 5 + 32) + "°F" : Math.round(celsius) + "°C"
}

function duration(seconds) {
  seconds = Math.floor(Number(seconds) || 0)
  var d = Math.floor(seconds / 86400), h = Math.floor(seconds % 86400 / 3600), m = Math.floor(seconds % 3600 / 60)
  if (d > 0) return d + "d " + h + "h"
  if (h > 0) return h + "h " + m + "m"
  return m + "m"
}

function frequency(mhz) {
  if (!(mhz > 0)) return "--"
  return mhz >= 1000 ? (mhz / 1000).toFixed(2) + " GHz" : Math.round(mhz) + " MHz"
}

// 0 normal, 1 warning, 2 critical.
function severity(value, warning, critical) {
  if (!(value >= 0)) return 0
  if (critical > 0 && value >= critical) return 2
  if (warning > 0 && value >= warning) return 1
  return 0
}

// Append to a fixed-length history without mutating the old array, so QML
// bindings on the property see a new value.
function pushHistory(list, value, length) {
  var next = (list || []).slice(Math.max(0, (list || []).length - length + 1))
  next.push(value)
  return next
}

function maxOf(list, floor) {
  var m = floor || 0
  for (var i = 0; i < (list || []).length; i++) if (list[i] > m) m = list[i]
  return m
}
