"""desk-power against a private D-Bus daemon, with this script playing UPower
and tuned-ppd on the "system" bus, then against a fake `hyprctl` and a
Hyprland event socket for the refresh rate in Efficient.

Usage: test-desk-power.py <desk-power> <dbus-daemon> <lua> <work dir>

Every device and figure here is invented. The test sends commands on the
helper's stdin as the panel does and checks each JSON line it prints, each
call the services get, and each `hyprctl eval` it makes. The restore's Lua
runs under <lua> against a stand-in `hl` and an invented host.lua.
"""

import asyncio
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile

from dbus_fast import Message, MessageType, Variant
from dbus_fast.aio import MessageBus

HELPER, DBUS_DAEMON, LUA, WORK = sys.argv[1:5]
# A socket path has a 108-byte limit, which a work directory can pass.
SOCKETS = tempfile.mkdtemp(prefix="pw-")

UPOWER = "org.freedesktop.UPower"
UPOWER_PATH = "/org/freedesktop/UPower"
DEVICE = "org.freedesktop.UPower.Device"
PROPS = "org.freedesktop.DBus.Properties"
BAT = "/org/freedesktop/UPower/devices/battery_test"
AC = "/org/freedesktop/UPower/devices/line_power_test"
PPD = ("org.freedesktop.UPower.PowerProfiles", "/org/freedesktop/UPower/PowerProfiles",
       "org.freedesktop.UPower.PowerProfiles")
HADESS = ("net.hadess.PowerProfiles", "/net/hadess/PowerProfiles", "net.hadess.PowerProfiles")
DENIED = "org.freedesktop.DBus.Error.AccessDenied"

failed = False
count = 0


def check(name, expected, actual):
    global failed, count
    count += 1
    if expected == actual:
        print(f"ok   {name}")
    else:
        failed = True
        print(f"FAIL {name}\n     expected {expected!r}\n     actual   {actual!r}")


def start_bus(name):
    conf = os.path.join(WORK, f"{name}.conf")
    with open(conf, "w") as f:
        f.write(f"""<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:path={SOCKETS}/{name}</listen>
  <auth>EXTERNAL</auth>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
""")
    proc = subprocess.Popen([DBUS_DAEMON, "--config-file", conf, "--nofork", "--print-address"],
                            stdout=subprocess.PIPE, text=True)
    address = proc.stdout.readline().strip()
    if not address:
        raise SystemExit(f"dbus-daemon for the {name} bus did not start")
    return proc, address


class Service:
    """A bus connection owning `names`, answering Properties calls from
    `objects` (path -> interface -> property -> Variant) and the methods in
    `methods` ((path, interface, member) -> function(body) returning
    (signature, body), or an error name to refuse with)."""

    def __init__(self, bus, objects, methods=None):
        self.bus, self.objects, self.methods = bus, objects, methods or {}
        self.calls = []
        self.refuse = False
        bus.add_message_handler(self.handle)

    @classmethod
    async def start(cls, address, names, objects, methods=None):
        bus = await MessageBus(bus_address=address).connect()
        service = cls(bus, objects, methods)
        for name in names:
            await bus.request_name(name)
        return service

    def handle(self, msg):
        if msg.message_type != MessageType.METHOD_CALL:
            return None
        props = self.objects.get(msg.path)
        if msg.interface == PROPS and props is not None:
            if msg.member == "GetAll":
                if msg.body[0] not in props:
                    return Message.new_error(msg, "org.freedesktop.DBus.Error.UnknownInterface", "no")
                return Message.new_method_return(msg, "a{sv}", [props[msg.body[0]]])
            if msg.member == "Set":
                interface, name, value = msg.body
                self.calls.append(("Set", name, value.value))
                if self.refuse:
                    return Message.new_error(msg, DENIED, "Not allowed")
                props[interface][name] = value
                asyncio.ensure_future(self.change(msg.path, interface, {name: value}))
                return Message.new_method_return(msg)
        method = self.methods.get((msg.path, msg.interface, msg.member))
        if method is not None:
            self.calls.append((msg.member, *msg.body))
            if self.refuse:
                return Message.new_error(msg, DENIED, "Not allowed")
            signature, body = method(msg.body)
            return Message.new_method_return(msg, signature, body)
        return None

    async def signal(self, path, interface, member, signature, body):
        await self.bus.send(Message.new_signal(path, interface, member, signature, body))

    async def change(self, path, interface, props, quiet=False):
        """Updates the properties and, unless quiet, sends PropertiesChanged."""
        self.objects[path][interface].update(props)
        if not quiet:
            await self.signal(path, PROPS, "PropertiesChanged", "sa{sv}as", [interface, props, []])

    async def stop(self):
        self.bus.disconnect()
        await self.bus.wait_for_disconnect()


