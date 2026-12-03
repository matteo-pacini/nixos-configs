# BrightFalls

Documentation for the BrightFalls host.

## Documents

- [Install Handbook](install-handbook.md)

## Impermanence

`/` is a 4 GB tmpfs, emptied at every boot. Everything else is on the
btrfs pool (`hosts/BrightFalls/disko.nix`) and persists: `/nix`, `/home`
(all of it, with no list), `/games`, `/tmp` (`boot.tmp.cleanOnBoot`
empties it at boot) and `/persist`.

System state that must survive a reboot lives in `/persist` and is
listed in `hosts/BrightFalls/impermanence.nix`
(`environment.persistence."/persist"`, from
[impermanence](https://github.com/nix-community/impermanence)), which
mounts or links each listed path from `/persist` to its usual place. Some state
is read from `/persist` directly instead: the SSH host keys
(`services.openssh.hostKeys`, `/persist/etc/ssh/`), which are also the
agenix identity (`age.identityPaths`), and the initrd SSH key
(`boot.initrd.network.ssh.hostKeys`, `/persist/etc/secrets/initrd/`).
Users and matteo's password come from the configuration
(`users.mutableUsers = false`, the password from agenix), so `/etc/shadow`
is rebuilt at every activation and `passwd` does not last a reboot.

To keep a new path, add it to `directories` (or `files`) in
`impermanence.nix`, with `user`, `group` and `mode` when it is not
root-owned 0755. impermanence creates an empty `/persist/<path>` and does
not copy what is already at the path: copy it into `/persist/<path>`
before the switch that adds the entry.

To see what the next reboot would lose, list the files on the tmpfs.
`-xdev` stays on `/`, so the persisted bind mounts and the pool's
subvolumes are skipped:

```bash
sudo find / -xdev -type f | sort
```

Expect the generated `/etc` files (`passwd`, `shadow`, `group` and the
like) and caches; anything else is state to persist or to declare.
