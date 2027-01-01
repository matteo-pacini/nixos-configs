// The status bar: Back, which returns to what was on screen before, then the
// focused terminal. A copy of herdr-app's shipped
// `workspace-status` mod (machine, agents, palette hint) with that terminal's
// address and its branch's GitHub pull request, state and checks. It follows
// where the focused pane works (lib/place.js paneCwd), so a cd in any pane
// moves it; the pane headers and the sidebar show each pane's branch. Being
// always shown, it also takes the keys of scripts/keys.jq: `status-bar.float`
// shows or hides the floating shell of the agent on screen, `status-bar.close`
// closes the terminal on screen. And it finishes the work of menus that have
// closed (lib/later.js), and shows or hides the side panel's Files and Changes
// for the command palette's entries (mod.json).

import { View, div, svg } from "gpui-kit";
import { h_flex } from "gpui-base";
import { spaces, agents, panes, terminals, focused, layout, theme, run, window, keys, settings, nextCommand } from "herdr";
import { find, location, openUrl } from "./lib/ui.js";
import { gitInfo, origin, plain } from "./lib/git.js";
import { lookup, nextDelay, counts, tooltip, checksUrl, onGitHub } from "./lib/pr.js";
import { paneCwd } from "./lib/place.js";
import { APPS, restartAgent, startAgent } from "./lib/agents.js";
import { closeTerminal } from "./lib/end.js";
import { floatOf, floatsOver, openFloat, ownRow } from "./lib/float.js";
import { takeJobs } from "./lib/later.js";
import { terminalName } from "./lib/name.js";
import { allShown, onScreen, show, showAll } from "./lib/stage.js";

// How often a place's git is looked at again while the window is in front:
// commits and pushes from outside a pane's turn move the branch.
const FALLBACK = 30000;
// Narrower than this, the PR title goes and a failed check's name shortens.
const WIDE = 1000;

// What lib/later.js can ask for.
const LATER = { openFloat, ownRow, startAgent, restartAgent: (address, app, session) => restartAgent(address, APPS[app], session) };

// How many views Back can return through.
const KEEP_VIEWS = 50;

// What is on screen: { terminal } or { all: a space's id }; null for nothing.
function view() {
  const all = allShown(), terminal = all ? null : onScreen();
  return all ? { all } : terminal ? { terminal } : null;
}
const same = (a, b) => a?.all === b?.all && a?.terminal === b?.terminal;
const there = (v) => (v.all ? spaces().some((s) => s.id === v.all) : terminals().some((k) => k.address === v.terminal && k.state === "live"));

const where = (loc) => JSON.stringify([loc.on ?? null, loc.cwd]);

export default class StatusBar extends View {
  init(_props, cx) {
    this.git = {}; // where() -> lib/git.js info, null: not a repo
    this.checked = {}; // where() -> when it was last looked at
    this.origins = {}; // info.repo -> origin URL or null
    this.prs = {}; // JSON [repo, branch] -> { pr (null: none), next }
    this.pending = new Set();
    // The focused terminal's { on, cwd, terminal (its address, null: unknown) },
    // kept while a mod pane has focus.
    this.here = null;
    this.width = Infinity;
    this.busy = false;
    this.view = null; // view() as last seen
    this.past = []; // the views before it, oldest first
    cx.timer.every(500, (cx) => this.tick(cx));
    cx.spawn(async () => {
      for (;;) this.command(await nextCommand());
    });
  }

  // Looks again where the answer could have changed: a new place (focus moved,
  // a cd), the focused pane's command or turn just ended, the fallback is due,
  // or the PR's next look is.
  tick(cx) {
    const f = focused();
    const pane = f?.pane ? panes().find((p) => p.pane === f.pane) : null;
    if (!(pane && !pane.terminal)) {
      const loc = location();
      // A sub-agent shown in the pane is what the bar describes.
      const kid = f?.shown ? terminals().find((k) => k.address === f.shown) : null;
      const labels = pane ? terminals().find((k) => k.address === pane.terminal)?.labels : null;
      const cwd = pane ? paneCwd(pane, labels) || loc.cwd : loc.cwd;
      if (kid) this.here = { on: loc.on, cwd: paneCwd({ app: kid.report?.app, cwd: kid.cwd }, kid.labels) || cwd, terminal: kid.address };
      else if (cwd) this.here = { on: loc.on, cwd, terminal: pane?.terminal ?? f?.terminal ?? null };
    }
    const busy = Boolean(pane?.terminal) && (pane.status === "working" || !(pane.program?.shell || pane.program?.agent));
    const ended = this.busy && !busy;
    this.busy = busy;
    const now = Date.now();
    if (this.here) {
      const k = where(this.here);
      if (!(k in this.git) || ended || (window()?.active && now - (this.checked[k] ?? 0) > FALLBACK)) this.pending.add(k);
    }
    const g = this.here && this.git[where(this.here)];
    const p = g && this.prKey(g);
    if (p && (!this.prs[p] || now >= this.prs[p].next || ended)) this.pending.add(`pr:${where(this.here)}`);
    if (this.pending.size) this.refresh(cx);
    const v = view();
    if (v && !same(v, this.view)) cx.notify();
    // A place already looked at has nothing to fetch, so nothing else redraws.
    const shown = JSON.stringify(this.here);
    if (shown !== this.shown) {
      this.shown = shown;
      cx.notify();
    }
  }

