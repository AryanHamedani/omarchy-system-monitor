import QtQuick
import Quickshell
import Quickshell.Io
import "Model.js" as Model

// Reads the kernel's counters straight from /proc and /sys on a timer.
// Nothing is spawned per tick: FileView reads in-process. Each tick reads only
// what `needs` asks for, so a closed popup with three bar metrics costs three
// small file reads. Subprocesses run only for things the kernel has no file
// for: one discovery at startup, df while storage is needed, and top while
// the Processes tab is open.
Item {
  id: root
  visible: false

  // ---- Inputs, set by the panel.
  property var needs: ({})            // metric/section id -> true
  property int interval: 2000
  property int historyLength: 60
  property string networkInterface: ""
  property string storageMount: "/"
  property bool wantProcesses: false
  property string processSort: "cpu"
  property int processCount: 8
  readonly property string helperDir: decodeURIComponent(Qt.resolvedUrl("bin").toString().replace(/^file:\/\//, ""))

  // ---- Outputs.
  property var info: ({ temps: [], fans: [], interfaces: [], disks: [], gpu: null, battery: null, threads: 0 })
  property bool ready: false
  property real cpu: -1
  property var cores: []
  property var freq: ({ avg: 0, max: 0 })
  property var load: ({ one: 0, five: 0, fifteen: 0, running: 0, tasks: 0 })
  property real uptime: 0
  property var memory: ({ total: 0, used: 0, cache: 0, available: 0, percent: -1, swapTotal: 0, swapUsed: 0, swapPercent: -1 })
  property real temperature: NaN
  property var gpu: ({ percent: -1, freq: 0, maxFreq: 0, vramUsed: 0, vramTotal: 0, temp: NaN })
  property var net: ({ rx: 0, tx: 0, totalRx: 0, totalTx: 0, interfaces: [] })
  property var disk: ({ read: 0, write: 0 })
  property var storage: []
  property var storageRow: null
  property var power: ({ watts: -1, status: "" })
  property var fans: []
  property var temps: []
  property var processes: []
  property string processError: ""
  property var history: ({})

  signal sampled()

  // ---- Previous counters, for rates.
  property var _cpuPrev: null
  property var _netPrev: null
  property var _diskPrev: null
  property real _netTime: 0
  property real _diskTime: 0
  property real _dfTime: 0
  property real _storageMountTime: 0

  readonly property var netInterfaces: networkInterface !== "" ? [networkInterface] : info.interfaces

  function need(key) { return needs[key] === true }

  function readText(view) {
    view.reload()
    return view.text()
  }

  function readNumber(view) {
    if (view.path === "") return NaN
    var v = parseFloat(readText(view))
    return isFinite(v) ? v : NaN
  }

  function record(next, key, value) {
    next[key] = Model.pushHistory(history[key], value, historyLength)
  }

  function sample() {
    var now = Date.now()
    var h = {}
    for (var k in history) h[k] = history[k]

    if (need("cpu")) {
      var stat = Model.parseCpuStat(readText(statFile))
      var usage = Model.cpuUsage(_cpuPrev, stat)
      if (_cpuPrev) {
        cpu = usage[0]
        cores = usage.slice(1)
        record(h, "cpu", cpu)
      }
      _cpuPrev = stat
    }
    if (need("freq")) freq = Model.parseCpuFreq(readText(cpuinfoFile))
    if (need("load")) {
      load = Model.parseLoadavg(readText(loadFile))
      uptime = parseFloat(readText(uptimeFile)) || 0
      record(h, "load", load.one)
    }
    if (need("memory") || need("swap")) {
      memory = Model.memorySummary(Model.parseMeminfo(readText(meminfoFile)))
      record(h, "memory", memory.percent)
      record(h, "swap", memory.swapPercent)
    }
    if (need("temperature")) {
      var t = readNumber(cpuTempFile)
      temperature = isFinite(t) ? t / 1000 : NaN
      if (isFinite(temperature)) record(h, "temperature", temperature)
    }
    if (need("gpu")) sampleGpu(h)
    if (need("network")) {
      var nd = Model.parseNetDev(readText(netFile))
      var dtn = (now - _netTime) / 1000
      var r = Model.rates(_netPrev, nd, netInterfaces, ["rx", "tx"], dtn)
      var rows = []
      for (var name in nd) {
        if (/^(lo|veth|docker|br-|virbr|vnet)/.test(name)) continue
        var one = Model.rates(_netPrev, nd, [name], ["rx", "tx"], dtn)
        rows.push({ name: name, rx: one.rx, tx: one.tx, totalRx: nd[name].rx, totalTx: nd[name].tx,
                    primary: netInterfaces.indexOf(name) >= 0 })
      }
      var totalRx = 0, totalTx = 0
      for (var i = 0; i < netInterfaces.length; i++) {
        var c = nd[netInterfaces[i]]
        if (c) { totalRx += c.rx; totalTx += c.tx }
      }
      if (_netPrev) {
        net = { rx: r.rx, tx: r.tx, totalRx: totalRx, totalTx: totalTx, interfaces: rows }
        record(h, "netRx", r.rx)
        record(h, "netTx", r.tx)
      }
      _netPrev = nd
      _netTime = now
    }
    if (need("disk")) {
      var ds = Model.parseDiskstats(readText(diskFile))
      var rd = Model.rates(_diskPrev, ds, info.disks, ["read", "write"], (now - _diskTime) / 1000)
      if (_diskPrev) {
        disk = rd
        record(h, "diskRead", rd.read)
        record(h, "diskWrite", rd.write)
      }
      _diskPrev = ds
      _diskTime = now
    }
    if (need("storage") && !dfProcess.running && now - _dfTime > 30000) {
      _dfTime = now
      dfProcess.running = true
    }
    if (need("storageMount") && !mountProcess.running && now - _storageMountTime > 30000) {
      _storageMountTime = now
      mountProcess.target = storageMount
      mountProcess.running = true
    }
    if (need("power")) samplePower(h)
    if (need("fan") || need("sensors")) {
      var f = []
      for (var fi = 0; fi < fanViews.count; fi++) {
        var fv = fanViews.objectAt(fi)
        f.push({ label: info.fans[fi].label, rpm: readNumber(fv) })
      }
      fans = f
      if (f.length && isFinite(f[0].rpm)) record(h, "fan", f[0].rpm)
    }
    if (need("sensors")) {
      var ts = []
      for (var ti = 0; ti < tempViews.count; ti++) {
        var tv = tempViews.objectAt(ti)
        var s = info.temps[ti]
        ts.push({ label: Model.sensorLabel(s.chip, s.label), celsius: readNumber(tv) / 1000 })
      }
      temps = ts
    }
    if (wantProcesses && !topProcess.running) topProcess.running = true

    history = h
    sampled()
  }

  function sampleGpu(h) {
    var g = info.gpu
    if (!g) return
    if (g.kind === "amd") {
      var used = readNumber(gpuMemFile)
      gpu = { percent: readNumber(gpuBusyFile), freq: 0, maxFreq: 0,
              vramUsed: isFinite(used) ? used : 0, vramTotal: g.vramTotal || 0,
              temp: readNumber(gpuTempFile) / 1000 }
      record(h, "gpu", gpu.percent)
    } else if (g.kind === "intel") {
      var mhz = readNumber(gpuBusyFile)
      // Intel exposes no utilisation without root: the clock against its
      // ceiling is the honest proxy, and it is labelled as a clock.
      gpu = { percent: g.maxFreq > 0 && isFinite(mhz) ? 100 * mhz / g.maxFreq : -1, freq: mhz, maxFreq: g.maxFreq,
              vramUsed: 0, vramTotal: 0, temp: NaN }
      record(h, "gpu", gpu.percent)
    } else if (g.kind === "nvidia") {
      if (!nvidiaProcess.running) nvidiaProcess.running = true
      record(h, "gpu", gpu.percent)
    }
  }

  function samplePower(h) {
    var b = info.battery
    if (!b) return
    var watts = b.power ? readNumber(batPowerFile) / 1e6
      : readNumber(batCurrentFile) * readNumber(batVoltageFile) / 1e12
    power = { watts: isFinite(watts) ? watts : -1, status: readText(batStatusFile).trim() }
    if (isFinite(watts)) record(h, "power", watts)
  }

  function rescan() { if (!discoverProcess.running) discoverProcess.running = true }

  Timer {
    interval: root.interval
    running: root.ready
    repeat: true
    triggeredOnStart: true
    onTriggered: root.sample()
  }

  // A new demand (popup opened, metric added) gets its first reading now,
  // rather than one interval later.
  onNeedsChanged: if (ready) Qt.callLater(sample)
  onWantProcessesChanged: if (wantProcesses && ready && !topProcess.running) topProcess.running = true
  onProcessSortChanged: if (wantProcesses && !topProcess.running) topProcess.running = true
  onHistoryLengthChanged: history = ({})
  onNetworkInterfaceChanged: { _netPrev = null; history = ({}) }
  onStorageMountChanged: {
    storageRow = null
    _storageMountTime = 0
    if (ready && need("storageMount")) Qt.callLater(sample)
  }

  Component.onCompleted: rescan()

  // ---- Fixed files.
  FileView { id: statFile; path: "/proc/stat"; blockLoading: true; printErrors: false }
  FileView { id: meminfoFile; path: "/proc/meminfo"; blockLoading: true; printErrors: false }
  FileView { id: loadFile; path: "/proc/loadavg"; blockLoading: true; printErrors: false }
  FileView { id: uptimeFile; path: "/proc/uptime"; blockLoading: true; printErrors: false }
  FileView { id: netFile; path: "/proc/net/dev"; blockLoading: true; printErrors: false }
  FileView { id: diskFile; path: "/proc/diskstats"; blockLoading: true; printErrors: false }
  FileView { id: cpuinfoFile; path: root.need("freq") ? "/proc/cpuinfo" : ""; blockLoading: true; printErrors: false }

  // ---- Files found by bin/discover.
  FileView { id: cpuTempFile; path: root.info.cpuTemp || ""; blockLoading: true; printErrors: false }
  FileView {
    id: gpuBusyFile
    path: root.info.gpu ? (root.info.gpu.busy || root.info.gpu.freq || "") : ""
    blockLoading: true; printErrors: false
  }
  FileView { id: gpuMemFile; path: root.info.gpu && root.info.gpu.vramUsed ? root.info.gpu.vramUsed : ""; blockLoading: true; printErrors: false }
  FileView { id: gpuTempFile; path: root.info.gpu && root.info.gpu.temp ? root.info.gpu.temp : ""; blockLoading: true; printErrors: false }
  FileView { id: batPowerFile; path: root.info.battery && root.info.battery.power ? root.info.battery.power : ""; blockLoading: true; printErrors: false }
  FileView { id: batCurrentFile; path: root.info.battery && root.info.battery.current ? root.info.battery.current : ""; blockLoading: true; printErrors: false }
  FileView { id: batVoltageFile; path: root.info.battery && root.info.battery.voltage ? root.info.battery.voltage : ""; blockLoading: true; printErrors: false }
  FileView { id: batStatusFile; path: root.info.battery ? root.info.battery.status : ""; blockLoading: true; printErrors: false }

  Instantiator {
    id: tempViews
    model: root.info.temps
    delegate: FileView { required property var modelData; path: modelData.path; blockLoading: true; printErrors: false }
  }
  Instantiator {
    id: fanViews
    model: root.info.fans
    delegate: FileView { required property var modelData; path: modelData.path; blockLoading: true; printErrors: false }
  }

  // ---- The few things that need a program.
  Process {
    id: discoverProcess
    command: [root.helperDir + "/discover"]
    stdout: StdioCollector {
      onStreamFinished: {
        try { root.info = JSON.parse(text) } catch (e) { console.warn("system-monitor: discovery failed:", e) }
        root.ready = true
      }
    }
  }

  Process {
    id: dfProcess
    command: ["df", "-B1", "--output=source,target,fstype,size,used,avail",
      "-x", "tmpfs", "-x", "devtmpfs", "-x", "efivarfs", "-x", "overlay", "-x", "squashfs", "-x", "ramfs"]
    environment: ({ LC_ALL: "C" })
    stdout: StdioCollector { onStreamFinished: root.storage = Model.parseDf(text) }
  }

  // Query the chosen mount directly: df's whole-filesystem listing can hide
  // mounts that share a source, such as Btrfs subvolumes.
  Process {
    id: mountProcess
    property string target: ""
    command: ["df", "-B1", "--output=size,used,avail,target", "--", target]
    environment: ({ LC_ALL: "C" })
    stdout: StdioCollector {
      onStreamFinished: {
        if (mountProcess.target === root.storageMount)
          root.storageRow = Model.parseStorageMount(text, mountProcess.target)
      }
    }
  }

  Process {
    id: topProcess
    // A user toprc could reorder top's columns, and some locales print 4,7
    // for 4.7, so run it with neither.
    command: ["top", "-b", "-n", "1", "-e", "k", "-w", "512", "-o", root.processSort === "memory" ? "%MEM" : "%CPU"]
    environment: ({ LC_ALL: "C", XDG_CONFIG_HOME: "/nonexistent", HOME: "/nonexistent" })
    stdout: StdioCollector {
      onStreamFinished: {
        root.processes = Model.parseTop(text, root.processCount)
        root.processError = root.processes.length ? "" : "top printed no processes."
      }
    }
  }

  // nvidia-smi is slow to start, so it runs once and streams a line per interval.
  Process {
    id: nvidiaProcess
    running: false
    command: ["nvidia-smi", "--query-gpu=utilization.gpu,memory.used,memory.total,temperature.gpu",
      "--format=csv,noheader,nounits", "-lms", String(root.interval)]
    stdout: SplitParser {
      onRead: function(line) {
        var f = line.split(",").map(function(s) { return Number(s.trim()) })
        root.gpu = { percent: f[0], freq: 0, maxFreq: 0, vramUsed: f[1] * 1048576, vramTotal: f[2] * 1048576, temp: f[3] }
      }
    }
  }
  // Stop streaming once nothing shows the GPU.
  Connections {
    target: root
    function onNeedsChanged() { if (!root.need("gpu") && nvidiaProcess.running) nvidiaProcess.running = false }
  }
}
