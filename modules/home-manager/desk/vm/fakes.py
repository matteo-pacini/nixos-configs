#!/usr/bin/env python3
"""desk-vm's fakes: every command the shell runs in the VM that would reach
outside it, as one program chosen by the name it is run as (the VM puts one
symlink per name first on the shell's PATH).

Fakes answer in the protocol their panel expects, replaying the fixtures
the panel tests already use (tests/<panel>-panel/fixtures) or desk-vm's own
(vm/fixtures). Stubs append the call to the log and act on nothing. The
`ip` fake answers the default-route query itself and hands every other call
to the real `ip`. Nothing here opens a network connection.

Environment:
  DESK_VM_STATE     the fakes' state directory: control/<panel> (the fixture
                    name chosen for a panel) and fakes.log (every call,
                    every switch)
  DESK_VM_FIXTURES  vm/fixtures; tests/ is found beside vm/
                    (DESK_VM_FIXTURES/../../tests). Default: this file's
                    fixtures/

Fixture names, and each panel's default (its first line), are in
vm/fixtures/index. A running fake reads control/<panel> twice a second and
replays a new fixture over the panel's state, as a real helper's events
would arrive; a fake started later begins with it.

Three names are commands for desk-vm, not for the shell:
  desk-vm-place <panel> [<name>]   in the guest: writes the data file the
                                   shell reads itself (calendar export,
                                   plan-limit file, the recorder's state),
                                   times moved to now, or
                                   sets up the audio panel's microphones
                                   and noise filter in its PipeWire;
                                   no name: control/<panel>'s, or the
                                   default
  desk-vm-notify <name>            in the guest: sends that sample's
                                   notifications over the session bus
  desk-vm-fixtures list [panel...] the index's lines for those panels
                                   (default: all), the default marked
  desk-vm-fixtures check <panel> <name>
                                   prints the fixture's kind (state, place
                                   or inside); exit 2 if there is none
"""
import calendar
import json
import os
import re
import subprocess
import sys
import threading
import time

NAME = os.path.basename(sys.argv[0])
ARGS = sys.argv[1:]
SELF = os.path.realpath(__file__)
STATE = os.environ.get("DESK_VM_STATE") or "/nonexistent"
FIXTURES = os.path.realpath(os.environ.get("DESK_VM_FIXTURES") or os.path.join(os.path.dirname(SELF), "fixtures"))
TESTS = os.path.join(os.path.dirname(os.path.dirname(FIXTURES)), "tests")
out_lock = threading.Lock()


def log(msg):
    try:
        with open(os.path.join(STATE, "fakes.log"), "a") as f:
            f.write(f"{time.strftime('%H:%M:%S')} {NAME} {msg}\n")
    except OSError:
        pass


def emit(obj_or_line):
    line = obj_or_line if isinstance(obj_or_line, str) else json.dumps(obj_or_line)
    with out_lock:
        try:
            sys.stdout.write(line.rstrip("\n") + "\n")
            sys.stdout.flush()
        except BrokenPipeError:
            os._exit(0)


def index_lines():
    """[(panel, name, flag, description)] from vm/fixtures/index, in order."""
    out = []
    with open(os.path.join(FIXTURES, "index")) as f:
        for line in f:
            words = line.split("#", 1)[0].split()
            if len(words) >= 2:
                flag = words[2] if len(words) > 2 and words[2] in ("place", "inside") else None
                desc = " ".join(words[3:] if flag else words[2:])
                out.append((words[0], words[1], flag, desc))
    return out


def index():
    """{panel: [(name, flag)]}, defaults first."""
    panels = {}
    for panel, name, flag, _ in index_lines():
        panels.setdefault(panel, []).append((name, flag))
    return panels


def default(panel):
    return index()[panel][0][0]


def control(panel):
    try:
        with open(os.path.join(STATE, "control", panel)) as f:
            return f.read().strip() or default(panel)
    except OSError:
        return default(panel)


