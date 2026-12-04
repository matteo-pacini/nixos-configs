"""desk-gamemode: its debounce (Session) and state reading on their own, then
the built helper against a private D-Bus daemon, with this script playing
gamemoded on the "session" bus and a fake `hyprctl` recording its calls.

Usage: test-desk-gamemode.py <desk-gamemode.py> <desk-gamemode> <dbus-daemon> <work dir>

Every pid and time here is invented. The helper's delays are the real ones
(ON_DELAY, OFF_DELAY), so the second part takes about half a minute; its
waits are on conditions, with long timeouts for a slow builder.
"""

import asyncio
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time

from dbus_fast import Message, MessageType
from dbus_fast.aio import MessageBus

SOURCE, HELPER, DBUS_DAEMON, WORK = sys.argv[1:5]
# A socket path has a 108-byte limit, which a work directory can pass.
SOCKETS = tempfile.mkdtemp(prefix="gm-")

spec = importlib.util.spec_from_file_location("desk_gamemode", SOURCE)
gm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gm)

NAME = "com.feralinteractive.GameMode"
PATH = "/com/feralinteractive/GameMode"

failed = False


def check(name, expected, actual):
    global failed
    if expected == actual:
        print(f"ok   {name}")
    else:
        failed = True
        print(f"FAIL {name}\n     expected {expected!r}\n     actual   {actual!r}")


# --- Session, pure -----------------------------------------------------------

ON, OFF = gm.ON_DELAY, gm.OFF_DELAY
check("delays: on after 2 s, off after 10 s", (2, 10), (ON, OFF))

# A launch: several processes register and go within a second, the count
# touches zero, then the game stays.
s = gm.Session(0)
s.clients(3, 0.0)
s.clients(1, 0.3)
s.clients(0, 0.5)
check("launch flicker: not on while it flickers", (False, False), (s.settle(0.6), s.active))
s.clients(2, 1.0)
check("launch flicker: due 2 s after the last return", ON, s.due(1.0))
check("launch flicker: not on 1.9 s after it", (False, False), (s.settle(2.9), s.active))
check("launch flicker: on 2 s after it", (True, True, 3), (s.settle(3.0), s.active, s.since))
check("on and settled: nothing due", None, s.due(3.0))

# A short-lived client (a wrapper, `gamemoderun true`) never turns it on.
s = gm.Session(0)
s.clients(1, 0.0)
s.clients(0, 1.5)
check("a client for 1.5 s: never on", (False, False, None), (s.settle(60), s.active, s.due(60)))

# The game quits and is started again within the off delay: same session.
s = gm.Session(0)
s.clients(1, 0)
s.settle(ON)
s.clients(0, 100)
check("relaunch: off due 10 s after the last client", OFF, s.due(100))
s.clients(1, 109.9)
check("relaunch within 10 s: still on, same since", (False, True, ON),
      (s.settle(200), s.active, s.since))

# A client that lingers after the game (seen for ~2.5 min): on all along.
s = gm.Session(0)
s.clients(1, 0)
s.settle(ON)
check("a lingering client: still on after 150 s", (False, True), (s.settle(150), s.active))

# The session ends: off once there have been none for 10 s.
s = gm.Session(0)
s.clients(2, 0)
s.settle(ON)
s.clients(0, 50)
check("end: still on 9.9 s after the last client", (False, True), (s.settle(59.9), s.active))
check("end: off 10 s after it, since cleared", (True, False, None),
      (s.settle(60), s.active, s.since))
s.clients(1, 70)
check("a new session: on again with a new since", (True, True, 72),
      (s.settle(72), s.active, s.since))

# The watcher restarted mid-session: the session read back keeps its since.
s = gm.Session(100, active=True, since=40)
s.clients(2, 100.2)
check("restart with clients: on at once, since kept", (False, True, 40, None),
      (s.settle(100.2), s.active, s.since, s.due(100.2)))
s = gm.Session(100, active=True, since=40)
s.clients(0, 100.2)
check("restart with no clients: off due 10 s after the start", OFF, s.due(100))
check("restart with no clients: off after 10 s", (False, True), (s.settle(109.9), s.active))
check("restart with no clients: off at 10 s", (True, False), (s.settle(110), s.active))
s = gm.Session(100)
s.clients(1, 100)
check("start with clients and no session: on after 2 s", (False, True, 102),
      (s.settle(101.9), s.settle(102), s.since))
