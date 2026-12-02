# desk-vm's test script, run by the NixOS test driver on the host after a
# prelude from lib/desk-vm.nix that defines VM, USER, UID, HEADS, PANELS,
# DEFAULTS and FAKES. The launcher (desk-vm.sh) sets the environment:
#   DESK_VM_RUN       the run directory: cmd (the command FIFO), reply,
#                     share/ (the guest's /run/desk-vm: control/, sync/)
#   DESK_VM_MODE      "shot" (boot, shoot every head into DESK_VM_OUT, end)
#                     or "serve" (answer commands on the FIFO until quit)
#   DESK_VM_OUT       where screenshots go
#   DESK_VM_CHOICES   panel=name words chosen at the start
#   DESK_VM_CHECKOUT  the checkout `sync` copies the shell from by default
import datetime as dt
import os
import re
import select
import shlex
import shutil
import subprocess
import time
import typing

RUN = os.environ["DESK_VM_RUN"]
MODE = os.environ.get("DESK_VM_MODE", "serve")
OUT = os.environ["DESK_VM_OUT"]
SHARE = f"{RUN}/share"
SHELL_DIR = "modules/home-manager/desk/user/quickshell"
t0 = time.monotonic()


def say(msg: str) -> None:
    print(f"desk-vm {time.monotonic() - t0:6.1f}s: {msg}", flush=True)


def user_sh(cmd: str, timeout: int = 60) -> tuple[int, str]:
    """Runs cmd as the desk user in the guest, in the session's environment."""
    env = (
        f"export XDG_RUNTIME_DIR=/run/user/{UID} "
        f"DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/{UID}/bus "
        f"DESK_VM_STATE=$HOME/.local/state/desk-vm; "
        f"export HYPRLAND_INSTANCE_SIGNATURE=$(ls /run/user/{UID}/hypr | head -1); "
    )
    return machine.execute(
        f"su - {USER} -c {shlex.quote(env + cmd)} 2>&1",
        check_return=True,
        timeout=dt.timedelta(seconds=timeout),
    )


def fixture_kind(panel: str, name: str) -> str:
    """state, place or inside; raises ValueError for an unknown fixture."""
    if panel not in PANELS:
        raise ValueError(f"{VM} has no {panel} panel; its fixture panels: {' '.join(PANELS)}")
    r = subprocess.run(
        [f"{FAKES}/bin/desk-vm-fixtures", "check", panel, name],
        capture_output=True,
        text=True,
    )
    if r.returncode != 0:
        raise ValueError(r.stderr.strip())
    return r.stdout.strip()


def write_control(panel: str, name: str) -> None:
    os.makedirs(f"{SHARE}/control", exist_ok=True)
    tmp = f"{SHARE}/control/.{panel}.tmp"
    with open(tmp, "w") as f:
        f.write(name + "\n")
    os.replace(tmp, f"{SHARE}/control/{panel}")


def fixture(panel: str, name: str) -> str:
    kind = fixture_kind(panel, name)
    if kind != "inside":
        write_control(panel, name)
    if kind == "place":
        status, out = user_sh(f"{FAKES}/bin/desk-vm-place {shlex.quote(panel)} {shlex.quote(name)}")
        if status != 0:
            raise RuntimeError(out)
    elif kind == "inside":
        status, out = user_sh(f"{FAKES}/bin/desk-vm-notify {shlex.quote(name)}")
        if status != 0:
            raise RuntimeError(out)
    return f"{panel} {name} ({kind})"


def shoot(name: str) -> list[str]:
    """One PNG per head, <OUT>/<name>-<head>.png. machine.screenshot dumps
    head 0 only; QMP screendump takes a head. The test QEMU has no libpng,
    so PPM, converted as the driver converts its own."""
    assert machine.qmp_client is not None
    os.makedirs(OUT, exist_ok=True)
    paths = []
    for i, head in enumerate(HEADS):
        tmp = f"{RUN}/head{i}.ppm"
        path = f"{OUT}/{name}-{head}.png"
        # QMP takes head as an int; the driver types the arguments as str.
        machine.qmp_client.send(
            "screendump",
            typing.cast(dict[str, str], {"filename": tmp, "format": "ppm", "device": "gpu0", "head": i}),
        )
        with open(tmp, "rb") as src, open(path, "wb") as dst:
            subprocess.run(["pnmtopng"], stdin=src, stdout=dst, check=True)
        os.remove(tmp)
        paths.append(path)
    return paths


def loaded_since(since: int, timeout: int) -> None:
    machine.wait_until_succeeds(
        f"journalctl -b --no-pager _UID={UID} --since @{since} | grep -q 'Configuration Loaded'",
        timeout=dt.timedelta(seconds=timeout),
    )


def shell_log(since: int, pattern: str = "ERROR|WARN|Loaded") -> str:
    return machine.execute(
        f"journalctl -b --no-pager -o cat _SYSTEMD_USER_UNIT=quickshell.service --since @{since}"
        f" | grep -E '{pattern}' | tail -40"
    )[1]


