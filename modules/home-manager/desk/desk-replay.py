"""The desk's replay buffer: GPU Screen Recorder (gsr) driven by the desk.

Two halves in one program. `desk-replay daemon` runs as the user service
desk-replay.service: it owns gsr as its child, follows Feral GameMode
through the desk's gamemode.json, follows the captured window through
Hyprland, and writes the state the shell shows. The other commands are its
command line; they talk to the daemon over a socket and print one line.

Usage:
  desk-replay daemon --directory DIR
  desk-replay toggle | stop | save | status
  desk-replay start game | window:<address> | monitor:<connector>
  desk-replay set KEY=VALUE [KEY=VALUE ...]

Settings (`set`; replay.json's settings, and choices for each but
microphone):
  length      60 | 120 | 300 | 600 seconds, default 120: what a save keeps
  codec       one of choices.codec, default "hevc" if listed, else the first
  rate        "cbr" | "qp" | "vbr", default "cbr"; no "vbr" with
              "h264_software" (gsr encodes vbr as qp on the CPU)
  kbps        22000 | 32000 | 40000 | 60000, default 40000, used with cbr
  quality     "medium" | "high" | "very_high" | "ultra", default
              "very_high", used with qp and vbr
  container   "mkv" | "mp4", default "mkv"
  microphone  bool, default false: the default input as a second track
  choices.codec is what `gpu-screen-recorder --info`, run at start,
  lists under video_codecs of h264, hevc, hevc_10bit, av1 and av1_10bit, in
  that order; ["h264_software"] when it lists none of those but that one
  (`-k h264 -encoder cpu`). When it fails or lists nothing usable,
  choices.codec is the current codec alone and encodersListed is false,
  and `--info` runs again at the next start of gsr and the next `set`.
  `--info` is read line-buffered (coreutils' stdbuf) and stopped at the
  section after video_codecs: gsr opens the portal next and waits on it
  with no timeout of its own (src/cli/commands.c, src/dbus.c).
  On the command line, length and kbps are numbers and microphone is true
  or false.

Files, all under $XDG_RUNTIME_DIR/desk/ but the first:
  $XDG_STATE_HOME/desk/replay-settings.json  the settings (XDG_STATE_HOME
                  defaults to ~/.local/state), read at start, where a value
                  missing, unknown or not allowed is its default; written
                  atomically by `set`.
  gamemode.json   read: {"active", "since", "clients", "pids"}, written by
                  desk-gamemode. Missing or unreadable means inactive.
  replay.json     written atomically and only on change; removed when the
                  daemon exits. Its fields are the desk's recording contract:
                  {"state": "off" | "waiting" | "on" | "saving",
                   "why": "gamemode" | "manual" | null,
                   "offUntilNextGame": bool, "gamemode": bool,
                   "target": TARGET | null, "lastTarget": TARGET | null,
                   "since": int | null, "directory": str,
                   "settings": {"length", "codec", "rate", "kbps",
                                "quality", "container", "microphone"},
                   "choices": {"length", "codec", "rate", "kbps",
                               "quality", "container"}: lists,
                   "encodersListed": bool, "kmsMonitors": [str],
                   "bufferSeconds": 600, "pid": int | null,
                   "capture": "kms" | "portal" | null,
                   "lastSave": {"seq", "path", "at"} | null,
                   "lastStop": {"reason", "at", "detail"} | null,
                   "lastError": {"text", "at"} | null,
                   "clips": [{"path", "name", "bytes", "mtime"}],
                   "session": int | null}
                  TARGET is {"kind": "window", "address", "class", "title",
                  "monitor", "fullscreen"} or {"kind": "monitor", "name"}.
                  lastStop.reason is manual, gamemode-ended, window-closed or
                  failed. `session` is the gamemode session (its `since`)
                  that has had its one automatic start. kmsMonitors are the
                  connectors `gpu-screen-recorder --list-monitors` prints
                  (`<name>|<w>x<h>` lines), run at start, on Hyprland's
                  monitoradded and monitorremoved, and just before a monitor
                  target starts; [] when it fails. They decide only how the
                  next monitor start captures. bufferSeconds is what gsr
                  holds; pid is gsr's while it runs, and capture how it
                  captures (a window: "portal"), null while it does not.
  replay-daemon.json  what survives a restart of the daemon: lastSave (so
                  its seq only grows), lastStop, lastTarget, session, and
                  whether a buffer was running or waiting and why.
  replay-pick.json    {"address", "at", "kind"} for a window (its address)
                  or {"output", "at", "kind"} for a monitor (its connector):
                  what the next portal request is for, written just before
                  gsr starts (kind "start") and again when gsr sets the
                  portal up again ("again"); desk-share-picker takes it once.
  replay.sock     the command socket: one JSON line in ({"cmd": "toggle" |
                  "stop" | "save" | "start" | "set", "target": str,
                  "settings": {KEY: VALUE}}), one out ({"ok": bool,
                  "say": str | null, "error": str | null}).
  replay-gsr.sock gsr's own IPC socket (gsr-cli).

Rules:
  - Off by default. A gamemode session (identified by its `since`) starts
    the buffer once, on the game's window; until that window exists the
    state is "waiting". The game's window is the Hyprland client whose pid
    is one of gamemode.json's pids, else one descended from one of them,
    else one whose class the games window rule matches (steam_app_<id> or
    <name>.exe); a fullscreen one first, then the most recently focused.
    When none of those finds a window, it is the focused window if it is
    fullscreen (mode 2) on DP-1, the monitor games run on, and is not
    one of the desk's own (class org.quickshell).
  - Stopped by hand during a session: offUntilNextGame until it ends.
  - The session ends: a buffer it started stops (after a save in progress
    finishes); one started by hand runs on.
  - The daemon restarted while a buffer the session started ran or waited:
    it waits for the game's window again if that session still runs.
  - A window target is captured through the portal; the captured window
    closing stops gsr before it can set the portal up again. A buffer the
    session started then waits for the game's next window (a launcher
    handing over, a relaunch) and starts a new gsr on it; one started by
    hand stays off. When gsr sets the portal up again by itself, the
    request for the same window is written at once. Moving monitor
    or toggling fullscreen only updates the target. The video is the size of
    the window's monitor: gsr fixes the size at start and fits every later
    frame inside it, keeping the aspect ratio, so a window that goes
    fullscreen fills it.
  - A monitor target in kmsMonitors is captured through KMS
    (`-w <connector>`); any other through the portal, its request naming
    the output, and gsr setting the portal up again is answered as for a
    window.
  - gsr always holds the last 600 s (`-r 600`). A save keeps the last
    `length` seconds (`gsr-cli save-replay <length>`, all of it at 600).
    `length` can change in every state.
  - The other settings are fixed when gsr starts: `set` refuses them while
    the state is "on" or "saving", and while it is off or waiting the next
    start uses them. A setting never restarts gsr. `set` changes all its
    keys or none, and prints one line saying what the change does.
  - gsr exiting on its own is a failure, said in a notification.
  - A save plays a sound at once; its notification (normal urgency) waits
    while any monitor shows a fullscreen (mode 2) window, as the calendar's
    reminders do. Every notification this sends waits the same way.

Exit status: 0 on success; 1 with one line on stderr otherwise. `toggle`
with the buffer off and no gamemode session prints "pick" and opens the
shell's target picker (`qs ipc call recording pick`).
"""

