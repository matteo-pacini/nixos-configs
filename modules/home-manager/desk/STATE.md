# The desk: state and open work

What is built, what is proven on real hardware versus only with simulated
data, and the open work, for the BrightFalls Hyprland session and its
Quickshell shell. `git log` on this file dates each entry. How to work on
the desk is in [AGENTS.md](AGENTS.md); what each piece is, in
[README.md](README.md).

**Built and on `master`:** the session under UWSM, the config links and the
reload after a switch, the palette, launcher (apps, calculator, emoji), bar,
notifications (critical ones above fullscreen), OSD, cheat sheet, session
menu, polkit dialog, network panel with speed test (two providers), audio
panel (the DAC stack, per-program rows and levels, inputs, no-signal flag),
clock and calendar (sync, export, reminders, digest), system panel,
Bluetooth panel with pairing agent, lock screen with a recovery command,
tray right-click menus drawn by the shell (`tray/`), office panel (light,
blind, sockets' power through `desk-mqtt`; live, not read-only), fleet panel
(Super+G: each host's system, comin, next boot, one chip, and switch, boot,
mode, reboot, diff, ssh and output through `desk-fleet`; `readOnly: false`,
live as deployed), Tailscale panel (Super+V:
this computer and every device in the tailnet, read-only), Wi-Fi in the
network panel (radio, scan, join, forget, the password modal, the bar mark;
the radio off at every boot through `wifi-radio-off-at-boot` in
`hosts/BrightFalls/networking.nix`), token panel (Super+U: Claude Code
usage through `desk-tokens` and the plan limits from the status line's file,
read-only), weather panel (Super+H: sky, figures, warnings, hours, days, air
quality and the outdoor sensor's battery and link row, and the radar page
on M, through `desk-weather`).

**Recording settings in the shell** (README, "Recording" and "Recording
panel"): length, codec, rate mode, bitrate or quality, file and microphone
move from Nix to a Settings page behind E; desk-replay keeps them in
`~/.local/state/desk/replay-settings.json`. gsr always holds 10 min and a save
keeps the chosen length; the encoder settings change only while nothing
records. Simulated: desk-replay against fake gsr, gsr-cli and hyprctl
(`replay-helper`), the picker's output answers (`share-picker`), the panel's
decisions in node (`recording-panel`), the Settings page drawn offscreen
with nixpkgs Qt. Checked by hand on NightSprings-NixOS: its gsr lists only
`h264_software` and no KMS monitor (the display controller has no render
node); a 15 s portal capture of eDP-1 with CPU H.264 at 40 Mb/s held 60 fps
on about 3.9 of its 10 cores. Seen on BrightFalls from `testing-BrightFalls`:
the codec list (H.264, HEVC, HEVC 10-bit) and both monitors for KMS; gsr
started on a game's window through the portal and on DP-1 through KMS with
the new command line, the microphone track included; the reload loading
the new panel; a setting changed from the panel and kept; a save. Seen on
NightSprings-NixOS from `testing-NightSprings-NixOS`: the reload, choices
of `h264_software` with CBR and QP only, no KMS monitor; `desk-replay start
monitor:eDP-1` captured through the portal with desk-share-picker answering
(no dialog), CPU H.264 on about 4.1 cores, and a save of 18.45 s at
3456×2160 and 60 fps. Not done: a clip cut to the chosen length (each save
came before the buffer held the length); a length change while recording.

**The login screen** (README, "Login screen"), replacing tuigreet after a
logout, on both desk hosts. Simulated: `greeter.qml` in a headless sway
(two 2560x1440 outputs, then one 3456x2160 at scale 2) against
a stand-in greetd: the field on the origin output, a wrong then a right
password, `start_session` with the session's command, `launched` written,
the power menu armed; `desk-greeter`'s fallbacks against fakes (the
`desk-greeter` check). Checked: the config with each host's `host.lua`
(`hypr-config`). Not done: any run under the real
greetd, Hyprland as the greeter user, the real monitors, lid and KVM, the
real PAM delay, tuigreet taking over on VT 1.

**The shell's reload after a switch** (README, "Activation"). Proven on
real hardware: a switch replaced the three links, `home-manager-matteo`'s
journal showed `desk-reload: quickshell: reloaded`, and the shell loaded
from the read-only tree with no error; the owner locked and unlocked from
it, with Super+L and with the session menu's Lock row. The answer check
(`reload()` answers `reloaded`, and `desk-reload` asks again until it gets
that) is simulated by the `desk-reload` check's fake `qs`; asking again
after the real shell refuses the call is expected only, as no one has
looked.

**To do at the next deploy:**
- The plan-limit writer (`modules/home-manager/herdr/scripts/claude-limits.sh`)
  changes only at the switch. After it, each window in
  `$XDG_RUNTIME_DIR/desk/claude-limits.json` has `evidence_at` and `kind`.
  Until then the token panel's weekly row says `as of` the old writer's last
  rewrite.
- Weather: nothing to undo by hand (there is no stand-in). After the switch
  `desk-weather` is on PATH and reads the `shared/weather` secret; the
  bar's weather item should show the outdoor temperature within a minute or
  two. Until the owner has seen that, everything with the real helper is
  expected only.
- maicord's binds (Super+Ctrl+M, Super+Ctrl+D): one `hyprctl reload`, then
  `hyprctl configerrors`, if the running Hyprland has not loaded them.

From the token panel's deploy, done or not by now, no report says:
- One `hyprctl reload` (then `hyprctl configerrors`) for Super+O, Super+G,
  Super+V and Super+U, if the running Hyprland has not loaded them; the
  cheat sheet lists "Tokens" in the Session group once it has.
- `~/.config/mako/` is left over from before the shell was the notification
  daemon; delete it.
- `systemctl --user restart quickshell`, if the shell has not started since
  `shell.qml` lost `//@ pragma UseQApplication` (pragmas are read at startup
  only); then check its log is clean.

**Never tested:**
- maicord's mute and deafen binds (`custom.desk.maicord`, BrightFalls;
  README, "maicord"): simulated only, by the `desk-maicord` check (a fake
  `busctl` answering with menus hand-written from maicord 0.8.5's source);
  expected only, as config logic: `hypr-config` accepting BrightFalls'
  `host.lua` with the gated binds. Never run against the real maicord: its
  tray name and `GetLayout` reply (Mute 3, Deafen 4), a press toggling
  mute or deafen focused, unfocused and hidden to the tray, how soon
  `toggle-state` reads back the new state, and nothing happening while
  locked or under a window that inhibits shortcuts.
- NightSprings-NixOS' built-in panel (README, "Built-in panel"): simulated
  only, by the `hypr-internal` check's model of Hyprland's events, and
  `hypr-config` accepting its `host.lua`; the bar's `desc:` matching and all
  ten workspaces on the panel only under node. Seen once on the machine
  (2026-11-30): a KVM switch away lit the panel, on a new workspace 12; the
  workspace choice made since (taking over and handing back) is simulated
  only. Never seen: a KVM switch back, the dock unplugged, login docked, a
  reload.
- NightSprings-NixOS' lid (`custom.desk.lidSwitch`; README, "Built-in
  panel"): simulated only, by the `hypr-internal` check (logind's answer
  faked, the switch binds fired by the model), and `hypr-config` accepting
  the binds. Proven on the machine before it was built (2026-12-01, a
  read-only capture): one `SW_LID` event per close and open on `Apple SMC
  power/lid events`, logind's `LidClosed` following within ~35 ms, and the
  panel left lit under a closed lid. Expected only, read in Hyprland 0.57's
  source: the binds firing on those events, under the lock and with keys
  held; a login with the lid closed and no external running with no output
  at all. Never seen: the panel going off and on with the lid, docked or
  not, a reload or a login with the lid closed.
