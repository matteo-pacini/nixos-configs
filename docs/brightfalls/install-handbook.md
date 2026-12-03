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

Everything the install restores sits in one folder on Nexus:

| Path under `nexus:/diskpool/matteo/brightfalls-2026-12/` | What |
|---|---|
| `Repositories/` | `~/Repositories` |
| `home/` | `/home/matteo` minus Repositories and rebuildable caches |
| `games/` | `/games` minus the Steam games (re-downloaded) |
| `bf-rootstate.tar.age` | root-only system state and the SSH keys, age-encrypted |
| `bf-luks-header.img` | the new LUKS header, taken after format |

## 1. Before the wipe (old system)

Commands that read `lib/ssh-mesh.nix` run from the repo root.

```bash
# comin must hold new deploys: the new layout's generation does not boot
# on the old disk
comin-deploy mode            # must print: manual

# The secrets are encrypted to the host key in lib/ssh-mesh.nix
# (hosts.BrightFalls.hostKey). Its fingerprint:
nix eval --raw -f lib/ssh-mesh.nix hosts.BrightFalls.hostKey | ssh-keygen -lf -

# The new host and initrd keys, staged root-only in /root/newkeys
# (restored to /persist at install), must give the same host fingerprint:
sudo ssh-keygen -lf /root/newkeys/etc/ssh/ssh_host_ed25519_key.pub
sudo ssh-keygen -lf /root/newkeys/etc/secrets/initrd/ssh_host_ed25519_key.pub   # note it: first remote unlock

# Optional 4K LBA format at install: look for a 4096-byte "Data Size"
sudo nvme id-ns -H /dev/nvme0n1 | grep -E 'LBA Format|Data Size|in use'
```

The staged keys were made with:

```bash
sudo install -d -m 700 /root/newkeys/etc/ssh /root/newkeys/etc/secrets/initrd
sudo ssh-keygen -t ed25519 -N '' -C root@BrightFalls -f /root/newkeys/etc/ssh/ssh_host_ed25519_key
sudo ssh-keygen -t rsa -b 4096 -N '' -C root@BrightFalls -f /root/newkeys/etc/ssh/ssh_host_rsa_key
sudo ssh-keygen -t ed25519 -N '' -C initrd@BrightFalls -f /root/newkeys/etc/secrets/initrd/ssh_host_ed25519_key
```

sshd creates the `mldsa44-ed25519` key at first boot.

## 2. Backups

Close Steam, browsers and agents before the final pass of each rsync.
Each rsync must exit 0; 23 or 24 means files were skipped — read the
errors before going on. Each gate (`-n --checksum --itemize-changes`) must
print nothing.

```bash
D=nexus:/diskpool/matteo/brightfalls-2026-12

# Repositories: already on Nexus, gate only
rsync -aHn --checksum --itemize-changes ~/Repositories/ $D/Repositories/

# Home, minus Repositories and rebuildable caches
cat > ~/brightfalls-home-excludes.txt <<'EOF'
/Repositories/
/.cache/
/.cargo/registry/
/.cargo/git/
/.npm/
/go/pkg/
/.gradle/
/.nuget/
/.ccache/
/.local/share/NuGet/
/.local/share/containers/
/.local/share/OutbreakRecomp-build/
/.local/share/baloo/
/.local/share/Steam/steamapps/common/
/.local/share/Steam/steamapps/shadercache/
/.local/share/Steam/steamapps/downloading/
/.local/share/Steam/steamapps/temp/
/.local/state/desk-nest/
/.debug/
/steam-*.log
/.zcompdump*
EOF
rsync -aHAX --numeric-ids --info=progress2 --exclude-from=$HOME/brightfalls-home-excludes.txt \
  /home/matteo/ $D/home/ ; echo "exit $?"
rsync -aHAXn --numeric-ids --checksum --itemize-changes \
  --exclude-from=$HOME/brightfalls-home-excludes.txt /home/matteo/ $D/home/

# Games: non-Steam games and Steam's compatdata (saves, prefixes)
rsync -aHAX --numeric-ids --info=progress2 \
  --exclude=/lost+found/ --exclude=/.Trash-1000/ \
  --exclude=/SteamLibrary/steamapps/common/ --exclude=/SteamLibrary/steamapps/shadercache/ \
  --exclude=/SteamLibrary/steamapps/downloading/ --exclude=/SteamLibrary/steamapps/temp/ \
  /games/ $D/games/ ; echo "exit $?"
# gate: the same command with -n --checksum --itemize-changes
```

