#!/usr/bin/env python3
"""MCP server (stdio) for the Korad KA3005P. Standard library only.

Register with Claude Code:

    claude mcp add ka3005p -- python3 /path/to/ka3005p_mcp.py

Goes through KA3005P.app when it's running (its soft limits and cut-offs then
apply), otherwise opens the serial port directly for each call. Logs go to
stderr; stdout carries only the JSON-RPC stream.
"""

import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from ka3005p import DEFAULT_PORT, KA3005P, AppClient, app_status  # noqa: E402

SERVER_INFO = {"name": "ka3005p", "version": "1.0.0"}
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
                       "check the setpoints with get_status first.",
        "inputSchema": {"type": "object", "properties": {"on": {"type": "boolean"}}, "required": ["on"]},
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
            psu.output(bool(args["on"]))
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