- NightSprings-NixOS' lid lock (`custom.desk.lidLock`; README, "Built-in
  panel", "Lock on the lid"): simulated only. The lid side by the
  `hypr-internal` check (a stand-in `online` file, the lock recorded before
  the panel goes off), the unplug edge by `power-panel` under node.
  Expected only, read in Hyprland 0.57's source: `hl.dsp.exec_cmd` from a
  switch bind spawning the command, and the lock taking the session with no
  output on. Never run: the `online` file read on the machine, the lock
  starting on a real lid close, its face on eDP-1 when the lid opens,
  `PowerShared`'s busctl read and lock on a real unplug, UPower's
  `OnBattery` against the `online` file.
- NightSprings-NixOS' KVM switch (README, "KVM switch"): seen by hand
  only, before it was built (2026-11-30): the hub at `5-1` goes on a switch
  away when the displays stay connected, `hyprctl eval` turning an external
  off lit the panel, and turning it on again after the return lit the Dell.
  The udev rule, the units, `desk-kvm` and `kvm.lua` are simulated only
  (`hypr-internal`, `desk-kvm`). Unproven: that a toggle lights a monitor
  the display controller left dark at boot. Seen (2026-11-30): after a
  switch with no Hyprland reload every `desk_kvm` call failed on the nil
  global, and after a manual `hyprctl reload` `desk-kvm away` worked;
  `desk-kvm`'s own reload in that case is simulated only (`desk-kvm`).
  Seen (2026-11-30): a session started while away, with hot-plug held,
  left both externals on with no description (no EDID), the panel off, on
  workspaces 11 and 12; turning such outputs off by connector name is
  simulated only (`hypr-internal`).