Home keeps `~/.local/share/Steam/steamapps/compatdata` on purpose: the
prefixes of non-Steam shortcuts hold their saves.

## 3. Root-state tarball

The system state impermanence keeps, the old and the new SSH keys
(`/root` holds `/root/newkeys`), and the old `/etc/shadow` and friends
for a rollback to the old layout. One `age` passphrase; it is typed again
on the ISO.

```bash
sudo -v
sudo tar --xattrs --acls --numeric-owner --exclude=/var/lib/systemd/coredump -cpf - \
  /etc/machine-id /etc/ssh/ssh_host_* /etc/secrets/initrd \
  /etc/NetworkManager/system-connections /etc/mullvad-vpn /etc/lact \
  /etc/credstore /etc/credstore.encrypted \
  /etc/shadow /etc/passwd /etc/group /etc/subuid /etc/subgid \
  /var/lib/nixos /var/lib/systemd /var/lib/bluetooth /var/lib/tailscale /var/lib/NetworkManager \
  /var/lib/cups /var/lib/libvirt /var/lib/fwupd /var/lib/comin /var/lib/comin-deploy \
  /var/lib/colord /var/lib/upower /var/lib/private /var/lib/AccountsService /var/cache/mullvad-vpn \
  /root /var/log/journal \
| nix shell nixpkgs#age -c age -p -o ~/bf-rootstate.tar.age
nix shell nixpkgs#age -c age -d ~/bf-rootstate.tar.age | tar -tvf - \
  | grep -E 'root/newkeys/.*_key$|etc/ssh/ssh_host_ed25519_key$|var/lib/nixos/uid-map|etc/machine-id'
scp ~/bf-rootstate.tar.age nexus:/diskpool/matteo/brightfalls-2026-12/
```

tar reports paths that do not exist and archives the rest. Members are
stored without the leading `/`.

USB stick B (not the ISO stick) carries what the ISO needs to reach
Nexus without this machine: the tarball, the mesh key (Nexus accepts
BrightFalls only with it), a pinned `known_hosts` for Nexus
(`hosts.Nexus.hostKey` in `lib/ssh-mesh.nix`), and a bundle of this repo.
`~/.ssh/mesh*` rotates about weekly, so copy it on the day of the wipe:

```bash
M=/run/media/matteo/<stickB>
install -d -m 700 $M/bf $M/bf/ssh
cp ~/bf-rootstate.tar.age $M/bf/
cp ~/.ssh/{mesh,mesh.pub,mesh-cert.pub} $M/bf/ssh/
K=$(nix eval --raw -f lib/ssh-mesh.nix hosts.Nexus.hostKey)
printf '%s\n' "[nexus.home.internal]:1788 $K" "[192.168.10.14]:1788 $K" > $M/bf/ssh/known_hosts
git bundle create $M/bf/nixos-configs.bundle --all
sync
```

## 4. InstallerISO and rehearsal

Build it on the old system (`hosts/InstallerISO/default.nix`: the attic
token is baked in, so the build is impure and the ISO stays private):

```bash
sudo ATTIC_NETRC_FILE=/run/agenix/brightfalls/attic-netrc \
  nix build --impure .#nixosConfigurations.InstallerISO.config.system.build.isoImage
command ls -l /dev/disk/by-id/ | grep usb      # stick A; make sure it is not the NVMe
sudo dd if=result/iso/nixos-*.iso of=/dev/disk/by-id/usb-<stickA> bs=4M status=progress conv=fsync oflag=direct
```

Rehearse before the wipe; this writes nothing to the NVMe. Power off
fully (no hibernation image pending), unplug the eGPU, boot stick A:

