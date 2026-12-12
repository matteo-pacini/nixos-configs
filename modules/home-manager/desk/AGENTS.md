# Agent instructions: the BrightFalls Hyprland session and its Quickshell shell

Read this before any work on the Hyprland session on BrightFalls or on its
desktop shell (Quickshell), including work that starts from the deployed
`~/.config/quickshell` or `~/.config/hypr` (read-only links to `user/` here)
and never touches this directory.
What each piece is and how it works is in [README.md](README.md); this file
is how to work on it. Repo-wide rules are in the root `AGENTS.md`.
What is built, and what is proven on real hardware versus only expected, is
in [STATE.md](STATE.md): read it before claiming something works, and update
it with the work that changes it.

## How to work here

The work is run by a **coordinator** session that talks to the user, writes
briefs and merges, and **agents** that do one piece each. If you are an
agent, you have a brief; follow it and this file. If you are working alone
with the user, you are both: keep the same discipline.

- **Pictures before code.** Anything the user will see starts as a published
  page of drawn options with numbered decisions and a recommended pick. The
  user picks; the chosen design is redrawn with all its states; only then is
  it built. Render the page locally (headless Chromium) and look at it before
  publishing it.
- **Spike before build** when the mechanism is unknown (it was for calendar
  sync, system sensors and Bluetooth pairing): a read-only investigation that
  proves the mechanism with evidence and builds nothing permanent. Its report
  decides the design; the build brief cites it.
- **One agent on the live desktop at a time.** Only one agent drives the
  user's running shell (opens surfaces over `qs ipc`, takes focus) at once,
  so two agents do not break each other's tests. Repository-only and
  research agents can run beside it. When two agents
  build two halves of one feature (say, a sync service in the repository and
  its panel), they share a written **contract** (file formats, paths,
  commands); only the coordinator changes it.
- **Brief in, report out.** An agent gets one brief file, writes one report
  file, and sends one line when done (`hc send <coordinator> "…"`). The
  report lists files edited and created (full paths, and whether each
  new file is hand-written or generated data), decisions with the source
  checked, what was verified with the decisive output, what is only
  expected, temporary things to remove, and how the user tests it by hand.
- **Merging is the coordinator's job**: agents commit on their own
  branches; the coordinator merges them, then greps for leftovers (test IPC
  targets, overrides, temporary paths) before the commit.
- **Deploys are the user's.** Commit when asked; give the switch command for
  the worktree they deploy from, never "pull" (the commits are already
  there). Wait for them to say it is deployed before checking it live.

### The Shell Atlas

One published page draws every surface of the shell in every state its
source can reach, and its design system: the BrightFalls Shell Atlas,
<https://claude.ai/artifact/6MqpiuaSGvJztQaM7GCKpa> (private to the owner;
read it with the Artifact tool). It opens with the design system (palette,
derived colours, type scale, measures, shared components, layers, motion),
then has one section per surface, and ends with a source map: every `.qml`
and `.js` file and the sections that cite it.

- **Read it before designing.** A new panel or state starts from the
  Atlas's design system and the nearest existing surface, not from memory.
