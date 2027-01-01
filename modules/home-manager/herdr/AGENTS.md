# Agent instructions: herdr module

How to change this module: its mods, their look, how they're tested and how they
reach the app. Architecture (files, terminal labels, the layout) is
in [README.md](README.md); read it first. Repo-wide rules are in the root
`AGENTS.md`.

Before writing a mod, run `herdr-app --skill` and read the installed API guide,
`~/.config/herdr-app/AGENTS.md`, with `herdr.d.ts` and `gpui-kit.d.ts` beside
it. They are generated for the installed version and are the API's source of
truth.

## Design reference

The **Herdr** design canvas is the visual reference:
<https://claude.ai/artifact/T6JAEvwygm7noNLeWec451> (private to the owner).

- Its **Design system** page draws what the mods render, from their code:
  - Foundations: theme tokens with their Dracula values, type, shape, icons;
  - Sidebar tree (`space-tree`);
  - Pane headers (`pane-header`);
  - Menus and dialogs.
- Its **Sidebar tree** page holds every row of `space-tree` in every state
  (terminal rows, machine headings, the pinned heading), the New space
  dialog, what each row does, and the tree as built.
- Its **Send to space** page holds the menus' item, its popup of spaces
  and every state, and the move as built.
- Its **Side panels** page holds `nixpkgs-prs`.
- Its **Back to master** page holds the pane menu's item and the
  `back-to-master` dialog in every state.
- Its **PR and CI status** page holds the status bar (`status-bar`) with
  the focused terminal's branch, PR and checks, and the PR on the sidebar
  rows' checkout line, as built.
- Its **Keep cache warm** page holds the pane header's switch in every
  state, the sidebar rows' warm mark and the failure notification, as built.
- A feature or mod with many states gets its own page or section like
  these, not a corner of a Design system artboard.

The canvas is the source of truth for design, and it changes only through an
accepted draft. It shows only the current state: no mockups, no earlier
versions, no "before" comparisons. Those stay on the draft canvas.

1. **Draft first.** For any change to what a mod draws (new mod, new state,
   new row, restyle), make a draft before writing code.
   - The draft is a *separate* Design canvas, titled `Herdr draft: <change>`.
   - It holds the new or changed artboards, drawn in the main canvas's tokens
     and patterns, showing every state the change adds.
   - Present the draft's link to the user and wait for acceptance. Revise the
     draft until it's accepted. Never edit the main canvas for an unaccepted
     change.
2. **Build to the draft.** Implement what the accepted draft shows. Once
   built, check it in the sandbox (Testing, step 6 below). Where the build
   had to differ, say so in your report.
3. **Merge what was built.** Bring the main canvas to the built state:
   - the feature's own page (create it if new), with every state as built
     ("As built ·"), from sandbox screenshots where they help;
   - every Design system artboard the change affects (Foundations for a new
     token or icon, Sidebar, Menus, and so on);
   - remove or redraw whatever the change made untrue: superseded boards,
     states and notes. Nothing on the canvas may describe how it used to be.

Rules the mods follow, and new ones should too:

- **Theme tokens, never hexes** (`t.chrome`, `t.popover`, `t.dim`,
  `t.ansi5`…), so every theme works; `tests/js/theme.test.mjs` allows only
  `MARK` (`lib/ui.js`) and the avatar letter `#ffffff`.
- **Fixed meanings:**
  - `ansi2` is ahead, connected or OK;
  - `ansi3` is behind or a caution;
  - `ansi5` is a linked worktree;
  - `blocked` is an error or "needs you";
  - `working`, `done` and `idle` are agent states only;
  - branch names are mono in `accent`.
- **One terminal at a time.** The main area holds one terminal or Show all's
  cards: never a split, a tab bar or a zoom. A mod puts a terminal on screen
  only through `lib/stage.js` `show()`, and a new terminal always has a row in
  the tree (a floating shell, which its agent's row marks, is the one
  exception). Exactly one row is filled (`selected`): what is on screen. A
  boxed row is filled more instead (`+24`).
- **Quiet by default.** A space or machine row shows a status marker only
  while something is going on (working spinner) or needs you (blocked or
  done dot), and only when folded: open, its agents say it. An idle agent is
  a hollow ring; a shell at its prompt shows nothing.
- **Attention in place.** An agent that needs you or has finished is boxed
  on its own row, in that state's color (fill `+14`, border `+40`). No agent
  is pinned or listed twice.
- **Three levels, three looks.** A machine is an open heading over a rule,
  the one thing in the tree with no box; a space is a card in its color; a
  terminal is a row inside its space's card. Folding a machine, a space or a
  parent's children eases (180 ms), never jumps.