import argparse
import json
import os
import re
import selectors
import signal
import socket
import subprocess
import sys
import time

GSR = "@gsr@"
STDBUF = "@stdbuf@"
GSR_CLI = "@gsrCli@"
HYPRCTL = "@hyprctl@"
PW_PLAY = "@pwPlay@"
BUSCTL = "@busctl@"
QS = "@qs@"
SOUND_SAVED = "@soundSaved@"
SOUND_FAILED = "@soundFailed@"

GAME_CLASS = re.compile(r"steam_app_\d+|.+\.exe")
# The monitor games run on (hypr/rules.lua puts games there).
GAME_MONITOR = "DP-1"
# Quickshell's default app id; the desk's layers are not Hyprland clients.
DESK_CLASS = "org.quickshell"
# gsr logs this when the PipeWire stream has been paused for 3 s, just
# before it asks the portal again (src/capture/portal.c).
PORTAL_AGAIN = "trying to start capture again"
PICK_TTL = 30
SAVE_TIMEOUT = 60
STOP_TIMEOUT = 5
QUERY_TIMEOUT = 10
BUFFER_SECONDS = 600
LENGTHS = (60, 120, 300, 600)
CODECS = ("h264", "hevc", "hevc_10bit", "av1", "av1_10bit")
SOFTWARE = "h264_software"
RATES = ("cbr", "qp", "vbr")
KBPS = (22000, 32000, 40000, 60000)
QUALITIES = ("medium", "high", "very_high", "ultra")
CONTAINERS = ("mkv", "mp4")
CODEC_NAMES = {"h264": "H.264", "hevc": "HEVC", "hevc_10bit": "HEVC 10-bit", "av1": "AV1",
               "av1_10bit": "AV1 10-bit", SOFTWARE: "H.264 (CPU)"}
LABELS = {"codec": "Codec", "rate": "Rate", "kbps": "Bitrate", "quality": "Quality", "container": "File",
          "microphone": "Microphone"}
REFUSED = "the encoder can't change while recording: turn the buffer off first"
# What gsr 6.1.7 exits with (include/recorder/error.h, src/capture/portal.c).
EXIT_REASONS = {
    1: "gsr failed",
    2: "not supported here",
    3: "capture failed (the target is gone)",
    11: "the video codec query failed",
    22: "OpenGL failed to load",
    50: "the portal or an audio device failed",
    51: "monitor not found",
    52: "no video codec available",
    53: "resolution not supported by the encoder",
    54: "video codec not supported",
    60: "the portal request was cancelled",
}


def runtime_dir():
    return os.path.join(os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}", "desk")


def state_dir():
    return os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"), "desk")


def read_json(path):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def write_atomic(path, text):
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w") as f:
        f.write(text)
    os.replace(tmp, path)


def gamemode_of(data):
    """(active, since, pids) from gamemode.json's content."""
    if not isinstance(data, dict) or data.get("active") is not True:
        return False, None, []
    since = data.get("since")
    pids = [p for p in data.get("pids") or [] if isinstance(p, int)]
    return True, since if isinstance(since, int) else None, pids


def address_int(address):
    try:
        return int(str(address), 16)
    except ValueError:
        return None


def window_target(client, monitors):
    names = {m.get("id"): m.get("name") for m in monitors}
    return {
        "kind": "window",
        "address": client.get("address"),
        "class": client.get("class") or "",
        "title": client.get("title") or "",
        "monitor": names.get(client.get("monitor")),
        "fullscreen": bool((client.get("fullscreen") or 0) & 2),
    }