- **It is drawn from source, not screenshots.** Each state cites the file
  and line that produces it, and each section's "Not drawn" paragraph says
  what the source does not settle. Its header names the commit it was drawn
  from: a state added or changed since is not in it. A section drawn from
  another commit says so in its introduction (the weather
  panel's). The source wins.
- **Keep it current.** A change to what a surface draws (a state, a string,
  a colour, a key) updates that surface's section in the same piece of
  work, and the design system section when a shared value changes. Read the
  artifact, change the section, publish to the same URL.
- **All names and figures in it are invented**, by the public-repository
  rule below. Keep it that way.

### The user's desktop is in use

The user works at this machine while agents test on it. These rules are the
user's and are strict:

- **Keyboard focus, one thing at a time.** Before opening anything that
  takes keyboard focus (every drop-down panel, the launcher, the cheat sheet,
  the session menu, the polkit dialog), send a desktop notification
  **10 seconds before** saying what opens and for how long, do the job,
  close it, then send a second notification that the keyboard is free.
  Batch your looks into one window. Keys the user types otherwise land in
  your panel (it happened, and a speed test ran because of it).
- **No notification, no focus.** Check the notification call's exit status
  and read back the `uint32` id it returns before the 10 s wait starts. If
  either fails, abort the batch and take no focus. Arm any timer that takes
  focus only after that check. (A focus batch once armed its timer before a
  failed notification call, and a password modal over test data held the
  keyboard unannounced.)
- **Prefer checks that need no focus**: an IPC function that
  returns state, a temporary no-focus preview mode, the service log,
  `hyprctl layers`. The bar takes no focus and can be screenshotted any
  time.
- **Tests that need the user** are announced through the coordinator first,
  with an estimate and the number of steps, and start only on the user's go.
- **Instructions go through the coordinator in chat**, one step at a time,
  each acknowledged. A notification is not a channel for them: a body with
  no line breaks shows two lines and the rest is cut.
- Sending a notification from a script: `gdbus call --session --dest
  org.freedesktop.Notifications --object-path /org/freedesktop/Notifications
  --method org.freedesktop.Notifications.Notify …` with the timeout written as
  `int32 -1` (a bare `-1` is read as an option). `notify-send` is not on the
  agents' PATH.

### What an agent may do in the live session

- May: read-only `hyprctl` queries; `hyprctl reload` only where the brief allows it, always
  followed by `hyprctl configerrors`; open and close surfaces over `qs ipc`;
  screenshot with `grim` (take `WAYLAND_DISPLAY` from
  `systemctl --user show-environment`). Agent shells have no
  `HYPRLAND_INSTANCE_SIGNATURE` either: plain `hyprctl` prints an error to
  stderr, which a pipe into `grep` turns into a clean-looking empty result.
  Use `hyprctl -i 0`.
- May not: start, stop or restart the compositor or the session; run Hyprland
  nested; type a password anywhere; `hyprctl dispatch`, `eval` or `keyword`; restart the `quickshell`
  service unless a startup-only setting needs it (then say so in the report);
  `sudo`, `nixos-rebuild`; git, except where the brief says
  so; start other agents; change the user's audio defaults, volumes or
  devices (use test streams with unique client names, put volumes back).
- After a deploy that changes `quickshell/` or `desk/`: `journalctl --user
  -u quickshell --since "-5min" --no-pager` must show `Configuration
  Loaded`; report any error it names. No such line means no reload: look
  for `desk-reload` in `journalctl -u home-manager-matteo` (README,
  "Activation").

### Permissions and being blocked

- Agents run with a scoped allowlist plus `--add-dir` for exactly the
  directories they need; `/nix/store` is readable. Never bypass mode.
- The repository tracks `.claude/settings.local.json`, which allows every
  Bash command, web fetch and web search, so every checkout and worktree
  carries it, and an agent started in one inherits it whatever
  `--allowedTools` says (two audit agents ran a network tool on no list this
  way). An agent that must stay inside its allowlist is started with
  `--setting-sources user`, its `--allowedTools`, and an explicit
  `--disallowedTools` list for the network tools. Allow rules match by
  prefix: a command must start with the allowed words (no `git -C`, no
  variables, no chains).
- Compound shell commands (pipes, `&&`, `$(…)`, loops, `xargs`) stop on a
  permission prompt. Use single simple commands and the Read/Grep/Glob tools.
- A blocked agent is a permission decision for the coordinator, who declines
  and steers, or fetches the data and leaves a copy in the shared scratch
  directory. Never approve a prompt on the user's behalf. To have a file
  placed outside your directories, ask: `hc send <coordinator> "need: …"`,
  and carry on with other work.
- Paths under `/sys/bus/…` and `/etc/…` are often symlinks out of the allowed
  directories; expect to ask for copies.
- Start agents in a folder Claude Code already trusts (the worktree): a new
  folder stops at a trust prompt and the agent never starts. Check a few
  seconds after launch that it did.
- Don't guess Quickshell or Hyprland APIs: read their source in the store.
  `nix eval --raw .#nixosConfigurations.BrightFalls.pkgs.quickshell.src.outPath`
  gives its path (the same for `hyprland`); store paths get collected, so
  `nix build` that attribute if the path is gone.

## Safety rules

Each was learned the hard way or is one mistake away.

- **desk-vm: headless, one at a time, never a window.** Agents run it
  headless only (`--shot` or a served run with `desk-vm send`), one VM at a
  time on the machine (the launcher refuses a second), under its own
  `nice -n 19`, and end it (`quit`; check `pgrep -f qemu-system` is empty
  after). Building it goes to the remote builders (`--remote-build`); check
  free space on `/` first. A run costs about two cores for half a minute
  and 2 GB of RAM: ask through the coordinator before running one while
  the user is busy at the machine (a game, a call). `--interactive` opens
  a QEMU window that takes the user's keyboard and mouse: only when the
  user asks for it themselves in the conversation, never on an agent's own
  initiative.
- **No nested Hyprland.** Running Hyprland inside
  the live session stops the session when it exits: it opens a seat session
  of its own, takes itself for the session's compositor and, on a clean
  exit, stops `graphical-session.target`, which the live compositor is
  bound to. To check a config, use `Hyprland --verify-config`.
- **The lock screen can lock the user out.** Develop it in its preview
  (`DESK_LOCK_PREVIEW=1`, no session lock, no keyboard).
  A build that can engage a real lock carries a self-release during development (60 s and a
  key chord) until the user has unlocked with their password; never engage a
  real lock on your own; have the recovery written, handed over and tried
  before the user depends on it (README, "If the lock screen dies"). Don't
  restart anything while a lock test is on.
- **Passwords and pairing are the user's.** Agents never learn, ask for,
  type or store a password, and never accept a pairing or answer a service
  question. Before any wrong-password test, read the PAM stack for lockouts;
  at most two wrong attempts.
- **Reading can change things.** `spd5118` (memory module) `*_alarm` files
  clear when read; NVMe temperature reads are admin commands to the drive (read
  them every 10 s at most); LACT's socket has no per-request authorisation (a
  client that can read can also write) and its queries wake a suspended GPU.
  Sensor work reads sysfs and procfs directly, never LACT, never writes.
