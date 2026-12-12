# BrightFalls desktop config (Hyprland session)

Nix pins the packages and owns the desktop's config files: `~/.config/quickshell`,
`~/.config/hypr` and `~/.config/desk` are read-only links to this
directory's `user/` in the store. A change is made in a checkout, checked
by the flake checks, and put live by a deploy. This file says what each piece is and how
it works; how to work on it (process and safety rules) is in
[AGENTS.md](AGENTS.md).

## Contents

- [The session](#the-session)
- [Two layers](#two-layers)
- [Per-host data](#per-host-data) (the `custom.desk` options, `host.json`,
  `host.lua`)
- [Activation](#activation)
- [Deploying a change](#deploying-a-change)
- [Quickshell](#quickshell): [Launcher](#launcher), [Bar](#bar),
  [Notifications](#notifications), [OSD](#osd), [Cheat sheet](#cheat-sheet),
  [Session menu](#session-menu), [Polkit dialog](#polkit-dialog),
  [Network panel](#network-panel), [Audio panel](#audio-panel),
  [Calendar panel](#calendar-panel), [Calendar big view](#calendar-big-view),
  [Calendar reminders](#calendar-reminders),
  [System panel](#system-panel), [Bluetooth panel](#bluetooth-panel),
  [Office panel](#office-panel), [Fleet panel](#fleet-panel),
  [Tailscale panel](#tailscale-panel), [Token panel](#token-panel),
  [Weather panel](#weather-panel), [Power panel](#power-panel),
  [Recording panel](#recording-panel), [Tray menu](#tray-menu)
- [Wallpaper](#wallpaper)
- [Lock screen](#lock-screen)
- [Login screen](#login-screen)
- [Game mode](#game-mode) (following Feral GameMode, through `desk-gamemode`)
- [Recording](#recording) (the replay buffer: gpu-screen-recorder through
  `desk-replay`, and the portal's share picker)
- [single-monitor](#single-monitor)
- [maicord](#maicord) (its mute and deafen on Super+Ctrl+M and Super+Ctrl+D)
- [Calendar events](#calendar-events) (the sync behind the calendar)
- [Office: desk-mqtt](#office-desk-mqtt) (the helper behind the office panel)
- [Fleet: desk-fleet](#fleet-desk-fleet) (the helper behind the fleet panel)
- [Tokens: desk-tokens](#tokens-desk-tokens) (the helper behind the token
  panel)
- [Weather: desk-weather](#weather-desk-weather) (the helper behind the
  weather panel, and its secret)
- [Power: desk-power](#power-desk-power) (the helper behind the power
  panel)
- [Tailscale: status and mesh hosts](#tailscale-status-and-mesh-hosts) (the
  decisions behind the Tailscale panel)
- [desk-vm](#desk-vm) (a desk host's desk in a headless VM, on fake data)
- [Tests](#tests)

## The session

greetd starts the session on VT 1 with `uwsm start -e -D Hyprland
hyprland.desktop`, the command of `hyprland-uwsm.desktop` (`modules/nixos/desk.nix`).
The first login of each boot is automatic, with no password. After a
logout, or if the
session ends, the login screen asks for the password on VT 1 and starts the
same session ([Login screen](#login-screen); tuigreet if the login screen
cannot run). The plain `hyprland.desktop` stays installed for `uwsm start`,
with `NoDisplay` so no session chooser offers it
(`modules/nixos/desk.nix`). `~/.config/uwsm/env-hyprland` is a read-only Nix-managed
file that sets `AQ_DRM_DEVICES` from `custom.desk.drmDevices` when a host
gives it (BrightFalls: the udev links `/dev/dri/dgpu` and `/dev/dri/igpu`),
and sets `XCURSOR_THEME` and `XCURSOR_SIZE` from
`home.pointerCursor` (`desktop.nix`): UWSM sources only
`/etc/profile` and `~/.profile`, so Home Manager's session variables never
reach the session.

There is no other desktop. The services the session's apps rely on are
declared in `modules/nixos/desk.nix`: gnome-keyring (secret service)
and gcr-ssh-agent (`SSH_AUTH_SOCK=$XDG_RUNTIME_DIR/gcr/ssh`), gvfs, udisks2,
upower, dconf, the portals (`hyprland` first, `gtk` for the file chooser
and settings, `gnome-keyring` for secrets), and the apps that stay:
Nautilus, Loupe, Papers, File Roller, Seahorse. GTK and Qt look, the
cursor (Dracula, XCursor only, 24 px), the dark
colour scheme and the default apps (`mimeapps.list`, a read-only link) are
in `desktop.nix`, on every desk host.

- Workspaces 1 to 5 belong to DP-1 and 6 to 10 to DP-2 on BrightFalls
  (`custom.desk.monitors`, see [Per-host data](#per-host-data): the workspace
  rules in `host.lua`, and the bar's `workspaceMonitors` from `host.json`); Super+1 … Super+0
  focus them, Super+Shift+1 … 0 move a window there. A config reload does not
  move existing workspaces; a login or a monitor reconnect does.
- Game mode (`custom.desk.gaming`, BrightFalls only): no animations or
  blur while Feral GameMode has a session (a game started with
  `gamemoderun`); see [Game mode](#game-mode). There is no bind for it.
  Monitors and workspaces stay as they are.
- Games (`steam_app_<id>` or `*.exe` classes, `hypr/rules.lua`, with
  `custom.desk.gaming`) go real
  fullscreen on DP-1 with tearing allowed, the game content type and the
  pointer confined. Direct scanout is off for every window for now
  (`hypr/looknfeel.lua`): with tearing it froze DP-1 in two games.
- `defaults/hypr/rescue.lua` keeps Super+Return (terminal), Super+Shift+R
  (reload), Super+Shift+Escape (exit, `uwsm stop`) and the host's
  `custom.desk.rescueBindings` (BrightFalls: Super+Shift+D, restore the
  monitors, see [single-monitor](#single-monitor)) bound even when
  `bindings.lua` is broken.
- On BrightFalls logind ignores the sleep key and a short press of the power
  key, which opens the session menu instead (`custom.desk.powerKeyMenu`); a
  long press still powers off.

## Two layers

| Directory | Installed at | How |
|-----------|--------------|-----|
| `defaults/` | `~/.local/share/desk/` | Read-only links into the store, one per file (`xdg.dataFile`). Holds what a broken file under `user/` must not be able to take down: `hypr/rescue.lua` (terminal, reload, exit and the host's rescue binds) and `hypr/theme.lua` (reads the palette, with built-in fallbacks). The generated `hypr/host.lua` sits beside them ([Per-host data](#per-host-data)). `hypr-config`, the check that runs the Lua through Hyprland, is not in CI (see [Tests](#tests)), so a deployed `bindings.lua` can fail at run time. |
| `user/` | `~/.config/` | One read-only link per directory (`xdg.configFile`): `~/.config/quickshell`, `~/.config/hypr` and `~/.config/desk` each point at that directory in the store. Add a file here and it is installed, with no list to update in `default.nix`; remove one and it is gone after the next switch. Nothing else can be put in those three directories. |

`user/hypr/hyprland.lua` loads each user file with `require`, which Hyprland
isolates: an error in one file shows in `hyprctl configerrors` and the rest
still load. It loads `~/.local/share/desk/hypr/rescue.lua` last by absolute
path, inside `pcall`, so the user files still load if that directory is
missing.

`user/desk/theme.json` is the palette (colours and fonts), read by both
Hyprland (through `hypr/theme.lua`) and Quickshell (`quickshell/Theme.qml`).
Each falls back to built-in Dracula values for a missing file, a bad value or
a missing key. A colour must be `#` plus exactly six hex digits (QML and
Hyprland read an alpha digit pair differently); a font must not be blank.

Nix also generates read-only data the shell shows, under
`~/.local/share/desk/` (`modules/nixos/desk.nix`, `calendar.nix` and
`default.nix`): `network/`, `audio/`, `system/` and `bluetooth/locked.json`
(values set in Nix, shown greyed with a `nix` tag), `calendar/source.json`
and `tailscale/hosts.json` (see [Tailscale: status and mesh
hosts](#tailscale-status-and-mesh-hosts)), and the per-host `host.json` and
`hypr/host.lua` below.

## Per-host data

`user/` and `defaults/` are the same on every host. What differs comes from
the host's `custom.desk` options (Home Manager, `default.nix`; the system
side's in `modules/nixos/desk.nix`) through two generated read-only files, so
the trees stay one link each and no Lua or QML tests a host name:

| Option | What it sets | BrightFalls | NightSprings-NixOS |
|--------|--------------|-------------|--------------------|
| `monitors` | Monitor rules in order (`output`: a connector, `desc:…` or `""` for the rest; `mode`, `position`, `scale`, `disabled`, `extra` keys such as `cm`), each monitor's `workspaces` (the first its default), its `wallpaper` matched by `description` (or `output`). Also the bar's workspaces per monitor | DP-1, DP-2, HDMI-A-1 off, the catch-all; 1–5 and 6–10; `left.png`, `right.png` | eDP-1 (preferred mode, scale 2, `cm = "srgb"`), the ASUS and the Dell by `desc:`, the catch-all with `cm = "srgb"`; 1–5 and 6–10; `left.png` (eDP-1 and the ASUS), `right.png` |
| `backlight` | The built-in panel's backlight, by its name under `/sys/class/backlight`: XF86MonBrightnessUp and XF86MonBrightnessDown (F2 and F1 on the MacBook) set it 5 % up and down with `brightnessctl -d <name>` (installed with it), held keys repeating, also while locked, on one cheat-sheet row in "Audio and media"; the [OSD](#osd) shows its level when it changes. The user needs write access to it (NightSprings-NixOS: brightnessctl's udev rule, `services.udev.packages` in `hosts/NightSprings-NixOS/desktop.nix`) or a logind session brightnessctl can reach. null: no brightness binds, no brightness OSD | null | `apple-panel-bl` |
| `kvm.hub`, `monitors.*.kvm` | The USB hub (vendor, product, port) of the KVM switch the monitors marked `kvm` come through: off in Hyprland while it is gone ([KVM switch](#kvm-switch)); the system side's udev rule. null: nothing of this runs | null | the Genesys `05e3:0610` at `5-1`; the ASUS and the Dell |
| `internalOutput` | The built-in panel's connector: on while no other monitor is on, off while one is ([Built-in panel](#built-in-panel)); its `monitors` entry gives its mode. null: nothing of this runs | null | `eDP-1` |
| `lidSwitch` | The lid's switch, by its name in `hyprctl devices` (`switches`): while the lid is closed the built-in panel stays off, with or without another monitor on ([Built-in panel](#built-in-panel)). Needs `internalOutput`. null: the lid is not read | null | `Apple SMC power/lid events` |
| `lidLock` | The AC supply's sysfs `online` file: on battery (the file does not read `1`, missing or unreadable included), closing the lid starts the [lock screen](#lock-screen), and so does unplugging the AC with the lid closed ([Built-in panel](#built-in-panel), "Lock on the lid"). Needs `lidSwitch` and `power.enable`. null: the lid never locks | null | `/sys/class/power_supply/macsmc-ac/online` |
| `panels.{audio,calendar,office,recording,system,weather}` | Each optional panel: its component in `shell.qml`, its bar item, its binds, its helpers and units (calendar: `calendar.nix`; office: `desk-mqtt`; weather: `desk-weather`; audio: `audio-output-cycle` and Super+Shift+O; recording: `desk-replay` and its service, the portal's share picker and its drop-in, `recording/locked.json`, Super+R, Super+Ctrl+R and Super+Alt+S, and it needs the system's `programs.gpu-screen-recorder.enable`). Off by default; an off panel starts no helper | all on | audio, calendar, recording, system, weather |
| `recording.directory` | The folder the [replay buffer](#recording) saves replays to, which the [Recording panel](#recording-panel)'s O opens (default `~/Videos/Recordings`; an absolute path with no spaces or `%`), created when missing by tmpfiles (Home Manager's user rule in or under the home directory, `modules/nixos/desk.nix`'s system rule elsewhere); used only with `panels.recording`. The buffer's other settings are the panel's, not Nix's | `/games/Recordings` | default |
| `power.{enable,low,critical,efficientRefresh,sysfsCapacity,presets}` | The battery item and the [Power panel](#power-panel) (Super+P) through `desk-power`; `low` and `critical` (default 20 and 10) the percents at or under which the battery shows low and critical on battery; `efficientRefresh` the rate `desk-power` gives `internalOutput` in Efficient on battery (null: none); `sysfsCapacity` shows the battery driver's own `capacity` instead of UPower's percent ([Power: desk-power](#power-desk-power)); `presets` the power-profiles profiles the panel offers as presets (default all three). Off: nothing of this is generated or run | off | on, 20 and 10, 60 Hz, on, `power-saver` and `balanced` |
| `gaming` | Steam (Super+Shift+S), the games window rule, and [Game mode](#game-mode) while Feral GameMode has a session (the `desk-gamemode` user service) | on | off |
| `powerKeyMenu` | XF86PowerOff opens the session menu (the host's logind must ignore a short press) | on | off (logind powers off) |
| `screenshotKeys` | Super+Ctrl+3, 4, 5 and 6 beside Shift+Print, Print, Super+Print and Super+Shift+Print: screenshot the monitor, a region, edit a region and edit the monitor in Satty, each on its Print key's cheat-sheet row. The Print binds stay on every host | off | on (no Print key on the MacBook or the ALT keyboard) |
| `naturalScroll` | Natural (macOS-style) scrolling on touchpads (`input.touchpad.natural_scroll`): the content follows the fingers. Mice keep `input.natural_scroll` at Hyprland's default, off | off | on (the built-in trackpad) |
| `maicord` | Super+Ctrl+M and Super+Ctrl+D toggle maicord's own mute and deafen through its tray menu (`desk-maicord`, installed with it), on one cheat-sheet row in "Audio and media"; not while locked ([maicord](#maicord)). Does not install maicord; off by default | on | off |
| `rescueBindings` | Lua run at the end of `rescue.lua` with its `rescue()` helper | Super+Shift+D | none |
| `drmDevices` | `AQ_DRM_DEVICES`, or nothing when null | `/dev/dri/dgpu`, `/dev/dri/igpu` | null |
| `secrets.*` | agenix secret names: `officeMqtt` (no default), `weather` (`shared/weather`), `caldavUrl`, `caldavUser`, `caldavPassword` (`shared/caldav-*`); a path is read only while its panel is on | `officeMqtt = "brightfalls/office-mqtt"` | the defaults |
| `fleet.repo` | The fleet panel's GitHub repository; defaults to the first comin remote when comin is on | the default | the default |
| `system.*` | The hardware the System panel reads and draws ([System panel](#system-panel), "Per-host description") | the UM890 Pro and DEG1: k10temp, an amdgpu card and APU, two memory modules, the NVMe, `/`, `/home`, `/games` | the MacBook Pro 16: SMC sensors by label, three CPU clusters, the Apple GPU, unified memory, the NVMe, `/`, `/home`, two fans, system power, AC, the lid |
| NixOS `user`, `audio.output`, `audio.input` | The desk user (greetd's first login, the `locked.json` files, and the Home Manager `custom.desk.enable`, on by default with the NixOS one); the DAC and microphone (node name and label) whose WirePlumber rules the audio panel's "Set in Nix" rows report | the defaults: `custom.host.user`; the Modi, the Blue (`audio.dock.enable`) | the defaults |
| NixOS `audio.dock.enable`, `audio.dock.surround` | The dock's Modi 2 and Blue microphone rules, and the two HRIR surround sinks on the Modi (`modules/nixos/desk-audio/`, [Audio panel](#audio-panel)) | both | `enable` only |

BrightFalls sets them in `hosts/BrightFalls/users/matteo/desk.nix` and
`hosts/BrightFalls/desktop-hyprland.nix` (`audio.dock` in
`hosts/BrightFalls/audio/default.nix`), NightSprings-NixOS in
`hosts/NightSprings-NixOS/users/matteo/desk.nix`,
`hosts/NightSprings-NixOS/desktop.nix` and `hosts/NightSprings-NixOS/audio.nix`.
The ASUS's and the Dell's fields that do not depend on the host (mode,
position, scale, workspaces, description, wallpaper) are in
`lib/desk-monitors.nix`; each host adds `output` and, on NightSprings-NixOS,
`kvm`. With `audio.dock.enable`, `audio.output` and `audio.input` default to
the dock's Modi and Blue (`modules/nixos/desk-audio/`).

- **`~/.local/share/desk/hypr/host.lua`** returns a table: `panels`,
  `gaming`, `powerKeyMenu`, `internal` (only with `internalOutput` set),
  `lid` (the switch's name, only with `lidSwitch` set),
  `lidLock` (the AC `online` file's path, only with `lidLock` set),
  `kvm` (the `kvm` monitors' outputs, only with `kvm.hub` set),
  `backlight` (the device name, only with `backlight` set),
  `power = true` (only with `power.enable`),
  `screenshotKeys = true` (only when set),
  `naturalScroll = true` (only when set),
  `maicord = true` (only when set),
  `monitors()` (the `hl.monitor` and
  `hl.workspace_rule` calls) and `rescue(rescue)`. `monitors.lua`,
  `bindings.lua`, `rules.lua`, `input.lua` and `rescue.lua` each load it by absolute path
  inside `pcall`, as `theme.lua` is loaded. Missing, or failing to run (which
  Hyprland's `require` turns into an empty table and a config error): every
  monitor at its preferred mode, the binds every host has plus rescue's, no
  optional panel's binds, no gaming bind or rule, no Super+Ctrl+digit
  screenshot bind, no brightness bind, no maicord bind, traditional scrolling on touchpads. Hyprland reads it at its next reload, never on its own.
- **`~/.local/share/desk/host.json`** is read by `quickshell/Host.qml`
  (singleton): `panels`, `workspaceMonitors` (keyed by each monitor's
  `output`: a connector name or `desc:…`), `internalOutput` (only when set),
  `lidLock: true` (only with `lidLock` set),
  `backlight` (only when set), `weatherConfig` (the weather secret's path, null while
  the panel is off), `power` (`{ low, critical, efficientRefresh }`, and
  `sysfsCapacity: true` with `power.sysfsCapacity`, `presets` only when
  `power.presets` is not all three; only with `power.enable`),
  `recording` (`{ directory }`, only with `panels.recording`). Missing or unparsable: every optional panel off, no
  workspace bound. A switch that changes it
  reloads the shell, as one that changes `quickshell/` does. `shell.qml`
  wraps each optional panel's components in a `LazyLoader` with
  `active: Host.shows(…)`; the bar hides their items; `OfficeShared` and
  `WeatherShared` run their helper only while their panel is on. `system`
  is the System panel's description (`{}` when missing).
- The bar finds a monitor's own workspaces in `workspaceMonitors`
  (`common/workspaces.js`): by its connector name first, else by a `desc:`
  key whose text starts the monitor's description (Hyprland's `make model
  serial`, the same prefix match as Hyprland's rules). The built-in panel
  shows every workspace in the map. Each bar also shows any other workspace
  that exists on its monitor.
- The `host-files` check compares BrightFalls' generated `host.lua`,
  `host.json`, hyprpaper config and the tmpfiles line that creates its
  replays folder (and the line with that folder moved under home) with
  frozen copies in
  `tests/host-files/brightfalls/`, and NightSprings-NixOS' `host.lua` and
  `host.json` with `tests/host-files/nightsprings-nixos/`.

### Built-in panel

With `internalOutput` set (NightSprings-NixOS: eDP-1), `monitors.lua` runs
`hypr/internal.lua` after the host's rules. Its `follow()` reads Hyprland's
monitors (`hl.get_monitors({ all = true })`) when the config runs, and
again on every `monitor.added` and `monitor.removed` (`hl.on`, Hyprland
0.57's Lua events): the panel is on when no other monitor is on, and off
when one is. Hyprland's own stand-in output, `FALLBACK`, does not count. It
changes only the `disabled` key of the panel's rule (`hl.monitor` with the
same `output` keeps the rule's other keys), and only when the answer
changes; Hyprland applies the rule at its next frame. No process runs for
it.

- **The lid** (with `lidSwitch` set; NightSprings-NixOS: `Apple SMC
  power/lid events`): while it is closed the panel is off, whatever else is
  on. With no external on, Hyprland then has no monitor and runs on
  `FALLBACK`, which holds the workspaces; the session keeps running. Its
  state is read from logind's `LidClosed` (`busctl get-property`) each time
  the config runs, at login and at every reload (no answer: open), and then
  followed through two binds Hyprland runs for the switch,
  `switch:on:<name>` (closed) and `switch:off:<name>` (open), each with
  `locked`, `ignore_mods` and `dont_inhibit`, so they also fire under the
  lock screen, with keys held and while a window inhibits shortcuts (read
  in Hyprland 0.57's `keybinds/Manager.cpp`, `canInvokeNow`). They have no
  description, so the cheat sheet does not list them. When the lid closes
  over the panel with no external on, the panel's workspace from 1 to 10 is
  kept, and the panel comes back on it when the lid opens (not across a
  reload, which forgets it: then 1). Opening the lid with an external on
  changes nothing.
- **Lock on the lid** (with `lidLock` set; NightSprings-NixOS:
  `/sys/class/power_supply/macsmc-ac/online`, the AC supply the host's power
  rules follow). Battery and lid closed means away, docked or not:
  - The `switch:on` bind reads the `online` file (`io.open`, no process).
    If it does not read `1` (a missing or unreadable file counts as
    battery), it runs the [lock screen](#lock-screen)'s command from
    `hypr/lock.lua`, the one Super+L runs, through `hl.dsp.exec_cmd`, then
    turns the panel off. The lock is not waited for: its client takes the
    session a moment after the panel has gone, which Hyprland 0.57 grants
    with no output on (`SessionLockManager.cpp`, `onNewSessionLock`, read in
    the source). A lock already running makes `systemd-run` refuse the
    second. Hyprland's Lua gets no power events, so the shell does the rest.
  - Unplugging the AC with the lid already closed: `power/PowerShared.qml`
    runs `power.js`'s `unplugged()` on each of `desk-power`'s snapshots,
    true only when `onBattery` goes from false to true between two of them
    (never on the first, so a shell reload or a helper restart on battery
    does not lock). Then, unless the lock is already held, it reads logind's
    `LidClosed` once (the same `busctl` call as `internal.lua`) and calls
    `LockState.lock()` on `b true`.
  - Never: on AC; on opening the lid; plugging in (nothing unlocks); a
    reload or a login with the lid already closed. logind's lid policy is
    the host's and unchanged.

- **At login** the config runs before any output exists, so the panel's
  rule is on (off with the lid closed); it lights, then goes off when an
  external comes up. A login with the lid closed and no external has no
  monitor at all: read in Hyprland 0.57's `state/FallbackState.cpp`,
  `FALLBACK` comes after 2 s and goes again at its first frame (the
  `start` event), so the session runs with no output until the lid opens or
  an external comes (not seen on the machine). **At a reload** the config runs with the monitors there
  are, so the rule is right at once. The handlers and the lid's binds are
  Hyprland's, dropped and set again at every reload.
- **Workspaces** move by Hyprland's own rules (read in Hyprland 0.57's
  `state/workspace/LifecyclePolicy.cpp`, `LifecyclePolicyAdapter.cpp` and
  `PlacementController.cpp`): a monitor turned off or unplugged hands its
  workspaces to the first monitor left, or, with none left, to `FALLBACK`
  until a monitor comes on; a monitor that comes on takes back the
  workspaces its workspace rules bind to it (by `desc:` on
  NightSprings-NixOS). An empty workspace is destroyed when its monitor
  goes, and a monitor with none opens the lowest free id no rule binds to
  another monitor: left to Hyprland, the panel took over on a new workspace
  12 (`FALLBACK` held 11). So `internal.lua` picks two workspaces itself
  (`hl.dispatch`):
  - **taking over**, when `FALLBACK` leaves: the last workspace from 1 to 10
    switched to on an external (`workspace.active`), or the one the panel
    showed when the lid closed over it, or 1, recreated on the panel if it
    was destroyed;
  - **handing back**, when an external comes on: `name:<internalOutput>`, a
    workspace no rule binds, if the panel showed one from 1 to 10.
    Otherwise Hyprland plugs the gap the returning workspace leaves on the
    panel with another bound one, which the external's rule then takes
    with the focus, and the ASUS shows 2 instead of 1.

  Not at login: a docked login leaves the panel's own workspace (11) as
  Hyprland picks it, since a switch there would start the same gap
  plugging.
- **The bar** shows all ten workspaces on the panel while it is on.
- Checks: `hypr-internal` (the decisions against a model of Hyprland's
  events), `hypr-config` (Hyprland accepts NightSprings-NixOS' `host.lua`),
  `power-panel` (`unplugged()`).

### KVM switch

With `kvm.hub` set (NightSprings-NixOS: the ASUS and the Dell, through a
KVM switch whose USB hub is a Genesys `05e3:0610` at port `5-1`), the
monitors marked `kvm` are turned off in Hyprland while that hub is gone.
The switch does not always drop their hot-plug signal when it switches
away: DRM then keeps them connected, Hyprland keeps them on, dark, and the
[built-in panel](#built-in-panel) stays off. The hub always goes. Writing
`off` to the connector's DRM `status` does not help (aquamarine scans again
and keeps the output); turning the output off by its rule does. A
workaround for the switch, not an upstream bug.

- **The trigger.** The system side (`modules/nixos/desk.nix`) adds a udev
  rule for the hub by port, vendor and product (the hubs behind it are on
  other ports): it tags it for systemd and sets
  `SYSTEMD_USER_WANTS=desk-kvm@.service`. Every running user manager then
  has the hub as a device unit and starts `desk-kvm@<its sysfs path>` when it
  appears. Not when the manager starts with the hub already there: it queues
  that start, and then starts its default target as an isolate, which stops
  every unit outside that target that is active or has a job, and so
  cancels it (systemd 262,
  `do_queue_default_job`, `transaction_add_isolate_jobs`); `start` below
  covers it. A device's wants act only when it appears; the unit's `BindsTo` its device
  stops it when the hub goes, and the stop runs `desk-kvm away`. `Type=exec`
  with `RemainAfterExit`, so a hub gone while `back` still waits runs the
  stop too (systemd skips `ExecStop` for a unit still starting).
- **`desk-kvm`** (`desk-kvm.sh`, not on PATH) calls `hypr/kvm.lua`'s global
  `desk_kvm` over `hyprctl eval` and only waits and checks the hub
  (`/sys/bus/usb/devices/<port>`):
  - `away` (the unit's stop): with the hub gone, `away()`; with it there
    (a stop at logout or a restart), nothing;
  - `back` (the unit's start): 12 s, then with the hub still there `back()`,
    3 s, `off()`, 1 s, `on()`. 12 s so a switch back for a few seconds
    lights nothing: once, one of 10 s lit the monitors, and taking them
    away again was followed by a DPTX link fault on the Dell's port, no
    hot-plug at the next return, and Hyprland hanging in that `back()` (see
    [Held hot-plug](#held-hot-plug)). A hub gone in the wait stops the unit,
    which kills the waiting `back` after its `away`; the monitors stay off;
  - `back` waits another 12 s if `away()` ran less than 12 s before (the
    mtime of `desk-kvm-away`);
  - after a `back` that ran `on()` with the hub there,
    `$XDG_RUNTIME_DIR/desk-kvm-on` exists, until the next `back`, `start`
    or `away` begins: the monitors are meant to be on and desk-kvm is done
    with them (read by the held hot-plug recovery);
  - `start` (`desk-kvm-start.service`, with the graphical session): with
    the hub there, restarts its `desk-kvm@` (named by `systemd-escape
    --path` on the hub's `/sys/devices` path, as systemd names it), whose
    `back` does the rest, so the instance runs and its stop runs `away`
    when the hub goes; a restart, so an instance left from an earlier
    session runs `back` too. Without the hub, 7 s, then the same if it is
    there by then, else `away()`. A hub there or gone at login has no event
    of its own.

  When the running Hyprland has no `desk_kvm` (its config was loaded
  before a switch brought `kvm.lua`; see [Activation](#activation)), it
  runs `hyprctl reload` once, logs `hyprctl configerrors` if any (the next
  `hyprctl eval` empties that list), and calls the function again; reload
  runs the whole config before it answers. If `desk_kvm` is still missing
  it logs so and exits 1, which fails the unit; otherwise, with or without
  Hyprland, it exits 0. What it did is in `journalctl --user -u 'desk-kvm*'`.
- **`hypr/kvm.lua`** (loaded by `monitors.lua` after the host's rules, with
  host.lua's `kvm`): `away()` writes `$XDG_RUNTIME_DIR/desk-kvm-away` and
  sets each monitor's rule `disabled`, `back()` removes the file and
  enables them; `off()` turns off the monitors that are dark (Hyprland lists
  one, DRM's `status` is `connected`, and Hyprland has it off or DRM's
  `enabled` says it has no CRTC) and `on()` turns those on again, once; not
  while away. Each change shows a two-second Hyprland notification, which
  makes every monitor on render (`NotificationOverlay.cpp`), so the rule
  applies at once. The rules go by the marked monitors' `output`
  (`desc:` on NightSprings-NixOS), so the rest of each rule (mode,
  position) stays, and the panel's and the workspace rules are
  untouched: the [built-in panel](#built-in-panel) takes over and hands
  back as on an unplug.
- **A reload** drops the rules set by eval and runs the config again: while
  the file exists, `kvm.lua` sets the monitors off again. `back()` removes
  it; the runtime directory goes when the user's last session ends.
- **At the session's start** with the hub gone, the monitors are turned off
  as on its leaving: they are taken to come only through the switch, so a
  monitor marked `kvm` cabled straight to the Mac stays off until the hub is
  back.
- **No EDID.** A monitor DRM connects while the switch is away, holding
  its hot-plug (a session started then), can come with no EDID: Hyprland
  gives it no description, so no `desc:` rule matches it, neither its
  monitor rule nor the workspaces bound to it (they open on 11 and up).
  aquamarine reads the EDID only when DRM connects a connector. While away
  (`away()`, a load with the state file, a monitor added then), `kvm.lua`
  also turns off every output with no description by its connector name
  (`DP-1`), Hyprland's `FALLBACK` aside. `back()` turns those on again
  before the `desc:` rules, so a monitor DRM has connected again since, with
  its EDID, goes by its `desc:` rules and takes its workspaces back. One
  still without EDID comes on with Hyprland's defaults (preferred mode, auto
  position and scale), on workspaces from 11 up, until DRM connects it again
  or Hyprland restarts.
- **Not proven**: whether a toggle lights a monitor the display controller
  left dark (the boot case: the ASUS asserting hot-plug with no
  `dcp_poweron`), and whether DRM's `enabled` tells that case.
- Checks: `hypr-internal` (kvm.lua with the model), `desk-kvm` (the script
  against fakes).

### Held hot-plug

With `kvm.typecReprobe` (NightSprings-NixOS), a root helper brings back a
USB-C monitor that DRM reports `disconnected` while its Type-C port
controller has DP connected and HPD high, however it went dark. Seen on the
Dell: switched away, the KVM held HPD high, the display firmware hit DPTX
`DEVICE_BUSY_TIMEOUT` and dropped the sink 9 s later; switched back, it
stayed dark for hours until its controller was rebound. With kernel
`9125b31`:

- drm/apple relinks a dropped sink that still asserts HPD only within 10 s
  of link-up (`dcp-relink.h:72-84`, `DCP_RELINK_LINKUP_MS`); a later drop is
  handled as an unplug;
- tipd reports DP state only on an interrupt, when the controller's data
  status changes, and the display route ignores a state equal to the one it
  last applied (`dcp-fabric.c:1870`), so an HPD that stays high never
  reconnects;
- unbinding the controller (`/sys/bus/i2c/drivers/tps6598x/unbind`) puts
  its mux in SAFE; binding it attaches the port again with its current
  state, which the route takes as new.

A workaround until drm/apple reconnects such a port; `WAIT-FOR closed` in
`desk-typec-reprobe.sh` and `modules/nixos/desk.nix`.

- **Never while the KVM is away.** DP and HPD high with the connector
  disconnected is also the state of a monitor the switch has taken to the
  other machine while holding HPD; a rebind would attach this Mac to the
  switch again, which may switch it back. So every pass first checks that the
  switch is here: `kvm.hub`'s vendor and product at its port
  (`/sys/bus/usb/devices/<port>`, passed to both units as
  `DESK_TYPEC_HUB`) and no `/run/user/<uid>/desk-kvm-away` for the desk user
  (`DESK_TYPEC_USER`; `hypr/kvm.lua`'s `away()` writes it). Otherwise it
  reads no port and does nothing, and checks again before a rebind. Without
  either value, or with the user unknown, nothing is rebound; the option
  asserts `kvm.hub` is set.
- **`desk-typec-reprobe`** (`desk-typec-reprobe.sh`, root, not on PATH)
  maps each controller to its connector from the device tree, as drm/apple
  numbers them: each display pipeline's `typec-routes` in order, the route's
  endpoint to a `connector` node under a `tps6598x` controller, one
  `cardN-DP-<i+1>` per port. Every pipeline must give the same list, the
  card must have exactly that many DP connectors, and a connected
  connector's port must have a Type-C partner; otherwise nothing is done.
  On NightSprings-NixOS: `0-0038` DP-1, `0-003f` DP-2, `0-003b` DP-3;
  `0-003a` (MagSafe) has no display route. With the switch here, it rebinds
  a controller only when its connector is `disconnected`, its port has a
  partner, its own power
  supply reads `online` 0 (never the port the Mac charges from; skipped if
  unreadable), no USB device sits behind the USB controller its connector is
  wired to (the KVM's hub is on `0-003b`; skipped if the wiring can't be
  told), data status (debugfs `usb/tipd/<dev>/regs`, register `0x5f`) has
  bit 8 and bit 15 set and still does 3 s later, and it was not rebound in
  the last 2 minutes (`/run/desk-typec-reprobe/<dev>`). Then: unbind, 2 s,
  bind, and up to 10 s for the connector to connect. Every decision is in
  the journal: `journalctl -u 'desk-typec-*'`.
- **Connected with no CRTC or no EDID.** The watch also rebinds a
  controller whose connector stays `connected` while DRM's `enabled` reads
  `disabled`, or its `edid` is empty (Hyprland's monitor then has no
  description): once, a switch back brought no hot-plug and left DP-1 and
  DP-2 with no CRTC with HPD high, and with the switch away and HPD held
  they have been seen with no EDID, which only a reconnect brings back. No
  CRTC is also an output turned off on purpose or mid-modeset, so beyond the
  guards above (no 3 s re-check) it needs, at 4 passes in a row (15 s or
  more): the desk user's `desk-kvm-on` (desk-kvm done with a switch back, no
  away since), and exactly one running Hyprland for that user (its instance
  directory's `hyprland.lock` names a live Hyprland) that answers `hyprctl -j
  monitors all` within 2 s, run as the user with `setpriv`, listing the
  monitor enabled with DPMS on. Never while Hyprland's IPC doesn't answer: a
  rebind brings a hot-plug and a connector scan, and in that one case
  Hyprland hung in a scan (Hyprland 0.57.1, not fixed here). After the
  bind it waits up to 10 s for the connector to be connected with a CRTC and
  an EDID. The one-pass service never acts on it. **Not proven on
  hardware.**
- **Triggers.** `desk-typec-reprobe.service` (one pass, every port's state
  logged) is started by `desk-kvm` between `back()` and `off()`, at a switch
  back, also the one the session's start runs (`DESK_KVM_REPROBE` in
  `desk-kvm@`).
  `desk-typec-watch.service` runs a pass every 5 s and logs a port's state
  when it changes; without a mapping (DRM not up yet) it exits 1 and
  systemd tries again a minute later. There is no unlock trigger: the
  shell's only unlock hook is `Lockscreen.qml`'s release watch, shared with
  every desk host; the 5 s check covers an unlock.
- **Privilege.** A polkit rule lets the desk user run exactly `systemctl
  start desk-typec-reprobe.service`: no other verb or unit, and the unit
  takes no arguments. A systemd unit rather than sudo: its environment and
  command line are the unit's, so the user can't point it at other paths.
- **Cost.** A pass reads the hub's sysfs ids and the away file; while the
  switch is away, nothing more. Otherwise it reads each DP connector's DRM
  `status` (cached, no hardware). Only for a disconnected connector whose port has a partner
  does it read further: the power supply's `online` (cached in the driver),
  the USB tree, then one I2C block read of 5 bytes for data status, under
  the driver's lock. With every monitor lit, or no cable in, no I2C at all;
  with the switch here, a cable in and its monitor dark, one read per 5 s for
  that port.
- **A rebind's cost.** The port's USB and alt mode drop for about 3 s, and
  the driver re-registers the Type-C port; a bind that fails leaves the
  port without a driver until `echo <dev> > …/bind` or a reboot (logged).
- **Off fast:** `sudo systemctl mask --runtime --now desk-typec-watch.service
  desk-typec-reprobe.service` (until reboot; desk-kvm logs the masked unit
  and goes on). For good: `kvm.typecReprobe = false`.
- Check: `desk-typec-reprobe` (the script against a fake machine).

## Activation

Home Manager puts the three links in place at every activation: at boot
(comin) and on `nixos-rebuild switch`. A real file or directory where a link
goes is moved aside to `<path>.backup` first (`home-manager.backupFileExtension` in
`hosts/BrightFalls/default.nix`); if `<path>.backup` already exists, activation stops before
linking anything and names the path, and the fix is to move that `.backup`
away and switch again. Nothing deletes a `.backup`.

Activation never reloads Hyprland: a reload ends `single-monitor`'s rule
(see [single-monitor](#single-monitor)), and comin can switch in the middle
of a game ([Game mode](#game-mode) survives a reload). After a deploy that
changes `hypr/`, run `hyprctl reload`, then `hyprctl configerrors`. On a host with a [KVM
switch](#kvm-switch), a Hyprland that has not loaded `kvm.lua` is
reloaded by `desk-kvm` at the switch's next event.

It reloads the shell once when a switch changes `quickshell/` or `desk/`.
Before linking, Home Manager compares each new store directory with what
is at `~/.config/<dir>` (`diff -rq`), the link or a real directory in its
place; a difference in either runs that entry's
`onChange`, which sets a flag, and after every link is in place
`home.activation.deskReloadShell` runs `desk-reload ~/.config/quickshell`
(`desk-reload.sh`, not on PATH): `qs ipc --any-display -p
~/.config/quickshell call shell reload`, the `shell` IPC target in
`shell.qml`. It says `desk-reload: quickshell: reloaded` or why not (`not
reloaded: No running instances…` when the shell is not running, as at boot,
which is harmless: it loads the files when it starts), in `journalctl -u
home-manager-matteo`, and never fails activation.

The shell does not reload by itself on a switch: Quickshell watches the
files of the tree it loaded, which are in the store and never change, and
does not notice the link pointing at another tree; it never watches a `.js`
file at all. `Theme.qml`'s watch on `~/.config/desk/theme.json` lands in the
store the same way, which is why `desk/` sets the flag too. While a reload
runs, and until the generation it replaces is gone, the shell refuses IPC
calls ("Not ready to accept queries yet.") and `qs ipc call` still exits 0
(Quickshell 0.3.2 drops the call's result in `IpcClient::connect`). So
`reload()` answers `reloaded`, and `desk-reload` counts only that answer: it
asks again every half second, 20 times at most, and otherwise says `not
reloaded:` with the shell's last words. A switch that changes only `hypr/`
does not reload the shell.

## Deploying a change

1. Change the files under `user/` in a checkout (a worktree of this
   repository).
2. Run the checks that cover it (see [Tests](#tests)): `brightfalls-tests`,
   and `hypr-config` for a change under `hypr/`.
3. Commit. The owner deploys (`nixos-rebuild switch`, or comin).
4. After the switch: `readlink -f ~/.config/quickshell` equals `readlink -f
   ~/.local/state/home-manager/gcroots/current-home/home-files/.config/quickshell`
   (that path changes only when `quickshell/` does, so the comparison, not
   the path alone, tells the new link from an old one). For a change under `quickshell/` or `desk/`,
   `journalctl -u home-manager-matteo` shows `desk-reload: quickshell:
   reloaded`, and `qs log` (or `journalctl --user -u quickshell`) shows
   `Configuration Loaded` and no error; the line and column of a QML error
   are in the `caused by @File.qml[line:col]` line. For a change under
   `hypr/`: Hyprland does not reload on its own (`disable_autoreload` in
   `looknfeel.lua`), so `hyprctl reload`, then `hyprctl configerrors` must
   print nothing. `shell.qml`'s `//@ pragma` lines are read at startup only:
   after changing one, `systemctl --user restart quickshell`.

A deployed change that breaks the desktop is undone by switching back to
the previous generation. Until then, `rescue.lua`'s binds (terminal, reload,
exit, restore monitors; see [The session](#the-session)) work even when
`bindings.lua` fails.

## Quickshell

`user/quickshell/` is the desktop shell, one process run as the `quickshell`
user service (Hyprland session only, `Restart=on-failure`) with `qs`, which
loads `~/.config/quickshell/shell.qml`, through the read-only link (see
[Activation](#activation): it reloads after a switch that changes it, not
on its own). `shell.qml` lists the components,
one line each; a new component is a new file beside it and a line there, and
a component's own parts go in a directory named after it (`import
qs.<dir>`). Its one pragma sets the icon theme (Adwaita); pragmas are read
at startup only, so changing one needs `systemctl --user restart quickshell`.
The service sets no PATH of its own: the commands the shell runs by name
come from the user's profile (`home.packages` in `default.nix`) or the
system's, `gdbus` from `glib.bin` among them.

`Theme.qml` is the palette and fonts every surface shares. Every surface is
drawn the same way: `Theme.background` at 0.96 alpha, a 1 px `Theme.purple`
border, 10 px corners. Layer-shell namespaces are `desk-<name>`. Pieces the
panels share (the measures in `Style.qml`, the panel registry, the card, key
hints, the "Set in Nix" loader and tag) are in `common/`.

The twelve drop-down panels (network, audio, calendar, system, power,
Bluetooth, office, fleet, tailscale, tokens, weather, recording) behave alike: each opens under its bar item on that bar's monitor (or the
focused monitor from a key or IPC), centred on the item and kept 6 px inside
the screen, with the item marked (purple, underlined) while open. Each takes
the keyboard, closes on Esc or a click outside, and opening one closes the
others (`common/Dropdowns.qml`); opening the launcher, the cheat sheet or the
session menu closes them too. Each has an IPC `toggle` (`qs ipc call
<target> toggle`). In the drop-downs and the centred modals a held key acts
once, except typing and the keys that move a selection, a slider or a page,
which repeat (the lock screen is not guarded).

| Component | Open | IPC target |
|-----------|------|------------|
| Launcher | Super+Space, the bar's menu button | `launcher` |
| Cheat sheet | Super+K | `cheatsheet` |
| Session menu | Super+Escape, power key | `session` |
| Network | Super+N, bar network icon | `network` |
| Audio | Super+A, bar audio item | `audio` |
| Calendar | Super+C, bar clock | `calendar` |
| Calendar, big view | Super+Shift+C, F in the calendar panel | `calendarfull` |
| System | Super+Y, bar temperature chip | `system` |
| Power | Super+P, bar battery | `power` |
| Bluetooth | Super+B, bar Bluetooth glyph | `bluetooth` |
| Office | Super+O, bar light bulb and watts | `office` |
| Fleet | Super+G, bar server glyph and count | `fleet` |
| Tailscale | Super+V, bar Tailscale glyph | `tailscale` |
| Tokens | Super+U, bar item (pie and weekly percentage) | `tokens` |
| Weather | Super+H, bar item (condition and temperature) | `weather` |
| Recording | Super+R, bar replay glyph; Super+Ctrl+R outside a gamemode session (on its picker) | `recording` |
| Notifications | Super+comma, Super+Shift+comma, Super+Ctrl+comma | `notifications` |
| Polkit dialog | opens on a request | `polkit` |
| Lock screen | Super+L, session menu | `lockscreen` |
| The shell itself | Home Manager activation after a switch that changes it (`reload`, see [Activation](#activation)) | `shell` |

### Launcher

`Launcher.qml` with `Apps.qml` (the applications it lists and its search);
parts in `launcher/`. A centred box near the top of the focused monitor.

- Apps: name matches rank prefix, then substring, then subsequence; the
  category on the right is the entry's first main category as written in the
  desktop file (`Network`, `AudioVideo`). Entries that `OnlyShowIn` /
  `NotShowIn` keep out of the current desktop (`XDG_CURRENT_DESKTOP`) are
  left out. Apps launch as
  `uwsm app -- <id>.desktop`, each in its own systemd scope.
- A query starting with `=` is a calculator (arithmetic, `^`, `%`, `sqrt abs
  round floor ceil`, `pi e`; its own parser in `launcher/Calc.qml`, no
  interpreter). One starting with `:` searches emoji by name
  (`launcher/Emoji.qml`). The prefix shows as a chip; Backspace on an empty
  query goes back to apps; Enter copies the result or emoji with `wl-copy`.
- `launcher/emoji.txt`, the emoji list, is read on first use. It is
  generated from the pinned `unicode-emoji` package by `gen-emoji.py`
  (beside this README, not installed), whose header has the command.
- Keys: type to filter, Up/Down or Ctrl+P/Ctrl+N, Enter, Esc; a click on a
  row launches it, a click outside closes.

### Bar

`Bar.qml`: a floating rounded strip on every monitor, 6 px from the top,
left and right edges and 34 px tall. Windows start 48 px from the top
(Hyprland's 8 px outer gap under it). Hidden on a monitor while it shows a
fullscreen window.

From left to right: a menu button (opens the launcher); the monitor's
workspaces (its five, plus any other that exists there; click or scroll to
switch); the focused window's title on that monitor; the clock (see
[Calendar panel](#calendar-panel)); then a green gamepad while [Game
mode](#game-mode) is on (`active` in `desk-gamemode`'s state file), the
recording item (on a host with `panels.recording`, see [Recording
panel](#recording-panel)), the tray (left click activates,
right click opens the item's menu, see [Tray menu](#tray-menu)), the
weather item (a triangle while a warning is in force, the condition and the
outdoor temperature, see [Weather panel](#weather-panel)), the token
item (a pie and the weekly plan-limit percentage, see [Token
panel](#token-panel)), the fleet item (a server glyph and the number of hosts that want attention, see
[Fleet panel](#fleet-panel)), the office item (a bulb and the sockets' total, see [Office panel](#office-panel)), the system chip (two temperatures, see
[System panel](#system-panel)), the battery (on a host with
`custom.desk.power`, see [Power panel](#power-panel)), Bluetooth, the Tailscale item (see
[Tailscale panel](#tailscale-panel)), network (a small Wi-Fi mark beside
it while the radio is on and Wi-Fi is not what it shows, see [Network panel](#network-panel)), and audio. The audio item
shows the default output's name; a red dot on it means an input sends no
signal.

#### Bar interactions

Every item with a panel (the clock, recording, weather, tokens, fleet,
office, system, battery, Bluetooth, Tailscale, network, audio) takes the
mouse the same way, by `common/bar.js`:

- **Left click** opens or closes its panel on that bar's monitor, as its
  Super chord does on the focused one.
- **Right click** runs its one quick action, where it has one: Audio mutes;
  Bluetooth turns the adapter on or off (as Super+Ctrl+B); Recording runs
  `desk-replay toggle` (as Super+Ctrl+R, so with the buffer off and no game
  it opens the panel on its target picker); Office turns the light on or
  off, or, when it cannot (no light, a lock, no helper), opens the panel with
  the reason. The others do nothing.
- **Middle click** does nothing. Audio's output cycle is Super+Shift+O only.
- **Wheel**: Audio's volume in 5 % steps (capped at 100 %).
- **Tooltip** (`common/BarTip.qml`): after half a second's rest, under the
  item and kept 6 px inside the monitor, its name, its chord as keycaps and
  a line per button or wheel that acts; never while a panel or tray menu is
  open on that bar. The System chip's tooltip is its temperatures card,
  which ends with `Super+Y panel`.

The menu button, the workspaces, the window title, the gamepad and the tray
keep the behaviour described above and have no tooltip. The cheat sheet's
last group, "Bar", lists these rules.

### Notifications

`Notifications.qml` (parts in `notifications/`) is the session's
notification daemon.

- Cards sit under the bar at the top right of the monitor focused when the
  first one appears, 380 px wide, with a red border when critical. Cards from
  one app stack into a deck that opens into a list while hovered.
- Timeouts: low urgency 5 s, normal 8 s, critical never. A timeout from the
  sender counts, up to 30 s; 0 from the sender means never. The countdown
  stops while the pointer is over the deck.
- A body with line breaks shows up to eight lines, wrapped ones included;
  a body with none shows two.
- Left click runs the default action, else dismisses; right or middle click
  dismisses. Up to three other actions show as buttons.
- There is no history: a dismissed or expired notification is gone.
- Super+comma dismisses the newest, Super+Shift+comma all of them,
  Super+Ctrl+comma toggles do not disturb, under which only critical ones show
  and the rest are dropped (`qs ipc call notifications dismissNewest`,
  `dismissAll`, `toggleDnd`). Do not disturb survives a Quickshell reload, not
  a restart.
- While the screen is locked every card is held (see [Lock screen](#lock-screen)).

**Critical notifications.** Cards with critical urgency (hint `urgency` 2,
from any application) are drawn on their own surface on the Overlay layer
(`desk-notifications-critical`), which Hyprland draws above fullscreen
windows. It takes no keyboard and no input outside the cards, exists only
while a critical card is up, and has no fade (`no_anim` in `hypr/rules.lua`):
any Overlay surface on a game's monitor costs the game direct scanout and
tearing for as long as it exists. Critical cards never time out, so dismiss
them (Super+comma) to give that back. All other cards stay on the Top layer,
hidden under fullscreen.

### OSD

`Osd.qml`: a pill under the bar, centred on the focused monitor, for about a
second after a change: output volume and mute, microphone mute, the default
output changing (its name), the built-in panel's brightness on a host with
`custom.desk.backlight`, Bluetooth turned on or off (or a failure to turn
it on or off, or no adapter). It takes no input and
does not show for the values present at startup. No IPC.

Brightness has the volume's look: a sun glyph (outline, half, full by
thirds) in place of the speaker, the same track and percentage. The
backlight core signals a change with an inotify event on
`/sys/class/backlight/<name>/actual_brightness` (no polling); the OSD then
reads `brightness`, the level last set, against `max_brightness`, because
`actual_brightness` is what the panel shows and can still be the old level,
or partway through a fade, when the event comes. A level shows only when it
differs from the last one read, and not within 1 s of the first read, so
the level at startup and what boot services still set then do not show
(`osd/backlight.js`, node-tested by `osd-brightness`). Any writer counts,
the keys or another program; a level written again unchanged does not
show.

### Cheat sheet

`Cheatsheet.qml` (Super+K, `qs ipc call cheatsheet toggle`): a modal on the
focused monitor with the binds in groups over three columns and a filter.

- It lists what the running Hyprland has bound (`hyprctl -j binds`, read
  when it opens and after each config reload), so a deployed change to the
  binds shows after `hyprctl reload`.
- A bind is on it when it has a description, `"<Group>: <Description>"`: in
  `hypr/bindings.lua` write it with the local `bind(group, keys, description,
  dispatcher, opts)` helper, not bare `hl.bind`. `rescue.lua` has its own
  copy of the helper.
- Groups appear in the order of their first bind; binds with the same
  description share a row (the digit row and the four arrows collapse to one
  keycap); a description with no group goes under "Other".
- After the binds' groups comes a fixed "Bar" group, the bar's mouse rules
  (Left click, Right click, Wheel; `common/bar.js`, [Bar
  interactions](#bar-interactions)), which the filter and the count include.
- Typing filters; Esc clears the filter, then closes.

### Session menu

`SessionMenu.qml` (Super+Escape or the power key, `qs ipc call session
toggle`): a modal on the focused monitor with Lock (the lock screen), Log out
(`uwsm stop`, back to the login screen), Reboot and Shut down. Up/Down and Enter, or the row's letter; Reboot and
Shut down act on a second press (a held key is one press). There is no suspend: the eGPU does not come
back from it.

### Polkit dialog

`Polkit.qml`: the session's polkit authentication agent. Each request is a
modal on the focused monitor with the message, the identity, a password field
and the action id; Enter authenticates, Esc cancels, a wrong password clears
the field and says so, and the field is emptied whenever the dialog hides. Requests queue and show one at a time. `qs ipc call
polkit cancel` cancels the one showing. Quickshell tries to register the
agent once per process, when `Polkit.qml` first loads, and reloads keep that
registration; if another agent held the session then, it takes a Quickshell
restart.

### Network panel

`Network.qml` (parts in `network/`), a 420 px panel under the bar's network
icon: WIRED, then WI-FI, then SET IN NIX.

- Wired devices first: a connected one shows link speed, IPv4 address and
  its last speed test; Enter opens its details (address, gateway, DNS, MAC,
  link speed and duplex, the last run of each provider). Enter never
  disconnects. Addresses come from `nmcli`, the default route from `ip`,
  duplex from sysfs, all read when the panel opens; the rest from
  `Quickshell.Networking`.
- "Set in Nix": greyed rows from `~/.local/share/desk/network/locked.json`
  (Tailscale on, IPv6 off, Wake-on-LAN interfaces, hostname, firewall on,
  Wi-Fi off at every boot; a row only while the setting has that value),
  each naming the repo file that sets it, which Enter shows in the footer.
- Keys: Up/Down move (selection follows the row, not its position, so
  networks coming and going during a scan do not move it), Enter, Esc closes
  details, then the panel; S opens the speed test chooser. The Wi-Fi keys
  are below.

**Wi-Fi.** The section header says `off`, `scanning` or `on` on the right.
With no Wi-Fi device the section is one line, `No Wi-Fi device.`; with the
radio blocked by a hardware switch, `Blocked by a hardware switch.`; with
the radio off, `Radio off. W turns it on.` With the radio on it reads
`Looking for networks…` until a scan answers, then `No networks found.` or
the list. Each row has a signal glyph in four steps, the name (the only
thing cut short), and a line with the security in words (`WPA2 password`,
`open`, `open, encrypted` for OWE, `enterprise: not supported`), the band
(`· 5 GHz`; `· 2.4 / 5 GHz`, low to high, for a name seen on several bands;
the connected row only the band in use) and `· saved` for a network
NetworkManager has a profile for; `connected` in
green or `joining…` in cyan on the right. Connected first, then saved, then
by signal; the order holds still while the password modal is up or a join
runs. Enter on the connected row opens its details (address, gateway, DNS,
MAC, security, band with frequency and channel as `5 GHz · 5180 MHz ·
channel 36`, signal, whether the wired link carries the traffic). A
failed join leaves a red line on its row ending `Enter retries`; a sign-in
page the network wants shows as an orange line on the connected row, only
while Wi-Fi carries the default route.

- **Keys**: W turns the radio on or off; F5 scans again; Enter joins (a
  saved, open or OWE network at once, an unsaved password network through
  the modal) or opens the connected row's details; C disconnects the
  connected network, or joins a saved one; F on a saved network asks
  (`press F again to forget · Esc keeps it`), and a second F forgets it. Esc
  first cancels a join in progress (and forgets the profile of a network
  that was not saved before), then keeps an armed forget, then closes
  Wi-Fi details (which also close on their own when that network stops
  being connected), then does what it does elsewhere in the panel. While a join
  runs every other key says `joining · Esc cancels`. S is unchanged. A join
  that neither connects nor fails within 30 s is reported as `no answer
  after 30 s` and not cancelled: NetworkManager may still finish it.
- **The password** (`network/PasswordModal.qml`): a centred modal on the
  panel's monitor, with the panel hidden behind it, naming the network and
  its security. The field is masked, Tab shows or hides it, Enter joins
  once the text can be a password (8 to 63 bytes, as NetworkManager counts,
  or 64 hex digits for WPA/WPA2; at least one character for WPA3). The field is empty and masked every time
  the modal opens or closes. If NetworkManager answers that it lacks the
  secret or authentication timed out, the modal comes back, empty, with one
  line: `Not joined. The password was wrong, or the network refused it.` It
  cannot say which: NetworkManager reports a wrong password and a refusal
  the same way. Esc closes the modal; after a failed attempt on a network
  that was not saved before, it also forgets the profile NetworkManager made
  for that attempt, so nothing with a wrong password is left behind. A
  network saved before is never forgotten by Esc.
- **Where it goes**: the networks come from `Quickshell.Networking`, turned
  into plain rows (names, signal, security, state) while the panel is open;
  every decision is in `network/wifi.js`, plain JavaScript node runs too
  (the `wifi-panel` check). The password goes from the field straight to
  NetworkManager over D-Bus (`connectWithPsk`), which stores it in its
  connection profile, as for any network it saves. The shell does not keep
  it, log it or write it anywhere, and nothing in this repository holds one.
- **The band**: Quickshell gives no frequency, so the panel reads
  `nmcli -t -f IN-USE,FREQ,SSID device wifi list --rescan no` (what
  NetworkManager already has; it never starts a scan) a second after the
  rows change, which they do as the panel opens and as each scan answers,
  and only while the panel is open with the radio on. 2400–2500 MHz is
  2.4 GHz, 5150–5895 MHz 5 GHz, 5925–7125 MHz 6 GHz; any other frequency, or
  none, shows no band. The channel follows from the frequency by the
  802.11 formulas, and is left out of the details for a frequency that is
  no channel's centre.
- **Scanning** runs only while the panel is open with the radio on (also
  while the modal hides the panel), and stops when the panel closes or the
  radio goes off. Nothing Wi-Fi runs while the panel is closed except the
  bar's reading of module properties.
- **Off at every boot**: the `wifi-radio-off-at-boot` unit
  (`hosts/BrightFalls/networking.nix`) writes `WirelessEnabled=false` into
  NetworkManager's state file before NetworkManager starts, once per boot.
  W turns the radio on for the session; the next boot has it off again. The
  "Wi-Fi off at every boot" row under Set in Nix says so.
- **Bar**: the network item shows the ethernet glyph while wired, the Wi-Fi
  glyph in its four signal steps while only Wi-Fi is connected, or the
  no-network glyph; while the radio is on and Wi-Fi is not the glyph shown,
  a small Wi-Fi mark sits beside it, so a radio left on is visible. Red when
  offline, purple while the panel is open, as before.
- **Not offered**: hidden networks (the module drops access points with no
  name); setting up enterprise (802.1X) networks (the module cannot pass an
  identity, method or certificate; a saved one still joins from its
  profile), WEP (the join call refuses it) and LEAP; opening a sign-in page
  (only the line); hotspot and sharing (not in the module); forgetting a
  saved network that is out of range (the module does not list it, so the
  panel cannot reach it); the link rate (the module gives none; the details
  say so).

**Speed test.** S opens a chooser in place of the list: 1 Cloudflare
(`cfspeedtest`, speed.cloudflare.com), 2 Speedtest.net (the Ookla CLI,
`speedtest`, nearest server; unfree, its licence and GDPR notice accepted on
its command line), 3 All in turn. Each provider row shows its own last
result. The provider used last is preselected (Cloudflare with no history),
so S then Enter repeats the previous test; Up/Down and Enter, or the number,
run a row; Esc returns to the list. Providers (tool, command line, how live
figures and the result are read) are described only in
`network/SpeedTest.qml`.

- A test runs over the connection carrying the default route: latency, then
  download, then upload on two gauges with one shared scale: the interface's
  negotiated link speed, or, when that is unknown, the smallest of 100 Mb/s
  to 10 Gb/s that holds that connection's best stored result; a reading
  above it grows the scale to the next of those that holds it. The line
  under the gauges names the provider.
- Esc during a run kills it, stores nothing and returns to the list; a
  failure shows under empty gauges, Enter retries.
- All in turn adds provider chips above the gauges (current lit, finished
  green) and a table under them (down, up, ping per provider; a failed one
  says "failed" and the next still runs); when all are done the gauges show
  the fastest result and the screen stays until Esc. Esc during it stops the
  current run and keeps the finished ones.
- Latencies differ by provider: Cloudflare's is an HTTP round trip, Ookla's
  an idle ping.
- Each completed run is appended as one JSON line (`at`, `connection`,
  `interface`, `download_mbps`, `upload_mbps`, `ping_ms`, `provider`
  (`cloudflare` or `speedtest`; older lines without it count as Cloudflare),
  `tool`) to `~/.local/state/desk/speedtests.jsonl`, never trimmed. The row
  shows the newest run per NetworkManager connection and its provider.
- Not used: fast.com's `fast-cli`, which rounds rates of 1 Gb/s and over to
  whole Gb/s.

### Audio panel

`Audio.qml` (parts in `audio/`), a 400 px panel under the bar's audio item.
On the bar item, right click mutes and the wheel sets the volume;
Super+Shift+O cycles the output. Nothing runs while it is closed, except the
no-signal check.

- **The stack** (`audio/Stack.qml`): Magni 2 on Modi 2. The Magni is analog
  and never has a state. The Modi's light is cyan while its ALSA device is
  open, white while closed (idle), and the Modi is dashed and dim with no
  Modi sink in PipeWire ("missing"). Beside it the format it is open with
  and chips of what it can take, the current ones lit. Capabilities come
  from `/proc/asound/card<N>/stream0`, the open format from
  `pcm0p/sub0/hw_params` ("closed" when idle); N is the Modi sink's
  `alsa.card` property (`audio/Modi.qml`).
- **The path**: how many programs are playing, "mixed at" the graph rate when
  there are several, the surround filter when it is the default output, then
  the Modi with bits/kHz, or the fallback output in orange.
- **Playing**: one row per playback stream (filter-chain halves left out),
  including paused ones.
  - The tag is the layer it came through: `pulse` (`client.api` =
    `pipewire-pulse` on the node), `alsa` (`client.api` = `alsa` on its
    client, node named `alsa_playback.*`), `jack` (`client.api` = `jack`,
    from the pipewire-jack source; JACK is not installed, so never seen
    here), otherwise `native`.
  - Then its own rate and channels and a verdict: `paused` (no active
    link), `through <filter>` (cyan), `resampled to X` (its rate differs from
    the graph's), `downmixed to stereo`, `volume scaled` (its volume is not
    100%; orange) or `direct` (green).
  - Left/Right change the selected stream's volume in 5% steps, M mutes it,
    Enter opens details: layer, what it sends (rate, sample format,
    channels), what it becomes (with the stream's own `resample.quality`),
    where it goes, volume, and the graph period from `pw-top`. A volume set
    here is a stream volume, which WirePlumber remembers for that program.
  - Under the volume, a level bar like the inputs' (`audio/Level.qml`,
    shared with them) shows what the program adds to the output: the monitor
    reads the stream before its volume (Quickshell divides the volume out),
    so the bar multiplies it back in; muted or paused, it has no monitor and
    is flat. A stream lacking a channel of its output (mono into the stereo
    Modi) gets no bar, since Quickshell 0.3.2 cannot meter it; its details
    say "not metered".
  - Formats, drivers, client APIs and resampler quality come from one
    `pw-dump` run when the panel opens and whenever streams, links or the
    default output change, plus once 6 s later to see the device suspend
    (`audio/Graph.qml`). Volume, mute, links and link state are Quickshell's
    (`Quickshell.Services.Pipewire`).
- **Inputs**: every capture device with its gain, a level bar (Quickshell's
  `PwNodePeakMonitor`, cube-root scale, one capture stream per input while
  the panel is open, none after) with a yellow mark for the peak of the last
  1.5 s, `default`, its rate, "heard by <program>" for each capture stream
  linked to it (straight, or through the noise filter), and `clipping` (red)
  at 0.99 on that scale, kept for 2 s. With the noise filter (below), a green
  `noise filter` chip on the one input it runs on, and that input's level as
  programs get it, after the filter and its delay: WirePlumber routes the
  meter through it too. Selection runs on from the programs; Left/Right set
  the gain, M mutes, N puts the noise filter on the selected input, or takes
  it off when it is on that one (the footer says `N noise filter on`, `here`
  when it is on another input, `off` on its own), and Enter makes it the
  default input, which WirePlumber keeps until another is chosen, over the
  Nix priority.
- **No signal** (`audio/NoSignal.qml`, a singleton that runs whether the
  panel is open or not): an ALSA input whose capture PCM is `RUNNING` while
  `hw_ptr` stays put between two reads 750 ms apart
  (`/proc/asound/card<N>/pcm<D>c/sub<S>/status`, from the node's
  `alsa.card`, `alsa.device` and `alsa.subdevice`) delivers no samples.
  Silence still moves `hw_ptr`, so a quiet room is not flagged. The Blue
  microphone falls into this now and then until its cable is replugged.
  - `/proc` is read only while one of the input's links is active (a program
    or a level monitor records from it), and once when the input appears
    (shell start or reload, replug), by opening it for about 1.5 s with a
    level monitor. The reads stop once two of them decide, so a microphone
    that hangs in the middle of a recording is flagged only when it next
    starts running; a flagged input is read on while it runs.
  - The row then says `no signal · replug the cable` in red, its level is
    flat with no monitor, and Enter explains in the footer instead of making
    it the default. The bar's audio item gets a red dot.
  - One desktop notification per input and fault; the flag goes when
    samples flow or the input goes away.
- **Set in Nix**: greyed rows from `~/.local/share/desk/audio/locked.json`,
  generated from `services.pipewire.extraConfig` and the WirePlumber ALSA
  rules (allowed rates with no fixed rate, the Modi's S24LE format,
  min-quantum and the daemon's `resample.quality`, the Blue microphone's
  session priority); the file comes from the definition that sets each value.
  Enter shows it in the footer. No file, no section.
- The daemon's `resample.quality` does not reach program streams, which
  resample in the client; that is why the row says "daemon" and the details
  show each stream's own quality.

**The dock's devices** (`modules/nixos/desk-audio/`, `custom.desk.audio.dock`)
follow the desk dock's KVM to either host: the Modi's S24LE format, rates
and profile set, the Blue's profile set and its 3000 session priority (above
the dock's webcam microphone), and `audio-output-cycle`. The graph's rates,
quantum, resampler quality and the Bluetooth codecs are each host's own
(`hosts/BrightFalls/audio/default.nix`; Aurora's `99-asahi.conf` on
NightSprings-NixOS). The surround sinks (`surround.nix`, `dock.surround`)
are BrightFalls only: they exist without the Modi, and WirePlumber keeps a
default picked by hand for as long as that node exists, so after undocking
NightSprings-NixOS would stay on a surround sink that feeds nothing instead
of its speakers. Super+Shift+O skips sinks that are not there, and without
the Modi only says so.

**The noise filter** (`noise-filter.nix`, `custom.desk.audio.noiseFilter`,
BrightFalls and NightSprings-NixOS): DeepFilterNet (its LADSPA plugin,
`deep_filter_mono`, attenuation limit 100 dB, at 48 kHz with PipeWire
resampling at its edges) in front of one microphone at a time, as a
WirePlumber smart filter targeting that microphone by node name. A program
recording from that microphone, as the default or by name, gets it with
nothing to pick; a program on another microphone gets that one raw. For
maicord, pick "Default" or the microphone itself.
- It is off on every input by default and after every reboot. N on an input
  row runs `desk-noise-filter toggle <node.name>` (`desk-noise-filter.sh`):
  off if the running filter is on that input, otherwise on it, which takes it
  off any other. While the unit is starting and the filter's source is not
  there yet, the saved input counts as the running one, so a second N during
  a move turns it off; a failed or stopped unit counts as off. The helper
  keeps the choice in
  `$XDG_RUNTIME_DIR/desk/noise-filter.json`, `{"target": <node.name>,
  "position": [<channel>, …]}` with the microphone's own channel positions,
  and no file when it is off; the file goes with the runtime directory, at
  a reboot or the last logout.
- The filter runs in its own `pipewire -c` process, the user unit
  `desk-noise-filter.service`, not in the session daemon. The unit starts
  only while that file names a microphone and makes its conf from the file
  at every start (`noise-filter-conf.nix`); on moves the helper rewrites the
  file and restarts the unit, and off removes it and stops the unit, so
  nothing runs and nothing costs CPU. The unit stops and starts with
  `pipewire.service`, so a PipeWire restart puts the filter back on the
  same microphone with nothing from the shell. A move relinks programs on the
  old microphone to it raw at once, and those on the new one raw until the
  filter is up, then through it after about a second of silence while the
  model loads; no recording is cut.
- The filter's source has the microphone's channels (one mono DFN instance,
  copied to each), so the panel's meter reads through it. While the
  microphone is missing the filter waits unlinked, never filtering another
  one, and programs that wanted it fall back raw; it is back on it when it
  returns.
- The chip follows the running filter (its source's
  `desk.noise-filter.target`), not the file: no chip while the unit is
  stopped, failed, or on a microphone that is gone. `audio/NoiseFilter.qml`
  runs `desk-noise-filter status` when the panel opens (to offer N only where
  the unit exists) and the helper on N; nothing else.
- Pulse clients list the filter's own source, "Noise filter", beside the
  microphones; picking it records the microphone it is on, through it, and
  nothing while it is off. The panel leaves it out (by name, or
  `filter.smart`).

**Default devices on NightSprings-NixOS** (`hosts/NightSprings-NixOS/audio.nix`):
WirePlumber 0.5 makes the current pick by hand the default while it exists
(`find-selected-default-node.lua`), then the newest earlier pick that exists
(`state-default-nodes.lua`), and only then the highest `priority.session`;
an output whose only route is unplugged is not a candidate. With no pick
present the ranking is the Modi (1109, WirePlumber's own value for a USB analog
output) over Aurora's speakers (`audio_effect.j316-convolver`, 850) over the
DisplayPort sinks (lowered to 800 from 1009), with the headphone jack (1009)
only while plugged in; inputs: the Blue (3000) over Aurora's microphone
(`effect_output.j316-mic`, 2005). Aurora's speaker and microphone filter
chains and rules are left as they are. A pick of the Modi (Super+Shift+O,
or Enter in this panel) comes back with the dock; a pick of the speakers or
a monitor outranks the Modi until it is removed from
`~/.local/state/wireplumber/default-nodes`.

### Calendar panel

`Calendar.qml` (parts in `calendar/`), a 360 px card under the bar's clock.

- **The clock** on the bar: the week as seven dots, Monday first (gone
  filled, today large and purple, to come hollow), the short date, a ring
  that fills clockwise from midnight, and the time. When timed events start
  within the hour a cyan note follows it: `1 event at 11:00`, `2 events at
  11:00`, or `3 events from 10:00` when they start at different times; it
  goes once the last of them has started.
- **The month**: ISO week numbers on the left, weekends in pink, today
  filled, the selected day outlined in pink. Dots under a day show which
  calendars have something that day, one per calendar in its own colour, at
  most three. A one-line legend under the month names the calendars present
  in the shown month. The header shows the week number, or `syncing…`.
- **The day**: the selected day's events are always listed under the month:
  all-day first, past events today faded, several-day events as "day N of
  M". "time zone unknown" in orange means the event's own time zone could
  not be read, so its time may be off.
- **Keys**: ←→ move by a day and ↑↓ by a week, across months; PgUp/PgDn
  change month, keeping the day number; T jumps to today; F swaps the panel
  for the [big view](#calendar-big-view) on the same day; Enter or O opens
  the selected day in the Nextcloud web calendar; R syncs now; Esc closes. A
  click on a day selects it.
- **Data**: read-only. Events come from the export that `calendar-sync`
  writes ([Calendar events](#calendar-events)), and the panel answers from
  memory. An orange footer means the last good sync is 30 minutes old or
  more (the server could not be reached) and says when it was; "No calendar
  is set up" means no export exists yet. The web calendar's address is read
  from the file `~/.local/share/desk/calendar/source.json` names, only when O
  is pressed, and is never kept or logged.
- `calendar/queries.js`, the panel's and the reminders' decisions, is plain
  JavaScript that node runs too (the `calendar-panel` check, [Tests](#tests)).

### Calendar big view

`CalendarFull.qml` (parts in `calendar/`: `CalendarFullShared.qml`,
`MonthCell.qml`), the same calendar as a card 80 % of the focused monitor's
width and height, in its middle. Super+Shift+C (`qs ipc call calendarfull
toggle`) opens it on today, and F in the calendar panel opens it on the
panel's selected day.

- **The month**: ISO week numbers on the left, then Monday to Sunday,
  weekends in pink, one row per week sharing the height. Each day names its
  events, as many as fit: an all-day event, or one begun on an earlier day,
  as its title on a bar of its calendar's colour; any other as a coloured
  edge, its start time and its title. What does not fit is counted on a
  last line, `3 more`. Today's number is on a purple pill, the selected day
  outlined in pink. Days outside the month show their number only. The
  header shows the week number, the month's weeks, or `syncing…`.
- **The day**: beside the month, the selected day's events as the panel
  lists them, scrolling when they do not fit, and under them the legend of
  the month's calendars, wrapping. Not shown while no export exists.
- **Keys**: as the panel's, except F, which swaps the big view for the
  panel on the same day. A click on a day selects it; a click outside the
  card closes.
- **Data, sync and web calendar**: the panel's (`calendar/CalendarActions.qml`
  runs R and O for both). Each view keeps its own sync state: after F the
  header's `syncing…` follows the service within 3 seconds, and a failure
  message from a sync started in the other view is not shown.
- **Look**: everything behind it on that monitor, the bar included, is
  dimmed by the shell and blurred by Hyprland (a layer rule for
  `desk-calendar-full` in `hypr/rules.lua`). Game mode turns Hyprland's blur
  off, and then it is only dimmed. A critical notification card or the OSD
  is drawn above it, sharp, when its window appears after the big view
  opens (both are Overlay surfaces, stacked in the order they appear, as
  over the drop-downs); one already up when it opens stays under it, as do
  the other notification cards, on the Top layer.
- It is not a drop-down, but it is in `common/Dropdowns.qml`: opening it
  closes any open drop-down, and opening a drop-down, the launcher, the
  cheat sheet or the session menu closes it. Like them it is an Overlay
  surface with the keyboard: not for use over a game.

### Calendar reminders

`calendar/Reminders.qml` (decisions in `calendar/queries.js`) turns the
calendar export into desktop notifications from the "Calendar" app.

- Each timed event reminds at its own alarms. An event with none reminds 60
  minutes before it starts. All-day events remind only at alarms before their
  first day, such as "the evening before", worded "tomorrow, all day"; on the
  days they cover, the morning digest announces them. Without an alarm, a
  full-day event counts as reminding at 09:00 on its first day, which the
  digest also covers.
- The two defaults are `DEFAULT_LEAD_MIN` and `DEFAULT_ALL_DAY_TIME` in
  `queries.js`. They copy the Nextcloud Calendar settings "Default reminder
  for part-day events" and "Default reminder for full-day events", which the
  sync cannot read, so change them together with those.
- A reminder card shows the title, then the time range, how long until the
  start, and the calendar, for example "11:00 – 12:00 · in 1 h · Work".
  It stays until dismissed or until 5 minutes after the start. A later
  reminder for the same event replaces it. **Open** shows the day in the
  calendar panel. A reminder whose moment passed while the PC was off still
  fires if the event has not started ("starts in 4 min"). An alarm set at or
  after the start fires while the event runs.
- The digest arrives once a day, at the first login, or at 06:00 if the
  session is already running. Its title is "Today · Sunday 15 November". It
  lists all-day events, then timed ones with their start, at most six lines
  then "and N more", and leaves out what is already over. With nothing on,
  there is no digest.
- While any monitor shows a fullscreen window (a game, or a fullscreen
  video), and while the screen is locked, reminders and the digest are held.
  When that ends they arrive at once, worded for that moment ("starts in 3
  min", "started at 11:00, 25 min ago"). Events already over are dropped,
  and more than three come as one summary. A maximised window does not hold.
  A game in borderless-windowed mode is not fullscreen to Hyprland and does
  not hold either.
- Nothing repeats across reloads or reboots: what has fired is kept in
  `~/.local/state/desk/calendar-reminders.json`.

### System panel

`System.qml` (parts in `system/`), a 420 px panel under the bar's chip. One
panel for every host: what it reads, which sections it has and what it draws
come from the host's description, `custom.desk.system` (below). What follows
is BrightFalls'; NightSprings-NixOS' differences are under "Per-host
description".

- **Bar item**: the CPU's temperature (k10temp Tctl) and the eGPU's junction
  temperature, each orange or red near its limit; with the eGPU absent or
  asleep, only the CPU's. Resting the pointer on it lists every temperature
  in the machine (`system/Temperatures.qml`), with the panel's chord under
  them.
- **The panel** draws the UM890 Pro, the OCuLink cable and the DEG1 with the
  RX 6800 XT, its fans turning in proportion to the card's real fan speed.
  Under it, the cable's negotiated link against what the root port can do,
  and "≈ N W chip + card", the APU's package power plus the card's board
  power (not wall power).
- **Sections**: CPU (load, per-thread load, average clock and the configured
  maximum, tagged `nix` when NixOS sets it, hottest core from the APU's
  metrics, package power); Memory (used = total − available, cache, swap,
  both modules' temperatures); eGPU (load, VRAM, junction, memory
  temperature, fan rpm and duty, power, clocks, voltage, which outputs it
  drives, a throttling tag only while the card reports throttling); iGPU
  (load, VRAM, clock, voltage); Storage and network (NVMe temperature and
  read/write rate, free space for `/`, `/home`, `/games`, the default
  route's interface rate).
- **Keys**: ↑↓ choose a section, Enter shows its details (regulator
  temperatures, power limit, who controls the fans, CPU policy and clock
  limit with the file that sets it, link errors if any), Esc closes them,
  then the panel.
- **Data**: everything is read straight from sysfs and procfs
  (`system/Sensors.qml`; `gpu_metrics` decoded by `system/decode.js`), never
  from LACT's socket and never writing anything. Hardware is found by name
  and device path, not hwmon numbers. While the panel is closed only the two
  bar temperatures are read, every 5 seconds; hovering reads the temperatures
  each second (the memory modules and the NVMe no more often than every 10
  seconds, hover or not); the open panel reads about 30 small files a second
  and a few every 10 seconds. A sleeping eGPU is not read until it wakes. Memory-module
  alarm files are never read, because reading one clears it.
- **Deliberately not shown**: link saturation, because no traffic counter
  exists for this card on this kernel (`pcie_bw` is absent on Navi 21, and
  gpu_metrics v1.3 has no bandwidth fields), so the link line says only what
  was negotiated; CPU-only power, because RAPL is root-only, so "package" is
  the whole chip, CPU and built-in graphics together; per-program use, frame
  rate and frame time, which are MangoHud's job inside a game; history, which
  is not kept. Nothing of this panel is meant to be shown over a fullscreen
  game.
- **Not read** shows as "–", in every row and on every host: a file that is
  missing or fails gives "–", never 0 or the last value read. Opening the
  panel drops the figures of the last time it was open.

**Per-host description.** `custom.desk.system` reaches the shell as
host.json's `system` (`Host.system`); `system/profile.js` turns it into discovery's script, the
list of files to read with their levels and rates, the sections, the bar
item's temperatures and the hover list (the `system-profile` check). With
`panels.system` off, `Sensors.qml` starts nothing.

- `machine`: the drawing (`um890-deg1`: `system/Machine.qml`; `mbp16-m1max`:
  `system/MachineMbp16.qml`). `System.qml` picks it from its `machines` map
  through a `Loader`; a key with no drawing there draws nothing. What the
  laptop drawing takes, computed in `System.qml`:
  `lidClosed` (UPower's LidIsClosed through `gdbus`, every 10 s while open,
  with `lid` on; Quickshell's UPower service has no lid), `panelOn` and
  `displays` (Wayland's outputs, the built-in one being `internalOutput`),
  `rpm` (the `fans`), `hot` (the CPU section's temperature at warm or above),
  `ac` (`/sys/class/power_supply/<ac>/online`, every 10 s while open).
- `temperatures`: hwmon channels by device `name` and channel (`input`, an
  exact `label`, or every channel whose label starts with `labelPrefix`, the
  highest shown), each with its row label and `warm`/`hot` limits in °C,
  which the host chooses and says where from. `bar` lists what the bar item
  shows (read every 5 s while closed) and `hover` the hover list's rows; both
  take temperature ids and the readers' own rows (`egpu-junction`; `cores`,
  `egpu`, `igpu`, `modules`, `nvme`). The others are read from the hover list
  on.
- `cpu`: the title's temperature, and `clusters` (name, CPUs, cpufreq policy,
  temperature, `kind`): with them the CPU section has a row per cluster (clock, its
  policy's maximum, temperature), the details a limit per cluster and the
  governors, read from each policy; without them, one average clock over
  every CPU and cpu0's limit, governor and EPP. `kind` (`efficiency`,
  `performance`, or null) is the core type. Once any cluster has one, the
  per-thread bars are grouped by cluster in the description's order (9 px
  between groups, 3 px inside; CPUs no cluster names last, unlabelled), each
  group labelled with its name under it (an efficiency cluster's label in
  cyan); an efficiency core's bar is cyan, every other bar purple, and any
  bar above 80 % pink; a line under the bars counts each kind's CPUs
  (`efficiency ×2`, `performance ×8`) beside its colour, then `busy > 80 %`;
  resting the pointer on a bar shows `cpu0 · efficiency · 92 %`. With no
  kind on any cluster the bars are one flat row with no labels, legend or
  hover text (`threadBars()` in `system/profile.js`).
- `gpus`: one section each, by `kind`. `amdgpu-dgpu` and `amdgpu-apu` are the
  eGPU and iGPU above (their readers, the cable line and LACT run only when
  listed). `aurora`, the Apple GPU on Aurora's driver: load from `busy_ns`
  in `agx_stats` between two reads, the clock it requested
  (`requested_frequency_hz`), its power (`power_mw`), and from `gpu_memory`
  the memory resident against the device's limit, committed memory and the
  per-program limit. `util1`..`util4` and `temperature_raw` are not shown:
  their encoding is not known, which the details say. Its temperature is a
  `temperatures` id.
- `memory`: `unified` says so in the title; `moduleSensor` (`spd5118`) reads
  the modules' temperatures, null none.
- `storage`: the drive's hwmon (temperature every 10 s at most), its block
  device (null: the first under the drive's controller), the `df` mounts.
- `fans` and `power`: hwmon channels shown as rows in the CPU section, read
  each second while open.

NightSprings-NixOS: the SoC Die Temperature in the bar; E (efficiency, cpu0–1),
P0 and P1 (performance, cpu2–5 and cpu6–9) as its clusters; the E, P0 and P1
cluster maxima, the GPU's (`GPU Tg*`) and the NVMe in the hover list; CPU,
Memory (unified), GPU, Storage and network; its limits, 85 and 100 °C for
every SMC temperature, are chosen with no source (the SMC reports none) and
noted in `hosts/NightSprings-NixOS/users/matteo/desk.nix`. The drawing is the
MacBook Pro 16 from the front (`system/MachineMbp16.qml`, its decisions and
paths in `system/mbp16.js`): the lid open or shut (an unread lid draws open),
the internal screen lit only while Wayland has eDP-1, up to two displays on
purple cables to the right labelled by output name (more add "+N" to the
second; none centres the MacBook), the charger cable while mains is online.
The fans are inside the case, so a fan that turns shows as a pair of dashed
wisps rising behind the machine, drifting at rpm / 250 drawing units a second
on a 20 Hz timer, only while the panel is open; fan 1 is drawn on the left,
which is not verified. The CPU section's temperature at warm or above makes
the outline and the wisps pink. What the panel shows there is not yet seen on
the machine.

### Bluetooth panel

`BluetoothPanel.qml` (parts in `bluetooth/`), a 380 px panel under the bar's
Bluetooth glyph. Super+Ctrl+B (`qs ipc call bluetooth power`) or a right
click on the glyph turns the adapter on or off without the panel and the OSD pill says which (Super+Shift+B
is Firefox). The bar adds the level in red beside the glyph while a connected
device reports under 15%.

- **The list**: paired devices, connected first, then by name, each with its
  kind and state, and a battery gauge when the device reports one (orange
  under 35%, red under 15%). The kind and glyph come from the icon BlueZ
  derives from the device's class (`bluetooth/devices.js`); BlueZ has no kind
  for watches or earbuds, and a device that reports none shows the plain
  mark. Then "Set in Nix": `~/.local/share/desk/bluetooth/locked.json`, one
  row while `hardware.bluetooth.powerOnBoot` is on; turning Bluetooth off
  here lasts until the next boot. Only a device's name may be shortened;
  every other line wraps.
- **What a connected device does here** shows as glyphs at the right of its
  row: a handset for calls, a music note for audio, play/pause for media
  controls, a network plug for network sharing; green in use now, white
  connected, grey allowed but not in use. Details list the same in words
  under "uses", only from evidence: the media transports, media control and
  network links BlueZ has set up and the hands-free link PipeWire holds
  (both reported by the agent helper), the device's PipeWire nodes (audio is
  "playing here" only while its node is linked to an output) and the service
  questions answered in this session (kept across reloads, not restarts; a
  trusted device is not asked). Input devices and file transfer show only as
  answered services: BlueZ exposes no connected state for them.
- **Calls** follow PipeWire's telephony service (`org.pipewire.Telephony` on
  the session bus, run by WirePlumber), which has one audio-gateway object
  per phone whose hands-free link is set up: the handset is white while that
  link is up, green with "in a call now" while call audio runs through this
  computer, and gone when the link drops. A grey handset means calls were
  allowed in this session but are not connected. PipeWire's card cannot tell
  this: its `audio-gateway` profile looks the same with or without
  hands-free.
- **Known behaviour: a switch to a text console drops calls.** Leaving the
  graphical seat (Ctrl+Alt+F*) makes WirePlumber stop
  its Bluetooth monitor, which frees PipeWire's Bluetooth side: call audio in
  progress here stops (the phone falls back to its earpiece), the hands-free
  link and the phone's music drop. Back on the seat the profiles are
  registered again, but calls return only when the phone reconnects
  hands-free (C, C here, or from the phone); PipeWire does not reopen the
  link (WirePlumber `monitors/bluez/enumerate-device.lua`, PipeWire
  `backend-native.c`).
- **Keys**: the footer always lists the keys that work anywhere in the panel
  (↑↓ select, S, V, B, Esc) and adds the selected row's. ↑↓ select; Enter
  opens details (address, trust, battery, the codec PipeWire negotiated,
  uses), pairs a nearby device, or names the file of a Set in Nix row; C
  connects or disconnects; T switches trust (details); F forgets, after a
  second F; S scans for 30 s and lists named, unpaired devices under
  "Nearby", strongest signal first (RSSI from the agent; sorted by name, and
  it says so, when none is reported); V makes this computer visible for 2
  minutes so a phone can find and pair with it; B turns the adapter on or
  off; Esc steps back, then closes. With no device listed nothing is
  selected; ↓ reaches the Set in Nix rows.
- **Pairing**: `desk-bt-agent` (`bt-agent.py`, `bt-agent.nix`), a small
  Python helper the shell starts once and restarts if it exits, is BlueZ's
  default agent; Quickshell has no agent and QML cannot export a D-Bus
  object. Codes, PINs, "pair without a code" and service requests from
  untrusted devices open a centred modal (`bluetooth/PairModal.qml`) on the
  panel's monitor, or on the focused one when the panel is closed. Nothing is
  ever answered without a key. Services are named in plain words with the
  question they mean (`bluetooth/services.js`); T there allows this and
  anything else the device asks, now and later, by trusting it. BlueZ asks
  one service at a time and holds the rest where the agent cannot see them,
  so there is no count of questions waiting. The user's yes to a pairing
  (code, no-code, passkey or PIN) trusts the device at once, before BlueZ
  reports it paired, so the services a phone opens right after pairing are
  allowed without a question instead of waiting on the modal while the
  phone's own timeout (about 15 s) runs. A refused pairing never trusts. If
  the pairing then fails, BlueZ would keep a trusted, unpaired device
  (`src/device.c`, `device_bonding_complete`), so the shell withdraws the
  trust: at once for a pairing started here, otherwise when the device
  disconnects unpaired or after a minute. The result of a pairing is read
  from BlueZ's `Paired` and the agent's requests, not from the reply to
  `Pair()`, which QtDBus abandons after its call timeout. Every request,
  answer and cancel goes to the shell's log (`journalctl --user -u
  quickshell`) by method, request id and short service UUID, never a device
  name or address.
- **Pairable**: the adapter accepts pairing only while this computer pairs a
  device or while V runs. BlueZ turns it on whenever an agent registers, and
  the shell turns it off again. It stays on for pairings started here too:
  with it off, the kernel still pairs as initiator but without bonding, so
  nothing would be stored (`net/bluetooth/hci_event.c`, `smp.c`).
- **Codecs**: on BrightFalls WirePlumber offers only SBC, SBC XQ and AAC over
  Bluetooth, for every device (`hosts/BrightFalls/audio/default.nix`): with LDAC, A2DP from
  a phone never settled against BlueZ 5.87.
- **Low battery**: one critical notification per device each time it drops
  under 15% (`bluetooth/BluetoothShared.qml`); remembered across reloads, not restarts.

### Office panel

`Office.qml`, with `office/OfficeShared.qml` (shared with the bar: placement,
the helper process, the state) and `office/office.js` (every decision: how
the helper's events change the state, ages, percent and raw brightness,
steps, locks, row texts, banners, the bar item; node-tested). A 360 px panel
under the bar's office item for one light, one blind and five sockets, all
through [`desk-mqtt`](#office-desk-mqtt), which the shell runs for as long
as it runs and starts again if it exits (after 2 s, doubling to a minute
while it keeps failing).

- **Bar item**: a bulb, yellow and lit while the light is on, hollow
  otherwise, and the sockets' total power now (`— W` while nothing is
  known). Greyed while the values are stale (broker or Zigbee2MQTT down).
  A left click opens the panel; a right click turns the light on or off as
  Enter does, or opens the panel with the reason when it cannot.
- **Header tag**: `read only` in orange whenever the helper runs with
  `--read-only`; `live` only when it does not and the broker is up,
  Zigbee2MQTT online and the retained state read; otherwise nothing.
- **Light**: on or off, brightness as a slider in percent (Zigbee2MQTT's
  1..254 underneath). The fill is the confirmed value, the handle the one
  asked for. An off light keeps its last brightness as a greyed fill with no
  handle, and its slider takes no pointer input; ← or → steps from that
  brightness, and the release sends the new level, which turns the light on
  at it. With the light on, the slider is dragged with the mouse or stepped
  with ← →. No slider until a brightness has been reported.
- **Blind**: ▲ ■ ▼ (open, stop, close) and a position slider (0 closed, 100
  open). ▲ is off at 100 and ▼ at 0; ■ is lit while the motor runs, and the
  handle shows the target until it gets there. The state line reads
  Opening…, Closing…, Blocked, Closed or Open N%. A blind that does not list
  `position` gets the buttons only and Open / Closed / Stopped.
- **Sockets**: watched only; nothing in the panel can address one, by key or
  click, and the helper has no socket command. Sorted on, then off, then
  offline or silent, each by watts, with a share bar. The total counts the
  sockets that are online and reported ("4 of 5 sockets" when one is left
  out); while values are stale it says how long ago they were current.
- **Every row** shows its age on the right (orange from an hour). Offline
  devices are greyed and red ("Offline · was on"); a device with nothing
  retained says "No report yet".
- **Sending**: a slider is sent once, when the key or the mouse button is
  released (auto-repeat is ignored), and not at all if it ends where it
  started. A command shows "Sending…" until the device's next state confirms
  it. Not confirmed within 5 s: the handle goes back, the row says what was
  asked and when ("Not confirmed: asked 70 % at 18:43:05", "Did not start
  opening …") until the device's next report or command, and the footer
  says it for 5 s. Nothing is retried. Refused by the helper: "Not sent:
  " and the reason in words.
- **Locks**: controls are off while the broker is down, Zigbee2MQTT is not
  online (also while that is unknown), the device is offline, or
  Zigbee2MQTT has not confirmed the device as a light or a cover; pressing
  one then says which in the footer. Read-only does not lock: the controls
  move, the helper refuses, the row says so.
- **Banners**: red "Can't reach the MQTT broker" (or the broker's refusal)
  when it was never up; orange "Broker lost N min ago" or "Zigbee2MQTT is
  offline" with the values kept from before.
- **One line instead of the panel** when the helper's config is missing or
  invalid (the key at fault, never a value) or the helper is not running.
- **Keys**: ↑↓ select the light or the blind; ←→ step the selected slider
  10 % (sent on release); Enter switches the light; U, S, D open, stop and
  close the blind wherever the selection is; Esc closes. Mouse: drag a
  slider and release, click ▲ ■ ▼, click outside to close.
- **Log**: each command sent and its outcome go to the shell's log
  (`journalctl --user -u quickshell`, "office helper: …"), by the generic
  device ids from `desk-mqtt.nix`.
- **Read-only for development**: `readonly property bool readOnly` in
  `office/OfficeShared.qml`. `true` starts the helper as `desk-mqtt
  --read-only`, which refuses every command and publishes nothing; the save
  restarts the helper. It is `false`: the panel is live.

### Fleet panel

`Fleet.qml`, with `fleet/FleetShared.qml` (shared with the bar: placement,
the helper process, the state) and `fleet/fleet.js` (every decision: how the
helper's events change the state, host order, the header and pipeline, row
views and folding, info lines, which keys are lit, the questions, key to
command, the footer, the bar item; node-tested). A panel under the bar's
fleet item with one row per host: what it runs, what its comin is doing,
what a reboot changes, one chip, and the keys that apply. All of it comes
from [`desk-fleet`](#fleet-desk-fleet), which the shell runs for as long as
it runs and starts again if it exits (after 2 s, doubling to a minute while
it keeps failing). The panel never recomputes: chip, colours, texts and
whether a key is allowed (with the helper's reason when not) are the
helper's.

- **Bar item**: a server glyph and the number of hosts with a red, Pending,
  Behind or Reboot chip (none at zero). Dim with no number until a host has
  been read, or while the helper is not running. A click opens the panel.
- **Header**: "checked N s ago" (or "checking…") and `read only` or `live`.
  Under it the pipeline: master's commit, the last `build.yml` run on master
  (passed, building, queued or its conclusion), and the deploy branch's
  commit with "N behind" in orange. A GitHub error replaces the pipeline with
  a banner; the hosts are still read.
- **Rows**: in the helper's order, online hosts first; this computer marked.
  Lines fold to their first line ("… (I for all)"); I unfolds the selected
  row with its full paths, kernels, inhibitors and comin's messages. The row
  of a host where an action runs shows its state: a spinner and the last
  output line while running, then ok in green or failed with the exit code in
  red, and the sudo-password message in orange.
- **Questions** in the row, before anything that changes a running machine:
  switch (names the commit and what it replaces: a hand build, a testing
  branch; Enter switches, D diffs first, Esc cancels) and reboot (what it
  comes back on, or that it is not known; Enter, Esc). B (next boot) asks
  nothing. M opens the mode chooser: 1 manual, 2 automatic boot, 3 automatic
  switch (macOS 1 and 3), Esc back; the current mode is ticked and picking it
  sends nothing.
- **Keys**: ↑↓, J K, Home End select a host; S switch, B next boot, D diff,
  M mode, R reboot, T ssh (a plain terminal on this computer), I info, A the
  host's last action output, each only when lit; O opens the build run in
  the browser (`uwsm app -- xdg-open`); F5 probes everything again; Esc
  cancels the open question, else closes. A key that is not lit says the
  helper's reason in the footer for 2 s, as does a refusal. A click selects a
  row; nothing is mouse-only.
- **One line instead of the panel** when the helper was not found ("The
  fleet helper (desk-fleet) was not found.") or stopped and is being
  restarted.
- **While closed** the helper probes every 5 minutes, so the bar's number
  stays true; while open every 60 s, with the header and spinner ticking.
- **Read-only for development**: `readonly property bool readOnly` in
  `fleet/FleetShared.qml`. `true` starts the helper as `desk-fleet
  --read-only`, which refuses switch, boot, mode and reboot (they run
  nothing), while probes, diff, ssh and attach work as usual; the save
  restarts the helper. It is `false` in the repository: the panel is live
  once deployed.

### Tailscale panel

`Tailscale.qml`, with `tailscale/TailscaleShared.qml` (shared with the bar:
placement, the `tailscale status` calls, the last answer, the mesh-host file)
and `tailscale/tailscale.js` (every decision, see [Tailscale: status and mesh
hosts](#tailscale-status-and-mesh-hosts)). Super+V, or a click on the bar
item between Bluetooth and Network, opens it. It is read-only: it runs only
`tailscale status --json` and never writes to the daemon.

- **Bar item**: the Tailscale glyph, in the foreground while on, grey while
  off, orange when something wants attention, purple with the open mark
  while the panel is open.
- **Contents**: the well shows this computer; MY HOSTS are the peers in
  `~/.local/share/desk/tailscale/hosts.json`, under their repository names;
  OTHER DEVICES are every other peer. Without the mesh-host file every peer
  is under OTHER DEVICES and T is never offered.
- **Keys**: ↑↓ J K Home End select, Enter unfolds the details, Y opens the
  copy chooser (1 name, 2 DNS name, 3 IPv4, 4 IPv6; in the logged-out states
  Y copies `sudo tailscale login`), T opens Ghostty with `ssh <alias>` on an
  online mesh host that runs sshd, O opens the admin console (the login page
  while a login is pending), F5 reads now, Esc goes back or closes.
- **Polling**: `--peers=false` at shell start and every 30 s while the panel
  is closed (for the bar item); the full call on open, every 5 s while open
  and on F5; one call at a time; a call still running after 10 s gets
  SIGTERM, then SIGKILL 2 s later.

### Token panel

`Tokens.qml`, with `tokens/TokensShared.qml` (shared with the bar:
placement, the helper process, the panel's state, the limits file and its
watch) and `tokens/tokens.js` (every decision: how the helper's answers and
events change the state, every text and colour of the four pages and the bar
item, what each key does, the footer, the reading of the limits file;
node-tested). Super+U, or a click on the bar item left of the fleet item,
opens it. It shows how much Claude Code has been used on this computer, and
the plan limits as Claude Code last reported them. It is read-only.

- **Bar item**: a pie glyph and the weekly all-models percentage, rounded
  down, from the limits file. Foreground below 80 %, orange from 80 %, red at
  100 % (compared before rounding). Dimmed, value kept, when no running
  Claude Code session has reported the current window for an hour (while one
  does, the file is refreshed every 15 minutes); an empty ring and a dash, dimmed, with no reading
  (no file, or the week it was written in has reset). Purple with the open
  mark while the panel is open. It changes when the file does, and on a
  minute tick while a reading exists; it never starts the helper.
- **Overview** (what it opens on): the plan limits (the weekly row with its
  reset, when the figure was seen (the file's `evidence_at`, the reporting
  session's transcript time, else when it was written), `as of 17:58` today
  or `as of Mon 17:58` before, and a meter; a muted per-model row; the 5-hour row; a line saying
  what happens at 100 %, or that the reading is stale, or that none is known
  yet), today's output and sessions with the context read from cache and
  today at API prices, the last 14 days of output as bars (today purple, the
  peak named), 30 days (the split by model family, cache hit, the
  sub-agents' share of output, the total at API prices beside the plan's
  price, then that total by token type, as a bar and a row per type with its
  tokens, and by model family, a row per family with its share of tokens,
  largest first), and the 7-day top projects, each with its output and,
  muted before it, its figure at API prices.
- **Figures at API prices**: every page that shows token quantities also
  shows what they would cost at API list prices (`≈ $4.37`, `≈ $3,571`,
  `≈ $12.3 k`), as priced by the helper reply by reply. Each such page
  carries once, muted above the footer, `Estimates at API list prices; the
  plan is a flat $200.` (the plan figure from `PLAN`). A quantity made only
  of models missing from the price table says `unpriced` instead of a
  figure; one partly so says `≈ $N + unpriced`, and the page names the
  models once (`not priced: …`). A helper older than the cost fields gives
  the pages as they were, without the rows, the column and the S key (the
  overview still shows its old 30-day figure, and so the estimate line).
- **First read**: the helper builds its index from the newest transcripts
  back, so today, 7, 14 and 30 days become complete in turn. Until then a
  progress block (files read, size, percentage) stands where the first
  missing section would be, and the sections fill in as they become
  complete. The projects, detail and days pages show the same block until
  what they need is read.
- **Projects** (P): one row per project for today, 7 days or 30 days (Tab),
  by output or, after S, by figure at API prices (largest first, unpriced
  last; S again goes back, and each opening starts by output): name, output
  and share, a share bar, a small bar of the model split, sessions, last
  reply and the sub-agents' share, and the figure at API prices on the
  right; when the line and the figure do not fit side by side the line
  wraps. The summary says the order, the total output and the total at API
  prices. Shares and share bars are shares of output in both orders. Eight
  rows a page. Only a project name elides.
- **Detail** (Enter on a project): the project's output and share,
  sessions, sub-agents' share, figure at API prices and model split for the
  period (Tab changes it), that figure by token type (bar and rows, as on
  the overview), its last 14 days, and its six latest sessions (start, last
  reply, output, figure at API prices over the session's whole life,
  sub-agents included; replies and active time on a muted line under each).
- **Days** (D): the last 14 days, newest first: output as a bar and a
  number, the figure at API prices, sessions, and the day's top project.
- **Keys**: on the overview P projects, D days, R ("refresh counts") reads
  what was appended to the transcripts since the panel opened and reads the
  limits file again (hidden during the first read, unless it failed), Esc
  closes. R cannot refresh the weekly percentage: only a Claude Code
  session's status line writes it. For four seconds after R the footer says
  so, `Counting tokens again from the transcripts · quota as reported 17:58`
  (or `· no quota reported yet`). A held key repeats only ↑↓ and PgUp/PgDn. On projects ↑↓ select (past a page's end they turn the page),
  PgUp/PgDn page (only with more than one page), Tab period, S sort (output
  or API prices; the selected project stays selected), Enter detail, D
  days, Esc back. In the detail Tab period, Esc back to the same project
  and page. On days P projects, Esc back. The footer lists exactly the keys
  that do something; Tab and the letters count only without modifiers.
  There is no mouse selection.
- **Where the numbers come from**: everything but the limits from
  [`desk-tokens`](#tokens-desk-tokens), started when the panel opens and
  stopped (SIGTERM) when it closes by any path; if it exits while open the
  panel says so and starts it again after 2 s, doubling to a minute. A
  helper not on PATH gives one line in place of the panel. The limits come
  from `$XDG_RUNTIME_DIR/desk/claude-limits.json`, written by Claude Code's
  status line (see [the plan-limit
  file](../herdr/README.md#the-plan-limit-file)),
  watched with a `FileView`: the directory is watched too until a reading
  exists, so a file that appears after the shell started is still seen; R
  re-reads it, in case the watch missed a change. While the panel is closed
  nothing else runs.
- **Set by hand**: `PLAN` at the top of `tokens/tokens.js` holds the plan's
  name and price and the 5-hour row's text when Claude Code reports no
  5-hour window. Nothing reads them from the account.
- **What it does not show, and why**: no per-model weekly percentage (the
  status line's input carries only `five_hour`, `seven_day`, the all-models
  week, and a gateway's `spend_limit`, and the panel never reads credentials
  or calls the account's endpoints; the row says it is not reported); no
  5-hour meter unless Claude Code reports a 5-hour window; no "full in N
  days" pace line (it would turn token counts into a share of a limit whose
  token budget is not published); no session titles (the index keeps
  counters, never message text); no scrolling (the shell has none for
  panels; the projects list pages instead). The dollar figures are
  estimates at API list prices, not a bill.

### Weather panel

`Weather.qml`, with `weather/WeatherShared.qml` (shared with the bar:
placement, the helper process, the state, the open panel's keys and pages,
the coast file) and `weather/weather.js` (every decision: how the helper's
events change the state, every text, tone and drawing input of the two
pages and the bar item, what each key does, the footer; node-tested). The
drawings are their own components in `weather/` (`ConditionArt`, `SkyScene`,
`HoursStrip`, `RadarMap`, `SensorRow`, with the geometry in `weather/paths.js` and the
art-only tints in `weather/Tints.qml`). Super+H, or a click on the bar item
left of the token item, opens it. Everything comes from
[`desk-weather`](#weather-desk-weather); the panel sends it only `refresh`
and radar on/off.

- **Bar item**: a warning triangle in the warning's colour while one for the
  region is in force (the most severe sets the colour), the condition's art
  at 20 px, and the outdoor temperature in whole degrees: the sensor's,
  or the forecast model's for this hour, dimmed, while the sensor is silent
  (no reading for 30 minutes), offline or not reachable. No art without a
  forecast; `–°`, dimmed, with neither, or while the helper is down or the
  settings are wrong. Purple with the open mark while the panel is open.
- **Forecast page** (what it opens on): the sky over a row of houses (sun or
  moon along its arc between today's sunrise and sunset, the dusk sky in the
  first and last 12 % of the day, cloud cover, rain, snow and fog from the
  current hour, lit windows from dusk to dawn; nothing in the sky without a
  forecast), the large figure (the sensor's, with nothing over it; else the
  forecast model's, with the reason over it in orange, `forecast model ·
  sensor silent for 3 h`; or `waiting for the sensor` before anything has
  come), the condition and today's range; a strip per warning in force or to come, most severe first,
  with its areas and validity; four figures (humidity, wind with its
  direction, orange from 40 km/h, rain or snow today, the next sunrise or
  sunset); the next 8 hours (art, temperature on a curve, a bar of
  millimetres per hour scaled to the wettest hour, at least 2.5 mm; snow
  counts as its water); 6 days (art, precipitation, the range on the rows'
  common scale, a mark on days a warning covers); the European air quality
  index from a model (its band on a six-step scale, the pollutants with the
  one that sets the index, pollen in grains/m³ for each kind the source
  reports above zero); the outdoor sensor's row (below); and a source line
  saying where the forecast and warnings come from and how old each is,
  starting at the forecast's provider (`Open-Meteo 15:02 · no warnings, Met
  Office 15:10`; the sensor is not in it).
- **Outdoor sensor row** (`OUTDOOR SENSOR`, under the air quality, or under
  the message when there is no forecast; not on the radar page): a battery
  icon and its percent, link bars and `link <n>` (Zigbee2MQTT's link
  quality, 0 to 255), each coloured by its band, and on the right `heard 2
  min ago` (or `heard just now`). Battery: red to 10 %, orange 11–25,
  yellow 26–50, green above 50; 0 % draws the outline alone. Link: red
  under 30 (one bar), orange 30–79 (two), yellow 80–149 (three), green from
  150 (four). A figure the sensor did not send is left out with its icon.
  Silent for 30 minutes: `last heard 12:14` in orange, the last figures
  kept in their colours; offline in Zigbee2MQTT: `offline, last heard
  12:14` in orange; broker not reachable: a dim `broker not reachable` in
  place of the figures and `last heard 12:14` in orange; before any
  reading, a dim `no reading yet` and nothing on the right. A time not
  today names its day (`yesterday 22:40`). The bands are a judgement, not
  a published scale: link quality has none shared between devices.
- **When data goes quiet**: a forecast whose last good fetch is over 2 hours
  old carries on, past hours dropped, with the source line in orange; with
  fewer than 3 future hours left it is not shown, and one line says why and
  when it is retried. Warnings read earlier stay until each one ends; a feed
  that could not be read is said in the source line, never shown as "no
  warnings". An air quality error replaces the row with one line.
- **Radar page** (M): the lower half swaps for RainViewer's past frames (the
  last 2 hours in 10-minute steps, nothing ahead: the header says "past 2
  hours, not a forecast") over a drawn outline of the British Isles, with a
  ring 100 km from the house and a marker. It opens paused on the newest
  frame; Space plays the frames in a loop (half a second each, two on the
  newest), ← → step. The frame's time and age is orange, `radar is behind`,
  when the newest frame is over 30 minutes old. Until a frame is listed it
  says `Fetching the radar…` (the helper's first radar event of a fetch
  lists none yet); `Radar not available.` only after a radar error, or when
  every frame is 2 hours old or more. `No rain on the radar.` only when the
  helper found no echo in the view for that frame. Its source line names
  RainViewer and the outline's source, not the sensor. The helper fetches radar
  only while the page is open: M turns it on, and every way the panel closes
  (Esc, M back, a click outside, another panel) turns it off.
- **Keys**: R fetches forecast, air and warnings now (the footer says
  `Fetching the forecast…`, then `Forecast updated.` or why it failed, for
  4 s), M radar and back, W opens the Met Office page of the first linked
  warning and, pressed again, the next (`uwsm app -- xdg-open`, Met Office
  links only), Space and ← → on the radar page, Esc closes. A held key
  repeats only ← →. The footer lists exactly the keys that do something;
  letters and Space count only without modifiers.
- **Errors**: one plain line in place of the panel, and the bar item dims:
  `The weather helper is not installed (desk-weather is not on PATH).`,
  `The weather helper stopped. Starting it again in 8 s.`, or `Weather is not
  set up: <key> in the settings file is missing or not valid.` (or that
  there is no settings file).
- **Motion**: rain and snow fall, clouds and fog drift and stars twinkle
  only while the panel is open; the sky is stepped 10 times a second while
  rain or snow falls, 5 otherwise, and the rain's lines move in six phase
  groups. Nothing moves while it is closed.
- **Cost** (the shell's CPU over 60 s, from `/proc`, with simulated data
  and the helper not installed): rain at 10 Hz 2.9 % of one core; at
  20 Hz 5.1 % (5.9 % with a shape per line), snow at 20 Hz 6.1 %; the
  same sky with the motion stopped 0.65 %; the panel closed 0.33 %. Each
  step redraws the panel's window, so the cost follows the step rate.
- **While closed**: the helper runs (the bar shows its temperature) and a
  minute tick re-reads the bar's view, since the sensor's silence and a
  warning coming into force depend on the time alone.
- **What it does not show, and why**: no meteogram (not in the first
  build); no future radar (the free provider gives past frames only); no
  UK air quality index (the source gives the European one; the UK's would
  be an estimate); no wind art (no weather code means wind).

### Power panel

`Power.qml`, with `power/PowerShared.qml` (shared with the bar: placement,
the helper process, the state, the keys), `power/power.js` (every decision:
how the helper's lines change the state, what the battery is doing, low and
critical, every text and tone of the panel and the bar item, what each key
sends, the footer; node-tested) and `power/Battery.qml` (the drawn battery,
in the bar and at twice the size in the panel). Only on a host with
`custom.desk.power.enable` (NightSprings-NixOS): `Host.power` is null
elsewhere, so the component, the bar item, Super+P and the helper are all
off. Super+P, or a click on the bar's battery, opens it. Everything comes
from `desk-power` (UPower and the power-profiles service on the system bus,
one JSON snapshot per change; its protocol is in its `.py`), which runs for
as long as the shell does on that host; the panel sends it only `profile
<name>` and `topup on`/`off`.

- **Bar item**, between the system chip and Bluetooth: a drawn battery
  filled to the percent, with a tick at the charge limit (dashed while a
  top-up has lifted it) and a bolt while charging or topping up; the
  percent; on battery only, the time left as `H:MM`, hidden while UPower
  has no estimate (0). Fill colours: foreground on battery, orange low, red
  critical, green charging or full, comment held at the limit, cyan topping
  up. Low and critical are UPower's warning level (low; critical or action),
  or the percent at or under `custom.desk.power.low`/`critical` while on
  battery. No hover; a dimmed empty battery and `–%` until the helper has
  sent a reading.
- **Panel**: the battery at twice the size, the percent and a line saying
  what it is doing (on battery and the time left, or `estimating`; charging
  to the limit, with UPower's time to full scaled to the part of the way
  left to the limit; held at the limit; topping up; full). Then `PRESET ON
  BATTERY`: Efficient, Balanced, Performance (the profiles `power-saver`,
  `balanced`, `performance`, only those both the service lists and the
  host's `power.presets` names), 1 2 3 in the order shown, or a click. An
  active profile the host leaves out shows as the nearest preset shown
  (Performance as Balanced) and stays as it is until one is picked; picking
  that preset sets it. On AC the control is greyed with the chosen one ringed (the
  service keeps it for the next unplug, while AC runs its desktop profile)
  and a strip says `On AC: desktop mode. <preset> applies when you unplug.`
  No line under the control says what each preset does: nothing generates
  one from the system's profiles yet. Then `CHARGE`: a meter with the limit
  tick (the part past the limit cyan while topping up), the limit and
  restart percents, the capacity from UPower (`82.8 Wh of 99.1 Wh · 83%`:
  full now, full when new, their ratio; left out unless both are known)
  and the cycle count, and the button:
  `Charge to 100% once` (F) on AC, `Cancel` (F) while topping up, greyed
  `Plug in to charge to 100% once` on battery (a root service turns the
  limit back on at unplug), greyed after a top-up has reached 100 with a
  green line that the limit is back on. A command the helper could not
  carry out shows in orange under the button until the next command.
  Without the helper, or without a battery, one line says why. A held key
  acts once.

### Recording panel

`Recording.qml`, with `recording/RecordingShared.qml` (shared with the bar:
placement, and the replay recorder's state from
`$XDG_RUNTIME_DIR/desk/replay.json` and `gamemode.json`, both watched) and
`recording/recording.js` (every decision: the bar item's look, the state
line, the strips, the picker rows, the Settings page, what each key does,
when the item blinks; node-tested). Only on a host with
`custom.desk.panels.recording` (BrightFalls and NightSprings-NixOS): the component, the bar item
and the file watches are off elsewhere. A left click on the bar item or
Super+R opens it (`qs ipc call recording toggle`); a right click on the item
runs `desk-replay toggle`, as Super+Ctrl+R.
`desk-replay toggle` (Super+Ctrl+R) outside a gamemode session opens it on
its target picker (`qs ipc call recording pick`). It is an Overlay surface
with the keyboard, like every drop-down: never opened over a game by
anything in the desk. What runs behind it is under [Recording](#recording).

- **Bar item**, the first of the right group after the Game mode gamepad,
  always shown on that host: the replay glyph, dim while off or while
  `desk-replay` is not running, orange while off after a failed start or
  save (`lastError`), yellow while `waiting` for the game's window, green
  while on, cyan while saving; purple with the open mark while the panel is
  open (saving stays cyan). Each new save (`lastSave.seq` going up, not the
  first reading) blinks it cyan three times. The bar steps aside over a
  fullscreen game, so in a game only DP-2's bar shows it.
- **Panel**: the title and the state line, which says why it is on or off
  and the target: `on · started with gamemode · window: <class>`, `on ·
  started by hand · monitor: DP-2`, `waiting · started with gamemode · for
  the game's window`, `off until next game · last window: <class>`, `off ·
  window closed · last window: <class>`, `saving`. Strips under it: the last
  error (red), saving, waiting, `saved <file>` for a save during this
  buffer, why it stopped, what B does now, and, while a window is captured
  through the portal, that its monitor has no direct scanout while this
  runs. A well with the buffer's fill (`buffer 1:27 of 2:00`: what gsr
  holds since `since`, up to the length setting; `buffer —` and `length 2
  min` while off or waiting), the capture (`portal · DP-1 · fullscreen`,
  `KMS DP-2`, or `portal · eDP-1` for a monitor gsr cannot capture through
  KMS), and the encoder settings (`HEVC · CBR 40 Mb/s · mkv · system
  audio`; `QP very high` for QP, `system audio + mic` with the microphone).
  `SHORTCUTS`: the two binds as keycaps, the save one with what it keeps
  (`Save the last 1:27`). `CAPTURE`, the target picker:
  Hyprland's monitors first, then its windows. A monitor that
  `gpu-screen-recorder --list-monitors` names (`replay.json`'s
  `kmsMonitors`; all of them while that is not known) is KMS, `keeps direct
  scanout`; any other goes through the portal like a window and, selected,
  says it loses direct scanout. Hyprland's headless `FALLBACK` output is
  never listed. Windows: portal; class, title, monitor, `fullscreen`, or the
  title alone for a window with no class; selected, it says its monitor
  loses direct scanout. The one being recorded is marked `recording`. Only
  real windows are listed: mapped, not hidden, with a size, on a monitor,
  with a class or a title; not the desk's own (`org.quickshell`) nor the
  helper windows Steam, SteamVR and Wine/Proton leave around (`Default
  IME`, `Input`, `OpenGL 4.5`, `VRStream`, `SteamVR Status`, `rundll32`,
  `Untitled`, and `Steam` with no class); of a game's several windows (one
  pid, a games rule class), the focused one, else the largest. Enter runs
  `desk-replay start monitor:<connector>` or `start window:<address>`,
  which while a buffer runs restarts gsr there and drops what it held (the
  row says so). `SET IN NIX`: the rows of
  `~/.local/share/desk/recording/locked.json`, each with its file, or the
  folder from `host.json` while that file is missing. There
  is no manual recording mode. The card grows to `Style.panelMaxHeight`
  at most: past that, `CAPTURE` and `SET IN NIX` scroll between
  the fixed top (title, strips, well, `SHORTCUTS`) and the footer, and a
  selection moved with the keys is scrolled into view.
- **Settings page** (E; E again goes back): the same card and state line,
  titled `Settings`, with only the error and saving strips. `SAVES`:
  `LENGTH` (1, 2, 5 or 10 min), each with the size of its clip at the
  bitrate (none with QP or VBR); it applies at once in every state, gsr
  running or not. `ENCODER`: `CODEC` (what `replay.json`'s `choices` offer,
  in the display names: `H.264`, `HEVC`, `HEVC 10-bit`, `AV1`, `AV1
  10-bit`, `H.264 (CPU)`), `RATE` (CBR, QP, VBR), then `BITRATE` for CBR
  (22 to 60 Mb/s, each with the RAM gsr holds for 10 min) or `QUALITY` for
  QP and VBR, `FILE` (mkv, mp4) and `AUDIO` (`system`, `system + mic`).
  While the buffer is on or saving these are dimmed and cannot be selected
  (`off while recording · B stops it`); off or waiting they apply at once,
  for the next start. Warnings under a row: no hardware encoder (gsr on the
  CPU), the encoders not listed (`--info` failed), no VBR on the CPU. Under
  the rows, the RAM: on, gsr's own (VmRSS of `/proc/<pid>/status`, `pid`
  from `replay.json`), what it reaches at 10 min, and `MemAvailable` from
  `/proc/meminfo`, read every 2 s while the page shows; off, what it would
  hold; with QP or VBR, that neither can be told. It opens on `LENGTH`.
  With up to four codecs every state fits the card without scrolling; five
  (a GPU with AV1) put `CODEC` on two lines, and the tallest states then
  scroll.
- **Keys**: ↑↓ (J K, Home End) select; Enter picks a target; B: off while
  it runs, on the game's window during a gamemode session, else to the
  picker; S saves while on; E turns to the Settings page; O closes the
  panel and opens the clips folder
  (`custom.desk.recording.directory`, from `host.json`, the folder
  `desk-replay` saves to) in Files (Nautilus) with `uwsm app -- xdg-open`,
  in every state, the recorder down included; Esc closes. On the Settings
  page: ↑↓ (J K, Home End) select a row that can change, ← → (H L) set it
  to the next choice on that side with `desk-replay set KEY=VALUE` (nothing
  past either end), B, S and O as on the main page (B to the picker turns
  back to it), E back, Enter nothing. A held key
  acts once, except the moves. A failed `desk-replay` call shows its error
  line in the footer, in red; a `set`'s line shows there in green for 4 s.
- **Without the daemon** (`replay.json` missing): `off · recorder not
  running`, an orange strip naming `desk-replay.service`, and B, S and
  Enter on a target say so instead of acting; O still opens the folder.
  The well and the Settings page show the last settings this shell read,
  with nothing to select on the page; E says the recorder is not running
  when the shell has read none since it started.

### Tray menu

`tray/TrayMenu.qml`, with `tray/TrayShared.qml` (shared with the bar) and
`tray/menu.js` (the header's name and the entries' marks). A tray icon's
right-click menu, drawn by the shell rather than by Qt: the application's
own entries, read over DBusMenu through Quickshell's `QsMenuOpener`, in a
card like the drop-down panels' that hangs under the icon on that bar's
monitor. Opening it closes any open panel and the reverse (it is `tray` in
`common/Dropdowns.qml`). Left click on an icon is unchanged: it activates the
application, or opens the menu if the icon has only a menu.

- Header: the application's name, from the item's tooltip title, else its
  title, else its id, without a trailing unread count such as "(3)".
- Entries: a fixed 250 px width, labels wrap. Checkbox `✓` (green) or `☐`,
  partly checked `▣`; radio `●` (green) or `○`; disabled entries dim, with no
  hover and no action; separators as thin lines; a submenu has `›` on the
  right. Application icons on entries are not shown.
- Mouse plus Esc: hover selects, a click runs the entry and closes; a click on
  a submenu replaces the content in place with a back row (`‹` and the
  submenu's name, cyan) on top, at any depth. A click outside or Esc closes.
- The menu follows changes the application makes while it is open. If the
  application rebuilds its menu while a submenu is shown, the menu goes back
  to the top level; if it leaves the tray, the menu closes.
- No IPC target and no key: a tray menu is opened from its icon only.

## Wallpaper

One picture per monitor, drawn by hyprpaper on the Background layer, run as
the `hyprpaper` user service (Hyprland session only, `default.nix`). The
pictures are `assets/wallpapers/left.png` at the repo root (DP-1, the left
monitor) and `assets/wallpapers/right.png` (DP-2, the right one), 2560×1440
like the monitors, so `fit_mode = cover` shows them 1:1: ASCII renders of
two paintings in the Dracula palette. WorkLaptop shows the same two
pictures on the same monitors (`modules/home-manager/darwin/desk-wallpaper/README.md`).

- **Matching** is by monitor description, not connector name, because the
  connector numbers are shared between the two GPUs and follow probe order.
  Each `monitor = desc:…` value is the monitor's `make model serial` as
  `hyprctl -j monitors` reports it in `description`; hyprpaper compares it as
  a prefix of the description. A `#` in a serial is written `##` (in
  hyprpaper's config a single `#` starts a comment). A monitor with no match
  shows `misc.background_color`.
- **The config** is generated in `default.nix` from `custom.desk.monitors`
  (each monitor with a `wallpaper`) and passed to hyprpaper by
  store path (`-c`); nothing is written under `~/.config/hypr`, which is the
  linked `user/hypr`. Splash text and hyprpaper's IPC are off.
- **To change a picture**, replace the PNG in `assets/wallpapers/` (same
  size, or the crop changes), rebuild and switch: the new store path changes
  the unit, and the switch restarts it. WorkLaptop picks up the same file. A new monitor needs its description copied into
  its entry in `custom.desk.monitors` ([Per-host data](#per-host-data)).
- **At login** the first frames show `misc.background_color` (Dracula
  background, `looknfeel.lua`) until hyprpaper starts with the graphical
  session and draws the pictures. `single-monitor` turns DP-2
  off; hyprpaper drops that monitor and draws it again when it returns.
- The lock screen covers the wallpaper; it is not shown while locked.

## Lock screen

Super+L, the session menu's Lock row, or `qs ipc call lockscreen lock`; also
before sleep, and with `custom.desk.lidLock` on a lid closed on battery
([Built-in panel](#built-in-panel), "Lock on the lid"). There is no idle lock and no lock at boot. Files: `lock.qml`
and `lock/` (the lock process), `Lockscreen.qml` and `LockState.qml` (its
side in the shell).

- **Look.** Both monitors go dark with the clock, the week dots and the date.
  The password field is only on the main monitor: the one at the layout's
  origin (DP-1 at 0x0 on BrightFalls, `custom.desk.monitors`), else the first one Quickshell
  lists, picked when the lock starts, so a monitor plugged in while locked
  shows only the clock. The main monitor also shows "N notifications" at the
  bottom right while any are waiting, never their content.
- **Keys.** Keys work on whichever monitor the pointer is on: typing shows
  dots, Backspace removes one, Esc clears, Enter checks. Caps Lock is
  announced under the field (read from Hyprland's main keyboard). A wrong
  password shakes the field, turns it red and counts the failures. If PAM
  holds further attempts off, the field shows PAM's own message. The correct
  password unlocks at once; nothing animates on the way out.
- **Separate process.** `lock.qml` is its own Quickshell configuration in the
  shell's directory (sharing `Theme.qml` and `lock/`), started as
  `systemd-run --user --unit=desk-lock --collect --quiet qs -n -p
  ~/.config/quickshell/lock.qml` (`LockState.qml`, and `hypr/lock.lua` for
  the Super+L bind and the lid, which run it directly so they lock even while
  the shell is down). Its own unit keeps it out of the shell's cgroup, so
  reloading, crashing or restarting the shell cannot unlock or kill it, and
  the fixed unit name refuses a second lock while one runs. It does not
  reload on file changes. It exits after unlocking.
- **Locking.** `WlSessionLock` (ext-session-lock-v1): once Hyprland confirms
  the lock it draws nothing but the lock surfaces, on every monitor,
  including ones plugged in later. Each surface is opaque from its first
  frame, starting black like the frame Hyprland paints before it, so the
  fade-in never shows the desktop.
- **Password.** PAM, with the service named by `pamService` in `lock.qml`.
  The repository declares `desk-lock` for it
  (`security.pam.services.desk-lock` in `modules/nixos/desk.nix`): `pam_unix`,
  no lockout; a wrong password costs pam_unix's delay of about 2 s.
  A service that does not exist means no password can unlock, so a renamed
  service has to be deployed before `pamService` names it. The lock screen
  keeps what is typed only until it hands it to PAM.
- **What is held while locked.** The lock tells the shell once Hyprland holds
  the lock (`qs ipc call lockscreen hold <pid>`); `Lockscreen.qml` then keeps
  every notification card, critical ones included, off screen with its
  timeout stopped, holds calendar reminders and the digest as during
  fullscreen, and sends the lock the count. All of it arrives when the lock
  process exits, however it exits. If it dies while Hyprland stays locked,
  the cards are released behind the dead lock.
- **Before sleep.** The shell holds a logind delay inhibitor ("Desktop shell",
  `systemd-inhibit --list`). When logind announces sleep it starts the lock
  and releases the inhibitor once the lock is up, so the machine wakes
  locked, whatever started the suspend. logind waits at most
  `InhibitDelayMaxSec` (5 s) for that. The watch for logind's announcement
  (`gdbus monitor`) is started again 5 s after it ends, with a warning in
  the shell's log. Untested on this machine, whose eGPU does not come back
  from sleep.
- **Preview.** With `DESK_LOCK_PREVIEW=1` in its environment, `lock.qml`
  shows the same faces as an overlay on DP-2, with no session lock and no
  keyboard, driven by its IPC preview functions.

### If the lock screen dies

Hyprland keeps the session locked when the lock process exits without
unlocking, and shows its own "lock screen died" picture. Recover from a text
console:

1. Ctrl+Alt+F4 and log in as matteo.
2. Run `desk-unlock`. It prints whether Hyprland is locked, stops what is
   left of the lock (`systemctl --user stop desk-lock`), and asks Hyprland to
   drop the dead lock (`hyprctl --instance 0 eval
   'hl.clear_crashed_lockscreen()'`, which Hyprland refuses while a lock
   process still holds the lock; the script then kills it and tries again).
3. When it prints `Hyprland says locked: false`, type `exit` and press
   Ctrl+Alt+F1 (Hyprland is on VT 1).

Any logged-in text console bypasses the lock: Hyprland switches VTs even while
locked. Log out of consoles when done.

## Login screen

greetd's greeter after a logout (the first login of a boot is automatic):
`modules/nixos/desk-greeter/` and `greeter.qml`, with its decisions in
`greeter/greeter.js`. It is the lock screen's face (`lock/LockFace.qml`, with
its optional properties for the name, the "logging in…" label and the two
bottom lines) on every monitor, the field on the one at the layout's origin
(the ASUS on both hosts, the built-in panel when it is alone), the remembered
user's name over it, F12 for a power menu (Reboot, Shut down, each on a
second press; the session menu's box, `common/MenuBox.qml`).

- **Its compositor.** `desk-greeter`, greetd's `default_session`, runs a
  Hyprland of its own as the greeter user, with the session's
  `monitors.lua`, `input.lua`, `internal.lua`, `kvm.lua` and `lock.lua`
  beside its own `hyprland.lua`, and the desk user's generated `host.lua`
  read from their Home Manager configuration at evaluation, less `lidLock`
  (`host-lua.nix`: closing the lid there never starts the lock screen): the
  same scales, positions,
  layout, built-in panel off while the lid is closed or an external is on,
  monitors behind the KVM switch off while it is away (the hub read from
  sysfs at the start, then every 2 s through `desk-kvm`). Everything it
  reads is in the store; nothing in the desk user's home. Its one bind is
  Ctrl+Alt+BackSpace, which ends it.
- **greetd.** `Quickshell.Services.Greetd`: a session for the user, the
  hidden prompt answered with what was typed, any visible prompt refused
  (held off, any key starts again). A wrong password costs PAM's delay and
  starts a new greetd session; greetd answers the old one's cancel with a
  success Quickshell logs as unexpected, which is harmless.
- **The fallback to tuigreet.** greetd ends itself if its greeter exits
  without a session, so `desk-greeter` exits only once the login screen has
  written `launched` (after greetd took the session) or on greetd's signal.
  Otherwise it starts tuigreet on VT 1 with today's arguments: Quickshell
  not answering `qs ipc call greeter ready` within 20 s (a QML that fails to
  load leaves Quickshell running with nothing on screen), Quickshell
  exiting or crashing, Hyprland failing or ending (Ctrl+Alt+BackSpace, the
  way out of a login screen that hangs), no runtime directory. The text
  consoles on tty2 and up are untouched. Logs: `journalctl -t desk-greeter
  -t desk-greeter-hyprland -t desk-greeter-qs`.

## Game mode

The desk has no game mode of its own: its Game mode (animations and blur
off; monitors and workspaces untouched) mirrors Feral GameMode's session, on BrightFalls only
(`custom.desk.gaming`). Games that should have it are started with
`gamemoderun` (`gamemoderun %command%` in Steam); a game started without it
gets neither GameMode nor the desk's Game mode, and there is no bind to turn
it on by hand.

- **`desk-gamemode`** (`desk-gamemode.py`, built by `desk-gamemode.nix`), a
  user service in the graphical session, watches gamemoded on the session
  bus (`com.feralinteractive.GameMode`: its `GameRegistered` and
  `GameUnregistered` signals, then `ListGames` for the clients' pids). It
  never starts gamemoded. It is idle between gamemoded's signals.
- **Debounced**: on once gamemoded has had clients for 2 s without a break,
  off once it has had none for 10 s. A launch registers and drops several
  processes within a second (a wrapper, Steam runtime helpers), and a
  launcher handing over to its game, or a game started again at once, leaves
  gamemoded briefly with none; neither turns Game mode off and on.
- **State file** `$XDG_RUNTIME_DIR/desk/gamemode.json`, written atomically and
  only on change: `active` (the debounced session), `since` (unix seconds
  when it turned on; it names the session and survives a restart of the
  service while gamemoded still has clients), `clients` and `pids`
  (gamemoded's, as they are, not debounced). Its docstring is the protocol.
- **In Hyprland** `hypr/gamemode.lua` reads that file whenever the config
  loads, so a config reload (Super+Shift+R, `display-layout restore`) keeps
  Game mode on. `desk-gamemode` turns it on with `hyprctl eval
  'desk_game_mode.on()'`, or with a reload when the running config has no
  `desk_game_mode` yet (a config loaded before this file existed); it turns
  it off with a reload, which brings back animations and blur from
  `looknfeel.lua`.
- **The bar's gamepad** shows `active` from the file (a file watch, nothing
  polled).
- **With `single-monitor`**: Game mode leaves the monitors alone, so
  `single-monitor` and `display-layout restore` work the same with it on or
  off. A `single-monitor` command still running when Game mode ends gets
  DP-2 back with Game mode's reload, as with any reload.
- **A client that outlives its game** keeps Game mode on: gamemoded drops a
  client when it unregisters or when its process is gone (it checks every
  5 s), so a hung game or a helper process left running holds it.
- Checks: `gamemode-helper` (the debounce, and the helper against a fake
  gamemoded and `hyprctl`), `hypr-gamemode` (`gamemode.lua`).

## Recording

A replay buffer on BrightFalls and NightSprings-NixOS (`custom.desk.panels.recording`):
gpu-screen-recorder (gsr; 6.2.1 on BrightFalls, 6.1.6 on NightSprings-NixOS) always holds the last 10 minutes in RAM
(`-r 600`), and a key saves the last 1, 2, 5 or 10 of them (the length
setting, 2 by default) to `recording.directory` (`/games/Recordings` on
BrightFalls) as `Replay_<date>_<time>.mkv` (`.mp4` with that setting). A
tmpfiles line creates that folder when it is missing, owned by the desk
user with mode 0755, and leaves an existing one's owner and mode alone
(`:`): `modules/nixos/desk.nix`'s for a folder outside the home directory
(BrightFalls': `/games` is an fstab mount ordered before
`local-fs.target`, which `systemd-tmpfiles-setup` runs after), Home
Manager's user rule for the home directory or a folder under it. Steam's own files in
that folder (`gamerecording.pb`, `timelines/`) are left alone, and only
`Replay_*` files are listed. Nix fixes only that folder and 60 fps with
10 minutes in RAM, the panel's two "Set in Nix" rows
(`~/.local/share/desk/recording/locked.json`); every other setting is the
[Recording panel](#recording-panel)'s, kept by `desk-replay` (below). The
system side is `programs.gpu-screen-recorder.enable` in
`hosts/BrightFalls/gaming.nix` (its `gsr-kms-server` wrapper has
`cap_sys_admin`, which KMS capture needs; any local user can run it); no
gsr-ui.

- **`desk-replay daemon`** (`desk-replay.py`, built by `desk-replay.nix`),
  the user service `desk-replay` in the graphical session, owns gsr as its
  child and writes `$XDG_RUNTIME_DIR/desk/replay.json` (atomically, only on
  change; removed when it stops). Its docstring is the protocol. The rest of
  `desk-replay` is its command line: `toggle`, `start game`, `start
  window:<address>`, `start monitor:<connector>`, `stop`, `save`, `status`,
  `set KEY=VALUE…`; 0 on success, one line on stderr otherwise.
- **Settings**, which the panel changes with `desk-replay set`, and
  `desk-replay` keeps in `~/.local/state/desk/replay-settings.json`
  (written atomically; a value missing or not allowed reads as its default)
  and shows in `replay.json`'s `settings`, with what each can be in
  `choices`: the length (60, 120, 300 or 600 s; 120), the codec (`hevc`
  when gsr lists it), the rate control (CBR, QP or VBR; CBR), the bitrate
  for CBR (22, 32, 40 or 60 Mb/s; 40), the quality for QP and VBR (medium,
  high, very high or ultra; very high), the file (mkv or mp4; mkv) and the
  microphone as a second audio track beside the default output's monitor
  (off). The codecs offered are what `gpu-screen-recorder --info`, run when
  the daemon starts, lists of H.264, HEVC, HEVC 10-bit, AV1 and AV1 10-bit
  (no HDR or Vulkan ones); H.264 on the CPU (`-k h264 -encoder cpu`, QP or
  CBR only) when it lists none of those but that; the current codec alone,
  with `encodersListed` false, when it fails, and then `--info` runs again
  at the next start and the next `set`. gsr prints the codecs before it
  opens a portal session, on which it waits with no timeout, so `--info`
  runs line-buffered (coreutils' `stdbuf -oL`) and is stopped at the
  section after the codecs (10 s at most). gsr holds 10 minutes whatever
  the length, which is only how much a save keeps, so the length can change
  at any time, gsr running or not. The rest are fixed when gsr starts:
  `set` refuses them while the buffer is on or saving, and a change while it
  is off or waiting applies at the next start. No setting restarts gsr.
  `set` changes all its keys or none and prints one line saying what the
  change does. At 40 Mb/s CBR the 10 minutes take about 3 GB of RAM
  (bitrate × 600 s).
- **The rules.** Off by default. A gamemode session (`gamemode.json` from
  [Game mode](#game-mode), named by its `since`) turns it on once, on the
  game's window; until that window exists it is `waiting`. The game's window
  is the Hyprland client whose pid is one of gamemoded's, else one descended
  from one of them, else one whose class the games window rule matches
  (`steam_app_<id>`, `<name>.exe`); a fullscreen one first. When none of
  those finds one, it is the focused window if that is fullscreen on DP-1
  (the monitor games run on) and not one of the desk's own (class
  `org.quickshell`; the desk's layers are no Hyprland clients). A focused
  window that is not fullscreen, or is fullscreen on another monitor, is
  never taken. Turned off by
  hand during the session, it stays off until the next session
  (`offUntilNextGame`). The session's end stops a buffer the session
  started, after a save in progress finishes; one started by hand keeps
  running. If `desk-replay` restarts (a switch) while a buffer the session
  started runs or waits, it waits for the game's window again as long as
  that session runs.
- **Started by hand** (Super+Ctrl+R): during a session, on the game's
  window; otherwise `desk-replay toggle` opens the recording panel on its
  target picker (`qs ipc call recording pick`), which starts a window or a
  monitor. A new target restarts gsr, which drops what the buffer held.
- **Windows go through the portal** (`-w portal`, no restore token): xdph
  runs `desk-share-picker` for every ScreenCast request (its
  `screencopy:custom_picker_binary`). `desk-replay` writes the window it
  wants (`replay-pick.json`) just before gsr starts; the picker takes it
  once and answers with that window, so no dialog opens and nothing takes
  focus. With no request it opens xdph's own dialog (a browser's share is
  unchanged). While the buffer captures a window that is gone, it cancels,
  so gsr stops instead of sharing another window of that class or asking.
  When gsr sets the portal up again by itself (its frames stopped for 3 s),
  `desk-replay` writes the request again as soon as it reads gsr's line, and
  the picker, seeing the buffer's window still listed, waits up to 3 s for
  it before it falls back to the dialog, so another application's share
  started in that moment is still asked about. Each request says whether it
  is for a new gsr (`start`) or for gsr asking again (`again`), and that
  wait takes only `again`: xdph runs one picker at a time, so a new gsr's
  request written meanwhile (a target switched, a restart) is left for the
  picker run its own request starts next. A monitor goes through KMS when
  `gpu-screen-recorder --list-monitors` lists it (`replay.json`'s
  `kmsMonitors`, read when the daemon starts, on Hyprland's
  `monitoradded` and `monitorremoved`, and just before a monitor starts),
  and through the portal otherwise: its request names the output, and the
  picker answers `[SELECTION]/screen:<output>` (xdph 1.5.0's format,
  `src/shared/ScreencopyShared.cpp`), the rest as for a window. How the
  running gsr captures is `replay.json`'s `capture` (`kms`, `portal`, null
  while gsr does not run), and the picker reads only that: `kmsMonitors`
  can change while gsr runs (a monitor unplugged, a failed listing), and
  another application's share must not be cancelled or held because of it.
  Two narrow windows remain, since xdph tells the picker nothing about who
  asks: another application's share started between `desk-replay` writing a
  request and gsr asking would be answered with the desk's window, and gsr
  asking again more than 3 s before `desk-replay` reads its line gets the
  dialog.
  Restore tokens are not used: the picker's answer has no `r` flag, so xdph
  1.5.0 issues no restore data, and with it xdph would skip the picker and
  share any window of the stored class once the stored window is gone
  (`src/portals/Screencopy.cpp`, the restore data check), where the picker
  cancels instead.
  xdph reads its config only from `$XDG_CONFIG_HOME/hypr/xdph.conf`, and
  `~/.config/hypr` is the shared tree, so a drop-in
  (`~/.config/systemd/user/xdg-desktop-portal-hyprland.service.d/desk-share-picker.conf`)
  gives the portal service alone an `XDG_CONFIG_HOME` in the store holding
  that one setting; the picker hands the user's own back to the dialog.
  xdph reads that environment only when it starts, and Home Manager's
  sd-switch restarts only units whose unit file it installs, so a switch
  that changes the drop-in (a change to `xdph.conf` is one, as its store
  path is in it) runs `systemctl --user daemon-reload` and `try-restart`s
  xdph itself (`home.activation.deskRestartXdph`, after `reloadSystemd`).
  A switch that changes neither leaves xdph alone. The restart ends every
  portal share that is running: another application's share stops and has
  to be started again; gsr sees its stream stop and sets the portal up
  again after 3 s, which `desk-replay` answers as above, or exits, and the
  buffer is then off with gsr's reason (expected from the source, not
  seen).
- **Direct scanout.** While a window is captured through the portal,
  Hyprland keeps direct scanout off on that window's monitor (the
  screenshare's `RECORD` blocker) and renders the window a second time each
  frame, for as long as the buffer runs. For a fullscreen game on DP-1 that
  is the whole session. A monitor gsr lists goes through KMS
  (`-w <connector>`), which keeps direct scanout but records whatever the
  monitor shows.
- **The captured window.** Closing it stops gsr (before gsr would set the
  portal up again, 3 s after its frames stop) with a notification. A buffer
  the session started then goes back to `waiting` while the session runs,
  and starts a new gsr on the game's next window (a launcher handing over
  to its game, a game relaunched within Game mode's 10 s); gsr itself never
  moves to another window. One started by hand stays off. Moving it
  to another monitor or toggling fullscreen only updates the state's
  `target`. The video is the size of the window's monitor at start (gsr's
  `-s`): gsr fixes the size then and fits every later frame inside it,
  keeping the aspect ratio and centring it, so a windowed game that goes
  fullscreen fills the video.
- **gsr exiting on its own** is `lastStop.reason: failed`, with its exit
  code's meaning (3: the target is gone; 50: the portal or an audio device;
  51: no such monitor; 60: the portal request was cancelled) and its last
  error line, and a notification.
- **Saving** (Super+Alt+S): `gsr-cli save-replay <length>` (no number at
  600 s: all gsr holds), then a short sound
  (`pw-play`, freedesktop's `camera-shutter`) and a normal notification,
  "Replay saved" with the file's name. A failed save, or one while the
  buffer is off, plays `dialog-warning` and says why. Every notification
  `desk-replay` sends waits while any monitor shows a fullscreen (mode 2)
  window, as [Calendar reminders](#calendar-reminders) do, so a save during
  a game is announced after it; nothing is drawn over the game.
- **Binds**: Super+Ctrl+R and Super+Alt+S, in their own cheat-sheet group,
  "Recording", just after "Capture and dictation", with `dont_inhibit` (they
  work while a game holds a shortcuts inhibitor).
- **Nothing runs while hidden**, except `desk-replay daemon` itself: it
  reads `gamemode.json`'s `stat` once a second and listens to Hyprland's
  event socket, querying `hyprctl` only while a buffer runs or waits, or a
  notification waits (on an event, and every 5 s), and gsr's
  `--list-monitors` only when a monitor comes or goes. Idle, it used one
  10 ms tick of CPU in 60 s (measured against fakes, `/proc/<pid>/stat`).
- **By hand**, on BrightFalls after a switch: `systemctl --user status
  desk-replay`; `desk-replay status`; `systemctl --user show
  xdg-desktop-portal-hyprland -p Environment` names the drop-in's
  `XDG_CONFIG_HOME` (the switch restarts it when the drop-in changed; if it
  does not name it, restart that service by hand). Start
  a game with `gamemoderun`: `desk-replay status` goes `waiting`, then `on`
  with the game's window; `hyprctl -i 0 monitors -j` lists `RECORD` in
  DP-1's `directScanoutBlockedBy` while it runs. Super+Alt+S: the sound at
  once, the card after leaving fullscreen, a `Replay_*.mkv` in the folder.
  Close the game: `off`, `lastStop.reason` `window-closed`. The log is
  `journalctl --user -u desk-replay`; gsr's own lines are prefixed `gsr:`.
- Checks: `replay-helper` (the daemon and its command line against fakes),
  `share-picker`.

## single-monitor

`single-monitor <command>`, for example as a Steam launch option
(`single-monitor %command%`), runs the command with DP-2 off and puts the
layout back when it ends, by exit, crash or signal (`display-layout`,
`hosts/BrightFalls/display-layout.sh`, through `hyprctl --instance 0`).

- **While it runs** Hyprland moves workspaces 6 to 10 and their windows onto
  DP-1; Super+6 … Super+0 show them there, and one first opened meanwhile is
  created on DP-1. Workspaces 1 to 5 are untouched.
- **When it ends**, `display-layout restore`: DP-2 back on, which returns
  workspaces 6 to 10 to it (including any created meanwhile, by their rule in
  `host.lua`); then `hyprctl reload`, which drops the rule
  `single-monitor` set. Each monitor then shows the workspace it showed
  before.
- A second `single-monitor` started inside the first only runs its command.
- Every rule the script sets states `disabled`: `hl.monitor` in a running
  session starts from the output's existing rule and changes only the fields
  given. Each comes with a short Hyprland notification, because a new monitor
  rule takes effect only when a monitor next draws a frame.

**Restoring by hand**, if DP-2 stays off:

- **Super+Shift+D** runs `display-layout restore`. It is BrightFalls'
  `custom.desk.rescueBindings`, run by `rescue.lua`, out
  of reach of a broken `bindings.lua`, and works while locked. With nothing to restore it
  changes nothing; if the config reload fails, it sets the layout directly.
- **Super+Shift+R** (reload) applies the monitor rules in `host.lua`, as long
  as the config parses.
- A new session always starts with `host.lua`'s layout.
- From a text console (Ctrl+Alt+F4, log in as matteo) or over SSH:
  `display-layout restore` or `hyprctl --instance 0 reload`, then `exit` and
  Ctrl+Alt+F1.

`HDMI-A-1` in BrightFalls' `custom.desk.monitors` is a 4K dummy plug on the eGPU, declared disabled
so it never takes part in the layout.

## maicord

With `custom.desk.maicord` (BrightFalls), Super+Ctrl+M and Super+Ctrl+D
run `desk-maicord mute` and `desk-maicord deafen`. These click the Mute
and Deafen entries of maicord's tray menu over D-Bus
(`com.canonical.dbusmenu` `Event` at `/MenuBar`), which run the toggles
maicord's own buttons run. They need no focus and also work while the
window is hidden to the tray. maicord offers no other way to reach them:
its portal shortcut is push-to-talk only, and it has no command or RPC for
voice. The helper finds maicord's tray name by its owner's executable and
the item's `Id`, and finds the entries by label on each call.
`desk-maicord status` prints each entry's id, label and checked state
without clicking (maicord checks Mute while deafened too). With maicord not running, nothing happens. The binds are
not `locked`, unlike the media keys. maicord plays no sound for either
toggle, and its tray icon changes only during a call. The OSD does not
show the result.

## Calendar events

The calendar panel reads one file that a user service refreshes from the
CalDAV account. Defined in `calendar.nix`; the export step is
`calendar-export.py`, built by `calendar-export.nix`.

```
CalDAV server ──pimsync, one way──▶ ~/.local/share/calendars/       (vdir, never edited here)
                                    │ calendar-export: copy + time-zone fix
                                    ▼
                                    ~/.cache/calendar-sync/vdir/    (derived copy; khal.db beside it)
                                    │ khal list, once per sync
                                    ▼
                                    ~/.cache/desk/calendar/events.jsonl ──▶ panel
```

- `calendar-sync.service` (oneshot): `pimsync sync` with
  `~/.config/pimsync/pimsync.conf`, then, only if that succeeded,
  `calendar-export` as `ExecStartPost`. A failed or offline sync leaves the
  last export in place. pimsync's state is in `~/.local/state/pimsync/`.
  `TimeoutStartSec=15min`, which systemd applies to the sync and to the
  export separately: a run that hangs fails, and the timer starts the next
  one.
- An `.ics` file that is not UTF-8 or not iCalendar is skipped and the rest
  are exported; one already exported drops out of the export once it turns
  bad. When any is skipped, the export prints
  `calendar-export: .ics files skipped (not UTF-8 or not iCalendar): N` to
  the unit's journal, with no file or calendar name. A skipped file is tried
  again on every run.
- `calendar-sync.timer`: 1 minute after the graphical session starts, then at
  every tenth minute of the clock, catching up after suspend (`Persistent`).
- Force a sync: `systemctl --user start calendar-sync.service` (the panel's
  R does the same). It blocks until done; `systemctl --user status
  calendar-sync` and `journalctl --user -u calendar-sync` show the outcome.
- khal is run once per sync rather than per question because its Python
  start-up alone is about 200 ms.

### Read-only, and where each guarantee is set

- `read_only` on the remote storage (`pimsync.conf`, from `calendar.nix`):
  pimsync refuses any write to the server.
- `one_way` on the pair: pimsync plans writes to the local side only; a local
  edit, deletion or new file is reverted on the next run. `pimsync sync -n`
  does not take `read_only` into account, so this is also what keeps a dry
  run's plan local.
- `on_empty sync` on the pair: a calendar emptied on the server is emptied
  locally too (the default would keep stale events). Under `one_way` it can
  only touch the local side.
- `collections from a`: every calendar on the account, found by
  `discovery principal`; nothing local is ever offered to the server.
- The export never writes the vdir. It reads it and keeps its own copy under
  `~/.cache/calendar-sync/`, where the time-zone fix is applied (editing the
  vdir would be reverted by pimsync and would count as a local change).
- Creating or changing events stays in the web calendar.

### Secrets

Three agenix files, encrypted to the BrightFalls and NightSprings-NixOS host keys
(`secrets/secrets.nix`) and decrypted at activation to
`/run/agenix/shared/caldav-{url,user,password}`, owner `matteo`, mode
0400 (`age.secrets` in each host's `secrets.nix`):

| File | Holds |
|------|-------|
| `caldav-url.age` | the CalDAV base, `https://<host>/remote.php/dav/` |
| `caldav-user.age` | the account's user name |
| `caldav-password.age` | an app password made for this sync |

pimsync reads each with `cmd cat <path>`; a trailing newline is tolerated.
`~/.local/share/desk/calendar/source.json` (`{"url_file": …}`) tells the
panel where the URL file is, for opening the web calendar; the address
itself is in no file of this repository. Any program running as `matteo` can
read all three.

To recreate one (a new file needs only the public key, so no identity):

```bash
cd secrets
rm shared/caldav-password.age
printf '%s' '<value>' > /tmp/v   # then:
EDITOR="cp /tmp/v" nix run --inputs-from .. agenix -- -e shared/caldav-password.age
rm /tmp/v
```

Commit the `.age` file and deploy; the next sync uses it.

### The export file

`~/.cache/desk/calendar/events.jsonl`, replaced atomically (temporary file in
the same directory, then rename) after every successful sync; absent until
the first. The panel's file watch survives the rename.

- Line 1, the header: `{"version": 1, "window_start": "YYYY-MM-DD", "days":
  N, "generated": "<ISO 8601 with offset>", "calendars": [{"name", "color"},
  …]}`. `calendars` lists only calendars with at least one entry in the
  window, in the server's order (pimsync's `order` file per calendar).
  `generated` is the time of the export, so of the last good sync.
- Lines 2 to N+1: one JSON array per day, line i+2 being day
  `window_start + i`, `[]` for an empty day. Each element has the string
  fields khal 0.14.1 prints with ISO formats: `start`, `end` (`YYYY-MM-DD
  HH:MM` local time, or `YYYY-MM-DD` all-day with an inclusive end),
  `all-day` (`"True"`/`"False"`), `title`, `calendar`, `calendar-color`,
  `uid`, `cancelled` (`""` or `"CANCELLED"`), `location`,
  `tz-unresolved` (`"True"`/`"False"`, below) and `alarms` (a list of
  `YYYY-MM-DD HH:MM` local times, below). A multi-day event appears on
  every day it touches with its original start and end, and the same
  `alarms`. Cancelled events and occurrences are included. A reader that
  finds no `alarms` treats it as `[]`; the header's `version` stays 1.
- Window: the first day of the month three months back to the last day of
  the month twelve months ahead.

### Time zones

khal reads a time whose `TZID` it cannot resolve in the local zone. Two
kinds occur in the synced data, neither with a `VTIMEZONE`:

- `GMT+hhmm` / `GMT-hhmm`: a fixed offset east (`+`) or west of UTC. The data
  shows the sign's meaning: Central European events say `GMT+0100` in winter
  and `GMT+0200` in summer. In the derived copy, `calendar-export` adds a
  fixed-offset `VTIMEZONE` for each such ID that a file uses, and changes no
  other byte, so khal converts them correctly.
- Anything else that is not an IANA or Windows name and has no `VTIMEZONE`
  (IDs a booking system made up): unresolvable. khal's fallback stays,
  and every entry of such an event gets `"tz-unresolved": "True"`. The test
  is khal's own (icalendar in pytz mode, same versions), applied to
  `DTSTART` and `DTEND`, per UID.

The derived copy is rewritten per file only when the vdir file's mtime
changes, and keeps that mtime, so khal re-indexes only what pimsync changed.
khal rescans a calendar only when its directory's mtime changes, so a
rewrite goes through a new file and a rename, which changes it; a run that
rewrites nothing leaves the directories alone and khal skips the rescan.
After a change to the rewrite, bump `COPY_FORMAT` in `calendar-export.py` to
rebuild the copy.

### Reminders in the export

`alarms` holds the moments this occurrence's own reminders fire, sorted and
without duplicates; `[]` when it has none. khal does not print alarms, so
`calendar-export` reads the `VALARM`s from the derived copy and attaches them
to khal's entries:

- Only `ACTION:DISPLAY` and `ACTION:AUDIO` count. E-mail alarms and Apple's
  `ACTION:NONE` placeholders are left out.
- Which `VEVENT` an entry belongs to: same calendar and `UID`; if an
  override (`RECURRENCE-ID`) of that UID has a `DTSTART` that, printed the
  way khal prints it, equals the entry's `start`, the override's alarms are
  used (none if it has none), otherwise the master's. The script never
  expands a recurrence itself: khal decides which occurrences exist (RRULE,
  RDATE, EXDATE, moved and cancelled ones), and the alarms follow its list.
  An override moved onto the exact start of another, unmodified occurrence
  of the same series would give both its alarms.
- A relative trigger is added to the entry's local wall-clock `start`, or
  `end` with `RELATED=END`, so "1 day before" keeps its hour across a
  clock change. An all-day entry starts at local midnight of its first day
  and ends at midnight after its last, so `TRIGGER:PT9H` is 09:00 on the day
  and `-PT15H` is 09:00 the day before.
- An absolute trigger (UTC, as RFC 5545 requires) is converted to the local
  zone; it is the same moment for every occurrence of a series.
- `REPEAT:n` with `DURATION:d` adds n more firings, d apart.
- Seconds are dropped. The local zone is khal's `local_timezone`, read from
  the khal config the script is given.

Nextcloud's default reminders are added only by its web app, to events
created there; events from phones, imports and invitations carry only the
alarms their client wrote, and the export reflects exactly that.

### Switching to vdirsyncer

If pimsync is dropped, only the sync half changes: vdirsyncer writes the same
vdir layout, and khal and the export read it as before. Replace the
`pimsync.conf` and `ExecStart` with a vdirsyncer config holding the same
guarantees: a `caldav` storage with `read_only = true` and `url.fetch`,
`username.fetch` and `password.fetch` each `["command", "cat", "<path>"]`; a
`filesystem` storage at `~/.local/share/calendars/` with `fileext =
".ics"`; a pair with `collections = ["from a"]` and `metadata = ["color",
"displayname"]`. Under `read_only`, vdirsyncer reverts local changes by
default (`partial_sync = "revert"`). Run `vdirsyncer discover` once, then
`ExecStart = vdirsyncer sync` followed by `vdirsyncer metasync` (colours and
names are a separate step there). vdirsyncer does not write the `order` file,
so the header's calendar order falls back to directory names.

## Office: desk-mqtt

`desk-mqtt` (`desk-mqtt.py`, `desk-mqtt.nix`) is the helper behind the
[office panel](#office-panel): one long-running process the
shell starts, as it starts `desk-bt-agent`, speaking JSON lines on stdin and
stdout. It watches one light, one blind and five sockets on Zigbee2MQTT
through the MQTT broker on Nexus, and sends commands to the light and the
blind only. The full protocol, every event and command with its fields, is
the docstring at the top of `desk-mqtt.py`.

- **In**: `<base>/bridge/state`, `<base>/bridge/devices`, and per device
  `<base>/<name>` and `<base>/<name>/availability`. Zigbee2MQTT retains all
  of them and stamps device state with `last_seen`, so a fresh start shows
  every device's last value and age at once. `{"event": "synced"}` comes 1 s
  after the subscription is acknowledged (Mosquitto writes retained messages
  after the SUBACK); a device with no values by then has nothing retained.
- **Out**: only `<base>/<light>/set` and `<base>/<blind>/set`, at QoS 0, once
  per command, never retried. Commands: light `on`, `off`, `brightness`
  1..254 (also switches it on); blind `open`, `close`, `stop`, `position`
  0..100. A command is confirmed by the device's next non-retained state
  showing the result within 5 s, else reported not confirmed. No `/get` is
  ever sent: retained state makes it unnecessary.
- **Walls**: sockets have no command at all (`COMMANDS` in `desk-mqtt.py` has
  no socket entry, and its single `publish` call asserts the kind); anything
  outside the command language is refused with a reason; a command is also
  refused while the broker is down, Zigbee2MQTT is offline, the device is
  offline, or `bridge/devices` does not show the target as a light (or a
  cover), so a config naming a socket as the light still cannot switch it.
  `--read-only` refuses every command; it is how the helper is run against
  the real broker during development.
- **Broker**: retried every 10 s; `broker` events say whether it was ever up
  and since when it is down. No ACL on the broker narrows what this machine
  may publish; the helper's allowlist is the only wall.
- **Cost**: 0.01 s CPU over 60 s and about 32 MB resident, read-only against
  the real broker with all seven devices reporting.

### Device list and secret

The repository holds only ids, kinds and labels (`desk-mqtt.nix`: `light`,
`blind`, and sockets `pc`, `egpu`, `desk1` to `desk3`). The broker and the
Zigbee2MQTT names are in `secrets/brightfalls/office-mqtt.age`, encrypted to
the BrightFalls host key and decrypted to `/run/agenix/brightfalls/office-mqtt`
(owner `matteo`), named by BrightFalls' `custom.desk.secrets.officeMqtt`:

```json
{"host": "<broker>", "port": 1883, "base": "zigbee2mqtt",
 "topics": {"light": "<name>", "blind": "<name>", "pc": "<name>",
            "egpu": "<name>", "desk1": "<name>", "desk2": "<name>",
            "desk3": "<name>"}}
```

Without the file the helper says `{"event": "config", "state": "missing"}`
and refuses every command; a malformed one gives `"invalid"` with the key at
fault (never a value). To recreate it (needs only the public key):

```bash
cd secrets
rm brightfalls/office-mqtt.age
EDITOR="cp /tmp/v" nix run --inputs-from .. agenix -- -e brightfalls/office-mqtt.age
rm /tmp/v
```

with the JSON written to `/tmp/v` first.

## Fleet: desk-fleet

`desk-fleet` (`desk-fleet.py`, `desk-fleet.nix`) is the helper for the fleet
panel: one long-running process, JSON lines on stdin and stdout like
`desk-mqtt`. For each host it says what the host runs, what its comin is
doing and what a reboot would change, picks the one chip that most wants
attention, and lists the actions allowed now with a reason for each one that
is not. It runs the panel's few deploy actions. The full protocol is the
docstring at the top of `desk-fleet.py`; the rules for every line and chip
are in `host_row()`.

- **Hosts**: this machine, then the hosts it may SSH into (`lib/ssh-mesh.nix`),
  with their kind and darwin flag from `lib/host-kinds.nix` (shared with the
  herdr workbench), generated into the package at build time.
- **Probing**: one read-only command per host (`PROBE`): this machine through
  `sh`, the others through `ssh -o BatchMode=yes -o ConnectTimeout=5`, in
  parallel, each row sent as it lands. GitHub (master, deploy, the testing
  branches, the last `build.yml` run on master, how far deploy is behind)
  through `gh`; a GitHub failure is its own event and the hosts are still read.
  Every 5 minutes, every 60 s while the panel says it is open, on `refresh`,
  and every 5 s for a host whose deploy the panel started, until comin has
  been idle for 20 s (at most 30 minutes).
- **Systems, not commits**: the running system's store path is looked up in
  comin's deployments and generations (comin's "dummy" deployments for a
  booted system it never deployed do not count). A newer commit that builds
  the same system is up to date; a hand build or a testing branch is never
  behind.
- **Next boot** is read without root as follows. The boot loader's default is
  set by whoever installed it last: comin's newest boot or switch deployment,
  or a hand `nixos-rebuild switch`/`boot`, which also moves the readable
  `/nix/var/nix/profiles/system` link (comin uses its own profile). So
  comin's staged system is the next boot only while that link is older than
  comin's deployment and no `LoaderEntryDefault`/`LoaderEntryOneShot` EFI
  variable is set; otherwise the row says `unknown`. A hand switch run
  straight from `switch-to-configuration` is not seen.
- **Testing branches on a manual host** are held for confirmation like any
  other commit (comin submits every built generation to its deploy
  confirmer), and comin deploys them with `test` however they are released,
  so `boot` is refused for a held testing generation.
- **Actions**: `switch`, `boot`, `mode` and `reboot` run `comin-deploy` or a
  reboot on the host (`systemctl reboot` here, which logind allows from the
  active session; `sudo -n systemctl reboot` elsewhere), in a tmux session of their own on a
  private socket (`$XDG_RUNTIME_DIR/desk-fleet/tmux.sock`, tmux pinned in the
  package), with no window; `attach` shows that session in Ghostty, running
  or finished, until the next action on the host replaces it. A remote reboot whose
  sudo wants a password runs again as `sudo systemctl reboot` in the same
  session, opened in Ghostty for the password. `diff`
  (`nix store diff-closures`) and `ssh` open in Ghostty at once.
- **Walls**: a host command runs only if the host's latest row allows it,
  `switch` and `boot` only with the generation the row holds; anything else
  is refused with a reason. A host with an action running is `busy` for
  every action but `diff` and `ssh`, also while its tmux session from an
  earlier helper still runs without an exit code, so a restart of the shell
  (which restarts the helper) cannot start a second action over the first.
  A restarted helper does not follow or report that earlier action;
  `attach` still shows it. The only strings that reach a host's shell are
  fixed commands plus a generation uuid, a mode from the row's list, or a
  system store path, each checked. `--read-only` refuses `switch`, `boot`,
  `mode` and `reboot` ("read-only") and runs nothing for them; probes, `diff`,
  `ssh` and `attach` still work, and `hello` says which mode it is in.
- **Rows** are final text for the panel. Each line has its full `text` and
  `first`, the text's first line, so a long error (a Nix eval trace) can be
  folded.
- **From the system, not pinned**: `ssh` and `ghostty` (the ones the mesh
  and the desktop are configured with), and `comin` and `comin-deploy` (each
  host's own).

## Tokens: desk-tokens

`desk-tokens` (`desk-tokens.py`, `desk-tokens.nix`) is the helper for the
token panel: JSON lines on stdin and stdout like `desk-fleet`, started when
the panel opens and stopped when it closes. It counts Claude Code's replies
from the transcripts into an index of its own and answers the panel's pages:
the overview, the projects of a period, one project, and the last 14 days.
The full protocol is the docstring at the top of `desk-tokens.py`.

- **What it reads**: only `*.jsonl` files at three places under
  `$CLAUDE_CONFIG_DIR/projects` (else `~/.claude/projects`): a session's main
  transcript `<key>/<session>.jsonl`, a sub-agent's
  `<key>/<session>/subagents/agent-*.jsonl` and a workflow sub-agent's
  `<key>/<session>/subagents/workflows/<name>/agent-*.jsonl`. A line is
  parsed only if its bytes contain `"usage"`; from an assistant record it
  keeps the six usage counters, the model, the timestamp, `message.id`,
  `requestId`, `sessionId`, `isSidechain` and `cwd`, and drops the rest.
- **What it never reads**: message content, tool input or output, titles,
  slugs, branch names; a workflow's journal, `.meta.json`, `tool-results/`,
  `memory/`; Claude Code's account files. It has no network code and starts
  no process. Nothing from a transcript is printed: errors are counts.
- **The index**: SQLite at `$XDG_STATE_HOME/desk/tokens/index.sqlite` (else
  `~/.local/state/desk/tokens/`), the directory 0700, the file 0600, with a
  schema version (schema 1 is upgraded in place, see "Stored costs"; any
  other version is rebuilt from scratch). One row per
  reply, keyed `message.id:requestId`, holding only ids, a working
  directory's row, model name, time, counters and costs; a row per transcript (path,
  inode, the byte after the last complete line read); folds and projects.
  Each sync reads a file from that byte; a file that shrank or got a new
  inode is read again from 0. A reply seen again (the streaming lines of one
  reply, a resumed or forked session) merges by per-field maximum, so reading
  twice never counts twice, and the smallest session id keeps it. Lines
  without both ids and `<synthetic>` replies are skipped and counted. A
  transcript Claude Code deletes keeps its replies in the index. Sessions,
  active time and projects are computed from the reply rows at each request,
  so they are the same however the files were read.
- **Sub-agents** count in their parent session (`sessionId`) and its
  project, flagged: they add to the session's output, not to its replies or
  its active time (the gaps under 10 minutes between main-conversation
  replies).
- **Days** are calendar days in the local time zone; "7 days" is today and
  the 6 days before it, and so on. A first run reads the newest files first,
  so today, 7, 14 and 30 days become complete in turn (a file last written
  before a period began cannot hold its replies); a page asked before its
  period is complete gets a "not ready" answer with the progress. It commits
  between files, at least every half second, and before saying a period is
  complete; a SIGTERM rolls back what was read since the last commit, which
  the next run reads again.
- **Projects** (`fold_cwd()`): a session belongs to the project of the
  working directory of its first main-conversation reply. `/tmp/tmp.*` is
  one project, "temporary directories". A `/tmp/claude-<uid>/<key>/…`
  scratch directory folds by name on `<key>`. An existing directory folds
  to its nearest `.git`: a `.git` directory is the project, a `.git` file
  pointing into `<repo>/.git/worktrees/` folds into `<repo>`, any other
  `.git` file (a submodule) is its own project; with no `.git` it is its own
  project. A gone `<repo>/.claude/worktrees/<name>` folds as `<repo>`. Any
  other gone directory is encoded like Claude Code's keys (every character
  but ASCII letters and digits to `-`) and folds into the known checkout
  whose encoded path is its longest prefix followed by `-`; with none it is
  its own project. A fold read from the file system is kept for good, so a
  worktree removed later stays with its repository; a fold by name is tried
  again at every sync, as more checkouts become known.
- **Known wrong folds**: a removed separate repository `repo-x` folds into
  a checkout `repo` (as does `repo.x`); a repository with no checkout left
  stands alone under its directory; a renamed repository splits in two; a
  session that changes directory stays with its first; a scratch key whose
  directory had no git (the home folder, say) stands alone under its
  encoded key.
- **Prices**: `desk-tokens-prices.json`, built in (`--prices` overrides it):
  USD per million tokens for input, output, 5-minute and 1-hour cache
  writes and cache reads, with the page they were read from and the date. A
  model id with a `-YYYYMMDD` suffix takes its base id's row. A tier
  (`above`, Haiku 5.5's prompts over 100,000 tokens) applies to a whole reply
  whose prompt (input, cache reads and both cache writes) is longer; there is
  no other tier. Batch, data-residency and fast-mode multipliers are not
  applied. A model missing from the table is reported by name and its tokens
  are not priced. The dollar figure is an estimate of what the same use
  would cost at API list prices, not a bill.
- **Cost fields**: every token quantity in an answer has a `cost` object
  beside it: `usd`, the sum over the replies that had a price; `priced`,
  false when there were replies and none had a price (then `usd` is 0.0 and
  not a figure); `partial`, true when some had none. A period with no
  replies is priced at 0.0. The 30-day totals and a project's totals add
  `by_type` (USD per token type, summing to `usd`), and the answers list the
  period's `unpriced_models`, never added to any figure. A session's cost
  covers its sub-agents, like its output; a day's cost follows local days.
  The overview keeps `last30.cost_usd`, the same value as `last30.cost.usd`.
- **Stored costs**: each reply's five costs and their sum are stored in its
  index row when it is read (NULL for an unpriced model), and window queries
  read them from a covering index, so an answer prices nothing. The index
  remembers a hash of the price table's rates; when the helper starts with a
  table whose hash differs, it reprices every reply from the stored counters
  in one transaction, reading no transcript. An index from before costs were
  stored (schema 1) gains the columns in place and is priced the same way,
  not rebuilt.

## Weather: desk-weather

`desk-weather` (`desk-weather.py`, `desk-weather.nix`) is the helper behind
the [weather panel](#weather-panel): one long-running process the shell
starts at its own start, since the bar needs it, as `desk-weather --config
/run/agenix/shared/weather`, speaking JSON lines on stdin and stdout.
The full protocol is the docstring at the top of `desk-weather.py`.

- **Sources**: the forecast and the air quality from Open-Meteo (one call
  each, coordinates rounded to 2 decimals, about 1 km, whatever the file
  holds); Met Office warnings from the whole-UK RSS feed only, filtered here
  by the region's name, so the region is never in a request; RainViewer's
  past radar frames, always the same block of zoom-6 tiles over the British
  Isles (x 30–32, y 18–21), so no request depends on the location; the
  outdoor sensor through the MQTT broker, subscribe only (the helper has no
  code path that publishes): temperature, humidity, battery and
  Zigbee2MQTT's `linkquality` (an integer 0–255, null when a message has
  none) from each state message, and its availability. Every request has a timeout and the
  User-Agent `desk-weather`; redirects are not followed.
- **Cadence**: forecast every 20 minutes, air every 60, warnings every 15,
  radar every 5 and only while the radar page is open; after an error, 60 s
  doubling to 15 minutes, per source. `refresh` fetches the first three now.
  Tiles are paced at 0.8 s; a first full load is about 2 minutes, newest
  frame first. Tiles are cached under `~/.cache/desk-weather/radar/`, and a
  frame is listed only when all its tiles are on disk.
- **Settings errors**: a missing or invalid file gives one `config` event
  naming the key at fault (never a value), then the helper stays alive and
  silent until it is started again. Nothing from the file is printed or
  logged.
- **Outline**: the radar map's coast comes from Natural Earth's 50 m land
  polygons (public domain), clipped and simplified by `weather-coast.nix`
  and installed at `~/.local/share/desk/weather/coast.json`.

### Secret

The location, the warnings region and the broker are in the
`shared/weather` agenix secret, read only by the helper, at
`/run/agenix/shared/weather` (owner `matteo`). Its shape, with invented
values:

```json
{"latitude": 51.48, "longitude": 0.00,
 "warnings_region": "South West England",
 "mqtt": {"host": "broker.example", "port": 1883, "base": "zigbee2mqtt",
          "sensor": "Some Sensor Name"}}
```

`port` and `base` are optional with those defaults. `warnings_region` must
match the text after "affecting" in the feed's warning titles, as the Met
Office writes it.

To recreate it (needs only the public key), with the JSON on the clipboard,
at the repository root:

```bash
rm secrets/shared/weather.age
wl-paste --no-newline | nix run nixpkgs#age -- \
  -r "$(nix eval --raw --file lib/ssh-mesh.nix hosts.BrightFalls.hostKey)" \
  -r "$(nix eval --raw --file lib/ssh-mesh.nix 'hosts."NightSprings-NixOS".hostKey')" \
  -o secrets/shared/weather.age
wl-copy --clear
```

## Power: desk-power

`desk-power` (`desk-power.py`, built by `desk-power.nix`, on PATH only with
`custom.desk.power.enable`) is the [power panel](#power-panel)'s helper,
run by `power/PowerShared.qml` for as long as the shell runs. It watches
UPower (the battery and `OnBattery`) and the power-profiles service
(tuned-ppd, or power-profiles-daemon) on the system bus and prints a full
JSON snapshot whenever something changes; on stdin it takes `profile
<name>` (sets `ActiveProfile`) and `topup on`/`off`
(`EnableChargeThreshold(false)`/`(true)`). A refused call prints one
`{"event": "error", …}` line. Its docstring is the protocol.

With `--efficient-refresh <Hz> --internal <connector>` (from
`efficientRefresh` and `internalOutput`, both or neither) it also gives the
built-in panel that rate while `power-saver` runs on battery and the panel
is on, and the rate of its `monitors` rule otherwise, through `hyprctl`,
looking again at Hyprland's config reload and monitor events.

With `--sysfs-capacity` (from `sysfsCapacity`) each snapshot also carries
`sysfsCapacity`, the battery's `capacity` file under
`/sys/class/power_supply/<NativePath's last part>`, read whenever UPower's
battery changes, and the panel shows it in place of UPower's `Percentage`.
UPower 1.91.5 computes a MacBook's percent from `energy_now/energy_full`
instead of reading `capacity`; held by the SMC at 80, that came to 79.76 and
lower, so the panel showed 79 beside "held at the 80% limit".

The `power-helper` check runs it against a private D-Bus daemon playing
UPower and tuned-ppd and a fake `hyprctl`.

## Tailscale: status and mesh hosts

`user/quickshell/tailscale/tailscale.js` holds every decision of the
Tailscale panel, a read-only view of this computer and every device in the
tailnet. It takes the result of one `tailscale status --json` call (stdout,
exit code, stderr, whether it timed out, whether it was the light
`--peers=false` call) and returns what the panel and its bar item draw. The
returned shapes are the comment at the top of the file.

- **States**: no answer yet; the daemon not running; the call failing, hanging
  or printing something that is not status JSON (the last good list is kept,
  greyed, "as of" its time); and every `BackendState`, with logged out, login
  started and this computer's key expired told apart. Rows are live only in
  `Starting` and `Running`; in the other states with a map they are greyed.
- **Lines over any state**: each `Health` string whole, this computer not
  connected to control, its key within 14 days of expiry, an exit node in use
  or offline, an urgent security update, a newer version (which comes only
  with a flake update: `tailscale update` refuses on NixOS).
- **Rows**: "My hosts" (peers whose MagicDNS name is in the mesh-host file,
  under the repository's name and Fleet's glyph for their kind), then "Other
  devices"; online first, then by name. One chip per row by priority
  (Expired, Exit node down, Expiring, Offline, Exit node, Direct, Peer
  relay, Relayed, No path, Idle), a second line, details, and what can be
  copied. Peers `tailscale status` hides are hidden too (sharee nodes,
  Mullvad exit nodes not in use).
- **Never read**: `User` (login and display names), the tailnet's name,
  capabilities, Taildrop, location, SSH host keys. No person's or tailnet's
  name can reach the screen.
- **Keys**: navigation by peer ID across reads, Enter folds, Y opens a copy
  chooser (name, DNS name, IPv4, IPv6, each only when it exists) or copies
  `sudo tailscale login` while logged out, T opens `ssh <alias>` in Ghostty
  for an online mesh host that runs sshd, O opens the admin console (the
  login page while one is pending), F5 reads again. A key that does not apply
  gives the reason. Nothing writes to the daemon.
- **Mesh hosts**: `~/.local/share/desk/tailscale/hosts.json`, generated in
  `default.nix` from `lib/ssh-mesh.nix` and `lib/host-kinds.nix`: for each
  host with a `tailscale` name, `{ label, dns, alias, sshd, device }` (the
  SSH alias is its `principal`; `sshd` is whether it has a `port`). With no
  file, every peer is another device and T is never offered.

## desk-vm

A desk host's desk (the Hyprland session and the Quickshell shell, with
that host's monitors, panels and binds) in a headless x86_64 VM, on fake
data. It shows that the session and the shell load and draw with a host's
values, in the fixture states chosen; nothing it shows is real hardware.

```bash
nix run .#desk-vm -- --help
nix run .#desk-vm -- --list [brightfalls|nightsprings-nixos]
nix run .#desk-vm -- brightfalls --shot <dir> [<panel>=<fixture>...]
nix run .#desk-vm -- nightsprings-nixos --layout docked [<panel>=<fixture>...]
nix run .#desk-vm -- send <command...>
```

**VMs.** `brightfalls` (two heads, DP-1 and DP-2 at 2560x1440) and
`nightsprings-nixos` in two layouts: `laptop` (the internal panel alone,
3456x2160 at scale 2) and `docked` (the internal panel and both externals
at 2560x1440; the internal panel is off, as on the host while an external
is on, so its screenshot is black). NightSprings-NixOS is an aarch64 host;
its VM is x86_64 with its desk values, so it runs this flake's Hyprland,
not Aurora's.

**How it is built** (`lib/desk-vm.nix`, `mkDeskVM`). A NixOS test whose
one node imports only `modules/nixos/desk.nix`, `fonts.nix` and
`modules/home-manager`, and is given the host's own `custom.desk` values,
read from its evaluated `nixosConfigurations` entry: a change to a host's
`desk.nix` reaches its VM. Dropped from those values: the DRM devices, the
KVM hub and each monitor's description and refresh rate. Each monitor
becomes a virtio-gpu head (`Virtual-1`, `Virtual-2`, ...), drawn by Mesa's
llvmpipe. Nothing else of the host comes along: no hardware, services,
agenix, secrets or host keys (each secret the desk names is a store file
of invented content), and no NIC. The VMs are
`legacyPackages.x86_64-linux.desk-vm.{brightfalls,nightsprings-nixos-laptop,nightsprings-nixos-docked}`;
they are not in `checks` or CI (they need KVM). The `desk-vm-eval` check
evaluates them (see [Tests](#tests)).

**Fakes and fixtures** (`vm/`). Every helper the shell runs that would
reach outside is replaced on the shell's PATH by `vm/fakes.py`, which
replays the panel tests' fixtures (`tests/<panel>-panel/fixtures`) or its
own (`vm/fixtures/`): `desk-weather`, `desk-mqtt` (office), `desk-fleet`,
`desk-tokens`, `desk-power`, `desk-bt-agent`, `tailscale`, `nmcli` and
`ip` (the default route), the speed tests (they fail: no network), and
stubs for `comin-deploy`, `gh`, `ssh` and `desk-replay` (no gsr in the
guest: its service is not started there). `vm/fixtures/index` lists the
fixtures per panel, the first being the default; `--list` prints those of
the panels each VM's host runs. A fixture is chosen at run time, with no
rebuild: as `<panel>=<fixture>` on the command line (before boot), or
with the `fixture` command while it runs. The choice is written to the
run's shared directory; a running fake re-reads it twice a second.
`calendar` and `limits` fixtures write the calendar export and the plan
limit file in the guest, and `recording` fixtures the recorder's
`replay.json` and `gamemode.json` (`recording-panel`'s, times moved to now;
`down` removes `replay.json`, `picker` also opens two windows from a
second Quickshell, with an app id of its own, and `picker-long` fourteen); `notifications` fixtures send their
notifications once. `audio` fixtures act on the guest's real PipeWire,
which has the host's noise filter unit (`custom.desk.audio.noiseFilter` is
copied too, with the patched plugin): they create three PipeWire test tones
(`audiotestsrc`, mapped in the guest only) with invented names as
microphones, two stereo and one mono, the first the default by priority,
then put the filter on one of them (or none) with the real
`desk-noise-filter`, which starts the real unit; `mics-2-gone` then removes
the microphone the filter is on. This runs before the shell starts and at
each `fixture` command, so a fixture after another is a move.
The docked VM starts with `power=05-limited` (on AC).

**Running it.** Headless always: no display variables, QEMU with
`-nographic -display none`, the whole VM under `nice -n 19`, 4 vCPUs and
4 GiB. One VM at a time: the launcher refuses a second. Its state is in
`/run/user/$UID/desk-vm.<id>` (the id defaults to the VM's name), removed
at the end; QEMU, virtiofsd and the test driver run in one process group
that the launcher ends on exit, Ctrl+C or SIGTERM. The VM is built when
asked for, `--remote-build` sends that build to the remote builders.

- `--shot <dir>`: boots (about 20 s to the shell, 35 s in all), waits
  15 s, writes `<dir>/<vm>-<head>.png` for every head, prints the
  monitors, failed units, the fakes' log and the shell's warnings, and
  ends.
- Without it, the VM runs until `quit`. Commands, by `desk-vm send
  [--id <id>] <command...>` (which prints the answer and exits non-zero
  on an error) or as lines written to `<run>/cmd`:
  - `shoot [name]`: one PNG per head, `<out>/<name>-<head>.png` (`--out`,
    default `~/.cache/desk-vm`);
  - `ipc <args...>`: `qs ipc <args...>` in the guest, e.g. `ipc show`,
    `ipc call weather toggle`;
  - `fixture <panel> <name>`;
  - `sync [checkout]`: copies the checkout's `user/quickshell` (default:
    the checkout the launcher was started in) over the guest's
    `~/.config/quickshell`, restarts the shell and prints its warnings and
    errors, so a QML change is seen with no rebuild;
  - `quit`.
- `--interactive` opens a QEMU window on the user's desktop that takes the
  keyboard and mouse. Only when the user asks for it themselves; agents
  never pass it (desk `AGENTS.md`).

**What it does not cover.** No wallpaper: hyprpaper (and every other
hyprtoolkit client) segfaults on llvmpipe, so Hyprland's splash line shows
at the bottom of each head. The network panel has no backend
(`quickshell.network: no backend`: no NetworkManager in the guest; the
`network` fixture feeds only `nmcli` and `ip`) and the Bluetooth panel no
BlueZ. Nothing host-level outside the desk modules: no audio devices (the
audio panel's "Set in Nix" rows are empty; the `audio` fixtures' microphones
are test tones with no device, so they show the routing, the chip, the
channels and the meter through the filter, not what the filter does to a
voice, a device's volume path, an unplug, or the filter's timing on the
host's CPU), sensors, GPU, backlight, lid,
logind keys or KVM switch. The lock and login screens are not set up for
it (no VM password). NightSprings-NixOS' VM runs this flake's Hyprland and
Mesa, not Aurora's.

## Tests

Flake checks, defined in `tests/default.nix`; one is built with `nix build
.#checks.x86_64-linux.<name>`. `nix build -L
.#checks.x86_64-linux.brightfalls-tests` builds all of them but
`hypr-config`; a check added to `tests/default.nix` is in it with no other
edit. That attribute is what the `brightfalls-tests` job builds on every
pull request (`.github/workflows/pr-build.yml`), a required check for
merging into `master`. `hypr-config` is run by hand before a change to the
Hyprland config, not in CI: Hyprland's verify crashes (exit 139) on the full
config on GitHub's runners, cause not known.

- `nix build .#checks.x86_64-linux.desk-vm-eval`: evaluation only, every
  [desk-vm](#desk-vm) VM: its drivers evaluate, its node has no QEMU
  network option, VLAN or interface, and every secret it is given is a
  store file. Builds nothing of the VMs.
- `nix build .#checks.x86_64-linux.host-files`: BrightFalls' generated
  `host.lua` (as text), `host.json` (as JSON), hyprpaper config (store
  paths written `@store@`) and the system and user tmpfiles lines naming
  its replays folder (`tmpfiles.conf`; `tmpfiles-home.conf`: BrightFalls
  evaluated with the folder under home, which gives the user line alone)
  against `tests/host-files/brightfalls/`, and
  NightSprings-NixOS' `host.lua` and `host.json` against
  `tests/host-files/nightsprings-nixos/`
  ([Per-host data](#per-host-data)); a change to either host's values or to
  the generators fails it until the copies are updated. Under 1 s.
- `nix build .#checks.x86_64-linux.desk-reload`: runs
  `tests/desk-reload/run.sh` against a fake `qs`: the exact call; answered
  at once (one call); no shell (one call, said, exit 0); a hung shell (cut
  off by the timeout, shortened to 1 s, after one call, exit 0); refused twice, then
  reloaded on the third call; refused throughout (20 calls, `not reloaded`,
  exit 0); no argument (usage, exit 2).
- `nix build .#checks.x86_64-linux.desk-config-links`: evaluation only,
  from each desk host's Home Manager configuration (passed in by `flake.nix`
  as `homes`, by host name: BrightFalls and NightSprings-NixOS), each failure prefixed with
  its host: `~/.config/quickshell`, `hypr` and `desk` are each one link to
  `user/<dir>` (not `recursive`), with the reload flag in `onChange` on
  `quickshell` and `desk` only; no other file is linked inside them;
  `deskReloadShell` runs after `onFilesChange`. Builds nothing of the
  system (`tests/desk-config-links.nix`).
- `nix build .#checks.x86_64-linux.xdph-restart`: evaluation, from each desk
  host's Home Manager configuration, of xdph's share-picker drop-in: with
  `panels.recording` its `onChange` sets the restart flag, and
  `deskRestartXdph` runs after `onFilesChange` and `reloadSystemd`, reloads
  the user manager, then `try-restart`s xdph; without it, neither exists.
  Then the build reads the `xdph.conf` under the `XDG_CONFIG_HOME` the
  drop-in names and checks it sets the picker (`tests/xdph-restart.nix`).
  Under 1 s.
- `nix build .#checks.x86_64-linux.calendar-export`: exports
  `tests/calendar/fixtures/` (five calendars: a weekly series with an
  EXDATE, a moved and a cancelled occurrence; New York; all-day, multi-day
  and midnight-crossing events; a cancelled event; an empty calendar;
  `GMT±hhmm` and custom zones; a daily all-day series with a cancelled
  occurrence; and `fixE`, one event per alarm shape above, including a
  series whose overrides have their own alarm and none, an e-mail alarm and
  Tokyo) as of 2026-11-15 and compares with `tests/calendar/expected.jsonl`.
  It then exports a changed copy again into the same work directory (a
  calendar and a file removed, two files edited) and compares with a run
  from scratch, and checks that a copy made by an older format is rebuilt,
  that a run with nothing changed leaves a calendar's directory mtime alone
  and that a later edit to an already copied file still reaches the export.
  Last, a calendar with a file that is not UTF-8 and one that is not
  iCalendar must export the same as without them and print the skipped
  count with no file name, and an exported file turned unreadable must drop
  out. No network, no secrets. About 5 s. To regenerate the expected file after an intended
  change, run the built `calendar-export` with
  `CALENDAR_NOW=2026-11-15T10:00:00+00:00`, a khal config from
  `calendar-export.nix` and that file as the output, and review the diff.
- `nix build .#checks.x86_64-linux.calendar-panel`: runs
  `user/quickshell/calendar/queries.js` under node against invented events
  (`tests/calendar/panel/`, written by `make-fixture.js` and
  `make-reminders-fixture.js` there, plus a small export built inline for
  markup in titles and calendar names, unlisted calendars and long
  summaries, and another for the big view: what a day cell shows when its
  events fit or not, the header's week note, and each key's action, its
  move and whether a held key repeats), in London time (the test first
  asserts the zone, so a run in UTC fails rather than pass the
  daylight-saving cases vacuously).
- `nix build .#checks.x86_64-linux.bluetooth-panel`: runs
  `user/quickshell/bluetooth/services.js` and `devices.js` under node
  against invented devices and links (`tests/bluetooth/test-bluetooth.js`):
  service names and questions, kinds, battery tiers, order, the nearby
  filter, low-battery crossings, and what the "uses" lines and glyphs say,
  calls included.
- `nix build .#checks.x86_64-linux.tray-panel`: runs
  `user/quickshell/tray/menu.js` under node (`tests/tray/test-tray.js`): the
  header's name and the entries' check and radio marks, with the button-type
  values read from the installed Quickshell's `quickshell-core.qmltypes`.
- `nix build .#checks.x86_64-linux.common-panel`: runs
  `user/quickshell/common/notify.js` under node
  (`tests/common-panel/test-common.js`): the `gdbus … Notify` arguments it
  builds for the shell's notifications, read back the way gdbus parses them
  (typed and untyped), so that names with quotes, backslashes, newlines or
  the shape of a GVariant value reach the server unchanged. The reader is
  a transcription of glib's parser; the check does not run gdbus. Under 1 s.
- `nix build .#checks.x86_64-linux.osd-brightness`: runs
  `user/quickshell/osd/backlight.js` under node
  (`tests/osd/test-backlight.js`) against sysfs texts: parsing, the level
  against `max_brightness` (none without a usable one), the first read and
  reads in the settle period taken in silently, a change shown, the same
  level again not, an unreadable read ignored, the glyph by thirds. Under
  1 s.
- `nix build .#checks.x86_64-linux.power-panel`: runs
  `user/quickshell/power/power.js` under node
  (`tests/power-panel/test-power-panel.js`) against lines hand-written in
  `desk-power`'s format in `tests/power-panel/fixtures/` (one file per
  panel state) and snapshots changed inline: the battery's state per
  fixture, the bar item, low and critical on both sides of the host's
  limits and from UPower's warning level, the times, the status lines, the
  picker on battery and AC, the charge button's states, a refused command,
  keys and footer hints, the helper missing, stopped or without a
  battery, `unplugged()` (an AC to battery edge only, not the first
  snapshot nor one after a restart) and the reading of `busctl`'s
  `LidClosed` answer. Under 1 s.
- `nix build .#checks.x86_64-linux.power-helper`: runs
  `tests/power-helper/test-desk-power.py` against the built `desk-power`,
  a private D-Bus daemon on which the test plays UPower and tuned-ppd, and
  a fake `hyprctl` and Hyprland event socket for the refresh rate in
  Efficient (its restore's Lua run under Lua 5.5). See
  [Power: desk-power](#power-desk-power).
- `nix build .#checks.x86_64-linux.gamemode-helper`: runs
  `tests/gamemode/test-desk-gamemode.py`: `desk-gamemode.py`'s debounce
  (`Session`: a launch that flickers to zero, a client for 1.5 s, a
  relaunch within the off delay, a lingering client, the end, a restart
  with and without clients keeping `since`) and its reading of the state
  file, then the built `desk-gamemode` against a private D-Bus daemon on
  which the test plays gamemoded and a fake `hyprctl`: the file and the
  `hyprctl` calls through a launch, a relaunch, its own restart into a
  config without `desk_game_mode` (a reload), the end, and gamemoded
  leaving the bus. See [Game mode](#game-mode). About 30 s.
- `nix build .#checks.x86_64-linux.replay-helper`: runs
  `tests/replay/test-desk-replay.py`: `desk-replay.py`'s pure functions (the
  game's window by pid, by an ancestor pid and by class, which candidate
  first; the fallback to the focused fullscreen window on DP-1 and what it
  never takes; the window target; the fullscreen hold; gsr's arguments; exit
  reasons), then the built `desk-replay` against fake `gpu-screen-recorder`,
  `gsr-cli`, `hyprctl`, `pw-play`, `busctl` and `qs` (`tests/replay/fakes/`),
  with the test writing `gamemode.json` and playing Hyprland's event
  socket: toggle with no game (the picker), a save while off, a session
  that waits for the game's window then starts it once, a native game
  found as the focused fullscreen window on DP-1 (not a focused terminal, a
  fullscreen window on DP-2 or a desk window) and a rule's window taken
  before it, a save (the path,
  `seq`, the sound, the card held over fullscreen and sent after), the
  target following the window, off by hand until the next session, a
  session's end stopping its buffer and not a manual one, the window
  closing (a manual buffer stops; the session's waits for the next window
  and starts a new gsr on it), a new request when gsr sets the portal up
  again (with Hyprland not answering), monitors, a failed save, gsr failing
  and failing to start (no request left behind), `seq` kept across a
  restart, the session's buffer back after a restart, and a session ending
  during a save (the save finishes, then the stop). See
  [Recording](#recording). About 30 s.
- `nix build .#checks.x86_64-linux.share-picker`: runs
  `tests/replay/test-desk-share-picker.py`: the window list parsed (bad
  entries skipped), then the built `desk-share-picker` against a fake
  `hyprland-share-picker`: a pending request answered and taken once, a
  stale or broken one ignored, a request for a window not listed cancelled,
  no request (the dialog, with xdph's arguments and the user's config
  home), the desk's window gone (cancel), still there (the dialog after a
  3 s wait, or an `again` request written 1.5 s into it), a new gsr's
  `start` request written into that wait left for the next run, repeated
  starts, and a foreign share while the desk waits for a game (the dialog at
  once). About 10 s.
- `nix build .#checks.x86_64-linux.office-panel`: runs
  `user/quickshell/office/office.js` under node
  (`tests/office-panel/test-office-panel.js`) against invented helper events,
  inline and as lines hand-written in the helper's format in
  `tests/office-panel/fixtures/` (one file per
  panel state; `"@-N"` in a time means N s before the test's fixed now):
  ages, brightness percent and raw values, steps, the row and header texts,
  locks and their footer texts, banners (connecting included), the sockets'
  total, the bar item, the pending, confirmed, not-confirmed (each
  wording) and refused paths, and a device list with no sockets.
- `nix build .#checks.x86_64-linux.office-helper`: runs `desk-mqtt` against
  a Mosquitto on loopback, with `tests/office/test-desk-mqtt.py` playing
  Zigbee2MQTT under invented names and a spy on `#`: retained state at
  connect and "nothing retained", availability and Zigbee2MQTT offline, a
  confirmed and an unconfirmed command, the blind's close, stop and position
  confirmed, socket and malformed commands refused with nothing published,
  the broker dropping and coming back, the broker unreachable at start and
  refusing the connection, a missing config and each way a config can be
  invalid, read-only, a config that names a socket as the light, malformed
  messages of each kind from the broker (ignored, the helper still
  reports), and the network thread dying (broker down, exit status 1).
  About 45 s.
- `nix build .#checks.x86_64-linux.fleet-panel`: runs
  `user/quickshell/fleet/fleet.js` under node
  (`tests/fleet-panel/test-fleet-panel.js`) against `desk-fleet` lines
  hand-written in the helper's format in `tests/fleet-panel/fixtures/` (built from the helper's example
  rows: every chip, the cases the old panel read wrong, actions, GitHub
  error, refusals, long texts) and inline events: order, header, pipeline,
  folding, keys lit, questions, the command each key sends (the switch's
  generation as given), navigation, footers and the bar item.
- `nix build .#checks.x86_64-linux.recording-panel`: runs
  `user/quickshell/recording/recording.js` under node
  (`tests/recording-panel/test-recording-panel.js`) against hand-written
  `replay.json` and `gamemode.json` files in `tests/recording-panel/fixtures/`
  (invented windows and times): the recorder not running, every state
  line and strip, the well, the picker's monitor and window rows, which
  windows the picker lists, from invented windows in the shape
  of `hyprctl clients -j` (`fixtures/clients.json`: helper windows, hidden
  and unmapped ones, the desk's, a game's two windows), O and its hint in
  every state with the folder from the view's input (host.json's), the bar
  item's look and the blink on a new save (never on the first
  reading), every key's command, and the two chords against the binds in
  `user/hypr/bindings.lua`.
- `nix build .#checks.x86_64-linux.tailscale-panel`: runs
  `user/quickshell/tailscale/tailscale.js` under node
  (`tests/tailscale-panel/test-tailscale-panel.js`) against hand-made status
  answers in `tests/tailscale-panel/fixtures/` (invented names, documentation
  address ranges): every panel state (failed calls as stdout, exit code and
  stderr), every line over a state, every chip and second-line combination,
  names, sort and hidden peers, the wording at each boundary, every key's
  decision with the reasons it gives, the bar item for light and full
  answers, and junk input. Under 1 s.
- `nix build .#checks.x86_64-linux.wifi-panel`: runs
  `user/quickshell/network/wifi.js` under node
  (`tests/wifi-panel/test-wifi-panel.js`) against invented networks in
  `tests/wifi-panel/fixtures/` and the module's enum names, copied by hand
  and checked, with `Network.qml`'s four name arrays, against the installed
  Quickshell's `quickshell-network.qmltypes`:
  the section's states, signal tiers, security words, order and the order
  held during a join, the password check, every key and event of the join,
  forget and cancel machine with its effects, footer hints, details, the
  band and channel of a frequency at every edge, nmcli's access point list
  (a hand-written one in `fixtures/nmcli-wifi-list.txt`), the band in the
  rows and the details, and the bar item; a sentinel password is checked
  never to reach state, effects or view. Under 1 s.
- `nix build .#checks.x86_64-linux.fleet-helper`: `tests/fleet/test-desk-fleet.py`
  runs `desk-fleet`'s state model against three real probes cut down to the
  fields it reads (`tests/fleet/fixtures/`) and cases built in the test (every
  chip, the cases the old herdr panel read wrong, next boot unknown, Darwin,
  no GitHub, the command gate), then the built helper against fake `ssh`,
  `comin`, `comin-deploy`, `sudo`, `ghostty` and `gh`: refused commands run
  nothing, a switch here is followed every 5 s until comin is idle, mode over
  ssh, a failing action, a reboot whose sudo wants a password, this machine's
  reboot without sudo, attach, diff, ssh, GitHub failing; a multi-line error's
  `first`; a second run with `--read-only` in which every write is
  refused and runs nothing while probes, diff, ssh and attach still work; a
  helper restarted while an action runs, which refuses a second action on
  that host as busy; and shell text in a host's comin answer, which is
  refused and never run.
  About 50 s.
- `nix build .#checks.x86_64-linux.tokens-helper`:
  `tests/tokens/test-desk-tokens.py` runs `desk-tokens`' pure functions
  (line parsing, the read plan, active time, prices and tiers, folding on a
  real directory tree, day boundaries across both daylight-saving changes),
  then the built helper against invented transcript trees: streaming and
  forked duplicates, an offset falling inside a reply, a truncated last line,
  sub-agent and workflow files (journals, `.meta.json`, `tool-results/` and
  `memory/` made unreadable and never opened), skipped lines, shrunk,
  replaced and deleted files, London and Auckland days, distinct sessions,
  active time read in three pieces, folds kept and re-tried, prices, a first
  run's order and readiness with a page asked too early, SIGTERM mid-sync,
  stdin EOF, the index's mode and columns, a source with no network or
  process code, and no line the helper prints (stdout or stderr) holding
  text from a transcript. About 10 s.
- `nix build .#checks.x86_64-linux.tokens-panel`: runs
  `user/quickshell/tokens/tokens.js` under node in New York time
  (`tests/tokens-panel/test-tokens-panel.js`) against `desk-tokens` answers
  hand-written from the helper's contract in `tests/tokens-panel/fixtures/`,
  and progress events and limits files built in the test: every page's view
  and texts, the figures at API prices, keys, footers, the limits file's
  reading and the bar item, with days that cross the daylight-saving change
  of 1 November 2026; the plan's name and price come from `PLAN` itself.
  Under 1 s.
- `nix build .#checks.x86_64-linux.weather-helper`:
  `tests/weather/test-desk-weather.py` runs `desk-weather`'s pure functions
  against `tests/weather/fixtures/` (forecast and air in Open-Meteo's
  format, the warnings RSS, the radar frame list) and PNG tiles built in the
  test, then the helper built with `testing = true` (requests go to a local
  server, timers scaled) against a Mosquitto on loopback and that server:
  every event's shape, the rounded coordinates, the region never in a
  request, the fixed radar block, the unsupported-zoom picture refused,
  `dry`, `linkquality` (present, absent, not a number, out of 0–255), the
  retry back-off, the broker lost and back, nothing published,
  and no settings value in any output. The installed build has no test
  flags. About a minute.
- `nix build .#checks.x86_64-linux.weather-panel`: runs
  `user/quickshell/weather/weather.js` under node in London time
  (`tests/weather-panel/test-weather-panel.js`) against helper lines
  hand-written in the helper's format in `tests/weather-panel/fixtures/`
  (`"@-N"` in a time is N s before the test's now) and inline events: every
  threshold on both sides (the sensor row's battery and link bands
  included), the forecast and radar pages' views, the bar
  item, every key and the held-key rule, the footer after R, the errors
  (a settings error outranking a stopped helper), and the clock change of
  25 October 2026. Under 1 s.
- `nix build .#checks.x86_64-linux.weather-art`: runs
  `user/quickshell/weather/paths.js` under node
  (`tests/weather-art/test-weather-art.js`): the Web Mercator projection the
  radar map places the coast and the ring with (the origin, Greenwich in the
  block, the inverse, metres per pixel), the sky scene's layout being the
  same for the same seed, and the rain lines' phase groups. Under 1 s.
- `nix build .#checks.x86_64-linux.system-panel`: runs
  `user/quickshell/system/decode.js` under node (`tests/system/test-system.js`)
  against invented gpu_metrics blobs (both layouts, unfilled fields, the
  throttle word) and `/proc`, sysfs, `df` and LACT texts: CPU busy time,
  memory, the uplink and its bytes, disk counters and volumes, the PCIe link
  state, AER counts, the LACT fan line, heat levels and the figures' format.
- `nix build .#checks.x86_64-linux.mbp16-machine`: runs
  `user/quickshell/system/mbp16.js` under node
  (`tests/system/test-mbp16.js`): which displays the MacBook Pro 16 drawing
  draws and where, the "+N" label, the wisps' speed, drift and dash offset
  (a 20 Hz step under half the dash period at 5776 rpm), and the paths as on
  the options page. Under 1 s.
- `nix build .#checks.x86_64-linux.system-profile`: runs
  `user/quickshell/system/profile.js` under node
  (`tests/system/test-profile.js`). BrightFalls' frozen description
  (`tests/host-files/brightfalls/host.json`) must give the discovery script,
  every read (file, level, rate, eGPU gate) and the df mounts recorded in
  `tests/system/fixtures/brightfalls.reads.json` from the panel before it
  took a description, with the card and without, and the same hover rows,
  texts and bar temperatures. NightSprings-NixOS' description against
  invented discovery output (SMC labels, the NVMe's namespaces) and GPU
  files in the real formats: channels by label and prefix, what is read at
  each level, no amdgpu, EPP, LACT or alarm file, the GPU's figures without
  its unknown counters, "–" for what is not read. The CPU section's thread
  bars (`threadBars()`): NightSprings-NixOS' kinds grouped E | P0 | P1 with
  their roles, hover texts and legend; BrightFalls' description, and
  clusters with no kind, give one flat row coloured as before (purple, pink
  above 80 %).
- `nix build .#checks.x86_64-linux.display-layout`: runs
  `hosts/BrightFalls/display-layout.sh` against a fake `hyprctl`
  (`tests/display-layout/run.sh`): usage, the DP-1 and DP-2 rules matching
  BrightFalls' generated `host.lua`, restore with nothing to do, after a lost monitor, with the
  capture card on, after a reload that does not parse (direct rules) and
  when nothing comes back (exit 1, layout kept), an eval error, and
  `single`: the command's arguments and status, DP-2 off while it runs, the
  restore and the workspaces put back when it ends, is killed or
  single-monitor itself is terminated, a nested call, and no Hyprland.
  About 1 s.
- `nix build .#checks.x86_64-linux.hypr-config`: lays `user/hypr/`,
  `user/desk/`, `defaults/hypr/` and BrightFalls' generated `host.lua` out
  as installed, then again with NightSprings-NixOS' (which loads
  `internal.lua`), and runs `Hyprland --verify-config` on `hyprland.lua` and on
  `rescue.lua` and `theme.lua` alone, checks that `hyprland.lua` reaches
  those three at their installed paths (it loads them through `pcall`, so a
  missing one is silent), and that it is accepted without `host.lua`
  (`tests/hypr/run.sh verify`). A misspelt key name in a bind
  fails it (`Unknown key`); a mouse button code out of range does not.
  With each `host.lua` it also lays out the login screen's Hyprland config
  as `desk-greeter` installs it (`tests/greeter/hypr.sh`): accepted, every
  file it requires and `host.lua` loaded (an error planted in each fails
  it), and no bind but Ctrl+Alt+BackSpace and the lid switch's, no command
  but `desk-greeter-shell`.
  About 1 s once Hyprland is in the store. Not in CI (see above).
- `nix build .#checks.x86_64-linux.greeter`: the login screen's library
  (`quickshell/greeter/greeter.js`) under node (`tests/greeter/test-greeter.js`):
  the field's monitor; greetd's events in the orders Quickshell delivers
  them (right and wrong passwords, Enter before the prompt, a cancel's stray
  success not taken as a ready session, visible prompts refused); the notes.
- `nix build .#checks.x86_64-linux.desk-greeter`: `desk-greeter` and
  `desk-greeter-shell` against fake Hyprland, `hyprctl`, `qs`,
  `systemd-cat`, `desk-kvm` and `tuigreet` (`tests/greeter/run.sh`): tuigreet
  starts when the screen never answers `ready`, has no monitor, crashes
  after ready, or Hyprland fails or ends, or there is no runtime directory;
  not after `launched`, nor on greetd's SIGTERM; the KVM hub's state file at
  the start and `desk-kvm back`/`away` as it comes and goes. About 50 s.
- `nix build .#checks.x86_64-linux.desk-kvm`: runs `tests/desk-kvm/run.sh`
  against a fake `hyprctl`, `sleep` and sysfs: `away` with the hub gone,
  there, or another device or product at its port; `back` in order (3 s,
  `back()`, 3 s, `off()`, 1 s, `on()`, each once), the hub gone again in
  each wait, no Hyprland; `start` with the hub (the instance restarted, no
  `back()` of its own, a stale `desk-kvm-on` removed; then the instance's
  `back` and `away`) and without it; with `DESK_KVM_REPROBE`, the reprobe
  unit between `back()` and `off()`, a failing unit logged, none once the
  hub is gone; usage. Under 1 s.
- `nix build .#checks.x86_64-linux.desk-typec-reprobe`: runs
  `tests/desk-typec-reprobe/run.sh` against a fake sysfs, device tree, tipd
  debugfs and `sleep` (three controllers, two display pipelines): a held
  port rebound once; none while the KVM is away (hub absent, another device
  at its port, the away file, hub or user not given, unknown user, the
  switch leaving during the 3 s check), one when the hub is back; no rebind for an HPD rise the driver saw, HPD low, no
  DP, no partner, the charger's port, a USB device behind the port, an
  unreadable or missing power supply, unresolved USB wiring, unreadable
  debugfs, within the rate limit; no mapping for a missing DP connector,
  pipelines disagreeing, a missing endpoint, a connected connector without
  a partner, misnumbered connectors; `watch` logging only changes, and once
  while away. Then the charger, KVM-away and rate-limit cases against copies
  without the power guard, the KVM gate and the rate limit, which must
  fail.
- `nix build .#checks.x86_64-linux.hypr-internal`: runs `hypr/internal.lua`
  under Lua 5.5 against a model of Hyprland 0.57's monitor and workspace
  handling (a removed monitor still listed but off, a rule applied at the
  next frame, `FALLBACK` with no monitor on, a reload; empty workspaces
  destroyed with their monitor, the id a monitor with none opens, a
  workspace taken back by its monitor or its rule, the gap that leaves, the
  switches `workspace.active` reports) through hotplug cases: login
  docked and undocked, the KVM taking both externals at once, one at a time,
  an external back while the panel is on, only the Dell, only the ASUS, the
  dock unplugged, a reload docked and undocked, an unplug before a rule took
  effect; and the workspaces: the 2026-11-30 07:46 takeover (1 and 6 empty,
  which Hyprland left on a new 12), after switches, with windows on three
  workspaces, both back again, a switch on the panel not remembered. With
  `hypr/kvm.lua` and `hyprctl eval` as `desk-kvm` sends it (externals off by
  their rules, still listed, a fake DRM view): the KVM away with hot-plug
  held and with a clean drop, the externals back before the hub, the
  return, with windows, one external left dark (turned off and on once),
  `off()` while away, the hub gone between `off()` and `on()`, a reload
  while away and after the return, the session's start with the ASUS dark
  and with both lit, and while away: with hot-plug held and no EDID (the
  externals off by connector name, with and without the state file at
  load), then the return with and without the EDID back, and with a clean
  drop, then the return; with the lid (logind's answer faked, the switch
  binds fired as Hyprland fires them): closed undocked (the panel off,
  `FALLBACK`), closed and opened on 3 with and without a window, closed and
  opened docked, closed then the KVM away with hot-plug held and with a
  clean drop, then opened after a switch to 7, the KVM away and back while
  closed, docked while closed, the session's start closed undocked and
  docked, a reload closed undocked and docked, and the binds after a
  reload; with `lidLock` (a stand-in `online` file the cases write or
  remove): the lock started before the panel goes off on battery, none on
  AC or without `lidLock`, a missing file locking, none on opening, docked
  on battery locking; `wanted()` with the lid closed, the reading of
  `busctl`'s answer and of the `online` file; and `kvm.lua`'s `dark()` and sysfs reader alone. Each
  case checks the rule changes made and the monitors left on, and the
  workspace cases what each monitor shows and holds
  (`tests/hypr/internal.lua`). Under 1 s.
- `nix build .#checks.x86_64-linux.bar-workspaces`: `common/workspaces.js`
  under node: workspaces by connector, by `desc:` prefix, a connector key
  first, none without a description, all of them on the built-in panel
  (`tests/bar-workspaces/`). Under 1 s.
- `nix build .#checks.x86_64-linux.bar-items`: `common/bar.js` under node:
  each panel item's left, right and middle click, its tooltip lines and the
  cheat sheet's Bar group; each item's chord against its bind in
  `hypr/bindings.lua` (toggling its IPC target, under the same gate as the
  item); Super+R bound once across `bindings.lua`, `rescue.lua` and
  BrightFalls' `host.lua`; `Bar.qml` taking every item's buttons and clicks
  from the module, with no middle click (`tests/bar-items/`). Under 1 s.
- `nix build .#checks.x86_64-linux.hypr-gamemode`: runs `hypr/gamemode.lua`
  under Lua 5.5 against a recording `hl`, with BrightFalls' and
  NightSprings-NixOS' `host.lua`: what a config load does with an active,
  inactive, missing and broken state file, `desk_game_mode.on()` (animations
  and blur only, no monitor rule), and nothing on a host without `gaming` (`tests/hypr/gamemode.lua`). Under 1 s.
- `nix build .#checks.x86_64-linux.hypr-theme`: runs `theme.lua` under Lua
  5.5, with no Hyprland, against the shipped `theme.json` and broken ones
  (alpha, short and named colours, blank fonts, unknown keys, an escaped
  quote, a truncated file, no file, no `XDG_CONFIG_HOME`)
  (`tests/hypr/run.sh theme`). Under 1 s.
- `nix build .#checks.x86_64-linux.quickshell-lint`
  (`tests/quickshell-lint/`): lays `user/quickshell` out as Quickshell's
  scanner does (a `qmldir` per directory, module `qs.<dir>`, `singleton`
  from `pragma Singleton`) and runs Qt's `qmllint` on every QML file with
  Quickshell's installed type files; then checks every `qs ipc call` in
  `bindings.lua`, `rescue.lua`, BrightFalls' generated `host.lua` and the QML against the `IpcHandler`s (the
  target and function exist, the argument count matches, every handler
  parameter has a type Quickshell carries, no target is declared twice);
  then checks every `.qml` and `.js` file for a call to a
  built-in method that node has and Qt's JavaScript engine does not
  (`builtins.js`: `Array.prototype.flat`, `.at`, `String.prototype.replaceAll`,
  `Object.fromEntries` and the like, measured by running `v4/` through
  `qmltestrunner`, not listed; a method name the files define as a function
  themselves, `at` and `anchor` today, is not checked);
  then plants eighteen faults in copies and fails if any of them passes.
  About 10 s.
  - Catches: syntax errors, an unknown `qs.` import, component or `.js`
    file, a misspelt id, Qt or Quickshell property or singleton member, a
    bind or QML call to a missing target or function or with an argument
    too many, an untyped IPC parameter, a built-in method Qt's JavaScript
    lacks (which the panels' node tests cannot see).
  - Cannot catch: anything at run time (binding loops, JS errors inside
    functions, wrong values or logic, layout, a process that fails to
    start); members read through an outer id inside a delegate (the files
    have no `pragma ComponentBehavior: Bound`, so `root.opne` there passes
    while a misspelt id does not); members of the types the allowlist
    accepts broadly (`screen`, `UntypedObjectModel` values, `margins.*` in
    `Bar.qml`, `Notifications.qml` and `Osd.qml`, the popup anchor in
    `system/Temperatures.qml`); which process an IPC call reaches, calls
    from outside the repository, and argument types; the `.js` libraries'
    own code (the node checks cover their logic). Quickshell's `//@ pragma
    Internal`, `.qml.json`, `//@ if` and hand-written `qmldir` files are
    not reproduced (none is used); one would make the check misreport, not
    pass.
  - Reading a failure: `file:line:col: message [category]` for `qmllint`
    (paths relative to `user/quickshell`), `ipc: file:line: …` for the IPC
    part, `FAIL <plant>` when the check stopped catching a fault class, and
    `allowlist line N matches no warning (remove it)` when an upstream gap
    has closed.
  - Accepted warnings are in `tests/quickshell-lint/allowlist`: one regex
    per line, matched against `file: message [category]` plus the first
    line of qmllint's first suggestion (for "Unqualified access", the
    identifier in quotes after the message), anchored, narrowed to the type
    and member (and the file when the cause is local), with a comment naming
    the upstream gap or qmllint limit. No `// qmllint disable` in the QML.
    After a Quickshell or Qt update, delete the lines reported unused and
    check each new warning against the new `.qmltypes` before allowing it.
- `nix build .#checks.x86_64-linux.desk-unlock`: runs `desk-unlock.sh`
  against fake `hyprctl`, `systemctl` and `pkill`
  (`tests/desk-unlock/run.sh`): a crashed lock cleared at once, a stuck one
  stopped, a hung one refused, killed through its unit and cleared on the
  second try, one outside its unit killed by command line (the pattern
  matching the lock process alone, not the shell or an editor on
  `lock.qml`), one nothing frees, and no Hyprland. The fakes' wording is
  invented; the real `hl.clear_crashed_lockscreen()` refusal has not been
  seen. Under 1 s.
- `nix build .#checks.x86_64-linux.bluetooth-agent`: runs `desk-bt-agent`
  against two private `dbus-daemon`s, with `tests/bluetooth/test-bt-agent.py`
  playing BlueZ on one and PipeWire's telephony service on the other under
  invented addresses: registration as the default KeyboardDisplay agent,
  each request (confirmation accepted and refused, passkey, PIN, service,
  the two display requests), a cancel while a request is open, stale and
  malformed answers, the links at start and as transports, media control,
  PAN and RSSI change, hands-free links and call audio, the telephony
  service leaving and coming back, Release, and stdin closing (unregister,
  `exit`). Under 1 s.
- `nix build .#checks.x86_64-linux.audio-output-cycle`: builds
  `audio-output-cycle` (Super+Shift+O,
  `modules/nixos/desk-audio/audio-output-cycle.nix`) against
  fake `pw-dump`, `wpctl` and `notify-send` and runs it
  (`tests/audio-output-cycle/run.sh`): the order stereo, surround A,
  surround B and back, a default outside the cycle, a missing surround sink
  skipped, only stereo, no DAC, and the notification replacing the last
  one. Under 1 s.
- `nix build .#checks.x86_64-linux.desk-noise-filter`: builds
  `desk-noise-filter` (the audio panel's N) against a fake `pw-dump` that
  reads an invented graph from a file and a fake `systemctl` that plays the
  unit on it, taking the filter's source out and putting it back on the
  state file's target (`tests/desk-noise-filter/`), and runs it (`run.sh`):
  status changing nothing, with and without the unit; on, saving the target
  and its positions (SPA JSON, a JSON array string, mono, none) in the
  runtime directory and restarting the unit; the file not rewritten when
  unchanged; toggle moving, turning off by the running filter's target and
  not the file's, by the file's while the unit is starting with no source
  yet, and on again over a failed unit; a filter running on a microphone that is
  gone; off; names that are no microphone (missing, the filter's own
  source, another smart filter, a sink, a stream) refused with the state
  untouched; malformed state files; a failing `systemctl`, a failing `reset-failed` that
  does not stop the restart; PipeWire down;
  and the usage exits. Under 1 s.
- `nix build .#checks.x86_64-linux.desk-maicord`: builds `desk-maicord`
  (Super+Ctrl+M and Super+Ctrl+D) against a fake `busctl`
  (`tests/desk-maicord/busctl.sh`) and runs it beside a process whose
  executable is named `MaiCord` (`tests/desk-maicord/run.sh`), with menus
  hand-written in busctl's JSON in `tests/desk-maicord/fixtures/`: the
  usage exit, maicord not running, another app's tray name never asked, a
  `MaiCord` item whose `Id` is not `maicord` never clicked, mute and deafen
  clicking ids 3 and 4, `status` clicking nothing, an entry found by its
  label at another id, and a missing entry (exit 1). The fixtures follow
  maicord 0.8.5's menu; nothing here talks to a real maicord. Under 1 s.