- **Children start open.** A terminal with live hc children (sub-agents,
  commands it ran with `hc run`) shows a chevron after its name, at any
  depth, and starts open. Folded, a pill in place of its state mark counts
  its direct children, in the color of the most urgent state under it
  (quiet when idle), and a child that needs you boxes the nearest row drawn
  and asks through it. Open, a row shows its own state: each child flags
  itself, once.
- **Sizes.**
  - Machine heading: no fill, padding 6/8/8/4, a 32 px drawing of the
    machine, name 15/600 over OS · spaces 11.5, a 1 px `border` rule under
    it; 18 above every machine but the first.
  - Space card: fill `+0d` and edge `+30` of the space's color, radius 10,
    px 4 and 4 at its ends; cards 6 apart. Its space row: 32 high, radius 8,
    name 13/500.
  - A terminal row: padding 9/10 with its icon in a 33 px gutter, radius 8;
    its lines (name 20, folder 17, checkout 17, question 18) are dropped when
    they have nothing to say.
  - The sidebar is 340 px wide.
  - Show all's card: 340 × 150, radius 10, padding 12/14, 10 apart.
  - Floating shell: a dialog 860 × 520, its bar 34.
  - Menu item: 31 high (44 with a sub line), px 8, gap 9, radius 7, in a
    popup with p 5.
  - Dialog: p 18, title 15/600, buttons 32 high with radius 8. The primary
    button is `solid`; the secondary is `raised` with an `input` border.
  - Icons: 14 in menus and for a row's program and state, 12 for the rest of a row.
  - Fonts: UI is the settings' UI font (Geist); branches and paths are mono.
- **Copy:** plain words, sentence case, no exclamation marks. A disabled item
  says why in its hint ("needs you", "asleep").

## Making a mod

1. **Clone, don't edit, shipped mods.** Herdr owns `menu`, `spaces`,
   `worktree` and the rest, and replaces them at start. Copy what you need into
   `mods/<name>/`, as `pane-menu` and `space-menu` copy `menu`'s items.
2. **The folder.** Create `mods/<name>/main.js` (`export default class … extends
   View`) and `mod.json` (`{ "place": "none" }` for a layout block or overlay;
   add `"overlay": { width, height }` for a popup). Put assets beside them and
   reference them as `mods/<name>/<file>.svg`.
3. **Shared code goes in `lib/`.** Link it with `ln -s ../../lib mods/<name>/lib`
   and import `./lib/<file>.js`. Keep logic that isn't drawing in `lib/` or a
   sibling file with no gpui imports, so Node tests can load it.
   `lib/hosts.js` is generated per machine at build time (README › Mods), so
   it isn't in the repo.
4. **Install it.** Add it to `enabledMods` in `workbench.nix`, under the option
   that brings it. If it takes a place in the layout, add it to `layout.nix`
   and to `tests/layout.nix`. Document a new option in its `mkEnableOption`.
5. **`git add`** the new files before any `nix build`; the flake only sees
   tracked files.

## Testing

Work through these in order. A step that can't fail proves nothing, so for
each new test break the code once and watch the test fail before trusting it.

1. **Unit tests** (`tests/js/*.test.mjs`, `node --test`).
   - Run them with `cd tests/js && node --import ./hooks.mjs --test`.
   - `herdr`, `gpui-kit`, `gpui-base` and `lib/hosts.js` resolve to stubs.
   - The gpui stub records the element tree, so a test can `render()` a view,
     `find(tree, id)` an element and call its `on.on_click`
     (`space-tree.test.mjs`).
   - `mock({ exec, hc, … })` installs handlers, and `calls` records every call.
     A herdr function with no handler throws.
   - Test command sequences and their order.
   - Use real input shapes: capture `hc get --json` or a Codex rollout line
     rather than inventing one.
2. **Script tests** (`tests/scripts/run.sh`). They run the hook scripts as
   `writeShellApplication` would (`set -euo pipefail`), with a fake `hc` on
   PATH.
3. **Flake checks.** Build `herdr-layout`, `herdr-js` and `herdr-scripts`:
   `nix build .#checks.x86_64-linux.<name>`. CI runs them on PRs
   (`herdr-tests` in `pr-build.yml`).
4. **Load check.** `herdr-app check <mod folder>` loads a mod and renders it
   once; a non-zero exit gives the error. Run it on the *built* folder
   (`herdr-mods` in the home-manager generation), which has `lib/` filled in,
   not on the repo folder.