- **A logged-in text console bypasses any lock**: Hyprland switches VTs while
  locked. Log out of consoles after using them.
- **Overlay surfaces cost games.** Any surface on the Overlay layer of a
  monitor turns off direct scanout and tearing for a fullscreen game there
  while it exists, a fade-out included. Only critical notifications may do
  that, only while one is up, with no animation. The drop-down panels are
  Overlay with exclusive keyboard focus: not for use over a game.
- **Public repository.** No server addresses, user names, calendar names,
  event content, device names or addresses, phone models, anything personal:
  in files, commits, reports, `hc send` messages or web requests. Describe by
  kind. Screenshots with personal data stay in scratch. Secrets go through
  agenix: a new one is encrypted to the recipients `secrets/secrets.nix`
  gives it (value piped, never displayed, no sudo) and committed together with the
  code that declares it; any eval needs the `.age` file in git.
- **Notification bodies** without line breaks show two lines. Break lines
  yourself, or say it in chat.

## Live work

- **Repository first, checked there, then live by a deploy.**
- **Only a changed `.qml` reloads a shell run from a writable tree** (a
  `qs -p <checkout>` run):
  Quickshell watches only the `.qml` files it loaded and their directories, and reloads only when a
  loaded file's content differs from the running generation's; it never
  watches a `.js` file (`src/core/scan.cpp` skips a non-directory import
  before its `.js` branch). So not a `touch`, not a new file or directory,
  not a `.js` alone: save a `.js` together with a `.qml` that imports it.
  The deployed shell's files never change; activation reloads it over IPC
  (`desk-reload`, README, "Activation").
- **A reload cannot add an inline component to a file the shell has
  loaded.** Quickshell gives each config file the same `qs:@/qs/` URL in
  every generation (`src/core/qsintercept.cpp`), and Qt registers a file's
  inline components per process by that URL, so a new `component X` in an
  existing file fails the reload with `X is not a type` and the shell stays
  on its old generation. No check catches it; it happened on a deploy. Put a
  new component in a file of its own (a restart would load either).
- **Temporary hooks are removed, and their absence proven by `grep`.**

## Never without the owner's eyes

Eyes: the owner, at the machine, does the step that matters.

- **The lock** (`lock.qml`, `lock/`, `Theme.qml`, `LockState.qml`,
  `desk-lock` PAM, `desk-unlock.sh`): a fault locks the owner out. The
  preview, then the owner unlocks a real lock; the recovery tried.
- **The login screen** (`greeter.qml`, `greeter/`, `lock/LockFace.qml`,
  `common/MenuBox.qml`, `../../nixos/desk-greeter/`): a fault there leaves
  tuigreet, or a hung screen until Ctrl+Alt+BackSpace. Headless runs, then
  the owner logs out and in on each monitor setup.
- **Bluetooth pairing** (`Agent.qml`, `PairModal.qml`, `bt-agent.py`): it
  answers BlueZ. The owner pairs a real phone.
- **The office light and blind, the fleet's switch, boot, mode and reboot**
  (`desk-mqtt.py`, `office.js`, `Office.qml`; `desk-fleet.py`, `fleet.js`,
  `Fleet.qml`): real devices, real machines. The owner presses the keys.
- **Passwords and saved networks** (`Polkit.qml`, `PasswordModal.qml`, F):
  a held Enter spends a PAM attempt, F deletes a profile. The owner.
- **The session menu's reboot and shut down**: the owner. **Overlay
  surfaces** (a game under one loses scanout): the owner, over a real game.