def watch(panel, on_change):
    """Calls on_change(name) whenever control/<panel> names a new fixture."""
    def loop():
        cur = control(panel)
        while True:
            time.sleep(0.5)
            new = control(panel)
            if new != cur:
                cur = new
                log(f"fixture {panel} -> {new}")
                on_change(new)
    threading.Thread(target=loop, daemon=True).start()


def read_lines(path):
    with open(path) as f:
        return [l for l in f.read().splitlines() if l.strip()]


def stdin_lines(handle):
    for line in sys.stdin:
        line = line.rstrip("\n")
        log(f"stdin {line}")
        handle(line)
    log("stdin closed, exiting")


def iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(t)) + ".%03dZ" % int((t % 1) * 1000)


def real(cmd):
    """The first `cmd` on PATH that is not this program."""
    for d in os.environ.get("PATH", "").split(":"):
        p = os.path.join(d, cmd)
        if d and os.access(p, os.X_OK) and os.path.realpath(p) != SELF:
            return p
    print(f"{NAME}: no real {cmd} on PATH", file=sys.stderr)
    sys.exit(127)


def days_to_today(y, m, d):
    """Whole days from that date to today, local time."""
    t = time.localtime()
    return (calendar.timegm((t.tm_year, t.tm_mon, t.tm_mday, 12, 0, 0)) -
            calendar.timegm((y, m, d, 12, 0, 0))) // 86400


def shift_date(text, days):
    y, m, d = map(int, text.split("-"))
    return time.strftime("%Y-%m-%d", time.gmtime(calendar.timegm((y, m, d, 12, 0, 0)) + 86400 * days))


# ---- weather (desk-weather) -------------------------------------------------

# The day the weather-panel fixtures' "date" fields were written for.
WEATHER_DAY = (2026, 11, 22)


def weather_lines(names, only=None):
    now = int(time.time())
    shift = days_to_today(*WEATHER_DAY)
    out = []
    for n in names.split("+"):
        for l in read_lines(f"{TESTS}/weather-panel/fixtures/{n}.jsonl"):
            m = re.search(r'"event":"([a-z_]+)"', l)
            if only and not (m and m.group(1) in only):
                continue
            l = re.sub(r'"@([+-]\d+)"', lambda m: str(now + int(m.group(1))), l)
            l = re.sub(r'"date":"(\d{4}-\d\d-\d\d)"', lambda m: '"date":"%s"' % shift_date(m.group(1), shift), l)
            out.append(l)
    return out


def desk_weather():
    state = {"names": control("weather")}

    def play(names):
        state["names"] = names
        for l in weather_lines(names):
            emit(l)

    play(state["names"])
    watch("weather", play)

    def handle(line):
        try:
            c = json.loads(line)
        except ValueError:
            return
        if c.get("cmd") == "refresh":
            for l in weather_lines(state["names"], {"forecast", "air", "warnings"}):
                emit(l)
        elif c.get("cmd") == "radar" and c.get("on"):
            radar = weather_lines(state["names"], {"radar", "radar_error"})
            for l in radar or [json.dumps({"event": "radar_error", "at": int(time.time()), "reason": "network"})]:
                emit(l)
    stdin_lines(handle)


# ---- office (desk-mqtt) -----------------------------------------------------

def desk_mqtt():
    devices = {}

    def play(name):
        now = time.time()
        for l in read_lines(f"{TESTS}/office-panel/fixtures/{name}.jsonl"):
            l = re.sub(r'"@-(\d+)"', lambda m: json.dumps(iso(now - int(m.group(1)))), l)
            try:
                ev = json.loads(l)
                if ev.get("event") == "device":
                    devices[ev["id"]] = ev
            except ValueError:
                pass
            emit(l)

    play(control("office"))
    watch("office", play)

    # A command is confirmed after 0.8 s and the device's values follow it,
    # so keys and clicks show their effect.
    def handle(line):
        try:
            c = json.loads(line)
        except ValueError:
            emit({"event": "bad-input", "line": line})
            return
        dev = devices.get(c.get("device"))
        emit({"event": "command", "id": c.get("id"), "state": "pending", "device": c.get("device"),
              "action": c.get("action"), **({"value": c["value"]} if "value" in c else {}), "at": iso(time.time())})

        def later():
            time.sleep(0.8)
            if dev and isinstance(dev.get("values"), dict):
                v = dict(dev["values"])
                a = c.get("action")
                if a in ("on", "off"):
                    v["state"] = a.upper()
                elif a == "brightness":
                    v["state"], v["brightness"] = "ON", c.get("value")
                elif a == "position":
                    v["position"] = c.get("value")
                elif a in ("open", "close"):
                    v["position"] = 100 if a == "open" else 0
                dev["values"] = v
                dev["received"] = iso(time.time())
                dev["retained"] = False
                emit(dev)
            emit({"event": "command", "id": c.get("id"), "state": "confirmed"})
        threading.Thread(target=later, daemon=True).start()
    stdin_lines(handle)
    emit({"event": "exit"})


