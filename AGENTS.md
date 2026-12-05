# Agent Instructions

NixOS/nix-darwin flake: the hosts are in `flake.nix`, the wiring they share in
`lib/mk-host.nix`, hardware in `README.md`, runbooks in `docs/README.md`.

## Verification

```bash
# Build a configuration of this machine's platform
nix build ".#nixosConfigurations.<Host>.config.system.build.toplevel"
# Evaluate one of another platform (catches eval errors, needs no builder)
nix eval ".#darwinConfigurations.<Host>.config.system.build.toplevel" --raw 2>&1 | head -5
# Flake checks; repo-lint covers secrets wiring, WAIT-FOR tags, nixfmt, AGENTS.md paths
nix build ".#checks.x86_64-linux.repo-lint"
# Format: name the files (bare `nix fmt` waits on stdin)
nix fmt -- file.nix
```

## What no check catches

- **Deploys are the user's.** Never run a switch. Commit when asked, then
  wait for the user to say it is deployed before checking it live.
- **`git add` new files before `nix build`**: the flake sees tracked files only.
- **Not `nix flake check`**: it builds every output and fails on the other
  platform's configurations. Build or evaluate the ones you touched.
- **Heavy local builds** (a full toplevel, big Rust/Zig packages) go to the
  remote builders: `--max-jobs 0 --builders @/etc/nix/machines`. BrightFalls'
  root holds `/tmp` and the build directory, and such builds have filled it.
- **Local green is not CI green**: the runners are slower and have exposed
  races. After a push read `gh pr checks <n>`; a running job's log is
  `gh api repos/<owner>/<repo>/actions/jobs/<id>/logs` (`gh run view --log` is
  empty until the run ends). Reproduce a slow-runner failure under
  `systemd-run --user --wait -p CPUQuota=10%`.
- **A workaround waiting on upstream is tagged** on the code that has to
  change, not on a patch: `WAIT-FOR <condition>: <ref>`, or `WATCH: <url>` for
  an upstream issue with no workaround here. `repo-wait-for` checks the
  grammar and prints it.
- **No closing keyword before another repository's issue or PR** in a commit
  message or PR body (`fixes NixOS/nixpkgs#N` closes it once the commit
  reaches `master`): write "waits on NixOS/nixpkgs#N", or put the ref in
  backticks. CI checks PR commits and bodies, not direct pushes.
- **Secrets**: decrypting, editing or re-keying a post-quantum file works only
  on a host it is encrypted to, with `-i /etc/agenix/host-pq.key`; piping a
  new value into `agenix -e` needs no identity. `agenix -c` reports every
  post-quantum file as failed. Only Nexus' post-quantum identity is backed up.
  Every secret committed before 2026-12, and every file still on ssh
  recipients, is classical X25519 in public git history: treat those values
  as public. Re-encrypting an old value does not protect it; a new value does.

## Areas with their own instructions

- **Home Assistant** (Nexus): read `hosts/Nexus/services/home-assistant/AGENTS.md`
  before any Home Assistant work, including work that starts in the browser
  and touches no file in that directory.
- **BrightFalls' Hyprland session and Quickshell shell**: read
  `modules/home-manager/desk/AGENTS.md` before any work on them, including
  work in the live `~/.config/quickshell` or `~/.config/hypr`. One agent on the
  live desktop at a time; never run Hyprland nested in the live session,
  engage the lock screen, type a password or accept a Bluetooth pairing.