- NightSprings-NixOS' Super+Ctrl+3 to 6 (`custom.desk.screenshotKeys`):
  only a recorded Lua call trace and `hypr-config` accepting its `host.lua`;
  never pressed, nor seen on its cheat sheet.
- NightSprings-NixOS' brightness keys and brightness OSD
  (`custom.desk.backlight`): a recorded Lua call trace of `bindings.lua`
  with its `host.lua` (the two binds, nothing else changed; BrightFalls'
  trace unchanged), `hypr-config` accepting its `host.lua`, `host-files`,
  `quickshell-lint`, and `osd/backlight.js` under node (`osd-brightness`).
  Expected only, read in the kernel source at Aurora's pin: the backlight
  core's inotify event on `actual_brightness` after every write, and
  `brightness` holding the new level by then. Never pressed, never seen:
  F1 and F2 sending the keysyms, brightnessctl through logind before the
  udev rule has acted (before a reboot), the OSD on the machine.
- The final lock build (self-release removed) locked for real; the lock
  before sleep; `desk-unlock`'s fallback for a hung lock process (simulated
  only, in the `desk-unlock` check).
- A game under Hyprland (Proton fullscreen on the RX 6800 XT with two
  monitors has open upstream freeze reports); locking over a game;
  critical notifications over a real fullscreen window.
- Suspend: the eGPU does not come back from it.
- Bluetooth keyboards (type-a-code pairing), LE devices, a real low-battery
  device.
- A real microphone hang with the no-signal flag (simulated only).
- The noise filter on one input (README, "The noise filter"). Proven on
  real hardware, by the user, only DeepFilterNet itself at the unit's
  settings, in a stand-alone A/B on BrightFalls (not this unit, panel or
  helper). Simulated: `desk-noise-filter` by its check (fake `pw-dump` and
  `systemctl`), the conf by `noise-filter-conf`, and in desk-vm on both
  hosts' VMs the real unit, patched plugin and helper on test tones: the
  chip on the filtered row (the default, another input, none while off or
  on a removed input), the footer's on, off and here, a move by fixture, a
  level through the filter on a stereo fake. Not shown by the fakes: a
  meter through the filter on a mono input (the mono fake does not meter at
  all, and its one channel does not always stick). Expected only: the unit
  on the hosts (its stop and start with `pipewire.service`, a restart after
  a crash, the start limit), N pressed for real, "heard by" through the
  filter, a device-volume microphone's meter through it, Asahi's
  `effect_output.j316-mic` as a target, the "Noise filter" entry in
  maicord's list, a move while maicord records, and two N presses within
  the unit's restart on a real host (simulated only, in the check).
- Tray menus: running a real entry, real pointer hover, a real application's
  submenu, check or radio entries (none of the tray apps here has them; a
  fixture showed them), and a menu changing while open.