# ---- fleet (desk-fleet) -----------------------------------------------------

# The moment the fleet-panel fixtures' times were written for.
FLEET_BASE = calendar.timegm((2026, 11, 16, 12, 0, 20))


def desk_fleet():
    def play(name):
        delta = time.time() - FLEET_BASE

        def shift(m):
            t = calendar.timegm(time.strptime(m.group(1), "%Y-%m-%dT%H:%M:%S")) + float("0" + (m.group(2) or ""))
            return iso(t + delta)
        for l in read_lines(f"{TESTS}/fleet-panel/fixtures/{name}.jsonl"):
            emit(re.sub(r'(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(\.\d+)?Z', shift, l))

    play(control("fleet"))
    watch("fleet", play)

    def handle(line):
        try:
            c = json.loads(line)
        except ValueError:
            emit({"event": "bad-input", "line": line})
            return
        cmd = c.get("cmd")
        if cmd == "refresh":
            play(control("fleet"))
        elif cmd in ("switch", "boot", "mode", "reboot", "diff", "ssh", "attach"):
            emit({"event": "action", "id": c.get("id"), "host": c.get("host"), "action": cmd,
                  "state": "refused", "reason": "read-only", "why": "desk-vm: nothing runs"})
    stdin_lines(handle)
    emit({"event": "exit"})


# ---- tokens (desk-tokens) ---------------------------------------------------

TOKEN_SETS = {
    "full": {"overview": "overview-full", "projects:today": "projects-today", "projects:7d": "projects-7d",
             "projects:30d": "projects-30d-not-ready", "project": "project-alpha-7d", "days": "days"},
    "partial": {"overview": "overview-partial", "projects:today": "projects-today-empty",
                "projects:7d": "projects-7d", "projects:30d": "projects-30d-not-ready",
                "project": "project-alpha-7d", "days": "days-dst"},
}


def token_answer(name):
    with open(f"{TESTS}/tokens-panel/fixtures/{name}.json") as f:
        return json.load(f)


def desk_tokens():
    def progress():
        o = token_answer(TOKEN_SETS[control("tokens")]["overview"])
        p = o.get("progress") or {"state": "done", "files_read": 3, "files_total": 3, "bytes_read": 1, "bytes_total": 1,
                                  "ready": {"today": True, "7d": True, "14d": True, "30d": True, "all": True}}
        emit(dict(p, event="progress", now=o.get("now")))

    progress()
    watch("tokens", lambda name: progress())

    def handle(line):
        try:
            r = json.loads(line)
        except ValueError:
            emit({"event": "bad-input"})
            return
        req = r.get("req")
        s = TOKEN_SETS[control("tokens")]
        if req == "refresh":
            emit({"answer": "refresh", "id": r.get("id")})
            progress()
            return
        key = f"projects:{r.get('period')}" if req == "projects" else req
        if key not in s:
            emit({"event": "bad-input"})
            return
        a = token_answer(s[key])
        a["id"] = r.get("id")
        emit(a)
    stdin_lines(handle)


# ---- tailscale --------------------------------------------------------------

