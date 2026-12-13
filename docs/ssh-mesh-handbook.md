# SSH mesh handbook

Host-to-host SSH is authorized by an OpenSSH **user certificate authority**, not by per-host `authorized_keys`. The access matrix, addresses and host keys live in `lib/ssh-mesh.nix`.

## How it works

- Each host has one client key, `~/.ssh/mesh` (ECDSA P-384), and a certificate, `~/.ssh/mesh-cert.pub`. ssh loads the certificate automatically next to the key. The signer certifies only the key types in `userKeyTypes` (`lib/ssh-mesh.nix`) and checks each key's size.
- The certificate's **key ID** is the source host (`worklaptop`). Its **principals** are the destinations that host may reach, plus `renew`.
- Each destination's sshd trusts the mesh CA (`TrustedUserCAKeys`), and also the retired CA only while a [CA rotation](#rotating-the-ca) is in progress. It accepts only its own principal for `matteo` (`/etc/ssh/authorized_principals.d/matteo`).
- BrightFalls' initrd sshd (LUKS unlock, port 2222) trusts the same CAs and KRL and accepts the `brightfalls` principal for `root` (`modules/nixos/ssh-mesh.nix`, for any NixOS destination with `boot.initrd.network.ssh`). So every host allowed to reach BrightFalls can unlock it: `ssh brightfalls-stage1` (LAN) or `ssh brightfalls-ts-stage1` (through Nexus), blocks the Macs get from `custom.ssh.brightfalls.initrd`. The initrd holds a copy of the CA list and KRL from its build, so a revocation reaches it only with the next BrightFalls rebuild.
- Certificates are valid for 30 days. `ssh-mesh-renew` (Nushell, `packages/ssh-mesh-renew.nu`) runs daily: a systemd user timer on Linux, a launchd agent on macOS. It rotates the key once fewer than 23 days remain, so in practice the key changes about weekly, and at once if the certificate is for a key type other than P-384.
- Renewal logs in as `sshca@nexus` (ssh alias `mesh-ca`) with the current certificate. The `sshca` user is locked to `ForceCommand ssh-mesh-sign` (Nushell, `packages/ssh-mesh-sign.nu`). The signer reads the caller's key ID from the certificate it authenticated with (`ExposeAuthInfo`). It looks up that host's principals in the matrix and signs the new public key piped on stdin. Callers cannot choose their own principals, and any command they send is ignored.

| Source | May reach |
|---|---|
| Nexus | BrightFalls, NightSprings, NightSprings-NixOS, CauldronLake |
| BrightFalls | Nexus, NightSprings, NightSprings-NixOS, CauldronLake |
| NightSprings | Nexus, BrightFalls, CauldronLake |
| NightSprings-NixOS | Nexus, BrightFalls, CauldronLake |
| CauldronLake | Nexus, BrightFalls, NightSprings, NightSprings-NixOS |
| WorkLaptop | Nexus, BrightFalls, NightSprings, NightSprings-NixOS, CauldronLake |

NightSprings and NightSprings-NixOS are the same Mac booted into macOS or Aurora NixOS: two mesh hosts, each with its own host key, principal and names, so whichever OS is up is pinned and reachable.

Aliases: `nexus`, `brightfalls`, `nightsprings`, `nightsprings-nixos` and `cauldronlake`. They try Tailscale first: a `Match ... exec` block probes the Tailscale name on the sshd port (`nc -z`, 2 s timeout), and if that fails the alias falls back to the LAN name. Hosts marked `lanOnly` in `lib/ssh-mesh.nix` (WorkLaptop, which has no Tailscale) skip the probe and always use the LAN. A destination with no `tailscale` name gets no probe either: its alias is LAN only, so it is reachable only from home. The remote builders (Nexus for x86_64-linux, NightSprings for aarch64-darwin, NightSprings-NixOS for aarch64-linux) get no probe: each uses the Tailscale name, or the LAN name from a `lanOnly` host. Each source host gets only the aliases it may use.

WorkLaptop is a source only. Its work MDM (Kandji) runs a "Disable Remote Login" check every ~15 minutes that disables `com.openssh.sshd`, so nothing in the mesh logs into it.

Every NixOS mesh host runs its firewall with `tailscale0` trusted and its sshd port open, so the LAN fallback still connects.

