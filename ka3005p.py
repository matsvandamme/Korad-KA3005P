#!/usr/bin/env python3
"""Control a Korad KA3005P bench power supply over its USB virtual COM port.

Standard library only (termios), so no pyserial needed. macOS/Linux.

    python3 ka3005p.py status
    python3 ka3005p.py set --volts 5 --amps 0.5
    python3 ka3005p.py on | off
    python3 ka3005p.py watch --interval 0.5
    python3 ka3005p.py recall 1

While KA3005P.app is running it owns the serial port, so this script goes
through the app's local API instead (and the app's soft limits apply).
Pass --direct to insist on the serial port.

As a library:

    from ka3005p import open_psu
    with open_psu() as psu:
        psu.set_voltage(3.3)
        print(psu.measure())
"""

import argparse
import fcntl
import glob
import json
import os
import select
import sys
import termios
import time
import tty
import urllib.error
import urllib.request

def find_port():
    """$KORAD_PORT, else the only USB modem port, else one that looks like a Korad (usbmodemNT…)."""
    if os.environ.get("KORAD_PORT"):
        return os.environ["KORAD_PORT"]
    ports = sorted(glob.glob("/dev/cu.usbmodem*") + glob.glob("/dev/ttyACM*"))
    if len(ports) == 1:
        return ports[0]
    korad = [p for p in ports if "usbmodemNT" in p]
    return korad[0] if korad else None


DEFAULT_PORT = find_port()
API_URL = os.environ.get("KA3005P_API", "http://127.0.0.1:53005")
MAX_VOLTS = 30.0
MAX_AMPS = 5.0  # rated maximum (the firmware would accept up to 5.100 A)
# The firmware drops commands that arrive back-to-back.
COMMAND_GAP = 0.05


class KA3005P:
    """Direct serial connection."""

    def __init__(self, port=DEFAULT_PORT, timeout=0.5):
        if not port:
            raise OSError("no supply found; plug it in, or pass --port / set KORAD_PORT")
        self.port = port
        self.timeout = timeout
        self.fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
        # Exclusive access, so the app and this script can't both talk at once.
        fcntl.ioctl(self.fd, termios.TIOCEXCL)
        tty.setraw(self.fd)
        attrs = termios.tcgetattr(self.fd)
        attrs[4] = attrs[5] = termios.B9600  # ispeed, ospeed; raw mode already set 8N1
        termios.tcsetattr(self.fd, termios.TCSANOW, attrs)
        self._drain()

    def close(self):
        os.close(self.fd)

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    # Low-level I/O. Commands have no terminator and replies arrive in fragments.

    def _drain(self, idle=0.05):
        while select.select([self.fd], [], [], idle)[0]:
            if not os.read(self.fd, 256):
                break

    def _write(self, cmd):
        os.write(self.fd, cmd.encode("ascii"))
        time.sleep(COMMAND_GAP)

    def query(self, cmd, length=None):
        """Send a query; read `length` bytes, or until the line goes quiet."""
        self._drain()
        os.write(self.fd, cmd.encode("ascii"))
        buf = b""
        deadline = time.monotonic() + self.timeout
        while length is None or len(buf) < length:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([self.fd], [], [], remaining)[0]:
                break
            buf += os.read(self.fd, 256)
        # Some firmware appends a stray byte (e.g. "0.050K"); swallow it.
        self._drain()
        time.sleep(COMMAND_GAP)
        if length is not None and len(buf) < length:
            raise TimeoutError(f"{cmd!r}: expected {length} bytes, got {buf!r}")
        return buf[:length] if length else buf

    # High-level API

    def identify(self):
        return self.query("*IDN?").decode("ascii", "replace").strip()

    def set_voltage(self, volts):
        if not 0 <= volts <= MAX_VOLTS:
            raise ValueError(f"voltage must be 0..{MAX_VOLTS} V")
        self._write(f"VSET1:{volts:05.2f}")

    def set_current(self, amps):
        if not 0 <= amps <= MAX_AMPS:
            raise ValueError(f"current must be 0..{MAX_AMPS} A")
        self._write(f"ISET1:{amps:05.3f}")

    def output(self, on, soft=None):
        # No soft start/end without the app: the supply switches at once.
        self._write("OUT1" if on else "OUT0")

    def ovp(self, on):
        self._write("OVP1" if on else "OVP0")

    def ocp(self, on):
        self._write("OCP1" if on else "OCP0")

    def recall(self, slot):
        if slot not in range(1, 6):
            raise ValueError("memory slot must be 1..5")
        self._write(f"RCL{slot}")

    def save(self, slot):
        if slot not in range(1, 6):
            raise ValueError("memory slot must be 1..5")
        self._write(f"SAV{slot}")

    def setpoints(self):
        return float(self.query("VSET1?", 5)), float(self.query("ISET1?", 5))

    def measure(self):
        return float(self.query("VOUT1?", 5)), float(self.query("IOUT1?", 5))

    def status(self):
        s = self.query("STATUS?", 1)[0]
        return {
            "mode": "CV" if s & 0x01 else "CC",
            "beep": bool(s & 0x10),
            "locked": not s & 0x20,
            "output": bool(s & 0x40),
            "raw": s,
        }