def tailscale():
    name = control("tailscale")
    fx = f"{TESTS}/tailscale-panel/fixtures"

    def load(n):
        with open(f"{fx}/{n}.json") as f:
            return json.load(f)
    if name.startswith("call:"):
        c = load("calls")[name[5:]]
        if c.get("timedOut"):
            time.sleep(60)
        sys.stdout.write(c["stdout"] if isinstance(c["stdout"], str) else json.dumps(c["stdout"]))
        sys.stderr.write(c.get("stderr", ""))
        sys.exit(c.get("exit", 0))
    if name.startswith("overlay:"):
        status = load("running")
        for k, v in load("overlays")[name[8:]].items():
            status[k] = dict(status["Self"], **v["Self"]) if k == "Self" else v
    elif name.startswith("state:"):
        status = load("states")[name[6:]]
    else:
        status = load(name)
    if "--peers=false" in ARGS:
        status.pop("Peer", None)
    print(json.dumps(status))


# ---- network: nmcli and ip --------------------------------------------------

def nmcli():
    # No Wi-Fi in the VM: `device wifi list` lists nothing.
    if ARGS[-2:] == ["device", "show"] and control("network") == "wired":
        with open(f"{FIXTURES}/network/nmcli-device-show.txt") as f:
            sys.stdout.write(f.read())


def ip():
    if ARGS == ["-j", "route", "show", "default"]:
        if control("network") == "wired":
            with open(f"{FIXTURES}/network/route-default.json") as f:
                sys.stdout.write(f.read())
        else:
            print("[]")
        return
    p = real("ip")
    os.execv(p, [p] + ARGS)


# ---- bluetooth agent --------------------------------------------------------

def desk_bt_agent():
    # No BlueZ in the VM: the agent says it is ready, then only logs what
    # the panel answers.
    emit({"event": "ready", "capability": "KeyboardDisplay"})
    stdin_lines(lambda line: None)
    emit({"event": "exit"})


# ---- power (desk-power) -----------------------------------------------------

# Replays tests/power-panel/fixtures/<name>.jsonl; 10-helper-missing has no
# file and exits as a missing command would; under 11-call-refused every
# command is refused, as UPower and tuned-ppd refuse a caller polkit turns
# away.
POWER_MISSING = "10-helper-missing"
POWER_REFUSED = "11-call-refused"


def desk_power():
    state = {}

    def load(name):
        if name == POWER_MISSING:
            print(f"{NAME}: not installed (desk-vm fixture {name})", file=sys.stderr)
            os._exit(127)
        state["name"] = name
        for line in read_lines(f"{TESTS}/power-panel/fixtures/{name}.jsonl"):
            ev = json.loads(line)
            if "event" not in ev:
                state["snap"] = ev
            emit(line)

    load(control("power"))
    watch("power", load)

    def handle(line):
        words = line.split()
        snap = dict(state["snap"])
        if state["name"] == POWER_REFUSED:
            emit({"event": "error", "cmd": line,
                  "message": "org.freedesktop.DBus.Error.AccessDenied: desk-vm: refused (fixture)"})
            return
        if not snap.get("ok"):
            emit({"event": "error", "cmd": line, "message": snap.get("error") or "no battery"})
            return
        if len(words) == 2 and words[0] == "profile" and words[1] in snap["profiles"]:
            snap["profile"] = words[1]
        elif words == ["topup", "on"]:
            snap["limited"] = False
            if not snap["onBattery"] and snap["percent"] < 100:
                snap["state"] = "charging"
        elif words == ["topup", "off"]:
            snap["limited"] = True
        else:
            emit({"event": "error", "cmd": line, "message": "unknown command"})
            return
        state["snap"] = snap
        emit(snap)
    stdin_lines(handle)


# ---- stubs ------------------------------------------------------------------

def speed():
    log("stub: " + " ".join(ARGS))
    print("desk-vm: no network in the VM", file=sys.stderr)
    sys.exit(1)


def plain_stub():
    log("stub: " + " ".join(ARGS))


# ---- desk-vm's commands -----------------------------------------------------