```bash
nmcli -t dev status; getent hosts nexus.home.internal   # else use 192.168.10.14
sudo mkdir -p /media/b && sudo mount /dev/disk/by-id/usb-<stickB>-part1 /media/b
sudo install -d -m 700 /root/.ssh
sudo install -m 600 /media/b/bf/ssh/mesh /root/.ssh/mesh
sudo install -m 644 /media/b/bf/ssh/mesh-cert.pub /media/b/bf/ssh/known_hosts /root/.ssh/
sudo ssh -i /root/.ssh/mesh -o StrictHostKeyChecking=yes nexus 'ls /diskpool/matteo/brightfalls-2026-12'
nix shell nixpkgs#age -c age -d /media/b/bf/bf-rootstate.tar.age | tar -tf - | head
git clone https://github.com/matteo-pacini/nixos-configs /tmp/cfg   # or the bundle on stick B
cd /tmp/cfg && git checkout <commit to install>
nix build --dry-run .#nixosConfigurations.BrightFalls.config.system.build.toplevel 2>&1 \
  | grep -E 'will be (built|fetched)'                                   # only "fetched"
sudo cryptsetup open --readonly /dev/disk/by-id/nvme-CT4000P310SSD8_25184FF48CDC-part2 oldroot \
  && sudo cryptsetup close oldroot
sudo disko --dry-run --mode destroy,format,mount --flake /tmp/cfg#BrightFalls
```

Wipe only after every line works.

## 5. Merge and hold

Merge the impermanence change into `master` right before the wipe and
wait for CI to move `deploy` ([auto-deploy](../auto-deploy-handbook.md)):
its closure is then in attic, so the install only downloads. comin on
the old system builds and holds that generation — **do not release it**
(`comin-deploy boot|switch`, or Switch now / Schedule for next boot in
the herdr Deploy panel): it does not boot on the old disk. Install from
that `deploy` commit. Its `hosts.BrightFalls.hostKey` must be the staged
key's (step 1).

## 6. Wipe and install (booted from stick A)

Continue from the rehearsal: network up, stick B at `/media/b`, root's
mesh key installed, `/tmp/cfg` on the `deploy` commit.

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
sudo cryptsetup luksHeaderBackup $L --header-backup-file /media/b/bf/bf-luks-header.img
sudo shred -u /tmp/luks.password
```

If the luksDump values differ, fix `disko.nix` and run disko again;
nothing is lost yet.

Seed `/mnt/persist` from the tarball. Extract to a root-only staging
directory, then copy only what impermanence binds: the loop's list is
`environment.persistence."/persist".directories` minus the coredump
directory. The new keys go where `services.openssh.hostKeys`,
`age.identityPaths` and `boot.initrd.network.ssh.hostKeys` read them.

```bash
P=/mnt/persist; S=$P/.restore; K=$S/root/newkeys
sudo install -d -m 700 $S
nix shell nixpkgs#age -c age -d /media/b/bf/bf-rootstate.tar.age \
  | sudo tar -xpf - --xattrs --acls --numeric-owner -C $S