def battery(**more):
    props = {
        "Type": Variant("u", 2), "PowerSupply": Variant("b", True),
        "Percentage": Variant("d", 79.5), "State": Variant("u", 5),
        "TimeToEmpty": Variant("x", 0), "TimeToFull": Variant("x", 0),
        "WarningLevel": Variant("u", 1), "ChargeThresholdSupported": Variant("b", True),
        "ChargeThresholdEnabled": Variant("b", True), "ChargeStartThreshold": Variant("u", 75),
        "ChargeEndThreshold": Variant("u", 80), "ChargeCycles": Variant("i", 123),
        "Capacity": Variant("d", 91.25), "EnergyFull": Variant("d", 45.5),
        "EnergyFullDesign": Variant("d", 50.0),
    }
    props.update(more)
    return props


def line_power():
    return {"Type": Variant("u", 1), "PowerSupply": Variant("b", True)}


def profiles(active):
    return {"ActiveProfile": Variant("s", active),
            "Profiles": Variant("aa{sv}", [{"Profile": Variant("s", p), "Driver": Variant("s", "tuned")}
                                           for p in ("power-saver", "balanced", "performance")])}


async def start_upower(address, devices):
    """UPower with `devices` (path -> Device properties), on AC."""
    objects = {UPOWER_PATH: {UPOWER: {"OnBattery": Variant("b", False)}}}
    for path, props in devices.items():
        objects[path] = {DEVICE: props}
    service = None

    def enumerate_devices(body):
        return "ao", [[p for p in service.objects if p != UPOWER_PATH]]

    def enable(body):
        service.objects[BAT][DEVICE]["ChargeThresholdEnabled"] = Variant("b", body[0])
        return "", []
    service = await Service.start(address, [UPOWER], objects, {
        (UPOWER_PATH, UPOWER, "EnumerateDevices"): enumerate_devices,
        (BAT, DEVICE, "EnableChargeThreshold"): enable,
    })
    return service


async def start_ppd(address, services, active):
    return await Service.start(address, [s[0] for s in services],
                               {s[1]: {s[2]: profiles(active)} for s in services})


class Helper:
    def __init__(self, proc):
        self.proc = proc

    @classmethod
    async def start(cls, env, *args):
        proc = await asyncio.create_subprocess_exec(HELPER, *args, stdin=subprocess.PIPE,
                                                    stdout=subprocess.PIPE, env=env)
        return cls(proc)

    async def line(self, timeout=10):
        try:
            line = await asyncio.wait_for(self.proc.stdout.readline(), timeout)
        except asyncio.TimeoutError:
            return "timeout"
        return json.loads(line) if line else None

    def send(self, text):
        self.proc.stdin.write(text.encode() + b"\n")

    async def close(self):
        self.proc.stdin.close()
        rest = await self.line()
        return rest, await asyncio.wait_for(self.proc.wait(), 10)


SNAP = {"ok": True, "error": None, "onBattery": False, "percent": 79.5, "state": "pending-charge",
        "timeToEmpty": 0, "timeToFull": 0, "warningLevel": "none", "thresholdSupported": True,
        "limited": True, "endThreshold": 80, "startThreshold": 75, "cycles": 123, "capacity": 91.25,
        "energyFull": 45.5, "energyFullDesign": 50.0,
        "profile": "balanced", "profiles": ["power-saver", "balanced", "performance"]}


def snap(**more):
    return dict(SNAP, **more)


async def main():
    system, address = start_bus("system")
    try:
        await services(address)
        await refresh(address)
    finally:
        system.terminate()
        shutil.rmtree(SOCKETS, ignore_errors=True)


