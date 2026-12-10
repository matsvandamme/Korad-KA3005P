<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/vmat-logo-dark.svg">
    <img src="docs/vmat-logo.svg" alt="VMAT" width="96">
  </picture>
</p>

<h1 align="center">KA3005P Control for macOS</h1>

<p align="center">
  Run a <b>Korad KA3005P</b> bench power supply (0–30 V, 0–5 A) from your Mac over USB:<br>
  a native app, a command-line tool, an MCP server for AI assistants, and a local JSON API.
</p>

<p align="center">
  <a href="https://github.com/matsvandamme/Korad-KA3005P/releases/latest"><b>Download</b></a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#the-app">The app</a> ·
  <a href="#command-line-and-python">CLI</a> ·
  <a href="#mcp-server">MCP</a> ·
  <a href="#local-api">API</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-dark.png">
  <img src="docs/screenshot-light.png" alt="The KA3005P app: readouts and controls on the left, live voltage, current and power charts in the middle, and the Measure tool in the panel on the right, with a stretch of the charts selected and measured, and a marker. Shown in demo mode, with a simulated circuit board that keeps hitting the current limit.">
</picture>

> [!WARNING]
> **Safety notice.** Bench power supplies and battery charging can cause fire, burns and damage. The app's limits, cut-offs and charger checks are software aids, not safety devices: they only work while the app runs and is connected, and if it quits or loses USB the supply keeps its last output. You are responsible for your setup; never leave a charge unattended. Provided as is, without warranty (MIT). Korad is a trademark of its owner; this project isn't affiliated with Korad. The app shows the full notice before first use (**Help › Safety Notice**).

## Which supply

<img src="docs/ka3005p.jpg" alt="Korad KA3005P front panel" width="170" align="right">

This project is for the **Korad KA3005P**: a single-channel programmable bench supply, 0–30 V and 0–5 A, controlled over USB. The front panel says *KA3005P PROGRAMMABLE DC POWER SUPPLY 30V 5A*.

It was developed and tested on a unit with firmware **V2.0** (the app shows the model and firmware after it connects). Supplies sold under other names with the same front panel and commands may work, but haven't been tested.

<br clear="right">

## Highlights

| | |
|---|---|
| **Control** | Live readouts, setpoints, quick voltages and currents, M1–M5 memories with an editor, OVP/OCP |
| **Gentle switching** | Soft start and soft end: the voltage ramps up or down over 0.2–60 s |
| **Automation** | Step sequences with a ramp generator, CSV logging, live V/I/P charts |
| **Recordings** | Save the chart history, or a selected stretch, as a CSV file and open it again later, or any log, in its own window with the same charts and measuring tools |
| **Measuring** | Drag across a chart for the min, average and max voltage, current and power of a stretch, with its charge and energy. Named ranges and markers, Jump to Time, and copying the values or the charts as a picture |
| **Battery charging** | CC/CV for Li-ion/LiPo, LiFePO4 and lead-acid, sized from the capacity |
| **Safety** | Soft limits that nothing can exceed, and cut-offs on time, over-current, Ah and Wh |
| **Menu bar** | Live readout with a ⚠︎ while current-limiting, charge and sequence progress, and a panel with a mini chart, setpoints, quick buttons and memories |
| **Integrations** | One-click MCP setup for Claude Code, Codex, Claude Desktop, Cursor and VS Code; webhooks for Slack, Discord, ntfy and Home Assistant; Python CLI and library; local HTTP API |
| **Help and updates** | A guided tour on first launch, a built-in manual, and in-app updates from GitHub releases |
| **Look** | Liquid Glass on the buttons, readouts and chart labels (macOS 26 and later, with a switch to turn it off); follows the macOS light or dark appearance |

Everything uses the standard library only: no Xcode, no pip packages.

## Quick start

