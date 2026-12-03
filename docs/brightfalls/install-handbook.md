# BrightFalls Install Handbook

Reinstall of BrightFalls from scratch: single 4 TB NVMe, one LUKS2
container (`cryptroot`: AES-256-XTS, argon2id 4 GiB, 4096-byte sectors)
holding LVM VG `brightfalls`: a 36G swap LV (hibernation) and one btrfs LV
(`main`, label `brightfalls`) with the subvolumes `@root` (`/`), `@nix`,
`@home`, `@games` (`/games`) and `@tmp`, all `compress=zstd:1,noatime`.
One passphrase unlocks everything; the initrd runs SSH on port 2222 for
remote unlock. Layout: `hosts/BrightFalls/disko.nix`.

The reinstall keeps the machine's identity: the SSH host keys (the ones
`hosts.BrightFalls.hostKey` in `lib/ssh-mesh.nix` and the agenix secrets
are encrypted to), the initrd SSH host key, Tailscale, Mullvad, Bluetooth
pairings and the LACT fan curve all come back from a seed tarball taken
from the running system. `~/Repositories` comes back from Nexus. Nothing
else in `/home` or on `/games` is kept: the new home starts empty and the
Steam games are downloaded again. Users are mutable: matteo's password is
set by hand at install time.

Install from the [InstallerISO](../../README.md#installeriso--custom-install-media)
on one USB stick. It ships disko, git, nvme-cli, cryptsetup, rsync,
efibootmgr, the private attic cache (token baked in) and the `ssh nexus`
alias: password login as `matteo`, which Nexus allows from the HOME VLAN
(`192.168.10.0/24`) only (`hosts/Nexus/services/openssh.nix`), so
`matteo` needs a password on Nexus (`passwd` there, once). It has no
`age`: `nix shell nixpkgs#age` fetches it.

Everything kept sits in one folder on Nexus:

| Path under `nexus:/diskpool/matteo/reinstalls/brightfalls/` | What |
|---|---|
| `Repositories/` | `~/Repositories` |
| `bf-seed.tar.age` | host keys and service state, age-encrypted with a passphrase |
| `bf-luks-header.img` | the LUKS header, taken right after format |

Keep a second copy of `bf-seed.tar.age` and `bf-luks-header.img` off
Nexus (another machine, or offline media): they hold the host keys and
the keyslots.

## 1. On the running system

Commands that read the repo run from a checkout of the commit to be
installed.

### InstallerISO

The build reads the attic token that agenix decrypted
(`hosts/InstallerISO/default.nix`), so it is impure and the ISO stays
private.

```bash
sudo ATTIC_NETRC_FILE=/run/agenix/brightfalls/attic-netrc \
  nix build --impure .#nixosConfigurations.InstallerISO.config.system.build.isoImage
ISO=$(echo result/iso/*.iso)
lsblk -d -o NAME,SIZE,MODEL,TRAN          # find the USB stick (TRAN usb)
command ls -l /dev/disk/by-id/ | grep usb
```

Write it to the stick's whole-disk `usb-…` entry under `/dev/disk/by-id/`
(the one without `-partN`), copied from the listing. Check the path
exists first: `dd` to a path that does not exist creates a regular file
there and writes nothing to the stick.

```bash
STICK='/dev/disk/by-id/usb-<stick>'      # from the listing above
test -b "$STICK" && readlink -f "$STICK"  # must print the USB /dev/sdX
sudo dd if="$ISO" of="$STICK" bs=4M status=progress conv=fsync oflag=direct
sudo cmp -n "$(stat -L -c %s "$ISO")" "$ISO" "$STICK" && echo ISO OK
```

### comin

New deploys must not activate on the old system halfway through
([auto-deploy](../auto-deploy-handbook.md)). Note the current mode: it is
restored after first boot (the mode file is not carried over).

```bash
comin-deploy mode            # note it (boot, switch or manual)
comin-deploy mode manual
comin-deploy mode            # must print: manual
```

### Repositories

Close editors and agents working in `~/Repositories` first. The rsync
must exit 0 (23 or 24 means files were skipped: read the errors), and the
checksum gate must print nothing.

```bash
D=nexus:/diskpool/matteo/reinstalls/brightfalls

rsync -aH --numeric-ids --delete --info=progress2 ~/Repositories/ "$D/Repositories/"; echo "exit $?"
rsync -aHn --delete --checksum --itemize-changes ~/Repositories/ "$D/Repositories/"   # gate: no output
```

### Seed

Take it last, right before rebooting into the ISO: Tailscale and Mullvad
rotate their keys and state, and a seed taken earlier restores stale
ones. Both daemons are stopped while their state is copied.

```bash
sudo -v
sudo systemctl stop tailscaled mullvad-daemon
( cd / && sudo tar -cpf - --numeric-owner \
    etc/ssh/ssh_host_* \
    etc/secrets/initrd/ssh_host_ed25519_key \
    etc/secrets/initrd/ssh_host_ed25519_key.pub \
    var/lib/tailscale var/lib/bluetooth etc/mullvad-vpn etc/lact
) | nix shell nixpkgs#age -c age -p -o ~/bf-seed.tar.age
sudo systemctl start tailscaled mullvad-daemon

nix shell nixpkgs#age -c age -d ~/bf-seed.tar.age | tar -tvf -
```

The listing must hold, owned by root: every `etc/ssh/ssh_host_*` key and
`.pub` that `ls /etc/ssh` shows, the two `etc/secrets/initrd/` files, and
the `var/lib/tailscale`, `var/lib/bluetooth`, `etc/mullvad-vpn` and
`etc/lact` trees. The age passphrase is typed again on the ISO.

```bash
scp ~/bf-seed.tar.age nexus:/diskpool/matteo/reinstalls/brightfalls/
scp ~/bf-seed.tar.age '<other host>:'     # the copy off Nexus
```

Power off fully (no hibernation image pending) and boot the stick.

## 2. Checks on the ISO (nothing written yet)

```bash
nmcli -t device status
getent hosts nexus.home.internal

git clone https://github.com/matteo-pacini/nixos-configs /tmp/cfg
git -C /tmp/cfg checkout '<commit to install>'   # normally origin/deploy
```

Install a commit CI built (the `deploy` tip): its closure is in attic, so
the dry run below lists downloads only, nothing to build.

```bash
# Nexus' host key: the first `ssh nexus` must show this fingerprint
nix eval --raw -f /tmp/cfg/lib/ssh-mesh.nix hosts.Nexus.hostKey | ssh-keygen -lf -
ssh nexus 'ls -l /diskpool/matteo/reinstalls/brightfalls'    # password login

scp nexus:/diskpool/matteo/reinstalls/brightfalls/bf-seed.tar.age /tmp/
nix shell nixpkgs#age -c age -d /tmp/bf-seed.tar.age | tar -tf -

nix build --dry-run /tmp/cfg#nixosConfigurations.BrightFalls.config.system.build.toplevel

C='/tmp/cfg#nixosConfigurations.BrightFalls.config.disko.devices.disk.nvme'
DISK=$(nix eval --raw "$C.device")
L=$(nix eval --raw "$C.content.partitions.luks.device")
readlink -f "$DISK"                      # the NVMe, /dev/nvme0n1
sudo nvme list
# The old passphrase opens the current disk: right disk, nothing changed
sudo cryptsetup open --test-passphrase "$L" && echo OLD DISK OK

# Builds the disko script and prints its path; touches no disk
sudo disko --mode destroy,format,mount --dry-run --flake /tmp/cfg#BrightFalls
```

Optional 4K LBA format: list the namespace's LBA formats and note the
number whose `Data Size` is 4096 bytes (on the P310 that is format 1).

```bash
sudo nvme id-ns -H /dev/nvme0n1 | grep -E 'LBA Format|in use'
```

Up to here the old system is intact: `reboot` goes back to it.

## 3. Wipe and install

Optional, **destroys the disk**, use the number found above:

```bash
sudo nvme format /dev/nvme0n1 --lbaf=1
```

Stage the LUKS passphrase at the path `disko.nix`'s `passwordFile` reads,
used by luksFormat only (no trailing newline). Pick the one you keep: on
flash a later passphrase change can leave the old keyslot readable in
cells the SSD has not erased yet.

```bash
( umask 077; read -rsp 'LUKS passphrase: ' p; echo; read -rsp 'Again: ' q; echo
  [ "$p" = "$q" ] && printf '%s' "$p" > /tmp/luks.password || echo MISMATCH; unset p q )

# Partition, format, mount: WIPES THE DISK. disko lists the disk and asks;
# type `yes` (never pass --yes-wipe-all-disks)
sudo disko --mode destroy,format,mount --flake /tmp/cfg#BrightFalls

sudo cryptsetup luksDump "$L" | grep -E 'Version|cipher|Cipher key|sector|PBKDF|Time cost|Memory|Threads'
# Version: 2, aes-xts-plain64, 512 bits, sector 4096, argon2id,
# Time cost: 4, Memory: 4194304, Threads: 4
sudo swapon --show
sudo btrfs subvolume list /mnt           # @root @nix @home @games @tmp
findmnt -R /mnt
```

If the luksDump values differ, fix `disko.nix` and run disko again;
nothing is lost that is not already gone.

The header holds the keyslots and opens with this passphrase for as long
as the header is kept; re-take it after any keyslot change.

```bash
sudo cryptsetup luksHeaderBackup "$L" --header-backup-file /tmp/bf-luks-header.img
sudo chown "$USER" /tmp/bf-luks-header.img
scp /tmp/bf-luks-header.img nexus:/diskpool/matteo/reinstalls/brightfalls/
sudo shred -u /tmp/luks.password
```

Restore the seed where `services.openssh.hostKeys`, `age.identityPaths`,
`boot.initrd.network.ssh.hostKeys` and the services read it. The
directories are created first so their modes do not depend on tar:

```bash
sudo install -d -m 755 /mnt/etc/ssh /mnt/etc/secrets/initrd /mnt/var/lib
nix shell nixpkgs#age -c age -d /tmp/bf-seed.tar.age | sudo tar -xpf - --numeric-owner -C /mnt
sudo chown root:root /mnt/etc/ssh/ssh_host_* /mnt/etc/secrets/initrd/ssh_host_ed25519_key*
sudo chmod 600 /mnt/etc/ssh/ssh_host_*_key /mnt/etc/secrets/initrd/ssh_host_ed25519_key
sudo chmod 644 /mnt/etc/ssh/ssh_host_*.pub /mnt/etc/secrets/initrd/ssh_host_ed25519_key.pub
sudo find /mnt/etc /mnt/var/lib -maxdepth 2 -exec stat -c '%U:%G %a %n' {} +

ssh-keygen -lf /mnt/etc/ssh/ssh_host_ed25519_key.pub
nix eval --raw -f /tmp/cfg/lib/ssh-mesh.nix hosts.BrightFalls.hostKey | ssh-keygen -lf -   # same SHA256
```

**Stop if the fingerprints differ**: agenix would decrypt nothing, and
every mesh host would reject the host key.

The initrd key has to be in `/mnt/etc/secrets/initrd` before
`nixos-install`: it runs `switch-to-configuration boot` in a chroot into
`/mnt`, and the systemd-boot installer appends `boot.initrd.secrets` to
the initrd it writes to the ESP, failing with
`failed to create initrd secrets!` when the file is missing.

Install, check the secrets decrypt with the restored key, then set
matteo's password (root stays locked; matteo administers through sudo):

```bash
sudo nixos-install --no-root-passwd --flake /tmp/cfg#BrightFalls 2>&1 | tee /tmp/install.log
grep -nE 'agenix|warning|error' /tmp/install.log
sudo nixos-enter --root /mnt -c 'ls -l /run/agenix/'   # every secret in hosts/BrightFalls/secrets.nix
sudo nixos-enter --root /mnt -c 'passwd matteo'
```

`nixos-enter` runs the system's activation (agenix included) and does not
fail when it fails, so read the log and the listing.

```bash
sudo umount -R /mnt; sudo swapoff -a; sudo vgchange -an brightfalls
sudo cryptsetup close cryptroot; reboot
```

## 4. First boot

- **LUKS**: the boot prompt takes the passphrase.
- **Remote unlock** (on a later reboot, from another host):
  `ssh brightfalls-stage1`, answer the prompt via
  `systemd-tty-ask-password-agent`. The initrd host key is the restored
  one, so there is no host-key warning. NEVER type the LUKS passphrase
  past a host-key-changed warning: the key lives on the unencrypted ESP,
  so anyone with disk access can copy it.
- **Login**: TTY login, `sudo -k; sudo true`, lock and unlock the desk.
- **agenix**: `sudo ls /run/agenix/` lists every secret in
  `hosts/BrightFalls/secrets.nix`; `journalctl -b | grep -i agenix` shows
  no warning.
- **Mounts**: `findmnt / /nix /home /games /tmp`; `swapon --show`.
- **Mesh**: from another mesh host, `ssh brightfalls true` with no
  host-key warning (same host key).
- **Mesh client key**: the home starts empty, so BrightFalls has no
  `~/.ssh/mesh`. Enrol it as in
  [Bootstrap a host](../ssh-mesh-handbook.md#bootstrap-a-host-first-certificate-or-after-expiry)
  (principal `brightfalls`; step 2 uses the LAN password login), then
  `ssh nexus true`.
- **Tailscale**: `tailscale status --self` shows the same node name and
  IP as before, no login needed.
- **Mullvad**: `mullvad account get` shows the same device name.
- **Bluetooth**: `bluetoothctl devices Paired` lists the paired devices;
  they connect without pairing again.
- **LACT**: the fan curve in `/etc/lact/config.yaml` is the old one
  (LACT GUI).
- **comin**: `comin status`; `comin-deploy mode` prints `manual`. Set it
  back to the mode noted in step 1: `comin-deploy mode boot` (or
  `switch`).
- **Hibernate**: one hibernate and resume with the session intact. Then
  power off and cold boot: with no image pending it boots normally.
- **Compression**: `sudo nix shell nixpkgs#compsize -c compsize -x /`.
- **Steam**: Settings → Storage: add `/games/SteamLibrary`, install the
  games again.
- **Repositories**:
  `rsync -aH --numeric-ids --info=progress2 nexus:/diskpool/matteo/reinstalls/brightfalls/Repositories/ ~/Repositories/; echo "exit $?"`.
- **LUKS header**: copy `bf-luks-header.img` off Nexus as well.
- **Stale EFI entries**: `efibootmgr`; delete leftovers with
  `sudo efibootmgr -b XXXX -B`.

## Rollback

| Stage | Rollback |
|---|---|
| Before disko (steps 1 and 2) | Nothing changed on the NVMe: reboot into the old system, and set comin's mode back |
| After disko | The old system is gone. Install the previous deploy commit the same way (one from before the btrfs layout carries the ext4 `disko.nix`): check it out in `/tmp/cfg`, run disko from it, restore the same seed, `nixos-install`. The host keys are unchanged, so its secrets decrypt. `~/Repositories` is on Nexus either way |
| Install failed, or first boot broken | Boot the stick, `sudo cryptsetup open "$L" cryptroot`, then `sudo disko --mode mount --flake /tmp/cfg#BrightFalls` (disko's mount reads `/tmp/luks.password` unless `cryptroot` is already open), then `sudo nixos-enter --root /mnt`, or re-run `nixos-install` from a fixed commit |

## Space

The subvolumes share the `main` LV, so nothing is resized between them.
`sudo btrfs filesystem usage /` shows the whole pool.