async def services(address):
    upower = await start_upower(address, {AC: line_power(), BAT: battery()})
    ppd = await start_ppd(address, [PPD, HADESS], "balanced")
    env = dict(os.environ, DBUS_SYSTEM_BUS_ADDRESS=address)
    helper = await Helper.start(env)

    check("start: the battery, not the line power, on AC, held at the limit", snap(), await helper.line())

    await upower.change(BAT, DEVICE, {"Percentage": Variant("d", 79.0)})
    check("percentage changes", snap(percent=79.0), await helper.line())
    await upower.change(BAT, DEVICE, {"EnergyFull": Variant("d", 45.25)})
    check("full energy changes", snap(percent=79.0, energyFull=45.25), await helper.line())
    await upower.change(BAT, DEVICE, {"EnergyFull": Variant("d", 45.5)})
    check("full energy back", snap(percent=79.0), await helper.line())
    await upower.change(BAT, DEVICE, {"Percentage": Variant("d", 79.0)})
    await upower.change(UPOWER_PATH, UPOWER, {"OnBattery": Variant("b", True)})
    await upower.change(BAT, DEVICE, {"State": Variant("u", 2), "TimeToEmpty": Variant("x", 0),
                                      "WarningLevel": Variant("u", 2)})
    check("unplugged (an unchanged value printed nothing)", snap(percent=79.0, onBattery=True),
          await helper.line())
    on_battery = snap(percent=79.0, onBattery=True, state="discharging", warningLevel="discharging")
    check("discharging, time unknown", on_battery, await helper.line())
    await upower.change(BAT, DEVICE, {"TimeToEmpty": Variant("x", 15000)})
    on_battery["timeToEmpty"] = 15000
    check("time to empty known", on_battery, await helper.line())
    for level, word in ((3, "low"), (4, "critical"), (5, "action"), (0, "unknown"), (9, "unknown")):
        await upower.change(BAT, DEVICE, {"WarningLevel": Variant("u", level)})
        if level == 9:
            # 0 and 9 read alike: nothing new to print.
            continue
        check(f"warning level {word}", dict(on_battery, warningLevel=word), await helper.line())
    await upower.change(BAT, DEVICE, {"WarningLevel": Variant("u", 2)})
    check("back to discharging", on_battery, await helper.line())

    helper.send("profile power-saver")
    check("profile power-saver", dict(on_battery, profile="power-saver"), await helper.line())
    check("profile power-saver: set on tuned-ppd", ("Set", "ActiveProfile", "power-saver"), ppd.calls[-1])
    helper.send("profile performance")
    check("profile performance", dict(on_battery, profile="performance"), await helper.line())

    await upower.change(UPOWER_PATH, UPOWER, {"OnBattery": Variant("b", False)})
    await upower.change(BAT, DEVICE, {"State": Variant("u", 5), "TimeToEmpty": Variant("x", 0),
                                      "WarningLevel": Variant("u", 1)})
    await helper.line()
    on_ac = snap(percent=79.0, profile="performance")
    check("plugged in, held", on_ac, await helper.line())

    # UPower sends no PropertiesChanged here: the helper reads the device back.
    helper.send("topup on")
    check("topup on: limit off, read back", dict(on_ac, limited=False), await helper.line())
    check("topup on: EnableChargeThreshold(false)", ("EnableChargeThreshold", False), upower.calls[-1])
    helper.send("topup off")
    check("topup off: limit on", on_ac, await helper.line())
    check("topup off: EnableChargeThreshold(true)", ("EnableChargeThreshold", True), upower.calls[-1])

    upower.refuse = ppd.refuse = True
    helper.send("topup on")
    check("topup refused: the D-Bus error",
          {"event": "error", "cmd": "topup on", "message": f"{DENIED}: Not allowed"}, await helper.line())
    helper.send("profile balanced")
    check("profile refused: the D-Bus error",
          {"event": "error", "cmd": "profile balanced", "message": f"{DENIED}: Not allowed"},
          await helper.line())
    upower.refuse = ppd.refuse = False
    for bad in ("profile turbo", "topup", "dance"):
        helper.send(bad)
        check(f"unknown command {bad!r}", {"event": "error", "cmd": bad, "message": "unknown command"},
              await helper.line())

    await ppd.stop()
    check("tuned-ppd gone: no profile", dict(on_ac, profile=None, profiles=[]), await helper.line())
    helper.send("profile balanced")
    check("profile with no service", {"event": "error", "cmd": "profile balanced",
                                      "message": "no power profiles service"}, await helper.line())
    ppd = await start_ppd(address, [HADESS], "power-saver")
    check("net.hadess.PowerProfiles alone: read", dict(on_ac, profile="power-saver"), await helper.line())
    helper.send("profile balanced")
    check("profile set through net.hadess", dict(on_ac, profile="balanced"), await helper.line())
    check("net.hadess got the Set", ("Set", "ActiveProfile", "balanced"), ppd.calls[-1])

    await upower.stop()
    check("UPower gone", {"ok": False, "error": "UPower is not running"}, await helper.line())
    helper.send("topup on")
    check("topup with no battery", {"event": "error", "cmd": "topup on", "message": "no battery"},
          await helper.line())
    upower = await start_upower(address, {AC: line_power()})
    check("UPower back with no battery", {"ok": False, "error": "UPower lists no battery"}, await helper.line())
    added = battery(ChargeCycles=Variant("i", -1))
    del added["EnergyFull"], added["EnergyFullDesign"]
    upower.objects[BAT] = {DEVICE: added}
    await upower.signal(UPOWER_PATH, UPOWER, "DeviceAdded", "o", [BAT])
    check("battery added, with no cycle count and no energy figures",
          snap(cycles=-1, energyFull=0.0, energyFullDesign=0.0), await helper.line())

    rest, code = await helper.close()
    check("stdin closed: nothing more printed", None, rest)
    check("stdin closed: exit 0", 0, code)
    await upower.stop()
    await ppd.stop()
    await sysfs_capacity(address)