sudo install -d -m 755 $P/etc/ssh; sudo install -d -m 700 $P/etc/secrets/initrd
sudo cp -a $K/etc/ssh/ssh_host_* $P/etc/ssh/
sudo cp -a $K/etc/secrets/initrd/ssh_host_ed25519_key{,.pub} $P/etc/secrets/initrd/
sudo chown root:root $P/etc/ssh/* $P/etc/secrets/initrd/*
sudo chmod 600 $P/etc/ssh/*_key $P/etc/secrets/initrd/ssh_host_ed25519_key
sudo chmod 644 $P/etc/ssh/*.pub $P/etc/secrets/initrd/*.pub
stat -c '%U:%G %a %n' $P/etc/ssh/* $P/etc/secrets/initrd/*     # root:root 600 / 644
ssh-keygen -lf $P/etc/ssh/ssh_host_ed25519_key.pub
nix eval --raw -f /tmp/cfg/lib/ssh-mesh.nix hosts.BrightFalls.hostKey | ssh-keygen -lf -   # same

for d in var/lib/nixos var/log etc/NetworkManager/system-connections var/lib/NetworkManager \
         var/lib/tailscale var/lib/bluetooth etc/mullvad-vpn etc/lact var/lib/comin var/lib/comin-deploy \
         var/lib/fwupd var/lib/libvirt var/lib/systemd/timers; do
  [ -e "$S/$d" ] && sudo install -d "$P/$(dirname $d)" && sudo cp -a "$S/$d" "$P/$(dirname $d)/"
done
sudo cp -a $S/etc/machine-id $P/etc/machine-id
echo manual | sudo tee $P/var/lib/comin-deploy/mode
```

The fingerprint check is the guard that matters: if the restored host key
is not the one the commit's secrets are encrypted to, agenix decrypts
nothing — including matteo's password (`users.mutableUsers = false`).

Install, then restore `/home` before the first boot:

```bash
# root stays locked; matteo administers through sudo
sudo nixos-install --flake /tmp/cfg#BrightFalls --no-root-passwd 2>&1 | tee /tmp/install.log
grep -nE 'agenix|warning|error|password' /tmp/install.log

D=nexus:/diskpool/matteo/brightfalls-2026-12
sudo rsync -aHAX --numeric-ids --info=progress2 -e 'ssh -i /root/.ssh/mesh' \
  $D/home/ /mnt/home/matteo/ ; echo "exit $?"
sudo rsync -aH --numeric-ids --info=progress2 -e 'ssh -i /root/.ssh/mesh' \
  $D/Repositories/ /mnt/home/matteo/Repositories/ ; echo "exit $?"
sudo chown 1000:100 /mnt/home/matteo; sudo chmod 700 /mnt/home/matteo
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

## 7. First boot

- **LUKS**: the Plymouth prompt takes the new passphrase.
- **Remote unlock** (on a later reboot, from another host):
  `ssh -p 2222 root@brightfalls.home.internal`, answer the prompt via
  `systemd-tty-ask-password-agent`. The host key is the **new** initrd
  key: its fingerprint is the one noted in step 1. NEVER type the LUKS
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
  no host-key warning (every mesh host needs the deploy that carries the
  new `hostKey`).
- **Tailscale**: `tailscale status --self` shows the same node and IP as
  before.
- **Network and Bluetooth**: `nmcli con show` lists the old profiles;
  `bluetoothctl devices Paired`.
- **Mullvad**: `mullvad account get` shows the same device.
- **comin**: `comin status`; `comin-deploy mode` prints `manual`.
- **Linger**: `loginctl show-user matteo -p Linger` prints `Linger=yes`.
- **machine-id**: `cat /etc/machine-id` is the old one;
  `journalctl --list-boots | head` shows old boots.
- **Hibernate**: one hibernate → resume with the session intact, and one
  hibernate → boot with `noresume` appended at systemd-boot (`e`).
- **Compression**: `sudo nix shell nixpkgs#compsize -c compsize -x /nix`.
- **Journal**: `journalctl -b -p warning | grep -iE 'persist|mount|impermanence|agenix|tmpfiles'`.
- **Steam**: Settings → Storage: remove the stale old library entry, add
  `/games/SteamLibrary`, reinstall the games. Then restore the rest:
  `rsync -aHAX nexus:/diskpool/matteo/brightfalls-2026-12/games/ /games/`.
- **LUKS header**: copy the backup off stick B to offline storage:
  `scp /media/b/bf/bf-luks-header.img nexus:/diskpool/matteo/brightfalls-2026-12/`.
- **Stale EFI entries**: `efibootmgr` — delete leftovers with
  `efibootmgr -b XXXX -B`.
- **Clean up** once stable: `sudo rm -rf /persist/.restore`; wipe stick
  B's mesh key. Keep the tarball and the header backup offline: they hold
  the old keys and the keyslots.

## Rollback

| Stage | Rollback |
|---|---|
| Merged, not installed | Don't release the held generation. If it was released, boot the previous systemd-boot entry and run `comin-deploy mode manual` |
| Rehearsal | Reboot |
| After disko | The old data is gone. Reinstall the old layout from the last `deploy` commit before the merge (its closure is in attic): disko, untar the tarball into `/mnt` (the old layout keeps `/etc/shadow` there), `chown root:root` the restored host keys, `nixos-install --no-root-passwd`, restore home and games. The old commit expects the **old** host key, which is the tarball's `etc/ssh` |
| During the install | `sudo disko --mode mount --flake /tmp/cfg#BrightFalls` mounts without formatting; fix and re-run from the seed step |
| First boot broken | Boot stick A, `disko --mode mount`, then `nixos-enter --root /mnt` or re-run `nixos-install` from a fixed commit |

## Space

The subvolumes share the `main` LV's space, so there is nothing to resize
between them. `sudo btrfs filesystem usage /nix` shows the whole pool.
