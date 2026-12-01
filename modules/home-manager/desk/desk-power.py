"""Battery, charge limit and power presets for the Quickshell power panel.

Watches UPower (the battery and OnBattery) and the power profiles service
(tuned-ppd, or power-profiles-daemon) on the system bus, and makes the
panel's two calls: set the active profile, and turn the charge limit on or
off.

stdout: one JSON object per line, a full snapshot every time one changes:
  {"ok": true, "error": null,
   "onBattery": bool,            UPower OnBattery
   "percent": float,             the battery's Percentage
   "state": str,                 charging, discharging, empty, fully-charged,
                                 pending-charge, pending-discharge, unknown
   "timeToEmpty": s, "timeToFull": s,   0 = unknown
   "warningLevel": str,          none, discharging, low, critical, action,
                                 unknown
   "thresholdSupported": bool,   ChargeThresholdSupported
   "limited": bool,              ChargeThresholdEnabled (false while topping up)
   "endThreshold": %, "startThreshold": %,
   "cycles": n,                  ChargeCycles, -1 unknown
   "capacity": float,            battery health in %
   "energyFull": Wh,             what the battery holds when full now; 0 unknown
   "energyFullDesign": Wh,       what it held new; 0 unknown
   "profile": str | null,        ActiveProfile; null with no profiles service
   "profiles": [str],            the service's profile names; [] with none
   "sysfsCapacity": % | null}    with --sysfs-capacity only: the battery's
                                 `capacity` in sysfs, read whenever UPower's
                                 battery changes; null when unreadable
  With no UPower or no battery: {"ok": false, "error": "<why>"} and nothing
  else meaningful.
  A failed command prints one extra line:
  {"event": "error", "cmd": "<the line>", "message": "<D-Bus error text>"}
stdin, one command per line:
  profile <power-saver|balanced|performance>   set ActiveProfile
  topup on                                     EnableChargeThreshold(false)
  topup off                                    EnableChargeThreshold(true)
Exits when stdin closes.

--sysfs-capacity: also send the battery driver's own percent. UPower 1.91.5
computes Percentage from energy on MacBooks, which sits under the figure the
SMC's charge limit acts on. DESK_POWER_SYSFS stands in for /sys.

--efficient-refresh HZ --internal CONNECTOR (both or neither): while the
profile is power-saver, the machine is on battery and CONNECTOR is enabled
in Hyprland, CONNECTOR runs at its mode of HZ at the same resolution;
otherwise it gets back the mode host.lua's monitor rule gives it. Hyprland
merges a rule for an output into that output's existing rule, so this sets
only `mode`, and hypr/internal.lua, which sets only `disabled`, is not
undone. A config reload resets the rule; Hyprland's configreloaded,
monitoradded and monitorremoved events (socket2) are when it is looked at
again. Needs `hyprctl` on PATH and HYPRLAND_INSTANCE_SIGNATURE.
"""

import argparse
import asyncio
import json
import os
import re
import sys

from dbus_fast import BusType, Message, MessageType, Variant
from dbus_fast.aio import MessageBus

UPOWER = "org.freedesktop.UPower"
UPOWER_PATH = "/org/freedesktop/UPower"
DEVICE = "org.freedesktop.UPower.Device"
PROPS = "org.freedesktop.DBus.Properties"
# (bus name, path, interface), in order of preference; tuned-ppd owns both.
PROFILE_SERVICES = [
    ("org.freedesktop.UPower.PowerProfiles", "/org/freedesktop/UPower/PowerProfiles",
     "org.freedesktop.UPower.PowerProfiles"),
    ("net.hadess.PowerProfiles", "/net/hadess/PowerProfiles", "net.hadess.PowerProfiles"),
]
PROFILE_NAMES = ("power-saver", "balanced", "performance")
STATES = ["unknown", "charging", "discharging", "empty", "fully-charged",
          "pending-charge", "pending-discharge"]
WARNINGS = ["unknown", "none", "discharging", "low", "critical", "action"]
TYPE_BATTERY = 2
SYSFS = os.environ.get("DESK_POWER_SYSFS", "/sys")


