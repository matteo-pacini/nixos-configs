"""xdg-desktop-portal-hyprland's share picker on a desk host with recording.

xdph runs this for every ScreenCast request (`screencopy:custom_picker_binary`)
and waits for it, so it answers at once. It prints one line,
`[SELECTION]/window:<handle>` or `[SELECTION]/screen:<output>`, to share a
window or an output without asking; prints nothing to cancel the request;
otherwise it hands the request to xdph's own dialog, `hyprland-share-picker`,
with the same arguments and environment.

Inputs (xdph 1.5.0, src/shared/ScreencopyShared.cpp):
  XDPH_WINDOW_SHARING_LIST  repeated
      <handle>[HC>]<class>[HT>]<title>[HE>]<address>[HA>]
      where <handle> is what [SELECTION] names and <address> is Hyprland's
      window address in decimal (hyprctl prints the same number in hex).
  XDPH_OUTPUT_SHARING_LIST  repeated
      <length>:<output>:<x>:<y>:<width>:<height>;
      where <output> is Hyprland's monitor name, what [SELECTION] names,
      and <length> its length.
  $XDG_RUNTIME_DIR/desk/replay-pick.json  {"address", "at", "kind"} for a
      window (its address in hex) or {"output", "at", "kind"} for an output:
      desk-replay's pending request, taken (removed) by the first picker that
      reads it, and ignored once older than 30 s. kind is "start" for a new
      gsr, "again" when gsr sets the portal up again.
  $XDG_RUNTIME_DIR/desk/replay.json  desk-replay's state.

Decisions, in order:
  1. A pending request: share its window or output; cancel if that one is
     not in its list.
  2. desk-replay is capturing through the portal (replay.json's capture is
     "portal") a window or monitor that is no longer in its list: cancel, so
     gsr stops instead of sharing another window or showing the dialog.
  3. desk-replay is capturing through the portal one that is still there:
     wait up to 3 s for an "again" request (desk-replay writes one as soon
     as it reads that gsr asks the portal again), then as 1; with none, the
     dialog, so another application's share is still asked about. A "start"
     request written meanwhile is a new gsr's: xdph runs one picker at a
     time, so it is left for the run that new gsr's request starts next.
  4. Otherwise the dialog.
"""

import json
import os
import sys
import time

SHARE_PICKER = "@sharePicker@"
TTL = 30


def windows(listing):
    """{address: handle} from XDPH_WINDOW_SHARING_LIST; bad entries skipped."""
    found = {}
    for entry in listing.split("[HA>]"):
        handle, sep, rest = entry.partition("[HC>]")
        if not sep:
            continue
        _, sep, address = rest.rpartition("[HE>]")
        if not sep:
            continue
        try:
            h, a = int(handle), int(address)
        except ValueError:
            continue
        if a > 0 and h >= 0:
            found[a] = h
    return found


def outputs(listing):
    """The output names in XDPH_OUTPUT_SHARING_LIST, up to a malformed entry."""
    found = []
    while listing:
        length, sep, rest = listing.partition(":")
        try:
            n = int(length)
        except ValueError:
            break
        if not sep or n <= 0 or rest[n:n + 1] != ":":
            break
        _, sep, listing = rest[n + 1:].partition(";")
        if not sep:
            break
        found.append(rest[:n])
    return found


def address_int(address):
    try:
        return int(str(address), 16)
    except ValueError:
        return None


def read_json(path):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def take(path, now):
    """The pending request, ("window", address) or ("screen", output),
    removing it; None if there is none."""
    claimed = f"{path}.{os.getpid()}"
    try:
        os.rename(path, claimed)
    except OSError:
        return None
    req = read_json(claimed)
    try:
        os.unlink(claimed)
    except OSError:
        pass
    if not isinstance(req, dict) or not isinstance(req.get("at"), int) or now - req["at"] > TTL:
        return None
    if isinstance(req.get("output"), str):
        return ("screen", req["output"])
    address = address_int(req.get("address"))
    return None if address is None else ("window", address)


def kind(path):
    """The pending request's kind, without taking it; None if there is none."""
    req = read_json(path)
    return req.get("kind") if isinstance(req, dict) else None


def captured(state):
    """What desk-replay captures through the portal, ("window", address) or
    ("screen", output), from replay.json's content; None if nothing."""
    target = state.get("target")
    if state.get("state") not in ("on", "saving") or state.get("capture") != "portal" or not isinstance(target, dict):
        return None
    if target.get("kind") == "window":
        return ("window", address_int(target.get("address")))
    if target.get("kind") == "monitor" and isinstance(target.get("name"), str):
        return ("screen", target["name"])
    return None


def decide(window_listing, output_listing, desk, now=None, wait=3.0):
    """("share", selection) | ("cancel", None) | ("dialog", None), where
    selection is what follows [SELECTION]/."""
    now = int(time.time()) if now is None else now
    found = {"window": windows(window_listing), "screen": {o: o for o in outputs(output_listing)}}
    pick = os.path.join(desk, "replay-pick.json")

    def share(request):
        what, key = request
        return ("share", f"{what}:{found[what][key]}") if key in found[what] else ("cancel", None)

    request = take(pick, now)
    if request is not None:
        return share(request)
    capture = captured(read_json(os.path.join(desk, "replay.json")) or {})
    if capture is not None:
        what, key = capture
        if key not in found[what]:
            return ("cancel", None)
        end = time.monotonic() + wait
        while time.monotonic() < end:
            time.sleep(0.05)
            if kind(pick) != "again":
                continue
            request = take(pick, now)
            if request is not None:
                return share(request)
    return ("dialog", None)


def main():
    desk = os.path.join(os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}", "desk")
    what, selection = decide(os.environ.get("XDPH_WINDOW_SHARING_LIST", ""),
                             os.environ.get("XDPH_OUTPUT_SHARING_LIST", ""), desk)
    if what == "share":
        print(f"[SELECTION]/{selection}", flush=True)
        return 0
    if what == "cancel":
        return 0
    # The portal's service runs with XDG_CONFIG_HOME pointed at the desk's
    # xdph.conf; the dialog gets the user's own back.
    home = os.environ.pop("DESK_SHARE_PICKER_CONFIG_HOME", None)
    if home is not None:
        os.environ["XDG_CONFIG_HOME"] = home
    os.execv(SHARE_PICKER, [SHARE_PICKER, *sys.argv[1:]])


if __name__ == "__main__":
    sys.exit(main())