- Office panel: the user verified, with the real light and blind, the light
  on and off, brightness by keys and by mouse, the blind up, stop, down and
  to a position, and that the sockets are not clickable. Never seen for real
  (simulated with hand-written helper lines, and node-tested): the broker lost,
  Zigbee2MQTT offline, a device offline, a command not confirmed.
- Fleet panel: seen for real only read-only, by an agent (the real fleet's
  rows, the bar item with its count and dim, a switch sent with the row's
  generation and refused, A with no session, F5, T and D on this computer,
  the helper-not-found line). Fixtures and node only: every chip, the
  questions and the mode chooser, an action running, ok, failed and the
  sudo message, the GitHub banner, long texts. Never done: real key presses
  and clicks, Super+G in a reloaded session, O, and any real switch, boot,
  mode change, reboot or attach to a real session; the user's first switch
  is the first. The helper's actions are proven only against fakes
  (`fleet-helper`).
- Tailscale panel: seen for real only Running, with an agent's real keys
  (F5, J, K, Home, End, Enter, Y, 2, Esc, T on Nexus). Every other state,
  overlay and chip is simulated with fixtures; O, the arrows and Super+V in
  a reloaded session not done.
- Wi-Fi: simulated only, through a data override in the live shell since
  removed: all twelve designed states, the password modal, the bar's three
  cases, and every key and event sequence (driven through the panel's key
  function, not real key presses). Seen for real only `No Wi-Fi device.`
  before the driver was enabled. Never done: a real radio toggle, scan,
  join, wrong password or forget; real key presses in the panel; the modal
  with keyboard focus; the 30 s watchdog firing on its own. Upstream
  Quickshell has open crash reports around toggling the radio and access
  points coming and going; whether 0.3.2 has them fixed is not confirmed,
  so the first W is also the first test of those.
- Token panel: seen for real by an agent, with the real helper on a scratch
  index (the first read's progress, every page from real answers, no helper
  after closing) and the bar item on the real bar with a scratch limits
  file. Simulated with a stand-in helper and keys over a temporary IPC
  target: every page state, every key and the keys that must do nothing,
  long names eliding, the helper missing, stopped and recovering, the limits
  watch (directory and file created after the shell started, replaced by
  rename), no helper process after every close, the figures at API
  prices on every page (unpriced and partly unpriced, the widest figures, S
  in both orders) and every page from a helper without cost fields. Never
  done: real key presses and clicks, the window with real keyboard focus,
  Super+U in a reloaded session, the limits file written by a real Claude
  Code session, the figures from the real helper's answers.
- The sweep's fixes (2026-11-17): live and loading cleanly (the agent's
  check of the log). Seen for real by the user at the keyboard, 2026-11-17,
  and nothing wider: M held in the audio panel mutes once; R in the session
  menu arms once, then Esc; Super+K over the open system panel closes the
  panel; the network footer's Enter and Esc labels; the token panel's `as
  of` time and the line after R. Expected only, from the code and the
  checks: the OSD's Bluetooth glyph from the state; outside names drawn
  as plain text (bar, OSD, notification cards, the calendar, network,
  audio, office, system, Bluetooth, launcher and polkit panels, the speed
  test); the one notification sender (`common/notify.js`) in the Bluetooth,
  no-signal and reminder notifications; the office panel with no sockets;
  the token helper's stderr in the log, its back-off and a close before it
  started; reminders sent once; slow sensors read at most every 10 s; the
  logind watch restarted after it ends; the fleet spinner; a held key
  acting once except the moving keys in the other panels and modals; the
  other centred modals closing the drop-downs; the speed test reading the
  route when the chooser opens, and a cancelled run's end ignored; wrapping
  in the wired details, Nix labels and speed-test failure; Audio's footer;
  the polkit field cleared on hide; Office's release only after its own
  press; `R refresh counts`; the bar's weekly figure from the new limits
  writer, which is not live until the switch.
- Power panel and battery item (NightSprings-NixOS only, `custom.desk.power`):
  built and checked only (`power-panel` under node with hand-written helper
  lines, `quickshell-lint`, `hypr-config` with the gated Super+P,
  `host-files`); never loaded, seen or keyed. Every
  real state (the hold at the limit, a top-up and its revert, low and
  critical on a real drain, the AC switch greying the picker) waits on the
  hardware.