def emit(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def note(text):
    sys.stderr.write(f"desk-power: {text}\n")
    sys.stderr.flush()


def unwrap(props):
    return {k: v.value if isinstance(v, Variant) else v for k, v in props.items()}


def pick(values, index):
    return values[index] if isinstance(index, int) and 0 <= index < len(values) else "unknown"


def error_text(reply):
    text = reply.body[0] if reply.body and isinstance(reply.body[0], str) else ""
    return f"{reply.error_name}: {text}" if text else reply.error_name


class Power:
    def __init__(self, bus, sysfs_capacity=False):
        self.bus = bus
        self.sysfs_capacity = sysfs_capacity
        self.manager = None      # UPower's own properties, None while it is not there
        self.battery = None      # battery device path
        self.device = {}         # its properties
        self.service = None      # the entry of PROFILE_SERVICES in use
        self.ppd = {}
        self.last = None
        self.changed = None      # called after every snapshot printed

    async def call(self, dest, path, interface, member, signature="", body=()):
        return await self.bus.call(Message(destination=dest, path=path, interface=interface,
                                           member=member, signature=signature, body=list(body)))

    async def get_all(self, dest, path, interface):
        reply = await self.call(dest, path, PROPS, "GetAll", "s", [interface])
        if reply.message_type != MessageType.METHOD_RETURN:
            return None
        return unwrap(reply.body[0])

    async def load_upower(self):
        self.manager = await self.get_all(UPOWER, UPOWER_PATH, UPOWER)
        self.battery, self.device = None, {}
        if self.manager is None:
            return
        reply = await self.call(UPOWER, UPOWER_PATH, UPOWER, "EnumerateDevices")
        if reply.message_type != MessageType.METHOD_RETURN:
            return
        for path in reply.body[0]:
            props = await self.get_all(UPOWER, path, DEVICE)
            if props and props.get("Type") == TYPE_BATTERY and props.get("PowerSupply"):
                self.battery, self.device = path, props
                return

    async def load_profiles(self):
        self.service, self.ppd = None, {}
        for service in PROFILE_SERVICES:
            props = await self.get_all(*service)
            if props is not None:
                self.service, self.ppd = service, props
                return

    def read_capacity(self):
        # UPower itself takes the basename of NativePath as the sysfs name.
        name = os.path.basename(str(self.device.get("NativePath", "")))
        if not name:
            return None
        try:
            with open(os.path.join(SYSFS, "class", "power_supply", name, "capacity")) as f:
                value = int(f.read().strip())
        except (OSError, ValueError):
            return None
        return value if 0 <= value <= 100 else None

    def snapshot(self):
        if self.manager is None:
            return {"ok": False, "error": "UPower is not running"}
        if self.battery is None:
            return {"ok": False, "error": "UPower lists no battery"}
        d = self.device
        profiles = [p.get("Profile") for p in self.ppd.get("Profiles", [])
                    if isinstance(p, dict) and isinstance(p.get("Profile"), Variant)]
        snap = {
            "ok": True,
            "error": None,
            "onBattery": bool(self.manager.get("OnBattery", False)),
            "percent": d.get("Percentage", 0.0),
            "state": pick(STATES, d.get("State")),
            "timeToEmpty": d.get("TimeToEmpty", 0),
            "timeToFull": d.get("TimeToFull", 0),
            "warningLevel": pick(WARNINGS, d.get("WarningLevel")),
            "thresholdSupported": bool(d.get("ChargeThresholdSupported", False)),
            "limited": bool(d.get("ChargeThresholdEnabled", False)),
            "endThreshold": d.get("ChargeEndThreshold", 100),
            "startThreshold": d.get("ChargeStartThreshold", 0),
            "cycles": d.get("ChargeCycles", -1),
            "capacity": d.get("Capacity", 0.0),
            "energyFull": d.get("EnergyFull", 0.0),
            "energyFullDesign": d.get("EnergyFullDesign", 0.0),
            "profile": self.ppd.get("ActiveProfile") if self.service else None,
            "profiles": [p.value for p in profiles],
        }
        if self.sysfs_capacity:
            snap["sysfsCapacity"] = self.read_capacity()
        return snap

    def publish(self):
        snap = self.snapshot()
        if snap != self.last:
            self.last = snap
            emit(snap)
            if self.changed:
                self.changed()

    def on_signal(self, msg):
        if msg.message_type != MessageType.SIGNAL:
            return
        if msg.member == "NameOwnerChanged" and msg.path == "/org/freedesktop/DBus":
            name = msg.body[0]
            if name == UPOWER:
                self.later(self.load_upower())
            elif any(name == s[0] for s in PROFILE_SERVICES):
                self.later(self.load_profiles())
        elif msg.interface == UPOWER and msg.member in ("DeviceAdded", "DeviceRemoved"):
            self.later(self.load_upower())
        elif msg.member == "PropertiesChanged":
            interface, changed, invalidated = msg.body
            if interface == UPOWER and msg.path == UPOWER_PATH and self.manager is not None:
                target = self.manager
            elif interface == DEVICE and msg.path == self.battery:
                target = self.device
            elif self.service and interface == self.service[2] and msg.path == self.service[1]:
                target = self.ppd
            else:
                return
            target.update(unwrap(changed))
            if invalidated:
                self.later(self.load_upower() if target is not self.ppd else self.load_profiles())
            else:
                self.publish()

    def later(self, load):
        async def run():
            await load
            self.publish()
        task = asyncio.ensure_future(run())
        TASKS.add(task)
        task.add_done_callback(TASKS.discard)

    async def command(self, line):
        words = line.split()
        reply = None
        if len(words) == 2 and words[0] == "profile" and words[1] in PROFILE_NAMES:
            if not self.service:
                return "no power profiles service"
            name, path, interface = self.service
            reply = await self.call(name, path, PROPS, "Set", "ssv",
                                    [interface, "ActiveProfile", Variant("s", words[1])])
        elif len(words) == 2 and words[0] == "topup" and words[1] in ("on", "off"):
            if not self.battery:
                return "no battery"
            reply = await self.call(UPOWER, self.battery, DEVICE, "EnableChargeThreshold", "b",
                                    [words[1] == "off"])
            if reply.message_type == MessageType.METHOD_RETURN:
                # Read back rather than wait for a signal UPower may not send.
                props = await self.get_all(UPOWER, self.battery, DEVICE)
                if props is not None:
                    self.device = props
                self.publish()
        else:
            return "unknown command"
        if reply.message_type != MessageType.METHOD_RETURN:
            return error_text(reply)
        return None


class Refresh:
    """Holds `internal` at `hz` while `wanted()` (see the docstring above)."""

    def __init__(self, hz, internal, wanted):
        self.hz, self.internal, self.wanted = hz, internal, wanted
        # Whether this lowered the rate; None until the first look.
        self.lowered = None
        self.lock = asyncio.Lock()
        self.pending = False

    async def hyprctl(self, *args):
        proc = await asyncio.create_subprocess_exec("hyprctl", *args, stdout=asyncio.subprocess.PIPE,
                                                    stderr=asyncio.subprocess.PIPE)
        try:
            out, err = await asyncio.wait_for(proc.communicate(), 10)
        except asyncio.TimeoutError:
            proc.kill()
            await proc.wait()
            return None, "timed out"
        if proc.returncode != 0:
            return None, (err or out).decode(errors="replace").strip()
        return out.decode(errors="replace"), None

    def mode_for(self, monitor):
        """The available mode at the monitor's resolution nearest `hz`, within 1 Hz."""
        best = None
        for m in monitor.get("availableModes", []):
            g = re.fullmatch(r"(\d+)x(\d+)@([\d.]+)Hz", m)
            if not g or (int(g[1]), int(g[2])) != (monitor.get("width"), monitor.get("height")):
                continue
            diff = abs(float(g[3]) - self.hz)
            if diff <= 1 and (best is None or diff < best[0]):
                best = (diff, f"{g[1]}x{g[2]}@{g[3]}")
        return best and best[1]

    def set_lua(self, mode):
        return f"hl.monitor({{ output = {json.dumps(self.internal)}, mode = {json.dumps(mode)} }})"

    def restore_lua(self):
        # host.lua's monitors() run against a stand-in `hl` that only records
        # the internal output's mode: the same file and path monitors.lua
        # requires, so the mode is the one the config gives.
        return f"""local internal = {json.dumps(self.internal)}
local mode = "preferred"
local data = os.getenv("XDG_DATA_HOME") or (os.getenv("HOME") .. "/.local/share")
local ok, host = pcall(require, data .. "/desk/hypr/host.lua")
if ok and type(host) == "table" and type(host.monitors) == "function" then
    local real = hl
    hl = setmetatable({{ monitor = function(rule)
        if rule.output == internal and type(rule.mode) == "string" then mode = rule.mode end
    end }}, {{ __index = function() return function() end end }})
    pcall(host.monitors)
    hl = real
end
hl.monitor({{ output = internal, mode = mode }})"""

    def check(self):
        if self.pending:
            return
        self.pending = True
        task = asyncio.ensure_future(self.run())
        TASKS.add(task)
        task.add_done_callback(TASKS.discard)

    async def run(self):
        async with self.lock:
            self.pending = False
            out, err = await self.hyprctl("-j", "monitors")
            if out is None:
                note(f"hyprctl monitors: {err}")
                return
            try:
                monitor = next((m for m in json.loads(out)
                                if m.get("name") == self.internal and not m.get("disabled")), None)
            except (ValueError, AttributeError):
                note("hyprctl monitors: not a JSON list")
                return
            if monitor is None:
                return
            at_hz = abs(monitor.get("refreshRate", 0) - self.hz) < 1
            if self.lowered is None:
                # Left lowered by an earlier run, or configured at hz: a
                # restore is a no-op for the latter.
                self.lowered = at_hz
            if self.wanted():
                if at_hz:
                    self.lowered = True
                    return
                mode = self.mode_for(monitor)
                if mode is None:
                    note(f"{self.internal} has no mode near {self.hz} Hz")
                    return
                code = self.set_lua(mode)
            elif self.lowered:
                code = self.restore_lua()
            else:
                return
            out, err = await self.hyprctl("eval", code)
            if out is None or out.strip() != "ok":
                note(f"hyprctl eval: {err or out.strip()}")
                return
            self.lowered = self.wanted()

    async def follow(self):
        runtime = os.environ.get("XDG_RUNTIME_DIR", "")
        sig = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE", "")
        try:
            reader, _ = await asyncio.open_unix_connection(f"{runtime}/hypr/{sig}/.socket2.sock")
        except OSError as e:
            note(f"no Hyprland event socket, refresh rate left alone: {e}")
            return
        self.check()
        while line := await reader.readline():
            event = line.decode(errors="replace").split(">>", 1)[0]
            if event in ("configreloaded", "monitoradded", "monitorremoved"):
                self.check()


# Running tasks; asyncio keeps only weak references.
TASKS = set()


async def main(args):
    bus = await MessageBus(bus_type=BusType.SYSTEM).connect()
    power = Power(bus, args.sysfs_capacity)
    bus.add_message_handler(power.on_signal)
    rules = [
        f"type='signal',sender='{UPOWER}',interface='{UPOWER}'",
        f"type='signal',sender='{UPOWER}',interface='{PROPS}',member='PropertiesChanged'",
        "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',"
        f"member='NameOwnerChanged',arg0='{UPOWER}'",
    ]
    for name, _, _ in PROFILE_SERVICES:
        rules.append(f"type='signal',sender='{name}',interface='{PROPS}',member='PropertiesChanged'")
        rules.append("type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',"
                     f"member='NameOwnerChanged',arg0='{name}'")
    for rule in rules:
        await power.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                         "AddMatch", "s", [rule])
    # After the match rules, so a change between the two is not lost.
    await power.load_upower()
    await power.load_profiles()

    if args.efficient_refresh:
        def wanted():
            s = power.last or {}
            return bool(s.get("ok") and s.get("onBattery") and s.get("profile") == "power-saver")
        refresh = Refresh(args.efficient_refresh, args.internal, wanted)
        state = {"key": None}

        def changed():
            key = wanted()
            if key != state["key"]:
                state["key"] = key
                refresh.check()
        power.changed = changed
        follower = asyncio.ensure_future(refresh.follow())
        TASKS.add(follower)
    power.publish()

    loop = asyncio.get_running_loop()
    reader = asyncio.StreamReader()
    await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
    while line := await reader.readline():
        text = line.decode(errors="replace").strip()
        if not text:
            continue
        message = await power.command(text)
        if message is not None:
            emit({"event": "error", "cmd": text, "message": message})


def parse():
    p = argparse.ArgumentParser(prog="desk-power")
    p.add_argument("--efficient-refresh", type=float, metavar="HZ")
    p.add_argument("--internal", metavar="CONNECTOR")
    p.add_argument("--sysfs-capacity", action="store_true")
    args = p.parse_args()
    if bool(args.efficient_refresh) != bool(args.internal):
        p.error("--efficient-refresh and --internal go together")
    if args.internal and not re.fullmatch(r"[A-Za-z0-9-]+", args.internal):
        p.error("--internal: a connector name such as eDP-1")
    return args


if __name__ == "__main__":
    asyncio.run(main(parse()))
