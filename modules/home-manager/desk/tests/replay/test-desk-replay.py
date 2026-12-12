"""desk-replay: its pure functions, then the built daemon and command line
against fake gpu-screen-recorder, gsr-cli, hyprctl, pw-play, busctl and qs
(fakes/, built into the helper by tests/default.nix), with the test playing
desk-gamemode (gamemode.json) and Hyprland's event socket.

Usage: test-desk-replay.py <desk-replay> <desk-replay.py> <work dir>

The fakes log to $FAKE/log; hyprctl answers from $FAKE/clients.json and
$FAKE/monitors.json, which the test rewrites before sending an event, and
gpu-screen-recorder's --info and --list-monitors from $FAKE/info and
$FAKE/list-monitors.
"""

import importlib.util
import json
import os
import re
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

SETTINGS = {"length": 120, "codec": "hevc", "rate": "cbr", "kbps": 40000, "quality": "very_high",
            "container": "mkv", "microphone": False}
HW = ["h264", "hevc", "hevc_10bit"]

args = dr.gsr_args({"kind": "window", "address": "0x1", "game": True}, (2560, 1440), SETTINGS, "/clips", "/s", [])[1:]
check("gsr args, game window, the default settings", args == [
    "-w", "portal", "-restore-portal-session", "no", "-s", "2560x1440",
    "-k", "hevc", "-bm", "cbr", "-q", "40000", "-c", "mkv", "-f", "60",
    "-a", "default_output", "-r", "600", "-replay-storage", "ram",
    "-o", "/clips", "-ipc", "/s", "-v", "no", "-cursor", "no"], args)
args = dr.gsr_args({"kind": "monitor", "name": "DP-1"}, None, SETTINGS, "/clips", "/s", ["DP-1", "DP-2"])[1:]
check("gsr args, a monitor gsr lists: KMS", args[:3] == ["-w", "DP-1", "-k"] and "-s" not in args and args[-1] == "yes", args)
args = dr.gsr_args({"kind": "monitor", "name": "DP-3"}, None, SETTINGS, "/clips", "/s", ["DP-1"])[1:]
check("gsr args, a monitor gsr does not list: the portal",
      args[:5] == ["-w", "portal", "-restore-portal-session", "no", "-k"] and "-s" not in args, args)
check("portal requests: a window, a monitor gsr does not list, none for KMS",
      dr.portal_request({"kind": "window", "address": "0x1"}, ["DP-1"]) == {"address": "0x1"}
      and dr.portal_request({"kind": "monitor", "name": "DP-3"}, ["DP-1"]) == {"output": "DP-3"}
      and dr.portal_request({"kind": "monitor", "name": "DP-1"}, ["DP-1"]) is None)


def encoder_args(**changes):
    """The settings' part of gsr's command line, -k up to -r."""
    a = " ".join(dr.gsr_args({"kind": "monitor", "name": "DP-1"}, None, dict(SETTINGS, **changes), "/clips", "/s",
                             ["DP-1"])[3:])
    head, sep, _ = a.partition(" -r 600 -replay-storage ram ")
    return head if sep else a


for name, changes, want in (
    ("cbr: the bitrate", {}, "-k hevc -bm cbr -q 40000 -c mkv -f 60 -a default_output"),
    ("qp: the quality", {"rate": "qp", "quality": "ultra"}, "-k hevc -bm qp -q ultra -c mkv -f 60 -a default_output"),
    ("vbr: the quality", {"rate": "vbr", "kbps": 60000}, "-k hevc -bm vbr -q very_high -c mkv -f 60 -a default_output"),
    ("h264_software: the CPU encoder", {"codec": "h264_software", "rate": "qp", "quality": "medium"},
     "-k h264 -encoder cpu -bm qp -q medium -c mkv -f 60 -a default_output"),
    ("hevc_10bit, mp4", {"codec": "hevc_10bit", "container": "mp4", "kbps": 22000},
     "-k hevc_10bit -bm cbr -q 22000 -c mp4 -f 60 -a default_output"),
    ("the microphone", {"microphone": True}, "-k hevc -bm cbr -q 40000 -c mkv -f 60 -a default_output -a default_input"),
):
    check(f"gsr args, {name}", encoder_args(**changes) == want, encoder_args(**changes))

