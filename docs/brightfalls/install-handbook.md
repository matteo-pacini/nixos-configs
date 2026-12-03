# BrightFalls Install Handbook

Fresh install of BrightFalls: single 4 TB NVMe, one LUKS2 container
(AES-256-XTS, argon2id 4 GB) holding LVM VG `brightfalls` — a swap LV and
one btrfs LV with the subvolumes `/nix`, `/persist`, `/home`, `/games` and
`/tmp`. `/` is a tmpfs; system state that survives a reboot is listed in
`hosts/BrightFalls/impermanence.nix` and kept on `/persist`. One passphrase
unlocks everything; the initrd runs SSH on port 2222 for remote unlock.
Layout: `hosts/BrightFalls/disko.nix`.

Install from the [InstallerISO](../../README.md#installeriso--custom-install-media)
— it ships disko, the private attic cache (token baked in), and the
`ssh nexus` alias.

> The flake refs below fetch from GitHub — push the branch first, or
> substitute a local clone path.

## 1. Before the wipe

No raw `/home` backup exists on Nexus (only Nextcloud-synced data), so
stash anything worth keeping while the old system still boots:

```bash
rsync -a ~/important-stuff/ nexus:/diskpool/pc-backups/brightfalls/
```

On Nexus (once): make sure `matteo` has a password (`passwd`) — the
installer restores over password SSH, allowed from the HOME VLAN only
(`hosts/Nexus/services/openssh.nix`).

## 2. Install (booted from the InstallerISO)

```bash
# Stage the LUKS passphrase (used by luksFormat only, never at boot)
echo -n '<passphrase>' > /tmp/luks.password

# Partition, format, mount — WIPES THE DISK
sudo disko --mode destroy,format,mount \
  --flake github:matteo-pacini/nixos-configs#BrightFalls

# Pre-generate the initrd SSH host key (remote unlock)
sudo mkdir -p /mnt/persist/etc/secrets/initrd
sudo ssh-keygen -t ed25519 -N "" -f /mnt/persist/etc/secrets/initrd/ssh_host_ed25519_key

# Restore the SSH host keys the secrets are encrypted to (root:root, keys
# 0600) into /mnt/persist/etc/ssh/. Without them agenix decrypts nothing,
# and matteo's password comes from agenix (users.mutableUsers = false).

# Install
sudo nixos-install --flake github:matteo-pacini/nixos-configs#BrightFalls

# Restore stashed files (password prompt)
rsync -a nexus:/diskpool/pc-backups/brightfalls/ /mnt/home/matteo/restore/
```

## 3. After first boot

- **Recovery keyslot**: add a second high-entropy passphrase (slot 1),
  stash it offline (password manager / paper) — one keyslot is a single
  point of failure:

  ```bash
  sudo cryptsetup luksAddKey /dev/nvme0n1p2
  sudo cryptsetup luksDump /dev/nvme0n1p2   # confirm 2 keyslots
  ```

- **LUKS header backup** — header corruption kills all 4 TB regardless
  of passphrase. Re-do after any keyslot change:

  ```bash
  sudo cryptsetup luksHeaderBackup /dev/nvme0n1p2 \
    --header-backup-file /root/brightfalls-luks-header.img
  rsync -a /root/brightfalls-luks-header.img nexus:/diskpool/pc-backups/brightfalls/
  ```

- **Pin the initrd unlock host key**: the port-2222 host key lives on
  the unencrypted ESP — anyone with disk access can steal it and
  impersonate the unlock prompt. First `ssh -p 2222` pins the
  fingerprint; NEVER type the LUKS passphrase past a host-key-changed
  warning.
- **Re-key agenix**: the fresh install has a new host key. Put the new
  `/persist/etc/ssh/ssh_host_ed25519_key.pub` into `secrets/secrets.nix`, then
  `cd secrets && agenix --rekey -i <valid identity>` — until then
  `brightfalls/attic-netrc.age` won't decrypt and the attic cache is
  substituter-only for other hosts' pushes.
- **Stale EFI entries**: `efibootmgr` — delete leftovers (e.g. an old
  Windows Boot Manager) with `efibootmgr -b XXXX -B`.
- **Verify**:
  - `lsblk -f` shows `cryptroot` → LVM → swap and btrfs
  - `cryptsetup luksDump /dev/nvme0n1p2` shows LUKS2, `aes-xts-plain64`,
    key 512 bits, `argon2id`
  - hibernate/resume round-trip
  - remote unlock: reboot, `ssh -p 2222 root@brightfalls`, answer the
    prompt via `systemd-tty-ask-password-agent`

## Space

The subvolumes share the `main` LV's space, so there is nothing to resize
between them. `sudo btrfs filesystem usage /nix` shows the whole pool.
