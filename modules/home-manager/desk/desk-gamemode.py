"""The desk's Game mode, mirroring Feral GameMode (gamemoded).

Watches gamemoded on the session bus (com.feralinteractive.GameMode at
/com/feralinteractive/GameMode: its GameRegistered and GameUnregistered
signals, then ListGames for the clients' pids) and debounces its client
count into one session (Session below):
  - on once gamemoded has had clients for ON_DELAY s without a break;
  - off once it has had none for OFF_DELAY s.
A game launch registers and drops several processes within a second, and a
launcher handing over to its game, or a game relaunched at once, leaves
gamemoded briefly with none.

Writes $XDG_RUNTIME_DIR/desk/gamemode.json, atomically (a temporary file
renamed in the same directory) and only when its content changes:
  {"active": bool,        the debounced session; Game mode is on while true
   "since": int | null,   unix seconds when the session turned on; null off
   "clients": int,        gamemoded's clients now, not debounced
   "pids": [int]}         their pids, from ListGames; [] while gamemoded is
                          not running (it is never started from here)
At start it reads that file back: a session it says is active stays on, with
the same `since`, while gamemoded has clients, and goes off OFF_DELAY s after
the start if it has none.

On each change of `active`, after writing the file, it applies Game mode in
Hyprland (hypr/gamemode.lua, which reads the same file whenever the config
loads): on, `hyprctl eval 'desk_game_mode.on()'`, or a config reload when
the running config has no `desk_game_mode` yet; off, a config reload. A
missing Hyprland is logged and the file is still written.

Logs to stderr; prints nothing on stdout. Runs until stopped.

--hyprctl PATH: the hyprctl to run (default: `hyprctl` on PATH). It finds the
session through HYPRLAND_INSTANCE_SIGNATURE in the environment.
"""

import argparse
import asyncio
import json
import os
import sys
import time

from dbus_fast import BusType, Message, MessageFlag, MessageType
from dbus_fast.aio import MessageBus

NAME = "com.feralinteractive.GameMode"
PATH = "/com/feralinteractive/GameMode"
ON_DELAY = 2
OFF_DELAY = 10


def note(text):
    sys.stderr.write(f"desk-gamemode: {text}\n")
    sys.stderr.flush()


class Session:
    """The debounced gamemoded session. Pure: the caller passes the time.

    `clients(n, now)` records gamemoded's count; `settle(now)` applies a
    debounce that has run out and returns whether `active` changed; `due(now)`
    is the seconds until the next `settle` can change anything, or None.
    """

    def __init__(self, now, active=False, since=None):
        self.active = active
        self.since = since if active else None
        self.present = False
        # When the count last went from none to some or back; the start
        # counts as such a change, so a session read back from the file is
        # debounced from there.
        self.changed = now

    def clients(self, count, now):
        present = count > 0
        if present != self.present:
            self.present = present
            self.changed = now

    def due(self, now):
        if self.present != self.active:
            delay = ON_DELAY if self.present else OFF_DELAY
            return max(0.0, self.changed + delay - now)
        return None

    def settle(self, now):
        if self.due(now) != 0.0:
            return False
        self.active = self.present
        self.since = int(now) if self.active else None
        return True


def read_state(path):
    """The (active, since) a previous run left in `path`, else (False, None)."""
    try:
        with open(path) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return False, None
    if not isinstance(data, dict) or data.get("active") is not True:
        return False, None
    since = data.get("since")
    if not isinstance(since, int) or isinstance(since, bool):
        return False, None
    return True, since


def write_state(path, state):
    """Writes `state` to `path` atomically; returns False if it failed."""
    directory = os.path.dirname(path)
    tmp = os.path.join(directory, f".{os.path.basename(path)}.{os.getpid()}")
    try:
        os.makedirs(directory, exist_ok=True)
        with open(tmp, "w") as f:
            json.dump(state, f)
            f.write("\n")
        os.replace(tmp, path)
    except OSError as e:
        note(f"cannot write {path}: {e}")
        return False
    return True


