# Agent Instructions

Multi-host NixOS/nix-darwin flake managing 7 build configurations (6 hosts + InstallerISO) across 5 physical hosts. Read `docs/dendritic-handbook.md` for how hosts are wired (the host inventory in `hosts/<Host>/default.nix`, modules registered under `flake.modules`) and `README.md` for hardware details.

## Verification

```bash
# Build a NixOS configuration
nix build ".#nixosConfigurations.<Host>.config.system.build.toplevel"

# Build a Darwin configuration (requires macOS)
nix build ".#darwinConfigurations.<Host>.config.system.build.toplevel"

# Evaluate a foreign-platform configuration on your current machine
# Catches eval errors without needing the target platform's builder
# e.g. on Darwin, eval Linux configs; on Linux, eval Darwin configs
nix eval ".#nixosConfigurations.<Host>.config.system.build.toplevel" --raw 2>&1 | head -5
nix eval ".#darwinConfigurations.<Host>.config.system.build.toplevel" --raw 2>&1 | head -5

# Format (name the files: bare `nix fmt` runs nixfmt, which waits on stdin)
nix fmt -- file.nix
# Or manually:
nix run nixpkgs#nixfmt -- file.nix
```

Apply:
```bash
# NixOS
sudo nixos-rebuild switch --flake .#<Host>
# macOS
nix run nix-darwin -- switch --flake .#<Host>
```

## Workflow Gotchas

