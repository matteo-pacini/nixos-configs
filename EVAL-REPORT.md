# Agent-text audit and ablation: report

Status: pre-registration committed before any replicate ran. Sections 3 and
later are filled in after the runs.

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