INFO = """section=system_info
display_server|wayland
supports_app_audio|yes
is_steam_deck|no
gsr_version|6.2.1
section=gpu_info
vendor|amd
card_path|/dev/dri/card1
section=video_codecs
h264
h264_software
hevc
hevc_hdr
hevc_10bit
vp9
av1_10bit
h264_vulkan
hevc_vulkan
section=video_yuv444
av1
section=image_formats
png
section=containers
mp4
mkv
section=capture_options
DP-1|2560x1440
portal
"""
check("--info: the hardware codecs, in the desk's order, no HDR, vp9 or Vulkan",
      dr.parse_info(INFO) == ["h264", "hevc", "hevc_10bit", "av1_10bit"], dr.parse_info(INFO))
check("--info: software only", dr.parse_info(
    "section=video_codecs\nh264_software\nvp8\nsection=video_yuv444\nhevc\nh264_software\n") == ["h264_software"])
check("--info: nothing usable", dr.parse_info("section=video_codecs\nvp8\nhevc_vulkan\nsection=x\nhevc\n") == []
      and dr.parse_info("") == [])
check("--list-monitors", dr.parse_monitors("DP-1|2560x1440\nHDMI-A-1|1920x1080\n\nnot a monitor\n|1x1\n")
      == ["DP-1", "HDMI-A-1"])

check("settings: the defaults with no file", dr.normalize(None, HW) == SETTINGS)
check("settings: without hevc, the first codec listed", dr.normalize(None, ["h264", "av1"])["codec"] == "h264")
saved = {"length": 600, "codec": "hevc_10bit", "rate": "qp", "kbps": 60000, "quality": "ultra", "container": "mp4",
         "microphone": True}
check("settings: a valid file kept", dr.normalize(saved, HW) == saved)
check("settings: values not allowed are defaults", dr.normalize(
    {"length": 45, "codec": "vp9", "rate": "abr", "kbps": "60000", "quality": "best", "container": "webm",
     "microphone": 1, "other": 2}, HW) == SETTINGS)
check("settings: a saved codec no longer listed is the default", dr.normalize({"codec": "av1"}, HW)["codec"] == "hevc")
check("settings: vbr on the CPU encoder is qp",
      dr.normalize({"codec": "h264_software", "rate": "vbr"}, ["h264_software"])["rate"] == "qp")
check("rates: no vbr on the CPU encoder", dr.rates("h264_software") == ["cbr", "qp"] and dr.rates("hevc") == ["cbr", "qp", "vbr"])
check("choices", dr.choices(HW, "hevc") == {"length": [60, 120, 300, 600], "codec": HW, "rate": ["cbr", "qp", "vbr"],
                                            "kbps": [22000, 32000, 40000, 60000],
                                            "quality": ["medium", "high", "very_high", "ultra"],
                                            "container": ["mkv", "mp4"]})

new, err = dr.apply_set(SETTINGS, {"codec": "hevc_10bit", "kbps": 60000, "microphone": True}, HW, False)
check("set: applied", err is None and new == dict(SETTINGS, codec="hevc_10bit", kbps=60000, microphone=True), err)
for name, changes in (
    ("an unknown key", {"volume": 3}),
    ("a codec not listed", {"codec": "av1"}),
    ("a length not offered", {"length": 45}),
    ("a kbps as text", {"kbps": "40000"}),
    ("a microphone that is no bool", {"microphone": 1}),
    ("a length that is a bool", {"length": True}),
    ("nothing", {}),
    ("vbr on the CPU encoder", {"codec": "h264_software", "rate": "vbr"}),
    ("a good key beside a bad one", {"length": 300, "quality": "best"}),
):
    new, err = dr.apply_set(SETTINGS, changes, HW + ["h264_software"], False)
    check(f"set: refuses {name}", new is None and isinstance(err, str) and err != dr.REFUSED, (new, err))
new, err = dr.apply_set(dict(SETTINGS, rate="vbr"), {"codec": "h264_software"}, ["h264", "h264_software"], False)
check("set: the CPU encoder turns vbr into qp", err is None and new["rate"] == "qp", (new, err))
new, err = dr.apply_set(SETTINGS, {"codec": "h264"}, HW, True)
check("set: an encoder key refused while recording", new is None and err == dr.REFUSED, err)
new, err = dr.apply_set(SETTINGS, {"length": 600, "kbps": 22000}, HW, True)
check("set: length with an encoder key refused while recording", new is None and err == dr.REFUSED, err)
new, err = dr.apply_set(SETTINGS, {"length": 600}, HW, True)
check("set: length while recording", err is None and new == dict(SETTINGS, length=600), err)


