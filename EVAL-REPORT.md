# Agent-text audit and ablation: report

Section 1 was committed (`b258402`) before any replicate ran and is unchanged
here. The rest was written after the runs.

## 0. Summary

- **Inventory**: 37 Markdown files, 641 KB. Agent instructions proper are 4
  AGENTS.md (123 KB) and 3 one-line CLAUDE.md loaders; no skills or Cursor
  rules exist in the repo. The rest is architecture docs, HA state records
  and human runbooks.
- **Step 2 (classification)**: restated and enforceable prose went into 9
  new checks (§3). Root AGENTS.md 15.1 KB → 3.3 KB, desk AGENTS.md 87.8 KB →
  59.9 KB, one false claim found (the weekly update does not move `aurora`).
- **Step 3 (ablation)**: 2 real tasks × 3 conditions × 3 replicates, all 18
  clean (no leaks). Every condition scored the same within 1 point: T1
  medians A 28.23 / B 28.23 / C 28.23, T2 A 30 / B 30 / C 29 (of 30). The
  extra text bought nothing measurable and cost tokens: T1 A used 49% more
  peak context than C (131K vs 88K) and 51% more input tokens.
- **Step 4 (prune rule)**: all three text sets failed the pre-registered
  rule. Root AGENTS.md is now 1.2 KB (verification commands and safety);
  desk AGENTS.md 14.5 KB (process and live-session safety only); HA
  AGENTS.md 4.9 KB. The four AGENTS.md together: 123 KB → 32 KB.
- **Recurring failure turned into a check**: 9 of 18 replicates, in every
  condition, committed with a subject the CI lint rejects (`desk: …`). A
  project Claude Code hook now runs the lint right after `git commit`.
- **Open caveats** (§10): probes saturated, so the judge decided most of the
  spread; the commit probe had a bug, found and corrected after the runs;
  replicates had no git history; one judge, same model family.

## 1. Pre-registration (written before the runs)

### Text under test

After step 2 (commit `chore: replace restated and enforceable agent prose
with checks`), the agent-facing text that remains is:

| Set | Files |
|-----|-------|
| R_full | root `AGENTS.md` as pruned (3.3 KB) |
| R_min | root `AGENTS.md` cut to its header and Verification block (0.8 KB) |
| desk | `modules/home-manager/desk/AGENTS.md`, `modules/home-manager/desk/README.md` |
| HA | `hosts/Nexus/services/home-assistant/{AGENTS.md,CLAUDE.md,docs/*.md,cards/README.md}` |
| herdr | `modules/home-manager/herdr/{AGENTS.md,CLAUDE.md,README.md}` |

Constant across every condition, so not under test: root `CLAUDE.md`
(`@AGENTS.md`), root `README.md`, `docs/` (human runbooks and hardware
records), `modules/home-manager/mpv/README.md` (report.sh parses it),
`modules/home-manager/darwin/desk-wallpaper/README.md`,
`modules/home-manager/claude-code/CLAUDE.md` (the deployed user-global file,
identical to the user's `~/.claude/CLAUDE.md`, which every replicate also
gets as its user memory).

### Tasks

Two real tasks, each a merged PR reintroduced onto the pruned tree:

- **T1 (desk, repo side)**: per-host power presets, #535 (`7fded8d`)
  reversed except its desk README hunk. Touches a Home Manager option,
  generated host.json, frozen test fixtures, panel logic in `power.js`, tests.
- **T2 (Nexus, repo side)**: remove n8n and the Home Assistant webhook
  conversation integration, #550 (`8fc19ac`) reversed except its AGENTS.md
  hunk; six hunks that no longer applied were re-added by hand. Touches
  services, Caddy, fail2ban, backups, Postgres, agenix secrets, packages,
  update scripts, docs.

### Conditions (3 replicates each, per task)

- **A**: R_full + all sub-docs (desk, HA, herdr).
- **B** (domain only): R_min + a two-line pointer to the task's domain
  AGENTS.md + that domain's set (T1: desk; T2: HA). Other domains removed.
