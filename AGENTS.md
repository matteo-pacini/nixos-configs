# Agent Instructions

NixOS/nix-darwin flake: the hosts are in `flake.nix`.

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

## Safety

- **Deploys are the user's.** Never run a switch. Commit when asked, then
  wait for the user to say it is deployed before checking it live.
- **Home Assistant** (Nexus): read `hosts/Nexus/services/home-assistant/AGENTS.md`
  before any work on the live Home Assistant, including work in the browser.
- **BrightFalls' desktop** (Hyprland and the Quickshell shell): read
  `modules/home-manager/desk/AGENTS.md` before any work in the live session.
  One agent on the live desktop at a time; never run Hyprland nested in the
  live session, engage the lock screen, type a password or accept a
  Bluetooth pairing.