1. **Download** `KA3005P-<version>.zip` from [Releases](https://github.com/matsvandamme/Korad-KA3005P/releases/latest), unzip it and move `KA3005P.app` to `/Applications`. It runs on Apple silicon and Intel Macs.
2. **Open it once.** The app isn't signed with an Apple developer certificate, so macOS blocks it the first time: go to **System Settings › Privacy & Security** and click **Open Anyway**. Or clear the download flag in Terminal:
   ```sh
   xattr -d com.apple.quarantine /Applications/KA3005P.app
   ```
3. **Plug in the supply.** No driver is needed. The app finds it and connects by itself, whenever the supply is plugged in, and reconnects if the USB link drops.
4. **Take the tour.** On first launch a short guided tour highlights each part of the app and lets you try it. Skip it if you like; it's in **Help › Take the Tour**, next to the full manual (**Help › KA3005P Help**, ⌘?).

**Requirements:** macOS 14 or later (tested on macOS 27 only; earlier versions should work but haven't been tried). Python 3 for the CLI and the MCP server, on macOS or Linux.

## The app

**No supply at hand?** Click **Try Demo Mode** in the window, or choose **Supply › Demo Mode**, to use the app with a simulated supply: a circuit board that draws bursts of current, a resistor, a Li-ion cell you can charge, a short circuit, or nothing. A **Demo** badge shows while it's on. No real supply is controlled, and no notifications or webhooks are sent. Demo mode isn't offered while a supply is connected.

### The window

The controls are on the left, the charts in the middle, and one tool at a time in a panel on the right. The toolbar has the connection status, the time range, **Go Live**, **Zoom to Fit** and the **Output** switch, and a button at each end to hide the controls or the tool panel. The charts are always in view, so you can watch them while a sequence or a charge runs. Messages from the app appear in a line under the charts.

From macOS 26 the buttons, readouts, chart labels and that message line use Apple's **Liquid Glass**, laid out by the rules of [Liquid Glass UI](https://liquidglass.onemorethink.dev/): glass on controls only, never on whole panels. **Settings › General › Glass look** turns it off for the look of version 3.2. On macOS 14 and 15 the app keeps that look.

### Controls

- **Setpoints** apply when you press Return or **Set**, never while you type. A decimal comma works. **Max** jumps to the soft limit; for voltage only while the output is off.
- **Quick voltage and current** buttons set common values in one click. Choose your own values in **Settings › General**.
- **Undo** (⌘Z) puts the previous setpoint back. It never switches the output, and while the output is on it won't raise the voltage or the current limit.
- **Memories**: click M1–M5 to recall (output off), right-click to save.
- **OVP and OCP**: the supply can't report these, so the app remembers your last choice and sends it every time it connects (the first time: both off). A change made on the front panel is overwritten when the app connects.
- **Soft start** ramps the voltage up from 0 when the output switches on, to limit the inrush into capacitors. **Soft end** ramps it down to 0 before switching off, then puts the setpoint back. Readings and cut-offs keep running during a ramp. Pressing Output again switches off at once, and so do ⌘. and the cut-offs. Neither works with OVP, which would trip during the ramp: soft start is refused and soft end is skipped.
- Closing the window keeps the app running in the menu bar. Use **Quit** in the menu bar panel to stop it.

### Charts and tools

| Part | What it does |
|---|---|
| **Charts** | Voltage, current and power. Drag or swipe to look back (24 h of history, kept across restarts), pinch or ⌘-scroll to zoom, **Go Live** (or End, or double-click) to follow again; hover for exact values. Output on/off, current limiting, cut-offs and breaks in the readings are marked. Right-click a chart to set its vertical scale: from zero, fit to data, or a fixed range |
| **Measure** | What was measured in the stretch you selected on the charts, the ranges you saved and your markers (see below) |
| **Sequence** | A list of steps (volts, amps, seconds, output on/off), filled by hand or by the ramp generator. Optional loop and "output off at end" |
| **Charger** | CC/CV battery charging. Enter the capacity in mAh and pick a rate, and the charge current, end current and time limit are filled in (see below) |
| **Memories** | What's stored in M1–M5, and editing them. Every save is read back to check it |
| **Safety** | Soft max voltage and current, which nothing in the app, API or MCP can exceed, and cut-offs that switch the output off after a timer, on sustained over-current, or at an Ah or Wh total. Changes take effect together when you click **Apply Changes** (or press Return in a field) |

**Measure**, **Sequence**, **Charger**, **Memories** and **Safety** are the tools in the panel on the right; choose one at the top of the panel or with ⌥⌘1 to ⌥⌘5.

### Measuring

- **A stretch of time:** hold Shift and drag across a chart, or click **Measure** (the ruler) in the toolbar and drag. Each chart shows the lowest, average and highest value in the stretch; the voltage chart adds how long it is, the current chart the charge (Ah) and the power chart the energy (Wh and joules). The Measure tool has the full table, with peak-to-peak. Drag an edge to adjust, press Esc to let go. The figures come from the exact readings, with averages weighted by time; a break in the readings is said and not counted.
- **Ranges:** **Save as Range** keeps a selection under a name, marked along the bottom of the charts.
- **Markers:** click **Add Marker** (the flag) in the toolbar, then click a chart, to name that moment; or Option-click a chart. ⇧⌘M marks now. Drag a marker to move it. The Measure tool lists the readings at each marker and the time between them.
- **Getting around:** **Zoom to Selection**, **Jump to Selection** (⌘J) and **Jump to Time…** (⇧⌘J) are in the **Timeline** menu, with everything else the pointer can do on a chart.
- **Copying:** **Edit › Copy Measurement** copies the values as a table that pastes into a spreadsheet; **Copy Charts as Image** copies a picture of the charts with the date and times they span.

Markers and ranges are saved with the chart history, and go with it after 24 hours or when you clear it.

### Recordings and logs

- **Save Recording…** (⌘S) saves everything the charts hold, up to the last 24 hours, as a CSV file, with your markers, ranges and cut-offs in a small `.notes.json` file beside it.
- **Export Selection…** (⇧⌘E) saves only the stretch you selected on a chart, or what the charts show when nothing is selected.
- **Open…** (⌘O) opens a recording or a log in a window of its own, with the same charts and measuring tools: scroll, zoom, hover, measure, add markers and ranges, copy. You can also drag a file onto the charts or the Dock icon, or use **Open With** in Finder. The app doesn't make itself the default for CSV files.
- **Logging** (**File › Start Logging**, ⌥⌘L) writes every reading to a CSV file in `~/Library/Application Support/KA3005P/logs` as it arrives; the toolbar shows **Logging** while it runs. A log opens like a recording.
- **Clear History…** empties the charts and the saved history.

A log and a recording have the same columns: `time`, `elapsed_s`, `set_v`, `set_a`, `volts`, `amps`, `watts`, `mode`, `amp_hours`, `watt_hours` and `joules` (the watt-hours again, in the other unit; it is the last column, so the earlier ones are where they always were).

### Battery charger

- **Chemistries:** Li-ion/LiPo, LiFePO4 and lead-acid, 1–12 cells.
- **How a charge ends:** when the current falls below the end current. It also stops at the time limit.
- **Extras:** pre-charge for deeply discharged lithium cells, and optional float for lead-acid.
- **Refused:** lithium cells below 2.5 V per cell (LiFePO4 2.0 V), as over-discharged.
- **Storage charge (Li-ion/LiPo):** charges to 3.80 V per cell. A cell already above that is left alone, because the supply can't discharge it.
- **Not handled:** multi-cell lithium packs aren't balanced, so use a balance charger for those. NiMH and NiCd aren't supported.

Read the checklist in the panel before your first charge.

### Menu bar and settings

The menu bar shows the voltage and current while the output is on (or watts, volts or just an icon), **⚠︎** while the supply is current-limiting or after a cut-off, and the progress of a charge or sequence. **Right-click it to switch the output off immediately**, from any app. Click it for a panel with the readings, a one-minute chart, setpoints (applied on Return), quick voltage and current buttons, memories, the running charge or sequence with a Stop button, and the Output button.

**Settings** (⌘,) has five panes: **General** (the glass look, launch at login, your own quick buttons), **Menu Bar** (what it shows; hiding the menu bar item or the Dock icon, not both), **Notifications** (on this Mac, and a webhook), **Integrations** (AI assistants and the local API) and **Updates**.

### Keyboard

| Shortcut | Action |
|---|---|
| ⌘. | Output off (at once, skipping soft end) |
| ⌘Z | Undo a setpoint change |
| ⌘1 … ⌘5 | Recall M1 … M5 (output off) |
| ⌥⌘1 … ⌥⌘5 | Show Measure, Sequence, Charger, Memories or Safety |
| ⌃⌘S / ⌥⌘I | Show or hide the controls / the tool panel |
| ← / → / End | Look back / forward in the charts / go back to live |
| ⌘+ / ⌘− | Zoom the charts in / out |
| Shift-drag / Esc | Measure a stretch of a chart / let go of it |
| ⌘J / ⇧⌘J | Jump to the selection / to a time |
| Option-click / ⇧⌘M | Add a marker at that moment / now |
| ⌘C | With the charts in focus: copy the measurement, or the charts as a picture |
| ⌘O / ⌘S | Open a recording or a log / save the chart history as a recording |
| ⇧⌘E / ⌥⌘L | Export the selection (or what the charts show) / start or stop logging |
| ⌘, / ⌘? | Settings / KA3005P Help |

The app follows the macOS light or dark appearance.

### Updates

Once a day the app asks GitHub (`api.github.com`) whether a newer release exists. Apart from a webhook you set up yourself, that is its only connection outside your Mac; you can turn it off in Settings or check by hand with **KA3005P › Check for Updates…**. When there is one, the KA3005P menu and the menu bar panel show **Update to** followed by the version number; choose it to read the release notes and install. It downloads only from this repository's releases, checks that the app inside has the right bundle ID and version, and never installs while the output is on. The app isn't signed by Apple, so that bundle ID and version check is all it can verify.

## Command line and Python

```sh
python3 ka3005p.py status
python3 ka3005p.py set --volts 5 --amps 0.5   # current limit first, then voltage
python3 ka3005p.py on                          # off, likewise
python3 ka3005p.py watch -i 0.5                # live readings until Ctrl-C
python3 ka3005p.py ovp on                      # ocp on|off, likewise
python3 ka3005p.py recall 1                    # save 1..5, likewise
```

While the app is running it owns the USB port, so the script goes through the app automatically, and the app's soft limits apply. With the app closed it talks to the supply directly. Set `KORAD_PORT=/dev/…` or pass `--port` if it picks the wrong device.

As a library:

```python
from ka3005p import open_psu

with open_psu() as psu:
    psu.set_current(0.2)
    psu.set_voltage(3.3)
    psu.output(True)
    print(psu.measure())   # (volts, amps)
```

## MCP server

Let Claude, Codex or another MCP client read and drive the supply. The server is included in the app.

**The easy way:** open **Settings › Integrations** and click **Add** next to Claude Code, Codex, Claude Desktop, Cursor or VS Code, then restart that assistant. Existing configuration files are backed up first (`*.ka3005p-backup`).

**By hand**, with the app in `/Applications`:

```sh
# Claude Code
claude mcp add --scope user ka3005p -- python3 /Applications/KA3005P.app/Contents/Resources/ka3005p_mcp.py
# Codex
codex mcp add ka3005p -- python3 /Applications/KA3005P.app/Contents/Resources/ka3005p_mcp.py
```

For Claude Desktop (`~/Library/Application Support/Claude/claude_desktop_config.json`) and Cursor (`~/.cursor/mcp.json`):

```json
{ "mcpServers": { "ka3005p": { "command": "python3", "args": ["/Applications/KA3005P.app/Contents/Resources/ka3005p_mcp.py"] } } }
```

Assistants started from the Dock may not find `python3` on their PATH; use its full path (`which python3`) if the server doesn't start. From a clone of this repository, point at `ka3005p_mcp.py` in the clone instead.

| Tools | Needs the app? |
|---|---|
| `get_status`, `set_voltage`, `set_current`, `set_output`, `set_protection`, `recall_memory` | No |
| `get_history`, `get_statistics`, `run_sequence`, `stop_sequence`, `read_memories`, `write_memory`, `start_charge`, `stop_charge`, `measure_resistance`, `trace_iv` | Yes |

- **Sequences and charges** return immediately; follow them with `get_status`.
- **`measure_resistance` and `trace_iv`** need an explicit power limit, which is never exceeded. They switch the output on themselves, then always switch it off and restore the setpoints afterwards.

Keep the app open while an AI drives the supply: its soft limits and cut-offs then apply to every call. Without the app, only the 30 V / 5 A hardware range is checked.

## Webhooks

The app can send events to a URL: Slack, Discord, ntfy, or JSON for Home Assistant, n8n and similar. Set it up in **Settings › Webhook** and click **Send Test**. Events: cut-offs, current limiting, the output switching off unexpectedly, charge and sequence results, a lost USB connection, and optionally the output switching on and off. JSON messages look like this:

```json
{"event": "charge_complete", "title": "Charge complete", "message": "current fell below 60 mA (1180 mAh)",
 "time": "2026-12-06T21:48:02Z", "device": "KORADKA3005PV2.0", "output": false, "mode": "OFF",
 "volts": 0, "amps": 0, "set_volts": 4.2, "set_amps": 0.6}
```

## Local API

The app serves JSON on `http://127.0.0.1:53005`, reachable from this Mac only (set `KA3005P_API_PORT` to change the port):

```sh
curl http://127.0.0.1:53005/status
curl -X POST -H 'Content-Type: application/json' -d '{"volts": 5, "amps": 0.5}' http://127.0.0.1:53005/set
```

<details>
<summary>All endpoints</summary>

| Endpoint | Body |
|---|---|
| `GET /status` | (`"demo": true` while the simulated supply of demo mode is in use; the energy total is given as `watt_hours` and as `joules`) |
| `GET /history?seconds=60` | (up to about 500 samples, keeping short current peaks) |
| `GET /stats?seconds=60` | min, max, mean and RMS of volts, amps and watts, plus mAh, Wh and joules, from every reading |
| `POST /set` | `{"volts": 5, "amps": 0.5}` (either or both) |
| `POST /output` | `{"on": true}` (soft start applies when switching on, off is immediate; `"soft": true/false` overrides) |
| `POST /protection` | `{"ovp": true, "ocp": false}` (either or both) |
| `POST /recall`, `POST /save` | `{"slot": 1}` |
| `GET /memories`, `POST /memories/read` | (read needs the output off) |
| `POST /memory` | `{"slot": 5, "volts": 5, "amps": 0.5}` (output off) |
| `POST /sequence/run` | `{"steps": [{"volts": 5, "amps": 0.5, "seconds": 10}], "loop": false, "output_off_at_end": true}` |
| `POST /sequence/stop` | `{"output_off": true}` |
| `POST /charge/start` | `{"chemistry": "li-ion", "cells": 1, "amps": 0.5, "end_amps": 0.05, "max_hours": 4}` |
| `POST /charge/stop` | |

</details>

Requests from web browsers are refused, and POSTs must be sent as `application/json`.

## Accuracy and limitations

- **Current readings at low currents:** they read 0 below about 4 mA, and 1–3 mA low below about 30 mA. This comes from the supply's own readback, measured on a KA3005P V2.0. Low-current readings, energy totals and resistance measurements inherit it; `measure_resistance` reports its uncertainty.
- **No exact 0 V:** at a 0 V setpoint the supply still drives a few millivolts, enough for about 25 mA through a short.
- **Charger testing so far:** the pre-charge, constant-current and constant-voltage stages ran on a 1S LiPo, and the over-discharge refusal was tested with shorted leads. The end-current termination and storage charging haven't been tested on hardware yet.
- **Lithium charge voltage:** check once with a multimeter that the terminals really sit at the charge voltage. The supply's voltage setting isn't calibrated for charging accuracy.

## Troubleshooting

- **"Resource busy":** another program has the port open. Only one connection is allowed at a time; quit the app, or use the script without `--direct`.
- **The app doesn't connect:** check that the supply is switched on and shows up with `ls /dev/cu.usbmodem*`. The app recognises it by its USB IDs (vendor `0x0416`, product `0x5011`) or a port named `usbmodemNT…`, and only ever opens that port, so other boards are left alone.
- **The front panel doesn't respond:** the supply locks its panel while it's controlled over USB. Quit KA3005P to use the front panel; if it stays locked, unplug the USB cable.
- **Notifications don't appear:** turn them on in **Settings › Notifications**, then allow KA3005P in **System Settings › Notifications**.

## Build from source

Needs the Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/matsvandamme/Korad-KA3005P.git
cd Korad-KA3005P
./build.sh
open /Applications/KA3005P.app
```

`build.sh` builds the app into `build/` and installs it in `/Applications`. If the app is already running, it quits it and relaunches the new version. It refuses while the supply's output is on, because the app's limits and cut-offs would stop watching the output during the swap. Options: `--force` overrides that, `--no-install` only builds, and `--release` makes a universal zip.

`./test.sh` builds and runs the small test programs in `Tests/`.

To run a test copy beside the installed app, start the built app with `KA3005P_DEMO=1`: it starts in demo mode with its own settings, logs folder and API port (53999), and never looks at the serial ports. `KA3005P_DEMO_LOAD=battery` chooses the simulated load, `KA3005P_DEMO_HISTORY=24` starts with a day of made-up readings, and `KA3005P_COUNT_REDRAWS=1` makes `/status` report how often each main view was redrawn.

```sh
./build.sh --no-install
open -n build/KA3005P.app --env KA3005P_DEMO=1
```

## Protocol notes

- **Serial settings:** 9600 baud 8N1. Commands have no line terminator (`VSET1:05.00`, `ISET1:0.500`, `OUT1`, `VOUT1?` and so on).
- **Replies:** they have a fixed length, and some firmware adds a stray byte (`0.050K`), so reads take the expected length and discard the rest.
- **Timing:** the supply drops commands that arrive too close together, so they are sent about 50 ms apart.

## License

MIT, see [LICENSE](LICENSE). Made by VMAT.