5. **Refactors: diff against a baseline.** Before a change that should alter
   nothing visible, snapshot what the module produces. Do the same after, then
   diff modulo store paths:
   - `nix eval --json` of the herdr parts of each host's `home-manager.users.<u>`
     (activation scripts, Claude settings, packages, units);
   - the files a simulated activation installs into a fake home (run the
     `herdrWorkbenchMods` / `herdrWorkbenchLayoutFile` script text with `run()`
     defined and paths rebased). Compare contents and modes.
6. **Live, in the sandbox.** `tests/e2e/sandbox.sh up <mods> <layout> [machine…]`
   starts a separate herdr-core session (here and on each machine named), a
   separate app home, and herdr-app on an Xvfb display. Your own window,
   terminals and spaces are never touched.
   - Run `. /run/user/$UID/herdr-e2e/env` to point the session at it. In a
     script, exit when `up` fails or that file is missing: without it,
     `herdr-app` and `hc` drive your real window.
   - Drive it with `herdr-app do <command>`, `click X Y [3]` (window
     coordinates, as `herdr-app shot` shows them; 3 is right-click) and
     `$XDO key Escape`.
   - Check `herdr-app status` (`errors` must be `[]`), and look at every
     `herdr-app shot <png>`.
   - Assert end results from outside the app: `git` on both machines, `hc ls`.
   - Use throwaway repos for features that write, never real ones. For
     machine-to-machine features, give the far clone the same path relative to
     home and the same `origin`.
   - Run `sandbox.sh down [machine…]` when done. Afterwards check
     `pgrep -af herdr-e2e` is empty and your real cores still list their
     terminals.
7. **Live, in your own window** (only after the above). Copy the built mod into
   `~/.config/herdr-app/mods/<name>` (back up the old folder first). The app
   reloads it on save; a broken save keeps the old version and shows in
   `status`. To prove a file is really loaded, break it once and watch
   `status` report it, then restore it.

Gotchas from doing this:

- **Socket paths are capped at 107 bytes.** Both `hc`'s
  (`$XDG_RUNTIME_DIR`) and the app's (`$HERDR_APP_HOME/herdr-app.sock`) go
  over the limit in a long scratch path. That's why the sandbox lives under
  `/run/user/$UID`.
- **`status` misses drawing errors.** Its `errors` lists mods that failed to
  load. One that throws while drawing shows an error box in its place, which
  only `herdr-app shot` tells, and `herdr-app check` draws a mod once with
  nothing in it.
- **Claude hooks live in one definition.** `custom.claude-code.extraSettings`
  is `types.attrs`, which merges shallowly: a second `hooks` set would replace
  the first. Every Claude hook is in `core.nix` (README).
- **Store machine names, not null, in data another machine reads.** "null =
  this computer" means something different on each machine.
- **`space.new` from a mod: name the machine.** Left out, `machine` is the
  focused space's machine, not this computer. Pass `""` for this computer.
- **Closing an overlay ends its tasks.** A `cx.spawn` started by a dialog
  stops when the dialog closes, so a dialog that runs a job closes itself only
  once the job is done. A menu closes first: any function it calls stops at its
  next `await`, `cx.spawn` or not. Hand such work to `lib/later.js`.
- **Esc closes a dialog that is still working.** Its `cx.spawn` tasks end,
  but an `exec` already running finishes. Work that must not stop halfway
  goes in one `sh -c` exec, with nothing after it that matters.
- **`herdr-metrics`' line is a contract between hosts.** The mod runs the
  copy installed on each machine, and a machine not rebuilt keeps the old
  one. Change its fields in `scripts/metrics.sh`'s header and
  `lib/metrics.js` `parse` together, and expect "Metrics unavailable: parse
  error" in a heading's tooltip until every host is rebuilt.
- **`exec` limits.** It has a 30 s limit and no stdin. Wrap anything that
  needs a pipe, an env var or a temp index in `sh -c`, as the
  `lib/agents.js` `INSTALLED` script does.

## Activation

Mods reach the app through Home Manager, never by hand-installing them.

1. **Build and verify.** Build the host's system
   (`nix build .#nixosConfigurations.<Host>.config.system.build.toplevel`) and
   eval the others, as the root `AGENTS.md` describes. Darwin hosts install
   the mods too.
2. **The user switches** (deploys are the user's). The activation scripts in
   `workbench.nix` replace each enabled mod's folder, discarding hand edits.
3. **Check.** `herdr-app status` must show `"errors": []`. Then look at a
   `herdr-app shot`. The running window reloads changed mods, so no restart is
   needed.
