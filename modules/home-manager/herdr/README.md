# herdr module

Home Manager module for [Herdr](https://github.com/herdrdev): `herdr-core`
(`hc`, the server that runs terminals and agents) and the `herdr-app` desktop
app with the `workbench` layout and its mods. It is the `herdr` feature, which
a user has by listing it (in the `matteo-dev` bundle, so also
`matteo-desktop`; `docs/dendritic-handbook.md` §11). Options are under
`custom.herdr`; see `default.nix` and `workbench.nix` for each one's
description.

| Path | What |
|------|------|
| `default.nix` | Imports the rest; `desktop` |
| `core.nix` | herdr-core, the app, its theme, Claude sessions resumed after a reboot, the Claude Code mods (keep cache warm, sub-agents), and the hook that hands a rename to Claude Code. Holds every Claude Code hook (see below) |
| `agent-labels.nix` | The terminal labels the mods draw, set from inside each agent (Claude statusLine, Codex hooks, opencode plugin) |
| `workbench.nix` | `workbench.*` options, the mod build and install, `lib/hosts.js`, the layout file and the first switch to it |
| `layout.nix` | Pure: which optional mods are on → the layout tree |
| `layouts/workbench.json` | Snapshot of herdr-app's shipped `main` layout |
| `mods/<name>/` | One herdr-app mod each: `main.js`, `mod.json`, assets |
| `claude-mods/<name>/` | Mods for Claude Code, not herdr-app, each a plugin of its own: `keep-warm` (see [Keep cache warm](#keep-cache-warm)) and `subagents` (see [Quit and Close](#quit-and-close)) |
| `lib/` | JS shared by the mods (linked in as `mods/<name>/lib`) |
| `scripts/` | Hook scripts and the opencode plugin |
| `tests/` | Flake checks; see [Tests](#tests) |

## How the pieces talk: terminal labels

Mods can't see inside an agent, so each agent writes what the mods draw onto its
own terminal as `hc label` key/values. Mods read them from `terminals()`. An
empty value removes a label.

Every user with herdr sets them, headless machines included:
an agent on a headless host is drawn by the app on another machine, which can
show only the labels the agent's machine writes. The `workbench.*` options
decide what this machine's app draws, not which labels its agents set.

| Label | Set by | Read by |
|-------|--------|---------|
| `agent.model`, `agent.effort`, `agent.ctx`, `agent.ctxk`, `agent.version` | `claude-statusline.sh` (Claude's statusLine), `codex-labels.sh` (Codex hooks), `opencode-labels.js` | `space-tree` |
| `agent.cache_until`, `agent.cache_ttl`, `agent.cache_session` (the session they describe: a resumed one keeps them until its first request) | `claude-statusline.sh` only | `space-tree` (cache-expiring flag); `lib/warm.js` and the `herdr-keep-warm` mod (see below) |
| `agent.keep_warm` | the person, from `pane-header`'s or `agent-peek`'s switch, on the terminal and its branch (`lib/warm.js`); copied from its parent by `claude-session.sh` when a sub-agent starts, cleared by it on the terminal and its branch when the session is quit; set again by `lib/agents.js` after a restart | `lib/warm.js` (`pane-header`, `agent-peek`, `space-tree`); the `herdr-keep-warm` mod |
| `agent.warm_state`, `agent.warm_failed` | the `herdr-keep-warm` mod; cleared by `claude-session.sh` when the session is quit | `lib/warm.js`: `pane-header` and `agent-peek` ("Refreshing", "Cache cold"), `space-tree` (the failure notification) |
| `agent.subagents` (Claude Code's own sub-agents still going: a JSON array of `{ description, type, status }`, at most the newest 8; absent when none) | the `herdr-subagents` mod, on change only, emptied at session end | `lib/end.js`: `space-tree` (the row's count chip, the Quit and Close dialog), `pane-menu` |
| `agent.ask` | `agent-ask.sh` (Claude and Codex hooks), `opencode-labels.js` | `space-tree` (the second line of an agent that needs you) |
| `agent.ask_detail` | `agent-ask.sh` | no mod reads it yet |
| `claude.session`, `codex.session`, `opencode.session` | `claude-session.sh`, `codex-labels.sh`, `opencode-labels.js` | `lib/agents.js` (restart on a newer version); `claude-resume.sh` (resume after reboot) |
| `agent.name`, `agent.name_base`, `agent.name_session` | the person, from `space-tree`'s or `pane-menu`'s Rename (`lib/name.js`); removed by `claude-title.sh` once Claude Code has the name, or when another session runs there | `lib/name.js` (`space-tree`, `pane-header`, `pane-menu`); `claude-title.sh` |
| `claude.name` (the name a person gave the session, by `/rename` or Rename; absent otherwise) | `claude-statusline.sh` | `lib/name.js` |
| `claude.auto_title` (the title Claude Code made up for a session nobody named; absent once named) | `claude-statusline.sh` | `space-tree` (the row's tooltip) |
| `claude.title` | `claude-title.sh` (Claude hooks) | `claude-title.sh` |
| `agent.dir`, `agent.worktree`, `agent.worktree_branch` (the session's working folder, and the worktree it entered: `workspace.current_dir`, `worktree.path`, `worktree.branch`) | `claude-statusline.sh`, only when one of them changed | `lib/place.js` `paneCwd` (`pane-header`, `agent-peek`, `space-tree`, `space-menu`, `status-bar`); `lib/context.js` |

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
decides what it shows). The header's split, zoom and close buttons keep their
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
  as an agent row does. A click on a sub-agent opens it in a dialog of its own
  (`space-tree`'s `peekAgent`): the `agent-peek` bar over its terminal. Like
  Herdr's peek, it dims the window behind it and a click beside it closes it.
  The bar shows the sub-agent's state as its row does (`lib/end.js`
  `kidStatus`: a finished one is idle, an error needs you), and offers "Go to
  pane", or "Open in tab" (`terminal.keep`) for one without a pane. It takes
  the keyboard when its terminal is clicked: `pane.focus` finds only the
  layout's own terminal blocks, not a window's. Herdr's own
  peek (Ctrl-click on an address) has no switch: a layout can't replace its
  bar.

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
doesn't change. Each refresh re-reads the whole context at the cached rate
and counts toward the plan's usage, for as long as the switch is on: each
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
**Close**; a sub-agent's row has a menu of its own with only those two (a
click still peeks), and `pane-menu` has Quit above Close pane on an agent's
pane. `lib/agents.js` does the work and `lib/end.js` says what it will do.

- **Quit** is the agent's own quit (`APPS[app].quit`: `/exit`, `/quit`,
  Ctrl+C), as a person would type it: `quitAgent()`, which `restartAgent()`
  also uses. A working agent is interrupted first (`hc interrupt`; Codex quits
  mid-turn). Claude Code's "Background work is running" is answered with
  Enter, which picks "Exit and stop tasks". It waits up to 30 s for the shell's
  prompt, or for the terminal to end when the agent was its program. The pane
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
  its parent removes it as it would any helper. The pane closes. Claude Code runs SessionEnd with
  reason `other`, so the session stays resumable by hand
  (`claude --resume <id>`), but its terminal is gone, so a reboot doesn't
  resume it.
- **Ask first.** Both open a dialog (`space-tree`, `{ end }`) that asks when
  the agent is working or needs you, has a live hc sub-agent, has Claude
  Code sub-agents of its own running, or is kept warm. It lists the hc
  sub-agents as a tree and Claude Code's own beside them, and says what is
  left. Where a closed pane leaves a resumable session (Close, Close pane), it
  shows the resume command whole, in a box of its own that a click copies.
  With none of those it doesn't ask, but opens already running: the
  dialog, not the closed menu, owns the job, and it closes itself when done.
  It can't be cancelled while it works; a quit that didn't take after 30 s
  offers Close. Close pane asks in the same cases and otherwise closes at
  once; pane-header's × and the `pane.close` key never ask: the app runs them
  with no hook.
- **Claude Code's own sub-agents** (the Agent tool) have no terminal. The
  `herdr-subagents` mod (`claude-mods/subagents`) writes the ones still going
  from `$.agent.list()` to `agent.subagents`, on change only (checked every
  2 s and after each spawn or report), and empties it when the session ends.
  The row shows their count as a chip; the dialog lists them. Quit and Close
  both stop them. Its label logic is `hooks/label.js`, covered with
  `register.ts` by `tests/js/subagents.test.mjs`.

### The plan-limit file

`custom.herdr.workbench.claudeLimitsFile.enable` (off by default; on only on
BrightFalls) also records Claude Code's plan-limit reading, the `rate_limits`
its status line receives, for a desktop shell to show. The statusLine command
becomes `claude-statusline-limits` (`scripts/claude-limits.sh`), which writes
`$XDG_RUNTIME_DIR/desk/claude-limits.json` and then hands the same input to the
unchanged `claude-statusline`. The file is one JSON line holding `written_at`
and the `seven_day` and `five_hour` windows (`null` when absent), each with
`used_percentage`, `resets_at`, `evidence_at`, its own `written_at` and `kind`,
and nothing else. Every session on the machine writes it, each with the
reading its own session last received, and an idle session keeps reporting
the figure from its last API answer (status lines re-run every 10 s), so each
window is merged with the file's by **newest evidence**. A reading's evidence
time is the modification time of the session's transcript
(`transcript_path` in the status line's input), written at about that
answer; the script takes the mtime and never opens the file. A time in the
future counts as now; no transcript, or one that cannot be stat'ed, is no
evidence, older than any. `kind` is `fresh` when the evidence was at most
60 s old at the write, else `stale`. A window missing from the input keeps
the file's. Two `resets_at` at most 60 s apart are the same window (a
reading can give one window's a few seconds apart; the shortest window is
300 minutes): only one more than 60 s later wins, as a new window,
and only one more than 60 s earlier is ignored. The same window goes to the
newer evidence even when its value is lower, since a limit can be reset
within a window, and the winner is written with its own `resets_at`.
Evidence times at most 60 s apart, or both absent, are a tie, and a tie
keeps the higher value: two live sessions answering seconds apart report
slightly different figures, and 60 s is far above that gap and far below the
hours between an idle session's answer and a live one's. A file from before
`evidence_at` is read as having no evidence and rewritten in the new form at
the next call. One weakness: a session writes the user's next prompt to its
transcript before the API answers, so for that moment it reports its old
figure with a new mtime and can win; its own status line corrects it once
the answer arrives. The file is replaced atomically when the merged windows
differ from it, and otherwise only every 900 s while a session reports the
current window (a `resets_at` within 60 s of the merged one's), so
`written_at` is the last time a running session reported it. An input with no usable
window never writes, and the file is never deleted. Read-merge-write is not
locked: two sessions writing at once can lose one update, until the loser's
next status line. It is written inside and outside herdr terminals;
every failure is silent. BrightFalls's Quickshell token panel and bar item read
it (`modules/home-manager/desk/`). With the option off, the
statusLine command is `claude-statusline` as before.

All Claude Code hooks are in one definition in `core.nix`:
`custom.claude-code.extraSettings` is `types.attrs`, which merges shallowly,
so a `hooks` set anywhere else would replace them.

herdr and the agents are separate features a user lists, so a herdr user
may lack an agent. The Claude hooks, statusLine and mods are set only for a user
that lists `claude-code` (`options.custom ? claude-code`), the Codex hooks for
one that lists `codex` (`programs.codex.enable`, which only that feature
sets), and the opencode plugin for one that lists `opencode`
(`options.custom ? opencode`).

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
  by principal: label, device, OS). `space-tree` draws `HOSTS`. A new mesh host needs an entry in
  `hostKinds` in `workbench.nix`, which an assertion enforces.
- **Back to the default branch** (`lib/back.js`, `mods/back-to-master`):
  `space-menu`'s item opens the dialog. Its probes and the run are each one
  `sh -c`, so a remote space costs one round trip per step. The run (save,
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

`space-tree` is the sidebar's one list. `lib/tree.js` decides its shape and
`mods/space-tree/main.js` draws it:

- **Machine**: every mesh host, this computer first.
- **Folder**: one git repo on that machine (its checkouts share a git common
  dir). A space outside git, or a repo with one space open, is a single row
  that is the space itself.
- **Checkout**: a space, called by its branch. The main checkout leads and is
  dim on master/main; a linked worktree has the compare icon. A name somebody
  gave the space shows before the branch, unless the branch or the repo
  already says it.
- **Agent**: under its space, in tab and pane order, its sub-agents under it.
  A click on a sub-agent opens it in its own peek dialog (`agent-peek`).
  One that needs you or has finished is boxed where it stands; the header
  counts both, and a click on a count goes to the next one, opening whatever
  it was folded into. In a space with several tabs, an agent row shows a tab
  icon and its tab's name. Its tooltip is off from a right-click until the
  pointer leaves the row, so it can't come up over the row's menu.

With the sidebar narrowed to its rail, each space is its number (its Alt+N
key) and, while it is working, needs you or is done, a dot in that state's
color. A menu whose first item ends an agent (a sub-agent's Quit and Close)
opens with nothing selected, so Enter can't end it by accident; ↓ and ↑ start
the selection.

Where a space is, and so which folder it sits in, is `lib/place.js`'s
`place()`, the one rule `space-tree`, `space-menu` and the pane headers share:
the space's pinned home, else its first pane with a folder in tab order, else
the folder it was made in. Without a pin, a space follows that first pane: a
`cd` there moves the whole space to another folder. "Pin this checkout as the
space's home" in the space menu stores the space's current place in
`shared("space.homes")` (per computer, like the avatar colors), and the
checkout row of that space shows a pin (a folded folder row shows it for
the checkouts inside, a single row for itself). A pinned folder that is gone
(a removed worktree) falls back to the live rule; "Unpin" removes it.

A pane works where its program is, which can be elsewhere than its space
(see [Where a pane works](#where-a-pane-works)). An agent row whose pane is in
a linked worktree of the space's repo, or in another repo, gets a second
line under its name with where it works: the compare icon and the branch
for a worktree, the repo's name and the branch for another repo. A click on
it copies the branch. One that needs you shows what it asks there instead,
and the branch goes in its tooltip. One in the space's own checkout has one
line. A checkout row whose space has panes in other checkouts ends in "+N",
and its tooltip names them.

Machines and folders fold; folded, they show the most urgent state inside.
A folder drags within its machine (all its spaces move together) and a
worktree within its folder; `lib/tree.js` turns a drop into `space.move`
calls. A machine that is away keeps the rows it had, dimmed, without agents.
The mod also draws its own overlays, told apart by their props: the agent
menu, a sub-agent's menu, the folder menu, the Rename agent dialog and the
Quit and Close dialog ([Quit and Close](#quit-and-close)).

## Where a pane works

A pane works in its program's live folder (`panes()`' `cwd`), except a Claude
Code pane: its process stays where `claude` started, so a `cd` in its Bash
tool or a worktree it entered never shows there. Its status line reports both
(`agent.dir`, `agent.worktree`), and `lib/place.js`'s `paneCwd` prefers them.

- **Pane header.** After the name and before the folder, a branch label says
  where the pane works (`lib/ui.js` `branchLabel`): quiet (muted, branch icon)
  in the space's own checkout; the compare icon in `ansi5`, the branch in
  `accent` and an `ansi5` edge in a linked worktree of the space's repo; the
  repo's name, then the branch, with an `ansi3` edge in another repo. Ahead
  and behind follow (`ansi2`, `ansi3`); a detached HEAD shows `@` and the
  short commit, dim. Outside a repo there is no label. The folder shrinks
  first; a click on the label copies the branch. The sub-agent peek bar
  (`agent-peek`) shows the same label.
- **Status bar.** It follows the focused pane: its address, then the pull
  request of that pane's branch and its checks, or "no PR for <branch>". The
  branch and ahead/behind are on the pane's label, so the bar doesn't repeat
  them. A pane outside a repo shows neither.
- **Copy herdr context** names the agent's own folder and branch, not its
  space's.
- **Git costs.** Each mod asks git once per place however many panes share
  it, when the place is new, when a command or turn there ended, and every
  30 s (60 s in the sidebar) while the window is in front.

## The layout

`layouts/workbench.json` is a snapshot of herdr-app's shipped `main` layout.
Shipped layouts live in the app binary, so they can't be referenced. The
snapshot is kept as shipped; `layout.nix` makes every change at build time:

- `pane-header` as `main`'s pane header and `pane-menu` as `terminal_menu`;
- `nixpkgs-prs` appended to `work-body`, when enabled;
- `space-tree` in place of the `spaces` block's mod, and the `agents` block
  removed from `sidebar-lists`: the tree draws the agents under their spaces;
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
   `layout.nix` or the mods rely on (`main`, `work-body`, `sidebar-lists`,
   `spaces`, `agents`, `sidebar`, `status`) was renamed.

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
Home Manager configuration: the label producers and the Claude Code mods
are there, the workbench's mods are not.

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
  a space, `space-tree-rows.test.mjs` for the tree's rows, chips and drags,
  and `agent-peek.test.mjs` for the peek dialog's bar.
- **Scripts** (`tests/scripts/run.sh <scripts dir>`) run each hook with a fake
  `hc` that logs its arguments. `claude-limits.sh` runs with a fake `date` (the
  clock), a fake `npx` (the renderer) and a temporary `XDG_RUNTIME_DIR`.
  `claude-title.sh` runs against an `hc` that answers `hc get` with the
  labels a case gives it; `claude-session.sh`'s branch cases run against an
  `hc` that answers `get` and `ls` with a tree.
- **Not covered:** how anything looks (there's no headless gpui), and the
  parts of `status-bar/main.js` that need the live app. For those, use
  `herdr-app check` and `herdr-app shot`.