def sync(checkout: str) -> str:
    """Copies <checkout>'s shell into the guest's ~/.config/quickshell (a
    directory there from now on, no longer the Home Manager link) and
    restarts the shell."""
    src = os.path.join(checkout, SHELL_DIR)
    if not os.path.isfile(os.path.join(src, "shell.qml")):
        raise ValueError(f"no {SHELL_DIR}/shell.qml in {checkout}")
    dst = f"{SHARE}/sync/quickshell"
    shutil.rmtree(dst, ignore_errors=True)
    shutil.copytree(src, dst)
    since = int(machine.succeed("date +%s").strip())
    status, out = user_sh(
        "rm -rf ~/.config/quickshell && cp -r --no-preserve=mode /run/desk-vm/sync/quickshell ~/.config/quickshell"
        " && systemctl --user restart quickshell"
    )
    if status != 0:
        raise RuntimeError(out)
    try:
        loaded_since(since, 60)
    except Exception:
        raise RuntimeError("no 'Configuration Loaded' within 60 s:\n" + shell_log(since))
    return f"synced {src}\n" + shell_log(since)


def wait_ready() -> None:
    machine.start()
    machine.wait_for_unit("multi-user.target")
    say("booted")
    machine.wait_until_succeeds("pgrep -f bin/Hyprland", timeout=dt.timedelta(seconds=180))
    say("Hyprland started")
    loaded_since(0, 240)
    say("shell loaded")


def diagnostics() -> str:
    return (
        user_sh(
            "hyprctl monitors; hyprctl configerrors; systemctl --user list-units --failed --no-pager;"
            " cat $DESK_VM_STATE/fakes.log"
        )[1]
        + shell_log(0, "ERROR|WARN")
    )


HELP = """commands:
  shoot [name]            one PNG per head: <out>/<name>-<head>.png
  ipc <args...>           qs ipc <args...> as the desk user (e.g. ipc show)
  fixture <panel> <name>  switch a panel's fixture (desk-vm --list)
  sync [checkout]         copy the checkout's shell into the guest, restart it
  quit                    end the VM"""


def handle(words: list[str], n: int) -> str:
    cmd, args = (words[0], words[1:]) if words else ("", [])
    if cmd == "shoot":
        name = args[0] if args else f"shot{n}"
        if len(args) > 1 or not re.fullmatch(r"[A-Za-z0-9._-]+", name):
            raise ValueError("usage: shoot [name], name of letters, digits, . _ -")
        return "\n".join(shoot(name))
    if cmd == "ipc" and args:
        status, out = user_sh("qs ipc --any-display " + " ".join(map(shlex.quote, args)))
        if status != 0:
            raise RuntimeError(out)
        return out.rstrip("\n")
    if cmd == "fixture" and len(args) == 2:
        return fixture(args[0], args[1])
    if cmd == "sync" and len(args) <= 1:
        checkout = args[0] if args else os.environ.get("DESK_VM_CHECKOUT", "")
        if not checkout:
            raise ValueError("no checkout: sync <checkout>")
        return sync(checkout)
    if cmd == "help":
        return HELP
    raise ValueError(f"unknown command: {' '.join(words)}\n{HELP}")


def serve() -> None:
    """Answers the FIFO's lines in order. Each answer is appended to
    <run>/reply and ends with a line `END <n> ok|error`, n counting from 1."""
    fd = os.open(f"{RUN}/cmd", os.O_RDWR | os.O_NONBLOCK)
    buf = b""
    n = 0
    with open(f"{RUN}/ready", "w") as f:
        f.write(" ".join(HEADS) + "\n")
    say("ready: commands on " + f"{RUN}/cmd")
    while True:
        if machine.process is not None and machine.process.poll() is not None:
            say("QEMU has exited")
            return
        if not select.select([fd], [], [], 1.0)[0]:
            continue
        buf += os.read(fd, 65536)
        while b"\n" in buf:
            raw, buf = buf.split(b"\n", 1)
            line = raw.decode(errors="replace").strip()
            if not line:
                continue
            n += 1
            say(f"command {n}: {line}")
            words = shlex.split(line)
            if words == ["quit"]:
                with open(f"{RUN}/reply", "a") as f:
                    f.write(f"quitting\nEND {n} ok\n")
                return
            try:
                out, status = handle(words, n), "ok"
            except Exception as e:
                out, status = str(e), "error"
            with open(f"{RUN}/reply", "a") as f:
                f.write(f"{out}\nEND {n} {status}\n")


for panel, name in DEFAULTS.items():
    write_control(panel, name)
for word in os.environ.get("DESK_VM_CHOICES", "").split():
    panel, _, name = word.partition("=")
    kind = fixture_kind(panel, name)
    if kind == "inside":
        raise ValueError(f"{panel} {name} is an action: send it with `fixture` once the VM is up")
    write_control(panel, name)
wait_ready()
say("settling for 15 s")
time.sleep(15)
if MODE == "shot":
    for path in shoot(VM):
        say(f"shot {path}")
    print(diagnostics(), flush=True)
else:
    serve()