A host joins with `custom.sshMesh.enable = true;` in its system configuration; its entry in `lib/ssh-mesh.nix` is the one named by `custom.host.name` (its configuration name, set by `lib/mk-host.nix`). That one switch covers:
- `modules/nixos/ssh-mesh.nix` / `modules/darwin/ssh-mesh.nix`: pinned host keys for every mesh host and a system `ssh_config` block limiting `HostKeyAlgorithms` to them, and on a destination, sshd trusting the CA and the KRL, with password and keyboard-interactive login off. On NixOS it also sets sshd's port from `lib/ssh-mesh.nix`, opens it in the firewall and turns off root login. Host-specific sshd settings stay in the host (CauldronLake's `AllowUsers`, Nexus's LAN password `Match` block and PAM override, NightSprings-NixOS' `aurora.openssh.startAtBoot`).
- `modules/home-manager/ssh.nix`, for the main user (`custom.host.user`) when that user has `custom.ssh.enable`: the host blocks (with `HostKeyAlgorithms`) for the destinations this host may reach and `ssh-mesh-renew` with its timer or launchd agent.

Outside the mesh: the only static key left is the Pixel's.
- The Pixel logs in with a static key, authorized for `matteo` on Nexus (`hosts/Nexus/users.nix`) and BrightFalls (`hosts/BrightFalls/services.nix`), and for the BrightFalls initrd unlock (`hosts/BrightFalls/hardware.nix`). Its key ("Pixel 9 Fold") is an ECDSA P-384 key generated in ConnectBot and held in the Android Keystore behind a biometric prompt; ConnectBot can do neither certificates nor ML-DSA, so the Pixel stays outside the mesh.

## Changing who can reach what

1. Edit `allow` in `lib/ssh-mesh.nix`.
2. Rebuild **Nexus**. The signer's principal table is baked in at build time.
3. On each affected source host, run `ssh-mesh-renew --force` to pick up the new principals.

Destinations don't need a rebuild, unless a host becomes a destination for the first time (it needs sshd and a principals file).

## Bootstrap a host (first certificate, or after expiry)

1. On the host, run `ssh-mesh-renew`. It creates a P-384 `~/.ssh/mesh` if missing (replacing a key of another type, which no cert uses yet) and prints these steps.
2. Copy the public key to Nexus. Use any working access: an old key, or LAN password login for `matteo`.
   ```bash
   scp ~/.ssh/mesh.pub nexus:/tmp/mesh-<host>.pub
   ```
3. On Nexus, sign it:
   ```bash
   sudo -u sshca ssh-mesh-sign --host <principal> < /tmp/mesh-<host>.pub > /tmp/mesh-<host>-cert.pub
   ```
4. Copy the certificate back:
   ```bash
   scp nexus:/tmp/mesh-<host>-cert.pub ~/.ssh/mesh-cert.pub
   ```
5. Run `ssh-mesh-renew --force` once. That proves self-renewal works.

`--host` is accepted only outside SSH (when `SSH_USER_AUTH` is unset), so remote callers can't use it.

Check a certificate with `ssh-mesh-renew --status`. On Nexus, `journalctl -t ssh-mesh-sign` shows each signing, and `journalctl -u sshd` shows the key ID of every login.

## Rotating the CA

