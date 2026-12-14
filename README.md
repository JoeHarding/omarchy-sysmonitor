# omarchy-sysmonitor

A native [Omarchy](https://omarchy.org/) Quickshell system monitor plugin (`jwh.sysmonitor`) with live CPU, RAM, GPU, and thermal micro-meters in the bar and a rich inspection panel.

## Features

- **Bar display modes:** `meters`, `vitals`, `power`, and `minimal`
- **Panel tabs:**
  - **Overview** — interactive history sparklines (CPU, Temp, GPU, Memory, Power), vital tiles, thermal/fan/power sensors, and live disk & network I/O
  - **Cores** — per-core live utilization heatmap / equalizer
  - **Processes** — top processes sorted by CPU or memory with quick inspection
- **Fast & dependency-free collector** (`collect.sh`) reading directly from `/proc` and `/sys/class/hwmon`
- Follows your active Omarchy theme, accent, warning, and urgent colors automatically

## Controls

- **Left-click** — open / close the system monitor panel
- **Right-click / scroll wheel** — cycle bar display mode
- **Middle-click** — launch `btop`

## Install

```bash
omarchy plugin add https://github.com/JoeHarding/omarchy-sysmonitor.git --enable
```

## Configuration

Set your preferred bar mode with:

```bash
omarchy bar set jwh.sysmonitor barMode power
```

Valid modes: `meters`, `vitals`, `power`, `minimal`.

## License

MIT