def find_game_window(clients, pids, parent_of):
    """(client, how) for the game's window, or (None, None).

    parent_of(pid) gives a pid's parent or None."""
    wanted = set(pids)

    def descends(pid):
        for _ in range(64):
            pid = parent_of(pid)
            if not pid or pid <= 1:
                return False
            if pid in wanted:
                return True
        return False

    def best(found):
        return min(found, key=lambda c: (not (c.get("fullscreen") or 0) & 2, c.get("focusHistoryID", 1 << 30)))

    mapped = [c for c in clients if c.get("mapped", True) and isinstance(c.get("pid"), int)]
    for how, test in (
        ("pid", lambda c: c["pid"] in wanted),
        ("child of a pid", lambda c: descends(c["pid"])),
        ("class", lambda c: GAME_CLASS.fullmatch(c.get("class") or "") is not None),
    ):
        found = [c for c in mapped if test(c)]
        if found:
            return best(found), how
    return None, None


def focused_fullscreen(clients, monitors):
    """(client, how) for the focused window when it is fullscreen (mode 2)
    on GAME_MONITOR and not the desk's own, or (None, None)."""
    names = {m.get("id"): m.get("name") for m in monitors}
    for c in clients:
        if c.get("focusHistoryID") == 0 and c.get("mapped", True) and (c.get("fullscreen") or 0) & 2 \
                and names.get(c.get("monitor")) == GAME_MONITOR and c.get("class") != DESK_CLASS:
            return c, f"focused fullscreen on {GAME_MONITOR}"
    return None, None


def fullscreen_shown(monitors, clients):
    """True while a monitor's shown workspace has a mode-2 fullscreen window
    (quickshell/calendar/Reminders.qml's hold)."""
    shown = {(m.get("activeWorkspace") or {}).get("id") for m in monitors}
    return any((c.get("workspace") or {}).get("id") in shown and c.get("fullscreen") == 2 for c in clients)


def parse_info(out):
    """choices.codec from `gpu-screen-recorder --info`'s output; [] when it
    lists none the desk offers."""
    listed, section = set(), None
    for line in out.splitlines():
        line = line.strip()
        if line.startswith("section="):
            section = line.removeprefix("section=")
        elif section == "video_codecs":
            listed.add(line)
    codecs = [c for c in CODECS if c in listed]
    return codecs or ([SOFTWARE] if SOFTWARE in listed else [])


def parse_monitors(out):
    """The connectors in `gpu-screen-recorder --list-monitors`'s output."""
    names = []
    for line in out.splitlines():
        name, sep, _ = line.partition("|")
        if sep and name:
            names.append(name)
    return names


def rates(codec):
    return [r for r in RATES if not (codec == SOFTWARE and r == "vbr")]


def choices(codecs, codec):
    return {"length": list(LENGTHS), "codec": list(codecs), "rate": rates(codec), "kbps": list(KBPS),
            "quality": list(QUALITIES), "container": list(CONTAINERS)}


def allowed(key, value, codecs, codec):
    """Whether a setting may take a value, with these codec choices and this
    codec."""
    values = {"length": LENGTHS, "codec": codecs, "rate": rates(codec), "kbps": KBPS,
              "quality": QUALITIES, "container": CONTAINERS, "microphone": (False, True)}[key]
    kind = bool if key == "microphone" else int if key in ("length", "kbps") else str
    return type(value) is kind and value in values


def defaults(codecs):
    return {"length": 120, "codec": "hevc" if "hevc" in codecs else codecs[0], "rate": "cbr",
            "kbps": 40000, "quality": "very_high", "container": "mkv", "microphone": False}


def normalize(saved, codecs):
    """The settings from replay-settings.json's content: each value missing
    or not allowed is its default, and vbr on the CPU encoder is qp."""
    saved = saved if isinstance(saved, dict) else {}
    s = defaults(codecs)
    if allowed("codec", saved.get("codec"), codecs, None):
        s["codec"] = saved["codec"]
    if s["codec"] == SOFTWARE and saved.get("rate") == "vbr":
        saved = dict(saved, rate="qp")
    for key in s:
        if key != "codec" and allowed(key, saved.get(key), codecs, s["codec"]):
            s[key] = saved[key]
    return s


def apply_set(current, changes, codecs, recording):
    """(settings, None) with a `set`'s changes applied, or (None, error)
    with nothing changed. recording: the state is on or saving."""
    if not isinstance(changes, dict) or not changes:
        return None, "no setting given"
    for key in changes:
        if key not in current:
            return None, f"unknown setting {key}"
    new = dict(current, **changes)
    if "rate" not in changes and new["codec"] == SOFTWARE and new["rate"] == "vbr":
        new["rate"] = "qp"
    for key, value in changes.items():
        if not allowed(key, value, codecs, new["codec"]):
            return None, f"{key} can't be {json.dumps(value)}"
    if recording and any(key != "length" for key in changes):
        return None, REFUSED
    return new, None


def clock(seconds):
    return f"{seconds // 60}:{seconds % 60:02d}"


def shown(key, value):
    """A setting's value as the panel names it."""
    if key == "codec":
        return CODEC_NAMES[value]
    if key == "rate":
        return value.upper()
    if key == "kbps":
        return f"{value // 1000} Mb/s"
    if key == "quality":
        return value.replace("_", " ")
    if key == "microphone":
        return "on" if value else "off"
    return value


def set_message(changes, old, new, held):
    """The line a `set` prints. held is how many seconds gsr holds while the
    state is on or saving, else None."""
    if len(changes) > 1:
        return "Settings changed: the next start uses them."
    key = next(iter(changes))
    if key != "length":
        return f"{LABELS[key]} {shown(key, new[key])}: the next start uses it."
    length = new["length"]
    name = f"Length {length // 60} min"
    if held is None:
        return f"{name}."
    if held < length:
        return f"{name}: a save keeps {clock(held)} now, everything since the buffer started."
    if length < old["length"]:
        return f"{name}: a save keeps the last {clock(length)}. gsr still holds {clock(held)}."
    return f"{name}: a save keeps the last {clock(length)}."