  // Notes what is on screen; what was there before is where Back goes.
  track() {
    const now = view();
    if (!now || same(now, this.view)) return;
    if (this.view) this.past = [...this.past, this.view].slice(-KEEP_VIEWS);
    this.view = now;
    while (this.past.length && (same(this.past.at(-1), now) || !there(this.past.at(-1)))) this.past.pop();
  }

  back() {
    const to = this.past.filter(there).at(-1);
    if (!to) return;
    this.past = this.past.slice(0, this.past.lastIndexOf(to));
    this.view = to;
    if (to.all) showAll(to.all);
    else show(to.terminal);
  }

  command(name) {
    if (name === "later") {
      for (const job of takeJobs()) LATER[job.name](...job.args);
      return;
    }
    if (name === "files" || name === "changes") {
      const root = layout();
      if (!find(root, "panel")?.hidden && find(root, "panel-body")?.active === name) return run("layout.hide", { id: "panel" });
      run("layout.select", { stack: "panel-body", child: name });
      return run("layout.show", { id: "panel" });
    }
    const f = focused()?.terminal;
    // A floating shell on screen has the keyboard: its dialog is on top.
    const over = f && floatsOver(terminals().find((k) => k.address === f));
    const at = onScreen();
    if (name === "float") {
      if (over) run("overlay.close", {});
      else if (at && (agents().some((a) => a.address === at) || floatOf(at, terminals()))) openFloat(at);
    } else if (name === "close") {
      if (over) run("terminal.kill", { terminal: f });
      else if (at) closeTerminal(at);
    }
  }

  backButton(t) {
    const to = this.past.filter(there).at(-1);
    const name = !to ? "Back" : to.all ? `All of ${spaces().find((s) => s.id === to.all).name}` : terminalName(to.terminal, panes(), terminals());
    return h_flex().id("back").flex_none().h(20).px(8).gap(6).items_center().rounded(5)
      .when(Boolean(to), (el) => el.bg(t.raised).text_color(t.foreground).cursor_pointer().hover((s) => s.bg(t.hover)).on_click(() => this.back()).tooltip("Back to what was on screen before"))
      .when(!to, (el) => el.text_color(t.dim))
      .child(svg("mods/status-bar/back.svg").size(12).flex_none())
      .child(div().max_w(180).truncate().child(name));
  }

  prKey(g) {
    return g.branch && !plain(g.branch) ? JSON.stringify([g.repo, g.branch]) : null;
  }

  // One look at a time; each place once however often it was asked for meanwhile.
  refresh(cx) {
    if (this.refreshing) return;
    this.refreshing = true;
    cx.spawn(async (cx) => {
      while (this.pending.size) {
        const keys = [...this.pending];
        this.pending.clear();
        for (const key of keys) {
          try {
            if (key.startsWith("pr:")) await this.lookPr(JSON.parse(key.slice(3)));
            else await this.lookGit(key);
          } catch {
            // The machine is away: keep what was shown, look again later.
          }
        }
        cx.notify();
      }
      this.refreshing = false;
    });
  }

  async lookGit(key) {
    const [on, cwd] = JSON.parse(key);
    this.checked[key] = Date.now();
    const r = await gitInfo(cwd, on);
    if (r.info) this.git[key] = r.info;
    else if (r.none) this.git[key] = null;
    const g = r.info;
    if (g && !(g.repo in this.origins)) this.origins[g.repo] = await origin(cwd, on);
  }

  async lookPr([on, cwd]) {
    const g = this.git[JSON.stringify([on, cwd])];
    const key = g && this.prKey(g);
    if (!key) return;
    const was = this.prs[key];
    if (!onGitHub(this.origins[g.repo])) {
      this.prs[key] = { pr: null, next: Infinity };
      return;
    }
    const r = await lookup(cwd, on);
    const pr = r.pr ?? (r.none ? null : was?.pr ?? null);
    this.prs[key] = { pr, next: Date.now() + nextDelay(pr, window()?.active) };
  }

  // The palette key as actually bound, not a hardcoded one; without a
  // binding the hint stays useful ("commands") instead of lying.
  hint() {
    const mac = window()?.platform === "macos";
    const mod = { cmd: mac ? "⌘" : "Ctrl+", ctrl: mac ? "⌃" : "Ctrl+", shift: mac ? "⇧" : "Shift+", alt: mac ? "⌥" : "Alt+", option: mac ? "⌥" : "Alt+" };
    const b = keys().find((k) => k.section === "global" && k.action === "app.palette");
    const parts = b && b.keys.endsWith("--") ? [...b.keys.slice(0, -2).split("-"), "-"] : b?.keys.split("-");
    const key = parts && parts.map((p) => mod[p.toLowerCase()] ?? p.toUpperCase()).join("");
    return key ? `${key}  commands` : "commands";
  }

