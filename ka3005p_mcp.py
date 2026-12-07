#!/usr/bin/env python3
"""MCP server (stdio) for the Korad KA3005P. Standard library only.

Register with Claude Code:

    claude mcp add ka3005p -- python3 /path/to/ka3005p_mcp.py

Goes through KA3005P.app when it's running (its soft limits and cut-offs then
apply), otherwise opens the serial port directly for each call. Logs go to
stderr; stdout carries only the JSON-RPC stream.
"""

import json
import math
import signal
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from ka3005p import DEFAULT_PORT, KA3005P, AppClient, app_status  # noqa: E402

# A plain SIGTERM would skip the finally blocks that switch the output off.
signal.signal(signal.SIGTERM, lambda *_: sys.exit("terminated"))

SERVER_INFO = {"name": "ka3005p", "version": "1.4.0"}
INSTRUCTIONS = (
    "Controls a Korad KA3005P bench power supply (0-30 V, 0-5 A, one channel). "
    "Call get_status before changing anything. Set the current limit before raising the voltage, "
    "and only turn the output on once the setpoints suit what is connected."
)
LIMITS_NOTE = ("Soft limits set in KA3005P.app apply when the app is running; "
               "otherwise only the 30 V / 5 A hardware range is enforced.")

TOOLS = [
    {
        "name": "get_status",
        "description": "Read the supply: measured volts/amps/watts, setpoints, output on/off and CV/CC mode. "
                       "When KA3005P.app is running it also reports Ah/Wh totals, soft limits and OVP/OCP state.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "set_voltage",
        "description": "Set the voltage setpoint. If the output is ON, the terminal voltage changes immediately. "
                       + LIMITS_NOTE,
        "inputSchema": {"type": "object", "properties": {"volts": {"type": "number", "minimum": 0, "maximum": 30}},
                        "required": ["volts"]},
    },
    {
        "name": "set_current",
        "description": "Set the current limit. If the output is ON, it takes effect immediately. " + LIMITS_NOTE,
        "inputSchema": {"type": "object", "properties": {"amps": {"type": "number", "minimum": 0, "maximum": 5}},
                        "required": ["amps"]},
    },
    {
        "name": "set_output",
        "description": "Turn the output ON or OFF. ON energizes the terminals and whatever is connected to them: "
                       "check the setpoints with get_status first. Through KA3005P.app, switching on uses its soft start "
                       "setting (pass soft=false to skip it) and switching off is immediate (pass soft=true for its "
                       "soft end). A ramp runs after the call returns; get_status shows it under 'ramp'.",
        "inputSchema": {"type": "object", "properties": {"on": {"type": "boolean"}, "soft": {"type": "boolean"}},
                        "required": ["on"]},
    },
    {
        "name": "set_protection",
        "description": "Turn over-voltage (OVP) and/or over-current (OCP) protection on or off. With protection on, "
                       "the supply switches its output off when the set voltage/current is exceeded, "
                       "instead of regulating.",
        "inputSchema": {"type": "object", "properties": {"ovp": {"type": "boolean"}, "ocp": {"type": "boolean"}}},
    },
    {
        "name": "recall_memory",
        "description": "Load the voltage and current setpoints stored in memory M1-M5. The output must be off.",
        "inputSchema": {"type": "object", "properties": {"slot": {"type": "integer", "minimum": 1, "maximum": 5}},
                        "required": ["slot"]},
    },
    {
        "name": "get_history",
        "description": "Recent measurements as [unix_time, volts, amps] rows (up to 500, downsampled) over the "
                       "last N seconds. Needs KA3005P.app running, since the app keeps the history.",
        "inputSchema": {"type": "object", "properties": {"seconds": {"type": "number", "minimum": 1, "default": 60}}},
    },
]


APP_NOTE = " Needs KA3005P.app running."
STEP_SCHEMA = {
    "type": "object",
    "properties": {
        "volts": {"type": "number", "minimum": 0, "maximum": 30},
        "amps": {"type": "number", "minimum": 0, "maximum": 5},
        "seconds": {"type": "number", "exclusiveMinimum": 0},
        "output": {"type": "boolean", "default": True},
    },
    "required": ["volts", "amps", "seconds"],
}