def portal_request(target, kms):
    """What replay-pick.json names for a target gsr captures through the
    portal; None for a monitor captured through KMS."""
    if target["kind"] == "window":
        return {"address": target["address"]}
    if target["name"] not in kms:
        return {"output": target["name"]}
    return None


def gsr_args(target, size, settings, directory, sock, kms):
    """gsr's command line for a target; size is (w, h) for a window, kms the
    connectors gsr can capture through KMS."""
    if target["kind"] == "window":
        source = ["-w", "portal", "-restore-portal-session", "no", "-s", f"{size[0]}x{size[1]}"]
    elif target["name"] in kms:
        source = ["-w", target["name"]]
    else:
        source = ["-w", "portal", "-restore-portal-session", "no"]
    if settings["codec"] == SOFTWARE:
        codec = ["-k", "h264", "-encoder", "cpu"]
    else:
        codec = ["-k", settings["codec"]]
    rate = settings["rate"]
    return [GSR, *source, *codec,
            "-bm", rate, "-q", str(settings["kbps"]) if rate == "cbr" else settings["quality"],
            "-c", settings["container"], "-f", "60",
            "-a", "default_output", *(["-a", "default_input"] if settings["microphone"] else []),
            "-r", str(BUFFER_SECONDS), "-replay-storage", "ram",
            "-o", directory, "-ipc", sock, "-v", "no",
            # Games hide the pointer; anything else is recorded with it.
            "-cursor", "no" if target.get("game") else "yes"]