s = gm.Session(100, active=False, since=40)
check("an inactive session has no since", None, s.since)

# read_state: only an active session with a whole-second since is taken.
state_file = os.path.join(WORK, "read-state.json")


def read(text):
    if text is None:
        if os.path.exists(state_file):
            os.remove(state_file)
    else:
        with open(state_file, "w") as f:
            f.write(text)
    return gm.read_state(state_file)


check("read_state: no file", (False, None), read(None))
check("read_state: not JSON", (False, None), read("{"))
check("read_state: not an object", (False, None), read("[]"))
check("read_state: active", (True, 1764880000),
      read('{"active": true, "since": 1764880000, "clients": 1, "pids": [7]}'))
check("read_state: inactive", (False, None), read('{"active": false, "since": null}'))
check("read_state: active without since", (False, None), read('{"active": true, "since": null}'))
check("read_state: since a bool", (False, None), read('{"active": true, "since": true}'))
check("read_state: active not a bool", (False, None), read('{"active": 1, "since": 5}'))

# --- The helper ----------------------------------------------------------------


def start_bus():
    conf = os.path.join(WORK, "session.conf")
    with open(conf, "w") as f:
        f.write(f"""<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:path={SOCKETS}/session</listen>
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
        raise SystemExit("dbus-daemon did not start")
    return proc, address


class GameMode:
    """gamemoded's part the helper uses: ListGames and the two signals."""

    def __init__(self, bus):
        self.bus = bus
        self.games = []
        bus.add_message_handler(self.handle)

    def handle(self, msg):
        if (msg.message_type == MessageType.METHOD_CALL and msg.path == PATH
                and msg.interface == NAME and msg.member == "ListGames"):
            return Message.new_method_return(
                msg, "a(io)", [[[pid, f"{PATH}/Games/{pid}"] for pid in self.games]])
        return None

    async def signal(self, member, pid):
        await self.bus.send(Message.new_signal(PATH, NAME, member, "io",
                                               [pid, f"{PATH}/Games/{pid}"]))

    async def register(self, pid):
        self.games.append(pid)
        await self.signal("GameRegistered", pid)

    async def unregister(self, pid):
        self.games.remove(pid)
        await self.signal("GameUnregistered", pid)


runtime = os.path.join(WORK, "run")
os.makedirs(runtime)
state_path = os.path.join(runtime, "desk", "gamemode.json")
log = os.path.join(WORK, "hyprctl.log")
# With this file, the running config has no desk_game_mode (one loaded before
# gamemode.lua was in it): eval answers with Lua's error, as Hyprland does.
no_global = os.path.join(WORK, "no-global")
hyprctl = os.path.join(WORK, "hyprctl")
with open(hyprctl, "w") as f:
    f.write(f"""#!/bin/sh
echo "$*" >>{log}
case "$1" in
eval)
  if [ -e {no_global} ]; then
    echo "[string \\"$2\\"]:1: attempt to index a nil value (global 'desk_game_mode')"
  else
    echo ok
  fi ;;
reload) echo ok ;;
configerrors) ;;
*) exit 9 ;;
esac
""")
os.chmod(hyprctl, 0o755)


def calls():
    try:
        with open(log) as f:
            return f.read().splitlines()
    except FileNotFoundError:
        return []


def state():
    try:
        with open(state_path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


# Waits are on conditions, with timeouts long enough for a slow builder;
# timing claims rest on wall-clock times taken by the test before it acts
# and on when it first saw the result, which can only be later.
WAIT = 60.0


async def until(name, cond, timeout=WAIT):
    """The wall time at which cond() was first seen true; a failed check and
    None on a timeout."""
    end = time.monotonic() + timeout
    while True:
        try:
            if cond():
                return time.time()
        except (TypeError, KeyError):
            pass
        if time.monotonic() >= end:
            check(f"{name}: within {timeout:.0f} s", True, False)
            return None
        await asyncio.sleep(0.05)


def remove(path):
    try:
        os.remove(path)
    except FileNotFoundError:
        pass


def field(key):
    return (state() or {}).get(key)


class Samples:
    """Every state the file showed, sampled every 50 ms: (wall time, active)."""

    def __init__(self):
        self.seen = []
        self.task = asyncio.ensure_future(self.run())

    async def run(self):
        while True:
            self.seen.append((time.time(), field("active")))
            await asyncio.sleep(0.05)

    def inactive_between(self, t0, t1):
        return any(a is False for t, a in self.seen if t0 <= t <= t1)


def start_helper(address):
    env = dict(os.environ, DBUS_SESSION_BUS_ADDRESS=address, XDG_RUNTIME_DIR=runtime)
    return subprocess.Popen([HELPER, "--hyprctl", hyprctl], env=env)


async def helper_tests(address):
    bus = await MessageBus(bus_address=address).connect()
    game = GameMode(bus)

    helper = start_helper(address)
    await until("first state file", lambda: state() is not None)
    check("no gamemoded: inactive file, nothing run",
          ({"active": False, "since": None, "clients": 0, "pids": []}, []), (state(), calls()))
    samples = Samples()

    # A launch that flickers to zero, with gamemoded appearing on the bus
    # (NameOwnerChanged) first. Each step waits until the helper has written
    # the count, so it has seen the zero.
    await bus.request_name(NAME)
    await game.register(101)
    await game.register(102)
    await until("two clients seen", lambda: field("clients") == 2)
    await game.unregister(101)
    await game.unregister(102)
    await until("the zero seen", lambda: field("clients") == 0)
    t_last = time.time()
    await game.register(103)
    await until("pid 103 seen", lambda: field("pids") == [103])
    check("clients and pids are raw", (1, [103]), (field("clients"), field("pids")))
    t_on = await until("on", lambda: field("active") is True)
    on = state()
    if t_on is not None:
        check("on no sooner than 2 s after the count last left zero", True, t_on >= t_last + ON)
        check("since: when it turned on", True, int(t_last + ON) <= on["since"] <= t_on)
    await until("the eval", lambda: calls() != [])
    check("on: Game mode applied over eval", ["eval desk_game_mode.on()"], calls())

    # The game restarted within the off delay.
    t_gone = time.time()
    await game.unregister(103)
    await until("no clients seen", lambda: field("clients") == 0)
    await asyncio.sleep(1)
    await game.register(104)
    t_back = await until("pid 104 seen", lambda: field("pids") == [104])
    check("relaunch within 10 s: same session, nothing more run",
          ({"active": True, "since": on["since"], "clients": 1, "pids": [104]}, 1),
          (state(), len(calls())))
    check("relaunch within 10 s: never off meanwhile", False,
          samples.inactive_between(t_gone, t_back or time.time()))

    # The watcher restarts mid-session, into a config without desk_game_mode.
    helper.terminate()
    helper.wait()
    open(no_global, "w").close()
    remove(log)
    helper = start_helper(address)
    await until("the restarted helper's three calls", lambda: len(calls()) >= 3)
    check("restart: same session, its since kept",
          {"active": True, "since": on["since"], "clients": 1, "pids": [104]}, state())
    check("restart: applied again; no desk_game_mode, so a reload",
          ["eval desk_game_mode.on()", "reload", "configerrors"], calls())
    remove(no_global)
    remove(log)

    # The end: off 10 s after the last client went.
    t_end = time.time()
    await game.unregister(104)
    t_off = await until("off", lambda: field("active") is False, OFF + WAIT)
    check("end: off, since cleared",
          {"active": False, "since": None, "clients": 0, "pids": []}, state())
    if t_off is not None:
        check("end: off no sooner than 10 s after the last client", True, t_off >= t_end + OFF)
    await until("the reload", lambda: len(calls()) >= 2)
    check("end: Game mode undone by a reload", ["reload", "configerrors"], calls())

    # gamemoded leaves the bus with a client registered: no clients at once.
    await game.register(105)
    await until("on again", lambda: field("active") is True)
    t_left = time.time()
    await bus.release_name(NAME)
    t_seen = await until("no clients after gamemoded left", lambda: field("clients") == 0)
    check("gamemoded gone: no clients, pids []", (0, []), (field("clients"), field("pids")))
    if t_seen is not None:
        check("gamemoded gone: still on until the off delay", False,
              samples.inactive_between(t_left, min(t_seen, t_left + OFF - 0.1)))

    samples.task.cancel()
    helper.terminate()
    helper.wait()
    bus.disconnect()


daemon, address = start_bus()
try:
    asyncio.run(helper_tests(address))
finally:
    daemon.terminate()
    daemon.wait()

sys.exit(1 if failed else 0)