TOOLS += [
    {
        "name": "get_statistics",
        "description": "Min/max/mean/RMS voltage, current and power, plus charge (mAh) and energy (Wh), over the last "
                       "N seconds, from every reading the app took in that time." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {"seconds": {"type": "number", "minimum": 1}},
                        "required": ["seconds"]},
    },
    {
        "name": "run_sequence",
        "description": "Run a list of steps (volts, amps, seconds, output on/off) one after another. Replaces the "
                       "sequence in the app's Sequence panel and returns immediately; poll get_status to follow it. "
                       "Energizes the terminals." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {
            "steps": {"type": "array", "items": STEP_SCHEMA, "minItems": 1, "maxItems": 1000},
            "loop": {"type": "boolean", "default": False},
            "output_off_at_end": {"type": "boolean", "default": True}},
            "required": ["steps"]},
    },
    {
        "name": "stop_sequence",
        "description": "Stop a running sequence. The output is switched off unless output_off is false." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {"output_off": {"type": "boolean", "default": True}}},
    },
    {
        "name": "read_memories",
        "description": "Read memories M1-M5. The supply can only show a memory by recalling it, so the output must "
                       "be off; the current setpoints are restored afterwards." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "write_memory",
        "description": "Store volts and amps in memory M1-M5 (overwrites it) and read it back to verify. Output must "
                       "be off; the current setpoints are restored afterwards." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {
            "slot": {"type": "integer", "minimum": 1, "maximum": 5},
            "volts": {"type": "number", "minimum": 0, "maximum": 30},
            "amps": {"type": "number", "minimum": 0, "maximum": 5}},
            "required": ["slot", "volts", "amps"]},
    },
    {
        "name": "start_charge",
        "description": "Start a CC/CV battery charge: constant current until the battery reaches the chemistry's "
                       "charge voltage (Li-ion 4.20, LiFePO4 3.65, lead-acid 2.40 V per cell), then constant voltage "
                       "until the current falls below end_amps. Returns immediately; follow it with get_status "
                       "(charger field). Only use with a battery the user has confirmed is connected, with the "
                       "chemistry, cell count and currents they gave. The output must be off. Lithium cells below "
                       "2.5 V per cell (LiFePO4 2.0 V) are refused as over-discharged. storage=true charges Li-ion "
                       "to 3.80 V per cell instead, and stops if the cell is already above that (the supply can't "
                       "discharge). Multi-cell lithium packs aren't balanced. NiMH/NiCd are not supported." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {
            "chemistry": {"type": "string", "enum": ["li-ion", "lifepo4", "lead-acid"]},
            "cells": {"type": "integer", "minimum": 1, "maximum": 12, "description": "cells in series"},
            "amps": {"type": "number", "exclusiveMinimum": 0, "maximum": 5, "description": "charge current"},
            "end_amps": {"type": "number", "minimum": 0.03, "description": "end when current falls below this"},
            "max_hours": {"type": "number", "minimum": 0.1, "maximum": 48},
            "float": {"type": "boolean", "default": False, "description": "lead-acid only: hold at float voltage"},
            "storage": {"type": "boolean", "default": False, "description": "li-ion only: charge to 3.80 V/cell"}},
            "required": ["chemistry", "cells", "amps", "end_amps", "max_hours"]},
    },
    {
        "name": "stop_charge",
        "description": "Stop a running charge and switch the output off." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "measure_resistance",
        "description": "Measure a resistor connected to the terminals. Energizes it with at most max_watts "
                       "(required: pick it from the part's power rating; never exceeded), at the highest current that "
                       "allows, and reports V/I there. The output must be off; it "
                       "is switched off and the setpoints are restored afterwards. Takes about 10 s. Accuracy is "
                       "limited by the supply's 1 mA current readback: a few percent at tens of mA." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {
            "max_watts": {"type": "number", "exclusiveMinimum": 0, "maximum": 20}},
            "required": ["max_watts"]},
    },
    {
        "name": "trace_iv",
        "description": "Sweep the voltage from v_start to v_stop and record the current at each point, for an IV "
                       "curve of a diode, LED, lamp or motor. current_limit caps the current (an LED: e.g. 0.02 A); "
                       "v_stop × current_limit must not exceed max_watts (required). The output must be off; it is "
                       "switched off and the setpoints restored afterwards. About 1 s per point." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {
            "v_start": {"type": "number", "minimum": 0, "maximum": 30},
            "v_stop": {"type": "number", "minimum": 0, "maximum": 30},
            "points": {"type": "integer", "minimum": 2, "maximum": 40},
            "current_limit": {"type": "number", "exclusiveMinimum": 0, "maximum": 5},
            "max_watts": {"type": "number", "exclusiveMinimum": 0, "maximum": 50}},
            "required": ["v_start", "v_stop", "points", "current_limit", "max_watts"]},
    },
]