def put(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.tmp.{os.getpid()}"
    with open(tmp, "w") as f:
        f.write(text)
    os.replace(tmp, path)


def xdg(var, fallback):
    return os.environ.get(var) or os.path.join(os.environ["HOME"], fallback)


# The day tests/calendar/panel/fixture-events.jsonl was generated on.
CALENDAR_DAY = (2026, 11, 15)


def place_calendar(name):
    # The path the calendar export writes and the panel reads
    # (calendar/CalendarPanel.qml).
    path = os.path.join(xdg("XDG_CACHE_HOME", ".cache"), "desk/calendar/events.jsonl")
    if name == "none":
        if os.path.exists(path):
            os.remove(path)
        return
    with open(f"{TESTS}/calendar/panel/fixture-events.jsonl") as f:
        text = f.read()
    if name == "today":
        days = days_to_today(*CALENDAR_DAY)
        text = re.sub(r"(?<!\d)(\d{4}-\d\d-\d\d)(?!\d)", lambda m: shift_date(m.group(1), days), text)
    put(path, text)


def place_limits(name):
    with open(f"{TESTS}/tokens-panel/fixtures/limits-{name}.json") as f:
        d = json.load(f)
    delta = int(time.time()) - 60 - d["written_at"]

    def mv(x):
        if isinstance(x, dict):
            return {k: v + delta if k in ("written_at", "resets_at", "evidence_at") and isinstance(v, int) else mv(v)
                    for k, v in x.items()}
        return x
    # The path tokens/TokensShared.qml reads.
    put(os.path.join(os.environ["XDG_RUNTIME_DIR"], "desk/claude-limits.json"), json.dumps(mv(d)) + "\n")


# Invented microphones in the guest's real PipeWire, each a test tone
# (audiotestsrc, which lib/desk-vm.nix maps; a null sink made a source has
# no ports, so WirePlumber would not take it as the default):
# (node.name, description, priority.session, audio.position). The highest
# priority is the default WirePlumber picks. audiotestsrc offers any channel
# count and WirePlumber gives it two, so a MONO one is set to one channel
# after WirePlumber has configured it.
MICS = [
    ("alsa_input.usb-Desk_VM_Studio_Mic-00.analog-stereo", "Studio USB Mic", 3000, "FL FR"),
    ("alsa_input.usb-Desk_VM_Webcam-02.analog-stereo", "Webcam Mic", 2000, "FL FR"),
    ("alsa_input.usb-Desk_VM_Headset-00.mono-fallback", "Headset Mic", 1000, "MONO"),
]
# audio fixtures: how many microphones stay (the first ones), and the one the
# noise filter is put on through the real desk-noise-filter (an index into
# MICS, or None: off). A filter on a microphone past the count is put on it
# while it is there, then the microphone goes, as when it is unplugged.
AUDIO = {
    "mics-3-off": (3, None),
    "mics-3-default": (3, 0),
    "mics-3-second": (3, 1),
    "mics-3-mono": (3, 2),
    "mics-2-gone": (2, 2),
}


def pw_nodes():
    """{node.name: pw-dump object} for every node in the guest's PipeWire."""
    out = subprocess.run([real("pw-dump")], capture_output=True, text=True).stdout
    return {o["info"]["props"].get("node.name"): o for o in json.loads(out or "[]")
            if o.get("type") == "PipeWire:Interface:Node"}


def place_audio(name):
    count, filt = AUDIO[name]
    for node, _, _, _ in MICS:
        subprocess.run([real("pw-cli"), "destroy", node], capture_output=True)
    for node, desc, prio, pos in MICS:
        props = (f'{{ factory.name=audiotestsrc node.name="{node}" node.description="{desc}" '
                 f'media.class=Audio/Source priority.session={prio} audio.position=[ {pos} ] object.linger=true }}')
        subprocess.run([real("pw-cli"), "create-node", "adapter", props], capture_output=True)
    mono = {m[0] for m in MICS if m[3] == "MONO"}
    for _ in range(50):
        nodes = pw_nodes()
        if all(nodes.get(m[0], {}).get("info", {}).get("params", {}).get("PortConfig") for m in MICS):
            break
        time.sleep(0.1)
    # WirePlumber can configure a node again after its first PortConfig, so
    # the one-channel config is set until it is the one that stays.
    for _ in range(20):
        left = [n for n in mono if n in nodes and [p.get("format", {}).get("position") for p in
                nodes[n]["info"]["params"].get("PortConfig", [])] != [["MONO"]]]
        if not left:
            break
        for node in left:
            subprocess.run([real("pw-cli"), "set-param", str(nodes[node]["id"]), "PortConfig",
                            "{ direction: Output, mode: dsp, monitor: false, control: false, format: { mediaType: audio, "
                            "mediaSubtype: raw, format: F32P, rate: 48000, channels: 1, position: [ MONO ] } }"],
                           capture_output=True)
        time.sleep(0.5)
        nodes = pw_nodes()
    cmd = ["off"] if filt is None else ["on", MICS[filt][0]]
    r = subprocess.run([real("desk-noise-filter")] + cmd, capture_output=True, text=True)
    log(f"audio {name}: {r.stdout.strip()} {r.stderr.strip()}")
    for node, _, _, _ in MICS[count:]:
        subprocess.run([real("pw-cli"), "destroy", node], capture_output=True)


# The moment tests/recording-panel/fixtures' times were written for.
RECORDING_NOW = 1764880300
# Fixtures that are a replay.json under another name; "down" removes it.
RECORDING_FILES = {"picker": "off", "picker-long": "off"}
# The windows each picker fixture opens.
PICKER_TITLES = {
    "picker": ("Some Game", "Patch notes"),
    "picker-long": tuple(f"Window {n}" for n in range(1, 15)),
}


def place_recording(name):
    # The paths recording/RecordingShared.qml reads; desk-replay and the
    # gamemode watcher write them on the host.
    run = os.path.join(os.environ["XDG_RUNTIME_DIR"], "desk")
    replay = os.path.join(run, "replay.json")
    if name == "down":
        if os.path.exists(replay):
            os.remove(replay)
        put(os.path.join(run, "gamemode.json"), json.dumps({"active": False, "since": None, "clients": 0, "pids": []}) + "\n")
        return
    with open(f"{TESTS}/recording-panel/fixtures/{RECORDING_FILES.get(name, name)}.json") as f:
        d = json.load(f)
    delta = int(time.time()) - RECORDING_NOW

    def mv(x):
        if isinstance(x, dict):
            return {k: v + delta if k in ("since", "at", "mtime") and isinstance(v, int) else mv(v) for k, v in x.items()}
        if isinstance(x, list):
            return [mv(v) for v in x]
        return x
    d = mv(d)
    gm = {"active": True, "since": int(time.time()) - 100, "clients": 1, "pids": []} if d["gamemode"] else \
        {"active": False, "since": None, "clients": 0, "pids": []}
    put(os.path.join(run, "gamemode.json"), json.dumps(gm) + "\n")
    put(replay, json.dumps(d) + "\n")
    if name in PICKER_TITLES:
        # Windows for the picker's list, from a second Quickshell (it draws
        # on the guest's llvmpipe, as the shell does), with an app id of its
        # own: the picker leaves out the desk's org.quickshell.
        sock = next((s for s in sorted(os.listdir(os.environ["XDG_RUNTIME_DIR"])) if re.fullmatch(r"wayland-\d+", s)), None)
        conf = os.path.join(STATE, "picker-windows")
        os.makedirs(conf, exist_ok=True)
        wins = "".join(f'    FloatingWindow {{ title: "{t}"; implicitWidth: 800; implicitHeight: 450; color: "#1d2a2a" }}\n'
                       for t in PICKER_TITLES[name])
        put(os.path.join(conf, "shell.qml"), "import QtQuick\nimport Quickshell\nShellRoot {\n" + wins + "}\n")
        subprocess.Popen(["qs", "-n", "-p", conf], env=dict(os.environ, WAYLAND_DISPLAY=sock or "wayland-1", QS_APP_ID="picker-window"),
                         start_new_session=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL)


PLACE = {"calendar": place_calendar, "limits": place_limits, "audio": place_audio, "recording": place_recording}


def kind(panel, name):
    """The fixture's flag (None for a state), or exits 2 when there is none.
    A weather name may join several with +."""
    fixtures = dict(index().get(panel, []))
    if name in fixtures:
        return fixtures[name]
    if panel == "weather" and all(n in fixtures for n in name.split("+")):
        return None
    print(f"{NAME}: no fixture {panel} {name} in {FIXTURES}/index", file=sys.stderr)
    sys.exit(2)


def desk_vm_place():
    if len(ARGS) not in (1, 2) or ARGS[0] not in PLACE:
        print("usage: desk-vm-place calendar|limits|audio|recording [<name>]", file=sys.stderr)
        sys.exit(2)
    panel = ARGS[0]
    name = ARGS[1] if len(ARGS) == 2 else control(panel)
    if kind(panel, name) != "place":
        print(f"{NAME}: {panel} {name} is not a place fixture", file=sys.stderr)
        sys.exit(2)
    PLACE[panel](name)
    log(f"placed {panel} {name}")


def desk_vm_notify():
    if len(ARGS) != 1 or kind("notifications", ARGS[0]) != "inside":
        print("usage: desk-vm-notify <name>", file=sys.stderr)
        sys.exit(2)
    with open(f"{FIXTURES}/notifications/{ARGS[0]}.json") as f:
        notes = json.load(f)
    for n in notes:
        subprocess.run([real("gdbus"), "call", "--session", "--dest", "org.freedesktop.Notifications",
                        "--object-path", "/org/freedesktop/Notifications", "--method",
                        "org.freedesktop.Notifications.Notify", n["app"], "0", n["icon"], n["summary"], n["body"],
                        "[]", "{'urgency': <byte %d>}" % n["urgency"], "int32 -1"], check=True)
    log(f"sent {len(notes)} notifications ({ARGS[0]})")


def desk_vm_fixtures():
    if ARGS[:1] == ["check"] and len(ARGS) == 3:
        print(kind(ARGS[1], ARGS[2]) or "state")
    elif ARGS[:1] == ["list"]:
        seen = set()
        for panel, name, flag, desc in index_lines():
            if len(ARGS) > 1 and panel not in ARGS[1:]:
                continue
            mark = "*" if panel not in seen else " "
            seen.add(panel)
            print(f"{mark} {panel:<14} {name:<32} {flag or '':<6} {desc}".rstrip())
    else:
        print("usage: desk-vm-fixtures list [panel...] | check <panel> <name>", file=sys.stderr)
        sys.exit(2)


FAKES = {
    "desk-weather": desk_weather, "desk-mqtt": desk_mqtt, "desk-fleet": desk_fleet,
    "desk-tokens": desk_tokens, "tailscale": tailscale, "nmcli": nmcli, "ip": ip,
    "desk-bt-agent": desk_bt_agent, "desk-power": desk_power,
    "cfspeedtest": speed, "speedtest": speed,
    "desk-vm-place": desk_vm_place, "desk-vm-notify": desk_vm_notify, "desk-vm-fixtures": desk_vm_fixtures,
}
# Network clients the shell or a helper can start (deploys, GitHub, ssh),
# and the replay recorder's command (no gsr in the guest): logged, nothing
# run.
STUBS = ("comin-deploy", "gh", "ssh", "desk-replay")
# Called often, or by desk-vm itself.
QUIET = ("ip", "desk-vm-place", "desk-vm-notify", "desk-vm-fixtures")

if __name__ == "__main__":
    if NAME in FAKES:
        if NAME not in QUIET:
            log("start " + " ".join(ARGS))
        FAKES[NAME]()
    elif NAME in STUBS:
        plain_stub()
    elif ARGS == ["--names"]:
        print("\n".join(sorted(list(FAKES) + list(STUBS))))
    else:
        print(f"fakes.py: run as an unknown name {NAME}", file=sys.stderr)
        sys.exit(127)
