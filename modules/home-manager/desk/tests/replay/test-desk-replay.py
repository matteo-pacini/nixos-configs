"""desk-replay: its pure functions, then the built daemon and command line
against fake gpu-screen-recorder, gsr-cli, hyprctl, pw-play, busctl and qs
(fakes/, built into the helper by tests/default.nix), with the test playing
desk-gamemode (gamemode.json) and Hyprland's event socket.

Usage: test-desk-replay.py <desk-replay> <desk-replay.py> <work dir>

The fakes log to $FAKE/log; hyprctl answers from $FAKE/clients.json and
$FAKE/monitors.json, which the test rewrites before sending an event.
"""

import importlib.util
import json
import os
import signal
import socket
import subprocess
import sys
import threading
import time

HELPER, SOURCE, WORK = sys.argv[1:4]

spec = importlib.util.spec_from_file_location("desk_replay", SOURCE)
dr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dr)

FAILURES = []


def check(name, cond, detail=""):
    if not cond:
        FAILURES.append(f"{name}: {detail}")
        print(f"FAIL {name}: {detail}", flush=True)
    else:
        print(f"ok   {name}", flush=True)


# --- pure functions ------------------------------------------------------

GAME = 0x55d0c0ffee10
OTHER = 0x55d0c0ffee20
MON = [{"id": 0, "name": "DP-1", "width": 2560, "height": 1440, "activeWorkspace": {"id": 1}},
       {"id": 1, "name": "DP-2", "width": 1920, "height": 1080, "activeWorkspace": {"id": 6}}]


def client(addr, pid, cls, title="Test Game", monitor=0, fullscreen=0, ws=1, focus=3):
    return {"address": hex(addr), "mapped": True, "pid": pid, "class": cls, "title": title,
            "monitor": monitor, "fullscreen": fullscreen, "workspace": {"id": ws},
            "focusHistoryID": focus}


parents = {500: 400, 400: 300, 300: 1, 600: 1}
editor = client(OTHER, 600, "org.example.Editor", "Notes", focus=0)
check("game window by pid",
      dr.find_game_window([editor, client(GAME, 300, "example-game")], [300], parents.get)[1] == "pid")
found, how = dr.find_game_window([editor, client(GAME, 500, "example-game")], [300], parents.get)
check("game window by an ancestor pid", how == "child of a pid" and found["address"] == hex(GAME), how)
found, how = dr.find_game_window([editor, client(GAME, 700, "steam_app_123")], [], parents.get)
check("game window by the games rule's class", how == "class" and found["address"] == hex(GAME), how)
check("Steam's own window is no game",
      dr.find_game_window([editor, client(GAME, 700, "steam")], [], parents.get) == (None, None))
two = [client(OTHER, 701, "a.exe", focus=0), client(GAME, 702, "b.exe", fullscreen=2, focus=4)]
check("a fullscreen candidate first", dr.find_game_window(two, [], parents.get)[0]["address"] == hex(GAME))
two = [client(OTHER, 701, "a.exe", focus=5), client(GAME, 702, "b.exe", focus=1)]
check("then the most recently focused", dr.find_game_window(two, [], parents.get)[0]["address"] == hex(GAME))

native = client(GAME, 800, "native-game", fullscreen=2, focus=0)
found, how = dr.focused_fullscreen([editor | {"focusHistoryID": 1}, native], MON)
check("fallback: the focused fullscreen window on DP-1",
      found is not None and found["address"] == hex(GAME) and how == "focused fullscreen on DP-1", how)
for name, cs in (
    ("a focused window that is not fullscreen", [editor]),
    ("a focused maximised window", [client(GAME, 800, "native-game", fullscreen=1, focus=0)]),
    ("a focused fullscreen window on DP-2", [client(GAME, 800, "native-game", monitor=1, fullscreen=2, ws=6, focus=0)]),
    ("a fullscreen window on DP-1 without focus", [editor, client(GAME, 800, "native-game", fullscreen=2, focus=1)]),
    ("a desk window", [client(GAME, 900, "org.quickshell", "desk", fullscreen=2, focus=0)]),
    ("an unmapped window", [native | {"mapped": False}]),
):
    check(f"no fallback onto {name}", dr.focused_fullscreen(cs, MON) == (None, None), name)