def app():
    s = app_status()
    if s is None:
        raise RuntimeError("this tool needs KA3005P.app running")
    if not s["connected"]:
        raise RuntimeError("KA3005P.app is running but not connected to the supply")
    return AppClient(), s


def settle_read(psu, wait=1.0, reads=2, gap=0.5):
    """Readings after the app has polled a few times since the last change."""
    time.sleep(wait)
    out = []
    for k in range(reads):
        if k:
            time.sleep(gap)
        s = psu.call("GET", "/status")
        if not s["output"]:
            raise RuntimeError(f"the output switched off ({s.get('last_trip') or 'not by this tool'})")
        out.append(s)
    return out


def energized(psu, status, body):
    """Run body() with the output on from a known-off state; always switch off and restore setpoints."""
    if status["output"]:
        raise RuntimeError("turn the output off first: this tool switches it on itself")
    if status["sequence"]["running"] or status["charger"]["active"]:
        raise RuntimeError("a sequence or charge is running")
    v0, a0 = status["set_volts"], status["set_amps"]
    try:
        result = body()
    finally:
        psu.output(False, soft=False)
    # Restoring can be refused (e.g. old setpoints above a soft limit); don't lose the result over it.
    try:
        psu.call("POST", "/set", {"amps": a0, "volts": v0})
    except RuntimeError as e:
        result["restore_warning"] = f"couldn't restore the setpoints {v0} V / {a0} A: {e}"
    return result


def statistics(psu, seconds):
    # KA3005P.app 2.11 and later work this out from every reading in the window.
    try:
        s = psu.call("GET", f"/stats?seconds={seconds}")
    except RuntimeError as e:
        if "Unknown endpoint" not in str(e):
            raise
    else:
        def mmm(q):
            return {k: round(q[k], 6) for k in ("min", "max", "mean", "rms")}
        out = {"duration_s": round(s["duration_s"], 1), "samples": s["samples"], "volts": mmm(s["volts"]),
               "amps": mmm(s["amps"]), "watts": mmm(s["watts"]), "mah": round(s["mah"], 3), "wh": round(s["wh"], 5),
               "joules": round(s["wh"] * 3600, 2)}
        if s["gaps"]:
            out["note"] = f"{s['gaps']} break(s) in the readings in this window; their time is left out of the averages"
        return out
    # An older app: from its thinned history.
    rows = psu.history(seconds)["samples"]
    if len(rows) < 2:
        raise RuntimeError("not enough readings in that window")
    t = [r[0] for r in rows]
    v = [r[1] for r in rows]
    i = [r[2] for r in rows]
    p = [a * b for a, b in zip(v, i)]
    ah = sum(i[k] * (t[k + 1] - t[k]) for k in range(len(t) - 1)) / 3600
    wh = sum(p[k] * (t[k + 1] - t[k]) for k in range(len(t) - 1)) / 3600

    def mmm(x):
        return {"min": min(x), "max": max(x), "mean": round(sum(x) / len(x), 6)}

    return {"duration_s": round(t[-1] - t[0], 1), "samples": len(rows), "volts": mmm(v), "amps": mmm(i),
            "watts": mmm(p), "mah": round(ah * 1000, 3), "wh": round(wh, 5), "joules": round(wh * 3600, 2),
            "note": "the app keeps up to ~500 points per window, keeping each bucket's highest current"}