class Watcher:
    def __init__(self, bus, path, hyprctl):
        self.bus = bus
        self.path = path
        self.hyprctl_path = hyprctl
        active, since = read_state(path)
        self.session = Session(time.time(), active, since)
        self.pids = []
        self.written = None
        self.timer = None
        # Serialises the Hyprland calls so they apply in the order of the
        # changes; `applied` is the last state Hyprland was given. A session
        # read back as active is given to Hyprland again (applying it twice
        # changes nothing, and the running config may have lost it); an
        # inactive one is taken as Hyprland's, so a start does not reload.
        self.lock = asyncio.Lock()
        self.applied = None if active else False
        self.listing = False
        self.again = False

    def state(self):
        return {"active": self.session.active, "since": self.session.since,
                "clients": len(self.pids), "pids": self.pids}

    def publish(self):
        state = self.state()
        if state != self.written and write_state(self.path, state):
            self.written = state

    def step(self):
        """Settles the session, writes the file, applies a change, re-arms the timer."""
        now = time.time()
        if self.timer:
            self.timer.cancel()
            self.timer = None
        self.session.settle(now)
        self.publish()
        if self.session.active != self.applied:
            later(self.apply())
        due = self.session.due(now)
        if due is not None:
            self.timer = asyncio.get_running_loop().call_later(due, self.step)

    async def list_games(self):
        """gamemoded's client pids, [] when it is not running."""
        reply = await self.bus.call(Message(destination=NAME, path=PATH, interface=NAME,
                                            member="ListGames", flags=MessageFlag.NO_AUTOSTART))
        if reply.message_type != MessageType.METHOD_RETURN:
            return []
        return sorted(int(pid) for pid, _ in reply.body[0])

    async def refresh(self):
        # Signals come in bursts at a launch: one ListGames at a time, and
        # one more after it if any came during it.
        if self.listing:
            self.again = True
            return
        self.listing = True
        try:
            while True:
                self.again = False
                self.pids = await self.list_games()
                self.session.clients(len(self.pids), time.time())
                self.step()
                if not self.again:
                    break
        finally:
            self.listing = False

    def on_message(self, msg):
        if msg.message_type != MessageType.SIGNAL:
            return
        if msg.member == "NameOwnerChanged" and msg.body and msg.body[0] == NAME:
            later(self.refresh())
        elif msg.interface == NAME and msg.member in ("GameRegistered", "GameUnregistered"):
            later(self.refresh())

    async def hyprctl(self, *args):
        try:
            proc = await asyncio.create_subprocess_exec(
                self.hyprctl_path, *args, stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.STDOUT)
        except OSError as e:
            return None, str(e)
        try:
            out, _ = await asyncio.wait_for(proc.communicate(), 5)
        except asyncio.TimeoutError:
            proc.kill()
            await proc.wait()
            return None, "Hyprland did not answer within 5 s"
        text = out.decode(errors="replace").strip()
        return (text, None) if proc.returncode == 0 else (None, text)

    async def reload(self):
        out, err = await self.hyprctl("reload")
        if out is None:
            note(f"hyprctl reload: {err}")
            return False
        # The reload's errors, before a later eval empties Hyprland's list.
        errors, _ = await self.hyprctl("configerrors")
        if errors:
            note(f"hyprctl configerrors: {errors}")
        return True

    async def apply(self):
        async with self.lock:
            active = self.session.active
            if active == self.applied:
                return
            if active:
                out, err = await self.hyprctl("eval", "desk_game_mode.on()")
                if out == "ok":
                    note("Game mode on")
                    self.applied = active
                    return
                text = out if out is not None else err
                # Lua 5.5's message for indexing a missing global: a config
                # loaded before gamemode.lua was in it.
                if "global 'desk_game_mode'" not in text:
                    note(f"hyprctl eval: {text}")
                    return
                note("desk_game_mode is not loaded: hyprctl reload")
            if await self.reload():
                note("Game mode on" if active else "Game mode off")
                self.applied = active


# Running tasks; asyncio keeps only weak references.
TASKS = set()


def later(coro):
    task = asyncio.ensure_future(coro)
    TASKS.add(task)
    task.add_done_callback(TASKS.discard)


async def main(args):
    runtime = os.environ.get("XDG_RUNTIME_DIR")
    if not runtime:
        raise SystemExit("desk-gamemode: XDG_RUNTIME_DIR is not set")
    bus = await MessageBus(bus_type=BusType.SESSION).connect()
    watcher = Watcher(bus, os.path.join(runtime, "desk", "gamemode.json"), args.hyprctl)
    bus.add_message_handler(watcher.on_message)
    for rule in [
        f"type='signal',sender='{NAME}',interface='{NAME}',path='{PATH}'",
        "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',"
        f"member='NameOwnerChanged',arg0='{NAME}'",
    ]:
        await bus.call(Message(destination="org.freedesktop.DBus", path="/org/freedesktop/DBus",
                               interface="org.freedesktop.DBus", member="AddMatch",
                               signature="s", body=[rule]))
    # After the match rules, so a change between the two is not lost.
    await watcher.refresh()
    await bus.wait_for_disconnect()


def parse():
    p = argparse.ArgumentParser(prog="desk-gamemode")
    p.add_argument("--hyprctl", default="hyprctl", metavar="PATH")
    return p.parse_args()


if __name__ == "__main__":
    asyncio.run(main(parse()))