- **Every `.nix` file under `hosts/` and `modules/` is a top-level module**, read by `lib/walk.nix`: a file, or a directory's `default.nix` (the rest of that directory is the module's own). Names starting with `_` are skipped. A helper, test or data `.nix` file must live inside such a directory or carry the `_` prefix. See `docs/dendritic-handbook.md`.
- **Refactors keep evaluations identical:** `scripts/eval-gate.sh <base-ref>` diffs the toplevel drvPaths of all 7 configurations and every check, app and formatter against `<base-ref>`; `--content` compares package and service names instead, for a change that only reorders lists.
- **New `.nix` files must be `git add`ed before `nix build`.** The flake reads from the git store; untracked files are invisible.
- **Don't use `nix flake check` as a blanket validation.** It tries to build every output and fails on cross-platform configs from your current host. Use the targeted `nix build` (local platform) + `nix eval` (foreign platform) commands above instead.
- **`InstallerISO` fails pure eval by design.** It bakes the attic netrc token at build time and needs `--impure` + `ATTIC_NETRC_FILE=<decrypted netrc>`. Never add it to CI. See `hosts/InstallerISO/default.nix`.
- Commit style: semantic with host scope, e.g. `feat(nexus):`, `fix(brightfalls):`, `chore:`.
- CI builds all 6 host configs on push to `master` (NightSprings-NixOS on an `ubuntu-24.04-arm` runner, substituting from Aurora's binary cache). PRs into `master` or `automated/flake-update` run eval + build + a closure diff against the PR's base commit for all 6, plus the flake checks: `herdr-tests` (herdr module, and `claude-wipe-memories` from the claude-code module) and `brightfalls-tests` (the BrightFalls desktop checks, a required check for merging into `master`). See `.github/workflows/`.
- **Local green is not CI green.** GitHub's runners are slower than the hosts and have exposed races a local `nix build` passed. After a push, read `gh pr checks <n>` (a running job's log: `gh api repos/<owner>/<repo>/actions/jobs/<id>/logs`; `gh run view --log` is empty until the run ends). To reproduce a slow-runner failure locally, run the check's command under `systemd-run --user --wait -p CPUQuota=10%`.
- **Darwin CI: `cannot unlink "/nix/var/nix/builds/…": Directory not empty`** is Nix failing to clean up after a large Node/pnpm build on the macOS runner, not the package failing. It happens when the package has no aarch64-darwin build on cache.nixos.org: `nixos-unstable` advances on the Linux jobset and does not wait for Darwin binaries. Check `https://cache.nixos.org/<hash>.narinfo` for the out path before suspecting the package.
- **Heavy local builds** (a full toplevel, big Rust/Zig packages) go to the remote builders: `--max-jobs 0 --builders @/etc/nix/machines` (`modules/nix-core.nix`). BrightFalls' root holds `/tmp` and the build directory, and such builds have filled it.
- **Weekly updates** (`flake-update.yml`) open two stacked PRs on fixed branches: `automated/flake-update` (`nix flake update` + the Caddy plugin hash, into `master`) and `automated/package-updates` (one commit per bumped package, into the lock PR's branch while it is open, pushed only after its pr-build succeeded; rebuilt on `master` once the lock PR merges). Merge the lock PR first. Both bodies carry a report from `.github/scripts/update/report.sh`: `WAIT-FOR` tags checked against upstream, and hand pins (comin, n8n and kokoro-wyoming images, kernel series, mpv vendored files) next to upstream's newest.
- The weekly `nix flake update` also moves the `aurora` input (`channel-testing`, NightSprings-NixOS' nixpkgs and kernel); CI builds NightSprings-NixOS on the lock PR like the other hosts.
- **Hand-pinned packages** are listed in `packages/default.nix`, a non-flake entry file on the locked nixpkgs. Update one locally from the repo root: `.github/scripts/update/nix-update.sh <attr>` (or `reshade.sh`, `hex.sh`); `packages.sh <outdir>` runs them all on a clean tree, one commit each. To add a package nix-update can handle, add it to `packages/default.nix` and to the list in `packages.sh` with its commit scope.
- **Nexus disk layout changes require doc updates.** If you add, remove, or renumber data disks in the Nexus pool, update `docs/nexus/diskpool-handbook.md` (inventory, diagram, totals, and append a row to the Changelog at the bottom) and `docs/nexus/disk-failure-handbook.md` (worked-example commands reference specific disk numbers).
- **Workarounds waiting on upstream carry a tag** in their comment, one per line: `WAIT-FOR <condition>: <ref>`. Conditions: `unstable` (PR or commit is in nixos-unstable), `merged` (PR/MR merged), `closed` (issue closed), `green` (Hydra job passing), `version` (`<attr> >= <ver>` in nixos-unstable), `manual` (`<url or none> (checked <date>)`). `WATCH: <url>` marks an upstream issue with no workaround here. Tag the code that has to change, not patch headers (editing a patch rebuilds its package). List them with `git grep -nE 'WAIT-FOR|WATCH:'`.
- **No closing keywords before upstream refs** in commit messages or PR bodies. GitHub closes the target when a commit reaches `master`, or a PR whose body has one is merged: `close`, `closes`, `closed`, `fix`, `fixes`, `fixed`, `resolve`, `resolves`, `resolved` (any case, optional colon) followed by `#N`, `owner/repo#N` or an issue/PR URL. The owner can write to NixOS/nixpkgs, so "the hash fix NixOS/nixpkgs#582675" closed that nixpkgs PR. Write "waits on NixOS/nixpkgs#582675, the hash fix" instead, or put the ref in backticks.

## Hosts

| Host | Platform | User | Notes |
|------|----------|------|-------|
| BrightFalls | x86_64-linux | matteo | Gaming PC |
| Nexus | x86_64-linux | matteo | Headless server |
| CauldronLake | x86_64-linux | **debora** | Razer laptop |
| NightSprings | aarch64-darwin | matteo | MacBook Pro M1 Max, macOS |
| NightSprings-NixOS | aarch64-linux | matteo | MacBook Pro M1 Max, Aurora NixOS |
| WorkLaptop | aarch64-darwin | **matteo.pacini** | Work MacBook M4 |

## Architecture

- **Hosts** are inventory entries, `hosts.<Host> = { system; features; … }` in `hosts/<Host>/default.nix`. A configuration is the modules named in `features`, in that order, looked up in `flake.modules.<class>` (`lib/flake-options.nix`), plus the read-only `custom.host` option (`lib/host.nix`: name, class, system, user), set on the system and on every Home Manager user.
- **Custom modules** register as `flake.modules.<class>.<name>`. NixOS and nix-darwin features are listed by the hosts that use them (listed = enabled); the one exception is the homeManager `custom` bundle (`modules/custom.nix`, today only `ssh`), whose modules use the `custom.X = { enable = true; }` convention (`mkEnableOption` + `mkIf` + `mkMerge`) and are imported for every user.
- **Per-host CPU overlays** in `overlays/<host>.nix` (e.g. `znver4`, `apple-m4`). Shared overlays live in `overlays/shared.nix`.
- **Darwin hosts** get extra modules NixOS hosts do not: `mac-app-util`, `system-defaults`, `xcode` (NightSprings: Xcode from attic-cached `.xip` archives), and `nix-homebrew` (`modules/darwin/{mac-app-util,system-defaults,xcode,homebrew}.nix`).
- **Shared Home Manager modules** are loaded on all hosts through the `home-manager` feature (`modules/home-manager.nix`), which puts the homeManager `custom` bundle in `home-manager.sharedModules`; the Macs also get `sleepmode` and `desk-wallpaper`. Other Home Manager features are listed per user in the host's `<Host>-wiring` (`lib.mkMerge (modulesFor "homeManager" [ … ] ++ [ (import ./users/<user>) ])`): listed = enabled. matteo's users list a bundle from `modules/home-manager/bundles.nix` (`matteo-cli`, `matteo-dev`, `matteo-desktop`, plus `matteo-darwin` on the Macs) holding the features and settings they share; per-host values stay in `hosts/<Host>/users/`. See `docs/dendritic-handbook.md` §11.
- **Kernel:** the `kernel` feature (`modules/nixos/kernel.nix`) sets `linuxPackages_7_3`; the x86_64 hosts list it.
- **NightSprings-NixOS** is the Aurora NixOS side of the dual-boot MacBook Pro M1 Max; `NightSprings` is the same Mac's macOS side, its own nix-darwin configuration (`hosts/NightSprings/`) and its own SSH mesh host (`lib/ssh-mesh.nix`) with its own host key. NightSprings-NixOS (`hosts/NightSprings-NixOS/`) runs Aurora NixOS on Apple silicon. It is built on Aurora's own nixpkgs pin (`inputs.aurora.inputs.nixpkgs.lib.nixosSystem`, no `follows`), with Aurora's kernel and boot chain, so it does not list the `kernel` feature. See `hosts/NightSprings-NixOS/default.nix` (inventory `builder`, the `aurora` feature).

## Secrets

All hosts use agenix secrets: Nexus holds the bulk (services, disk keyfiles), and every host except CauldronLake has an attic netrc.

- Definitions: `secrets/secrets.nix`
- Declared (`age.secrets`): a host's own secrets in its `<Host>-wiring` (`hosts/<Host>/default.nix`); shared ones in features the hosts list, owned by `custom.host.user`: `openrouter` (`modules/openrouter.nix`), `desk` (`modules/nixos/desk.nix`, CalDAV and weather)
- Encrypted files: `secrets/<host>/*.age`
- Re-key after changing `secrets.nix`:
  ```bash
  cd secrets && agenix --rekey -i /path/to/valid/identity
  ```

## Home Assistant (Nexus)

Home Assistant (https://home.matteopacini.me, `services.home-assistant` on Nexus) has its own instructions in `hosts/Nexus/services/home-assistant/AGENTS.md`. **Read that file before any Home Assistant work, including work that starts in the browser and touches no file in that directory.** It is not loaded until something there is read.

The short version:
- Half of HA lives in this repo and needs a commit and a deploy. The other half lives only in HA's state directory and is edited live. Work out which half a change belongs to before you start.
- The live half has state docs in `hosts/Nexus/services/home-assistant/docs/`. Update them in the same piece of work as the change they describe.
- Live config goes through the user's browser, with Claude in Chrome on the HA site.
- Public repo: keep house-specific data in HA, not here.
- Deploys are the user's. Commit and push when asked, then wait for them to say it is deployed before checking it live.

## Hyprland and Quickshell (BrightFalls)

BrightFalls runs a Hyprland session (no GNOME) with a desktop shell written for Quickshell, the desk: the `desk` feature, `modules/nixos/desk.nix` (system side, listed in the host's `features`) and `modules/home-manager/desk/` (user side, which the system side gives to the host's main user). It has its own instructions in `modules/home-manager/desk/AGENTS.md`. **Read that file before any work on that session or its shell, including work that starts in the live `~/.config/quickshell` or `~/.config/hypr` and touches no file in that directory.**

The short version:
- The config files are read-only Home Manager links into `~/.config`; work happens in a checkout and `desk-nest` (the shell in a sealed nested Hyprland, on fixtures), and a deploy puts it live. Nix pins packages and generates the data the shell shows.
- The user works at that desktop while agents test on it: one agent on the live desktop at a time, and a desktop notification 10 seconds before anything takes keyboard focus, then another when it is free.
- Run Hyprland nested only through `desk-nest`, never directly in the live session; never engage the lock screen on your own, never type a password or accept a Bluetooth pairing.
- Reports keep apart what was proven on real hardware, what only with simulated data, and what is only expected.

## Where to Find Things

| What | Where |
|------|-------|
| Flake inputs | `flake.nix` |
| Host inventory, host wiring (features, overlay, Home Manager users, secrets) | `hosts/<Host>/default.nix` |
| How the flake is assembled (walker, `flake.modules`, `hosts`, `custom.host`, adding a feature or host) | `docs/dendritic-handbook.md`; code: `lib/walk.nix`, `lib/flake-options.nix`, `lib/host.nix` |
| Checks, apps, formatter outputs | `modules/outputs.nix` |
| Evaluation gate for refactors | `scripts/eval-gate.sh` |
| Host system config | `hosts/<Host>/default.nix` (`flake.modules.<class>.<Host>`) and the files it imports |
| User-level Home Manager config | `hosts/<Host>/users/<user>/default.nix` |
| Shared NixOS modules | `modules/nixos/` |
| Shared Darwin modules | `modules/darwin/` |
| Shared Home Manager modules | `modules/home-manager/` |
| Xcode installs (`custom.xcode`, `xcode-fetch`) | `docs/xcode-handbook.md` |
| Per-host CPU overlays | `overlays/<host>.nix` |
| Custom packages | `packages/` |
| Weekly update scripts (lock, Caddy hash, package updaters, report) | `.github/scripts/update/` |
| Agenix secret definitions | `secrets/secrets.nix` |
| Nexus storage docs | `docs/nexus/` |
| CI/CD | `.github/workflows/` |
| Auto-deploy (comin, `deploy` branch) | `docs/auto-deploy-handbook.md` |
| Home Assistant (what is in the repo vs only in HA, gotchas) | `hosts/Nexus/services/home-assistant/AGENTS.md` |
| Home Assistant topic docs: Zigbee watchdog, blueprints, heating, dashboards, metrics, working on the live half | `hosts/Nexus/services/home-assistant/docs/` (indexed in the `AGENTS.md` above) |
| Home Assistant custom cards (house floorplan: where its layout lives, how to add sensors) | `hosts/Nexus/services/home-assistant/cards/README.md` |
| BrightFalls Hyprland session and Quickshell shell: how to work on it (process, testing, safety rules, code map, open work) | `modules/home-manager/desk/AGENTS.md` |
| BrightFalls Hyprland session and Quickshell shell: what each piece is (layers, activation, `desk-nest`, every panel, lock screen, calendar sync) | `modules/home-manager/desk/README.md` |
| mpv module (where each vendored file comes from, how to check for updates) | `modules/home-manager/mpv/README.md` |
| Wallpapers: the shared PNGs (`assets/wallpapers/`), the Macs' per-display agent (`desk-wallpaper`) | `modules/home-manager/darwin/desk-wallpaper/README.md`; BrightFalls' hyprpaper: `modules/home-manager/desk/README.md`, "Wallpaper" |
| Herdr module (mods, workbench layout, agent labels, tests) | `modules/home-manager/herdr/README.md`; how to change it: `modules/home-manager/herdr/AGENTS.md` |