def measure_resistance(psu, status, max_watts):
    max_v, max_a = status["limits"]["max_volts"], status["limits"]["max_amps"]

    def avg(reads, key):
        return sum(r[key] for r in reads) / len(reads)

    def body():
        # Probe with VSET × ISET ≤ max_watts, so the power is capped whatever the resistance.
        i_probe = min(0.1, max_a)
        v_probe = min(max_v, max_watts / i_probe)
        psu.call("POST", "/set", {"amps": i_probe, "volts": v_probe})
        psu.output(True, soft=False)
        probe = settle_read(psu, reads=1)[0]
        if probe["amps"] < 0.004:
            return {"result": f"open circuit or above ~{v_probe / 0.004:.0f} Ω (current below the 4 mA readback floor "
                              f"at {probe['volts']:.2f} V)"}
        r0 = probe["volts"] / probe["amps"]
        # Highest current the power budget allows, within the soft limits. r0 runs high (the
        # readback is a few mA low at small currents), so the cap is VSET × ISET ≤ max_watts
        # itself, not a margin on r0: if the part is lower than r0, the supply goes into CC.
        def at_budget(r_est):
            v = min(max_v, math.sqrt(max_watts * r_est) * 0.92)  # margin keeps it in CV if r_est is a bit high
            psu.call("POST", "/set", {"amps": min(max_a, max_watts / v), "volts": v})
            return v, settle_read(psu, reads=3)
        # The estimate from the small probe current runs high; refine it once at the higher current.
        v_hi, hi = at_budget(r0)
        v_hi, hi = at_budget(avg(hi, "volts") / max(avg(hi, "amps"), 0.001))
        psu.call("POST", "/set", {"volts": v_hi / 2})
        lo = settle_read(psu, reads=3)
        v1, i1, v2, i2 = avg(lo, "volts"), avg(lo, "amps"), avg(hi, "volts"), avg(hi, "amps")
        r_ratio = v2 / i2
        r_slope = (v2 - v1) / (i2 - i1) if abs(i2 - i1) >= 0.002 else None
        # ±0.5 mA rounding plus the readback's low bias, measured on a V2.0 at ≤1.5 mA above
        # 20 mA (about 3 mA at 6 mA, so the bias isn't constant and the slope doesn't cancel it).
        unc = r_ratio * (0.002 / i2 + 0.01 / v2)
        return {
            "resistance_ohm": round(r_ratio, 2),
            "ratio_at_full_ohm": round(r_ratio, 2),
            "two_point_slope_ohm": round(r_slope, 2) if r_slope else None,
            "estimated_uncertainty_ohm": round(unc, 1),
            "points": {"high": [round(v2, 3), round(i2, 4)], "low": [round(v1, 3), round(i1, 4)]},
            "max_dissipation_w": round(v2 * i2, 3),
            "mode_at_high": hi[-1]["mode"],
            "note": "resistance_ohm is V/I at the highest current, where the current readback's error is "
                    "smallest. The two-point slope is a cross-check: the readback bias shrinks as the current "
                    "rises, so the slope reads low; a large difference beyond that means a non-linear part "
                    "(e.g. heating) or too little current.",
        }

    return energized(psu, status, body)


def trace_iv(psu, status, a):
    v_start, v_stop, n = float(a["v_start"]), float(a["v_stop"]), int(a["points"])
    i_lim, max_w = float(a["current_limit"]), float(a["max_watts"])
    if max(v_start, v_stop) * i_lim > max_w:
        raise ValueError(f"max(v) × current_limit = {max(v_start, v_stop) * i_lim:.2f} W exceeds max_watts")

    def body():
        psu.call("POST", "/set", {"amps": i_lim, "volts": v_start})
        psu.output(True, soft=False)
        rows = []
        for k in range(n):
            v = v_start + (v_stop - v_start) * k / (n - 1)
            psu.call("POST", "/set", {"volts": round(v, 2)})
            s = settle_read(psu, wait=0.9, reads=1)[0]
            rows.append([round(v, 2), s["volts"], s["amps"], s["mode"]])
        return {"columns": ["set_volts", "volts", "amps", "mode"], "rows": rows,
                "note": "current readback has 1 mA steps and reads 0 below ~4 mA; CC means the current limit was hit"}

    return energized(psu, status, body)


def call_app_tool(name, a):
    psu, status = app()
    if name == "get_statistics":
        return statistics(psu, float(a["seconds"]))
    if name == "run_sequence":
        return psu.call("POST", "/sequence/run", {"steps": a["steps"], "loop": bool(a.get("loop", False)),
                                                  "output_off_at_end": bool(a.get("output_off_at_end", True))})
    if name == "stop_sequence":
        return psu.call("POST", "/sequence/stop", {"output_off": bool(a.get("output_off", True))})
    if name == "read_memories":
        return psu.call("POST", "/memories/read", {})
    if name == "write_memory":
        return psu.call("POST", "/memory", {"slot": int(a["slot"]), "volts": float(a["volts"]), "amps": float(a["amps"])})
    if name == "start_charge":
        body = {k: a[k] for k in ("chemistry", "cells", "amps", "end_amps", "max_hours")}
        body["float"] = bool(a.get("float", False))
        body["storage"] = bool(a.get("storage", False))
        return psu.call("POST", "/charge/start", body)
    if name == "stop_charge":
        return psu.call("POST", "/charge/stop", {})
    if name == "measure_resistance":
        return measure_resistance(psu, status, float(a["max_watts"]))
    if name == "trace_iv":
        return trace_iv(psu, status, a)
    raise ValueError(f"unknown tool {name!r}")


