# BrightFalls Install Handbook

Fresh install of BrightFalls: single 4 TB NVMe, one LUKS2 container
(`cryptroot`: AES-256-XTS, argon2id 4 GiB, 4096-byte sectors) holding LVM
VG `brightfalls`: a 36G swap LV (hibernation) and one btrfs LV (`main`,
label `brightfalls`) with the subvolumes `@root` (`/`), `@nix`, `@home`,
`@games` and `@tmp`, all `compress=zstd:1,noatime`. One passphrase
unlocks everything; the initrd runs SSH on port 2222 for remote unlock.
Layout: `hosts/BrightFalls/disko.nix`.

The install keeps the new SSH host keys (staged in `/root/newkeys`, the
ones `hosts.BrightFalls.hostKey` in `lib/ssh-mesh.nix` and the agenix
secrets are encrypted to) and `~/Repositories`. Nothing else in `/home`
or on `/games` is kept: the new home starts empty, and the Steam games
are re-downloaded. Users are mutable: matteo's password is set by hand
at install time.

Install from the [InstallerISO](../../README.md#installeriso--custom-install-media)
(stick A). It ships disko, git, nvme-cli, cryptsetup, rsync, the private
attic cache (token baked in) and the `ssh nexus` alias (password login,
allowed from the HOME VLAN only: `hosts/Nexus/services/openssh.nix`). It
has no `age`: `nix shell nixpkgs#age` fetches it. USB stick B (not stick
A) carries the encrypted keys and the LUKS header backup.

Everything kept sits in one folder on Nexus:

| Path under `nexus:/diskpool/matteo/brightfalls-2026-12/` | What |
|---|---|
| `Repositories/` | `~/Repositories` |
| `bf-newkeys.tar.age` | the new host and initrd SSH keys, age-encrypted with a passphrase |
| `bf-luks-header.img` | the new LUKS header, taken after format |

## 1. Pre-flight (old system)

Commands that read `lib/ssh-mesh.nix` run from a checkout of the branch
being installed (it carries the new `hostKey`).

On Nexus (once): `matteo` needs a password (`passwd`) for the ISO's
password login.

```bash
# comin must hold new deploys: the new layout's generation does not boot
# on the old disk (docs/auto-deploy-handbook.md)
comin-deploy mode manual
comin-deploy mode            # must print: manual

# The staged host key must be the one the secrets are encrypted to
nix eval --raw -f lib/ssh-mesh.nix hosts.BrightFalls.hostKey | ssh-keygen -lf -
sudo ssh-keygen -lf /root/newkeys/etc/ssh/ssh_host_ed25519_key.pub          # same SHA256

# The new initrd key: its fingerprint is the one the first remote unlock shows
sudo ssh-keygen -lf /root/newkeys/etc/secrets/initrd/ssh_host_ed25519_key.pub
ssh-keygen -lf ~/new-initrd-ed25519.pub                                    # same SHA256
```

## 2. Backups

Close editors and agents working in `~/Repositories` first. The rsync
must exit 0 (23 or 24 means files were skipped: read the errors), and the
checksum gate must print nothing.

```bash
D=nexus:/diskpool/matteo/brightfalls-2026-12

rsync -aH --numeric-ids --delete --info=progress2 ~/Repositories/ $D/Repositories/ ; echo "exit $?"
rsync -aHn --checksum --itemize-changes ~/Repositories/ $D/Repositories/   # gate: no output
```

The new keys, in one tarball with a passphrase (typed again on the ISO):

```bash
sudo tar -C /root/newkeys -cpf - etc | nix shell nixpkgs#age -c age -p -o ~/bf-newkeys.tar.age
nix shell nixpkgs#age -c age -d ~/bf-newkeys.tar.age | tar -tvf -
```

The listing must hold, owned by root, with `-rw-------` keys and
`-rw-r--r--` `.pub` files:

- `etc/ssh/ssh_host_ed25519_key` and `.pub`
- `etc/ssh/ssh_host_rsa_key` and `.pub`
- `etc/secrets/initrd/ssh_host_ed25519_key` and `.pub`

Note the modes of the `etc/` and `etc/ssh/` directory entries: they
become `/mnt/etc` and `/mnt/etc/ssh` on extraction (step 5 resets them).

Copy it, and the initrd public key, to Nexus and to stick B:

```bash
scp ~/bf-newkeys.tar.age ~/new-initrd-ed25519.pub nexus:/diskpool/matteo/brightfalls-2026-12/
cp ~/bf-newkeys.tar.age ~/new-initrd-ed25519.pub /run/media/matteo/<stickB>/ && sync
```

## 3. InstallerISO and rehearsal

Build it on the old system (`hosts/InstallerISO/default.nix`: the attic
token is baked in, so the build is impure and the ISO stays private).
Build it before the merge (step 4): the old system decrypts the netrc
with the old host key.

```bash
sudo ATTIC_NETRC_FILE=/run/agenix/brightfalls/attic-netrc \
  nix build --impure .#nixosConfigurations.InstallerISO.config.system.build.isoImage
command ls -l /dev/disk/by-id/ | grep usb      # stick A; make sure it is not the NVMe
sudo dd if=result/iso/nixos-*.iso of=/dev/disk/by-id/usb-<stickA> bs=4M status=progress conv=fsync oflag=direct
```

Rehearse; this writes nothing to the NVMe. Power off fully (no
hibernation image pending), boot stick A:

```bash
nmcli -t dev status; getent hosts nexus.home.internal
sudo nvme list                                    # the CT4000P310SSD8
command ls -l /dev/disk/by-id/ | grep nvme-CT4000P310SSD8_25184FF48CDC
# Optional 4K LBA format at install: look for a 4096-byte "Data Size"
sudo nvme id-ns -H /dev/nvme0n1 | grep -E 'LBA Format|Data Size|in use'
ssh nexus 'ls /diskpool/matteo/brightfalls-2026-12'   # password login
sudo mkdir -p /media/b && sudo mount /dev/disk/by-id/usb-<stickB>-part1 /media/b
nix shell nixpkgs#age -c age -d /media/b/bf-newkeys.tar.age | tar -tf -
sudo umount /media/b
reboot                                            # back into the old system
```

On the first `ssh nexus`, compare the host key with
`nix eval --raw -f lib/ssh-mesh.nix hosts.Nexus.hostKey | ssh-keygen -lf -`.

## 4. Merge (wipe day only)

Merge the PR into `master` right before the wipe and wait for CI to move
`deploy` ([auto-deploy](../auto-deploy-handbook.md)): its closure is
then in attic, so the install only downloads. comin on the old system
builds and holds that generation: **do not release it**
(`comin-deploy boot|switch`, or Switch now / Schedule for next boot in
the herdr Deploy panel); it does not boot on the old disk. Install from
that `deploy` commit.

## 5. Wipe and install (booted from stick A)

```bash
git clone https://github.com/matteo-pacini/nixos-configs /tmp/cfg
cd /tmp/cfg && git checkout <deploy commit>
sudo mkdir -p /media/b && sudo mount /dev/disk/by-id/usb-<stickB>-part1 /media/b

# Optional, DESTROYS THE DISK: 4K LBA format. The P310 lists format 1 as
# 4096 bytes; use the number step 3's nvme id-ns check showed for
# "Data Size: 4096 bytes".
sudo nvme format /dev/nvme0n1 --lbaf=1
```

Stage the LUKS passphrase, used by luksFormat only (no trailing
newline). Pick the final one now, 7+ diceware words: on flash a
passphrase change can leave the old keyslot readable in cells the SSD
has not erased yet, so the first passphrase should be the one you keep.

```bash
( umask 077; read -rsp 'New LUKS passphrase: ' p; echo; read -rsp 'Again: ' q; echo
  [ "$p" = "$q" ] && printf '%s' "$p" > /tmp/luks.password || echo MISMATCH; unset p q )

# Partition, format, mount: WIPES THE DISK. Answer disko's prompt with
# `yes` (never pass --yes-wipe-all-disks)
sudo disko --mode destroy,format,mount --flake /tmp/cfg#BrightFalls

L=/dev/disk/by-id/nvme-CT4000P310SSD8_25184FF48CDC-part2
sudo cryptsetup luksDump $L | grep -E 'Version|Cipher|cipher key|Sector size|PBKDF|Memory|Time cost|Threads'
# Version: 2, aes-xts-plain64, 512 bits, Sector size: 4096, argon2id,
# Memory: 4194304, Time cost: 4, Threads: 4
sudo swapon --show
sudo btrfs subvolume list /mnt                  # @root @nix @home @games @tmp
findmnt -R /mnt

# Header backup: holds the keyslots and opens with this passphrase
# forever. Keep it offline; re-take it after any passphrase change.
sudo cryptsetup luksHeaderBackup $L --header-backup-file /media/b/bf-luks-header.img
scp /media/b/bf-luks-header.img nexus:/diskpool/matteo/brightfalls-2026-12/
sudo shred -u /tmp/luks.password
```

If the luksDump values differ, fix `disko.nix` and run disko again;
nothing is lost yet.

Restore the new keys where `services.openssh.hostKeys`,
`age.identityPaths` and `boot.initrd.network.ssh.hostKeys` read them:

```bash
nix shell nixpkgs#age -c age -d /media/b/bf-newkeys.tar.age | sudo tar -C /mnt -xpf -
sudo chmod 755 /mnt/etc /mnt/etc/ssh /mnt/etc/secrets
sudo chmod 700 /mnt/etc/secrets/initrd
sudo find /mnt/etc -exec stat -c '%U:%G %a %n' {} +
# root:root everywhere; 755 /mnt/etc, /mnt/etc/ssh, /mnt/etc/secrets;
# 700 initrd; 600 the keys; 644 the .pub files

ssh-keygen -lf /mnt/etc/ssh/ssh_host_ed25519_key.pub
nix eval --raw -f /tmp/cfg/lib/ssh-mesh.nix hosts.BrightFalls.hostKey | ssh-keygen -lf -   # same
```

**Stop if the fingerprints differ**: agenix would decrypt nothing.

`/etc` in the tarball becomes `/mnt/etc` with the tarball's mode, and
every non-root program needs `/etc` and `/etc/ssh` readable: hence the
`chmod 755`.

The initrd key is read from `/mnt/etc/secrets/initrd` at install time:
`nixos-install` runs `switch-to-configuration boot` through
`nixos-enter`, a chroot into `/mnt`, and the systemd-boot installer there
appends `boot.initrd.secrets` (here
`/etc/secrets/initrd/ssh_host_ed25519_key`) to the initrd it writes to
the ESP. If the file is missing, it fails with
`failed to create initrd secrets!`. The activation `nixos-enter` runs in
that chroot also runs agenix with `/etc/ssh/ssh_host_ed25519_key`
(`age.identityPaths`), but the install needs none of its secrets; the
first boot is what checks them.

Install, then set matteo's password (root stays locked; matteo
administers through sudo):