async def sysfs_capacity(address):
    """--sysfs-capacity: the driver's `capacity`, named by NativePath as UPower
    gives it (a full sysfs path), from a fake /sys."""
    sysfs = os.path.join(WORK, "sys")
    supply = os.path.join(sysfs, "class", "power_supply", "test-battery")
    os.makedirs(supply, exist_ok=True)
    with open(os.path.join(supply, "capacity"), "w") as f:
        f.write("80\n")
    upower = await start_upower(address, {BAT: battery(
        NativePath=Variant("s", "/sys/devices/platform/test/power_supply/test-battery"))})
    ppd = await start_ppd(address, [PPD], "balanced")
    env = dict(os.environ, DBUS_SYSTEM_BUS_ADDRESS=address, DESK_POWER_SYSFS=sysfs)
    helper = await Helper.start(env, "--sysfs-capacity")
    check("sysfs capacity read beside UPower's percent", snap(sysfsCapacity=80), await helper.line())
    with open(os.path.join(supply, "capacity"), "w") as f:
        f.write("81\n")
    await upower.change(BAT, DEVICE, {"Percentage": Variant("d", 80.2)})
    check("sysfs capacity read again when UPower's battery changes",
          snap(percent=80.2, sysfsCapacity=81), await helper.line())
    os.remove(os.path.join(supply, "capacity"))
    await upower.change(BAT, DEVICE, {"Percentage": Variant("d", 80.0)})
    check("sysfs capacity unreadable: null", snap(percent=80.0, sysfsCapacity=None), await helper.line())
    rest, code = await helper.close()
    check("--sysfs-capacity: exit 0", 0, code)
    await upower.stop()
    await ppd.stop()


# ---- refresh rate in Efficient ------------------------------------------------

FAKE_HYPRCTL = """#!{python}
import json, os, sys
d = os.environ["FAKE_HYPR"]
args = sys.argv[1:]
if args == ["-j", "monitors"]:
    sys.stdout.write(open(os.path.join(d, "monitors.json")).read())
elif args[:1] == ["eval"] and len(args) == 2:
    with open(os.path.join(d, "evals"), "a") as f:
        f.write(json.dumps(args[1]) + "\\n")
    print("ok")
else:
    print("fake hyprctl: unexpected " + " ".join(args), file=sys.stderr)
    sys.exit(1)
"""

