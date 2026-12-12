"""desk-share-picker, built against a fake hyprland-share-picker (fakes/),
with window and output lists in xdph 1.5.0's format and desk-replay's files
written by the test.

Usage: test-desk-share-picker.py <desk-share-picker> <desk-share-picker.py> <work dir>
"""

import importlib.util
import json
import os
import subprocess
import sys
import time

PICKER, SOURCE, WORK = sys.argv[1:4]

spec = importlib.util.spec_from_file_location("desk_share_picker", SOURCE)
sp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sp)

FAILURES = []


def check(name, cond, detail=""):
    if not cond:
        FAILURES.append(f"{name}: {detail}")
        print(f"FAIL {name}: {detail}", flush=True)
    else:
        print(f"ok   {name}", flush=True)


GAME = 0x55d0c0ffee10
OTHER = 0x55d0c0ffee20


def entry(handle, cls, title, address):
    return f"{handle}[HC>]{cls}[HT>]{title}[HE>]{address}[HA>]"


LIST = entry(4294967295, "steam_app_123", "Test Game", GAME) + entry(17, "org.example.Browser", "A page — Browser", OTHER)

check("list parsed", sp.windows(LIST) == {GAME: 4294967295, OTHER: 17}, sp.windows(LIST))
check("malformed entries skipped", sp.windows(
    "x[HC>]a[HT>]b[HE>]1[HA>]" + "5[HC>]no address[HA>]" + "6[HC>]a[HT>]b[HE>]zz[HA>]"
    + "7[HC>]c[HT>]d[HE>]0[HA>]" + entry(9, "c", "a title with [HT> in it", GAME) + "garbage")
    == {GAME: 9})
check("an empty list", sp.windows("") == {})


def output(name, x=0, y=0, w=2560, h=1440):
    return f"{len(name)}:{name}:{x}:{y}:{w}:{h};"


OUTPUTS = output("DP-1") + output("DP-2", 2560, 0, 1920, 1080) + output("HDMI-A-1", 4480, 0, 1280, 1024)
check("output list parsed", sp.outputs(OUTPUTS) == ["DP-1", "DP-2", "HDMI-A-1"], sp.outputs(OUTPUTS))
check("an output name with a colon or semicolon", sp.outputs(output("a:b;c") + output("DP-1")) == ["a:b;c", "DP-1"])
check("output list: parsed up to a malformed entry", sp.outputs(output("DP-1") + "9:DP-2:0:0:1:1;" + output("DP-3"))
      == ["DP-1"] and sp.outputs(output("DP-1") + "x:DP-2:0:0:1:1;") == ["DP-1"]
      and sp.outputs(output("DP-1") + "4:DP-2:0:0") == ["DP-1"])
check("an empty output list", sp.outputs("") == [])

RT = os.path.join(WORK, "rt")
DESK = os.path.join(RT, "desk")
os.makedirs(DESK)
PICK = os.path.join(DESK, "replay-pick.json")
STATE = os.path.join(DESK, "replay.json")


def write(path, data):
    with open(path, "w") as f:
        json.dump(data, f)


def clear():
    for p in (PICK, STATE):
        if os.path.exists(p):
            os.unlink(p)


def run(listing=LIST, args=(), outputs=OUTPUTS):
    env = dict(os.environ, XDG_RUNTIME_DIR=RT, XDPH_WINDOW_SHARING_LIST=listing, XDPH_OUTPUT_SHARING_LIST=outputs,
               XDG_CONFIG_HOME="/nix/store/desk-xdph", DESK_SHARE_PICKER_CONFIG_HOME="/home/test/.config")
    start = time.monotonic()
    r = subprocess.run([PICKER, *args], env=env, capture_output=True, text=True, timeout=30)
    return r, time.monotonic() - start


def on(address):
    write(STATE, {"state": "on", "capture": "portal",
                  "target": {"kind": "window", "address": hex(address), "class": "steam_app_123",
                             "title": "Test Game", "monitor": "DP-1", "fullscreen": True}})


now = int(time.time())

clear()
write(PICK, {"address": hex(GAME), "at": now})
r, _ = run()
check("a pending request shares its window", r.returncode == 0 and r.stdout == "[SELECTION]/window:4294967295\n", r)
check("the request is taken once", not os.path.exists(PICK))
r, _ = run()
check("then the dialog", r.stdout.startswith("dialog"), r)

clear()
r, took = run(args=["--allow-token"])
check("no request: the dialog, with xdph's arguments",
      r.returncode == 0 and r.stdout.strip() == "dialog --allow-token config=/home/test/.config", r)
check("no request: no wait", took < 2.5, took)

clear()
write(PICK, {"address": hex(OTHER), "at": now - 60})
r, _ = run()
check("a stale request is ignored", r.stdout.startswith("dialog") and not os.path.exists(PICK), r)

clear()
write(PICK, {"address": "0xdead", "at": now})
r, _ = run()
check("a request for a window not listed cancels", r.returncode == 0 and r.stdout == "", r)

clear()
on(GAME)
r, _ = run(entry(17, "org.example.Browser", "A page", OTHER))
check("the desk's window gone: cancel", r.returncode == 0 and r.stdout == "", r)

clear()
on(GAME)
r, took = run()
check("the desk's window still there, no request: the dialog after a wait",
      r.stdout.startswith("dialog") and 2.8 < took < 20, (r, took))