def gsr_info():
    """`gpu-screen-recorder --info`'s output up to the section after
    video_codecs, or "" when it fails or times out. gsr is stopped there."""
    try:
        proc = subprocess.Popen([STDBUF, "-oL", GSR, "--info"], stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    except OSError:
        return ""
    out, done = b"", False
    end = time.monotonic() + QUERY_TIMEOUT
    with selectors.DefaultSelector() as sel:
        sel.register(proc.stdout, selectors.EVENT_READ)
        while time.monotonic() < end and sel.select(end - time.monotonic()):
            chunk = os.read(proc.stdout.fileno(), 65536)
            out += chunk
            _, sep, rest = out.partition(b"section=video_codecs\n")
            if not chunk or sep and (rest.startswith(b"section=") or b"\nsection=" in rest):
                done = True
                break
    proc.kill()
    proc.wait()
    proc.stdout.close()
    return out.decode(errors="replace") if done else ""


def gsr_query(arg):
    """gsr's output for one of its query commands, or None when it fails."""
    try:
        r = subprocess.run([GSR, arg], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                           timeout=QUERY_TIMEOUT)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout if r.returncode == 0 else None


def exit_reason(code):
    if code < 0:
        return f"gsr was killed (signal {-code})"
    return EXIT_REASONS.get(code, f"gsr exited with {code}")


def list_clips(directory, limit=5):
    clips = []
    try:
        with os.scandir(directory) as it:
            for e in it:
                if e.name.startswith("Replay_") and e.is_file(follow_symlinks=False):
                    st = e.stat(follow_symlinks=False)
                    clips.append({"path": e.path, "name": e.name, "bytes": st.st_size, "mtime": int(st.st_mtime)})
    except OSError:
        return []
    clips.sort(key=lambda c: (c["mtime"], c["name"]), reverse=True)
    return clips[:limit]


def parent_pid(pid):
    try:
        with open(f"/proc/{pid}/stat") as f:
            stat = f.read()
        return int(stat[stat.rindex(")") + 2:].split()[1])
    except (OSError, ValueError, IndexError):
        return None


def log(*parts):
    print("desk-replay:", *parts, file=sys.stderr, flush=True)


class Hyprland:
    """hyprctl queries and the event socket of the session's Hyprland."""

    def __init__(self):
        self.sig = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE")

    def query(self, what):
        cmd = [HYPRCTL, "-j", what]
        if self.sig:
            cmd[1:1] = ["-i", self.sig]
        try:
            out = subprocess.run(cmd, capture_output=True, text=True, timeout=5).stdout
            data = json.loads(out)
        except (OSError, ValueError, subprocess.TimeoutExpired):
            return None
        return data if isinstance(data, list) else None

    def state(self):
        """(clients, monitors), or (None, None) when Hyprland does not answer."""
        clients, monitors = self.query("clients"), self.query("monitors")
        if clients is None or monitors is None:
            return None, None
        return clients, monitors

    def events(self):
        """A connected socket to Hyprland's event stream, or None."""
        if not self.sig:
            inst = self.query("instances")
            if inst:
                self.sig = inst[0].get("instance")
        base = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
        if not self.sig:
            return None
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            s.connect(os.path.join(base, "hypr", self.sig, ".socket2.sock"))
        except OSError:
            s.close()
            return None
        s.setblocking(False)
        return s


class Daemon:
    def __init__(self, directory):
        self.directory = directory
        self.rt = runtime_dir()
        os.makedirs(self.rt, mode=0o700, exist_ok=True)
        self.p = {n: os.path.join(self.rt, f) for n, f in (
            ("gamemode", "gamemode.json"), ("state", "replay.json"), ("keep", "replay-daemon.json"),
            ("pick", "replay-pick.json"), ("sock", "replay.sock"), ("gsr", "replay-gsr.sock"))}
        self.p["settings"] = os.path.join(state_dir(), "replay-settings.json")
        keep = read_json(self.p["keep"]) or {}
        saved = read_json(self.p["settings"])
        codecs = parse_info(gsr_info())
        listed = bool(codecs)
        if not listed:
            codec = saved.get("codec") if isinstance(saved, dict) else None
            codecs = [codec if isinstance(codec, str) and codec in CODEC_NAMES else "hevc"]
        settings = normalize(saved, codecs)
        self.s = {
            "state": "off", "why": None, "offUntilNextGame": False, "gamemode": False,
            "target": None, "lastTarget": keep.get("lastTarget"), "since": None,
            "directory": directory,
            "settings": settings, "choices": choices(codecs, settings["codec"]), "encodersListed": listed,
            "kmsMonitors": parse_monitors(gsr_query("--list-monitors") or ""),
            "bufferSeconds": BUFFER_SECONDS, "pid": None, "capture": None,
            "lastSave": keep.get("lastSave"), "lastStop": keep.get("lastStop"), "lastError": None,
            "clips": list_clips(directory), "session": keep.get("session"),
        }
        if keep.get("running"):
            self.s["lastStop"] = {"reason": "failed", "at": int(time.time()), "detail": "desk-replay restarted"}
        # The session whose buffer was running when the daemon stopped: it
        # waits for the game's window again if that session still runs.
        self.resume = keep.get("session") if keep.get("running") and keep.get("why") == "gamemode" else None
        self.end_after_save = False
        self.written = None
        self.sel = selectors.DefaultSelector()
        self.hypr = Hyprland()
        self.events = None
        self.events_buf = b""
        self.next_connect = 0.0
        self.gm_stat = None
        self.gm = (False, None, [])
        self.gsr = None
        self.gsr_err = b""
        self.gsr_last = ""
        self.request = None
        self.stopping = None
        self.save = None
        self.queue = []
        self.dirty_at = None
        self.next_watch = 0.0

    # --- state file ---------------------------------------------------

    def write(self):
        text = json.dumps(self.s, sort_keys=True, indent=1) + "\n"
        if text != self.written:
            write_atomic(self.p["state"], text)
            self.written = text
            self.write_keep(self.s["state"] != "off", self.s["why"])

    def write_keep(self, running, why):
        keep = {k: self.s[k] for k in ("lastSave", "lastStop", "lastTarget", "session")}
        keep.update(running=running, why=why)
        write_atomic(self.p["keep"], json.dumps(keep) + "\n")

    # --- side effects -------------------------------------------------

    def notify(self, summary, body):
        self.queue.append((summary, body))
        self.flush_queue()

    def flush_queue(self):
        if not self.queue:
            return
        clients, monitors = self.hypr.state()
        if clients is not None and fullscreen_shown(monitors, clients):
            return
        for summary, body in self.queue:
            try:
                subprocess.run([BUSCTL, "--user", "--quiet", "call", "org.freedesktop.Notifications",
                                "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "Notify",
                                "susssasa{sv}i", "Replay", "0", "", summary, body, "0", "0", "8000"],
                               timeout=5, check=False)
            except (OSError, subprocess.TimeoutExpired) as e:
                log("notification failed:", e)
        self.queue = []

    def sound(self, ok):
        try:
            subprocess.Popen([PW_PLAY, SOUND_SAVED if ok else SOUND_FAILED],
                             stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, start_new_session=True)
        except OSError as e:
            log("sound failed:", e)

    def write_pick(self, request, kind):
        write_atomic(self.p["pick"], json.dumps(dict(request, at=int(time.time()), kind=kind)) + "\n")

    def drop_pick(self):
        try:
            os.unlink(self.p["pick"])
        except FileNotFoundError:
            pass

    # --- gsr ----------------------------------------------------------

    def start(self, target, why, monitors=None):
        """Starts gsr on a target. Returns an error text or None."""
        self.drop_pick()
        size = None
        if target["kind"] == "window":
            mon = next((m for m in monitors or [] if m.get("name") == target["monitor"]), None)
            if mon is None:
                return "the window's monitor is unknown"
            size = (mon["width"], mon["height"])
        self.list_encoders()
        if target["kind"] == "monitor":
            self.s["kmsMonitors"] = parse_monitors(gsr_query("--list-monitors") or "")
        kms = self.s["kmsMonitors"]
        self.request = portal_request(target, kms)
        if self.request is not None:
            self.write_pick(self.request, "start")
        args = gsr_args(target, size, self.s["settings"], self.directory, self.p["gsr"], kms)
        try:
            self.gsr = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                        stderr=subprocess.PIPE)
        except OSError as e:
            self.gsr = None
            self.drop_pick()
            self.fail_start(f"gsr did not start: {e}")
            return self.s["lastError"]["text"]
        os.set_blocking(self.gsr.stderr.fileno(), False)
        self.sel.register(self.gsr.stderr, selectors.EVENT_READ, "gsr")
        self.gsr_err, self.gsr_last = b"", ""
        shown = {k: v for k, v in target.items() if k != "game"}
        self.s.update(state="on", why=why, target=shown, lastTarget=shown, since=int(time.time()),
                      offUntilNextGame=False, pid=self.gsr.pid,
                      capture="kms" if self.request is None else "portal")
        log("started", " ".join(args[1:]))
        self.write()
        return None

    def fail_start(self, text):
        now = int(time.time())
        self.s.update(state="off", why=None, target=None, since=None,
                      lastError={"text": text, "at": now},
                      lastStop={"reason": "failed", "at": now, "detail": text})
        self.notify("Replay buffer failed", text)
        self.write()

    def stop(self, reason, detail=None):
        """Stops the buffer (gsr, or the wait for the game's window)."""
        if self.gsr is not None:
            self.stopping = (reason, detail)
            self.gsr.send_signal(signal.SIGINT)
            try:
                self.gsr.wait(STOP_TIMEOUT)
            except subprocess.TimeoutExpired:
                self.gsr.kill()
                self.gsr.wait()
            self.gsr_exited()
            return
        self.s.update(state="off", why=None, target=None, since=None,
                      lastStop={"reason": reason, "at": int(time.time()), "detail": detail})
        self.write()

    def gsr_exited(self):
        proc, self.gsr = self.gsr, None
        self.sel.unregister(proc.stderr)
        self.read_gsr(proc.stderr, final=True)
        proc.stderr.close()
        code = proc.wait()
        self.drop_pick()
        now = int(time.time())
        if self.stopping is not None:
            reason, detail = self.stopping
            self.stopping = None
            self.s.update(lastStop={"reason": reason, "at": now, "detail": detail})
        else:
            text = exit_reason(code) + (f": {self.gsr_last}" if self.gsr_last else "")
            log("gsr exited:", code, self.gsr_last)
            self.s.update(lastStop={"reason": "failed", "at": now, "detail": text},
                          lastError={"text": text, "at": now})
            self.sound(False)
            self.notify("Replay buffer stopped", text)
        self.s.update(state="off", why=None, target=None, since=None, pid=None, capture=None)
        self.write()

    def read_gsr(self, f, final=False):
        try:
            chunk = f.read() or b""
        except OSError:
            chunk = b""
        self.gsr_err += chunk
        *lines, self.gsr_err = self.gsr_err.split(b"\n")
        if final and self.gsr_err:
            lines.append(self.gsr_err)
            self.gsr_err = b""
        for raw in lines:
            line = raw.decode(errors="replace").strip()
            if not line:
                continue
            print("gsr:", line, file=sys.stderr, flush=True)
            if "error" in line.lower():
                self.gsr_last = line.removeprefix("gsr error: ")
            # At once, from the start's request alone: the picker is already
            # waiting. If the window or output is gone, the picker cancels anyway.
            if PORTAL_AGAIN in line and self.request is not None:
                self.write_pick(self.request, "again")

    # --- saving -------------------------------------------------------

    def start_save(self, conn):
        if self.s["state"] == "saving":
            return "a save is already running"
        if self.s["state"] != "on":
            text = "the replay buffer is waiting for the game's window" if self.s["state"] == "waiting" else "the replay buffer is off"
            self.sound(False)
            self.notify("Replay not saved", text[0].upper() + text[1:] + ".")
            return text
        length = self.s["settings"]["length"]
        seconds = [] if length == BUFFER_SECONDS else [str(length)]
        try:
            proc = subprocess.Popen([GSR_CLI, "-ipc", self.p["gsr"], "save-replay", *seconds], stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        except OSError as e:
            return self.save_failed(f"gsr-cli did not start: {e}")
        self.save = {"proc": proc, "conn": conn, "deadline": time.monotonic() + SAVE_TIMEOUT}
        self.s["state"] = "saving"
        self.write()
        return None

    def save_failed(self, text):
        now = int(time.time())
        self.s["lastError"] = {"text": text, "at": now}
        self.sound(False)
        self.notify("Replay not saved", text)
        self.write()
        return text

    def poll_save(self):
        sv = self.save
        if sv is None:
            return
        proc = sv["proc"]
        if proc.poll() is None:
            if time.monotonic() < sv["deadline"]:
                return
            proc.kill()
        out, err = proc.communicate()
        self.save = None
        if self.s["state"] == "saving":
            self.s["state"] = "on"
        path = out.decode(errors="replace").strip().splitlines()[-1:] if out else []
        if proc.returncode == 0 and path:
            now = int(time.time())
            seq = ((self.s["lastSave"] or {}).get("seq") or 0) + 1
            self.s.update(lastSave={"seq": seq, "path": path[0], "at": now}, lastError=None,
                          clips=list_clips(self.directory))
            self.sound(True)
            self.notify("Replay saved", os.path.basename(path[0]))
            self.write()
            self.reply(sv["conn"], True, say=path[0])
        else:
            text = err.decode(errors="replace").strip().splitlines()
            text = text[-1].removeprefix("gsr error: ") if text else ("timed out" if proc.returncode < 0 else "gsr-cli failed")
            self.save_failed(text)
            self.reply(sv["conn"], False, error=text)
        if self.end_after_save:
            self.end_after_save = False
            if not self.gm[0]:
                self.session_ended()

    # --- gamemode and the game's window --------------------------------

    def poll_gamemode(self):
        try:
            st = os.stat(self.p["gamemode"])
            key = (st.st_ino, st.st_mtime_ns, st.st_size)
        except OSError:
            key = None
        if key == self.gm_stat:
            return
        self.gm_stat = key
        active, since, pids = gamemode_of(read_json(self.p["gamemode"]) if key else None)
        was_active, was_since, _ = self.gm
        self.gm = (active, since, pids)
        self.s["gamemode"] = active
        if was_active and (not active or since != was_since):
            self.session_ended()
        if active and since != self.s["session"]:
            self.s["session"] = since
            self.s["offUntilNextGame"] = False
            if self.s["state"] == "off":
                self.s.update(state="waiting", why="gamemode", target=None, since=None)
                self.watch()
        elif active and since is not None and since == self.resume and self.s["state"] == "off":
            self.s.update(state="waiting", why="gamemode", target=None, since=None)
            self.watch()
        self.resume = None
        self.write()

    def session_ended(self):
        self.s["offUntilNextGame"] = False
        if self.s["state"] == "saving":
            self.end_after_save = True
            return
        # A manual wait for the game's window ends with the session too.
        if self.s["state"] == "waiting" or (self.s["why"] == "gamemode" and self.s["state"] != "off"):
            self.stop("gamemode-ended", "the game session ended")

    def watch(self):
        """Looks at Hyprland: the game's window while waiting, the captured
        window while on, the hold of queued notifications."""
        self.flush_queue()
        if self.s["state"] == "waiting":
            clients, monitors = self.hypr.state()
            if clients is None:
                return
            client, how = find_game_window(clients, self.gm[2], parent_pid)
            if client is None:
                client, how = focused_fullscreen(clients, monitors)
            if client is not None:
                log("game window by", how)
                target = window_target(client, monitors)
                target["game"] = True
                self.start(target, self.s["why"], monitors)
        elif self.s["state"] in ("on", "saving") and self.s["target"]["kind"] == "window":
            clients, monitors = self.hypr.state()
            if clients is None:
                return
            addr = self.s["target"]["address"]
            client = next((c for c in clients if c.get("address") == addr), None)
            if client is None:
                title = self.s["target"]["title"] or self.s["target"]["class"] or "The window"
                again = self.s["why"] == "gamemode" and self.gm[0]
                self.stop("window-closed", f"{title} closed")
                if not again:
                    self.notify("Replay buffer off", f"{title} closed.")
                    return
                # A launcher handing over to its game, or a relaunch: a new
                # gsr on the game's next window, never this one moved over.
                self.notify("Replay buffer off", f"{title} closed.\nWaiting for the game's next window.")
                self.s.update(state="waiting", why="gamemode")
                self.write()
                return
            now = window_target(client, monitors)
            if (now["monitor"], now["fullscreen"], now["title"]) != tuple(self.s["target"][k] for k in ("monitor", "fullscreen", "title")):
                self.s["target"] = now
                self.s["lastTarget"] = now
                self.write()

    def read_events(self):
        try:
            chunk = self.events.recv(65536)
        except BlockingIOError:
            return
        except OSError:
            chunk = b""
        if not chunk:
            self.sel.unregister(self.events)
            self.events.close()
            self.events = None
            return
        self.events_buf += chunk
        *lines, self.events_buf = self.events_buf.split(b"\n")
        if not lines:
            return
        monitors = False
        for raw in lines:
            name, _, data = raw.decode(errors="replace").partition(">>")
            target = self.s["target"]
            if name in ("monitoradded", "monitorremoved"):
                monitors = True
            elif name == "closewindow" and target and target["kind"] == "window" \
                    and address_int(data) == address_int(target["address"]):
                self.dirty_at = time.monotonic()
        if monitors:
            self.s["kmsMonitors"] = parse_monitors(gsr_query("--list-monitors") or "")
            self.write()
        # Anything may change what watch() looks at; batch the queries.
        if self.dirty_at is None:
            self.dirty_at = time.monotonic() + 0.25

    # --- commands -----------------------------------------------------

    def reply(self, conn, ok, say=None, error=None):
        try:
            conn.sendall((json.dumps({"ok": ok, "say": say, "error": error}) + "\n").encode())
        except OSError:
            pass
        conn.close()

    def command(self, conn):
        conn.settimeout(2)
        try:
            data = b""
            while not data.endswith(b"\n") and len(data) < 4096:
                chunk = conn.recv(4096)
                if not chunk:
                    break
                data += chunk
            req = json.loads(data)
            cmd = req["cmd"]
        except (OSError, ValueError, KeyError, TypeError):
            self.reply(conn, False, error="bad request")
            return
        if cmd == "save":
            err = self.start_save(conn)
            if err is not None:
                self.reply(conn, False, error=err)
            return
        if cmd == "set":
            say, err = self.change(req.get("settings"))
            self.reply(conn, err is None, say=say, error=err)
            return
        if self.s["state"] == "saving" and cmd in ("toggle", "stop", "start"):
            self.reply(conn, False, error="a save is running; try again when it is done")
            return
        if cmd == "stop" or (cmd == "toggle" and self.s["state"] != "off"):
            if self.s["state"] == "off":
                self.reply(conn, True, say="already off")
                return
            if self.gm[0]:
                self.s["offUntilNextGame"] = True
            self.stop("manual")
            self.reply(conn, True, say="off")
            return
        if cmd == "toggle":
            if not self.gm[0]:
                self.reply(conn, True, say="pick")
                return
            req["target"] = "game"
        if cmd in ("toggle", "start"):
            err = self.start_target(str(req.get("target")))
            self.reply(conn, err is None, say=None if err else self.s["state"], error=err)
            return
        self.reply(conn, False, error=f"unknown command {cmd}")

    def list_encoders(self):
        """Runs `--info` again while it has not listed the encoders."""
        if self.s["encodersListed"]:
            return
        codecs = parse_info(gsr_info())
        if not codecs:
            return
        settings = normalize(self.s["settings"], codecs)
        self.s.update(encodersListed=True, settings=settings, choices=choices(codecs, settings["codec"]))
        self.write()

    def change(self, changes):
        """Applies a `set`: (the line to print, None) or (None, error)."""
        self.list_encoders()
        recording = self.s["state"] in ("on", "saving")
        old = self.s["settings"]
        new, err = apply_set(old, changes, self.s["choices"]["codec"], recording)
        if err is not None:
            return None, err
        try:
            os.makedirs(os.path.dirname(self.p["settings"]), exist_ok=True)
            write_atomic(self.p["settings"], json.dumps(new, sort_keys=True) + "\n")
        except OSError as e:
            return None, f"the settings were not saved: {e}"
        self.s["settings"] = new
        self.s["choices"]["rate"] = rates(new["codec"])
        self.write()
        held = min(int(time.time()) - self.s["since"], BUFFER_SECONDS) if recording else None
        return set_message(changes, old, new, held), None

    def start_target(self, spec):
        if self.s["state"] != "off":
            self.stop("manual", "a new target was chosen")
        kind, _, arg = spec.partition(":")
        if spec == "game":
            if not self.gm[0]:
                return "no game session (gamemode is off)"
            self.s.update(state="waiting", why="manual", target=None, since=None, offUntilNextGame=False)
            self.write()
            self.watch()
            return None
        clients, monitors = self.hypr.state()
        if clients is None:
            return "Hyprland does not answer"
        if kind == "window":
            want = address_int(arg)
            client = next((c for c in clients if address_int(c.get("address", "")) == want), None)
            if client is None:
                return f"no window {arg}"
            return self.start(window_target(client, monitors), "manual", monitors)
        if kind == "monitor":
            if not any(m.get("name") == arg for m in monitors):
                return f"no monitor {arg}"
            return self.start({"kind": "monitor", "name": arg}, "manual")
        return f"unknown target {spec}"

    # --- loop ---------------------------------------------------------

    def run(self):
        try:
            os.unlink(self.p["sock"])
        except FileNotFoundError:
            pass
        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        server.bind(self.p["sock"])
        server.listen(8)
        self.sel.register(server, selectors.EVENT_READ, "server")
        stop = []
        signal.signal(signal.SIGTERM, lambda *_: stop.append(1))
        signal.signal(signal.SIGINT, lambda *_: stop.append(1))
        self.write()
        next_gm = 0.0
        while not stop:
            now = time.monotonic()
            if now >= next_gm:
                self.poll_gamemode()
                next_gm = now + 1
            if self.events is None and now >= self.next_connect:
                self.events = self.hypr.events()
                self.next_connect = now + 5
                if self.events is not None:
                    self.sel.register(self.events, selectors.EVENT_READ, "events")
            active = self.s["state"] != "off" or self.queue
            # Without Hyprland's events, and as a safety net, look every 5 s
            # while there is something to follow.
            if active and now >= self.next_watch:
                self.dirty_at = min(self.dirty_at or now, now)
            if self.dirty_at is not None and now >= self.dirty_at:
                self.dirty_at = None
                self.next_watch = now + 5
                self.watch()
            self.poll_save()
            timeout = 1.0 if self.save is None else 0.1
            if self.dirty_at is not None:
                timeout = max(0.0, min(timeout, self.dirty_at - now))
            for key, _ in self.sel.select(timeout):
                if key.data == "server":
                    try:
                        conn, _ = server.accept()
                    except OSError:
                        continue
                    self.command(conn)
                elif key.data == "events" and self.events is not None:
                    self.read_events()
                elif key.data == "gsr" and self.gsr is not None:
                    self.read_gsr(self.gsr.stderr)
            if self.gsr is not None and self.gsr.poll() is not None:
                self.gsr_exited()
        running, why = self.s["state"] != "off", self.s["why"]
        if self.gsr is not None:
            self.stop("manual", "desk-replay stopped")
        self.write_keep(running, why)
        for p in (self.p["sock"], self.p["state"]):
            try:
                os.unlink(p)
            except FileNotFoundError:
                pass
        return 0


def send(req, timeout):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(timeout)
    try:
        s.connect(os.path.join(runtime_dir(), "replay.sock"))
        s.sendall((json.dumps(req) + "\n").encode())
        data = b""
        while not data.endswith(b"\n"):
            chunk = s.recv(4096)
            if not chunk:
                break
            data += chunk
        return json.loads(data)
    except (OSError, ValueError):
        return None
    finally:
        s.close()


def main(argv):
    ap = argparse.ArgumentParser(prog="desk-replay")
    sub = ap.add_subparsers(dest="cmd", required=True)
    d = sub.add_parser("daemon")
    d.add_argument("--directory", required=True)
    for name in ("toggle", "stop", "save", "status"):
        sub.add_parser(name)
    st = sub.add_parser("start")
    st.add_argument("target")
    se = sub.add_parser("set")
    se.add_argument("pairs", nargs="+", metavar="KEY=VALUE")
    a = ap.parse_args(argv)

    if a.cmd == "daemon":
        return Daemon(a.directory).run()
    if a.cmd == "status":
        try:
            with open(os.path.join(runtime_dir(), "replay.json")) as f:
                sys.stdout.write(f.read())
            return 0
        except OSError:
            print("desk-replay: the daemon is not running (no replay.json)", file=sys.stderr)
            return 1
    req = {"cmd": a.cmd}
    if a.cmd == "start":
        req["target"] = a.target
    if a.cmd == "set":
        req["settings"] = {}
        for pair in a.pairs:
            key, sep, value = pair.partition("=")
            if not sep:
                print(f"desk-replay: {pair} is not KEY=VALUE", file=sys.stderr)
                return 1
            # A value of the wrong type is left for the daemon to refuse.
            if key in ("length", "kbps") and value.isascii() and value.isdigit():
                value = int(value)
            elif key == "microphone":
                value = {"true": True, "false": False}.get(value, value)
            req["settings"][key] = value
    answer = send(req, SAVE_TIMEOUT + 10 if a.cmd == "save" else 15)
    if not isinstance(answer, dict):
        print("desk-replay: desk-replay.service is not running", file=sys.stderr)
        return 1
    if not answer.get("ok"):
        print(f"desk-replay: {answer.get('error')}", file=sys.stderr)
        return 1
    if answer.get("say"):
        print(answer["say"])
    if answer.get("say") == "pick":
        r = subprocess.run([QS, "ipc", "call", "recording", "pick"], check=False)
        if r.returncode != 0:
            print("desk-replay: the shell's recording panel did not answer", file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