# An invented host.lua: the internal output's configured mode is 120 Hz.
HOST_LUA = """return {
    internal = "eDP-1",
    monitors = function()
        hl.monitor({ output = "eDP-1", mode = "2000x1250@120", position = "auto", scale = 2 })
        hl.monitor({ output = "desc:Example Display", mode = "preferred", position = "0x0", scale = 1 })
        hl.workspace_rule({ workspace = "1", monitor = "desc:Example Display", default = true })
    end,
}
"""

# Runs a recorded eval under Lua with a stand-in `hl` that prints each call.
# Hyprland's require takes a file path, as monitors.lua uses it.
LUA_HARNESS = """require = function(path) return assert(loadfile(path))() end
local calls = {}
local real = { monitor = function(r) calls[#calls + 1] = "monitor " .. r.output .. " " .. tostring(r.mode) end,
               workspace_rule = function() calls[#calls + 1] = "workspace_rule" end }
hl = real
local chunk = assert(load(io.read("a")))
chunk()
assert(hl == real, "hl not put back")
print(table.concat(calls, "|"))
"""


def monitors(enabled=True, rate=120.0):
    edp = {"name": "eDP-1", "width": 2000, "height": 1250, "refreshRate": rate, "disabled": False,
           "availableModes": ["2000x1250@120.00Hz", "2000x1250@59.94Hz", "2000x1250@60.00Hz",
                              "1600x1000@60.00Hz"]}
    ext = {"name": "DP-1", "width": 2560, "height": 1440, "refreshRate": 60.0, "disabled": False,
           "availableModes": ["2560x1440@60.00Hz"]}
    return [edp] if enabled else [ext]