clear()
on(GAME)
proc = subprocess.Popen([PICKER], env=dict(os.environ, XDG_RUNTIME_DIR=RT, XDPH_WINDOW_SHARING_LIST=LIST),
                        stdout=subprocess.PIPE, text=True)
time.sleep(1.5)
write(PICK + ".tmp", {"address": hex(GAME), "at": now, "kind": "again"})
os.replace(PICK + ".tmp", PICK)
out, _ = proc.communicate(timeout=30)
check("a request written during the wait is answered", out == "[SELECTION]/window:4294967295\n", out)

# A new gsr's request (a target switch, a restart) written while an earlier
# request waits: xdph runs one picker at a time, so the new gsr's own picker
# comes next and must find it.
clear()
on(GAME)
proc = subprocess.Popen([PICKER], env=dict(os.environ, XDG_RUNTIME_DIR=RT, XDPH_WINDOW_SHARING_LIST=LIST),
                        stdout=subprocess.PIPE, text=True)
time.sleep(1.5)
write(PICK + ".tmp", {"address": hex(OTHER), "at": now, "kind": "start"})
os.replace(PICK + ".tmp", PICK)
out, _ = proc.communicate(timeout=30)
check("a new gsr's request is not taken by an earlier wait", out.startswith("dialog") and os.path.exists(PICK), out)
r, took = run()
check("the new gsr's own request gets it at once", r.stdout == "[SELECTION]/window:17\n" and took < 2.5, (r, took))

# Repeated starts: each start replaces the request, and each picker run
# takes the one there is.
clear()
for n, (address, handle) in enumerate([(GAME, 4294967295), (OTHER, 17), (GAME, 4294967295)]):
    write(PICK, {"address": hex(address), "at": now, "kind": "start"})
    r, took = run()
    check(f"repeated start {n + 1}: shared at once", r.stdout == f"[SELECTION]/window:{handle}\n" and took < 2.5, (r, took))

# A monitor gsr cannot capture through KMS: the request names the output.
clear()
write(PICK, {"output": "DP-2", "at": now, "kind": "start"})
r, took = run()
check("an output's request shares the output", r.returncode == 0 and r.stdout == "[SELECTION]/screen:DP-2\n"
      and took < 2.5, (r, took))
check("the output's request is taken once", not os.path.exists(PICK))

clear()
write(PICK, {"output": "DP-9", "at": now, "kind": "start"})
r, _ = run()
check("a request for an output not listed cancels", r.returncode == 0 and r.stdout == "" and not os.path.exists(PICK), r)


def on_monitor(name, capture="portal", kms=("DP-1",)):
    write(STATE, {"state": "on", "target": {"kind": "monitor", "name": name}, "capture": capture,
                  "kmsMonitors": list(kms)})


clear()
on_monitor("DP-2")
r, _ = run(outputs=output("DP-1"))
check("the desk's output gone: cancel", r.returncode == 0 and r.stdout == "", r)

clear()
on_monitor("DP-2")
proc = subprocess.Popen([PICKER], env=dict(os.environ, XDG_RUNTIME_DIR=RT, XDPH_WINDOW_SHARING_LIST=LIST,
                                           XDPH_OUTPUT_SHARING_LIST=OUTPUTS), stdout=subprocess.PIPE, text=True)
time.sleep(1.5)
write(PICK + ".tmp", {"output": "DP-2", "at": now, "kind": "again"})
os.replace(PICK + ".tmp", PICK)
out, _ = proc.communicate(timeout=30)
check("the desk's output still there: a request written during the wait is answered",
      out == "[SELECTION]/screen:DP-2\n", out)

# Only replay.json's capture says the desk's capture is through the portal;
# kmsMonitors can change while gsr runs.
clear()
on_monitor("DP-2", capture="kms", kms=["DP-1"])
r, took = run(outputs=output("DP-1"))
check("a monitor captured through KMS and then unplugged: another share gets the dialog at once",
      r.stdout.startswith("dialog") and took < 2.5, (r, took))

clear()
on_monitor("DP-1", capture="kms", kms=[])
r, took = run()
check("a monitor captured through KMS with kmsMonitors empty: the dialog at once",
      r.stdout.startswith("dialog") and took < 2.5, (r, took))

clear()
write(STATE, {"state": "on", "target": {"kind": "window", "address": hex(GAME)}, "capture": None})
r, took = run(entry(17, "org.example.Browser", "A page", OTHER))
check("a window state without capture portal: no cancel, no wait", r.stdout.startswith("dialog") and took < 2.5, (r, took))

# A foreign application while nothing of the desk's is pending or running.
clear()
write(STATE, {"state": "waiting", "target": None})
r, took = run()
check("a foreign share while the desk waits for a game: the dialog at once", r.stdout.startswith("dialog") and took < 2.5, (r, took))

clear()
write(STATE, {"state": "off", "target": None})
r, _ = run()
check("desk-replay off: the dialog", r.stdout.startswith("dialog"), r)

clear()
write(PICK, "not an object")
r, _ = run()
check("a broken request: the dialog", r.stdout.startswith("dialog"), r)

if FAILURES:
    print(f"{len(FAILURES)} failure(s)")
    sys.exit(1)
print("all passed")
