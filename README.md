# System Monitor for Omarchy

[![test](https://github.com/AryanHamedani/omarchy-system-monitor/actions/workflows/test.yml/badge.svg)](https://github.com/AryanHamedani/omarchy-system-monitor/actions/workflows/test.yml)
[![release](https://img.shields.io/github/v/release/AryanHamedani/omarchy-system-monitor)](https://github.com/AryanHamedani/omarchy-system-monitor/releases)
[![license](https://img.shields.io/github/license/AryanHamedani/omarchy-system-monitor)](LICENSE)

Live system resources in the Omarchy bar, and a panel with graphs, per-core
load, top processes and every sensor the machine has. It draws only with the
current theme's colors, so it matches every Omarchy theme and follows theme
switches live. With the panel closed it uses **about 0.03 % of one CPU core**.

![The panel's Overview, Processes and Sensors tabs](preview.png)

- **Native.** Built on Omarchy's own panel kit, so it opens, animates and
  handles the keyboard like Omarchy's built-in panels.
- **Cheap.** Counters are read straight from `/proc` and `/sys` inside the
  shell. No helper process runs per update, and only what is on screen is read.
- **Customizable.** Eleven bar metrics in any order, four bar styles, units,
  thresholds, colors and the update rate, all from Setup › Plugins.
- **Honest numbers.** Per-process CPU comes from `top` (the last moment), not
  `ps` (the process's lifetime average); memory used, cached and free add up
  to the total; an Intel GPU shows its clock, labelled as a clock, because its
  utilisation needs root.

## Install

From the [Omarchy plugin marketplace](https://omarchyplugins.com), or:

```bash
omarchy plugin add https://github.com/AryanHamedani/omarchy-system-monitor --enable
```

It lands in the right section of the bar. Move it with
`omarchy bar move io.github.aryanhamedani.system-monitor --section left`, or
from Setup › Bar.

Update with `omarchy plugin update io.github.aryanhamedani.system-monitor`.

## Remove

```bash
omarchy plugin remove io.github.aryanhamedani.system-monitor
```

This takes it off the bar and deletes its folder. The plugin writes no files of
its own anywhere else, so nothing is left behind.

## Requirements

Omarchy 4 (Quattro) or later. Everything else comes with Omarchy:

| Used for | Program | Package |
|---|---|---|
| Finding sensors, once at startup | `jq` | jq |
| Processes tab | `top` | procps-ng |
| Storage | `df` | coreutils |
| Alerts (off by default) | `notify-send` | libnotify |
| NVIDIA GPUs only | `nvidia-smi` | nvidia-utils |

Icons are from JetBrainsMono Nerd Font, Omarchy's default font. The plugin
makes no network connections and needs no root.

## What it shows

**In the bar**, any of: CPU, memory, swap, CPU temperature, GPU, network
(down/up), disk I/O, storage, power draw, fan and load average, in four
styles: **Values**, **Meters**, **Graphs** (sparklines) or **Icons only**
(tinted by load). Hover for a summary. Works on top, bottom, left and right bars.

![The four bar styles: Values, Meters, Graphs and Icons only](docs/bar-styles.png)

**In the panel** (left-click; `1` `2` `3` switch tabs, `Esc` closes):

- **Overview**: CPU graph, clock and per-core bars; memory used / cached /
  free and swap; GPU; network graph per interface (VPN tunnels listed
  separately); disk read/write graph and space per filesystem.
- **Processes**: the top processes by CPU or memory, live. Hover one of
  yours to end it (SIGTERM, after a confirmation). Other users' and system
  processes can't be ended from here.
- **Sensors**: every temperature, fans, battery draw, storage, system facts.

Right-click runs `btop` (configurable). Middle-click opens Processes.

Values turn toward the theme's urgent color at the warning threshold and
fully urgent at critical. Optional alerts notify when CPU, memory,
temperature or storage stays critical for 30 seconds.

## Cost

Each update reads only what is on screen: the bar's metrics, plus the open
tab's while the panel is open. Graphs for metrics that aren't in the bar
therefore start filling when the panel opens. Measured on an i7-13620H: the
default three bar metrics use **about 0.03 % of one core** (10 ms of CPU per
30 s); all eleven at once, about 0.3 %. Programs run only where the kernel has
no file:

| Program | When |
|---|---|
| `bin/discover` | once at startup, to find the sensors (about 80 ms) |
| `df` | every 30 s, while storage is on screen |
| `top` | each update, while the Processes tab is open |
| `nvidia-smi` | one streaming process, while an NVIDIA GPU is on screen |

## Settings

Setup › Plugins › System Monitor, or the entry in `~/.config/omarchy/shell.json`:

```json
{
  "id": "io.github.aryanhamedani.system-monitor",
  "metrics": ["cpu", "memory", "temperature", "network"],
  "style": "Meters",
  "interval": 2
}
```

| Key | Default | |
|---|---|---|
| `metrics` | `["cpu","memory","temperature"]` | bar metrics, in order: `cpu` `memory` `swap` `temperature` `gpu` `network` `disk` `storage` `power` `fan` `load` |
| `style` | `Values` | `Values`, `Meters`, `Graphs`, `Icons only` |
| `colorMode` | `Accent` | `Accent` draws meters and graphs in the theme accent; `Monochrome` in its foreground |
| `interval` | `2` | seconds between updates (1–10) |
| `historySeconds` | `120` | how far back the graphs go |
| `memoryDisplay` | `Percent` | or `Used` (e.g. `6.1G`) |
| `networkInterface` | `""` | empty adds up physical interfaces; name one to watch only it |
| `networkUnits` | `Bytes` | or `Bits` |
| `temperatureUnit` | `Celsius` | or `Fahrenheit` |
| `storageMount` | `/` | mount the bar's Storage metric reports |
| `cpuWarning` / `cpuCritical` | `70` / `90` | percent; also used for GPU and load per thread |
| `memoryWarning` / `memoryCritical` | `80` / `92` | percent; also used for swap |
| `temperatureWarning` / `temperatureCritical` | `80` / `95` | °C |
| `storageWarning` / `storageCritical` | `85` / `95` | percent |
| `processCount` | `8` | rows on the Processes tab |
| `autoHide` | `false` | hide each bar metric until it reaches its warning level |
| `alerts` | `false` | desktop notification on sustained critical values |
| `terminalCommand` | `omarchy-launch-or-focus-tui btop` | right-click command |

Metrics for hardware the machine doesn't have (no fan, no battery, no GPU)
are left out of the bar rather than shown as `--`.

## Hardware notes

- **Intel GPUs** expose no utilisation without root, so the GPU metric is the
  current clock against its maximum, labelled as a clock. AMD reports real
  utilisation and VRAM; NVIDIA works through `nvidia-smi`. Tested on Intel;
  the AMD and NVIDIA paths follow their kernel and driver documentation, and
  reports from those machines are welcome.
- CPU temperature is the package sensor (`coretemp`, `k10temp`, `zenpower`,
  or the `x86_pkg_temp` thermal zone).
- Network totals count physical interfaces only, so traffic through a VPN
  tunnel isn't counted twice; tunnels appear as their own rows in the panel.
- After plugging in hardware, run `rescan` (below) or use the button on the
  Sensors tab.

## IPC

```bash
omarchy-shell io.github.aryanhamedani.system-monitor toggle
omarchy-shell io.github.aryanhamedani.system-monitor view processes   # overview | processes | sensors
omarchy-shell io.github.aryanhamedani.system-monitor rescan           # after plugging in hardware
omarchy-shell io.github.aryanhamedani.system-monitor inspect          # current readings as JSON
```

Bind the toggle to a key in `~/.config/hypr/bindings.lua` to open the panel
from the keyboard.

## Development

An installed copy is a git checkout of this repository, so you can work in
`~/.config/omarchy/plugins/io.github.aryanhamedani.system-monitor` directly:

```bash
node tests/model.test.js       # parsers and formatters
node tests/plaintext.test.js   # all text renders as plain text
bin/discover | jq              # what was found on this machine
omarchy plugin validate .
```

Saving a file reloads the plugin. `Model.js` holds every parser and formatter
as plain functions, `Sampler.qml` the reading, and `Panel.qml` the bar and the
panel. Bug reports and pull requests are welcome; please include
`bin/discover | jq` output for hardware issues.

## License

[MIT](LICENSE) © 2026 Aryan Hamedani