t = dr.window_target(client(GAME, 1, "steam_app_1", monitor=1, fullscreen=3), MON)
check("window target", t == {"kind": "window", "address": hex(GAME), "class": "steam_app_1",
                             "title": "Test Game", "monitor": "DP-2", "fullscreen": True}, t)
check("maximised is not fullscreen",
      dr.window_target(client(GAME, 1, "x", fullscreen=1), MON)["fullscreen"] is False)
check("held over a mode-2 fullscreen window on a shown workspace",
      dr.fullscreen_shown(MON, [client(GAME, 1, "x", fullscreen=2, ws=1)]))
check("not over one on a hidden workspace",
      not dr.fullscreen_shown(MON, [client(GAME, 1, "x", fullscreen=2, ws=3)]))
check("not over a maximised window", not dr.fullscreen_shown(MON, [client(GAME, 1, "x", fullscreen=1)]))
check("gamemode.json read", dr.gamemode_of({"active": True, "since": 5, "pids": [1, "x"]}) == (True, 5, [1]))
check("gamemode.json broken", dr.gamemode_of(["x"]) == (False, None, []))

args = dr.gsr_args({"kind": "window", "address": "0x1", "game": True}, (2560, 1440), 120, "/clips", 40000, "/s")[1:]
check("gsr args, game window", args == [
    "-w", "portal", "-restore-portal-session", "no", "-s", "2560x1440",
    "-c", "mkv", "-k", "hevc", "-bm", "cbr", "-q", "40000", "-f", "60",
    "-a", "default_output", "-a", "default_input", "-r", "120", "-replay-storage", "ram",
    "-o", "/clips", "-ipc", "/s", "-v", "no", "-cursor", "no"], args)
args = dr.gsr_args({"kind": "monitor", "name": "DP-1"}, None, 120, "/clips", 40000, "/s")[1:]
check("gsr args, monitor", args[:2] == ["-w", "DP-1"] and "-s" not in args and args[-1] == "yes", args)
# A gsr that cannot start leaves no pending request for the picker.
os.environ["XDG_RUNTIME_DIR"] = os.path.join(WORK, "unit-rt")
dr.GSR = os.path.join(WORK, "no-such-gsr")
unit = dr.Daemon(120, os.path.join(WORK, "unit-clips"), 40000)
err = unit.start({"kind": "window", "address": hex(GAME), "class": "x", "title": "x", "monitor": "DP-1",
                  "fullscreen": False}, "manual", MON)
check("a failed gsr start is said", err is not None and err.startswith("gsr did not start"), err)
check("a failed gsr start drops its request", not os.path.exists(unit.p["pick"]))
del os.environ["XDG_RUNTIME_DIR"]

check("exit reasons", dr.exit_reason(3).startswith("capture failed") and dr.exit_reason(-9).endswith("(signal 9)")
      and dr.exit_reason(77) == "gsr exited with 77")


# --- the daemon against fakes --------------------------------------------

RT = os.path.join(WORK, "rt")
DESK = os.path.join(RT, "desk")
FAKE = os.path.join(WORK, "fake")
CLIPS = os.path.join(WORK, "clips")
for d in (DESK, FAKE, CLIPS, os.path.join(RT, "hypr", "test_sig")):
    os.makedirs(d, exist_ok=True)
with open(os.path.join(CLIPS, "Replay_2026-12-01_10-00-00.mkv"), "w") as f:
    f.write("old")
with open(os.path.join(CLIPS, "gamerecording.pb"), "w"):
    pass
os.makedirs(os.path.join(CLIPS, "timelines"))

ENV = dict(os.environ, XDG_RUNTIME_DIR=RT, FAKE=FAKE, HYPRLAND_INSTANCE_SIGNATURE="test_sig")


def put(name, data):
    path = os.path.join(FAKE, name) if not name.startswith("/") else name
    with open(path + ".tmp", "w") as f:
        json.dump(data, f)
    os.replace(path + ".tmp", path)


def gamemode(active, since=None, pids=()):
    put(os.path.join(DESK, "gamemode.json"), {"active": active, "since": since, "clients": len(pids), "pids": list(pids)})


def state():
    try:
        with open(os.path.join(DESK, "replay.json")) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def log():
    try:
        with open(os.path.join(FAKE, "log")) as f:
            return f.read()
    except OSError:
        return ""


def wait(what, cond, timeout=30):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if cond():
            return True
        time.sleep(0.05)
    check(what, False, f"timed out; state {json.dumps(state())}\nlog:\n{log()}")
    return False


