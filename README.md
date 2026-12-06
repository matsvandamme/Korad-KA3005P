# Korad KA3005P control for macOS

A native Mac app, a command-line script and an MCP server for the **Korad KA3005P** bench power supply (0–30 V, 0–5 A) over USB.

![KA3005P app](docs/screenshot.png)

- **App**: live readouts, setpoints, quick voltages, M1–M5 memories, OVP/OCP, live V/I/P charts, CSV logging, step sequences and voltage ramps, soft limits, automatic cut-offs, notifications and a menu bar readout.
- **`ka3005p.py`**: command-line control and a small Python library.
- **`ka3005p_mcp.py`**: MCP server, so Claude (or another MCP client) can read and drive the supply.

Everything uses the standard library only: no Xcode, no pip packages.

## Requirements

- macOS with the Command Line Tools: `xcode-select --install`. Tested on macOS 27; it should work on macOS 14 and later, but that hasn't been tested.
- Python 3 for the script and the MCP server (macOS or Linux)
- The supply connected over USB. No driver is needed; it usually shows up as `/dev/cu.usbmodem…` (macOS) or `/dev/ttyACM…` (Linux)

## The app

```sh
git clone https://github.com/matsvandamme/Korad-KA3005P.git
cd Korad-KA3005P
./build.sh
open /Applications/KA3005P.app
```

`build.sh` builds the app into `build/` and installs it in `/Applications`. If the app is already running it quits it and relaunches the new version, but it refuses while the supply's output is on, because the app's limits and cut-offs would stop watching the output during the swap. Use `--force` to override that, or `--no-install` to only build.

The app connects automatically when it finds the supply; if not, pick the port at the top right and click **Connect**.

- **Setpoints** apply when you press Return or **Set**, never while you type. A decimal comma works.
- **− / +** step the voltage or current by the selected step size (0.01/0.1/1 V, 0.001/0.01/0.1 A); hold to repeat. **Max** jumps to the soft limit; for voltage only while the output is off.
- **Memories**: click M1–M5 to recall (output must be off), right-click to save.
- **OVP / OCP** show `?` until you set them, because the supply doesn't report their state.
- **Chart**: voltage, current and power over 1 min to all history.
- **Sequence**: a list of steps (volts, amps, seconds, output on/off), or use the ramp generator to fill it. Loop and "output off at end" are optional.
- **Safety**: soft max voltage and current, which nothing in the app, API or MCP can exceed, plus cut-offs that switch the output off after a timer, on sustained over-current, or at an Ah or Wh total.
- **Log & API**: CSV logging to `~/Library/Application Support/KA3005P/logs`, and export of the chart history.
- Closing the window keeps the app running in the menu bar. Use **Quit** in the menu bar panel to stop it.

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

Tools: `get_status`, `set_voltage`, `set_current`, `set_output`, `set_protection`, `recall_memory` and `get_history` (the last one needs the app running). Keep the app open while an AI drives the supply: its soft limits and cut-offs then apply to every call. Without the app, only the 30 V / 5 A hardware range is checked.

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
| `POST /output` | `{"on": true}` |
| `POST /protection` | `{"ovp": true, "ocp": false}` (either or both) |
| `POST /recall`, `POST /save` | `{"slot": 1}` |
| `POST /sequence/stop` | `{"output_off": true}` |

Requests from web browsers are refused, and POSTs must be sent as `application/json`.

## Troubleshooting

- **"Resource busy"**: another program has the port open. Only one connection is allowed at a time; quit the app or use the script without `--direct`.
- **The app doesn't connect**: check that the supply shows up with `ls /dev/cu.usbmodem*`, then pick that port and click Connect.
- **Notifications don't appear**: turn them on in the Safety tab, then allow KA3005P in System Settings › Notifications.

## Protocol notes

9600 baud 8N1, and commands have no line terminator (`VSET1:05.00`, `ISET1:0.500`, `OUT1`, `VOUT1?` and so on). Replies have a fixed length, and some firmware adds a stray byte (`0.050K`), so reads take the expected length and discard the rest. The supply drops commands that arrive too close together, so they are sent about 50 ms apart.

## License

MIT, see [LICENSE](LICENSE).