- Weather panel: seen for real only `The weather helper is not installed
  (desk-weather is not on PATH).` with the bar's dimmed `–°`, the helper's
  back-off, and Super+H bound. Simulated, in a no-focus preview with
  hand-written helper lines and keys passed in by an agent: every designed
  state of both pages, the errors, the footer after R, the bar item's
  states, radar frames stepped and played (real RainViewer tiles from a
  sample, a dry frame of transparent tiles), and the motion's cost. The
  helper is proven only against fakes (`weather-helper`). Never done: the
  helper with the real secret, broker, sensor and services; a real radar
  load; real key presses and clicks; the panel with real keyboard focus; W
  opening a real warning page; the panel over a game.
  The outdoor sensor row, the empty label over the sensor's figure, the
  source line without the sensor and `Fetching the radar…` until a frame or
  an error: node-tested (`weather-panel`, every band on both sides of its
  boundaries), `linkquality` in the helper's `sensor` event tested against
  a loopback broker (`weather-helper`), and the row's twelve states drawn
  offscreen from `weather/Preview.qml` and checked against the design. Not
  seen in the live panel, nor with the real sensor's link quality; whether
  its figures fall in useful bands is expected only.
- Bar interactions (README, "Bar interactions"): left click opens each
  item's panel, right click its quick action (Audio mute, Bluetooth power,
  Recording `desk-replay toggle`, Office light), no middle click, Super+R for
  the recording panel, the tooltips, System's card footer and the cheat
  sheet's Bar group. Tested: `common/bar.js`, the chords against
  `bindings.lua` (gates included) and `Bar.qml`'s wiring under node
  (`bar-items`); `quickshell-lint` and `hypr-config` accept the change.
  Seen only in BrightFalls' desk-vm (headless, fixtures), with the
  tooltips opened through a temporary IPC hook since removed: the Audio,
  Bluetooth, Recording and Calendar tooltips, none while the audio panel is
  open, System's card with `Super+Y panel`, the cheat sheet with Recording
  on Super+R and the Bar group (52 of 52). Never done: a real pointer
  (hover timing, a click of any button), Super+R in a reloaded session, the
  filter matching the Bar rows, NightSprings-NixOS' bar (Power's tooltip),
  Bluetooth power and `desk-replay toggle` from the bar. Office's right
  click switches the real light: never without the owner's eyes; the owner
  presses it first, including its no-helper and locked cases.
- Calendar big view (Super+Shift+C, F from the drop-down): built and
  checked only (lint, verify-config, node); never loaded, seen or keyed
  live; the blur and the dim never seen.
- Most pointer and key input was driven by the user, not by agents; whatever
  a report lists as expected still is.

**Not built:**
- Friendly launcher category names, scrolling for panels taller than the screen (the audio panel runs
  off the bottom with many programs).

**Code follow-ups** (estimates for one agent working live; the ones that
change what the user sees need the user's look first):
1. **Pure logic out of QML into node-tested `.js`** (1 to 3 h a library):
   - Network's wired half: the nmcli, route and duplex parsers
     (`Network.qml:915-957`), the `speedtests.jsonl` reduction, written
     twice (`:540-552`, `:969-990`), `age()` (`:482`), the gauge scale.
     Wi-Fi's decisions are already in `network/wifi.js`.
   - Audio: `facts()` and `details()` (`Audio.qml:226-290`), whose verdict
     rules are written twice, and the path text.
   - Cheatsheet: grouping, keycaps and column balancing
     (`Cheatsheet.qml:58-164`).
   - Bluetooth: `codecName()` and `rowSub()` (`BluetoothPanel.qml:378-435`)
     into `bluetooth/devices.js`. `details()` stays: it reads PipeWire.
   - The calculator (`launcher/Calc.qml`, all of it pure) and `Apps.rank`
     (`Apps.qml:46`), with a launcher check; its float results are wrong
     today (see the defects below).
   - Office's key, release and commit rules (`Office.qml:131-186`) into
     `office/office.js`; they drive the real light and blind.
   - `network/SpeedTest.qml`'s parsers (`parseCloudflare`,
     `parseSpeedtest`): they emit signals and change state as they parse,
     so they need splitting into parse and apply first.
