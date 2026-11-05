import QtQuick
import QtQuick.Controls as QQC
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui as UI
import "Model.js" as Model

// System Monitor: the chosen metrics in the bar, and a popup with live graphs,
// per-core load, processes and sensors.
//
// Colors come only from the theme (foreground, accent, urgent), the way the
// stock panels draw, so it follows every theme switch. Warning is the
// foreground leaning toward urgent; critical is urgent itself.
UI.Panel {
  id: root
  moduleName: "io.github.aryanhamedani.system-monitor"
  ipcTarget: moduleName
  manageIpc: false

  Sampler {
    id: sampler
    needs: root.needs
    interval: root.intervalMs
    historyLength: root.historyLength
    networkInterface: root.networkInterface
    wantProcesses: root.opened && root.page === "processes"
    processSort: root.processSort
    processCount: root.processCount
    onSampled: root.checkAlerts()
  }

  // ---- Settings.
  readonly property var barMetrics: {
    var list = setting("metrics", ["cpu", "memory", "temperature"])
    if (!Array.isArray(list)) list = []
    var info = sampler.info
    return list.filter(function(id, i) {
      if (Model.METRICS.indexOf(id) < 0 || list.indexOf(id) !== i) return false
      if (!sampler.ready) return true
      // Hardware this machine doesn't have is dropped rather than shown as "--".
      if (id === "temperature") return !!info.cpuTemp
      if (id === "gpu") return !!info.gpu
      if (id === "power") return !!info.battery
      if (id === "fan") return (info.fans || []).length > 0
      return true
    })
  }
  readonly property string barStyle: ({ "Values": "text", "Meters": "meter", "Graphs": "graph", "Icons only": "icon" })[setting("style", "Values")] || "text"
  readonly property bool accentMode: setting("colorMode", "Accent") !== "Monochrome"
  readonly property int intervalMs: Math.round(Model.clamp(Number(setting("interval", 2)) || 2, 1, 10) * 1000)
  readonly property int historyLength: Math.max(10, Math.round(Model.clamp(Number(setting("historySeconds", 120)) || 120, 30, 600) * 1000 / intervalMs))
  readonly property bool memoryAsUsed: setting("memoryDisplay", "Percent") === "Used"
  readonly property string networkInterface: String(setting("networkInterface", "") || "").trim()
  readonly property bool bits: setting("networkUnits", "Bytes") === "Bits"
  readonly property string tempUnit: setting("temperatureUnit", "Celsius") === "Fahrenheit" ? "fahrenheit" : "celsius"
  readonly property string storageMount: String(setting("storageMount", "/") || "/")
  readonly property int processCount: Model.clamp(Number(setting("processCount", 8)) || 8, 3, 20)
  readonly property bool autoHide: setting("autoHide", false) === true
  readonly property bool alerts: setting("alerts", false) === true
  readonly property string terminalCommand: String(setting("terminalCommand", "omarchy-launch-or-focus-tui btop") || "")
  function threshold(name, fallback) { var v = Number(setting(name, fallback)); return isFinite(v) ? v : fallback }

  // ---- What the sampler has to read right now.
  readonly property var needs: {
    var n = {}
    for (var i = 0; i < barMetrics.length; i++) n[barMetrics[i]] = true
    if (alerts) { n.cpu = true; n.memory = true; n.temperature = true; n.storage = true }
    if (opened) {
      n.cpu = true; n.memory = true; n.swap = true; n.load = true; n.temperature = true
      if (page === "overview") { n.freq = true; n.gpu = !!sampler.info.gpu; n.network = true; n.disk = true; n.storage = true }
      if (page === "sensors") { n.sensors = true; n.fan = true; n.power = true; n.storage = true }
    }
    return n
  }

  // ---- Popup state.
  property string page: "overview"           // overview | processes | sensors
  property string processSort: "cpu"
  property var pendingKill: null              // { pid, name }
  property string notice: ""
  property bool noticeIsError: false
  readonly property string user: Quickshell.env("USER") || ""

  // ---- Colors.
  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(fg, 1.5)
  readonly property color track: Style.selectedFillFor(fg, accent)
  readonly property color graphColor: accentMode ? accent : fg
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  // Qt drops the first pixel column of a clipped area at fractional scales;
  // scroll areas extend this far past their content so no border is clipped.
  readonly property real edge: Style.space(3)

  function tone(level, base) {
    if (level >= 2) return urgent
    if (level === 1) return Qt.tint(base, Qt.rgba(urgent.r, urgent.g, urgent.b, 0.55))
    return base
  }
  function alpha(c, a) { return Qt.rgba(c.r, c.g, c.b, a) }

  // ---- One place that knows each metric.
  readonly property var storageRow: {
    var rows = sampler.storage
    for (var i = 0; i < rows.length; i++) if (rows[i].mount === storageMount) return rows[i]
    return rows.length ? rows[0] : null
  }

  function level(id) {
    switch (id) {
      case "cpu": return Model.severity(sampler.cpu, threshold("cpuWarning", 70), threshold("cpuCritical", 90))
      case "memory": return Model.severity(sampler.memory.percent, threshold("memoryWarning", 80), threshold("memoryCritical", 92))
      case "swap": return Model.severity(sampler.memory.swapPercent, threshold("memoryWarning", 80), threshold("memoryCritical", 92))
      case "temperature": return Model.severity(sampler.temperature, threshold("temperatureWarning", 80), threshold("temperatureCritical", 95))
      case "gpu": return sampler.info.gpu && sampler.info.gpu.kind !== "intel"
        ? Model.severity(sampler.gpu.percent, threshold("cpuWarning", 70), threshold("cpuCritical", 90)) : 0
      case "storage": return storageRow ? Model.severity(storageRow.percent, threshold("storageWarning", 85), threshold("storageCritical", 95)) : 0
      case "load": return sampler.info.threads > 0
        ? Model.severity(100 * sampler.load.one / sampler.info.threads, threshold("cpuWarning", 70), threshold("cpuCritical", 90)) : 0
    }
    return 0
  }

  // 0..1 for meters.
  function fraction(id) {
    var h = sampler.history
    switch (id) {
      case "cpu": return sampler.cpu / 100
      case "memory": return sampler.memory.percent / 100
      case "swap": return sampler.memory.swapPercent / 100
      case "temperature": return sampler.temperature / Math.max(1, threshold("temperatureCritical", 95))
      case "gpu": return sampler.gpu.percent / 100
      case "storage": return storageRow ? storageRow.percent / 100 : 0
      case "load": return sampler.info.threads > 0 ? sampler.load.one / sampler.info.threads : 0
      case "network": return (sampler.net.rx + sampler.net.tx) / Math.max(1, Model.maxOf(h.netRx, 0) + Model.maxOf(h.netTx, 0))
      case "disk": return (sampler.disk.read + sampler.disk.write) / Math.max(1, Model.maxOf(h.diskRead, 0) + Model.maxOf(h.diskWrite, 0))
      case "power": return sampler.power.watts / Math.max(15, Model.maxOf(h.power, 0))
      case "fan": var rpm = fanRpm(); return rpm / Math.max(6000, rpm)
    }
    return 0
  }

  // The history a bar sparkline draws, and its fixed ceiling (0 = auto).
  function series(id) {
    var h = sampler.history
    switch (id) {
      case "network": return h.netRx
      case "disk": return h.diskWrite
      case "storage": return []
    }
    return h[id] || []
  }
  function seriesMax(id) {
    return ["cpu", "memory", "swap", "gpu", "storage"].indexOf(id) >= 0 ? 100
      : id === "temperature" ? Math.max(1, threshold("temperatureCritical", 95)) : 0
  }

  function fanRpm() { return sampler.fans.length ? sampler.fans[0].rpm : NaN }

  function temp(c) { return Model.temperature(c, tempUnit) }

  // Fixed-width bar text, so neighbours never shift as values change.
  function barText(id, short) {
    switch (id) {
      case "cpu": return sampler.cpu < 0 ? " --%" : Model.pad(Math.round(sampler.cpu), short ? 2 : 3) + (short ? "" : "%")
      case "memory":
        if (sampler.memory.percent < 0) return " --%"
        return memoryAsUsed ? Model.compactBytes(sampler.memory.used).trim() : Model.pad(Math.round(sampler.memory.percent), short ? 2 : 3) + (short ? "" : "%")
      case "swap": return sampler.memory.swapPercent < 0 ? " --%" : Model.pad(Math.round(sampler.memory.swapPercent), short ? 2 : 3) + (short ? "" : "%")
      case "temperature":
        if (!isFinite(sampler.temperature)) return " --°"
        var t = tempUnit === "fahrenheit" ? sampler.temperature * 9 / 5 + 32 : sampler.temperature
        return Model.pad(Math.round(t), short ? 2 : 3) + "°"
      case "gpu": return sampler.gpu.percent < 0 ? " --%" : Model.pad(Math.round(sampler.gpu.percent), short ? 2 : 3) + (short ? "" : "%")
      case "network":
        return short ? Model.compactRate(sampler.net.rx, bits).trim()
          : Model.ICONS.down + Model.compactRate(sampler.net.rx, bits) + " " + Model.ICONS.up + Model.compactRate(sampler.net.tx, bits)
      case "disk": return Model.compactRate(sampler.disk.read + sampler.disk.write, false).trim()
      case "storage": return storageRow ? Model.pad(Math.round(storageRow.percent), short ? 2 : 3) + (short ? "" : "%") : " --%"
      case "power": return sampler.power.watts < 0 ? "--W" : Model.pad(sampler.power.watts.toFixed(1), 4) + "W"
      case "fan": var rpm = fanRpm(); return isFinite(rpm) ? (rpm / 1000).toFixed(1) + "k" : "--"
      case "load": return sampler.load.one.toFixed(short ? 1 : 2)
    }
    return ""
  }

  // A full sentence for the tooltip.
  function describe(id) {
    var m = sampler.memory
    switch (id) {
      case "cpu": return "CPU " + Model.percent(sampler.cpu) + (sampler.info.threads ? " of " + sampler.info.threads + " threads" : "")
      case "memory": return "Memory " + Model.bytes(m.used) + " of " + Model.bytes(m.total) + " (" + Model.percent(m.percent) + ")"
      case "swap": return m.swapTotal > 0 ? "Swap " + Model.bytes(m.swapUsed) + " of " + Model.bytes(m.swapTotal) : "Swap off"
      case "temperature": return "CPU temperature " + temp(sampler.temperature)
      case "gpu": return gpuIsClock ? "GPU clock " + Model.frequency(sampler.gpu.freq) + " of " + Model.frequency(sampler.gpu.maxFreq)
        : "GPU " + Model.percent(sampler.gpu.percent)
      case "network": return "Network " + Model.ICONS.down + " " + Model.rate(sampler.net.rx, bits) + "  " + Model.ICONS.up + " " + Model.rate(sampler.net.tx, bits)
      case "disk": return "Disk read " + Model.rate(sampler.disk.read) + ", write " + Model.rate(sampler.disk.write)
      case "storage": return storageRow ? "Storage " + storageRow.mount + " " + Model.bytes(storageRow.used) + " of " + Model.bytes(storageRow.used + storageRow.avail) : "Storage --"
      case "power": return "Power " + (sampler.power.watts >= 0 ? sampler.power.watts.toFixed(1) + " W" : "--") + (sampler.power.status ? " · " + sampler.power.status : "")
      case "fan": return "Fan " + (isFinite(fanRpm()) ? Math.round(fanRpm()) + " rpm" : "--")
      case "load": return "Load " + sampler.load.one.toFixed(2) + " " + sampler.load.five.toFixed(2) + " " + sampler.load.fifteen.toFixed(2)
    }
    return ""
  }

  readonly property bool gpuIsClock: !!sampler.info.gpu && sampler.info.gpu.kind === "intel"

  readonly property string tooltip: {
    var lines = []
    var ids = barMetrics.length ? barMetrics : ["cpu", "memory"]
    for (var i = 0; i < ids.length; i++) lines.push(describe(ids[i]))
    lines.push("Click for details · right-click for " + (terminalCommand.split(" ").pop() || "terminal"))
    return lines.join("\n")
  }

  // ---- Actions.
  function runTerminal() {
    if (terminalCommand !== "" && bar) bar.run(terminalCommand)
    close()
  }

  function endProcess(pid, name) {
    if (killProcess.running) return
    killProcess.target = name
    killProcess.command = ["kill", "-TERM", String(pid)]
    killProcess.running = true
    pendingKill = null
  }

  function showNotice(text, isError) {
    notice = text
    noticeIsError = isError
    noticeTimer.restart()
  }

  // ---- Alerts. Only the first bar's instance notifies, so a second monitor
  //      doesn't double every notification.
  property var criticalSince: ({})
  property var lastAlert: ({})
  readonly property bool primaryInstance: {
    var peers = bar && typeof bar.moduleWidgets === "function" ? bar.moduleWidgets(moduleName) : []
    return !peers || peers.length === 0 || peers[0] === root
  }

  function checkAlerts() {
    if (!alerts || !primaryInstance) return
    var now = Date.now()
    var since = criticalSince, last = lastAlert
    var watched = ["cpu", "memory", "temperature", "storage"]
    for (var i = 0; i < watched.length; i++) {
      var id = watched[i]
      if (level(id) < 2) { since[id] = 0; continue }
      if (!since[id]) since[id] = now
      if (now - since[id] < 30000 || now - (last[id] || 0) < 600000) continue
      last[id] = now
      Quickshell.execDetached(["notify-send", "-a", "System Monitor", "-u", "critical", "-i", "dialog-warning",
        Model.LABELS[id] + " is critical", describe(id)])
    }
    criticalSince = since
    lastAlert = last
  }

  onOpenedChanged: {
    if (!opened) { pendingKill = null; notice = "" }
  }

  Timer { id: noticeTimer; interval: 5000; onTriggered: root.notice = "" }

  Process {
    id: killProcess
    property string target: ""
    stderr: StdioCollector { id: killErr }
    onExited: function(code) {
      if (code === 0) root.showNotice("Asked " + target + " to quit.", false)
      else root.showNotice("Could not end " + target + ": " + (killErr.text.trim().replace(/^.*kill: /, "") || "exit " + code), true)
    }
  }

  IpcHandler {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
    function view(name: string): void {
      if (["overview", "processes", "sensors"].indexOf(name) < 0) return
      root.page = name
      root.open()
    }
    function rescan(): void { sampler.rescan() }
    function inspect(): string {
      return JSON.stringify({
        opened: root.opened, page: root.page, metrics: root.barMetrics, style: root.barStyle,
        needs: Object.keys(root.needs), cpu: sampler.cpu, memory: sampler.memory.percent,
        temperature: sampler.temperature, gpu: sampler.gpu.percent, net: { rx: sampler.net.rx, tx: sampler.net.tx },
        processes: sampler.processes.length, history: sampler.historyLength, gpuKind: sampler.info.gpu ? sampler.info.gpu.kind : null
      })
    }
  }

  // ---- Bar.
  implicitWidth: barButton.implicitWidth
  implicitHeight: barButton.implicitHeight

  readonly property bool vertical: bar ? bar.vertical : false
  readonly property var visibleMetrics: barMetrics.filter(function(id) { return !root.autoHide || root.level(id) > 0 })

  UI.WidgetButton {
    id: barButton
    anchors.fill: parent
    bar: root.bar
    labelVisible: false
    hasVisualContent: true
    tooltipText: root.tooltip
    fixedWidth: root.vertical ? -1 : cells.implicitWidth + Style.space(12)
    fixedHeight: root.vertical ? cells.implicitHeight + Style.space(10) : -1
    onPressed: function(button) {
      if (button === Qt.RightButton) root.runTerminal()
      else if (button === Qt.MiddleButton) { root.page = "processes"; root.open() }
      else root.toggle()
    }
    // The shared tooltip only reads its text on hover; keep it live.
    onTooltipTextChanged: if (tooltipHovered && root.bar) root.bar.showTooltip(barButton, tooltipText)

    Grid {
      id: cells
      anchors.centerIn: parent
      // One column stacks the cells on a vertical bar; otherwise one row.
      columns: root.vertical ? 1 : 64
      columnSpacing: Style.space(10)
      rowSpacing: Style.space(8)

      Repeater {
        id: cellRepeater
        // Nothing to show still leaves an icon to click.
        model: root.visibleMetrics.length ? root.visibleMetrics : ["monitor"]
        delegate: BarCell {}
      }
    }
  }

  component BarCell: Item {
    id: cell
    required property string modelData
    readonly property string metric: modelData
    readonly property int lvl: metric === "monitor" ? 0 : root.level(metric)
    readonly property color base: root.barForeground
    readonly property color toned: root.tone(lvl, base)
    readonly property color fill: lvl > 0 ? toned : (root.accentMode ? root.accent : base)
    readonly property bool showIcon: metric !== "network" || root.barStyle !== "text" || root.vertical
    // Storage changes too slowly for a sparkline, so it keeps a meter there.
    readonly property string style: metric === "monitor" ? "icon"
      : metric === "storage" && root.barStyle === "graph" ? "meter" : root.barStyle
    readonly property real glyph: Style.bar.iconFont

    implicitWidth: layout.implicitWidth
    implicitHeight: layout.implicitHeight

    Grid {
      id: layout
      columns: root.vertical ? 1 : 2
      columnSpacing: Style.space(4)
      rowSpacing: Style.space(2)
      horizontalItemAlignment: Grid.AlignHCenter
      verticalItemAlignment: Grid.AlignVCenter

      Text {
        textFormat: Text.PlainText
        visible: cell.showIcon
        text: Model.ICONS[cell.metric] || Model.ICONS.monitor
        color: cell.style === "icon" || cell.lvl > 0 ? cell.toned : cell.base
        font.family: root.fontFamily
        font.pixelSize: cell.glyph
        renderType: Text.NativeRendering
        Behavior on color { ColorAnimation { duration: 200 } }
      }

      Text {
        textFormat: Text.PlainText
        visible: cell.style === "text" || (root.vertical && cell.style !== "icon")
        text: root.barText(cell.metric, root.vertical)
        color: cell.lvl > 0 ? cell.toned : cell.base
        font.family: root.fontFamily
        font.pixelSize: root.vertical ? Style.font.caption : Style.font.body
        renderType: Text.NativeRendering
        Behavior on color { ColorAnimation { duration: 200 } }
      }

      // Meter: a slim gauge that fills from the bottom (sideways on a vertical bar).
      Rectangle {
        visible: cell.style === "meter"
        width: root.vertical ? Style.space(18) : Math.max(3, Style.space(5))
        height: root.vertical ? Math.max(3, Style.space(4)) : Style.bar.iconCanvas
        radius: Math.min(width, height) / 2
        color: root.alpha(cell.base, 0.16)
        Rectangle {
          readonly property real f: Model.clamp(root.fraction(cell.metric) || 0, 0, 1)
          anchors.left: parent.left
          anchors.bottom: parent.bottom
          width: root.vertical ? Math.max(parent.height, parent.width * f) : parent.width
          height: root.vertical ? parent.height : Math.max(parent.width, parent.height * f)
          radius: parent.radius
          color: cell.fill
          opacity: f > 0.005 ? 1 : 0
          Behavior on height { NumberAnimation { duration: 240; easing.type: Easing.OutCubic } }
          Behavior on width { NumberAnimation { duration: 240; easing.type: Easing.OutCubic } }
        }
      }

      Graph {
        visible: cell.style === "graph"
        width: root.vertical ? Style.space(20) : Style.space(30)
        height: root.vertical ? Style.space(10) : Style.bar.iconCanvas
        values: visible ? root.series(cell.metric) : []
        maxValue: root.seriesMax(cell.metric)
        capacity: Math.min(root.historyLength, 30)
        lineColor: cell.fill
        lineWidth: 1.25
        showBaseline: false
      }
    }
  }

  // ---- Popup.
  UI.KeyboardPanel {
    id: popup
    anchorItem: barButton
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: body
    contentWidth: popup.fittedContentWidth(Style.space(410))
    contentHeight: popup.fittedContentHeight(content.implicitHeight)

    FocusScope {
      id: body
      anchors.fill: parent
      focus: true
      Keys.onEscapePressed: root.pendingKill ? root.pendingKill = null : root.close()
      Keys.onPressed: function(event) {
        var pages = ["overview", "processes", "sensors"]
        var i = pages.indexOf(root.page)
        if (event.key >= Qt.Key_1 && event.key <= Qt.Key_3) root.page = pages[event.key - Qt.Key_1]
        else if (event.key === Qt.Key_Right || event.key === Qt.Key_L || event.key === Qt.Key_Tab) root.page = pages[(i + 1) % 3]
        else if (event.key === Qt.Key_Left || event.key === Qt.Key_H || event.key === Qt.Key_Backtab) root.page = pages[(i + 2) % 3]
        else return
        event.accepted = true
      }

      Flickable {
        id: scroller
        anchors.fill: parent
        anchors.leftMargin: -root.edge
        anchors.rightMargin: -root.edge
        contentWidth: width
        contentHeight: content.implicitHeight
        clip: interactive
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        QQC.ScrollBar.vertical: QQC.ScrollBar { policy: QQC.ScrollBar.AsNeeded }
        Connections { target: root; function onPageChanged() { scroller.contentY = 0 } }

        Column {
          id: content
          x: root.edge
          width: scroller.width - 2 * root.edge
          spacing: Style.space(14)

          UI.PanelHero {
            title: sampler.info.hostname || "System"
            meta: ("Up " + Model.duration(sampler.uptime) + " · " + sampler.load.tasks + " tasks · load "
              + sampler.load.one.toFixed(2)).toUpperCase()
            detail: sampler.info.kernel || ""
            foreground: root.fg
            fontFamily: root.fontFamily
            iconComponent: Component {
              Text {
                textFormat: Text.PlainText
                text: Model.ICONS.monitor
                color: root.tone(Math.max(root.level("cpu"), root.level("memory"), root.level("temperature")), root.accent)
                font.family: root.fontFamily
                font.pixelSize: Style.font.display
              }
            }
            trailingControl: Component {
              UI.PanelActionButton {
                visible: root.terminalCommand !== ""
                iconText: Model.ICONS.terminal
                tooltipText: "Open " + (root.terminalCommand.split(" ").pop() || "terminal")
                focusable: true
                foreground: root.fg
                fontFamily: root.fontFamily
                onClicked: root.runTerminal()
              }
            }
          }

          UI.ButtonGroup {
            width: parent.width
            value: root.page
            focusable: false
            foreground: root.fg
            fontFamily: root.fontFamily
            fontSize: Style.font.bodySmall
            options: [
              { value: "overview", label: "Overview", icon: Model.ICONS.overview },
              { value: "processes", label: "Processes", icon: Model.ICONS.processes },
              { value: "sensors", label: "Sensors", icon: Model.ICONS.sensors }
            ]
            onChanged: function(value) { root.page = value }
          }

          Notice {
            visible: root.notice !== ""
            text: root.notice
            error: root.noticeIsError
          }

          // ---- Overview.
          Column {
            visible: root.page === "overview"
            width: parent.width
            spacing: Style.space(14)

            // CPU
            Column {
              width: parent.width
              spacing: Style.space(6)
              SectionTop {
                icon: Model.ICONS.cpu
                title: "CPU"
                subtitle: sampler.info.model || ""
                value: Model.percent(Math.max(0, sampler.cpu))
                lvl: root.level("cpu")
              }
              Facts {
                text: [Model.frequency(sampler.freq.avg) + " avg", "peak " + Model.frequency(sampler.freq.max),
                  sampler.info.cpuTemp ? root.temp(sampler.temperature) : "", sampler.info.threads + " threads"]
                  .filter(function(t) { return t !== "" && t.indexOf("--") < 0 }).join("  ·  ")
              }
              Graph {
                width: parent.width
                height: Style.space(52)
                values: sampler.history.cpu || []
                maxValue: 100
                capacity: root.historyLength
                lineColor: root.tone(root.level("cpu"), root.graphColor)
              }
              CoreGrid { width: parent.width }
            }

            UI.PanelSeparator { width: parent.width; foreground: root.fg }

            // Memory
            Column {
              width: parent.width
              spacing: Style.space(6)
              SectionTop {
                icon: Model.ICONS.memory
                title: "Memory"
                value: Model.bytes(sampler.memory.used) + " / " + Model.bytes(sampler.memory.total)
                lvl: root.level("memory")
              }
              StackedMeter {
                width: parent.width
                total: sampler.memory.total
                parts: [
                  { value: sampler.memory.used, color: root.tone(root.level("memory"), root.graphColor) },
                  { value: sampler.memory.cache, color: root.alpha(root.graphColor, 0.4) }
                ]
              }
              Legend {
                items: [
                  { label: "Used " + Model.bytes(sampler.memory.used), color: root.tone(root.level("memory"), root.graphColor) },
                  { label: "Cached " + Model.bytes(sampler.memory.cache), color: root.alpha(root.graphColor, 0.4) },
                  { label: "Free " + Model.bytes(sampler.memory.free), color: root.track }
                ]
              }
              Graph {
                width: parent.width
                height: Style.space(36)
                values: sampler.history.memory || []
                maxValue: 100
                capacity: root.historyLength
                lineColor: root.tone(root.level("memory"), root.graphColor)
              }
              MeterRow {
                visible: sampler.memory.swapTotal > 0
                label: "Swap"
                value: Model.bytes(sampler.memory.swapUsed) + " / " + Model.bytes(sampler.memory.swapTotal)
                fraction: sampler.memory.swapPercent / 100
                lvl: root.level("swap")
              }
            }

            UI.PanelSeparator { visible: !!sampler.info.gpu; width: parent.width; foreground: root.fg }

            // GPU
            Column {
              visible: !!sampler.info.gpu
              width: parent.width
              spacing: Style.space(6)
              SectionTop {
                icon: Model.ICONS.gpu
                title: "GPU"
                subtitle: root.gpuIsClock ? "Intel · clock (utilisation needs root)" : sampler.info.gpu ? sampler.info.gpu.kind.toUpperCase() : ""
                value: !root.gpuIsClock ? Model.percent(Math.max(0, sampler.gpu.percent))
                  : sampler.gpu.freq > 0 ? Model.frequency(sampler.gpu.freq) : "Idle"
                lvl: root.level("gpu")
              }
              Graph {
                width: parent.width
                height: Style.space(36)
                values: sampler.history.gpu || []
                maxValue: 100
                capacity: root.historyLength
                lineColor: root.tone(root.level("gpu"), root.graphColor)
              }
              MeterRow {
                visible: sampler.gpu.vramTotal > 0
                label: "VRAM"
                value: Model.bytes(sampler.gpu.vramUsed) + " / " + Model.bytes(sampler.gpu.vramTotal)
                fraction: sampler.gpu.vramTotal > 0 ? sampler.gpu.vramUsed / sampler.gpu.vramTotal : 0
              }
              Facts {
                visible: text !== ""
                text: root.gpuIsClock ? "Ceiling " + Model.frequency(sampler.gpu.maxFreq) + ". 0 MHz means the GPU is asleep."
                  : isFinite(sampler.gpu.temp) && sampler.gpu.temp > 0 ? root.temp(sampler.gpu.temp) : ""
              }
            }

            UI.PanelSeparator { width: parent.width; foreground: root.fg }

            // Network
            Column {
              width: parent.width
              spacing: Style.space(6)
              SectionTop {
                icon: Model.ICONS.network
                title: "Network"
                subtitle: sampler.netInterfaces.join(", ")
                value: Model.ICONS.down + " " + Model.rate(sampler.net.rx, root.bits) + "   " + Model.ICONS.up + " " + Model.rate(sampler.net.tx, root.bits)
              }
              Graph {
                width: parent.width
                height: Style.space(44)
                values: sampler.history.netRx || []
                values2: sampler.history.netTx || []
                capacity: root.historyLength
                lineColor: root.graphColor
                lineColor2: root.fg
              }
              Legend {
                items: [
                  { label: "Download · " + Model.bytes(sampler.net.totalRx) + " since boot", color: root.graphColor },
                  { label: "Upload · " + Model.bytes(sampler.net.totalTx), color: root.fg }
                ]
              }
              Repeater {
                model: sampler.net.interfaces.filter(function(i) { return !i.primary })
                delegate: KeyValue {
                  required property var modelData
                  label: modelData.name
                  value: Model.ICONS.down + " " + Model.rate(modelData.rx, root.bits) + "   " + Model.ICONS.up + " " + Model.rate(modelData.tx, root.bits)
                }
              }
            }

            UI.PanelSeparator { width: parent.width; foreground: root.fg }

            // Disk
            Column {
              width: parent.width
              spacing: Style.space(6)
              SectionTop {
                icon: Model.ICONS.disk
                title: "Disk"
                subtitle: (sampler.info.disks || []).join(", ")
                value: "R " + Model.rate(sampler.disk.read) + "   W " + Model.rate(sampler.disk.write)
              }
              Graph {
                width: parent.width
                height: Style.space(36)
                values: sampler.history.diskRead || []
                values2: sampler.history.diskWrite || []
                capacity: root.historyLength
                lineColor: root.graphColor
                lineColor2: root.fg
              }
              Legend {
                items: [{ label: "Read", color: root.graphColor }, { label: "Write", color: root.fg }]
              }
              StorageList { width: parent.width }
            }
          }

          // ---- Processes.
          Column {
            visible: root.page === "processes"
            width: parent.width
            spacing: Style.space(10)

            Item {
              width: parent.width
              height: sortGroup.implicitHeight
              UI.ButtonGroup {
                id: sortGroup
                value: root.processSort
                focusable: false
                foreground: root.fg
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                options: [{ value: "cpu", label: "CPU" }, { value: "memory", label: "Memory" }]
                onChanged: function(value) { root.processSort = value }
              }
              Text {
                textFormat: Text.PlainText
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: sampler.load.tasks + " tasks · " + sampler.load.running + " running"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }

            Notice {
              visible: root.pendingKill !== null
              text: root.pendingKill ? "End " + root.pendingKill.name + " (" + root.pendingKill.pid + ")? It gets SIGTERM and a chance to save." : ""
              error: true
              actionText: "End"
              secondaryText: "Cancel"
              onAction: root.endProcess(root.pendingKill.pid, root.pendingKill.name)
              onSecondary: root.pendingKill = null
            }

            Item {
              width: parent.width
              height: procHeader.implicitHeight
              Text {
                textFormat: Text.PlainText
                id: procHeader
                anchors.left: parent.left
                anchors.leftMargin: Style.space(8)
                text: "PROCESS"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.letterSpacing: 1
              }
              Text {
                textFormat: Text.PlainText
                anchors.right: parent.right
                anchors.rightMargin: Style.space(8) + Style.space(28)
                text: "CPU      MEMORY"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.letterSpacing: 1
              }
            }

            Column {
              width: parent.width
              spacing: Style.space(2)
              Repeater {
                model: sampler.processes
                delegate: ProcessRow { width: parent ? parent.width : 0 }
              }
              Facts {
                visible: sampler.processes.length === 0
                text: sampler.processError || "Sampling…"
              }
            }

            Facts { text: "CPU is per core, as top counts it: 200% is two cores busy. Middle-click the bar to come straight here." }
          }

          // ---- Sensors.
          Column {
            visible: root.page === "sensors"
            width: parent.width
            spacing: Style.space(10)

            UI.PanelSectionHeader { text: "TEMPERATURES"; foreground: root.fg; fontFamily: root.fontFamily }
            Repeater {
              model: sampler.temps
              delegate: MeterRow {
                required property var modelData
                label: modelData.label
                value: root.temp(modelData.celsius)
                fraction: modelData.celsius / Math.max(1, root.threshold("temperatureCritical", 95))
                lvl: Model.severity(modelData.celsius, root.threshold("temperatureWarning", 80), root.threshold("temperatureCritical", 95))
              }
            }
            Facts { visible: sampler.temps.length === 0; text: "No temperature sensors found." }

            UI.PanelSeparator { visible: sampler.fans.length > 0; width: parent.width; foreground: root.fg }
            UI.PanelSectionHeader { visible: sampler.fans.length > 0; text: "FANS"; foreground: root.fg; fontFamily: root.fontFamily }
            Repeater {
              model: sampler.fans
              delegate: MeterRow {
                required property var modelData
                label: modelData.label.replace(/_/g, " ")
                value: isFinite(modelData.rpm) ? Math.round(modelData.rpm) + " rpm" : "--"
                fraction: modelData.rpm / Math.max(6000, modelData.rpm)
              }
            }

            UI.PanelSeparator { visible: !!sampler.info.battery; width: parent.width; foreground: root.fg }
            UI.PanelSectionHeader { visible: !!sampler.info.battery; text: "POWER"; foreground: root.fg; fontFamily: root.fontFamily }
            KeyValue {
              visible: !!sampler.info.battery
              label: "Battery " + (sampler.power.status || "").toLowerCase()
              value: sampler.power.watts >= 0 ? sampler.power.watts.toFixed(2) + " W" : "--"
            }

            UI.PanelSeparator { width: parent.width; foreground: root.fg }
            UI.PanelSectionHeader { text: "STORAGE"; foreground: root.fg; fontFamily: root.fontFamily }
            StorageList { width: parent.width }

            UI.PanelSeparator { width: parent.width; foreground: root.fg }
            UI.PanelSectionHeader { text: "SYSTEM"; foreground: root.fg; fontFamily: root.fontFamily }
            KeyValue { label: "Processor"; value: sampler.info.model || "--" }
            KeyValue { label: "Threads"; value: String(sampler.info.threads || "--") }
            KeyValue { label: "Kernel"; value: sampler.info.kernel || "--" }
            KeyValue { label: "Uptime"; value: Model.duration(sampler.uptime) }

            UI.Button {
              width: parent.width
              text: "Look for sensors again"
              iconText: Model.ICONS.refresh
              bordered: true
              focusable: true
              fontSize: Style.font.bodySmall
              foreground: root.fg
              fontFamily: root.fontFamily
              onClicked: sampler.rescan()
            }
          }

          Facts {
            horizontalAlignment: Text.AlignHCenter
            text: "Every " + root.intervalMs / 1000 + " s  ·  1 2 3 switch tabs  ·  Esc closes"
          }
        }
      }
    }
  }

  // ---- Pieces.

  // A history line with a soft fill, newest at the right. `values2` adds a
  // second, unfilled line on the same scale (upload, writes).
  component Graph: Canvas {
    id: graph
    property var values: []
    property var values2: null
    property real maxValue: 0           // 0 scales to the largest value shown
    property int capacity: 60
    property color lineColor: root.graphColor
    property color lineColor2: root.fg
    property real lineWidth: 1.5
    property bool showBaseline: true
    renderStrategy: Canvas.Cooperative

    onValuesChanged: requestPaint()
    onValues2Changed: requestPaint()
    onLineColorChanged: requestPaint()
    onWidthChanged: requestPaint()
    onVisibleChanged: if (visible) requestPaint()

    function plot(ctx, list, top, fill, color) {
      if (!list || list.length < 2) return
      var step = width / Math.max(1, capacity - 1)
      var lw = lineWidth
      ctx.beginPath()
      for (var i = 0; i < list.length; i++) {
        var x = width - (list.length - 1 - i) * step
        var y = height - lw - (height - 2 * lw) * Model.clamp(list[i] / top, 0, 1)
        if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y)
      }
      ctx.strokeStyle = color
      ctx.lineWidth = lw
      ctx.lineJoin = "round"
      ctx.stroke()
      if (!fill) return
      ctx.lineTo(width, height)
      ctx.lineTo(width - (list.length - 1) * step, height)
      ctx.closePath()
      var g = ctx.createLinearGradient(0, 0, 0, height)
      g.addColorStop(0, root.alpha(color, 0.32))
      g.addColorStop(1, root.alpha(color, 0.02))
      ctx.fillStyle = g
      ctx.fill()
    }

    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      if (showBaseline) {
        ctx.fillStyle = root.alpha(root.fg, 0.08)
        ctx.fillRect(0, height - 1, width, 1)
      }
      var top = maxValue > 0 ? maxValue : Math.max(1, Model.maxOf(values, 0), Model.maxOf(values2, 0)) * 1.1
      plot(ctx, values, top, true, lineColor)
      plot(ctx, values2, top, false, root.alpha(lineColor2, 0.75))
    }
  }

  // Section title line: icon, name, an optional dim detail, value at the right.
  component SectionTop: Item {
    id: top
    property string icon: ""
    property string title: ""
    property string subtitle: ""
    property string value: ""
    property int lvl: 0
    width: parent ? parent.width : implicitWidth
    implicitHeight: Math.max(topIcon.implicitHeight, topValue.implicitHeight)

    Text {
      textFormat: Text.PlainText
      id: topIcon
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      text: top.icon
      color: root.tone(top.lvl, root.accentMode ? root.accent : root.fg)
      font.family: root.fontFamily
      font.pixelSize: Style.font.icon
    }
    Text {
      textFormat: Text.PlainText
      id: topTitle
      anchors.left: topIcon.right
      anchors.leftMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      text: top.title
      color: root.fg
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      font.bold: true
    }
    Text {
      textFormat: Text.PlainText
      anchors.left: topTitle.right
      anchors.leftMargin: Style.space(8)
      anchors.right: topValue.left
      anchors.rightMargin: Style.space(8)
      anchors.baseline: topTitle.baseline
      text: top.subtitle
      elide: Text.ElideRight
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
    Text {
      textFormat: Text.PlainText
      id: topValue
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      text: top.value
      color: root.tone(top.lvl, root.fg)
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      font.bold: top.lvl > 0
    }
  }

  component Facts: Text {
    textFormat: Text.PlainText
    width: parent ? parent.width : implicitWidth
    wrapMode: Text.Wrap
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
  }

  component KeyValue: RowLayout {
    property string label: ""
    property string value: ""
    width: parent ? parent.width : implicitWidth
    spacing: Style.space(8)
    Text {
      textFormat: Text.PlainText
      Layout.fillWidth: true
      text: parent.label
      elide: Text.ElideRight
      color: root.fg
      opacity: 0.7
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
    Text {
      textFormat: Text.PlainText
      text: parent.value
      color: root.fg
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }

  // Rounded track, the stock Agents panel's meter.
  component Meter: Item {
    id: meter
    property real fraction: 0
    property color color: root.graphColor
    implicitHeight: Math.max(Style.space(4), Math.round(Style.spacing.controlHeight * 0.14))
    Rectangle { anchors.fill: parent; radius: height / 2; color: root.track }
    Rectangle {
      height: parent.height
      radius: height / 2
      width: Math.max(fraction > 0.005 ? height : 0, parent.width * Model.clamp(meter.fraction || 0, 0, 1))
      color: meter.color
      Behavior on width { NumberAnimation { duration: 240; easing.type: Easing.OutCubic } }
    }
  }

  component MeterRow: Column {
    id: mrow
    property string label: ""
    property string value: ""
    property real fraction: 0
    property int lvl: 0
    width: parent ? parent.width : implicitWidth
    spacing: Style.space(4)
    KeyValue { label: mrow.label; value: mrow.value }
    Meter { width: parent.width; fraction: mrow.fraction; color: root.tone(mrow.lvl, root.graphColor) }
  }

  component StackedMeter: Item {
    id: stack
    property real total: 1
    property var parts: []
    implicitHeight: Math.max(Style.space(6), Math.round(Style.spacing.controlHeight * 0.22))
    Rectangle {
      id: stackTrack
      anchors.fill: parent
      radius: height / 2
      color: root.track
      clip: true
      layer.enabled: true    // clip the segments to the rounded track
      Row {
        height: parent.height
        Repeater {
          model: stack.parts
          Rectangle {
            required property var modelData
            height: stackTrack.height
            width: stack.total > 0 ? stackTrack.width * Model.clamp(modelData.value / stack.total, 0, 1) : 0
            color: modelData.color
            Behavior on width { NumberAnimation { duration: 240; easing.type: Easing.OutCubic } }
          }
        }
      }
    }
  }

  component Legend: Flow {
    property var items: []
    width: parent ? parent.width : implicitWidth
    spacing: Style.space(12)
    Repeater {
      model: parent.items
      Row {
        required property var modelData
        spacing: Style.space(5)
        Rectangle {
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(7); height: width; radius: width / 2
          color: modelData.color
        }
        Text {
          textFormat: Text.PlainText
          text: modelData.label
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
    }
  }

  // One bar per logical core; hover shows its number and load.
  component CoreGrid: Item {
    id: grid
    readonly property int count: sampler.cores.length
    readonly property int perRow: count > 16 ? Math.ceil(count / 2) : count
    readonly property real gap: Style.space(3)
    readonly property real barWidth: perRow > 0 ? (width - (perRow - 1) * gap) / perRow : 0
    readonly property real barHeight: Style.space(22)
    visible: count > 0
    implicitHeight: count > 0 ? Math.ceil(count / perRow) * (barHeight + gap) - gap : 0

    Repeater {
      model: sampler.cores
      Item {
        id: core
        required property real modelData
        required property int index
        readonly property int lvl: Model.severity(modelData, root.threshold("cpuWarning", 70), root.threshold("cpuCritical", 90))
        x: (index % grid.perRow) * (grid.barWidth + grid.gap)
        y: Math.floor(index / grid.perRow) * (grid.barHeight + grid.gap)
        width: grid.barWidth
        height: grid.barHeight
        Rectangle { anchors.fill: parent; radius: Math.min(3, width / 3); color: root.track }
        Rectangle {
          anchors.bottom: parent.bottom
          width: parent.width
          height: Math.max(core.modelData > 0.5 ? 2 : 0, parent.height * Model.clamp(core.modelData / 100, 0, 1))
          radius: Math.min(3, width / 3)
          color: root.tone(core.lvl, root.graphColor)
          Behavior on height { NumberAnimation { duration: 240; easing.type: Easing.OutCubic } }
        }
        MouseArea { id: coreMouse; anchors.fill: parent; hoverEnabled: true }
        UI.PanelToolTip {
          visible: coreMouse.containsMouse
          text: "Core " + core.index + " · " + Math.round(core.modelData) + "%"
          fontFamily: root.fontFamily
        }
      }
    }
  }

  component StorageList: Column {
    spacing: Style.space(8)
    Repeater {
      model: sampler.storage
      delegate: MeterRow {
        required property var modelData
        label: modelData.mount + "  " + modelData.fstype
        value: Model.bytes(modelData.used) + " / " + Model.bytes(modelData.used + modelData.avail)
        fraction: modelData.percent / 100
        lvl: Model.severity(modelData.percent, root.threshold("storageWarning", 85), root.threshold("storageCritical", 95))
      }
    }
  }

  component ProcessRow: UI.CursorSurface {
    id: prow
    required property var modelData
    readonly property bool mine: modelData.user === root.user
    implicitHeight: Style.spacing.controlHeight
    foreground: root.fg
    hasCursor: rowMouse.containsMouse || endButton.hot

    MouseArea { id: rowMouse; anchors.fill: parent; hoverEnabled: true; acceptedButtons: Qt.NoButton }

    RowLayout {
      anchors.fill: parent
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(4)
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        Layout.fillWidth: true
        text: prow.modelData.name
        elide: Text.ElideRight
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      Text {
        textFormat: Text.PlainText
        text: prow.modelData.pid + (prow.mine ? "" : " · " + prow.modelData.user)
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
      Text {
        textFormat: Text.PlainText
        Layout.preferredWidth: Style.space(48)
        horizontalAlignment: Text.AlignRight
        text: prow.modelData.cpu.toFixed(1) + "%"
        color: root.tone(Model.severity(prow.modelData.cpu, root.threshold("cpuWarning", 70), root.threshold("cpuCritical", 90)), root.fg)
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: root.processSort === "cpu"
      }
      Text {
        textFormat: Text.PlainText
        Layout.preferredWidth: Style.space(64)
        horizontalAlignment: Text.AlignRight
        // Kernel threads have no memory of their own.
        text: prow.modelData.rss > 0 ? Model.bytes(prow.modelData.rss) : "—"
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: root.processSort === "memory"
      }
      UI.PanelActionButton {
        id: endButton
        property bool hot: false
        // Only your own processes: the rest would need root anyway.
        opacity: prow.mine ? (rowMouse.containsMouse || hot ? 1 : 0) : 0
        enabled: prow.mine && !killProcess.running
        iconText: Model.ICONS.close
        tooltipText: "End " + prow.modelData.name
        foreground: root.urgent
        fontFamily: root.fontFamily
        onHovered: function(on) { hot = on }
        onClicked: root.pendingKill = { pid: prow.modelData.pid, name: prow.modelData.name }
      }
    }
  }

  // A feedback strip, as the stock panels draw them.
  component Notice: UI.CursorSurface {
    id: notice
    property string text: ""
    property bool error: false
    property string actionText: ""
    property string secondaryText: ""
    signal action()
    signal secondary()
    readonly property color toneColor: error ? root.urgent : root.fg

    width: parent ? parent.width : implicitWidth
    implicitHeight: noticeRow.implicitHeight + Style.space(16)
    foreground: toneColor
    bordered: true
    color: root.alpha(toneColor, 0.07)

    RowLayout {
      id: noticeRow
      anchors.fill: parent
      anchors.margins: Style.space(8)
      anchors.leftMargin: Style.space(10)
      spacing: Style.space(8)
      Text {
        textFormat: Text.PlainText
        Layout.fillWidth: true
        text: notice.text
        wrapMode: Text.Wrap
        color: notice.toneColor
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      UI.Button {
        visible: notice.secondaryText !== ""
        text: notice.secondaryText
        focusable: true
        fontSize: Style.font.bodySmall
        foreground: root.fg
        fontFamily: root.fontFamily
        onClicked: notice.secondary()
      }
      UI.Button {
        visible: notice.actionText !== ""
        text: notice.actionText
        bordered: true
        focusable: true
        fontSize: Style.font.bodySmall
        foreground: notice.toneColor
        fontFamily: root.fontFamily
        onClicked: notice.action()
      }
    }
  }
}