The private key is `secrets/nexus/ssh-mesh-ca.age` (recipient: `nexusPq`, Nexus' post-quantum key). The CA private key is backed up in 1Password.

Two settings in `lib/ssh-mesh.nix` hold the CA:
- `caPublicKey`: the public half of `secrets/nexus/ssh-mesh-ca.age`, the key the signer signs with.
- `trustedCaKeys`: every CA a mesh cert may come from. Destinations write it to `TrustedUserCAKeys`, the signer accepts a renewal login with a cert from any of them, and the KRL repeats its revocations under each one (a key ID revocation applies only to one CA's certs). Outside a rotation it holds `caPublicKey` alone.

The rotation runs in three phases, so no host loses the ability to renew. Never put the new key in `ssh-mesh-ca.age` without also listing the old one in `trustedCaKeys` (phase A): hosts still holding old-CA certs could no longer reach the signer, and each would need a bootstrap.

**A. Trust both, sign with the new key.**

1. On the workstation, get the path of the age that agenix uses on Nexus: `echo "$(nix eval --raw .#nixosConfigurations.Nexus.pkgs.age.outPath)/bin/age"` (not `config.age.ageBin`, a wrapper on Nexus).
2. On Nexus, as root, generate the key in root-only tmpfs, encrypt it to `nexusPq` and check that it decrypts to the same bytes. No passphrase: the signer reads the key unattended.
   ```bash
   sudo -i
   umask 077
   mkdir -m 700 /run/meshca
   AGE=<the path above, ending in /bin/age>
   printf %s "$("${AGE}-keygen" -y /etc/agenix/host-pq.key)" | sha256sum
   ssh-keygen -t ecdsa -b 384 -N '' -C ssh-mesh-ca -f /run/meshca/ssh-mesh-ca
   "$AGE" -r "$("${AGE}-keygen" -y /etc/agenix/host-pq.key)" -o /run/meshca/ssh-mesh-ca.age /run/meshca/ssh-mesh-ca
   "$AGE" -d -i /etc/agenix/host-pq.key /run/meshca/ssh-mesh-ca.age | cmp - /run/meshca/ssh-mesh-ca
   ssh-keygen -lf /run/meshca/ssh-mesh-ca.pub
   ```
   The hash must equal `nix eval --raw -f lib/ssh-mesh.nix hosts.Nexus.ageKey | shasum -a 256` on the workstation, as in the [data-disk key procedure](nexus/disk-failure-handbook.md#data-disk).
3. Copy only `/run/meshca/ssh-mesh-ca.age`, the ciphertext, to the workstation as `secrets/nexus/ssh-mesh-ca.age`. In `lib/ssh-mesh.nix`, set `caPublicKey` to the contents of `/run/meshca/ssh-mesh-ca.pub`, and keep the old public key as the second entry of `trustedCaKeys`. The `ssh-keygen -lf` fingerprint above is the new `Signing CA` for phase B.
4. Replace the 1Password backup with the new private key, then delete the plaintext: `shred -u /run/meshca/ssh-mesh-ca /run/meshca/ssh-mesh-ca.pub && rm -r /run/meshca`.
5. Deploy **every** mesh host, Nexus first. Each destination then trusts both CAs. Nexus signs with the new key and still accepts renewal logins with old-CA certs.

**B. Re-sign every host.** On each host, as the main user (`matteo`), run:
```bash
ssh-mesh-renew --force
ssh-mesh-renew --status | grep 'Signing CA'
```
on Nexus, BrightFalls, CauldronLake, NightSprings (macOS), NightSprings-NixOS and WorkLaptop. WorkLaptop is `lanOnly`, so it reaches the signer only from the home LAN. The `Signing CA` fingerprint must be the new one (`ssh-keygen -lf` of `caPublicKey`). A host missed here keeps its old-CA cert, which stops working in phase C.

**C. Drop the old CA.** Remove the old key from `trustedCaKeys`, leaving `[ caPublicKey ]`, and deploy every mesh host. If the rotation also changed the client key type, remove the old type from `userKeyTypes` in the same change.

The daily renewal also re-signs a host under the new key, but only once its cert has fewer than 23 days left, so phase B forces it. A host whose cert is for a key type other than P-384 re-keys at its next run without `--force`, so when a rotation also changes the key type, a host that was off during phase B converges when it next runs `ssh-mesh-renew`, as long as phase C has not removed its CA and key type yet.

The CA and the client keys are ECDSA P-384, not ML-DSA (`ssh-mldsa44-ed25519`): Apple's OpenSSH 10.5, the sshd on NightSprings and the client on both Macs, does not support ML-DSA. The code to change once macOS ships OpenSSH 10.6 or later carries a `WAIT-FOR manual` tag (`lib/ssh-mesh.nix`, `packages/ssh-mesh-sign.nu`, `packages/ssh-mesh-renew.nu`).

## Host keys

Mesh hosts pin every key in each other's `hostKeys` from `lib/ssh-mesh.nix`, for the host's `lan` and `tailscale` names on its `port` (`programs.ssh.knownHosts`, one entry per key, in `modules/{nixos,darwin}/ssh-mesh.nix`). BrightFalls' `initrd.hostKeys` are pinned for `[brightfalls.home.internal]:2222` only, the endpoint both `brightfalls-stage1` blocks reach (`modules/home-manager/ssh.nix`); the booted system's keys are not pinned there, nor the initrd's on port 1788. The pins are P-384 and, on the NixOS hosts, ML-DSA (`ssh-mldsa44-ed25519`); no Ed25519 host key is pinned.

Mesh clients send `HostKeyAlgorithms` limited to those types (`hostKeyAlgorithms` in `lib/ssh-mesh.nix`), so a connection never settles on an unpinned Ed25519, P-256 or RSA key: the Home Manager mesh blocks and both `brightfalls-stage1` blocks (`modules/home-manager/ssh.nix`), and a system `ssh_config` `Host` block for every mesh host's `lan` and `tailscale` names (`modules/{nixos,darwin}/ssh-mesh.nix`), which root's ssh reads when nix-daemon reaches a remote builder. NixOS lists `ssh-mldsa44-ed25519,ecdsa-sha2-nistp384`. The Macs list `ecdsa-sha2-nistp384` only: Apple's OpenSSH 10.5 rejects the whole option (`Bad key types`) if it names ML-DSA, so nothing Apple's ssh reads (`~/.ssh/config`, `/etc/ssh/ssh_config.d`) may name it. NightSprings has no ML-DSA key, so NixOS clients get its P-384 key.

Every sshd still has and offers its Ed25519 host key: `/etc/ssh/ssh_host_ed25519_key` is an agenix identity (`lib/mk-host.nix`), and `hostKey` in `lib/ssh-mesh.nix` is a host's agenix recipient when it has no `ageKey`. Clients other than the mesh's (ConnectBot) may still be offered it.

The move off Ed25519 host keys ran in three phases, like a CA rotation, so no client ever met a host key it had no pin for:

**A. Offer P-384.** Every sshd offers an ECDSA P-384 host key next to its current ones; pins and `HostKeyAlgorithms` are unchanged.
- NixOS destinations (`modules/nixos/ssh-mesh.nix`): `services.openssh.hostKeys` lists nixpkgs' default keys (RSA 4096, Ed25519, `mldsa44-ed25519`) plus `/etc/ssh/ssh_host_ecdsa384_key`. The deploy restarts sshd, and `sshd-keygen` creates the missing key first.
- NightSprings (`modules/darwin/ssh-mesh.nix`): `services.openssh.hostKeys` lists Apple's three keys plus `/etc/ssh/ssh_host_ecdsa384_key` (`099-host-keys.conf`). nix-darwin's activation generates a missing key as root, so the deploy creates it; launchd starts a fresh sshd per connection, which picks it up. To create it by hand instead, before or after the deploy:
  ```bash
  sudo ssh-keygen -t ecdsa -b 384 -N '' -C '' -f /etc/ssh/ssh_host_ecdsa384_key
  ```
  ssh-keygen writes the private key 0600 and the `.pub` 0644, owned by root. If the file is missing, Apple's sshd logs `Unable to load host key` and serves the other keys.
- BrightFalls' initrd sshd (port 2222, `hosts/BrightFalls/hardware.nix`): offers `/etc/secrets/initrd/ssh_host_ecdsa384_key` next to the Ed25519 key. The key is copied into the initrd when the bootloader is installed, and a missing file fails that step (`failed to create initrd secrets!`) and with it the switch. So on BrightFalls, **before** the rebuild:
  ```bash
  sudo ssh-keygen -t ecdsa -b 384 -N '' -f /etc/secrets/initrd/ssh_host_ecdsa384_key
  ```
  The initrd offers it from the next boot.

**B. Pin P-384 (and ML-DSA).** Done 2026-12-04 for Nexus, BrightFalls, CauldronLake, NightSprings-NixOS (Ed25519, P-384, ML-DSA), NightSprings (Ed25519, P-384) and BrightFalls' initrd (Ed25519, P-384). Once every host from A is deployed, collect the keys with nixpkgs' ssh-keyscan (OpenSSH 10.6 or later; Apple's 10.5 cannot parse ML-DSA keys):
```bash
ssh-keyscan -t ecdsa,ssh-mldsa44-ed25519 -p <port> <host>
```
with the port from `lib/ssh-mesh.nix` (22 for NightSprings; 2222 for the BrightFalls initrd, which is up only while BrightFalls waits for its unlock). Check each against `ssh-keygen -lf` of the `.pub` on the host itself, then pin them next to the Ed25519 key. Apple's ssh skips a known_hosts line with an ML-DSA key, so those pins do not break the Macs, which verify the P-384 key.

**C. Drop Ed25519.** Done 2026-12-04: the Ed25519 pins are gone (main sshd and BrightFalls' initrd), and mesh clients send `HostKeyAlgorithms` (above). The hosts keep their Ed25519 host keys, an agenix identity, and sshd still offers them.

ConnectBot (the Pixel) keeps its own known hosts and is not bound by these settings. It may ask once per host to accept the P-384 key; accept only if the fingerprint matches (`ssh-keygen -lf` of the P-384 key in `lib/ssh-mesh.nix`, or of `/etc/ssh/ssh_host_ecdsa384_key.pub` on the host, `/etc/secrets/initrd/ssh_host_ecdsa384_key.pub` for the initrd):

| Host | P-384 host key fingerprint |
|------|----------------------------|
| Nexus | `SHA256:szIZ8+B6/EJm/oxsNbV/S1BQo/xk06EL0ix//lCqCac` |
| BrightFalls | `SHA256:2qRNgKB36IplRDpDQuh82mrCuJk21BOgv6yLpvfF/KY` |
| BrightFalls initrd (port 2222) | `SHA256:wVnBnP0huXAiRGlZHQG51cJAKX92Z2xaifBOLN1plGU` |
| NightSprings | `SHA256:HqP6X3g4dDboUlEeB8YrCkpOAiK5WCoKLfmqfihV0n8` |
| NightSprings-NixOS | `SHA256:P7jmAlHG2uLplv4we0fYoS/UjS5eG389HQRM/S89Eio` |
| CauldronLake | `SHA256:IEwiGUQzQEqYBfYFjFXiWbB2unt4vTCRj4uAbEbq73g` |

## Adding a host

1. Add it to `hosts` in `lib/ssh-mesh.nix`:
   - `principal`: lowercase host name. It's both the cert key ID when the host connects out and the principal other hosts need to log into it.
   - `hostKey`: the contents of `/etc/ssh/ssh_host_ed25519_key.pub` on the new host. It is not pinned; for a host without `ageKey`, it is the host's agenix recipient in `secrets/secrets.nix`.
   - `hostKeys`: only if the host runs sshd. Every host key mesh hosts pin in `known_hosts`: the P-384 key (`/etc/ssh/ssh_host_ecdsa384_key.pub`) and, on NixOS, the ML-DSA key (see "Host keys").
   - `user`, `lan`, `tailscale`, `port`: only if the host runs sshd (accepts mesh logins). On NixOS sshd listens on `port`; on macOS the port is 22, because launchd owns the socket and ignores `Port`.
   - `lanOnly = true`: only if the host has no Tailscale. Its outbound mesh connections then use `lan` instead of `tailscale`.
2. Add it to `allow`: as a source with its destinations, and/or in other hosts' destination lists.
3. Its name in `hosts` must be its configuration name (`custom.host.name`). Set `custom.sshMesh.enable = true;` at system level, and `custom.ssh.enable = true;` for the main user in Home Manager.
4. Rebuild **Nexus** first, so the signer knows the new key ID.
5. Rebuild the new host, then bootstrap it (see above, with `--host <principal>`).
6. Rebuild every other mesh host. They pick up the new host's pinned key, and destinations it may reach start accepting its principal. Sources that may reach it also need `ssh-mesh-renew --force` to get the new principal in their cert.

If the principal was revoked before (see below), remove it from `revokedKeyIds` first, or every cert issued under it is refused.

## Removing a host

Planned removal, such as a retired machine:

1. Delete it from `hosts`, from every `allow` list (as source and as destination), and drop `custom.sshMesh.enable` from its configuration.
2. Rebuild **Nexus**. From then on the signer refuses that key ID, so the host can't renew.
3. Rebuild the other mesh hosts. That drops its pinned host key, its `Host` aliases, and, if it was a destination, the principal other certs carried for it. Run `ssh-mesh-renew --force` on the sources to get certs without it.
4. If it held agenix secrets, remove it from `secrets/secrets.nix` and re-key.

Its current cert stays valid until it expires (up to 30 days). If that's not acceptable, also revoke it.

## Revoking a host (lost or stolen device)

Every destination loads a key revocation list (`RevokedKeys`), built from `revokedKeyIds` in `lib/ssh-mesh.nix` by `lib/ssh-mesh-krl.nix`. Revoking a key ID rejects **every** cert ever issued under it, including the one the device holds now and any renewal it might get.

1. Add the principal to `revokedKeyIds`, e.g. `revokedKeyIds = [ "worklaptop" ];`.
2. Rebuild **Nexus first**. Its sshd then refuses the device's renewal logins as `sshca`, as well as normal logins.
3. Rebuild every other destination (BrightFalls, NightSprings, NightSprings-NixOS). The KRL only protects hosts that have been rebuilt with it.
4. Also do the "Removing a host" steps, so the signer stops issuing certs for it.

Check that a cert is refused (NixOS hosts): `ssh-keygen -Q -f $(grep -oP 'RevokedKeys \K\S+' /etc/ssh/sshd_config) <cert>` prints `REVOKED`. sshd logs `revoked by file` when it rejects one.

To bring the device back later (recovered laptop, reinstall), remove it from `revokedKeyIds`, rebuild, and bootstrap it again with a fresh key.

Revocation covers mesh certs only. Static keys still in `authorized_keys` (Pixel) are removed by editing those lists.