def message(changes, held, old=SETTINGS):
    return dr.set_message(changes, old, dict(old, **changes), held)


LONG = dict(SETTINGS, length=600)
for name, got, want in (
    ("longer, gsr holds less", message({"length": 600}, 432),
     "Length 10 min: a save keeps 7:12 now, everything since the buffer started."),
    ("shorter", message({"length": 60}, 432, LONG), "Length 1 min: a save keeps the last 1:00. gsr still holds 7:12."),
    ("longer, gsr holds more", message({"length": 300}, 600), "Length 5 min: a save keeps the last 5:00."),
    ("the same", message({"length": 120}, 600), "Length 2 min: a save keeps the last 2:00."),
    ("shorter, gsr holds less than it", message({"length": 60}, 30, LONG),
     "Length 1 min: a save keeps 0:30 now, everything since the buffer started."),
    ("off", message({"length": 300}, None), "Length 5 min."),
    ("codec", message({"codec": "hevc_10bit"}, None), "Codec HEVC 10-bit: the next start uses it."),
    ("CPU codec", message({"codec": "h264_software"}, None), "Codec H.264 (CPU): the next start uses it."),
    ("rate", message({"rate": "qp"}, None), "Rate QP: the next start uses it."),
    ("bitrate", message({"kbps": 60000}, None), "Bitrate 60 Mb/s: the next start uses it."),
    ("quality", message({"quality": "very_high"}, None), "Quality very high: the next start uses it."),
    ("container", message({"container": "mp4"}, None), "File mp4: the next start uses it."),
    ("microphone on", message({"microphone": True}, None), "Microphone on: the next start uses it."),
    ("microphone off", message({"microphone": False}, None), "Microphone off: the next start uses it."),
    ("several keys", message({"rate": "qp", "quality": "ultra"}, None), "Settings changed: the next start uses them."),
):
    check(f"set's line: {name}", got == want, got)

# A gsr that cannot start leaves no pending request for the picker; --info
# and --list-monitors failing leave the current codec alone and no monitor.
os.environ["XDG_RUNTIME_DIR"] = os.path.join(WORK, "unit-rt")
os.environ["XDG_STATE_HOME"] = os.path.join(WORK, "unit-state")
dr.GSR = os.path.join(WORK, "no-such-gsr")
unit = dr.Daemon(os.path.join(WORK, "unit-clips"))
check("--info failing: the default codec alone, not listed", unit.s["choices"]["codec"] == ["hevc"]
      and unit.s["encodersListed"] is False and unit.s["settings"] == SETTINGS, unit.s)
check("--list-monitors failing: no monitor", unit.s["kmsMonitors"] == [], unit.s["kmsMonitors"])
err = unit.start({"kind": "window", "address": hex(GAME), "class": "x", "title": "x", "monitor": "DP-1",
                  "fullscreen": False}, "manual", MON)
check("a failed gsr start is said", err is not None and err.startswith("gsr did not start"), err)
check("a failed gsr start drops its request", not os.path.exists(unit.p["pick"]))
os.makedirs(os.path.join(WORK, "unit-state", "desk"))
with open(os.path.join(WORK, "unit-state", "desk", "replay-settings.json"), "w") as f:
    json.dump({"length": 45, "codec": "av1", "rate": "vbr", "kbps": "60000", "quality": "ultra", "container": "mp4",
               "microphone": 1}, f)
unit = dr.Daemon(os.path.join(WORK, "unit-clips"))
check("--info failing: a saved codec alone", unit.s["choices"]["codec"] == ["av1"] and unit.s["settings"]
      == dict(SETTINGS, codec="av1", rate="vbr", quality="ultra", container="mp4"), unit.s["settings"])
del os.environ["XDG_RUNTIME_DIR"], os.environ["XDG_STATE_HOME"]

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

STATE = os.path.join(WORK, "state")
SAVED = os.path.join(STATE, "desk", "replay-settings.json")
ENV = dict(os.environ, XDG_RUNTIME_DIR=RT, XDG_STATE_HOME=STATE, FAKE=FAKE, HYPRLAND_INSTANCE_SIGNATURE="test_sig")
with open(os.path.join(FAKE, "info"), "w") as f:
    f.write(INFO.replace("av1_10bit\n", ""))
with open(os.path.join(FAKE, "list-monitors"), "w") as f:
    f.write("DP-1|2560x1440\nDP-2|1920x1080\n")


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


