# herdr module

Home Manager module for [Herdr](https://github.com/herdrdev): `herdr-core`
(`hc`, the server that runs terminals and agents) and the `herdr-app` desktop
app with the `workbench` layout and its mods. Options are under
`custom.herdr`; see `default.nix` and `workbench.nix` for each one's
description.

| Path | What |
|------|------|
| `default.nix` | Imports the rest; `enable`, `desktop` |
| `core.nix` | herdr-core, the app, its theme, the `herdr-metrics` sampler, Claude sessions resumed after a reboot, the Claude Code mods (keep cache warm, sub-agents), and the hook that hands a rename to Claude Code. Holds every Claude Code hook (see below) |
| `agent-labels.nix` | The terminal labels the mods draw, set from inside each agent (Claude statusLine, Codex hooks, opencode plugin) |
| `workbench.nix` | `workbench.*` options, the mod build and install, `lib/hosts.js`, the layout file and the first switch to it |
| `layout.nix` | Pure: which optional mods are on → the layout tree |
| `layouts/workbench.json` | Snapshot of herdr-app's shipped `main` layout |
| `mods/<name>/` | One herdr-app mod each: `main.js`, `mod.json`, assets |
| `claude-mods/<name>/` | Mods for Claude Code, not herdr-app, each a plugin of its own: `keep-warm` (see [Keep cache warm](#keep-cache-warm)) and `subagents` (see [Quit and Close](#quit-and-close)) |
| `lib/` | JS shared by the mods (linked in as `mods/<name>/lib`) |
| `scripts/` | Hook scripts, the opencode plugin, and `herdr-metrics` with its macOS helper |
| `tests/` | Flake checks; see [Tests](#tests) |

## How the pieces talk: terminal labels

Mods can't see inside an agent, so each agent writes what the mods draw onto its
own terminal as `hc label` key/values. Mods read them from `terminals()`. An
empty value removes a label.

Every machine with `custom.herdr.enable` sets them, headless ones included:
an agent on a headless host is drawn by the app on another machine, which can
show only the labels the agent's machine writes. The `workbench.*` options
decide what this machine's app draws, not which labels its agents set.

| Label | Set by | Read by |
|-------|--------|---------|
| `agent.model`, `agent.effort`, `agent.ctx`, `agent.ctxk`, `agent.version` | `claude-statusline.sh` (Claude's statusLine), `codex-labels.sh` (Codex hooks), `opencode-labels.js` | `space-tree` |
| `agent.cache_until`, `agent.cache_ttl`, `agent.cache_session` (the session they describe: a resumed one keeps them until its first request) | `claude-statusline.sh` only | `space-tree` (cache-expiring flag); `lib/warm.js` and the `herdr-keep-warm` mod (see below) |
| `agent.keep_warm` | the person, from `pane-header`'s switch, on the terminal and its branch (`lib/warm.js`); copied from its parent by `claude-session.sh` when a sub-agent starts, cleared by it on the terminal and its branch when the session is quit; set again by `lib/agents.js` after a restart | `lib/warm.js` (`pane-header`, `space-tree`); the `herdr-keep-warm` mod |
| `agent.warm_state`, `agent.warm_failed` | the `herdr-keep-warm` mod; cleared by `claude-session.sh` when the session is quit | `lib/warm.js`: `pane-header` ("Refreshing", "Cache cold"), `space-tree` (the failure notification) |
| `agent.subagents` (Claude Code's own sub-agents still going: a JSON array of `{ description, type, status }`, at most the newest 8; absent when none) | the `herdr-subagents` mod, on change only, emptied at session end | `lib/end.js`: `space-tree` (the row's count chip, the Quit and Close dialog), `pane-menu` |
| `agent.ask` | `agent-ask.sh` (Claude and Codex hooks), `opencode-labels.js` | `space-tree` (the second line of an agent that needs you) |
| `agent.ask_detail` | `agent-ask.sh` | no mod reads it yet |
| `claude.session`, `codex.session`, `opencode.session` | `claude-session.sh`, `codex-labels.sh`, `opencode-labels.js` | `lib/agents.js` (restart on a newer version); `claude-resume.sh` (resume after reboot) |
| `agent.name`, `agent.name_base`, `agent.name_session` | the person, from `space-tree`'s or `pane-menu`'s Rename (`lib/name.js`); removed by `claude-title.sh` once Claude Code has the name, or when another session runs there | `lib/name.js` (`space-tree`, `pane-header`, `pane-menu`); `claude-title.sh` |
| `claude.name` (the name a person gave the session, by `/rename` or Rename; absent otherwise) | `claude-statusline.sh` | `lib/name.js` |
| `claude.auto_title` (the title Claude Code made up for a session nobody named; absent once named) | `claude-statusline.sh` | `space-tree` (the row's tooltip) |
| `claude.title` | `claude-title.sh` (Claude hooks) | `claude-title.sh` |
| `agent.dir`, `agent.worktree`, `agent.worktree_branch` (the session's working folder, and the worktree it entered: `workspace.current_dir`, `worktree.path`, `worktree.branch`) | `claude-statusline.sh`, only when one of them changed | `lib/place.js` `paneCwd` (`pane-header`, `space-tree`, `pane-menu`, `status-bar`); `lib/context.js` |
| `workbench.float` (on a floating shell: its agent's address, as its own machine says it) | `lib/float.js` when it makes the shell; removed when the shell gets a row of its own | `lib/float.js`: `space-tree` (the mark on the agent's row), `float-bar`, `pane-menu`, `status-bar`, `lib/agents.js` |

Codex's hooks call `herdr-codex-labels` and `herdr-agent-ask`, and Claude
Code's call `herdr-agent-ask`, by their path in the Home Manager profile,
`home.profileDirectory` + `/bin/<name>` (`/etc/profiles/per-user/<user>/bin/…`
on NixOS). Not a bare name: an older copy left earlier on the agent's `PATH`
would shadow the installed one, silently.
Not a store path: Codex trusts a hook by its definition, so a path that
changed on every rebuild would need trusting again each time. The
`herdrCodexHooks` activation merges them into Codex's own
`~/.codex/hooks.json` (`scripts/codex-hooks.jq`), replacing an earlier entry
of ours under any directory or none, and marks them trusted
(`scripts/codex-trust-hooks.py`).

### Names and renaming

An agent has one name, drawn by `space-tree`'s agent rows and by `pane-header`
beside the terminal's address (`lib/name.js`): the `agent.name` label, else
the terminal's hc name, else its title, else its program.

Claude Code is the exception to "else its title". It makes a title up for a
session nobody named, and the mods never show that one as its name: after the
label and the hc name comes the name a person gave the session
(`claude.name`), else the base name of the folder it works in (`agent.dir`,
else the pane's or terminal's folder), else "Claude Code". The made-up title
shows only in `space-tree`'s row tooltip, as "Claude Code's title: …"
(`claude.auto_title`).

The status line can't tell the two apart from its input: `session_name` is
the made-up title too. `claude-statusline.sh` reads the session's transcript
(`transcript_path`): a given name, by `/rename` or by `claude-title.sh`, is
written there as a `custom-title` entry, and the name is given when it is the
last one. It reads the transcript only when the session or its name changed
since its last run in that terminal, keeping the answer beside its place
state in `$XDG_RUNTIME_DIR/herdr-statusline/`. With no transcript the name
counts as made up.

Rename (in `space-tree`'s agent menu and `pane-menu`'s) sets `agent.name`. For
Codex and opencode that is all, and the label stays. For Claude Code the
label is only a rename the session hasn't taken yet:

- **Workbench to Claude Code.** `herdr-claude-title`
  (`scripts/claude-title.sh`), a hook on UserPromptSubmit and SessionStart,
  hands the label over as the hook's `sessionTitle`, which names the session
  as `/rename` does, and removes the label. So the session takes the name at
  the person's next message, or when it resumes. Nothing is typed into the
  terminal, so a rename works while the agent is working, blocked or being
  kept warm.
- **A rename is for one session.** Rename records the session running in the
  terminal (`agent.name_session`, from `claude.session`), and the hook gives
  the name to that session only. Any other session there, a new chat after
  quitting or `/clear`, or a different one resumed, removes the label and is
  not named. A rename with no session recorded goes to whichever runs next.
- **Claude Code to the workbench.** A `/rename` shows in the mods at the
  status line's next run, within about 10 s, when no label is in the way.
- **Both, before the next message.** The later one wins, at that message.
  Until then the mods show the workbench's name. The hook tells the order
  from `claude.title` (the session's name at the hook's last run, as JSON)
  and `agent.name_base` (the terminal's title when Rename was saved): the
  session was renamed after when its name is neither.
- The Rename dialog starts from the session's name, empty for a session never
  named. An empty Rename removes the label and leaves the session's name
  alone: a hook can't take a name away.
- **`/clear` keeps the name.** Claude Code itself carries a session's name
  into the chat a `/clear` starts. Nothing here can remove it; `/rename` in
  the new chat replaces it.
- The hook goes by its terminal: a second Claude Code started inside an
  agent's terminal (`claude -p` from a tool call) is another session there,
  so it removes a waiting rename.
- A machine whose status line predates `claude.auto_title` sets
  `claude.name` to the made-up title too, so the mods show it as the name
  until that machine is rebuilt.

### Keep cache warm

A Claude Code pane's header has a switch, "Keep cache warm" (`lib/warm.js`
decides what it shows). The header's close button keeps its
place while hidden (unseen and inert until the header is hovered), so the
switch never moves under the pointer; the folder gives way instead. It sets
`agent.keep_warm` on the terminal, so the switch is seen from every window. It ends with the session: quitting Claude
Code (`/exit`, Ctrl+C twice, `/logout`) turns it off, in the same hook that
forgets the session (`scripts/claude-session.sh`), so a session started in
that terminal later begins with it off. It stays on where the session
carries on: across `/clear`, across a kill or shutdown (the session is
resumed, switch and all), and across a restart on a new version, which sets
it again after resuming (`lib/agents.js`).

The switch covers a branch of the agent tree, by the terminals' `parent`:

- **On** labels the terminal and every live Claude Code sub-agent under it, at
  any depth, whose cache isn't 5 minutes (one that hasn't answered yet
  counts). Other terminals (a shell, a build, Codex, opencode) aren't
  labelled, but a Claude Code agent under one is reached. **Off** clears every
  sub-agent under it that has it, including ones turned on by hand. Toggling
  a sub-agent covers it and what is under it, never its parent. The calls go
  out together and failures make one notification; a sub-agent that ended
  meanwhile is no failure.
- **Born warm.** A sub-agent's first session copies its parent's switch
  (`claude-session.sh`, on a SessionStart from `startup`, when the terminal has
  no `claude.session` yet). A later Claude Code in the same terminal
  (`claude -p` from a tool call) leaves it alone. A parent on another machine
  isn't asked, so a sub-agent started with `hc run --on` begins off; the
  switch reaches it on the next toggle.
- **Quit ends the branch.** The quit that turns the switch off turns it off on
  every live Claude Code sub-agent under the terminal too. A restart on a new
  version puts back the switch on each one that had it.
- **"+N".** On, the switch's text ends "· +N" for N warm Claude Code
  sub-agents under it, and its tooltip says a click stops them all. Off, the
  tooltip says how many a click would cover.
- **Sub-agents in the sidebar.** A kept-warm sub-agent's row has the flame,
  as an agent row does. A click on a sub-agent shows it alone, like any other
  terminal, under `pane-header` with its own switch. Herdr's own peek
  (Ctrl-click on an address) has no switch: a layout can't replace its bar.

The work is done inside the Claude Code session, by a Claude Code mod,
`herdr-keep-warm` (`claude-mods/keep-warm`). `core.nix` copies each folder in
`claude-mods/` to `~/.claude/herdr-mods/<name>` and names them all in
`CLAUDE_CODE_PLUGIN_DIRS` (colon-separated), in the `env` of Claude Code's
settings, so every session loads them, however it was started. Each is a
plugin of its own: Claude Code takes one hooks module per plugin, and a
module hooks each event once. Outside a herdr-core terminal, and
in one whose switch is off, it does nothing.

While the switch is on and the session has sat idle for 25 minutes since its
last turn or the last refresh, the mod asks a one-word question with
`$.model.fork`. A fork repeats the conversation's last request, so it reads
the conversation's prompt cache, which renews it; nothing joins the
conversation, nothing is typed into the terminal and the agent's status
doesn't change. Each refresh re-reads the whole context at the cached rate,
also writes the last answer to the cache (a few hundred to a few thousand
tokens), and counts toward the plan's usage, for as long as the switch is on: each
kept-warm sub-agent ("+N") refreshes on its own, so a finished sub-agent left
running costs a refresh every 25 idle minutes until it ends. Only
the person turns it off, by the switch or by quitting the session.

- **1 h caches only.** A session billed by API key or on usage credits has a
  5-minute cache (`agent.cache_ttl=5m`): the switch can't be turned on there.
- **25 minutes, not "shortly before the expiry".** After a refresh Claude
  Code counts its expiry an hour on whether or not the refresh reached the
  cache, so `agent.cache_until` can't time the next one.
- **It checks what each refresh did.** A fork reports how much of the
  conversation the cache served. One that wrote the conversation again found
  the cache gone: the mod sets `agent.warm_failed`, which shows the switch
  as "Cache cold" and `space-tree` shows once as a notification, and stops
  until the agent's next turn. Two refreshes with no answer do the same.
  It doesn't refresh a cache whose expiry has passed either.
- **Every refresh is logged** to `~/.local/state/herdr-keep-warm/pings.jsonl`,
  one JSON object a line from every session on the machine: `at` (epoch
  seconds), `terminal`, `session`, `state` (`warm`, `cold` or `failed`),
  `stopped` (this refresh gave up), the fork's `usage` and `effort`, and for
  one with no answer its `reason`, `status` and `error`. That tells a cache
  that was gone apart from refreshes that got no answer, which
  `agent.warm_failed` alone doesn't. The file isn't rotated: one line per
  switched-on session every 25 idle minutes.
- **A session started before the mod was installed doesn't have it.** Its
  switch counts down and goes cold. Restarting the agent (the OUTDATED
  button, or `/exit` and `claude --resume`) loads it.
- Mods need Claude Code 2.1.287 or later. The mod's decisions are in
  `hooks/logic.js`, which `tests/js/keep-warm.test.mjs` covers, along with
  `register.ts`'s handling of the failure label, against a stand-in engine.
  The rest of `register.ts` only runs in Claude Code
  (`claude --plugin-dir claude-mods/keep-warm` loads it from the repo, and
  `claude plugin validate` checks it).

### Quit and Close

An agent's menu in `space-tree` ends, after a line, with **Quit** and
**Close**; a sub-agent's row has a menu of its own with only those two, and
`pane-menu` has both in an agent's terminal. `lib/agents.js` does the work and `lib/end.js` says what it will do.

- **Quit** is the agent's own quit (`APPS[app].quit`: `/exit`, `/quit`,
  Ctrl+C), as a person would type it: `quitAgent()`, which `restartAgent()`
  also uses. A working agent is interrupted first (`hc interrupt`; Codex quits
  mid-turn). Claude Code's "Background work is running" is answered with
  Enter, which picks "Exit and stop tasks". It waits up to 30 s for the shell's
  prompt, or for the terminal to end when the agent was its program. The terminal
  stays, at the shell, and Claude Code forgets the session
  (`claude-session.sh`): keep cache warm goes off. The hc sub-agents under it
  would outlive it in the shell, so they are killed and removed first: hc types
  each one's exit note into the parent, which the agent takes as a message
  (and the quit then stops that turn) but the shell would run as a command
  line. Off, with "needs you", while the agent waits on a prompt: the Enter
  would answer it.
- **Close** is `hc kill`, which ends the sub-agents with it, then `hc rm` of
  every terminal under it, in one `sh -c` so a dialog closed midway can't
  leave it half done. It is removed too unless its parent is live: hc types
  "Read: hc read <address>" into the parent, so a closed sub-agent stays,
  ended (hidden from `hc ls`, shown by `hc ls --all`), for that read, and
  its parent removes it as it would any helper. Claude Code runs SessionEnd with
  reason `other`, so the session stays resumable by hand
  (`claude --resume <id>`), but its terminal is gone, so a reboot doesn't
  resume it.
- **Floating shells** ([below](#floating-shells)) end with their agent, on
  Quit and on Close, and so do its sub-agents'. An agent that ends some other
  way leaves one behind: after 10 s `space-tree` ends it, or gives it a row
  of its own when it runs something (`lib/agents.js` `clearFloat`).
- **Ask first.** Both open a dialog (`space-tree`, `{ end }`) that asks when
  the agent is working or needs you, has a live hc sub-agent, has Claude
  Code sub-agents of its own running, is kept warm, or has a floating shell
  that runs something. It lists the hc
  sub-agents as a tree and Claude Code's own beside them, and says what is
  left. Where Close leaves a resumable session, it
  shows the resume command whole, in a box of its own that a click copies.
  With none of those it doesn't ask, but opens already running: the
  dialog, not the closed menu, owns the job, and it closes itself when done.
  It can't be cancelled while it works; a quit that didn't take after 30 s
  offers Close. Every way to close an agent asks in the same cases: the
  menus, `pane-header`'s × and the close keys (`lib/end.js`
  `closeTerminal`). A shell closes at once.
- **Claude Code's own sub-agents** (the Agent tool) have no terminal. The
  `herdr-subagents` mod (`claude-mods/subagents`) writes the ones still going
  from `$.agent.list()` to `agent.subagents`, on change only (checked every
  2 s and after each spawn or report), and empties it when the session ends.
  The row shows their count as a chip; the dialog lists them. Quit and Close
  both stop them. Its label logic is `hooks/label.js`, covered with
  `register.ts` by `tests/js/subagents.test.mjs`.

All Claude Code hooks are in one definition in `core.nix`:
`custom.claude-code.extraSettings` is `types.attrs`, which merges shallowly,
so a `hooks` set anywhere else would replace them.

## Mods

`workbench.nix` builds every folder in `mods/` into one derivation, following
symlinks, and activation copies each enabled mod into
`~/.config/herdr-app/mods/<name>`, replacing the folder whole.

- **Shared code** lives in `lib/`. A mod that uses it has a committed symlink
  `mods/<name>/lib -> ../../lib` and imports `./lib/agents.js`. The installed
  copy holds a real `lib/` folder.
- **`lib/hosts.js` isn't in the repo.** It is generated per machine from
  `lib/ssh-mesh.nix` (repo root) and added to each installed `lib/`. It
  exports `SELF` (this machine's mesh principal), `HOSTS` (every mesh host
  by principal: label, device, drawing, OS). `space-tree` draws `HOSTS`, each
  machine as `mods/space-tree/<drawing>.svg`, a line drawing of that machine
  in one color (the app tints an SVG as a mask). A new mesh host needs an
  entry in `lib/host-kinds.nix`, which an assertion in `workbench.nix`
  enforces, and a drawing.
- **Back to the default branch** (`lib/back.js`, `mods/back-to-master`):
  `pane-menu`'s item opens the dialog on the folder the menu probed, where
  the pane works (`lib/place.js` `paneCwd`: for a Claude Code pane, the
  folder it reports). The same menu has Worktree on that folder (below).
  Its probes and the run are each one
  `sh -c`, so a remote pane costs one round trip per step. The run (save,
  switch, fast-forward, delete) must stay one exec: Esc closes the dialog
  even while it runs, and that ends the dialog's tasks but not an exec
  already started.
- **Trying a change live:** edit the installed copy under
  `~/.config/herdr-app/mods/`. The app reloads a mod on save, and a broken
  save keeps the old version running and shows up in `herdr-app status`'s
  `errors`. `herdr-app check <mod folder>` loads a mod once and reports
  what's wrong. Copy the change back into the repo: the next activation
  replaces the installed folder.
- **Adding a mod:** create `mods/<name>/` with `main.js` and `mod.json`,
  plus `ln -s ../../lib mods/<name>/lib` if it uses `lib/`. Add it to
  `enabledMods` in `workbench.nix`, and to `layout.nix` if it takes a place in
  the layout. New files must be `git add`ed before a build sees them.

## The sidebar tree

`space-tree` is the sidebar's one list. A space is a named category of
terminals, tied to no folder: each terminal in it works wherever it is, and
its row says where. `mods/space-tree/main.js` draws the tree (`lib/tree.js`
has what isn't drawing):

- **Machine**: every mesh host, this computer first, as an open heading
  over a full-width rule: a 32 px drawing of the machine (in `accent` for
  this computer), its name over its OS and how many spaces, its connection
  on the right (this computer, connected, connecting, loading layout, asleep,
  unreachable, needs login), then the fold chevron. On hover a + opens the
  New space dialog for it; folded, the most urgent state inside follows the
  name. A machine that is away keeps its spaces, dimmed, without terminals.
  Once its heading scrolls away, a copy stays pinned at the top until the
  next machine's heading pushes it off.
- **Machine metrics**: while a machine is connected (this computer always),
  its connection on the right gives way to two meters, CPU over RAM, each a
  bar and a percentage. Their tooltip has the exact figures: cores, load,
  GiB used of total, swap, macOS's memory pressure, hc's version and when
  the sample was taken; on the connection it says why there are no meters
  (the machine's `why` from `hc machine ls`, or why the sampler failed).
  - The figures come from `herdr-metrics` (`scripts/metrics.sh`, installed
    by `core.nix` on every herdr-core host), run with `exec` on each
    connected machine every 5 s, all at once, at most one run per machine.
    It prints one line of counters, the same on Linux and macOS (its header
    defines them); `lib/metrics.js` parses it and takes CPU % as the
    difference between two samples, so CPU shows `—` until the second. On
    macOS the CPU counters come from `herdr-cpu-ticks`
    (`scripts/cpu-ticks.c`), as no shipped command prints them.
  - Levels: CPU is a caution from 80 % and critical from 95 %, on the mean
    of the last two figures. RAM is a caution from 80 % and critical from
    92 % on Linux; on macOS, which fills RAM on purpose, by its memory
    pressure level only (warn, critical). Caution is `ansi3`, critical
    `blocked` and semibold.
  - A sample older than 12 s is drawn dim; older than 30 s, the connection
    comes back. A machine whose sampler fails three times in a row (one not
    rebuilt yet has none) is tried once a minute.
  - No runs before the sidebar first draws, while the window is hidden, or
    when the sidebar hasn't drawn for 35 s (it redraws every 30 s while
    shown); drawing it starts them again. On the rail every 10 s, still
    within the 12 s a sample stays fresh: a tile shows only a `blocked` dot
    while a meter is critical, and the figures in its tooltip.
- **Space**: a card in the space's color holding its row and its terminals.
  The row has its fold chevron, its color, its name and how many terminals.
  A click goes back to the terminal last shown in it. A right-click opens
  `space-menu`: New shell, New agent…, Show all, Rename and Close; the + on
  its row, under the pointer, opens it with the first two only
  ([One terminal at a time](#one-terminal-at-a-time)). Spaces drag within their machine (`lib/tree.js` turns a drop into `space.move`
  calls).
- **Terminal**: under its space, in tab and pane order: an agent, a shell or
  a full-screen program, each a row of up to four lines. A click shows it
  alone, and the row of the terminal on screen is the one filled (folded
  away, the row it is folded under has a bar on its edge). A right-click
  opens its menu (`lib/rowmenu.js`): an agent's, a shell's (Rename, Send to
  space, Worktree, Close) or a sub-agent's (Quit, Close).
  The lines:
  1. its program's icon, its name, and on the right its age and state (an
     agent), or how long a command has run (a shell running one, the
     command in mono). A shell at its prompt is quiet; shells have no agent
     state. A pane somebody named (Rename in `pane-menu`, `pane.rename`)
     shows that name.
  2. where it works: the repo's name and the path within the checkout
     (`nixos-configs/modules/herdr`), or outside git the path from home;
     inner folders give way first. A kept-warm agent's cache time is on the
     right.
  3. in a repo, under an elbow: main checkout (branch icon) or linked
     worktree (compare icon in `ansi5`), the branch (`accent`, dim for
     master/main in a main checkout, `@` and the commit when detached), and
     on the right the branch's pull request and its running or failed
     checks; passed ones say nothing. A click copies the branch.
  4. needing you, what it asks: the tool's name, then the command in mono.

  An agent that needs you or has finished is boxed where it stands; the
  header counts both, and a click on a count goes to the next one, opening
  whatever it was folded into. A terminal's hc children (its sub-agents and
  the commands it ran with `hc run`, agent or shell alike) hang under it with
  connectors, their address lines only where they work elsewhere than it.
  Children start
  open, at every depth: a chevron follows the parent's name, and folded, a
  pill counts its direct children in the color of the most urgent state
  under it. A child that needs you boxes the nearest row drawn and asks
  through it; a click on that question shows the child. Folds are kept by
  terminal address (`agents.folded` in the mod's storage), the 100 folded
  last, until the app sees the terminal with children and then without
  them or gone, so its next children start open. A row's tooltip is off from a
  right-click until the pointer leaves it, so it can't come up over the
  row's menu.

Folding a machine, a space or a terminal's children eases its rows shut or
open in GPUI's own transitions (a child row eases in a layer for each fold
it is inside): the rows go one after another, each for its share of the
height, so the group's edge moves as one. The list stays one flat column of
rows (a card is its rows' backgrounds lined up), so a row can be scrolled to.

Pull requests are asked of `gh` one branch at a time, for branches in view
other than master/main, in repos whose origin is on GitHub: a new branch at
once, then every 10 minutes, or every minute while a check runs and the
window is in front (`lib/pr.js` `nextDelay`).

**Send to space** (`lib/send.js`), in `pane-menu` and in the agent's and the
shell's menus, moves a terminal to another space on this
computer, still running, with every terminal under it (its sub-agents and the
commands it started, by `parent`). Its popup lists the other spaces with
their terminal counts and says which spaces the move empties, which herdr then
closes. A click leaves `{ terminal, target }` in shared state
(`space-tree.send`); the sidebar takes it on its next 250 ms look and runs
it there, since herdr moves terminals in the background
and a closing popup would cut the move short. It parks every pane that goes,
then labels each terminal `herdr.space` and `herdr.tab`, which has herdr give
it a tab of its own there, and names panes someone had named. What is on screen
stays there: another terminal is left as it is, and a moved one is shown in its
new space. One that gets no pane is kept back in its
old space, with a notification. A terminal under another is off, saying
what it goes with; so is one on another machine, and one with no other space
to go to.

**Worktree** (`lib/worktrees.js`) is one item, with one popup, in three menus:
the agent menu after Send to space for Claude Code, Codex and opencode, a
shell's row, and `pane-menu` in any git checkout. It starts another agent of the
same kind (a shell, from a shell) in a checkout of the repo the
terminal works in, with its own row in the same space; the terminal itself is left as
it is, nothing sent to it. The row menus leave it out where the sidebar
found no repo, and has it off while git is unknown and the agent's machine is
away. Its popup (`pane-menu`'s `{ worktree }`) asks git afresh on every open,
in one `sh -c` with a 15 s limit: the terminal's own checkout first (`here`,
off), then the main one, then the rest by their branch's last commit, those
whose folder is gone last and off. Every checkout is listed, in a list that
scrolls past six, under a field that filters by branch or folder name. Each
row's second line has the path, how many files changed there (a second
probe, after the list) and the other agents working in it. A click runs
`tab.new` with knownAgents' `run` for the agent's program, else its command.
New worktree… (named from the field when no branch matches it) opens
`pane-menu`'s `{ create }` dialog, which makes the checkout where the shipped
`worktree` mod would (settings.json's `worktrees.directory`/<repo>/<branch>,
in one `sh -c`) and opens it the same way, in the same space. Remove this
worktree…, in a linked worktree, opens the shipped dialog, which closes the
space.

The header's + and a machine's + open the **New space** dialog: a name
(required) and the folder its first terminal starts in, at first the focused
terminal's when that is on the same machine, else home. On this computer
Browse opens the system's folder picker; on another machine the folder is
typed. The folder is resolved on the space's machine (`~` allowed) before
the space is made, and one that isn't there keeps the dialog open, saying so.

With the sidebar narrowed to its rail, each machine is its drawing on a
filled 32 px tile (with its OS under it when another machine shares the
drawing) and each space its number (its Alt+N key) with, while it is
working, needs you or is done, a dot in that state's color. A menu whose
first item ends an agent (a sub-agent's Quit and Close) opens with nothing
selected, so Enter can't end it by accident; ↓ and ↑ start the selection.

The mod also draws its own overlays, told apart by their props: the agent
menu, a shell's menu, a sub-agent's menu, the Rename agent dialog, the New space dialog and
the Quit and Close dialog ([Quit and Close](#quit-and-close)).

## One terminal at a time

The main area shows one terminal, or the cards of Show all: no tabs, no
splits, no zoom. The sidebar is the only list of what is open.

- **`lib/stage.js`** knows what is on screen and is the only way a mod puts a
  terminal there (`show`). Each terminal is a tab with one pane. A tab that was
  split elsewhere (herdr's own commands, an older layout) is zoomed to one of
  its panes, and zoom follows the focus, so its terminals are still shown one
  at a time and each has its row. A sub-agent has no pane: `terminal.show`
  puts it in the pane of its nearest ancestor that has one, until another
  terminal is shown or it ends. Herdr's `pane.close` there would close the
  ancestor, which is why the close keys go to `status-bar` (below).
- **Show all** (`mods/overview`), in a space's menu, shows its terminals as
  cards: state, folder and branch, and what it asks or its last two lines
  (`lib/tail.js`, from `hc read` every 3 s). They are text, not live
  terminals, so nothing is resized. A click shows that terminal; a right-click
  opens its row's menu. The layout's `stage` stack holds the cards and the
  terminal. The cards take the keyboard, so typing reaches no hidden terminal.
- **Back**, first in the status bar, returns to what was on screen before, a
  terminal or the cards, and names it. It goes back through the last 50 and
  skips what has ended.
- **Files and Changes**, the side panel's two views, open and close from the
  command palette (`status-bar`'s `mod.json`).
- **New terminals** (`space-menu`) start in a space: New shell in the folder
  of the terminal last on screen there, New agent… in a popup that picks the
  agent (those installed on the space's machine, or a shell) and the folder:
  the ones in use in the space first, then the most used by `zoxide` there.
  The field filters them; a path typed in it is looked up on that machine.
  The agent is typed at the new shell's prompt (`typeAtPrompt`), so it has the
  folder's direnv environment and leaves the shell when it exits.
- **Work a menu starts** and that takes more than one step (opening a floating
  shell, starting or restarting an agent) is done by `status-bar`, which is
  always drawn (`lib/later.js`): closing a menu stops what it was doing.
  Both, and Show all, are off while the machine is away.

### Floating shells

An agent can have one shell floating over it, in its folder, for a quick
command beside it (`lib/float.js`). `ctrl-\`` or Floating shell in its menus
makes it the first time and shows it in a dialog (`float-bar` over the
terminal), which has the keyboard at once. `ctrl-\``, Hide or a click beside it
hides it; Esc goes to the shell. Hidden, it keeps running, and the agent's row
has a mark, with how long its command has run, that opens it again.

It is an `hc run --no-parent` terminal with no pane and the label
`workbench.float`, so it has no row, no exit note reaches the agent, and herdr
lists it nowhere. **Give it its own row** removes the label and keeps it as a
tab. Sub-agents can have one too; shells can't.

### Keys

Activation edits the app's `keys.json` with `scripts/keys.jq`: it drops the
global keys that split, zoom, swap, resize or move between panes, and the one
that names a tab; points the keys that closed a pane or a tab at
`status-bar.close`, which closes what is on screen (a floating shell first);
and adds `ctrl-\``, `status-bar.float`. `status-bar` takes them because it is
always shown. Every other key is left as it is, and the file as it was before
a change goes to `~/.local/state/herdr-app/keys.<time>.json`. The app writes `keys.json` at its
first start, so on a new machine the next activation does this.

## Where a pane works

A pane works in its program's live folder (`panes()`' `cwd`), except a Claude
Code pane: its process stays where `claude` started, so a `cd` in its Bash
tool or a worktree it entered never shows there. Its status line reports both
(`agent.dir`, `agent.worktree`), and `lib/place.js`'s `paneCwd` prefers them.

- **Pane header.** After the name and before the folder, a branch label says
  where the pane works (`lib/ui.js` `branchLabel`): quiet (muted, branch icon)
  in a main checkout, the branch in `accent` unless it is master/main; the
  compare icon in `ansi5`, the branch in `accent` and an `ansi5` edge in a
  linked worktree. Its tooltip names the repo. Ahead and behind follow
  (`ansi2`, `ansi3`); a detached HEAD shows `@` and the short commit, dim. Outside a repo there is no label. The folder shrinks
  first; a click on the label copies the branch. With a sub-agent shown in the
  pane, all of it is the sub-agent's.
- **Status bar.** After Back, it follows the terminal on screen: its address, then the pull
  request of its branch and its checks, or "no PR for <branch>". The
  branch and ahead/behind are on the pane's label, so the bar doesn't repeat
  them. A pane outside a repo shows neither.
- **Copy herdr context** names the agent's own folder and branch.
- **Git costs.** Each mod asks git once per place however many panes share
  it, when the place is new, when a command or turn there ended, and every
  30 s (60 s in the sidebar) while the window is in front.

## The layout

`layouts/workbench.json` is a snapshot of herdr-app's shipped `main` layout.
Shipped layouts live in the app binary, so they can't be referenced. The
snapshot is kept as shipped; `layout.nix` makes every change at build time:

- `pane-header` as `main`'s pane header and `pane-menu` as `terminal_menu`;
- `main` in a stack, `stage`, with `overview` (Show all) beside it, and the
  `tabs` bar removed from `work`;
- `nixpkgs-prs` appended to `work-body`, when enabled;
- `space-tree` in place of the `spaces` block's mod, and the `agents` block
  removed from `sidebar-lists`: the tree draws the agents under their spaces;
- the `sidebar` 340 px wide, the width `space-tree`'s terminal rows are drawn for;
- `status-bar` in place of the `status` block's `workspace-status`.

Activation installs the result as `layouts/workbench.json`, first saving a
hand-edited copy to `~/.local/state/herdr-app/`. Once per machine it also
switches to the layout (`herdrWorkbenchLayout`).

**Re-snapshotting** after upstream changes `main`:

1. `herdr-app do layout.clone --name main --as main-snapshot` writes
   `~/.config/herdr-app/layouts/main-snapshot.json`. It also switches the
   window to the copy; switch back afterwards.
2. Copy it over `layouts/workbench.json` and delete the clone.
3. `nix build .#checks.x86_64-linux.herdr-layout` fails by name if a node
   `layout.nix` or the mods rely on (`main`, `tabs`, `work`, `work-body`,
   `sidebar-lists`, `spaces`, `agents`, `sidebar`, `status`, `panel`,
   `panel-body`) was renamed.

## Tests

```bash
nix build .#checks.x86_64-linux.herdr-layout   # layout.nix, every option combination
nix build .#checks.x86_64-linux.herdr-js       # lib/ and the mods' pure logic; each mod parses
nix build .#checks.x86_64-linux.herdr-scripts  # hook scripts and the hooks.json merge
nix build .#checks.x86_64-linux.herdr-headless # a herdr-core host with no desktop sets every label
```

CI runs all four on pull requests (the `herdr-tests` job in
`.github/workflows/pr-build.yml`). The first three also exist for
`aarch64-darwin`. `herdr-headless` (`tests/headless.nix`) evaluates Nexus's
Home Manager configuration: the label producers, `herdr-metrics` and the
Claude Code mods are there, the workbench's mods are not.

- **JS** (`tests/js/*.test.mjs`, `node --test`). `tests/js/hooks.mjs`
  resolves `herdr`, `gpui-kit` and `gpui-base`, which only the app provides,
  to stubs in `tests/js/stubs/`. A test installs handlers with
  `mock({ exec, hc, ... })` and inspects `calls`. A herdr function with no
  handler throws, so a test can't depend on one by accident. To run them
  locally: `cd tests/js && node --import ./hooks.mjs --test`.
  `back.test.mjs` is the exception: its `exec` runs real `sh` and `git` in
  throwaway repos, so `lib/back.js`'s scripts are tested against git itself
  (the check has `git` on its PATH).
  The gpui stub builds a tree of the elements a view draws, with their ids and
  `on_*` handlers, and `find(root, id)` from `gpui-kit` looks one up, so a test
  can render a view and click it. `lib/hosts.js` resolves to
  `stubs/hosts.mjs`. `space-tree.test.mjs` does this for every "+" that makes
  a space, `space-tree-rows.test.mjs` for the tree's rows, chips, drags and
  machine meters, `metrics.test.mjs` for `herdr-metrics` lines as the
  hosts printed them, `stage.test.mjs` for what comes on screen,
  `float.test.mjs` for floating shells and their bar, and `overview.test.mjs`
  for the cards.
- **Scripts** (`tests/scripts/run.sh <scripts dir>`) run each hook with a fake
  `hc` that logs its arguments. `claude-statusline.sh` runs with a fake `npx`
  (the renderer). `claude-title.sh` runs against an `hc` that answers `hc get` with the
  labels a case gives it; `claude-session.sh`'s branch cases run against an
  `hc` that answers `get` and `ls` with a tree. `keys.jq` runs on a small
  `keys.json`.
- **Not covered:** how anything looks (there's no headless gpui), the
  parts of `status-bar/main.js` that need the live app, and
  `scripts/metrics.sh` itself, which reads the real `/proc`, `sysctl` and
  `vm_stat`. For those, use
  `herdr-app check` and `herdr-app shot`.
