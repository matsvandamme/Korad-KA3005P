# Korad KA3005P control for macOS

A native Mac app, a command-line script and an MCP server for the **Korad KA3005P** bench power supply (0–30 V, 0–5 A) over USB.

![KA3005P app](docs/screenshot.png)

- **App**: live readouts, setpoints, quick voltages and currents, an M1–M5 memory editor, OVP/OCP, beeper, soft start and soft end, live V/I/P charts, CSV logging, step sequences and voltage ramps, a CC/CV battery charger, soft limits, automatic cut-offs, notifications, keyboard shortcuts and a menu bar readout.
- **`ka3005p.py`**: command-line control and a small Python library.
- **`ka3005p_mcp.py`**: MCP server, so Claude (or another MCP client) can read and drive the supply, run sequences and charges, and measure resistors and IV curves.

Everything uses the standard library only: no Xcode, no pip packages.

## Requirements

- macOS 14 or later. Tested on macOS 27 only; earlier versions should work but haven't been tried.
- Python 3 for the script and the MCP server (macOS or Linux)
- The supply connected over USB. No driver is needed; it usually shows up as `/dev/cu.usbmodem…` (macOS) or `/dev/ttyACM…` (Linux)

## The app

### Download

Get `KA3005P-<version>.zip` from [Releases](https://github.com/matsvandamme/Korad-KA3005P/releases), unzip it and move `KA3005P.app` to `/Applications`. It runs on Apple silicon and Intel Macs.

The app isn't signed with an Apple developer certificate, so macOS blocks it the first time. Open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**. Or clear the download flag in Terminal:

```sh
xattr -d com.apple.quarantine /Applications/KA3005P.app
```

### Build from source

Needs the Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/matsvandamme/Korad-KA3005P.git
cd Korad-KA3005P
./build.sh
open /Applications/KA3005P.app
```

`build.sh` builds the app into `build/` and installs it in `/Applications`. If the app is already running it quits it and relaunches the new version, but it refuses while the supply's output is on, because the app's limits and cut-offs would stop watching the output during the swap. Use `--force` to override that, `--no-install` to only build, or `--release` for a universal zip.

### Using it

The app connects automatically when it finds the supply; if not, pick the port at the top right and click **Connect**.

- **Setpoints** apply when you press Return or **Set**, never while you type. A decimal comma works. **Max** jumps to the soft limit; for voltage only while the output is off.
- **Memories**: click M1–M5 to recall (output must be off), right-click to save. The **Memories** tab shows what's stored in each slot and lets you edit them; every save is read back to check it.
- **OVP, OCP and the beeper** (Supply › Turn Beeper On/Off): the supply can't report these, so the app remembers your last choice and sends it every time it connects (the first time: OVP off, OCP off, beeper on). A change made on the front panel is overwritten when the app connects.
- **Soft start** ramps the voltage up from 0 over 0.2–60 s when the output switches on, to limit the inrush into capacitors. **Soft end** ramps it down to 0 before switching off, then puts the setpoint back. Readings and cut-offs keep running during a ramp; pressing Output again switches off at once, and so do ⌘. and the cut-offs. Neither works with OVP, which would trip during the ramp: soft start is refused and soft end is skipped.
- **Chart**: voltage, current and power over 1 min to all history.
- **Sequence**: a list of steps (volts, amps, seconds, output on/off), or use the ramp generator to fill it. Loop and "output off at end" are optional.
- **Charger**: CC/CV charging for Li-ion/LiPo, LiFePO4 and lead-acid (1–12 cells). Enter the capacity in mAh and pick a rate, and it fills in the charge current, end current and time limit. It ends when the current falls below a threshold, with pre-charge for deeply discharged lithium cells, a time limit and optional float for lead-acid. Lithium cells below 2.5 V per cell (LiFePO4 2.0 V) are refused as over-discharged. Li-ion/LiPo can also be charged to storage level (3.80 V per cell); a cell already above that is left alone, because the supply can't discharge it. Multi-cell lithium packs aren't balanced, so use a balance charger for those. NiMH and NiCd aren't supported. Read the checklist in the tab before the first charge.
- **Safety**: changes take effect together when you click **Apply changes** (or press Return in a field); until then the tab shows "Safety •". Soft max voltage and current, which nothing in the app, API or MCP can exceed, plus cut-offs that switch the output off after a timer, on sustained over-current, or at an Ah or Wh total.
- **Log & API**: CSV logging to `~/Library/Application Support/KA3005P/logs`, and export of the chart history.
- Closing the window keeps the app running in the menu bar. Use **Quit** in the menu bar panel to stop it.

### Keyboard

| Shortcut | Action |
|---|---|
| ⌘. | Output off (at once, skipping soft end) |
| ⌘⇧O | Output on/off |
| ⌘E / ⌘⇧E | Edit voltage / current |
| ⌘1 … ⌘5 | Recall M1 … M5 (output off) |

## Command line

```sh
python3 ka3005p.py status
python3 ka3005p.py set --volts 5 --amps 0.5   # current limit first, then voltage
python3 ka3005p.py on                          # off, likewise
python3 ka3005p.py watch -i 0.5                # live readings until Ctrl-C
python3 ka3005p.py ovp on                      # ocp on|off, likewise
python3 ka3005p.py recall 1                    # save 1..5, likewise
```

While the app is running it owns the USB port, so the script goes through the app automatically (and the app's soft limits apply). With the app closed it talks to the supply directly. Set `KORAD_PORT=/dev/…` or pass `--port` if it picks the wrong device.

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

Register it with Claude Code:

```sh
claude mcp add ka3005p -- python3 /full/path/to/ka3005p_mcp.py
```

Basic tools, which also work without the app: `get_status`, `set_voltage`, `set_current`, `set_output`, `set_protection` and `recall_memory`.

These need the app running: `get_history`, `get_statistics`, `run_sequence`, `stop_sequence`, `read_memories`, `write_memory`, `set_beep`, `start_charge`, `stop_charge`, `measure_resistance` and `trace_iv`. Sequences and charges return immediately; follow them with `get_status`. `measure_resistance` and `trace_iv` switch the output on themselves, need an explicit power limit, and always switch it off and restore the setpoints afterwards.

Keep the app open while an AI drives the supply: its soft limits and cut-offs then apply to every call. Without the app, only the 30 V / 5 A hardware range is checked.

## Local API

The app serves JSON on `http://127.0.0.1:53005`, reachable from this Mac only (set `KA3005P_API_PORT` to change the port):

```sh
curl http://127.0.0.1:53005/status
curl -X POST -H 'Content-Type: application/json' -d '{"volts": 5, "amps": 0.5}' http://127.0.0.1:53005/set
```

| Endpoint | Body |
|---|---|
| `GET /status` | |
| `GET /history?seconds=60` | |
| `POST /set` | `{"volts": 5, "amps": 0.5}` (either or both) |
| `POST /output` | `{"on": true}` (soft start applies when switching on, off is immediate; `"soft": true/false` overrides) |
| `POST /protection` | `{"ovp": true, "ocp": false}` (either or both) |
| `POST /recall`, `POST /save` | `{"slot": 1}` |
| `POST /beep` | `{"on": false}` |
| `GET /memories`, `POST /memories/read` | (read needs the output off) |
| `POST /memory` | `{"slot": 5, "volts": 5, "amps": 0.5}` (output off) |
| `POST /sequence/run` | `{"steps": [{"volts": 5, "amps": 0.5, "seconds": 10}], "loop": false, "output_off_at_end": true}` |
| `POST /sequence/stop` | `{"output_off": true}` |
| `POST /charge/start` | `{"chemistry": "li-ion", "cells": 1, "amps": 0.5, "end_amps": 0.05, "max_hours": 4}` |
| `POST /charge/stop` | |

Requests from web browsers are refused, and POSTs must be sent as `application/json`.

## Troubleshooting

- **"Resource busy"**: another program has the port open. Only one connection is allowed at a time; quit the app or use the script without `--direct`.
- **The app doesn't connect**: check that the supply shows up with `ls /dev/cu.usbmodem*`, then pick that port and click Connect.
- **Notifications don't appear**: turn them on in the Safety tab, then allow KA3005P in System Settings › Notifications.

## Protocol notes

9600 baud 8N1, and commands have no line terminator (`VSET1:05.00`, `ISET1:0.500`, `OUT1`, `VOUT1?` and so on). Replies have a fixed length, and some firmware adds a stray byte (`0.050K`), so reads take the expected length and discard the rest. The supply drops commands that arrive too close together, so they are sent about 50 ms apart.

## License

MIT, see [LICENSE](LICENSE).
