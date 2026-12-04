"""xdg-desktop-portal-hyprland's share picker on a desk host with recording.

xdph runs this for every ScreenCast request (`screencopy:custom_picker_binary`)
and waits for it, so it answers at once. It prints one line,
`[SELECTION]/window:<handle>`, to share a window without asking; prints
nothing to cancel the request; otherwise it hands the request to xdph's own
dialog, `hyprland-share-picker`, with the same arguments and environment.

Inputs (xdph 1.5.0, src/shared/ScreencopyShared.cpp):
  XDPH_WINDOW_SHARING_LIST  repeated
      <handle>[HC>]<class>[HT>]<title>[HE>]<address>[HA>]
      where <handle> is what [SELECTION] names and <address> is Hyprland's
      window address in decimal (hyprctl prints the same number in hex).
  $XDG_RUNTIME_DIR/desk/replay-pick.json  {"address", "at", "kind"}:
      desk-replay's pending request, taken (removed) by the first picker that
      reads it, and ignored once older than 30 s. kind is "start" for a new
      gsr, "again" when gsr sets the portal up again.
  $XDG_RUNTIME_DIR/desk/replay.json  desk-replay's state.

Decisions, in order:
  1. A pending request: share its window; cancel if that window is not in
     the list.
  2. desk-replay is capturing a window that is no longer in the list: cancel,
     so gsr stops instead of sharing another window or showing the dialog.
  3. desk-replay is capturing a window that is still there: wait up to
     3 s for an "again" request (desk-replay writes one as soon as it reads
     that gsr asks the portal again), then as 1; with none, the dialog, so
     another application's share is still asked about. A "start" request
     written meanwhile is a new gsr's: xdph runs one picker at a time, so it
     is left for the run that new gsr's request starts next.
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
    """The pending request's address, removing it; None if there is none."""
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
    return address_int(req.get("address"))


def kind(path):
    """The pending request's kind, without taking it; None if there is none."""
    req = read_json(path)
    return req.get("kind") if isinstance(req, dict) else None


def decide(listing, desk, now=None, wait=3.0):
    """("share", handle) | ("cancel", None) | ("dialog", None)."""
    now = int(time.time()) if now is None else now
    found = windows(listing)
    pick = os.path.join(desk, "replay-pick.json")

    def share(address):
        return ("share", found[address]) if address in found else ("cancel", None)

    address = take(pick, now)
    if address is not None:
        return share(address)
    state = read_json(os.path.join(desk, "replay.json")) or {}
    target = state.get("target") if state.get("state") in ("on", "saving") else None
    if isinstance(target, dict) and target.get("kind") == "window":
        captured = address_int(target.get("address"))
        if captured not in found:
            return ("cancel", None)
        end = time.monotonic() + wait
        while time.monotonic() < end:
            time.sleep(0.05)
            if kind(pick) != "again":
                continue
            address = take(pick, now)
            if address is not None:
                return share(address)
    return ("dialog", None)


def main():
    desk = os.path.join(os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}", "desk")
    what, handle = decide(os.environ.get("XDPH_WINDOW_SHARING_LIST", ""), desk)
    if what == "share":
        print(f"[SELECTION]/window:{handle}", flush=True)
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
