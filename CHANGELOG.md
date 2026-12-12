# Changelog

## 2.0.0 (2026-12-12)

- The Processes tab is now read-only. Use `btop` or your process manager
  to end a process.
- The Storage metric shows when its configured mount is unavailable instead
  of reporting or alerting on a different filesystem.

## 1.0.0 (2026-11-06)

First release.

- Bar widget with eleven metrics (CPU, memory, swap, CPU temperature, GPU,
  network, disk I/O, storage, power draw, fan, load average) in four styles:
  Values, Meters, Graphs and Icons only.
- Panel with Overview (graphs, per-core load, memory breakdown, interfaces,
  filesystems), Processes (live, sortable, end your own with confirmation)
  and Sensors (every temperature, fans, power, system facts).
- Warning and critical thresholds tint values toward the theme's urgent
  color; optional desktop alerts for sustained critical values.
- Reads `/proc` and `/sys` directly and only what is on screen: about 0.03 %
  of one core with the default bar.
- IPC: `toggle`, `open`, `close`, `view`, `rescan`, `inspect`.