class AppClient:
    """Same interface as KA3005P, through the running KA3005P.app's local API."""

    def __init__(self, url=API_URL, timeout=5):
        self.url = url
        self.timeout = timeout

    def close(self):
        pass

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    def call(self, method, path, body=None):
        data = None if body is None else json.dumps(body).encode()
        req = urllib.request.Request(self.url + path, data=data, method=method,
                                     headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            try:
                msg = json.load(e).get("error", str(e))
            except ValueError:
                msg = str(e)
            raise RuntimeError(msg) from None

    def identify(self):
        return self.call("GET", "/status")["idn"]

    def set_voltage(self, volts):
        self.call("POST", "/set", {"volts": volts})

    def set_current(self, amps):
        self.call("POST", "/set", {"amps": amps})

    def output(self, on, soft=None):
        """soft: use the app's soft start/end settings; the call returns once a ramp has begun.
        Default: soft start when switching on, off at once."""
        body = {"on": bool(on)}
        if soft is not None:
            body["soft"] = bool(soft)
        self.call("POST", "/output", body)

    def ovp(self, on):
        self.call("POST", "/protection", {"ovp": bool(on)})

    def ocp(self, on):
        self.call("POST", "/protection", {"ocp": bool(on)})

    def recall(self, slot):
        self.call("POST", "/recall", {"slot": slot})

    def save(self, slot):
        self.call("POST", "/save", {"slot": slot})

    def setpoints(self):
        s = self.call("GET", "/status")
        return s["set_volts"], s["set_amps"]

    def measure(self):
        s = self.call("GET", "/status")
        return s["volts"], s["amps"]

    def status(self):
        s = self.call("GET", "/status")
        return {"mode": s["mode"] if s["output"] else "CV", "output": s["output"]}

    def history(self, seconds=60):
        return self.call("GET", f"/history?seconds={seconds}")


def app_status(url=API_URL):
    """The app's /status, or None if KA3005P.app isn't running."""
    try:
        with urllib.request.urlopen(url + "/status", timeout=0.3) as r:
            return json.load(r)
    except (OSError, ValueError):
        return None


def open_psu(port=DEFAULT_PORT, direct=False):
    """Use KA3005P.app if it's running, else open the serial port."""
    if not direct:
        s = app_status()
        if s is not None:
            if not s["connected"]:
                raise RuntimeError("KA3005P.app is running but not connected to the supply; "
                                   "connect it in the app, or quit the app")
            return AppClient()
    return KA3005P(port)


def print_status(psu):
    vset, iset = psu.setpoints()
    vout, iout = psu.measure()
    st = psu.status()
    out = f"ON ({st['mode']})" if st["output"] else "OFF"
    print(f"Output : {out}")
    print(f"Set    : {vset:6.2f} V  {iset:6.3f} A")
    print(f"Actual : {vout:6.2f} V  {iout:6.3f} A  {vout * iout:6.2f} W")


def main(argv=None):
    ap = argparse.ArgumentParser(description="Korad KA3005P control")
    ap.add_argument("--port", default=DEFAULT_PORT, help="serial device (env KORAD_PORT)")
    ap.add_argument("--direct", action="store_true", help="use the serial port even if KA3005P.app is running")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("id", help="print instrument identity")
    sub.add_parser("status", help="setpoints, measurements and output state")
    p_set = sub.add_parser("set", help="change voltage and/or current limit")
    p_set.add_argument("--volts", "-v", type=float)
    p_set.add_argument("--amps", "-a", type=float)
    sub.add_parser("on", help="enable output")
    sub.add_parser("off", help="disable output")
    for name in ("ovp", "ocp"):
        p = sub.add_parser(name, help=f"over-{'voltage' if name == 'ovp' else 'current'} protection on/off")
        p.add_argument("state", choices=["on", "off"])
    for name in ("recall", "save"):
        p = sub.add_parser(name, help=f"{name} setpoints {'from' if name == 'recall' else 'to'} memory M1-M5")
        p.add_argument("slot", type=int, choices=range(1, 6))
    p_watch = sub.add_parser("watch", help="print measurements until Ctrl-C")
    p_watch.add_argument("--interval", "-i", type=float, default=1.0)
    args = ap.parse_args(argv)

    try:
        psu = open_psu(args.port, args.direct)
    except (OSError, RuntimeError) as e:
        sys.exit(f"ka3005p: {e}")

    with psu:
        if args.cmd == "id":
            print(psu.identify())
        elif args.cmd == "status":
            print_status(psu)
        elif args.cmd == "set":
            if args.volts is None and args.amps is None:
                ap.error("set needs --volts and/or --amps")
            if args.amps is not None:
                psu.set_current(args.amps)
            if args.volts is not None:
                psu.set_voltage(args.volts)
            print_status(psu)
        elif args.cmd in ("on", "off"):
            psu.output(args.cmd == "on")
            time.sleep(0.2)  # let the output settle before measuring
            print_status(psu)
        elif args.cmd in ("ovp", "ocp"):
            getattr(psu, args.cmd)(args.state == "on")
            print(f"{args.cmd.upper()} {args.state}")
        elif args.cmd == "recall":
            psu.recall(args.slot)
            time.sleep(0.1)
            print_status(psu)
        elif args.cmd == "save":
            psu.save(args.slot)
            print(f"Saved setpoints to M{args.slot}")
        elif args.cmd == "watch":
            try:
                while True:
                    v, i = psu.measure()
                    mode = psu.status()["mode"]
                    print(f"{time.strftime('%H:%M:%S')}  {v:6.2f} V  {i:6.3f} A  {v * i:6.2f} W  {mode}", flush=True)
                    time.sleep(args.interval)
            except KeyboardInterrupt:
                pass


if __name__ == "__main__":
    sys.exit(main())