def log(name="log"):
    try:
        with open(os.path.join(FAKE, name)) as f:
            return f.read()
    except OSError:
        return ""


def gsr_pid():
    with open(os.path.join(FAKE, "gsr.pid")) as f:
        return int(f.read())


def saves():
    """gsr-cli's save-replay calls, with their arguments after the socket."""
    return [line.split(" ", 3)[3] for line in log().splitlines() if line.startswith("gsr-cli ")]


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
    return subprocess.Popen([HELPER, "daemon", "--directory", CLIPS], env=ENV, stdin=subprocess.DEVNULL)


def gone(pid_file):
    with open(os.path.join(FAKE, pid_file)) as f:
        pid = int(f.read())
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    return False


# gsr --info prints the codecs, then waits on the portal for good.
open(os.path.join(FAKE, "info-hang"), "w").close()
started = time.monotonic()
daemon = start_daemon()
try:
    wait("replay.json written at start", lambda: state() is not None)
    took = time.monotonic() - started
    s = state()
    check("--info read up to the codecs at once, though gsr then hangs", s["encodersListed"] is True and took < 5, took)
    check("the hanging --info stopped", gone("info.pid"))
    check("off at start", s["state"] == "off" and s["why"] is None and s["target"] is None
          and s["directory"] == CLIPS and not s["gamemode"] and "replaySeconds" not in s, s)
    check("the default settings", s["settings"] == SETTINGS, s["settings"])
    check("choices: the codecs --info lists that the desk offers", s["choices"] == dr.choices(HW, "hevc")
          and s["encodersListed"] is True, (s["choices"], s["encodersListed"]))
    check("kmsMonitors: --list-monitors", s["kmsMonitors"] == ["DP-1", "DP-2"], s["kmsMonitors"])
    check("a 600 s buffer, no pid or capture while off", s["bufferSeconds"] == 600 and s["pid"] is None
          and s["capture"] is None, s)
    check("--info and --list-monitors once each at start", log("query.log") == "--info\n--list-monitors\n",
          log("query.log"))
    check("no settings file before a set", not os.path.exists(SAVED))

    # Settings while off: each applies at the next start.
    r = cli("set", "codec=hevc_10bit")
    check("set a codec while off", r.returncode == 0 and r.stdout == "Codec HEVC 10-bit: the next start uses it.\n", r)
    check("set: in replay.json", state()["settings"] == dict(SETTINGS, codec="hevc_10bit"), state()["settings"])
    with open(SAVED) as f:
        check("set: persisted", json.load(f) == state()["settings"])
    r = cli("set", "rate=qp", "quality=ultra", "microphone=true", "container=mp4")
    check("set several while off", r.returncode == 0 and r.stdout == "Settings changed: the next start uses them.\n", r)
    r = cli("set", "length=300")
    check("set the length while off", r.returncode == 0 and r.stdout == "Length 5 min.\n", r)
    before = state()["settings"]
    for name, args, err in (
        ("a codec --info does not list", ["kbps=60000", "codec=av1"], 'codec can\'t be "av1"'),
        ("a length not offered", ["length=45"], 'length can\'t be 45'),
        ("a microphone that is not true or false", ["microphone=yes"], 'microphone can\'t be "yes"'),
        ("an unknown key", ["volume=3"], "unknown setting volume"),
        ("no =", ["rate"], "rate is not KEY=VALUE"),
    ):
        r = cli("set", *args)
        check(f"set refuses {name}, changing nothing", r.returncode == 1 and r.stderr == f"desk-replay: {err}\n"
              and state()["settings"] == before, r)
    check("the settings set", before == dict(SETTINGS, length=300, codec="hevc_10bit", rate="qp", quality="ultra",
                                              microphone=True, container="mp4"), before)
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
    check("a window: capture portal", s["capture"] == "portal", s)
    check("since set", isinstance(s["since"], int))
    wait("gsr through the portal at the monitor's size, no cursor",
         lambda: "-w portal -restore-portal-session no -s 2560x1440" in log() and "-cursor no" in log())
    check("gsr with the settings set while off",
          "-k hevc_10bit -bm qp -q ultra -c mp4 -f 60 -a default_output -a default_input -r 600 " in log(), log())
    check("pid: gsr's", state()["pid"] == gsr_pid(), state())
    pick = json.load(open(os.path.join(DESK, "replay-pick.json")))
    check("a pending request for the picker, for a new gsr", pick["address"] == hex(GAME) and pick.get("kind") == "start", pick)

    # Save over the fullscreen game: the sound now, the card after.
    r = cli("save")
    check("save prints the path", r.returncode == 0 and r.stdout.strip().endswith("Replay_2026-12-04_21-40-01.mkv"), r)
    check("save: the length's seconds", saves() == ["save-replay 300"], saves())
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

    # Settings while on: the length only, and gsr runs on.
    runs = log().count("gsr -w")
    for args in (["codec=hevc"], ["microphone=false"], ["length=600", "kbps=22000"]):
        r = cli("set", *args)
        check(f"set {' '.join(args)} refused while on", r.returncode == 1
              and r.stderr == "desk-replay: the encoder can't change while recording: turn the buffer off first\n", r)
    check("refused: nothing changed", state()["settings"] == before, state()["settings"])
    r = cli("set", "length=600")
    check("the length while on: what gsr holds so far", r.returncode == 0 and re.fullmatch(
        r"Length 10 min: a save keeps 0:0\d now, everything since the buffer started\.\n", r.stdout), r)
    check("the length while on: persisted, gsr not restarted", state()["settings"]["length"] == 600
          and log().count("gsr -w") == runs and state()["state"] == "on", state())
    r = cli("save")
    check("a save at 600 s: no seconds", r.returncode == 0 and saves()[-1] == "save-replay", saves())
    cli("set", "length=120")
    check("the length back to 120", state()["settings"]["length"] == 120)

    # Off by hand during the session: off until the next game.
    r = cli("toggle")
    check("toggle stops", r.returncode == 0 and r.stdout.strip() == "off", r)
    s = state()
    check("off until next game", s["state"] == "off" and s["offUntilNextGame"] and s["lastStop"]["reason"] == "manual", s)
    check("gsr stopped with SIGINT", "gsr stopped" in log(), log())
    check("no pid or capture while off", state()["pid"] is None and state()["capture"] is None, state())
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
    check("start monitor", r.returncode == 0 and state()["target"] == {"kind": "monitor", "name": "DP-1"}
          and state()["capture"] == "kms", r)
    wait("KMS capture, no size", lambda: "gsr -w DP-1 -k " in log())
    check("a monitor: no portal request", not os.path.exists(os.path.join(DESK, "replay-pick.json")))
    r = cli("start", "monitor:HDMI-A-9")
    check("an unknown monitor is refused", r.returncode == 1 and "no monitor HDMI-A-9" in r.stderr, r)
    r = cli("start", "window:0x1234")
    check("an unknown window is refused", r.returncode == 1 and "no window" in r.stderr, r)

    # A monitor gsr cannot capture through KMS goes through the portal, its
    # request naming the output; kmsMonitors follows Hyprland's monitor events.
    cli("stop")
    queries = log("query.log").count("--list-monitors")
    with open(os.path.join(FAKE, "list-monitors"), "w") as f:
        f.write("DP-1|2560x1440\n")
    events.send("monitorremoved>>DP-2")
    wait("kmsMonitors follows monitorremoved", lambda: state()["kmsMonitors"] == ["DP-1"])
    check("--list-monitors again on the event", log("query.log").count("--list-monitors") == queries + 1, log("query.log"))
    # A monitor start lists them again, with no event.
    with open(os.path.join(FAKE, "list-monitors"), "w") as f:
        f.write("DP-1|2560x1440\nDP-2|1920x1080\n")
    r = cli("start", "monitor:DP-2")
    gsr_logged()
    check("a monitor start lists the monitors again: KMS", r.returncode == 0 and state()["kmsMonitors"] == ["DP-1", "DP-2"]
          and state()["capture"] == "kms" and log().rstrip().rsplit("\n", 1)[-1].startswith("gsr -w DP-2 -k ")
          and log("query.log").count("--list-monitors") == queries + 2, (state(), log("query.log")))
    cli("stop")
    with open(os.path.join(FAKE, "list-monitors"), "w") as f:
        f.write("DP-1|2560x1440\n")
    with open(os.path.join(FAKE, "gsr-mode"), "w") as f:
        f.write("again")
    r = cli("start", "monitor:DP-2")
    check("start a monitor gsr does not list", r.returncode == 0 and state()["target"] == {"kind": "monitor", "name": "DP-2"}
          and state()["kmsMonitors"] == ["DP-1"] and state()["capture"] == "portal", (r, state()))
    gsr_logged()
    check("through the portal, no size", log().rstrip().rsplit("\n", 1)[-1].startswith(
        "gsr -w portal -restore-portal-session no -k "), log())
    pick = json.load(open(os.path.join(DESK, "replay-pick.json")))
    check("its request names the output", pick.get("output") == "DP-2" and pick.get("kind") == "start"
          and "address" not in pick, pick)
    os.unlink(os.path.join(DESK, "replay-pick.json"))
    wait("gsr asking the portal again: the output's request again",
         lambda: os.path.exists(os.path.join(DESK, "replay-pick.json")))
    pick = json.load(open(os.path.join(DESK, "replay-pick.json")))
    check("that request is marked again", pick.get("output") == "DP-2" and pick.get("kind") == "again", pick)
    cli("stop")
    os.unlink(os.path.join(FAKE, "gsr-mode"))
    with open(os.path.join(FAKE, "list-monitors"), "w") as f:
        f.write("DP-1|2560x1440\nDP-2|1920x1080\n")
    events.send("monitoradded>>DP-2")
    wait("kmsMonitors follows monitoradded", lambda: state()["kmsMonitors"] == ["DP-1", "DP-2"])

    # A failed save.
    r = cli("start", "monitor:DP-1")
    open(os.path.join(FAKE, "save-fail"), "w").close()
    r = cli("save")
    check("a failed save fails", r.returncode == 1 and "fake save failure" in r.stderr, r)
    s = state()
    check("a failed save: lastError, seq kept", s["lastError"]["text"] == "fake save failure"
          and s["lastSave"]["seq"] == 2 and s["state"] == "on", s)
    wait("a failed save's card", lambda: "Replay not saved fake save failure" in log())
    os.unlink(os.path.join(FAKE, "save-fail"))
    r = cli("save")
    check("the next save counts on", r.returncode == 0 and state()["lastSave"]["seq"] == 3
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
    settings = state()["settings"]
    # --info fails across the restart: tried again at the start and the set below.
    os.unlink(os.path.join(FAKE, "info"))
    infos = log("query.log").count("--info")
    daemon.send_signal(signal.SIGTERM)
    daemon.wait(10)
    check("replay.json removed at exit", state() is None)
    r = cli("toggle")
    check("the command without the daemon", r.returncode == 1 and "not running" in r.stderr, r)
    daemon = start_daemon()
    wait("restarted", lambda: state() is not None)
    check("seq kept across a restart", state()["lastSave"]["seq"] == 3, state())
    check("the settings kept across a restart", state()["settings"] == settings, (settings, state()["settings"]))
    check("--info failing: the current codec alone", state()["encodersListed"] is False
          and state()["choices"]["codec"] == [settings["codec"]], state())
    wait("the session's buffer comes back after a restart",
         lambda: state()["state"] == "on" and state()["why"] == "gamemode")
    wait("with a new gsr", lambda: log().count("gsr -w") == runs + 1)
    check("--info tried again at the start", log("query.log").count("--info") == infos + 2
          and state()["encodersListed"] is False, log("query.log"))
    check("after the daemon's restart: a request for the new gsr", pick_for(GAME))

    # The session ends during a save: the save finishes, then the buffer stops.
    open(os.path.join(FAKE, "save-slow"), "w").close()
    saving = subprocess.Popen([HELPER, "save"], env=ENV, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    wait("saving", lambda: state()["state"] == "saving")
    r = cli("set", "kbps=22000")
    check("an encoder key refused while saving", r.returncode == 1 and r.stderr
          == "desk-replay: the encoder can't change while recording: turn the buffer off first\n", r)
    check("--info tried again at a refused set too", log("query.log").count("--info") == infos + 3
          and state()["encodersListed"] is False, log("query.log"))
    with open(os.path.join(FAKE, "info"), "w") as f:
        f.write(INFO.replace("av1_10bit\n", ""))
    r = cli("set", "length=60")
    check("the length while saving", r.returncode == 0 and re.fullmatch(
        r"Length 1 min: a save keeps 0:\d\d now, everything since the buffer started\.\n", r.stdout)
        and state()["state"] == "saving", r)
    check("--info tried again at a set, and listed", state()["encodersListed"] is True
          and state()["choices"]["codec"] == HW and log("query.log").count("--info") == infos + 4, state())
    gamemode(False)
    out, err = saving.communicate(timeout=30)
    check("a save outlives the session's end", saving.returncode == 0 and state()["lastSave"]["seq"] == 4, (out, err))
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