2. **Shared drop-down window, row selection, bar open mark** (3 to 4 h):
   the `PanelWindow` shell (layer, focus, click-off, key forwarding) is
   copied in thirteen files, the twelve panels and `tray/TrayMenu.qml`, with
   seven different ways of forwarding keys (four `key()` signatures);
   Network, Audio and Bluetooth have identical selection code; `Bar.qml`
   draws the 14×2 open mark twelve times.
3. **Small ones** (minutes each): `#191a21` (text on purple) is hard-coded
   in `Polkit.qml:303`, `BluetoothPanel.qml:1023` and `Power.qml:288`;
   `lock/LockFace.qml` copies the "soft" formula (leave it until the lock
   can be re-tested); `Apps.qml:93` keeps a `scan.again` flag for what setting `running` on a
   running `Process` already does (as `audio/Graph.qml` now relies on); the
   `\n` escape in `common/notify.js` has no failing assertion behind it.
   Live only, not in the repository: `~/.config/hypr/dms/`, unused
   DankMaterialShell output (the user's call).
4. **Typing the lint check accepts by name** (each a rename or a type, then
   the matching line out of `tests/quickshell-lint/allowlist`):
   `System.qml:232` declares `property var rows` on a `Grid`, over Grid's own
   row count (rename it, say `pairs`); `lock/LockFace.qml:281` declares
   `property string state`, over Item's states machinery (rename it, say
   `fieldState`; test it in the lock preview); `Network.qml:1167` types the
   wired rows as `NetworkDevice` while `hasLink` and `linkSpeed` are on
   `WiredDevice`. All three work today.
5. **`pragma ComponentBehavior: Bound`** in the delegate-heavy files would
   let `quickshell-lint` check members read through an outer id inside a
   delegate. It changes how delegates resolve ids, so it is a QML change to
   each panel, tested live one panel at a time; an option, not a fix.

Not worth doing, so off the list: a helper to pick the screen by name (17
identical one-liners; a helper replaces one line with one line and has no
natural home); a shared flash timer (seven copies of 11 lines whose
durations differ by design and are documented); renaming
`BluetoothPanel.qml` (`Bluetooth` is Quickshell's own singleton; the
naming rule is under "Names to know").

**Open defects**, read in the source and not reproduced live (each small):
- `lock.qml:213`: the second half of the completion test (a failure whose
  last message was an error) never passes, because Quickshell clears
  `messageIsError` before it emits `completed` (`src/services/pam/qml.cpp`;
  seen with the `qs` binary against a scratch PAM stack). Nothing in the
  shipped `desk-lock` stack sends a message during a check, so no state is
  lost today. A repair tests `systemMessage` alone: `pam_faillock` sends its
  lockout notice as information, not as an error. Needs the owner's lock
  test.
- `BluetoothPanel.qml:604-605`: Esc on a code shown for a pairing the
  device started only closes the modal, which opens again at the device's
  next key. The cancel needs `d.pairing`, which Quickshell sets only in its
  own `pair()`. Needs a Bluetooth keyboard to prove.
- `Audio.qml` `pathHops()`: the path ends at the Modi whenever a Modi sink
  exists, whatever the default output is.
- A drop-down's bind can open it over a centred modal (launcher, cheat
  sheet, session menu, polkit dialog): the modals are not in `Dropdowns`,
  so nothing closes them. Not seen in this direction, but a bind was seen
  to fire under a drop-down's exclusive keyboard (the probe); the other
  direction is fixed (the modals call `Dropdowns.closeOthers("")`). Needs
  the modals in `Dropdowns` or the shared window (follow-up 2).
- `launcher/Calc.qml:56,93-105`: float results (`floor((0.1+0.7)*10)` gives
  7, `1 % 0.1` gives 0.1); fix with the move to `.js` above.
- `network/SpeedTest.qml` route: if the route query started by the panel's
  opening still runs when the chooser opens, that earlier read is used.