def gsr_logged():
    """Waits for the gsr just started to log its arguments; the daemon says
    "on" before the fake has run."""
    wait("gsr logged its start", lambda: log().rstrip().rsplit("\n", 1)[-1].startswith("gsr -w"))


def cli(*args, timeout=30):
    return subprocess.run([HELPER, *args], env=ENV, capture_output=True, text=True, timeout=timeout)


class Events:
    """Hyprland's event socket, played by the test."""

    def __init__(self):
        path = os.path.join(RT, "hypr", "test_sig", ".socket2.sock")
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(path)
        self.server.listen(4)
        self.conn = None
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        while True:
            conn, _ = self.server.accept()
            self.conn = conn

    def send(self, line):
        wait("the daemon connects to the event socket", lambda: self.conn is not None)
        self.conn.sendall((line + "\n").encode())


GAME_PID = 4242
clients = []
put("clients.json", clients)
put("monitors.json", MON)
events = Events()


def pick_for(address):
    """The pending request names this window, for a new gsr."""
    try:
        with open(os.path.join(DESK, "replay-pick.json")) as f:
            p = json.load(f)
    except (OSError, ValueError):
        return False
    return p.get("address") == hex(address) and p.get("kind") == "start"


def set_clients(cs, event="openwindow>>x"):
    put("clients.json", cs)
    events.send(event)


def start_daemon():
    return subprocess.Popen([HELPER, "daemon", "--seconds", "120", "--directory", CLIPS, "--kbps", "40000"],
                            env=ENV, stdin=subprocess.DEVNULL)


