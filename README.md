<div align="center">
  <img src="assets/nixos-logo.png" width="220px" alt="NixOS Logo">
  <h1>Matteo's NixOS &amp; Nix-Darwin Configurations</h1>

[![NixOS](https://img.shields.io/badge/NixOS-unstable-blue?logo=nixos&logoColor=white)](https://nixos.org)
[![nix-darwin](https://img.shields.io/badge/nix--darwin-master-purple?logo=apple&logoColor=white)](https://github.com/LnL7/nix-darwin)
[![Flakes](https://img.shields.io/badge/Flakes-enabled-green?logo=nix&logoColor=white)](https://nixos.wiki/wiki/Flakes)
[![Build](https://github.com/matteo-pacini/nixos-configs/actions/workflows/build.yml/badge.svg)](https://github.com/matteo-pacini/nixos-configs/actions/workflows/build.yml)
[![License](https://img.shields.io/badge/License-MIT-yellow)](LICENSE)

<em>Personal NixOS &amp; nix-darwin flake. Hosts named after the <a href="https://en.wikipedia.org/wiki/Alan_Wake">Alan Wake</a> universe.</em>

</div>

---

## Overview

Seven build configurations (six hosts plus an installer ISO) across five physical machines. The x86_64 Linux hosts run NixOS on `linuxPackages_7_1`; NightSprings-NixOS runs [Aurora NixOS](https://github.com/aurora-silicon/nixos-aurora) on Apple silicon. Darwin hosts use nix-darwin with Homebrew taps pinned through `nix-homebrew`. Home Manager is shared across both. Secrets are managed with [agenix](https://github.com/ryantm/agenix) across all hosts.

| Host | Platform | Role | User |
|------|----------|------|------|
| **BrightFalls** | `x86_64-linux` | Gaming desktop | `matteo` |
| **Nexus** | `x86_64-linux` | Headless home server | `matteo` |
| **CauldronLake** | `x86_64-linux` | Razer travel laptop | `debora` |
| **NightSprings** | `aarch64-darwin` | MacBook Pro M1 Max (macOS) | `matteo` |
| **NightSprings-NixOS** | `aarch64-linux` | MacBook Pro M1 Max (Aurora NixOS) | `matteo` |
| **WorkLaptop** | `aarch64-darwin` | MacBook Pro M4 | `matteo.pacini` |

## Quick Start

```bash
# Build a configuration (doesn't apply it)
nix build ".#nixosConfigurations.<Host>.config.system.build.toplevel"

# Apply on NixOS
sudo nixos-rebuild switch --flake .#<Host>

# Apply on macOS
nix run nix-darwin -- switch --flake .#<Host>

# Format the tree
nix fmt
```

> See [`AGENTS.md`](AGENTS.md) for the full development workflow, cross-platform evaluation tips, and module conventions.

---

## Hosts

### BrightFalls — Gaming Desktop

**Minisforum UM890 Pro** with an **RX 6800 XT** running through a DEG1 eGPU dock. Daily driver.

<details>
<summary><strong>Hardware</strong></summary>

| Component | Model |
|-----------|-------|
| CPU | AMD Ryzen 7 8845HS — Zen 4, 8C/16T, 45 W |
| RAM | 32 GB DDR5-5600 |
| GPU | RX 6800 XT 16 GB (DEG1 eGPU dock) |
| Storage | Crucial P310 4 TB NVMe |
| Displays | ASUS ROG SWIFT PG278QR 1440p @165 Hz · Dell U2719D 1440p @60 Hz |
| Audio | Schiit Modi 2 / Magni 2 + Sennheiser HD 650 |
| VR | Valve Index |

</details>

<details>
<summary><strong>Software</strong></summary>

- Hyprland (UWSM) with a Quickshell desktop shell, greetd login
- Linux 7.3
- Per-host **znver4** overlay tuning the system for Zen 4
- **Full-disk encryption** (LUKS2 + LVM, remote unlock over SSH)
- KVM/QEMU virtualization, **LACT** for GPU control
- Suspend disabled (the eGPU never recovers cleanly)

</details>

<details>
<summary><strong>Disk Layout</strong></summary>

Single 4 TB NVMe partitioned with [disko](https://github.com/nix-community/disko). Full-disk encryption: one LUKS2 container (AES-256-XTS, argon2id) holding an LVM volume group with swap and one btrfs pool, whose subvolumes share its free space. `/` is a tmpfs: system state that must survive a reboot is listed in `hosts/BrightFalls/impermanence.nix` and kept on `/persist`:

| Mount | Size | FS | Notes |
|-------|------|----|-------|
| `/boot` | 2 GB | FAT32 | EFI System Partition |
| — | rest | LUKS2 | `cryptroot` container, LVM VG `brightfalls` inside |
| `swap` | 36 GB LV | swap | hibernation |
| — | rest LV `main` | btrfs | `zstd:1` compression, subvolumes below |
| `/nix` | `@nix` | btrfs | Nix store |
| `/persist` | `@persist` | btrfs | system state kept across boots |
| `/home` | `@home` | btrfs | configs & code |
| `/games` | `@games` | btrfs | Steam library |
| `/tmp` | `@tmp` | btrfs | |
| `/` | 4 GB | tmpfs | emptied at every boot |

One passphrase at boot unlocks everything; the initrd also runs SSH on port 2222 for remote unlock.

**Fresh install** (boot the [InstallerISO](#installeriso--custom-install-media) — ships disko and the attic cache; the full runbook, with backups and restore, is the [install handbook](docs/brightfalls/install-handbook.md)):

```bash
# 0. Clone this repo to /tmp/cfg and check out the commit to install

# 1. Stage the LUKS passphrase (install-time only)
echo -n '<passphrase>' > /tmp/luks.password

# 2. Partition, format, and mount (WIPES DISK)
sudo disko --mode destroy,format,mount --flake /tmp/cfg#BrightFalls

# 3. Restore the SSH host keys the agenix secrets are encrypted to into
#    /mnt/persist/etc/ssh/, and the initrd SSH host key into
#    /mnt/persist/etc/secrets/initrd/ (matteo's password is an agenix secret)

# 4. Install
sudo nixos-install --flake /tmp/cfg#BrightFalls --no-root-passwd
```

</details>

### CauldronLake — Razer Blade

Travel gaming laptop running NixOS. Intel CPU + NVIDIA GPU (Optimus, PRIME render offload), GNOME on Linux 7.3, Steam with Proton.

### Nexus — Home Server

**Dell PowerEdge R730xd**. Headless. Handles media, automation, backups, and home-lab workloads. Secrets via agenix.

<details>
<summary><strong>Hardware</strong></summary>

| Component | Model |
|-----------|-------|
| CPU | 2× Xeon E5-2697 v4 (36C / 72T total) |
| RAM | 132 GB DDR4 ECC |
| GPU | NVIDIA Quadro P2000 5 GB (Jellyfin transcoding) |
| Network | 8× 1 GbE |
| RAID | PERC H730p (2 GB cache) |
| PSU | 1100 W 80+ Platinum |

</details>

<details>
<summary><strong>Storage</strong> — ~82 TB raw / ~73 TB usable</summary>

| Pool | Disks | FS | Notes |
|------|-------|----|-------|
| OS | 2× MX500 2 TB | XFS | mdadm RAID1 |
| Data | 10× 7–9 TB HDDs | ext4 | LUKS encrypted, merged via [mergerfs](https://github.com/trapexit/mergerfs) |
| Parity | 2× 9 TB HDDs | ext4 | [SnapRAID](https://www.snapraid.it) dual parity |

See the [Diskpool Handbook](docs/nexus/diskpool-handbook.md) for the full storage architecture.

</details>

<details>
<summary><strong>Services</strong></summary>

- **Media** — Jellyfin (NVENC), Sonarr, Radarr, NZBGet, NZBHydra, Paperless-ngx
- **Cloud & sync** — Nextcloud, Atuin shell-history server
- **Home automation** — Home Assistant, Zigbee2MQTT, Mosquitto
- **Infrastructure** — PostgreSQL, Caddy, Tailscale, Mosh, Fail2ban

</details>

<details>
<summary><strong>Software</strong></summary>

- Headless (no desktop)
- Linux 7.3, legacy BIOS boot
- smartd monitoring + dual-UPS [`apcupsd-multi`](modules/nixos/apcupsd-multi.nix)
- Secrets managed with [agenix](https://github.com/ryantm/agenix)

</details>

### NightSprings — MacBook Pro M1 Max

Personal laptop, macOS side of the dual boot (the Aurora side is NightSprings-NixOS, below). nix-darwin + nix-homebrew, declaratively managed Xcode versions (see [`docs/xcode-handbook.md`](docs/xcode-handbook.md)), Tailscale.

### NightSprings-NixOS — MacBook Pro M1 Max

Personal laptop, dual-booting macOS and Aurora NixOS (`aarch64-linux`); this configuration is the Aurora side. The macOS side is `NightSprings` (above), with its own host key in the SSH mesh; each OS has its own names (`nightsprings` and `nightsprings-nixos`, `-ts` on Tailscale). It is built on Aurora's own nixpkgs pin, whose binary cache holds the kernel and Mesa, with Aurora's kernel, boot chain and GRUB. The same desk as BrightFalls (`custom.desk`: Hyprland under UWSM, greetd with autologin at the first login of a boot, the Quickshell shell; see [`modules/home-manager/desk/README.md`](modules/home-manager/desk/README.md)), with the audio, calendar and weather panels; its values are in `hosts/NightSprings-NixOS/desktop.nix` and `hosts/NightSprings-NixOS/users/matteo/desk.nix`. The lid stays closed with two external displays, and suspend is off. Tailscale, Mullvad (with systemd-resolved), printing, SSH mesh on port 1788. While it is up it is the aarch64-linux remote builder for BrightFalls, Nexus and WorkLaptop (`custom.nix-core.nightspringsNixosBuilder`), native on the M1 Max; it builds x86_64-linux on Nexus. When the Mac is off or in macOS, BrightFalls builds aarch64-linux itself under qemu binfmt (slow), aarch64-linux builds on Nexus and WorkLaptop fail, and macOS NightSprings has no aarch64-linux builder at all. With no SSH connect timeout set, a build can first wait out the TCP connect timeout to the unreachable builder. Built in CI, substituting from Aurora's binary cache; enrolled in auto-deploy, polling only on AC: on battery comin fetches only on `comin fetch` (see [`docs/auto-deploy-handbook.md`](docs/auto-deploy-handbook.md)).

#### The `kvm-raw` specialisation

`hosts/NightSprings-NixOS/kvm-raw.nix`: this configuration with the desk's KVM handling off, for upstream evidence (aurora-silicon/linux#3703). Off: `kvm.hub` (no udev rule, no `desk-kvm@` or `desk-kvm-start`, no `kvm` in `host.lua`, so `kvm.lua` is never loaded) and `kvm.typecReprobe` (no `desk-typec-watch` or `desk-typec-reprobe`, no polkit rule). Everything else is the parent's. The label: `cat /run/current-system/nixos-version` reads `kvm-raw-…` (`nixos-version` the command does not show tags).

- **Boot.** m1n1 Stage 2 hands to U-Boot, which starts GRUB (`EFI/BOOT/BOOTAA64.EFI`). GRUB lists it as `NixOS - (kvm-raw - <date> - kvm-raw-<version>)`, but its menu is hidden with a 1 s timeout: hold Shift or press Esc then, with the lid open (the boot screen is the built-in panel). With the lid closed: `sudo /nix/var/nix/profiles/system/specialisation/kvm-raw/bin/switch-to-configuration boot` makes it GRUB's default, and `sudo /nix/var/nix/profiles/system/bin/switch-to-configuration boot` undoes it.
- **Live, no reboot,** with the KVM switched here:
  ```bash
  sudo /nix/var/nix/profiles/system/specialisation/kvm-raw/bin/switch-to-configuration test
  systemctl --user stop 'desk-kvm@*'   # with the hub here its stop does nothing
  rm -f "$XDG_RUNTIME_DIR"/desk-kvm-away "$XDG_RUNTIME_DIR"/desk-kvm-on
  hyprctl reload && hyprctl eval 'assert(desk_kvm == nil)'   # ok: kvm.lua is gone
  ```
  Never `switch` from the specialisation: it would make it the boot default.
- **Leave.** Reboot, or `sudo /nix/var/nix/profiles/system/bin/switch-to-configuration test` (not `/run/current-system`, which is now the specialisation), then `hyprctl reload` and `systemctl --user start desk-kvm-start`. A comin deploy or `nixos-rebuild switch` also leaves it.
- **Evidence.** In the specialisation, as root, `echo 'file dcp.c +p' > /sys/kernel/debug/dynamic_debug/control`. With a stable link, switch the KVM away once and back, while `journalctl -kf` and `udevadm monitor -k` run and `grep . /sys/class/drm/card*-*/{status,enabled}` is read before, while away and after. Then the control: the same with the monitor's cable pulled and plugged back.

### WorkLaptop — MacBook Pro M4

Work machine. nix-darwin + nix-homebrew, Docker via Colima, Tailscale.

Both Macs share the desk with BrightFalls through a KVM and show the same picture on each monitor, set by the `desk-wallpaper` launchd agent (see [`modules/home-manager/darwin/desk-wallpaper/README.md`](modules/home-manager/darwin/desk-wallpaper/README.md)). The pictures live in `assets/wallpapers/`.

### InstallerISO — Custom Install Media

Minimal NixOS installer ISO with [disko](https://github.com/nix-community/disko) on the PATH and the private attic cache pre-configured — the netrc token is **baked into the image**, so installs substitute from the cache with zero setup. Keep the ISO private.

Local x86_64-linux builds only (impure, needs a host holding the decrypted netrc); deliberately absent from CI:

```bash
sudo ATTIC_NETRC_FILE=/run/agenix/brightfalls/attic-netrc \
  nix build --impure .#nixosConfigurations.InstallerISO.config.system.build.isoImage
```

The image lands in `result/iso/`. Config: `hosts/InstallerISO/default.nix`.

---

## Modules

`lib/mk-host.nix` builds every host from three module sets: `modules/nixos`, `modules/darwin` and `modules/home-manager` (each directory's `default.nix`), plus the Darwin-only Home Manager modules `modules/home-manager/darwin/sleepmode.nix` and `modules/home-manager/darwin/desk-wallpaper`. Most modules are personal config; the ones below are written with options so they can be reused.

### Other configurable modules

Scoped to this flake but written with options should you want to crib them:

- **`custom.nix-core`** *(NixOS, Darwin)* — Trusted users, experimental features, extra platforms.
- **`custom.kernel`** *(NixOS)* — Linux 7.3.
- **`custom.locale`** *(NixOS)* — Locale, timezone, console keymap and font.
- **`custom.bluetooth`**, **`custom.fonts`** *(NixOS / Darwin)* — Simple bundles.
- **`custom.system-defaults`** *(Darwin)* — Dock, Finder, Touch ID for `sudo`, dark mode.
- **`programs.git`**, **`programs.ssh`**, **`programs.atuin`**, **`programs.shell-tools`** *(Home Manager)* — Wrappers around their upstream counterparts with my preferences pre-applied.
- **[`apcupsd-multi`](modules/nixos/apcupsd-multi.nix)** *(NixOS)* — apcupsd configured for multiple UPS units.

## Packages

Custom packages live in `packages/` and the overlays:

- **`reshade-linux`** — Nushell ReShade installer for Wine/Proton games (replaces kevinlekiller/reshade-steam-proton). Pins ReShade and d3dcompiler_47 in Nix, clones shader repos at runtime and labels effects by category. Defined in `packages/reshade-linux/`, wired via `overlays/brightfalls.nix`.
- **`claude-code`** — Vendored from nixpkgs master via `overlays/shared.nix` with a wrapper that puts Node.js on PATH and toggles auto-compact + prompt caching.
- **`claude-wipe-memories`** — Installed with `custom.claude-code` (`modules/home-manager/claude-code.nix`), which turns Claude Code's auto memory off, so notes worth keeping go in the repo's `AGENTS.md` files instead. Removes the memory left behind: every `~/.claude/projects/*/memory` (or under `$CLAUDE_CONFIG_DIR`), nothing else; `-n` lists them with their file counts first. Test: `nix build .#checks.x86_64-linux.claude-wipe-memories`.

---

## Documentation

- [`AGENTS.md`](AGENTS.md) — Development workflow, conventions, and gotchas for working in this repo.
- [BrightFalls Install Handbook](docs/brightfalls/install-handbook.md) — Fresh install: backup, disko, encryption, restore, post-boot checks.
- [Diskpool Handbook](docs/nexus/diskpool-handbook.md) — Nexus storage architecture (LUKS, mergerfs, SnapRAID).
- [Paperless-ngx Recovery](docs/nexus/paperless-ngx-recovery.md) — Disaster recovery for the document archive.

## Acknowledgments

Built on top of excellent projects from the Nix community:

- [Home Manager](https://github.com/nix-community/home-manager)
- [nix-darwin](https://github.com/LnL7/nix-darwin)
- [agenix](https://github.com/ryantm/agenix)
- [disko](https://github.com/nix-community/disko)
- [nix-homebrew](https://github.com/zhaofengli/nix-homebrew)
- [nvf](https://github.com/NotAShelf/nvf)