```bash
sudo nixos-install --no-root-passwd --flake /tmp/cfg#BrightFalls 2>&1 | tee /tmp/install.log
grep -nE 'agenix|warning|error' /tmp/install.log
sudo nixos-enter --root /mnt -c 'passwd matteo'
```

`nixos-enter` does not fail on activation errors (it runs the
activation with `|| true`), so read the log.

```bash
sudo umount -R /mnt; sudo swapoff -a; sudo vgchange -an brightfalls
sudo cryptsetup close cryptroot; reboot
```

## 6. First boot

- **LUKS**: the boot prompt takes the new passphrase.
- **Remote unlock** (on a later reboot, from another host):
  `ssh -p 2222 root@brightfalls.home.internal`, answer the prompt via
  `systemd-tty-ask-password-agent`. The host key is the **new** initrd
  key: its fingerprint must match `ssh-keygen -lf new-initrd-ed25519.pub`
  (saved with the backups). NEVER type the LUKS passphrase past a
  host-key-changed warning you did not expect. The key lives on the
  unencrypted ESP, so anyone with disk access can copy it.
- **Login**: TTY login, `sudo -k; sudo true`, lock and unlock the desk.
- **agenix**: `sudo ls /run/agenix/` lists every secret in
  `hosts/BrightFalls/secrets.nix`; `journalctl -b | grep -i agenix` shows
  no WARNING.