daemon = start_daemon()
try:
    wait("replay.json written at start", lambda: state() is not None)
    s = state()
    check("off at start", s["state"] == "off" and s["why"] is None and s["target"] is None
          and s["replaySeconds"] == 120 and s["directory"] == CLIPS and not s["gamemode"], s)
    check("clips: gsr's only", [c["name"] for c in s["clips"]] == ["Replay_2026-12-01_10-00-00.mkv"], s["clips"])

    r = cli("status")
    check("status prints replay.json", r.returncode == 0 and json.loads(r.stdout)["state"] == "off", r)

    r = cli("toggle")
    check("toggle with no game: pick", r.returncode == 0 and r.stdout.strip() == "pick", r)
    check("toggle with no game opens the shell's picker", "qs ipc call recording pick" in log(), log())
    check("toggle with no game starts nothing", "gsr " not in log())

    r = cli("save")
    check("save while off fails", r.returncode == 1 and "off" in r.stderr, r)
    wait("save while off: error sound and card", lambda: "dialog-warning.oga" in log() and "Replay not saved" in log())

    # A gamemode session, before the game's window exists.
    gamemode(True, 1000, [GAME_PID])
    wait("a session waits for the game's window", lambda: state()["state"] == "waiting")
    s = state()
    check("waiting, by gamemode", s["why"] == "gamemode" and s["gamemode"] and s["session"] == 1000, s)
    game = client(GAME, GAME_PID, "steam_app_123", fullscreen=2)
    set_clients([editor, game])
    wait("the game's window starts gsr", lambda: state()["state"] == "on")
    s = state()
    check("target is the game's window", s["target"] == {"kind": "window", "address": hex(GAME),
                                                         "class": "steam_app_123", "title": "Test Game",
                                                         "monitor": "DP-1", "fullscreen": True}, s)
    check("lastTarget follows", s["lastTarget"] == s["target"])
    check("since set", isinstance(s["since"], int))
    wait("gsr through the portal at the monitor's size, no cursor",
         lambda: "-w portal -restore-portal-session no -s 2560x1440" in log() and "-cursor no" in log())
    pick = json.load(open(os.path.join(DESK, "replay-pick.json")))
    check("a pending request for the picker, for a new gsr", pick["address"] == hex(GAME) and pick.get("kind") == "start", pick)

    # Save over the fullscreen game: the sound now, the card after.
    r = cli("save")
    check("save prints the path", r.returncode == 0 and r.stdout.strip().endswith("Replay_2026-12-04_21-40-01.mkv"), r)
    s = state()
    check("save: seq 1", s["lastSave"]["seq"] == 1 and s["lastSave"]["path"].endswith("-01.mkv") and s["state"] == "on", s)
    check("save: the clip listed first", s["clips"][0]["name"] == "Replay_2026-12-04_21-40-01.mkv", s["clips"])
    wait("save: the sound", lambda: "camera-shutter.oga" in log())
    time.sleep(1)
    check("save: the card held over fullscreen", "Replay saved" not in log(), log())
    set_clients([editor, dict(game, fullscreen=0, monitor=1, workspace={"id": 6})], "movewindowv2>>x,6,6")
    wait("the card after fullscreen ends", lambda: "Replay saved Replay_2026-12-04_21-40-01.mkv" in log())
    check("the card: normal urgency, no hints",
          "susssasa{sv}i Replay 0  Replay saved Replay_2026-12-04_21-40-01.mkv 0 0 8000" in log(), log())
    wait("the target follows the window's monitor and fullscreen",
         lambda: state()["target"]["monitor"] == "DP-2" and state()["target"]["fullscreen"] is False)

    # Off by hand during the session: off until the next game.
    r = cli("toggle")
    check("toggle stops", r.returncode == 0 and r.stdout.strip() == "off", r)
    s = state()
    check("off until next game", s["state"] == "off" and s["offUntilNextGame"] and s["lastStop"]["reason"] == "manual", s)
    check("gsr stopped with SIGINT", "gsr stopped" in log(), log())
    check("no pending request left", not os.path.exists(os.path.join(DESK, "replay-pick.json")))
    gsr_runs = log().count("gsr -w")
    gamemode(True, 1000, [GAME_PID, 4243])
    time.sleep(2.5)
    check("the same session does not start it again", state()["state"] == "off" and log().count("gsr -w") == gsr_runs)
    gamemode(False)
    wait("the session's end clears off-until-next-game", lambda: not state()["offUntilNextGame"])

    # A new session starts it again; its end stops a buffer it started.
    gamemode(True, 2000, [GAME_PID])
    wait("a new session starts it", lambda: state()["state"] == "on" and state()["why"] == "gamemode")
    gamemode(False)
    wait("the session's end stops it", lambda: state()["state"] == "off")
    check("stopped as gamemode-ended", state()["lastStop"]["reason"] == "gamemode-ended", state())

    # Started by hand during a session: it outlives the session.
    gamemode(True, 3000, [GAME_PID])
    wait("session 3000 starts it", lambda: state()["state"] == "on")
    cli("toggle")
    r = cli("toggle")
    check("toggle in a session starts on the game", r.returncode == 0 and r.stdout.strip() == "on", r)
    s = state()
    check("started by hand", s["state"] == "on" and s["why"] == "manual" and not s["offUntilNextGame"], s)
    check("the shortcut's start: a request for the game's window", pick_for(GAME))
    gamemode(False)
    time.sleep(2.5)
    check("a manual buffer outlives the session", state()["state"] == "on" and state()["why"] == "manual", state())

    # The captured window closes.
    set_clients([editor], f"closewindow>>{GAME:x}")
    wait("a closed window stops it", lambda: state()["state"] == "off")
    s = state()
    check("stopped as window-closed", s["lastStop"]["reason"] == "window-closed"
          and s["lastStop"]["detail"] == "Test Game closed", s)
    wait("the window-closed card", lambda: "Replay buffer off Test Game closed." in log())

    # A buffer the session started waits for the game's next window when its
    # window closes mid-session (a launcher, a relaunch): a new gsr, later.
    game = dict(game, fullscreen=0)
    set_clients([editor, game])
    gamemode(True, 4000, [GAME_PID])
    wait("session 4000 starts it", lambda: state()["state"] == "on" and state()["why"] == "gamemode")
    gsr_logged()
    runs = log().count("gsr -w")
    set_clients([editor], f"closewindow>>{GAME:x}")
    wait("mid-session, a closed window goes back to waiting", lambda: state()["state"] == "waiting")
    s = state()
    check("waiting again, by gamemode", s["why"] == "gamemode" and s["target"] is None
          and s["lastStop"]["reason"] == "window-closed", s)
    wait("its card", lambda: "Replay buffer off Test Game closed.\nWaiting for the game's next window." in log())
    check("no gsr while waiting", log().count("gsr -w") == runs and "gsr stopped" in log().split("gsr -w")[-1], log())
    GAME2 = 0x55d0c0ffee30
    game2 = client(GAME2, GAME_PID, "steam_app_123", "Test Game 2")
    set_clients([editor, game2])
    wait("the next window starts a new gsr", lambda: state()["state"] == "on")
    check("on the new window", state()["target"]["address"] == hex(GAME2), state())
    check("the reopened window: a request for the new gsr", pick_for(GAME2))
    wait("a second gsr", lambda: log().count("gsr -w") == runs + 1)
    # Started by hand, it stops when its window closes, session or not.
    cli("toggle")
    r = cli("start", "window:" + hex(GAME2))
    check("started by hand in the session", r.returncode == 0 and state()["why"] == "manual", r)
    set_clients([editor], f"closewindow>>{GAME2:x}")
    wait("a manual buffer's closed window stops it", lambda: state()["state"] == "off")
    check("stopped, not waiting", state()["lastStop"]["reason"] == "window-closed" and state()["why"] is None, state())
    gamemode(False)
    wait("session 4000 ends", lambda: not state()["gamemode"])

    # A native game no rule finds: the session takes the focused fullscreen
    # window on DP-1, and nothing short of that.
    NATIVE = 0x55d0c0ffee40
    DESKWIN = 0x55d0c0ffee50
    term = client(OTHER, 600, "org.example.Terminal", "Shell", focus=0)
    native = client(NATIVE, 800, "native-game", "Native Game", monitor=1, fullscreen=2, ws=6, focus=1)
    put("clients.json", [term, native])
    runs = log().count("gsr -w")
    gamemode(True, 4500, [GAME_PID])
    wait("session 4500 waits", lambda: state()["state"] == "waiting")
    set_clients([term, native], "activewindow>>x")
    time.sleep(1.5)
    check("no fallback onto a focused terminal or a fullscreen window on DP-2",
          state()["state"] == "waiting" and log().count("gsr -w") == runs, state())
    set_clients([term | {"focusHistoryID": 2}, native | {"focusHistoryID": 1},
                 client(DESKWIN, 900, "org.quickshell", "desk", fullscreen=2, focus=0)], "activewindow>>x")
    time.sleep(1.5)
    check("no fallback onto a desk window", state()["state"] == "waiting" and log().count("gsr -w") == runs, state())
    native = native | {"monitor": 0, "workspace": {"id": 1}, "focusHistoryID": 0}
    set_clients([term | {"focusHistoryID": 1}, native], "fullscreen>>1")
    wait("the focused fullscreen window on DP-1 starts gsr", lambda: state()["state"] == "on")
    s = state()
    check("on the native game, by gamemode", s["why"] == "gamemode" and (s["target"] or {}).get("address") == hex(NATIVE), s)
    wait("the fallback's window without the cursor", lambda: log().count("gsr -w") == runs + 1
         and log().split("gsr -w")[-1].split("\n")[0].endswith("-cursor no"))
    gamemode(False)
    wait("session 4500 ends", lambda: state()["state"] == "off" and not state()["gamemode"])

    # The rules win over the fallback.
    put("clients.json", [native, client(GAME, 4300, "steam_app_9", "Steam Game", focus=3)])
    gamemode(True, 4600, [GAME_PID])
    wait("session 4600 starts it", lambda: state()["state"] == "on")
    check("a rule's window before the focused fullscreen one", (state()["target"] or {}).get("address") == hex(GAME), state())
    gamemode(False)
    wait("session 4600 ends", lambda: state()["state"] == "off" and not state()["gamemode"])

    # gsr asks the portal again while the window is still there: a new request.
    game = dict(game, fullscreen=0)
    put("clients.json", [editor, game])
    with open(os.path.join(FAKE, "gsr-mode"), "w") as f:
        f.write("again")
    r = cli("start", "window:" + hex(GAME))
    check("start window", r.returncode == 0 and r.stdout.strip() == "on", r)
    os.unlink(os.path.join(DESK, "replay-pick.json"))
    # Written from the target alone: Hyprland not answering does not delay it.
    open(os.path.join(FAKE, "hyprctl-down"), "w").close()
    wait("a new request when gsr asks the portal again",
         lambda: os.path.exists(os.path.join(DESK, "replay-pick.json")))
    again = json.load(open(os.path.join(DESK, "replay-pick.json")))
    check("that request is marked again", again["address"] == hex(GAME) and again.get("kind") == "again", again)
    os.unlink(os.path.join(FAKE, "hyprctl-down"))
    wait("a window started by hand keeps the cursor", lambda: log().split("gsr -w")[-1].split("\n")[0].endswith("-cursor yes"))
    cli("stop")

    # A monitor through KMS; an unknown one refused.
    os.unlink(os.path.join(FAKE, "gsr-mode"))
    r = cli("start", "monitor:DP-1")
    check("start monitor", r.returncode == 0 and state()["target"] == {"kind": "monitor", "name": "DP-1"}, r)
    wait("KMS capture, no size", lambda: "gsr -w DP-1 -c mkv" in log())
    check("a monitor: no portal request", not os.path.exists(os.path.join(DESK, "replay-pick.json")))
    r = cli("start", "monitor:HDMI-A-9")
    check("an unknown monitor is refused", r.returncode == 1 and "no monitor HDMI-A-9" in r.stderr, r)
    r = cli("start", "window:0x1234")
    check("an unknown window is refused", r.returncode == 1 and "no window" in r.stderr, r)

    # A failed save.
    r = cli("start", "monitor:DP-1")
    open(os.path.join(FAKE, "save-fail"), "w").close()
    r = cli("save")
    check("a failed save fails", r.returncode == 1 and "fake save failure" in r.stderr, r)
    s = state()
    check("a failed save: lastError, seq kept", s["lastError"]["text"] == "fake save failure"
          and s["lastSave"]["seq"] == 1 and s["state"] == "on", s)
    wait("a failed save's card", lambda: "Replay not saved fake save failure" in log())
    os.unlink(os.path.join(FAKE, "save-fail"))
    r = cli("save")
    check("the next save counts on", r.returncode == 0 and state()["lastSave"]["seq"] == 2
          and state()["lastError"] is None, (r, state()))
    cli("stop")

    # gsr exits on its own.
    with open(os.path.join(FAKE, "gsr-mode"), "w") as f:
        f.write("fail:3")
    cli("start", "window:" + hex(GAME))
    wait("gsr's exit turns it off", lambda: state()["state"] == "off")
    s = state()
    check("failed, with gsr's reason", s["lastStop"]["reason"] == "failed"
          and s["lastStop"]["detail"] == "capture failed (the target is gone): fake failure", s)
    check("lastError on a failed start", s["lastError"]["text"].startswith("capture failed"), s)
    wait("the failure's card", lambda: "Replay buffer stopped capture failed" in log())
    os.unlink(os.path.join(FAKE, "gsr-mode"))

    # A restart keeps the save count; stopping removes replay.json. A
    # buffer the session started comes back while that session runs.
    put("clients.json", [editor, game])
    gamemode(True, 5000, [GAME_PID])
    wait("session 5000 starts it", lambda: state()["state"] == "on" and state()["why"] == "gamemode")
    gsr_logged()
    runs = log().count("gsr -w")
    daemon.send_signal(signal.SIGTERM)
    daemon.wait(10)
    check("replay.json removed at exit", state() is None)
    r = cli("toggle")
    check("the command without the daemon", r.returncode == 1 and "not running" in r.stderr, r)
    daemon = start_daemon()
    wait("restarted", lambda: state() is not None)
    check("seq kept across a restart", state()["lastSave"]["seq"] == 2, state())
    wait("the session's buffer comes back after a restart",
         lambda: state()["state"] == "on" and state()["why"] == "gamemode")
    wait("with a new gsr", lambda: log().count("gsr -w") == runs + 1)
    check("after the daemon's restart: a request for the new gsr", pick_for(GAME))

    # The session ends during a save: the save finishes, then the buffer stops.
    open(os.path.join(FAKE, "save-slow"), "w").close()
    saving = subprocess.Popen([HELPER, "save"], env=ENV, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    wait("saving", lambda: state()["state"] == "saving")
    gamemode(False)
    out, err = saving.communicate(timeout=30)
    check("a save outlives the session's end", saving.returncode == 0 and state()["lastSave"]["seq"] == 3, (out, err))
    wait("then the session's end stops it", lambda: state()["state"] == "off")
    check("stopped as gamemode-ended after the save", state()["lastStop"]["reason"] == "gamemode-ended", state())
    os.unlink(os.path.join(FAKE, "save-slow"))
finally:
    daemon.send_signal(signal.SIGTERM)
    try:
        daemon.wait(10)
    except subprocess.TimeoutExpired:
        daemon.kill()

if FAILURES:
    print(f"{len(FAILURES)} failure(s)")
    sys.exit(1)
print("all passed")
