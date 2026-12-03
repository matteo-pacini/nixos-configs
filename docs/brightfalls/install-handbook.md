# BrightFalls Install Handbook

Fresh install of BrightFalls: single 4 TB NVMe, one LUKS2 container
(AES-256-XTS, argon2id 4 GB) holding LVM VG `brightfalls` — a swap LV and
one btrfs LV with the subvolumes `/nix`, `/persist`, `/home`, `/games` and
`/tmp`. `/` is a tmpfs; system state that survives a reboot is listed in
`hosts/BrightFalls/impermanence.nix` and kept on `/persist` (see
[Impermanence](README.md#impermanence)). One passphrase unlocks
everything; the initrd runs SSH on port 2222 for remote unlock.
Layout: `hosts/BrightFalls/disko.nix`.

Install from the [InstallerISO](../../README.md#installeriso--custom-install-media)
— it ships disko, the private attic cache (token baked in), and the
`ssh nexus` alias. It has no `age` and no copy of the flake.

Everything the install restores sits in one folder on Nexus, overwritten
at each reinstall:

| Path under `nexus:/diskpool/matteo/brightfalls-reinstall/` | What |
|---|---|
| `Repositories/` | `~/Repositories` |
| `bf-seed.tar.age` | the seed file: the SSH keys and the root-only state carried over, age-encrypted |
| `bf-luks-header.img` | the new LUKS header, taken after format |

## 1. Before the wipe (running system)

Commands that read `lib/ssh-mesh.nix` run from the repo root.

Install from the commit comin deploys, the `deploy` branch
([auto-deploy](../auto-deploy-handbook.md)): its closure is in attic, so
the install only downloads. Put comin in `manual` first and do not release
a held generation (`comin-deploy boot|switch`, or Switch now / Schedule
for next boot in the herdr Deploy panel), so the system you back up runs
the commit you install: the `deploy` head when the system runs it,
otherwise the commit the system runs (`comin status`).

```bash
comin-deploy mode            # note it: set back after the install (step 6)
comin-deploy mode manual
comin-deploy mode            # must print: manual

# The secrets are encrypted to the host key in lib/ssh-mesh.nix
# (hosts.BrightFalls.hostKey). Its fingerprint:
nix eval --raw -f lib/ssh-mesh.nix hosts.BrightFalls.hostKey | ssh-keygen -lf -

# The host and initrd keys on /persist (carried in the seed file, step 3);
# the host key must give the same fingerprint:
sudo ssh-keygen -lf /persist/etc/ssh/ssh_host_ed25519_key.pub
sudo ssh-keygen -lf /persist/etc/secrets/initrd/ssh_host_ed25519_key.pub   # note it: first remote unlock

# Optional 4K LBA format at install: look for a 4096-byte "Data Size"
sudo nvme id-ns -H /dev/nvme0n1 | grep -E 'LBA Format|Data Size|in use'
```

## 2. Backups

Close Steam, browsers and agents before the final pass of each rsync.
Each rsync must exit 0; 23 or 24 means files were skipped — read the
errors before going on. Each gate (`-n --checksum --itemize-changes`) must
print nothing.

```bash
D=nexus:/diskpool/matteo/brightfalls-reinstall

# Repositories: final pass over the earlier copy, then the gate
rsync -aH --numeric-ids --delete --info=progress2 ~/Repositories/ $D/Repositories/ ; echo "exit $?"
rsync -aHn --checksum --itemize-changes ~/Repositories/ $D/Repositories/
```

Nothing else in `/home` or on `/games` is kept: the new home starts
empty, and the Steam games are re-downloaded.

## 3. Seed file

What the new system starts with on `/persist`: the host keys (all three
in `services.openssh.hostKeys`, so clients that pinned any of them see
the same host) and the initrd key, the systemd-creds host key (libvirt's
secrets key is sealed to it and the TPM; impermanence leaves a dangling
link if it is missing), and the state of Tailscale, Mullvad, Bluetooth
and LACT, so the node, the device, the pairings and the fan curve stay
as they are. `persist/` extracts into `/mnt/persist`. Everything else
starts fresh: machine-id, `/var/lib/nixos`, the users (declared),
NetworkManager, libvirt, comin, the journal, `/root`. One `age`
passphrase; it is typed again on the ISO.

Make it right before the wipe: Tailscale renews its node key and Mullvad
rotates its WireGuard key while they run, and an older seed carries the
stale key. The rehearsal (step 4) uses it too; if the current system
(the one the seed came from) boots again after the rehearsal, make it
again before booting the ISO for the wipe. `S` is where the running
system keeps that state.

```bash
sudo -v
R=$(sudo mktemp -d /root/seed.XXXXXX)      # root-only staging
S=/persist
sudo install -d -m 755 $R/persist/etc/ssh $R/persist/var/lib/systemd
sudo install -d -m 700 $R/persist/etc/secrets $R/persist/etc/secrets/initrd
sudo cp -a $S/etc/ssh/ssh_host_{rsa,ed25519,mldsa44_ed25519}_key{,.pub} $R/persist/etc/ssh/
sudo cp -a $S/etc/secrets/initrd/ssh_host_ed25519_key{,.pub} $R/persist/etc/secrets/initrd/
sudo cp -a $S/var/lib/systemd/credential.secret $R/persist/var/lib/systemd/

# Stopped so their state is not written mid-copy
sudo systemctl stop tailscaled.service mullvad-daemon.service
sudo cp -a $S/var/lib/tailscale $S/var/lib/bluetooth $R/persist/var/lib/
sudo cp -a $S/etc/mullvad-vpn $S/etc/lact $R/persist/etc/
sudo systemctl start tailscaled.service mullvad-daemon.service

sudo tar --numeric-owner -C $R -cpf - persist \
| nix shell nixpkgs#age -c age -p -o ~/bf-seed.tar.age
nix shell nixpkgs#age -c age -d ~/bf-seed.tar.age | tar -tvf -
# All 0/0. persist/etc/ssh/ssh_host_{rsa,ed25519,mldsa44_ed25519}_key (600)
# and .pub (644), persist/etc/secrets/initrd/ssh_host_ed25519_key{,.pub},
# persist/var/lib/systemd/credential.secret, persist/var/lib/tailscale/…,
# persist/var/lib/bluetooth/…, persist/etc/mullvad-vpn/…, persist/etc/lact/…
scp ~/bf-seed.tar.age nexus:/diskpool/matteo/brightfalls-reinstall/
sudo find $R -type f -exec shred -u {} +; sudo rm -rf $R
```

After the wipe the seed file holds the only copy of the host key, so
keep a second copy off Nexus too; where is your choice (another machine,
or offline storage).
The ISO fetches everything from Nexus with matteo's password: Nexus
allows it for matteo from 192.168.10.0/24
(`hosts/Nexus/services/openssh.nix`).

## 4. InstallerISO and rehearsal

Build it on the running system (`hosts/InstallerISO/default.nix`: the attic
token is baked in, so the build is impure and the ISO stays private):

```bash
sudo ATTIC_NETRC_FILE=/run/agenix/brightfalls/attic-netrc \
  nix build --impure .#nixosConfigurations.InstallerISO.config.system.build.isoImage
command ls -l /dev/disk/by-id/ | grep usb      # the USB stick; make sure it is not the NVMe
sudo dd if=result/iso/nixos-*.iso of=/dev/disk/by-id/usb-<stick> bs=4M status=progress conv=fsync oflag=direct
```

Rehearse before the wipe; this writes nothing to the NVMe. Power off
fully (no hibernation image pending), unplug the eGPU, boot the ISO stick:

```bash
nmcli -t dev status; getent hosts nexus.home.internal   # else use 192.168.10.14
scp nexus:/diskpool/matteo/brightfalls-reinstall/bf-seed.tar.age /tmp/   # the ISO's /tmp is RAM
ssh nexus 'ls /diskpool/matteo/brightfalls-reinstall'   # matteo's Nexus password; needs a 192.168.10.x address
nix shell nixpkgs#age -c age -d /tmp/bf-seed.tar.age | tar -tf -
git clone https://github.com/matteo-pacini/nixos-configs /tmp/cfg
cd /tmp/cfg && git checkout "<commit to install>"                      # step 1
nix build --dry-run .#nixosConfigurations.BrightFalls.config.system.build.toplevel 2>&1 \
  | grep -E 'will be (built|fetched)'                                   # only "fetched"
sudo cryptsetup open --readonly /dev/disk/by-id/nvme-CT4000P310SSD8_25184FF48CDC-part2 oldroot \
  && sudo cryptsetup close oldroot
sudo disko --dry-run --mode destroy,format,mount --flake /tmp/cfg#BrightFalls
```

Wipe only after every line works.

## 5. Wipe and install (booted from the ISO stick)

Continue from the rehearsal: network up, the seed file in `/tmp`, `/tmp/cfg`
on the commit to install.

```bash
# Optional, DESTROYS THE DISK: 4K LBA format. The P310 lists format 1 as
# 4096 bytes (step 1's nvme id-ns check).
sudo nvme format /dev/nvme0n1 --lbaf=1

# The LUKS passphrase, used by luksFormat only (no trailing newline).
# Pick the final one now (7+ diceware words): on flash an old keyslot can
# survive a passphrase change.
( umask 077; read -rsp 'New LUKS passphrase: ' p; echo; read -rsp 'Again: ' q; echo
  [ "$p" = "$q" ] && printf '%s' "$p" > /tmp/luks.password || echo MISMATCH; unset p q )

# Partition, format, mount — WIPES THE DISK; answer disko's prompt with
# `yes` (never pass --yes-wipe-all-disks)
sudo disko --mode destroy,format,mount --flake /tmp/cfg#BrightFalls

L=/dev/disk/by-id/nvme-CT4000P310SSD8_25184FF48CDC-part2
sudo cryptsetup luksDump $L | grep -E 'Version|Cipher|cipher key|Sector size|PBKDF|Memory|Time cost|Threads'
# Version: 2, aes-xts-plain64, 512 bits, Sector size: 4096, argon2id,
# Memory: 4194304, Time cost: 4, Threads: 4
sudo swapon --show; sudo btrfs subvolume list /mnt/nix   # @nix @persist @home @games @tmp

# Header backup: holds the keyslots and opens with this passphrase
# forever. Keep it offline; re-take it after any passphrase change.
sudo cryptsetup luksHeaderBackup $L --header-backup-file /tmp/bf-luks-header.img
scp /tmp/bf-luks-header.img nexus:/diskpool/matteo/brightfalls-reinstall/
sudo shred -u /tmp/luks.password
```

If the luksDump values differ, fix `disko.nix` and run disko again;
nothing is lost yet.

Seed `/mnt/persist`: extract the seed file's `persist/` into it. As root
with `-p --numeric-owner`, tar keeps the modes and the 0/0 owners. The
keys land where `services.openssh.hostKeys`, `age.identityPaths` and
`boot.initrd.network.ssh.hostKeys` read them, the rest where
impermanence binds it.

```bash
P=/mnt/persist; I=$P/etc/secrets/initrd/ssh_host_ed25519_key
nix shell nixpkgs#age -c age -d /tmp/bf-seed.tar.age \
  | sudo tar -xpf - --numeric-owner -C $P --strip-components=1 persist

sudo chown root:root $P/etc/ssh/* $I $I.pub
sudo chmod 600 $P/etc/ssh/*_key $I
sudo chmod 644 $P/etc/ssh/*.pub $I.pub
sudo stat -c '%U:%G %a %n' $P/etc/ssh/* $I $I.pub     # root:root 600 / 644
ssh-keygen -lf $P/etc/ssh/ssh_host_ed25519_key.pub
nix eval --raw -f /tmp/cfg/lib/ssh-mesh.nix hosts.BrightFalls.hostKey | ssh-keygen -lf -   # same
```

The fingerprint check is the guard that matters: if the restored host key
is not the one the commit's secrets are encrypted to, agenix decrypts
nothing — including matteo's password (`users.mutableUsers = false`).

Install:

```bash
# root stays locked; matteo administers through sudo
sudo nixos-install --flake /tmp/cfg#BrightFalls --no-root-passwd 2>&1 | tee /tmp/install.log
grep -nE 'agenix|warning|error|password' /tmp/install.log
```

`nixos-install` does not fail on activation errors (`nixos-enter` runs
the activation with `|| true`), so read the log. Then check, in the
installed system, that agenix decrypted the password and the users step
wrote it — **before rebooting**:

```bash
sudo nixos-enter --root /mnt -c '
  ls -l /run/agenix/brightfalls/matteo-password
  awk -F: '\''$1=="matteo"{print substr($2,1,3)}'\'' /etc/shadow   # $y$, not ! or empty
  getent passwd matteo                                            # uid 1000
  ls -l /persist/etc/ssh /persist/etc/secrets/initrd
  grep -o "resume=[^ ]*" /boot/loader/entries/*.conf | head -1    # /dev/brightfalls/swap
'
```

If the password file is missing or the hash is not there, stop: the
system would boot with matteo locked out and root locked. Fix the keys or
the commit, then re-run `nixos-install`.

```bash
sudo umount -R /mnt; sudo swapoff -a; sudo vgchange -an brightfalls
sudo cryptsetup close cryptroot; reboot
```

## 6. First boot

- **LUKS**: the Plymouth prompt takes the new passphrase.
- **Remote unlock** (on a later reboot, from another host):
  `ssh -p 2222 root@brightfalls.home.internal`, answer the prompt via
  `systemd-tty-ask-password-agent`. The host key is the initrd key from
  the seed: its fingerprint is the one noted in step 1, and ssh shows no
  host-key-changed warning. NEVER type the LUKS
  passphrase past a host-key-changed warning you did not expect. The key
  lives on the unencrypted ESP, so anyone with disk access can copy it.
- **Login**: TTY login, `sudo -k; sudo true`, lock and unlock the desk.
- **agenix**: `ls /run/agenix/` lists every secret in
  `hosts/BrightFalls/secrets.nix`; `journalctl -b | grep -i agenix` shows
  no WARNING; `stat -c '%U:%G %a %n' /persist/etc/ssh/* /persist/etc/secrets/initrd/*`
  gives root:root 600 / 644.
- **Mounts**: `findmnt / /nix /persist /home /games /tmp`; `df -h /` well
  under 4G.
- **Mesh**: `ssh nexus true`, and from Nexus `ssh brightfalls true` with
  no host-key warning (the host key is the one from the seed).
- **Tailscale**: `tailscale status --self` shows `brightfalls-ts` with the
  IP it had before.
- **Network**: no old profiles are carried; `nmcli con show` lists the
  wired connection NetworkManager made on its own.
- **Bluetooth**: `bluetoothctl devices Paired` lists the old pairings.
- **Mullvad**: `mullvad account get` shows the same device.
- **LACT**: the GUI shows the old fan curve, and the fan follows it.
- **comin**: `comin status`; `comin-deploy mode` prints `manual` (no mode
  file means `manual`); set the mode noted in step 1 back with
  `comin-deploy mode <mode>`.
- **Linger**: `loginctl show-user matteo -p Linger` prints `Linger=yes`.
- **libvirt**: `systemctl status virt-secret-init-encryption libvirtd`; then
  `sudo virsh -c qemu:///system list --all` connects.
- **machine-id**: a new one; after a reboot, `journalctl --list-boots`
  still lists the earlier boots under it.
- **Hibernate**: one hibernate → resume with the session intact, and one
  hibernate → boot with `noresume` appended at systemd-boot (`e`).
- **Compression**: `sudo nix shell nixpkgs#compsize -c compsize -x /nix`.
- **Journal**: `journalctl -b -p warning | grep -iE 'persist|mount|impermanence|agenix|tmpfiles'`.
- **Steam**: Settings → Storage: remove the stale old library entry, add
  `/games/SteamLibrary`, reinstall the games.
- **Mesh key**: the home starts empty, so BrightFalls has no `~/.ssh/mesh`.
  Enrol it as in [Bootstrap a host](../ssh-mesh-handbook.md#bootstrap-a-host-first-certificate-or-after-expiry)
  (principal `brightfalls`), then check `ssh nexus true`.
- **Repositories**: `rsync -aH --numeric-ids --info=progress2 nexus:/diskpool/matteo/brightfalls-reinstall/Repositories/ ~/Repositories/; echo "exit $?"`.
- **LUKS header**: the backup is on Nexus; keep a copy offline too.
- **Stale EFI entries**: `efibootmgr` — delete leftovers with
  `efibootmgr -b XXXX -B`.
- **Offline copies**: keep the seed file and the header backup offline:
  they hold the host keys and the keyslots.

## Rollback

| Stage | Rollback |
|---|---|
| Before the wipe | Nothing changed: set the comin mode noted in step 1 back |
| Rehearsal | Reboot |
| After disko | The old data is gone. Reinstall from step 5 with the same seed file (same keys) from the previous `deploy` commit (its closure is in attic), then restore Repositories |
| During the install | `sudo disko --mode mount --flake /tmp/cfg#BrightFalls` mounts without formatting; fix and re-run from the seed step |
| First boot broken | Boot the ISO stick, `disko --mode mount`, then `nixos-enter --root /mnt` or re-run `nixos-install` from a fixed commit |

## Space

The subvolumes share the `main` LV's space, so there is nothing to resize
between them. `sudo btrfs filesystem usage /nix` shows the whole pool.

## Migrating from the ext4 layout (one-off)

From the earlier install (LUKS > LVM with ext4, state on `/`, no
`/persist`), the procedure above changes in these places.

- **Keys**: the host and initrd keys are rotated. The new ones are staged
  root-only in `/root/newkeys`, and the secrets are encrypted to them: in
  step 1, check `/root/newkeys/etc/ssh/ssh_host_ed25519_key.pub` against
  `hosts.BrightFalls.hostKey` and note the fingerprint of
  `/root/newkeys/etc/secrets/initrd/ssh_host_ed25519_key.pub`. sshd
  creates the `mldsa44-ed25519` key at first boot. They were made with:

  ```bash
  sudo install -d -m 700 /root/newkeys/etc/ssh /root/newkeys/etc/secrets/initrd
  sudo ssh-keygen -t ed25519 -N '' -C root@BrightFalls -f /root/newkeys/etc/ssh/ssh_host_ed25519_key
  sudo ssh-keygen -t rsa -b 4096 -N '' -C root@BrightFalls -f /root/newkeys/etc/ssh/ssh_host_rsa_key
  sudo ssh-keygen -t ed25519 -N '' -C initrd@BrightFalls -f /root/newkeys/etc/secrets/initrd/ssh_host_ed25519_key
  ```

- **comin**: `deploy` commits with the tmpfs layout do not boot on the old
  disk. Keep the mode `manual` and never release the held generation
  (`comin-deploy boot|switch`, or Switch now / Schedule for next boot in
  the herdr Deploy panel). Install from the `deploy` head.
- **Seed file**: step 3 runs with `S=` (empty: the state is on `/`), these
  lines in place of its two key `cp` lines, and `persist old` as tar's
  members. `old/` carries the current host key, for the rollback only.

  ```bash
  N=/root/newkeys
  sudo install -d -m 755 $R/old/etc/ssh
  sudo cp -a $N/etc/ssh/ssh_host_{ed25519,rsa}_key{,.pub} $R/persist/etc/ssh/
  sudo cp -a $N/etc/secrets/initrd/ssh_host_ed25519_key{,.pub} $R/persist/etc/secrets/initrd/
  sudo cp -a /etc/ssh/ssh_host_ed25519_key{,.pub} $R/old/etc/ssh/
  ```

- **Rollback after disko**: reinstall the ext4 layout from the last
  `deploy` commit before the impermanence layout (its closure is in
  attic): its disko, then the seed file's `old/` into `/mnt`
  (`… | sudo tar -xpf - --numeric-owner -C /mnt --strip-components=1 old`)
  gives `/mnt/etc/ssh/ssh_host_ed25519_key{,.pub}` (root:root 600 / 644):
  that commit's agenix reads `/etc/ssh` and its secrets are encrypted to
  this key. Its initrd reads its key from `/etc/secrets/initrd`, so make
  one: `sudo install -d -m 700 /mnt/etc/secrets/initrd`,
  `sudo ssh-keygen -t ed25519 -N '' -f /mnt/etc/secrets/initrd/ssh_host_ed25519_key`.
  `nixos-install --no-root-passwd`; that commit has mutable users, so set
  matteo's password with `sudo nixos-enter --root /mnt -c 'passwd matteo'`
  before rebooting. Restore Repositories.
- **First boot**: the host and initrd keys are the rotated ones, so a
  host-key-changed warning is expected once, for remote unlock and for
  the mesh: check the fingerprint against the one noted in step 1. Every
  mesh host needs the deploy that carries the new `hostKey`.