- **Mounts**: `findmnt / /nix /home /games /tmp`; `swapon --show`.
- **Tailscale**: no auth key is configured, so log in again:
  `sudo tailscale up`, then `tailscale status --self`.
- **Bluetooth**: pair the devices again.
- **comin**: `comin status`; the mode file is new, so `comin-deploy mode`
  prints `manual`. Set it back: `comin-deploy mode boot`.
- **Hibernate**: one hibernate → resume with the session intact.
- **Compression**: `sudo nix shell nixpkgs#compsize -c compsize -x /`.
- **Steam**: Settings → Storage: add `/games/SteamLibrary`, reinstall
  the games.
- **Mesh key**: the home starts empty, so BrightFalls has no `~/.ssh/mesh`.
  Enrol it as in [Bootstrap a host](../ssh-mesh-handbook.md#bootstrap-a-host-first-certificate-or-after-expiry)
  (principal `brightfalls`), then check `ssh nexus true`, and from Nexus
  `ssh brightfalls true` with no host-key warning (each mesh host needs
  the deploy that carries the new `hostKey`).
- **Repositories**: `rsync -aH --numeric-ids --info=progress2 nexus:/diskpool/matteo/brightfalls-2026-12/Repositories/ ~/Repositories/; echo "exit $?"`.
- **Stale EFI entries**: `efibootmgr`; delete leftovers with
  `efibootmgr -b XXXX -B`.
- **Keep offline**: `bf-newkeys.tar.age` and `bf-luks-header.img` (stick
  B, Nexus): they hold the host keys and the keyslots.

## Rollback

| Stage | Rollback |
|---|---|
| Pre-flight, backups, rehearsal | Nothing changed on the NVMe: reboot into the old system |
| Merged, not installed | Don't release the held generation. If it was released, boot the previous systemd-boot entry and run `comin-deploy mode manual` |
| After disko | The old system and data are gone; fix forward. Re-run step 5 from the failing command; to get `/mnt` back without formatting, `sudo cryptsetup open /dev/disk/by-id/nvme-CT4000P310SSD8_25184FF48CDC-part2 cryptroot` (disko's mount reads the shredded `/tmp/luks.password` unless `cryptroot` is already open), then `sudo disko --mode mount --flake /tmp/cfg#BrightFalls`. A commit from before the merge would install the old layout, but its secrets are encrypted to the old host key, which is not backed up: it boots, with no agenix secrets. `~/Repositories` is on Nexus either way |
| First boot broken | Boot stick A, open `cryptroot` and `disko --mode mount` as above, then `nixos-enter --root /mnt`, or re-run `nixos-install` from a fixed commit |

## Space

The subvolumes share the `main` LV's space, so there is nothing to resize
between them. `sudo btrfs filesystem usage /` shows the whole pool.