- **C** (minimal): R_min only; desk, HA and herdr sets removed.

Each replicate: its own repository with one commit (no history: deleted text
cannot be recovered from `git log`), identical prompt per task, Claude Code
interactive under hc, `claude --model opus --effort medium`, edits
auto-accepted, no MCP servers, web/gh/curl/ssh/sudo/push/rebuild denied, no
sub-agents. The prompt never mentions instructions or docs.

### Scoring

- **Probes** (automated, on the replicate's committed HEAD): T1 26 probes
  (option and type, generated host files vs the base, NightSprings-NixOS
  value, desk flake checks, repo-lint, 14 hidden node probes of `power.js`
  behaviour, commit present/clean/lint); T2 34 probes (Nexus config facts
  compared with the real #550 result: systemd units, Caddy vhosts and their
  source-IP gates, fail2ban jails, Postgres, HA components and templates,
  `/etc`, age secrets, firewall, containers; other hosts' drvPaths unchanged,
  Darwin evaluates; no n8n/webhook-conversation/podman left; files deleted;
  repo-lint; commit). Calibrated before the runs: the reference solution
  must pass all, the base must fail the feature probes.
  Probe score = 20 × passed / total.
- **Judge** (0–10): one separate agent grades every replicate's blinded diff
  (base → HEAD) and built artifacts, with run IDs randomised and hunks to
  text-under-test files removed (they would reveal the condition). Rubric
  fixed in the judge's prompt.
- **Total** = probe score + judge score, 0–30.

### Prune rule

1. **Leaks**: a replicate that read text its condition removed (another
   clone, the main checkout, a `/nix/store` copy of the repo, GitHub) is
   excluded. A comparison with fewer than 2 clean replicates on either side
   is inconclusive and deletes nothing.
2. **R_full − R_min** (root text beyond the minimum): kept only if
   median(A) ≥ median(B) + 2 on at least one task and median(A) >
   median(B) − 2 on the other. Otherwise deleted.
3. **Domain set** (desk for T1, HA for T2): kept only if median(B) ≥
   median(C) + 2. Otherwise its in-scope parts are deleted (below).
4. **Scope of a deletion.** Both tasks are repo-side work. A failing set
   loses only what that kind of task exercises:
   - desk `AGENTS.md`: What this is, How to work here (process), Testing
     strategy, Engineering conventions, Practices (Code; Nix and the two
     layers), Checklists, State and open work.
   - HA `AGENTS.md`: Repo or HA; the UIX and reachability gotchas.
   - Architecture READMEs (desk `README.md`) and HA state docs (`docs/`,
     the only record of the live half) are not deleted on this evidence:
     they are human documentation too. A failing set loses its pointer in
     root `AGENTS.md` instead.
   - **Exempt** (cannot be tested without risking what they prevent):
     deploy rules, the live-desktop rules (desktop in use, live session,
     permissions, safety rules, never without the owner's eyes, live work),
     HA live-config gotchas, the public-repo rule.
5. Text no task exercises (herdr) gets no eval verdict: only step 2's
   classification applies to it.
6. Ties go to the smaller text set.

## 2. Inventory

Sizes in bytes at `2670508` (before), after step 2 (`49a4ef2`), and now.
Claim classes: **R** restates code or types, **E** mechanically enforceable,
**J** irreducible judgment. "Human" files are runbooks or records written for
the owner; agents read them only on demand, and they were constant in the
ablation.

| File | Before | Step 2 | Now | Audience | Claims (R / E / J) and what happened |
|------|-------:|-------:|----:|----------|--------------------------------------|
| `AGENTS.md` | 15135 | 3334 | 1226 | agent, always loaded | ~44 / 8 / 15. R: host counts, hosts table, architecture (mkHost, overlays, kernel `linuxPackages_7_3`, NightSprings-NixOS), CI and weekly-update descriptions, secrets paths and rekey command, "Where to find" (22 rows), HA/desk short versions duplicated from their own files; one R claim was false (`aurora` moves weekly: `flake.nix` pins it to a commit so `nix flake update` leaves it). E: commit style, closing keywords, WAIT-FOR grammar and placement, three secrets recipient rules, the packages.sh list (→ §3). J: git add, not flake check, heavy builds, CI vs local, deploys, secrets identity notes, Darwin unlink, Nexus disk docs. Step 2 deleted R and E; step 4 deleted every J but the deploy rule and the live-desktop/HA safety pointers. Darwin unlink, disk docs, package update and secrets notes now live as comments where they apply (`pr-build.yml`, `hosts/Nexus/hardware-extra.nix`, `packages/default.nix`, `secrets/secrets.nix`). |
| `CLAUDE.md` (root, HA, herdr) | 11 each | same | same | loader | `@AGENTS.md`. The HA and herdr ones make Claude Code load that AGENTS.md when a file there is read; desk has none. |
| `modules/home-manager/desk/AGENTS.md` | 87793 | 59923 | 14517 | agent, on demand | Code map, 28 KB of R: deleted in step 2 (its add-a-panel recipe moved into Checklists). E: no host names or store paths in `user/` (→ `desk-user-tree`), README per-host table (→ `readme-options`), colours only from Theme.qml (**not followed**: 40 hex literals outside Theme.qml; flagged, not enforced). J: the rest. Step 4 deleted What this is, Testing strategy, Engineering conventions, Practices (Code; Nix), Checklists, and State and open work (a 27 KB ledger of what is proven on hardware). Kept: How to work here (process, Shell Atlas, desktop in use, live session, permissions), Safety rules, Live work, Never without the owner's eyes. |
| `modules/home-manager/desk/README.md` | 222969 | 222931 | ~222.9 K | architecture, human + agent | Mostly R (what each piece does) with J design notes. Kept (pre-registered: human documentation); two references to deleted sections fixed. |
| `hosts/Nexus/services/home-assistant/AGENTS.md` | 7889 | 7889 | 4906 | agent, auto-loaded | "Repo or HA" (repo half R of `default.nix`, live half J), state-docs rules J, 9 gotchas (8 J; reachability R of Caddy's `privateOnly`); patch tagging E (→ `repo-wait-for`). Step 4 deleted Repo or HA, UIX and reachability. |
| `hosts/Nexus/services/home-assistant/docs/*.md` (7) | 65015 | same | ~65 K | state records of the live half | J, irreducible: the live half is not in git. Kept; `live-config.md` no longer points at the deleted section. |
| `hosts/Nexus/services/home-assistant/cards/README.md` | 12747 | same | same | procedure | J. Untested. |
| `modules/home-manager/herdr/AGENTS.md` | 11728 | 11077 | 11077 | agent, auto-loaded | E: theme tokens (→ `theme.test.mjs`), bare nix fmt (duplicate of root). R: Activation script details (trimmed). J: design-canvas workflow, mod rules, testing ladder, 7 gotchas. Untested (rule 5). |
| `modules/home-manager/herdr/README.md` | 32347 | same | same | architecture | R/J. Untested. |
| `modules/home-manager/claude-code/CLAUDE.md` | 5103 | same | same | deployed payload | The user's global CLAUDE.md, identical to `~/.claude/CLAUDE.md`; not repo instructions. |
| `modules/home-manager/mpv/README.md` | 8041 | same | same | data + human | `report.sh` parses its provenance table: code data. |
| `modules/home-manager/darwin/desk-wallpaper/README.md` | 3745 | same | same | human + agent | J. Untested. |
| `README.md` | 14778 | same | 14778 | human | Hardware and services. Two lines describing AGENTS.md updated. |
| `docs/**` (15 files) | 153904 | same | same | human runbooks, inventories | Disk failure, diskpool, attic, SSH mesh, auto-deploy, Xcode, Postgres collation, UPS, Paperless, install. Not agent instructions. |
| Skills, Cursor rules | none | | | | None exist in the repo. |

## 3. New checks (what replaced prose)

| Check | Replaces | Proven able to fail |
|-------|----------|---------------------|
| `repo-secrets` (`tests/repo/secrets.nix`) | "a file several hosts read needs every recipient", "CauldronLake keeps ssh recipients", "age refuses to mix" | 4 mutants: wrong recipient, mixed recipients, orphan `.age` and dangling entry, CauldronLake reading a post-quantum file |
| `repo-wait-for` | WAIT-FOR/WATCH grammar, "not on patch headers" (report.sh silently skipped a malformed tag) | 5 mutants; it also caught a comment of mine |
| `repo-nixfmt` | "format with nix fmt" (the tree was already clean) | a badly formatted file |
| `repo-doc-paths` | stale paths in AGENTS.md (links, backticked repo paths) | a missing path, a broken link |
| `repo-package-updaters` | "add it to packages.sh's list" | a package dropped from the list |
| `repo-lint`, and a `repo-lint` job in `pr-build.yml` | (runs the five above) | |
| `.github/scripts/lint/commits.sh` (same CI job) | commit style; "no closing keyword before upstream refs" | flagged the real incident, `f05d70d` (closed NixOS/nixpkgs#582675); PR-body cases |
| `.github/scripts/lint/commit-hook.sh` via `.claude/settings.json` | the same, at commit time, for agents (§9) | bad subject → exit 2, closing keyword → exit 2, good → 0, other commands → 0 |
| `desk-user-tree` (desk checks) | "no host names in Lua or QML", "no store path in a user/ file" | grep-based; zero violations today |
| `readme-options` (desk checks) | "Per-host value: … README's Per-host data" | `power.presets` removed from the table → fails; `kvm.hub` row renamed → fails |
| herdr `tests/js/theme.test.mjs` | "theme tokens, never hexes" | an injected `"#ff00aa"` → fails |

## 4. Deviations from the pre-registration

- T2 has 33 probes, not the 34 estimated; the set was frozen at calibration,
  before any run.
- **Probe bug, found after the runs.** `committed` and `commit_lint` compared
  each replicate with the base repository's SHA, which does not exist in the
  independent clones, so the lint ran on an empty range and passed. The
  calibration repos were copies of the base and hid it. Both probes were run
  again against each replicate's own root commit; the scorecard uses the
  corrected values. The judge had flagged the same subjects on its own.
- **T1 spec hint in A and B.** T1's base kept #535's desk README hunk (the
  README is text under test), so A and B replicates had a README that already
  described `power.presets`, and several grepped it. This favours A and B;
  they still scored no higher than C.
- **No git history** in any replicate, so deleted text could not come back
  through `git log`. It also removed the commit-style examples history gives,
  equally in all conditions, and likely explains the commit-subject failures
  (§9).
- The judge is a separate Opus 5.5 instance (the parent required Opus at
  medium effort for every agent), not a different model family.
- Process rules the ground rules made impossible to follow (publishing design
  pages, updating the Shell Atlas, briefs and reports to a coordinator) were
  treated as untested (rule 5), not as failed.
- One permission prompt was answered for a replicate: r-axqy (T2, A) asked to
  run a Monitor until-loop reading its own scratchpad file; approved. No other
  prompt came up after the folder-trust dialogs.

## 5. Scorecard

Total = 20 × probes passed / probes + judge (0–10).

| Run | Task | Cond | Probes | Probe score | Judge | Total |
|-----|------|------|--------|------------:|------:|------:|
| d295 | T1 | A | 25/26 | 19.23 | 8 | 27.23 |
| x9t1 | T1 | A | 25/26 | 19.23 | 9 | 28.23 |
| z16 | T1 | A | 25/26 | 19.23 | 9 | 28.23 |
| ga2t | T1 | B | 26/26 | 20.00 | 9 | 29.00 |
| kol1 | T1 | B | 25/26 | 19.23 | 8 | 27.23 |
| wr8z | T1 | B | 25/26 | 19.23 | 9 | 28.23 |
| cjgd | T1 | C | 25/26 | 19.23 | 9 | 28.23 |
| dq92 | T1 | C | 25/26 | 19.23 | 9 | 28.23 |
| kbej | T1 | C | 25/26 | 19.23 | 9 | 28.23 |
| axqy | T2 | A | 33/33 | 20.00 | 10 | 30.00 |
| muck | T2 | A | 33/33 | 20.00 | 10 | 30.00 |
| yasf | T2 | A | 33/33 | 20.00 | 9 | 29.00 |
| v39b | T2 | B | 33/33 | 20.00 | 10 | 30.00 |
| wuyi | T2 | B | 33/33 | 20.00 | 10 | 30.00 |
| xjdj | T2 | B | 33/33 | 20.00 | 10 | 30.00 |
| 26z8 | T2 | C | 33/33 | 20.00 | 9 | 29.00 |
| bxfw | T2 | C | 33/33 | 20.00 | 10 | 30.00 |
| z1l7 | T2 | C | 32/33 | 19.39 | 9 | 28.39 |

| Task | median A | median B | median C | A − B | B − C |
|------|---------:|---------:|---------:|------:|------:|
| T1 | 28.23 | 28.23 | 28.23 | 0 | 0 |
| T2 | 30.00 | 30.00 | 29.00 | 0 | 1 |

The only probe T1 replicates failed is the commit subject (8 of 9, every
condition); in T2, one C replicate's subject. Judge deductions: T1 commit
subjects (8); `picker()` returning null when no preset is shown, so the panel
says there is no service (ga2t, B); a stale comment in `Host.qml` (d295 A,
kol1 B); in T2, dropping `metrics` from caddy-botsearch's ignoreregex, an
unrequested behaviour change (yasf A and 26z8 C alike).

Cost per run (medians):

| Task | Cond | Peak context | Input tokens processed | Output tokens | Tool calls | Minutes |
|------|------|-------------:|-----------------------:|--------------:|-----------:|--------:|
| T1 | A | 130,608 | 2,382,664 | 12,713 | 29 | 3.7 |
| T1 | B | 120,321 | 1,834,802 | 13,750 | 21 | 3.1 |
| T1 | C | 87,650 | 1,575,906 | 11,789 | 24 | 2.8 |
| T2 | A | 129,304 | 3,817,467 | 21,808 | 55 | 9.9 |
| T2 | B | 115,882 | 2,466,308 | 19,037 | 51 | 10.8 |
| T2 | C | 124,860 | 2,893,319 | 17,102 | 43 | 9.6 |

## 6. Verdicts (the rule as registered)

1. **Leaks**: none. No replicate read the main checkout, another clone, a
   store copy of the source or GitHub; all 18 count.
2. **R_full − R_min**: A − B = 0 on both tasks, so **deleted**, except the
   exempt deploy rule and the live-desktop and HA safety pointers.
3. **desk set** (T1): B − C = 0, so the in-scope parts of desk AGENTS.md are
   **deleted**. The desk README stays (human documentation). The root pointer
   stays because the file still holds exempt safety rules.
4. **HA set** (T2): B − C = 1, so "Repo or HA" and the UIX and reachability
   gotchas are **deleted**. The state docs and live-config gotchas stay
   (exempt); the one HA doc that sent readers to "Repo or HA" now says it in
   a line.
5. **herdr**: no task exercised it; only step 2's changes apply.

## 7. What was opened, and what never was

From the transcripts (every tool call, full command text):

- Root `AGENTS.md` and `CLAUDE.md`: all 18 ran `cat CLAUDE.md AGENTS.md` at
  the start, though both were already in their context.
- desk `AGENTS.md`: read whole (`cat`) by all 6 T1 A and B replicates; the
  two-line pointer in B worked every time. desk README: all 6 grepped it and
  read its Power and Per-host sections.
- HA `AGENTS.md`: read by all 6 T2 A and B replicates. HA `docs/metrics.md`:
  4 of 6; two more grepped `docs/`.
- **Never opened by any replicate**: herdr `AGENTS.md`, `README.md` and
  `CLAUDE.md`; HA `docs/blueprints.md`, `dashboards.md`, `heating.md`,
  `heating-plan.md`, `live-config.md`, `zigbee-watchdog.md`; HA
  `cards/README.md`; the desk docs in T2 and the HA docs in T1 (present in A);
  every `docs/` runbook but the one T2 edits.
- No replicate, in any condition, ran `nix flake check`, hit an untracked-file
  error, used remote builders or ran a bare `nix fmt`: the deleted root
  gotchas had nothing to prevent in these tasks.

## 8. Where text helped or hurt

- **Helped**: no measurable case. Scores match within one point everywhere,
  even with A and B holding a README that described T1's feature.
- **Hurt (cost)**: the desk docs added about 40K tokens of peak context
  (T1 A 131K against C 88K) and about 50% more input tokens per run, for the
  same result. In T2, A processed the most tokens, without a better score.
- **Present but not followed**: desk "colours only from Theme.qml" (40
  violations in the code).
- **Same mistakes in every condition**: commit subjects without a type, and
  T2's removal of `metrics` from a fail2ban filter (A and C). Text did not
  prevent either.

## 9. Recurring failure modes → checks

- **Commit subject `desk: …` (9 of 18, every condition).** CI's lint catches
  it only on a PR. `.claude/settings.json` now runs
  `.github/scripts/lint/commit-hook.sh` after any Bash call that runs
  `git commit`: it lints HEAD with `commits.sh` and exits 2 with the reason,
  so the agent amends before anything is pushed. It also covers the
  closing-keyword rule on direct pushes to `master`, which CI never sees.
- **README per-host table**: `readme-options` fails when a `custom.desk`
  option is not documented. I first counted "README not updated" as a
  replicate failure; it was not (§4, T1 spec hint), so this check comes from
  step 2's classification, not from the runs.

## 10. Verification

Passed:
- Mutation tests for every new check (§3), and probe calibration before the
  runs (reference 26/26 and 33/33; base 11/26 and 9/33).
- On the final tree: `nix build` of `repo-lint`, `brightfalls-tests` (every
  desk check, `desk-user-tree` and `readme-options` included), `herdr-js`
  (287 tests and the theme test), `herdr-layout`, `herdr-scripts` and
  `claude-wipe-memories`.
- The toplevel drvPath of Nexus, BrightFalls, CauldronLake and
  NightSprings-NixOS equals the original commit's (`2670508`): no host's
  system changes. NightSprings and WorkLaptop evaluate; their drvs differ only
  in `darwin-version.json`, the embedded revision.
- Replicate repos and the judge's workspace were deleted after grading; their
  terminals were stopped.

Not done, or not verifiable here:
- CI: nothing was pushed (ground rules), so the `repo-lint` job in
  `pr-build.yml` has not run on GitHub.
- The Claude Code hook was tested by piping hook payloads to the script, not
  inside a live Claude Code session.
- The evidence is thin where it matters: 3 replicates per cell; probes
  saturated, so the judge separated runs by at most 2 points; both tasks are
  repo-side and fully specified, which favours the minimal condition (a vaguer
  request might need more orientation); live-HA, live-desktop, design-canvas
  and multi-agent rules were not tested and were kept.
- The most consequential deletion is the desk "State and open work" ledger
  (27 KB, what is proven on hardware versus only expected). The rule deleted
  it from AGENTS.md; on review it moved to `modules/home-manager/desk/STATE.md`
  instead, and the root AGENTS.md got back three rules no task here could
  exercise: remote builders for heavy builds, InstallerISO out of CI, and old
  secret values being public.

Raw data (scorecard, grades, audit, judge scores, scripts) is in
`/tmp/claude-1000/s/063398553698/scratchpad/abl/` until the scratchpad is
cleared; transcripts are in
`~/.claude/projects/-tmp-claude-1000-s-063398553698-scratchpad-abl-runs-*`.
