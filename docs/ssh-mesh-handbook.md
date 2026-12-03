# SSH mesh handbook

Host-to-host SSH is authorized by an OpenSSH **user certificate authority**, not by per-host `authorized_keys`. The access matrix, addresses and host keys live in `lib/ssh-mesh.nix`.

## How it works

- Each host has one client key, `~/.ssh/mesh` (ECDSA P-384, or ed25519 on a host that has not renewed since the [P-384 rotation](#in-progress-ed25519-to-ecdsa-p-384)), and a certificate, `~/.ssh/mesh-cert.pub`. ssh loads the certificate automatically next to the key. The signer certifies only the key types in `userKeyTypes` (`lib/ssh-mesh.nix`) and checks each key's size.
- The certificate's **key ID** is the source host (`worklaptop`). Its **principals** are the destinations that host may reach, plus `renew`.
- Each destination's sshd trusts the mesh CA (`TrustedUserCAKeys`), and also the retired CA only while a [CA rotation](#rotating-the-ca) is in progress. It accepts only its own principal for `matteo` (`/etc/ssh/authorized_principals.d/matteo`).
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
- `modules/nixos/ssh-mesh.nix` / `modules/darwin/ssh-mesh.nix`: pinned host keys for every mesh host, and on a destination, sshd trusting the CA and the KRL, with password and keyboard-interactive login off. On NixOS it also sets sshd's port from `lib/ssh-mesh.nix`, opens it in the firewall and turns off root login. Host-specific sshd settings stay in the host (CauldronLake's `AllowUsers`, Nexus's LAN password `Match` block and PAM override, NightSprings-NixOS' `aurora.openssh.startAtBoot`).
- `modules/home-manager/ssh.nix`, for the main user (`custom.host.user`) when that user has `custom.ssh.enable`: the host blocks for the destinations this host may reach and `ssh-mesh-renew` with its timer or launchd agent.

Outside the mesh:
- The BrightFalls initrd unlock (`brightfalls-stage1`, `~/.ssh/brightfalls`) keeps static keys.
- Pixel keeps a static `authorized_keys` entry on Nexus.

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

1. On the workstation, get the path of the age that agenix uses on Nexus: `nix eval --raw .#nixosConfigurations.Nexus.config.age.ageBin`.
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

The daily renewal also re-signs a host under the new key, but only once its cert has fewer than 23 days left, so phase B forces it. A host whose cert is for a key type other than P-384 (ed25519, from before the P-384 rotation) re-keys at its next run without `--force`, so a host that was off during phase B converges when it next runs `ssh-mesh-renew`.

### In progress: ed25519 to ECDSA P-384

The CA moves from ed25519 (`SHA256:buL04rEtZM8okJ2+PskxOFfaZbNSW09GDLJlJiAMn80`, the `ssh-ed25519` entry in `trustedCaKeys`) to ECDSA P-384 (`SHA256:rUmG9O6CrdHJQ9lKDPmnn8lUVeHviL7VD85hxmbJhD4`, `caPublicKey`), and so do the client keys.

- **A.** `caPublicKey` is the P-384 CA, `trustedCaKeys` lists it and the old ed25519 CA, and `userKeyTypes` still allows `ssh-ed25519`, so the signer still certifies an ed25519 key from a host that has not yet been deployed with the P-384 `ssh-mesh-renew`. Deploy every mesh host; Nexus first or together with the others. A host whose new `ssh-mesh-renew` runs before Nexus has the new signer gets a refusal and keeps its working ed25519 cert until its next run.
- **B.** Every host re-keys to P-384 at its next `ssh-mesh-renew` run, because its cert is for an ed25519 key, or at once with `ssh-mesh-renew --force`. Then check, on each host, that `ssh-mesh-renew --status` shows `Type: ecdsa-sha2-nistp384-cert-v01@openssh.com` and `Signing CA: ECDSA SHA256:rUmG9O6CrdHJQ9lKDPmnn8lUVeHviL7VD85hxmbJhD4`, that every mesh login the host may make works, and that every remote build it uses works (nix-daemon logs in with the same `~/.ssh/mesh`).
- **C.** Remove the ed25519 CA from `trustedCaKeys` and `ssh-ed25519` from `userKeyTypes`, and deploy every mesh host.

The CA and the client keys are ECDSA P-384, not ML-DSA (`ssh-mldsa44-ed25519`): Apple's OpenSSH 10.5, the sshd on NightSprings and the client on both Macs, does not support ML-DSA. The code to change once macOS ships OpenSSH 10.6 or later carries a `WAIT-FOR manual` tag (`lib/ssh-mesh.nix`, `packages/ssh-mesh-sign.nu`, `packages/ssh-mesh-renew.nu`).

## Adding a host

1. Add it to `hosts` in `lib/ssh-mesh.nix`:
   - `principal`: lowercase host name. It's both the cert key ID when the host connects out and the principal other hosts need to log into it.
   - `hostKey`: the contents of `/etc/ssh/ssh_host_ed25519_key.pub` on the new host. Mesh hosts pin it in `known_hosts`. For a host without `ageKey`, `secrets/secrets.nix` uses it as the host's agenix recipient.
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