- Quickshell's `Process`, read in its source (`src/io/process.cpp:290-299`),
  not seen: a restart asked for while a start fails is lost, for any
  `Process` in the shell.
- `desk-fleet.py`: a restarted helper refuses a second action on a host
  whose earlier action still runs, but does not follow or report that
  action; only `attach` shows it.

Leave until that code is touched (each needs a real phone or a real lock to
re-prove): `BluetoothPanel.qml:94-96`, the "trusted on yes" list is lost by
a reload mid-pairing; `bluetooth/PairModal.qml`, the remote device's name,
chosen by that device, is drawn as markup in the title and the T line;
`lock.qml:193-197`, a visible PAM prompt would leave the lock in "checking"
(unreachable with the shipped PAM stack, fails closed).

Also noted, no action planned: the centred modals (Launcher, Cheatsheet,
SessionMenu, Polkit, the pairing modal) keep their own footers rather than
`KeyHints` (the pairing modal's is a hand-built copy of the drop-down look); rings and level bars are separate drawings
per panel (they differ in size and behaviour); Polkit and the pairing modal
are hand-built modals sharing a look by copy; `system/Sensors.qml` reads
`system/locked.json` through its own batched reads rather than
`LockedList`; Notifications and the OSD sit at 44 px from the top, the
drop-downs at `Style.panelTop` (48).

**GNOME removed** (2026-11-15). GDM became greetd, and what GNOME's module
enabled implicitly is either declared (`modules/nixos/desk.nix`,
`modules/home-manager/desk/desktop.nix`, `hosts/BrightFalls/printer.nix`) or gone: GNOME Shell and Settings, ibus, power-profiles-daemon,
accounts-daemon, colord, EDS and Online Accounts, geoclue, at-spi. Proven
only by build and eval until the first boot without GNOME, which has to show:
the automatic login and tuigreet after a logout; the SSH agent; file dialogs, screen sharing and dark GTK apps through the portals;
the default apps; printing; the CPU's energy preference without
power-profiles-daemon (it was `balance_performance`); no failed units.

**To investigate:** the `hypr-config` check fails on GitHub's runners
(ubuntu-24.04, Nix sandbox): `Hyprland --verify-config` on the full
`hyprland.lua` exits 139 (a segfault), while `rescue.lua` and `theme.lua`
alone and every other assertion pass; the same derivation passes on
BrightFalls. It is out of the `brightfalls-tests` job until this is
understood. Leads: what differs on the runner (no `/dev/dri`, the CPU, the
kernel); which part of the config triggers it, bisected with temporary CI
runs.

**Known bugs, pinned by the checks and not fixed** (each check says what
to change once the bug is fixed):
- Latent, unreachable with the shipped data: `queries.js` `parse`
  throws on a broken day line instead of returning null (`calendar-panel`).

**Known quirks:**
- The Blue microphone (`046d:0ab7`) can stop delivering samples until its
  power is cut (replug); no host-side fix exists upstream. The audio panel
  flags it.
- With LDAC, phone audio over A2DP never settled against BlueZ 5.87, so
  BrightFalls' WirePlumber offers only SBC, SBC XQ and AAC, for every
  device (`hosts/BrightFalls/audio/default.nix`).
- `resample.quality` in the PipeWire daemon config does not reach client
  streams, which resample in the client (quality 4).
- Notification bodies without line breaks show two lines.
- Quickshell 0.3.2 cannot meter a mono stream into a stereo sink (it logs an
  error per cycle), so such rows get no level bar.
- Warnings the shell logs now and then, older than the sweep and harmless
  as far as read (line numbers as logged by the deployed files):
  `@calendar/CalendarPanel.qml[23:5]: Unable to assign [undefined] to
  QDateTime` on a reload (`now` binds to a `SystemClock` declared after it,
  and is set again at the clock's first tick); `@Tokens.qml[536:17]: Unable
  to assign [undefined] to QString` (a cell's `text: modelData[0]`, cause not
  established); `@audio/NoSignal.qml[88:-1]: TypeError: Cannot read property
  'properties' of null` at start (now line 92, `statusPath` reading a null
  `node`, cause not established).