  // The terminal's address, drawn as pane-header draws it, so it's clear which
  // pane the rest of the bar describes.
  address(terminal, t) {
    return div().id("address").flex_none().px(5).h(17).rounded(4).bg(t.hover).flex().items_center()
      .font_family(settings().font_family ?? "JetBrains Mono").text_size(10.5).text_color(t.muted).child(terminal);
  }

  pr(pr, wide, t) {
    const word = pr.state === "open" ? null : pr.state;
    const title = wide && Boolean(pr.title);
    // With a title it shrinks well before the other segments, down to its
    // number: the title is the first thing to go. Without one it can't shrink.
    return h_flex().id("pr").when(title, (el) => el.min_w(0).flex_shrink(20)).when(!title, (el) => el.flex_none()).h(22).px(6).mx(-6).gap(6).items_center().rounded(5).cursor_pointer()
      .hover((s) => s.bg(t.hover))
      .on_click(() => openUrl(pr.url))
      .child(svg(`mods/status-bar/pr-${pr.state}.svg`).size(13).flex_none())
      .child(div().flex_none().text_color(t.foreground).child(`PR ${pr.number}`))
      .when(Boolean(word), (el) => el.child(div().flex_none().child(`· ${word}`)))
      .when(title, (el) => el.child(div().min_w(0).max_w(360).truncate().text_color(t.dim).child(pr.title)));
  }

  checks(pr, wide, t) {
    const c = pr.checks;
    const glyph = { failed: t.blocked, running: t.muted, passed: t.ansi2 }[pr.worst];
    const rest = counts(c);
    const tip = tooltip(c);
    return h_flex().id("checks").min_w(0).h(22).px(6).mx(-6).gap(6).items_center().rounded(5).cursor_pointer()
      .hover((s) => s.bg(t.hover))
      .on_click(() => openUrl(checksUrl(pr)))
      .when(Boolean(tip), (el) => el.tooltip(tip))
      .child(svg(`mods/status-bar/${pr.worst}.svg`).size(12).flex_none().text_color(glyph))
      .when(c.failed.length > 0, (el) => el
        .child(div().flex_none().text_color(t.blocked).child(`${c.failed.length} failed:`))
        .child(div().min_w(0).max_w(wide ? 320 : 150).truncate().text_color(t.foreground).child(c.failed[0].name))
        .when(Boolean(rest), (el) => el.child(div().min_w(0).truncate().child(`· ${rest}`))))
      .when(!c.failed.length, (el) => el.child(div().min_w(0).truncate().child(rest)));
  }

  render() {
    const t = theme();
    this.track();
    const space = spaces().find((s) => s.active);
    const list = agents();
    const needs = list.filter((a) => a.status === "blocked").length;
    const g = this.here ? this.git[where(this.here)] : null;
    const p = g ? this.prKey(g) : null;
    const pr = p ? this.prs[p]?.pr : null;
    const none = Boolean(p && this.prs[p] && !pr);
    const live = pr && (pr.state === "open" || pr.state === "draft");
    const wide = this.width >= WIDE;
    const caution = (id, icon, text) => h_flex().id(id).min_w(0).gap(6).items_center()
      .child(svg(`mods/status-bar/${icon}.svg`).size(12).flex_none().text_color(t.ansi3)).child(div().min_w(0).truncate().child(text));
    const label = (icon, text) => h_flex().flex_none().gap(6).items_center().child(svg(`mods/workspace-chrome/${icon}.svg`).size(13)).child(text);
    return h_flex().size_full().pl(8).pr(14).gap(16).items_center().bg(t.chrome).border_t(1).border_color(t.border).text_size(11.8).text_color(t.muted)
      .on_size_change((size, cx) => {
        if (size.width !== this.width) { this.width = size.width; cx.notify(); }
      })
      .child(this.backButton(t))
      .child(label(space?.machine ? "server" : "monitor", space?.machine ?? "This computer"))
      .when(Boolean(g && this.here.terminal), (el) => el.child(this.address(this.here.terminal, t)))
      .when(Boolean(pr), (el) => el.child(this.pr(pr, wide, t)))
      .when(none, (el) => el.child(div().id("no-pr").min_w(0).truncate().text_color(t.dim).child(`no PR for ${g.branch}`)))
      .when(Boolean(live && pr.changes), (el) => el.child(caution("changes", "changes", "changes requested")))
      .when(Boolean(live && pr.conflicts), (el) => el.child(caution("conflicts", "conflicts", `conflicts with ${pr.base ?? "the base branch"}`)))
      .when(Boolean(live && pr.worst), (el) => el.child(this.checks(pr, wide, t)))
      .child(h_flex().flex_none().gap(6).items_center().child(div().size(6).rounded(3).bg(t.dim)).child(`${list.length} agents`)
        .when(needs > 0, (el) => el.child(div().text_color(t.blocked).child(`· ${needs} needs you`))))
      .child(div().flex_1())
      .child(div().id("palette").flex_none().text_color(t.dim).on_click(() => run("app.palette")).child(this.hint()));
  }
}