APP_TOOLS = {t["name"] for t in TOOLS[7:]}


def log(*args):
    print(*args, file=sys.stderr, flush=True)


def backend():
    s = app_status()
    if s is not None:
        if not s["connected"]:
            raise RuntimeError("KA3005P.app is running but not connected to the supply")
        return AppClient(), "app"
    return KA3005P(DEFAULT_PORT), "direct"


def snapshot(psu, via):
    if via == "app":
        s = psu.call("GET", "/status")
        if s.get("demo"):
            s["via"] = "KA3005P.app in DEMO MODE: a simulated supply, no real supply is being controlled"
        else:
            s["via"] = "KA3005P.app (soft limits apply)"
        return s
    vset, iset = psu.setpoints()
    vout, iout = psu.measure()
    st = psu.status()
    return {
        "via": "direct serial (only the 30 V / 5 A hardware range is enforced)",
        "set_volts": vset,
        "set_amps": iset,
        "volts": vout,
        "amps": iout,
        "watts": round(vout * iout, 4),
        "output": st["output"],
        "mode": st["mode"] if st["output"] else "OFF",
    }


def call_tool(name, args):
    if name in APP_TOOLS:
        return call_app_tool(name, args)
    if name == "get_history":
        if app_status() is None:
            raise RuntimeError("get_history needs KA3005P.app running (the app keeps the history)")
        return AppClient().history(float(args.get("seconds", 60)))

    psu, via = backend()
    with psu:
        if name == "get_status":
            pass
        elif name == "set_voltage":
            psu.set_voltage(float(args["volts"]))
        elif name == "set_current":
            psu.set_current(float(args["amps"]))
        elif name == "set_output":
            psu.output(bool(args["on"]), soft=args.get("soft"))
            if via == "direct":
                time.sleep(0.2)  # let the output settle before measuring
        elif name == "set_protection":
            if "ovp" not in args and "ocp" not in args:
                raise ValueError("give ovp and/or ocp")
            if "ovp" in args:
                psu.ovp(bool(args["ovp"]))
            if "ocp" in args:
                psu.ocp(bool(args["ocp"]))
        elif name == "recall_memory":
            if via == "direct" and psu.status()["output"]:
                raise RuntimeError("turn the output off before recalling a memory")
            psu.recall(int(args["slot"]))
            if via == "direct":
                time.sleep(0.1)
        else:
            raise ValueError(f"unknown tool {name!r}")
        return snapshot(psu, via)


def handle(method, params):
    if method == "initialize":
        return {
            "protocolVersion": params.get("protocolVersion", "2025-06-18"),
            "capabilities": {"tools": {}},
            "serverInfo": SERVER_INFO,
            "instructions": INSTRUCTIONS,
        }
    if method == "ping":
        return {}
    if method == "tools/list":
        return {"tools": TOOLS}
    if method == "tools/call":
        try:
            out = call_tool(params["name"], params.get("arguments") or {})
            return {"content": [{"type": "text", "text": json.dumps(out, indent=2)}], "isError": False}
        except Exception as e:  # reported to the model as a tool error, not a protocol error
            log(f"{params.get('name')}: {e}")
            return {"content": [{"type": "text", "text": f"Error: {e}"}], "isError": True}
    raise LookupError(method)


def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def main():
    log("ka3005p MCP server ready")
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            send({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}})
            continue
        if "id" not in msg:
            continue  # notification, e.g. notifications/initialized
        try:
            result = handle(msg.get("method"), msg.get("params") or {})
            send({"jsonrpc": "2.0", "id": msg["id"], "result": result})
        except LookupError:
            send({"jsonrpc": "2.0", "id": msg["id"],
                  "error": {"code": -32601, "message": f"Method not found: {msg.get('method')}"}})
        except Exception as e:
            send({"jsonrpc": "2.0", "id": msg["id"], "error": {"code": -32603, "message": str(e)}})


if __name__ == "__main__":
    main()