async def refresh(address):
    hypr = os.path.join(SOCKETS, "h")
    bindir = os.path.join(WORK, "bin")
    data = os.path.join(WORK, "data")
    for d in (os.path.join(hypr, "hypr", "sig"), bindir, os.path.join(data, "desk", "hypr")):
        os.makedirs(d, exist_ok=True)
    with open(os.path.join(bindir, "hyprctl"), "w") as f:
        f.write(FAKE_HYPRCTL.replace("{python}", sys.executable))
    os.chmod(os.path.join(bindir, "hyprctl"), stat.S_IRWXU)
    with open(os.path.join(data, "desk", "hypr", "host.lua"), "w") as f:
        f.write(HOST_LUA)
    mon_file = os.path.join(hypr, "monitors.json")
    evals_file = os.path.join(hypr, "evals")

    def set_monitors(m):
        with open(mon_file, "w") as f:
            json.dump(m, f)

    def evals():
        if not os.path.exists(evals_file):
            return []
        with open(evals_file) as f:
            return [json.loads(line) for line in f if line.strip()]

    clients = []

    async def connected(reader, writer):
        clients.append(writer)
    server = await asyncio.start_unix_server(connected, os.path.join(hypr, "hypr", "sig", ".socket2.sock"))

    async def event(text):
        for w in clients:
            w.write(text.encode() + b"\n")
            await w.drain()

    async def settle(n_before, want=1, timeout=5):
        """Waits until `want` more evals arrive (or none, if want is 0)."""
        for _ in range(int(timeout / 0.05)):
            await asyncio.sleep(0.05)
            if len(evals()) >= n_before + want and want:
                break
        await asyncio.sleep(0.3)
        return evals()[n_before:]

    def lua(code):
        out = subprocess.run([LUA, "-e", LUA_HARNESS], input=code, capture_output=True, text=True,
                             env=dict(os.environ, XDG_DATA_HOME=data, HOME="/nonexistent"))
        return out.stdout.strip() or out.stderr.strip()

    set_monitors(monitors())
    upower = await start_upower(address, {BAT: battery()})
    ppd = await start_ppd(address, [PPD], "balanced")
    env = dict(os.environ, DBUS_SYSTEM_BUS_ADDRESS=address, XDG_RUNTIME_DIR=hypr,
               HYPRLAND_INSTANCE_SIGNATURE="sig", FAKE_HYPR=hypr,
               PATH=bindir + os.pathsep + os.environ.get("PATH", ""))
    helper = await Helper.start(env, "--efficient-refresh", "60", "--internal", "eDP-1")
    await helper.line()
    for _ in range(100):
        if clients:
            break
        await asyncio.sleep(0.05)
    check("refresh: the helper follows Hyprland's event socket", 1, len(clients))
    check("refresh: on AC at 120 Hz, nothing done", [], await settle(0, want=0))

    await upower.change(UPOWER_PATH, UPOWER, {"OnBattery": Variant("b", True)})
    await helper.line()
    check("refresh: on battery in Balanced, nothing done", [], await settle(0, want=0))

    helper.send("profile power-saver")
    await helper.line()
    set_code = 'hl.monitor({ output = "eDP-1", mode = "2000x1250@60.00" })'
    check("refresh: Efficient on battery: the 60 Hz mode at the same resolution", [set_code],
          await settle(0))
    set_monitors(monitors(rate=60.0))
    await event("monitoradded>>DP-9")
    check("refresh: already at 60 Hz, nothing again", [], await settle(1, want=0))

    # A reload resets the rule to the configured mode.
    set_monitors(monitors(rate=120.0))
    await event("configreloaded>>")
    check("refresh: after a config reload, set again", [set_code], await settle(1))
    set_monitors(monitors(rate=60.0))

    # Docked: the panel is off, and plugging in or out of the dock is left
    # to the next look.
    set_monitors(monitors(enabled=False))
    await event("monitorremoved>>eDP-1")
    check("refresh: panel off, nothing done", [], await settle(2, want=0))
    set_monitors(monitors(rate=120.0))
    await event("monitoradded>>eDP-1")
    await event("monitoraddedv2>>3,eDP-1,Example")
    check("refresh: panel back on, in Efficient on battery: set", [set_code], await settle(2))
    set_monitors(monitors(rate=60.0))

    await upower.change(UPOWER_PATH, UPOWER, {"OnBattery": Variant("b", False)})
    await helper.line()
    restored = await settle(3)
    check("refresh: plugged in: one eval, the restore", 1, len(restored))
    check("refresh: the restore runs host.lua's monitors() against a stand-in and sets its mode",
          "monitor eDP-1 2000x1250@120", lua(restored[0]) if restored else None)
    set_monitors(monitors(rate=120.0))
    await event("configreloaded>>")
    check("refresh: restored, a reload changes nothing", [], await settle(4, want=0))

    with open(os.path.join(data, "desk", "hypr", "host.lua"), "w") as f:
        f.write("error('broken')\n")
    check("refresh: with host.lua failing, the restore falls back to preferred",
          "monitor eDP-1 preferred", lua(restored[0]) if restored else None)

    rest, code = await helper.close()
    check("refresh: stdin closed: exit 0", 0, code)
    await helper.proc.wait()

    # A helper started while the panel is still at 60 Hz from an earlier
    # run, now on AC: it puts the configured mode back.
    set_monitors(monitors(rate=60.0))
    helper = await Helper.start(env, "--efficient-refresh", "60", "--internal", "eDP-1")
    await helper.line()
    check("refresh: started at 60 Hz on AC: restored", 1, len(await settle(4)))
    await helper.close()

    # No such mode: nothing set, a line on stderr.
    set_monitors([dict(monitors()[0], availableModes=["2000x1250@120.00Hz"])])
    await ppd.change(PPD[1], PPD[2], {"ActiveProfile": Variant("s", "balanced")}, quiet=True)
    await upower.change(UPOWER_PATH, UPOWER, {"OnBattery": Variant("b", True)})
    errlog = os.path.join(WORK, "stderr")
    with open(errlog, "w") as err:
        proc = await asyncio.create_subprocess_exec(
            HELPER, "--efficient-refresh", "60", "--internal", "eDP-1", stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=err, env=env)
        h = Helper(proc)
        await h.line()
        n = len(evals())
        h.send("profile power-saver")
        await h.line()
        check("refresh: no 60 Hz mode: nothing set", [], await settle(n, want=0))
        await h.close()
    with open(errlog) as f:
        check("refresh: no 60 Hz mode: said on stderr", True, "eDP-1 has no mode near 60.0 Hz" in f.read())

    # Flags: both or neither.
    bad = subprocess.run([HELPER, "--internal", "eDP-1"], capture_output=True, text=True, env=env)
    check("--internal alone is refused", 2, bad.returncode)

    server.close()
    await upower.stop()
    await ppd.stop()


asyncio.run(main())
print(f"{'FAILED' if failed else 'ok'}: {count} checks")
sys.exit(1 if failed else 0)
