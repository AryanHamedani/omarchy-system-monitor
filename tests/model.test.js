// node tests/model.test.js — checks Model.js parsers and formatters.
const fs = require("fs")
const path = require("path")
const vm = require("vm")
const assert = require("assert/strict")

const src = fs.readFileSync(path.join(__dirname, "..", "Model.js"), "utf8").replace(/^\.pragma library/m, "")
const M = {}
vm.runInNewContext(src + "\n;Object.assign(out, this)", { out: M })
// Values built in the vm realm have their own prototypes; compare as JSON.
const eq = (actual, expected) => assert.deepEqual(JSON.parse(JSON.stringify(actual)), expected)

// /proc/stat: 10 busy jiffies of 100 -> 10 %, per core too.
const a = M.parseCpuStat("cpu  100 0 100 700 100 0 0 0 0 0\ncpu0 50 0 50 350 50 0 0 0 0 0\nintr 1 2")
const b = M.parseCpuStat("cpu  105 0 105 785 105 0 0 0 0 0\ncpu0 60 0 50 390 50 0 0 0 0 0\nintr 1 2")
assert.equal(a.length, 2)
eq(M.cpuUsage(a, b).map(Math.round), [10, 20])
eq(M.cpuUsage(null, b), [0, 0])

const mem = M.memorySummary(M.parseMeminfo(
  "MemTotal: 1000 kB\nMemFree: 100 kB\nMemAvailable: 600 kB\nBuffers: 50 kB\nCached: 300 kB\nSReclaimable: 50 kB\nShmem: 20 kB\nSwapTotal: 200 kB\nSwapFree: 150 kB\nHugePages_Total: 0"))
assert.equal(mem.used, 400 * 1024)
assert.equal(Math.round(mem.percent), 40)
assert.equal(mem.cache, 500 * 1024)
assert.equal(mem.used + mem.cache + mem.free, mem.total)
assert.equal(M.compactBytes(6.1 * 1073741824), "6.1G")
assert.equal(M.compactBytes(29 * 1073741824), " 29G")
assert.equal(M.compactBytes(512 * 1048576), "512M")
assert.equal(Math.round(mem.swapPercent), 25)

const n1 = M.parseNetDev("Inter-|\n face |\n  wlo1: 1000 5 0 0 0 0 0 0 2000 5 0 0 0 0 0 0\n    lo: 9 1 0 0 0 0 0 0 9 1 0 0 0 0 0 0")
const n2 = M.parseNetDev("Inter-|\n face |\n  wlo1: 3000 5 0 0 0 0 0 0 2500 5 0 0 0 0 0 0\n    lo: 99 1 0 0 0 0 0 0 99 1 0 0 0 0 0 0")
eq(M.rates(n1, n2, ["wlo1"], ["rx", "tx"], 2), { rx: 1000, tx: 250 })
// A counter reset never yields a negative rate.
eq(M.rates(n2, n1, ["wlo1"], ["rx", "tx"], 2), { rx: 0, tx: 0 })

const d = M.parseDiskstats(" 259       0 nvme0n1 10 0 8 0 20 0 16 0 0 0 0")
eq(d.nvme0n1, { read: 8 * 512, write: 16 * 512 })

eq(M.parseLoadavg("1.50 0.75 0.25 3/812 12345"), { one: 1.5, five: 0.75, fifteen: 0.25, running: 3, tasks: 812 })
eq(M.parseCpuFreq("cpu MHz\t\t: 1000.000\ncpu MHz\t\t: 3000.0\n"), { avg: 2000, max: 3000 })

const top = M.parseTop(`top - 17:41:01 up 1 day
Tasks: 1 total

    PID USER      PR  NI    VIRT    RES    SHR S  %CPU  %MEM     TIME+ COMMAND
   1468 aryan     20   0 2649256 179952 139772 S   4.7   0.4  63:04.99 Hyprland
   2000 aryan     20   0 2649256   1.2g 139772 S   0.0  10.0   0:01.00 Web Content
   2001 aryan     20   0    8136   4208   3748 R   0.0   0.0   0:00.01 top`, 5)
assert.equal(top.length, 2)
eq(top[0], { pid: 1468, user: "aryan", rss: 179952 * 1024, cpu: 4.7, mem: 0.4, name: "Hyprland" })
assert.equal(top[1].name, "Web Content")
assert.equal(top[1].rss, 1.2 * 1024 * 1024 * 1024)

const df = M.parseDf("Filesystem Mounted on Type 1B-blocks Used Avail\n/dev/dm-0 / btrfs 1000 250 750\n/dev/dm-0 /home btrfs 1000 250 750\n/dev/nvme0n1p1 /boot vfat 100 50 50\nnone /x tmpfs 0 0 0")
assert.equal(df.length, 2)
assert.equal(df[0].mount, "/")
assert.equal(df[0].percent, 25)
assert.equal(df[1].mount, "/boot")

// A direct df query can see a mount the deduplicated filesystem list omits.
const mountHeader = "1B-blocks Used Avail Mounted on\n"
eq(M.parseStorageMount(mountHeader + " 1000 250 750 /home\n", "/home"),
  { mount: "/home", used: 250, avail: 750, percent: 25 })
eq(M.parseStorageMount(mountHeader + " 500 100 400 /media/Backup Disk\n", "/media/Backup Disk"),
  { mount: "/media/Backup Disk", used: 100, avail: 400, percent: 20 })
assert.equal(M.parseStorageMount(mountHeader + " 1000 250 750 /home\n", "/home/user"), null)
assert.equal(M.parseStorageMount(mountHeader, "/"), null)

assert.equal(M.compactRate(0), "  0B")
assert.equal(M.compactRate(512000), "512K")
assert.equal(M.compactRate(1234567), "1.2M")
assert.equal(M.compactRate(48000000), " 48M")
assert.equal(M.compactRate(999999), "1.0M")
assert.equal(M.compactRate(125000, true), "1.0m")
assert.equal(M.rate(1500), "1.5 KB/s")
assert.equal(M.bytes(1536), "1.5 KiB")
assert.equal(M.temperature(64.4), "64°C")
assert.equal(M.temperature(100, "fahrenheit"), "212°F")
assert.equal(M.temperature(NaN), "--")
assert.equal(M.duration(3 * 3600 + 12 * 60), "3h 12m")
assert.equal(M.duration(2 * 86400 + 3600), "2d 1h")
assert.equal(M.frequency(2345), "2.35 GHz")
assert.equal(M.severity(50, 70, 90), 0)
assert.equal(M.severity(75, 70, 90), 1)
assert.equal(M.severity(95, 70, 90), 2)
assert.equal(M.severity(NaN, 70, 90), 0)

assert.equal(M.sensorLabel("coretemp", "Package id 0"), "CPU package")
assert.equal(M.sensorLabel("nvme", "Composite"), "NVMe")
assert.equal(M.sensorLabel("nvme", "Sensor 1"), "NVMe Sensor 1")
assert.equal(M.sensorLabel("mt7921_phy0", ""), "Wi-Fi")
assert.equal(M.sensorLabel("acpitz", ""), "Motherboard")
assert.equal(M.sensorLabel("weird", "x"), "weird x")

const h = M.pushHistory([1, 2, 3], 4, 3)
eq(h, [2, 3, 4])
eq(M.pushHistory(undefined, 1, 3), [1])
assert.equal(M.maxOf([1, 5, 2], 10), 10)

for (const id of M.METRICS) assert.ok(M.LABELS[id] && M.ICONS[id], "metric " + id + " has a label and icon")

console.log("model tests passed")
