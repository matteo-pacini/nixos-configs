# Nexus Attic Cache Handbook

Self-hosted Nix binary cache, replacing the former Fly.io + Cloudflare R2
deployment. Migrated 2026-06-09/10 (PRs #282–#287). The server is
Atticus (a fork of attic, flake input `atticus`), which upgraded attic's
database in place; clients still use attic-client.

## Quick Reference

| Item | Value |
|------|-------|
| Private URL | `https://cache.matteopacini.me` (tailnet and LAN) |
| Cache name | `main` (all hosts + CI); also `work` |
| Cache visibility | private (token required for pull and push) |
| Signing key | `main:qAfi80bao6jxVrLVIuX07sthJscb2CcFBboYsEBxdG4=` |
| Public URL | `https://atticus.matteopacini.me` (caches `atticus`, `atticus-pr`; see [The Public Cache](#the-public-cache-atticusmatteopacinime)) |
| NAR/chunk storage | `/mnt/disk8/atticus` (owner `atticd:atticd`; see [Storage on disk8](#storage-on-disk8)) |
| Metadata DB | PostgreSQL, database `atticd`, socket peer auth |
| atticusd listen | `127.0.0.1:8080` (Caddy-only; unit `atticd.service`) |
| Server config | `hosts/Nexus/services/attic.nix` |
| Client wiring | `custom.nix-core.atticCache` (NixOS + Darwin modules) |
| Server JWT secret | agenix `nexus/attic-env` (RS256, deprecated by Atticus) |
| Cache key encryption key | agenix `nexus/atticus-kek` (see [Cache Key Encryption Key](#cache-key-encryption-key)) |
| Client tokens (netrc) | agenix `<host>/attic-netrc`, one per adopter host |
| Admin CLI (server) | `atticusd-atticusadm` (on Nexus; `atticd-atticadm` still works, with a warning) |
| Push helper (clients) | `attic-push-closure <cache> <store-path>...` |

## Architecture Overview

```mermaid
flowchart LR
    subgraph clients [Clients]
        U[user nix commands] --> D[nix-daemon]
        R[sudo rebuilds] --> D
        CI[GitHub Actions<br/>attic-client]
    end

    D -->|"substitution<br/>netrc auth"| C
    CI -->|"attic push main"| C

    subgraph nexus [Nexus]
        C[Caddy :443<br/>cache.matteopacini.me] -->|reverse proxy| A[atticusd :8080<br/>127.0.0.1 only]
        A --> S[("/mnt/disk8/atticus<br/>zstd chunks")]
        A --> P[("PostgreSQL<br/>atticd db")]
    end
```

Key properties:

- **One cache (`main`) for everything.** Attic deduplicates chunks
  globally across caches on the same server, so per-host caches saved
  no space — and every extra substituter costs one lookup per cache
  miss on every build.
- **Private cache.** Both pulls and pushes require a token. Public DNS
  resolves the domain to Nexus's tailnet address (CNAME to `nexus-ts`),
  so only tailnet clients reach it; the router's split DNS hands LAN
  clients the LAN IP; CI joins the tailnet as `tag:ci` and pins the
  domain to that address in `/etc/hosts`; Nexus itself pins the domain to loopback (see
  [Gotchas](#gotchas)).
- **Chunking is tuned for fewer, larger files** (1 MB NAR threshold,
  64 KB–1 MB chunks) rather than maximum dedup.

## How Clients Are Wired

Adopter hosts enable the shared module option:

```nix
custom.nix-core.atticCache = {
  enable = true;
  netrcFile = config.age.secrets."<host>/attic-netrc".path;
};
```

This lands three settings in the **system** `nix.conf`
(`modules/shared/nix-core-common.nix`, imported on NixOS and Darwin):

- `extra-substituters = https://cache.matteopacini.me/main`
- `extra-trusted-public-keys = main:...`
- `netrc-file = /run/agenix/<host>/attic-netrc`

### Why system-level and not flake `nixConfig`

Flake `nixConfig` only applies to trusted users, prompts each user
interactively once, and is useless on hosts without a token (401 noise).
System `nix.conf` applies to every user — including root during
`sudo nixos-rebuild` / `darwin-rebuild` — with no prompts.

### Who reads what (the 401 asymmetry)

| Flow | Who downloads | Reads the netrc? |
|------|---------------|------------------|
| `nix build`, `nix-store --realise` (any user) | nix-daemon (root) | yes |
| `sudo nixos-rebuild` / `darwin-rebuild` | nix-daemon (root) | yes |
| `nix store info --store https://…` (no sudo) | the user's own process | **no → 401** |

All real workflows go through the daemon, which runs as root and can
read the root-owned netrc. A plain user querying the cache directly
with `--store` gets a 401 **by design** — that is not a fault.

### Adding a new host

1. Get the host's post-quantum age recipient: its `ageKey` in
   `lib/ssh-mesh.nix`, from the identity generated on the host with
   `age-keygen -pq` (`/etc/agenix/host-pq.key`, see `AGENTS.md`, "Secrets").
2. Add it to `secrets/secrets.nix` and declare
   `"<host>/attic-netrc.age"` for it.
3. Create the secret (netrc format, see below) encrypted to that key,
   under `secrets/<host>/attic-netrc.age`.
4. Wire `age.secrets."<host>/attic-netrc"` in `hosts/<host>/secrets.nix`
   (`lib/mk-host.nix` already imports agenix and sets `age.identityPaths`).
5. Enable `custom.nix-core.atticCache` as above; rebuild.

### The installer ISO exception

`nixosConfigurations.InstallerISO` also enables `atticCache`, but has no
host SSH key, so agenix can't decrypt a netrc at boot. Instead the ISO
**bakes** an existing host's decrypted netrc into the image at build
time (`ATTIC_NETRC_FILE` + `--impure`, see
`hosts/InstallerISO/default.nix`) with `netrcFile = "/etc/nix/netrc"`.
The token sits world-readable in the ISO's nix store — keep the image
private.

## Authentication & Tokens

- The **server** signs and verifies client tokens (RS256 JWTs) with a
  keypair from the agenix secret `nexus/attic-env`
  (`ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64`).
- **Clients** authenticate with a token embedded in a netrc file:

  ```
  machine cache.matteopacini.me
  password <token>
  ```

  Nix sends it as HTTP basic auth; attic reads the password field as
  the bearer token.

### Generating tokens

On Nexus:

```bash
# interactive / personal (every permission on every cache)
sudo atticusd-atticusadm make-token --sub matteo --validity 79y \
  --pull '*' --push '*' --delete '*' --create-cache '*' \
  --configure-cache '*' --configure-cache-retention '*' --destroy-cache '*'

# CI (scoped: cannot create or reconfigure caches)
sudo atticusd-atticusadm make-token --sub github-actions --validity 1y \
  --pull main --push main
```

`make-token` records each token in the database (`list-tokens`).

`--validity` cannot reach past 2106-02-07: the server's JWT library holds
`exp` as 32-bit whole seconds (coarsetime's 32.32 fixed point) and
silently clamps anything later. `79y` lands in 2105.

### Rotating the token

1. Generate a replacement token (above).
2. Re-encrypt every `secrets/<host>/attic-netrc.age` with the new
   token (netrc format above), to the host's post-quantum `ageKey` in
   `lib/ssh-mesh.nix` (its entry in `secrets/secrets.nix`), not its
   SSH host key.
3. Update the `ATTIC_TOKEN` GitHub Actions secret.
4. Rebuild the adopter hosts.
5. Scrub the old token from shell history if it was ever pasted into a
   terminal (see [Cleaning Up Legacy Client State](#cleaning-up-legacy-client-state)).

### Rotating the server signing key

Tokens minted by Atticus can be revoked one at a time
(`sudo atticusd-atticusadm revoke-token --jti <first 8 characters>`, from
`list-tokens`). Tokens minted by attic before the switch carry no ID:
revoke them per subject (`revoke-token --sub <sub>`) or all at once.
Running servers apply a revocation within about 10 s. A new RS256 key
in `nexus/attic-env` still invalidates **all** tokens at once:

1. On Nexus, write the new key to tmpfs (the root filesystem is not
   encrypted), in a root-only directory:

   ```bash
   sudo mkdir -m 700 /run/attic-rotate
   sudo sh -c 'umask 077; printf "ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64=%s\n" \
     "$(openssl genrsa -traditional 4096 | base64 -w0)" > /run/attic-rotate/attic-env'
   ```

2. Mint the replacement tokens against it before it is live, with the
   `atticusd-atticusadm` wrapper's own `systemd-run` and that file as
   `EnvironmentFile=`. Without `--pty`, each token goes to a root-only
   file instead of the terminal:

   ```bash
   shim=$(grep -o '/nix/store/[^ ]*-atticusadm' "$(command -v atticusd-atticusadm)")
   sudo systemd-run --quiet --pipe --wait --collect \
     --service-type=exec \
     --property=EnvironmentFile=/run/attic-rotate/attic-env \
     --property=DynamicUser=yes --property=User=atticd \
     --working-directory / \
     -- "$shim" make-token --sub ... \
     | sudo sh -c 'umask 077; cat > /run/attic-rotate/token-<name>'   # flags as above
   ```

3. Encrypt the key to `nexus/attic-env` and the tokens to every
   `<host>/attic-netrc` (as in [Rotating the token](#rotating-the-token)),
   deploy Nexus, then remove the plaintext:
   `sudo sh -c 'shred -u /run/attic-rotate/*' && sudo rmdir /run/attic-rotate`.
4. atticusd reads the key only when it starts, and a switch that changes
   only the secret does not restart it: `sudo systemctl restart atticd`
   after the switch (or wait for the next boot). From then on the new
   tokens work and the old ones get 401s.
5. Update the `ATTIC_TOKEN` GitHub Actions secret.
6. Each other host gets 401s from the cache until it deploys its new
   netrc. Clients in fail2ban's `ignoreIP` (tailnet, HOME and GUEST
   VLANs, `fail2ban.nix`) are never banned; anything else is banned by
   `caddy-http-auth` after 5. Check with
   `sudo fail2ban-client status caddy-http-auth` and lift one with
   `sudo fail2ban-client unban <ip>`.

### Manual token integration (unmanaged user/machine)

For a machine (or user) not managed by this flake — e.g. a work
machine where only your user account is yours:

```bash
# 1. netrc with the token, private to you
install -m 600 /dev/null ~/.config/nix/netrc
cat > ~/.config/nix/netrc <<'EOF'
machine cache.matteopacini.me
password <token>
EOF

# 2. user-level nix config — use extra-* keys ONLY
mkdir -p ~/.config/nix
cat >> ~/.config/nix/nix.conf <<'EOF'
extra-substituters = https://cache.matteopacini.me/main
extra-trusted-public-keys = main:qAfi80bao6jxVrLVIuX07sthJscb2CcFBboYsEBxdG4=
netrc-file = /home/YOU/.config/nix/netrc
EOF
```

Rules that make this safe where `attic use` is not:

- **Always `extra-substituters` / `extra-trusted-public-keys`** — the
  un-prefixed keys *replace* the system lists instead of appending,
  which silently disconnects you from every other cache.
- `netrc-file` must be an absolute path (no `~` expansion in nix.conf).
- If your user is not trusted by the daemon, `extra-substituters` is
  honored only if the admin lists the cache in `trusted-substituters`.
- Never run `attic use` — it writes un-prefixed overrides (see
  [Gotchas](#gotchas)).

## Pushing to the Cache

### `attic-push-closure` (adopter hosts)

```bash
sudo attic-push-closure main /run/current-system     # the usual case
sudo attic-push-closure main ./result                # a build output
```

Defined once in `modules/shared/attic-push-closure.nix`. It is
root-only (the token lives in the root-readable netrc), logs in inside
a throwaway `XDG_CONFIG_HOME`, pushes, and removes it on exit — no
attic client state is left behind.

### Ad-hoc (any machine, nothing installed)

```bash
nix run nixpkgs#attic-client -- login nexus https://cache.matteopacini.me '<token>'
nix run nixpkgs#attic-client -- push main /run/current-system
rm -rf ~/.config/attic        # login writes client config; clean up
```

### CI

All three workflows (`build.yml`, `pr-build.yml`, `build-package.yml`)
log in with the `ATTIC_TOKEN` repository secret and push build results
to `main`. The login alias is hardcoded; there is no
`ATTIC_CACHE_NAME` secret.

`pr-build.yml` pushes the PR's candidate toplevel (`result`) so the
post-merge master build in `build.yml` is a cache hit rather than a
full rebuild. Because attic dedups chunks globally, this adds only the
PR's delta over what `build.yml` already pushed — not a second copy of
the closure. Merged paths get re-pinned by `build.yml`; abandoned-PR
paths carry no special retention and simply age out under the
server-wide GC window. This is why a separate short-retention "PR
cache" was not created: global dedup already makes the second push
disk-cheap, and a second cache would only add a substituter lookup per
build plus its own token and upkeep.

## Cache Administration (on Nexus)

### One-shot authenticated admin session

`attic cache configure` needs permissions the day-to-day token may not
have. Mint a short-lived admin token and keep the client config in a
throwaway directory:

```bash
export XDG_CONFIG_HOME=$(mktemp -d)
TOKEN=$(sudo atticusd-atticusadm make-token --sub admin --validity 1h \
  --pull main --configure-cache main --configure-cache-retention main)
nix run nixpkgs#attic-client -- login nexus https://cache.matteopacini.me "$TOKEN"

# ... admin commands here ...

rm -rf "$XDG_CONFIG_HOME"; unset XDG_CONFIG_HOME
```

### Retention period

```bash
nix run nixpkgs#attic-client -- cache configure main --retention-period "1 year"
nix run nixpkgs#attic-client -- cache info main      # verify
```

Per-cache retention (stored in the DB) overrides the server-wide
`default-retention-period` in `hosts/Nexus/services/attic.nix`, which
keeps applying to any future caches. Prefer editing `attic.nix` while
`main` is the only cache — it lives in git.

### Mirroring upstream (cache.nixos.org) paths

By default attic skips paths signed by `cache.nixos.org-1` on push
(shown as `N in upstream`). cache.nixos.org is **not** append-only
anymore — its first real GC ran 2026-02-19 (~100 TiB of image
artifacts) and broader NAR GC is openly planned — so mirroring what
you depend on is a legitimate hedge.

```bash
# replace the upstream key list with a nonexistent key name
nix run nixpkgs#attic-client -- cache configure main --upstream-cache-key-name disabled
```

After this, pushes include nixpkgs-built paths; pair it with a long
retention period or the mirror gets GC'd anyway. Trade-offs: the first
full-closure push uploads everything upstream used to absorb, and CI
pushes grow accordingly. Pull preference is unaffected
(cache.nixos.org priority 40 beats this cache's 41; ours is the
fallback).

```mermaid
flowchart TD
    A[attic push main PATH] --> B{path signed by an<br/>upstream key name?}
    B -- "yes (default: cache.nixos.org-1)" --> C[skipped - 'in upstream']
    B -- "no / key list set to 'disabled'" --> D[uploaded + stored]
```

### Checking cache size

```bash
du -sh /mnt/disk8/atticus     # actual disk usage (compressed, deduped)

sudo -u postgres psql atticd -c \
  "SELECT count(*) AS chunks,
          pg_size_pretty(sum(file_size)::bigint)  AS on_disk,
          pg_size_pretty(sum(chunk_size)::bigint) AS uncompressed
   FROM chunk;"
```

### Regenerating the signing keypair

```bash
nix run nixpkgs#attic-client -- cache configure main --regenerate-keypair
```

Blast radius: every previously-pushed path becomes untrusted, and the
new public key must be rolled out to `extra-trusted-public-keys` in
`modules/shared/nix-core-common.nix` and to this handbook. Avoid
unless the key is compromised.

## Cleaning Up Legacy Client State

In the Fly.io era, `attic use` wrote **per-user** overrides that
shadow the flake-managed system config and keep biting long after:

- `~/.config/nix/nix.conf` with un-prefixed `substituters`,
  `trusted-public-keys`, `netrc-file` → the cache is silently ignored
  (or 401s) for that user; for **root's** home, for every
  `sudo nixos-rebuild` too.
- `~/.config/attic/config.toml` with the dead fly.dev endpoint as
  `default-server` → `attic` commands hang or hit DNS errors.

Symptoms: 401s from the cache, builds not substituting from it,
`attic` commands contacting `zpnixcache.fly.dev`.

Fix — run once per host (covers the invoking user **and** root):

```bash
./scripts/wipe-user-nix-config.sh
# or remotely:
ssh -t <host> 'sh -s' < scripts/wipe-user-nix-config.sh
```

Verify afterwards: `nix config show | grep -E '^substituters|^netrc'`
must show only system values.

### Scrubbing pasted tokens from shell history

If a token was ever pasted into a command line:

```bash
# atuin (syncs deletions to the self-hosted server as tombstones)
atuin search --cmd-only "<token fragment>"
atuin search --delete "<token fragment>"
atuin sync

# plain zsh history (atuin does not manage it)
grep -v "<token fragment>" ~/.zsh_history > ~/.zsh_history.tmp \
  && mv ~/.zsh_history.tmp ~/.zsh_history
```

Other synced machines pick up the atuin tombstones on their next sync.

## The Public Cache (atticus.matteopacini.me)

The same atticusd also serves two caches to the internet, for the
Atticus project's CI:

| Cache | Visibility | Pushed by | Retention |
|-------|------------|-----------|-----------|
| `atticus` | public (anyone pulls) | Atticus CI on `main` only (`ATTICUS_PUSH_TOKEN`) | 6 months |
| `atticus-pr` | private | Atticus CI for its own PR branches (`ATTICUS_PR_PUSH_TOKEN`) | 14 days |

> **Open: do not forward WAN 443 yet.** Through `atticus.`, atticusd
> still accepts pushes and missing-paths queries for **any** cache a
> token may push to, `main` and `work` included. Those requests name
> their cache in the body or a header, which Caddy cannot filter. A
> leaked token with push rights on `main` (a host's netrc, the
> nixos-configs CI token, the personal `*` token) would then poison
> `main` from the internet. Pulls of `main` and `work` are blocked at
> Caddy. The fix is a per-name cache scoping in atticusd
> (`atticus.` → `atticus`, `atticus-pr`; `cache.` → `main`, `work`),
> still being designed; the TODO is in `attic.nix`. Until an atticusd
> with it is deployed and configured, the LAN can use `atticus.`, but
> the router's port forward stays closed.

`cache.matteopacini.me` still CNAMEs to `nexus-ts` and is never routed
on the public port.

```mermaid
flowchart LR
    I[internet<br/>GitHub runners, users] -->|"public.matteopacini.me<br/>WAN TCP 443"| R[router<br/>port forward]
    R -->|"Nexus:8443"| P
    L[LAN clients] -->|"split DNS<br/>Nexus:443"| Q
    subgraph nexus [Nexus]
        P[Caddy :8443<br/>atticus. only] --> A[atticusd :8080]
        Q[Caddy :443<br/>every vhost] --> A
    end
```

### Endpoint

- **Two listeners, one vhost.** `atticus.matteopacini.me` is served on
  :443, with every other vhost, for the LAN, and on `publicPort` (8443,
  `caddy.nix`), alone, for the internet. The router forwards WAN TCP 443
  to Nexus:8443. No internal vhost is routed on 8443; any other name, or
  none, gets a handshake under the same settings and then a dropped
  connection.
- **TLS.** On 8443, every handshake, whatever the server name, is TLS
  1.3 with X25519MLKEM768 only: TLS 1.2 and classical groups fail (on
  :443 the same holds for `atticus.`). A client without ML-KEM (curl on
  OpenSSL < 3.5, old Nix) fails the handshake. Caddy's shared
  certificate cache still answers an ML-KEM handshake that names another
  vhost with that vhost's certificate (public in CT logs anyway); the
  connection then carries nothing. 8443 speaks HTTP/1.1 and HTTP/2 only,
  so UDP is neither forwarded nor needed.
- **Strict SNI.** Both listeners require `Host` to equal the TLS server
  name (421 otherwise), so a connection made for one name cannot carry
  requests for another, e.g. `Host: cache.matteopacini.me` on 8443.
- **Paths and methods.** `GET`/`HEAD` on `/atticus/*` and
  `/atticus-pr/*`; `GET` on `/_api/v1/cache-config/{atticus,atticus-pr}`
  (its `POST`, `PATCH` and `DELETE` create, reconfigure and destroy a
  cache); `POST` on `/_api/v1/get-missing-paths`; `PUT` on
  `/_api/v1/upload-path`. Anything else gets 403. Administer the caches
  through `cache.matteopacini.me`.
- **Pushes over the internet.** atticusd checks every token's scopes
  per cache; the CI tokens can push and pull their own cache only. Other
  tokens are not limited to their caches on this name yet (the open item
  above).
- **Rate limit.** 500 requests a second per client address (IPv6 per
  /64), then 429: far above a runner substituting 25 narinfos at a
  time. Each address costs a 12 KB ring while it is active. `MemoryHigh`
  (1 GB) makes the kernel slow Caddy down, not kill it, if many
  addresses arrive at once.
- **Body size.** 8 GB per request, as on `cache.`.
- **Host names.** `api-endpoint` is unset and `allowed-hosts` lists
  both names, so a client is told to push to the name it used: private
  hosts keep pushing to `cache.`, CI to `atticus.`. The `:8443` form is
  not listed: a client that names the port directly
  (`https://atticus.matteopacini.me:8443`) gets "Bad Host". Use the
  name without a port.
- **Certificates.** `atticus.` is issued by Let's Encrypt only, by
  DNS-01, matching the CAA record below.
- **fail2ban.** The public name has its own jail,
  `caddy-atticus-auth`: 10 rejected tokens (401) in 10 min ban an
  address from port 8443 for 10 min, without the escalation of the
  other jails. The path allowlist's 403s and narinfo 404s don't count;
  GitHub runners share addresses, so a ban must stay short. With
  `overalljails`, an address banned there still counts toward a longer
  ban in the other jails.
- **Disk space: accepted risk.** A leaked or runaway CI token can push
  until disk8 is full: atticusd writes past mergerfs' `minfreespace`,
  and retention frees space only later. A full disk8 also fails pushes
  to `main` and `work` and the branch's other writes. By decision there
  is no quota, no free-space alert and no stricter upload limit. If it
  happens: revoke the token, shorten the cache's retention, and let GC
  (every 12 h) free the space. Options, if reconsidered: an
  ext4 project quota on `/mnt/disk8/atticus`, or an alert on
  `/mnt/disk8`.

### DNS and the router

| Name | Public DNS | Router's local DNS (LAN) | Nexus (`/etc/hosts`) |
|------|------------|--------------------------|----------------------|
| `cache.matteopacini.me` | CNAME `nexus-ts` (tailnet IP), unchanged | wildcard → Nexus's LAN IP, unchanged | 127.0.0.1 |
| `atticus.matteopacini.me` | CNAME `public.matteopacini.me`, created once by hand | wildcard → Nexus's LAN IP, no change needed | 127.0.0.1 |
| `public.matteopacini.me` | A → WAN IPv4, kept by `services.r53-ddns` (`ddns.nix`, every 15 min, TTL 300); CAA, by hand | forward to public DNS (see below) | public DNS (Nexus resolves through 1.1.1.1) |

- **Split horizon.** The router (a UniFi gateway, not in this repo)
  answers `*.matteopacini.me` on the LAN with Nexus's LAN IP. That
  already sends LAN clients for `atticus.` straight to Nexus:443, with
  no hairpin NAT, and keeps `cache.` as it is. Nexus itself resolves
  through 1.1.1.1, so `attic.nix` pins both cache names to loopback.
- **`public.` on the LAN.** The wildcard also answers `public.` with
  Nexus's LAN IP. Nothing depends on that (r53-ddns only writes the
  record, from Nexus, which doesn't use the router's DNS), but a LAN
  check of the DDNS record would read the wrong address. In the
  router's DNS records, add a **Forward Domain** record for exactly
  `public.matteopacini.me` to a public resolver (e.g. `1.1.1.1`), so it
  is answered from Route53. Without that, check it with
  `dig @1.1.1.1` instead.
- **The CNAME is a one-time user step,** not config: it never changes,
  and creating it from Nexus would need a long-lived credential on the
  internet-facing host allowed to write CNAMEs. Run it once, with your
  own AWS credentials:

  ```bash
  aws route53 change-resource-record-sets --hosted-zone-id Z2W1U3HFCO6M27 \
    --change-batch '{"Changes":[{"Action":"CREATE","ResourceRecordSet":{"Name":"atticus.matteopacini.me","Type":"CNAME","TTL":300,"ResourceRecords":[{"Value":"public.matteopacini.me"}]}}]}'
  ```

- **CAA, also by hand.** r53-ddns takes the WAN address from a weighted
  vote of public IP services, two over HTTPS and six over plain HTTP. An
  attacker on Nexus's path who answers the HTTP ones (and blocks one
  HTTPS voter) can win the vote, or anyone with the DDNS key can set the
  record. That points `public.`, and so `atticus.`, at their host, where
  they could pass an HTTP-01 or TLS-ALPN-01 challenge, get a certificate
  for `atticus.` and capture CI's push token. A CAA record limiting
  issuance to Let's Encrypt by DNS-01 closes that: only the router IAM
  user can answer a DNS-01 challenge. A name with a CNAME can hold no
  other record, so the CAA goes on the CNAME's target: a CA checking
  `atticus.` follows the CNAME and reads `public.`'s CAA (RFC 8659). It
  touches no other name: `cache.` and the other vhosts CNAME to
  `nexus-ts`.

  ```bash
  aws route53 change-resource-record-sets --hosted-zone-id Z2W1U3HFCO6M27 \
    --change-batch '{"Changes":[{"Action":"CREATE","ResourceRecordSet":{"Name":"public.matteopacini.me","Type":"CAA","TTL":3600,"ResourceRecords":[{"Value":"0 issue \"letsencrypt.org; validationmethods=dns-01\""},{"Value":"0 issuewild \";\""}]}}]}'
  dig +short CAA atticus.matteopacini.me @1.1.1.1   # both values, through the CNAME
  ```

- **Port forward** (router UI, only once the open item above is fixed):
  WAN **TCP** 443 → Nexus's LAN IP, port **8443**. No UDP, no other
  port. The router must keep the client's source address (a plain DNAT
  forward does). Otherwise every internet client would look like the
  router: one rate-limit bucket, and an address fail2ban never bans
  (LAN ranges are in `ignoreIP`).
- **IPv4 only.** r53-ddns runs with IPv6 denied, so it publishes no
  AAAA: a AAAA would be Nexus's own address, which reaches :443 rather
  than the forwarded 8443.

### IAM

Two IAM users, so neither process holds the other's rights:

- **DDNS user** (new; `nexus/ddns-route53-env`, `AWS_ACCESS_KEY_ID` and
  `AWS_SECRET_ACCESS_KEY`). r53-ddns 1.3.0 calls only
  `ChangeResourceRecordSets` (one UPSERT per run), never
  `ListResourceRecordSets` or `GetChange`, so this is its whole policy:

  ```json
  {
    "Version": "2012-10-17",
    "Statement": [
      {
        "Sid": "UpsertPublicA",
        "Effect": "Allow",
        "Action": "route53:ChangeResourceRecordSets",
        "Resource": "arn:aws:route53:::hostedzone/Z2W1U3HFCO6M27",
        "Condition": {
          "ForAllValues:StringEquals": {
            "route53:ChangeResourceRecordSetsNormalizedRecordNames": ["public.matteopacini.me"],
            "route53:ChangeResourceRecordSetsRecordTypes": ["A"],
            "route53:ChangeResourceRecordSetsActions": ["UPSERT"]
          },
          "Null": {
            "route53:ChangeResourceRecordSetsNormalizedRecordNames": "false",
            "route53:ChangeResourceRecordSetsRecordTypes": "false",
            "route53:ChangeResourceRecordSetsActions": "false"
          }
        }
      }
    ]
  }
  ```

  `ForAllValues` alone would also match a request without the key; the
  `Null` block requires each key to be present.
- **Router user** (existing, `nexus/route53-env`, policy
  `router-route53-min`; Caddy's DNS-01 and `tailscale-r53`): add
  `_acme-challenge.atticus.matteopacini.me` to the record names its TXT
  statement allows, or the certificate for `atticus.` can't be issued.

Create the DDNS user's key and encrypt it from the repository root, on
tmpfs, without echoing the secret:

```bash
cd secrets
read -r KEY_ID; read -rs SECRET
printf 'AWS_ACCESS_KEY_ID=%s\nAWS_SECRET_ACCESS_KEY=%s\n' "$KEY_ID" "$SECRET" \
  | AGE_PQC_REQUIRED=YES TMPDIR=/run/user/$(id -u) agenix -e nexus/ddns-route53-env.age
unset KEY_ID SECRET
age-inspect nexus/ddns-route53-env.age   # "This file uses post-quantum encryption."
```

**Optional hardening: a Caddy-only user.** Caddy, now internet-facing,
holds the router user's key, which can also UPSERT `nexus-ts`, the
record every private name CNAMEs to. A user of its own for Caddy, with
only the ACME TXT records, leaves `tailscale-r53` the A right. The
caddy-dns/route53 plugin (libdns/route53) calls `ListHostedZonesByName`,
`ListResourceRecordSets`, `ChangeResourceRecordSets` (UPSERT and DELETE
of TXT) and `GetChange`:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "AcmeChallengeTxt",
      "Effect": "Allow",
      "Action": "route53:ChangeResourceRecordSets",
      "Resource": "arn:aws:route53:::hostedzone/Z2W1U3HFCO6M27",
      "Condition": {
        "ForAllValues:StringEquals": {
          "route53:ChangeResourceRecordSetsNormalizedRecordNames": [
            "_acme-challenge.atticus.matteopacini.me",
            "_acme-challenge.cache.matteopacini.me",
            "_acme-challenge.docs.matteopacini.me",
            "_acme-challenge.home.matteopacini.me",
            "_acme-challenge.jellyfin.matteopacini.me",
            "_acme-challenge.metrics.matteopacini.me",
            "_acme-challenge.nextcloud.matteopacini.me",
            "_acme-challenge.photos.matteopacini.me"
          ],
          "route53:ChangeResourceRecordSetsRecordTypes": ["TXT"],
          "route53:ChangeResourceRecordSetsActions": ["UPSERT", "DELETE"]
        },
        "Null": {
          "route53:ChangeResourceRecordSetsNormalizedRecordNames": "false",
          "route53:ChangeResourceRecordSetsRecordTypes": "false",
          "route53:ChangeResourceRecordSetsActions": "false"
        }
      }
    },
    {
      "Sid": "ReadZone",
      "Effect": "Allow",
      "Action": "route53:ListResourceRecordSets",
      "Resource": "arn:aws:route53:::hostedzone/Z2W1U3HFCO6M27"
    },
    {
      "Sid": "FindZone",
      "Effect": "Allow",
      "Action": "route53:ListHostedZonesByName",
      "Resource": "*"
    },
    {
      "Sid": "WaitForChange",
      "Effect": "Allow",
      "Action": "route53:GetChange",
      "Resource": "arn:aws:route53:::change/*"
    }
  ]
}
```

That takes a new secret (e.g. `nexus/caddy-route53-env`) as Caddy's
`environmentFile`, after which the router user's TXT rights can go. A
new vhost's name must then be added here instead.

### Creating the caches and the CI tokens

On Nexus, after the deploy, through the private name:

```bash
export XDG_CONFIG_HOME=$(mktemp -d)
TOKEN=$(sudo atticusd-atticusadm make-token --sub admin --validity 1h \
  --create-cache atticus --create-cache atticus-pr \
  --configure-cache atticus --configure-cache atticus-pr \
  --configure-cache-retention atticus --configure-cache-retention atticus-pr \
  --pull atticus --pull atticus-pr)
nix run nixpkgs#attic-client -- login nexus https://cache.matteopacini.me "$TOKEN"
nix run nixpkgs#attic-client -- cache create atticus --public
nix run nixpkgs#attic-client -- cache create atticus-pr
nix run nixpkgs#attic-client -- cache configure atticus --retention-period "6 months"
nix run nixpkgs#attic-client -- cache configure atticus-pr --retention-period "14 days"
nix run nixpkgs#attic-client -- cache info atticus      # Public Key: atticus:…
nix run nixpkgs#attic-client -- cache info atticus-pr   # Public Key: atticus-pr:…
rm -rf "$XDG_CONFIG_HOME"; unset XDG_CONFIG_HOME TOKEN
```

The CI tokens (each printed once: paste it into GitHub, step 1 and 2
below, and clear the terminal):

```bash
sudo atticusd-atticusadm make-token --sub ci-main --validity 90d --push atticus --pull atticus
sudo atticusd-atticusadm make-token --sub ci-pr --validity 90d --push atticus-pr --pull atticus-pr
```

They expire after 90 days: mint and replace them before then.
Revocation: `sudo atticusd-atticusadm list-tokens`, then
`revoke-token --jti <first 8 characters>` for one token or
`revoke-token --sub ci-pr` for every token of a subject; running
servers apply it within about 10 s.

In the Atticus repository's settings, in this order:

1. Environment **`atticus-main`**: deployment branches, selected
   branches, one rule `main` (never `refs/pull/*`); no required
   reviewers. Its **environment secret** `ATTICUS_PUSH_TOKEN` = the
   `ci-main` token. Never also a repository secret of that name.
2. **Repository secret** `ATTICUS_PR_PUSH_TOKEN` = the `ci-pr` token
   (not a Dependabot secret).
3. **Repository variables** `ATTICUS_CACHE_PUBKEY` (`atticus:…`) and
   `ATTICUS_PR_CACHE_PUBKEY` (`atticus-pr:…`; only CI trusts it).
4. **Last**, `ATTICUS_CACHE_URL` = `https://atticus.matteopacini.me`:
   it switches CI on.

### Verifying

OpenSSL ≥ 3.5 for the ML-KEM group (`nix shell nixpkgs#openssl.bin`).

From the LAN (before and after the port forward):

```bash
dig +short atticus.matteopacini.me     # Nexus's LAN IP (router wildcard)
dig +short cache.matteopacini.me       # Nexus's LAN IP, as before
dig +short public.matteopacini.me      # the WAN IP, with the Forward Domain record
curl -sS https://atticus.matteopacini.me/atticus/nix-cache-info
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: cache.matteopacini.me' \
  https://atticus.matteopacini.me/main/nix-cache-info                # 421: Host must match the TLS name
```

From outside (a phone hotspot, or any host off the LAN and tailnet),
once the port forward is open:

```bash
dig +short atticus.matteopacini.me @1.1.1.1      # public.matteopacini.me. then the WAN IP
dig +short CAA atticus.matteopacini.me @1.1.1.1  # the two CAA values
openssl s_client -connect atticus.matteopacini.me:443 -servername atticus.matteopacini.me \
  -groups X25519MLKEM768 -brief </dev/null       # TLSv1.3, group X25519MLKEM768
openssl s_client -connect atticus.matteopacini.me:443 -servername atticus.matteopacini.me \
  -groups X25519 -brief </dev/null               # must fail: alert 40
openssl s_client -connect atticus.matteopacini.me:443 -servername atticus.matteopacini.me \
  -tls1_2 -brief </dev/null                      # must fail: alert 70
openssl s_client -connect atticus.matteopacini.me:443 -servername home.matteopacini.me \
  -groups X25519 -brief </dev/null               # must fail too: no classical handshake on 8443
curl -sS https://atticus.matteopacini.me/atticus/nix-cache-info                     # StoreDir: /nix/store …
curl -s -o /dev/null -w '%{http_code}\n' https://atticus.matteopacini.me/main/nix-cache-info   # 403
curl -s -o /dev/null -w '%{http_code}\n' -X DELETE \
  https://atticus.matteopacini.me/_api/v1/cache-config/atticus      # 403: no admin methods
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: cache.matteopacini.me' \
  https://atticus.matteopacini.me/main/nix-cache-info                # 421
curl -s --resolve home.matteopacini.me:443:"$(dig +short public.matteopacini.me @1.1.1.1)" \
  https://home.matteopacini.me/ | head -c 200; echo   # empty: the connection is dropped
curl -sS -m 5 https://cache.matteopacini.me/ || echo unreachable                    # unreachable (tailnet only)
```

From the tailnet, off the LAN:

```bash
dig +short cache.matteopacini.me       # nexus-ts. then a 100.x address
sudo nix store info --store https://cache.matteopacini.me/main    # via the netrc
curl -sS https://atticus.matteopacini.me/atticus/nix-cache-info   # over the internet, once forwarded
```

On Nexus: `journalctl -u r53-ddns -b` ("Pushed 1 records to AWS"),
`curl -sS https://atticus.matteopacini.me/atticus/nix-cache-info`
(loopback pin), `sudo fail2ban-client status caddy-atticus-auth`.

## Cache Key Encryption Key

atticusd seals every cache's signing key in the database with
AES-256-GCM under a key derived from a 32-byte key encryption key
(KEK). Without the KEK a server whose keys are sealed answers every
narinfo with 500, so it is as critical as the database backup.

- **Where it lives.** `secrets/nexus/atticus-kek.age`, encrypted to
  Nexus's post-quantum `ageKey` only. agenix decrypts it to
  `/run/agenix/nexus/atticus-kek` (tmpfs); atticusd and
  `atticusd-atticusadm` get it as the systemd credential
  `atticus-cache-kek` (`cacheKekFile`), never through the Nix store.
- **Backups never hold it.** The restic jobs back up `/diskpool/…` and
  the `pg_dumpall` output only; `/run` is not in any of them. Dumps
  hold the sealed keys; on restore, the KEK comes from agenix.
- **Old copies of the unsealed keys.** The restic snapshots of
  `pg_dumpall` from before `cache-keys encrypt` still hold `main`'s and
  `work`'s signing keys unsealed. They are kept and age out under the
  backup retention (decided; the keys are not rotated). The
  pre-upgrade dump of the move is age-encrypted and deleted after the
  soak (see below).
- **Missing file.** Until the file exists, evaluating Nexus fails with
  an assertion that names the command below, so nothing deploys
  without it.
- **Post-quantum only.** Nexus's agenix decrypts with age 1.4.0 and
  `AGE_PQC_REQUIRED=YES` (`hosts/Nexus/default.nix`), which refuses a
  file with any classical recipient. The same variable makes `age`
  1.4 refuse to encrypt to one (older age ignores it, so `age-inspect`
  is the check on the workstation). `repo-secrets` requires Nexus's
  post-quantum `ageKey` on every Nexus secret, with no ssh recipient
  beside it.

Create it (any machine with the repository; no identity needed),
writing the plaintext only to tmpfs:

```bash
cd secrets
openssl rand -base64 32 | AGE_PQC_REQUIRED=YES TMPDIR=/run/user/$(id -u) agenix -e nexus/atticus-kek.age
age-inspect nexus/atticus-kek.age      # "This file uses post-quantum encryption."
```

Seal the existing keys once, after the deploy:

```bash
sudo atticusd-atticusadm cache-keys status          # main, work: plaintext
sudo atticusd-atticusadm cache-keys encrypt --dry-run
sudo atticusd-atticusadm cache-keys encrypt
sudo -u postgres psql atticd -c 'VACUUM FULL cache;'   # drop the old plaintext tuples
sudo atticusd-atticusadm cache-keys status          # all sealed under the current key
sudo systemctl restart atticd
sudo nix store verify --store https://cache.matteopacini.me/main /run/current-system
```

If `cache-keys status` exits non-zero or narinfos fail with 500, the
server can't open a key: check `systemctl show atticd -p LoadCredential`
and that `/run/agenix/nexus/atticus-kek` exists.

Then make sealing mandatory: uncomment
`cache-key-encryption.require-encrypted = true;` in `attic.nix` and
deploy. atticusd then refuses to start with a plaintext key, and never
stores a new one unsealed.

## Storage on disk8

NARs and chunks live in `/mnt/disk8/atticus`, written directly to one
LUKS branch rather than through `/diskpool`:

- `RequiresMountsFor` on `atticd.service`: without disk8 mounted,
  atticusd does not start (instead of creating an empty store on `/`).
  The path is real, not a symlink, so a unit sandbox can allow exactly
  it.
- disk8 stays an ordinary read-write pool branch: other pool data may
  land on it, and mergerfs' `minfreespace` does not limit atticusd's
  direct writes. Retention and GC bound the cache. There is no
  free-space alert (decided; see "Disk space: accepted risk" above):
  watch `df -h /mnt/disk8`, and if it runs low shorten `atticus-pr`'s
  retention first. Never run `mergerfs.balance` on the pool (it would
  move the cache off disk8); `-E '*/atticus/*'` if it is ever needed.
- `hd-idle.nix` keeps disk8 spinning (`alwaysOnMappers`, resolved from
  `/dev/mapper/disk8` at start; the log names its by-id alias). A
  failed lookup stops hd-idle, which then spins nothing down.
- SnapRAID excludes `/atticus/` (`snapraid.nix`): the cache churns all
  day and is rebuilt by pushing again. Losing disk8 loses the cache's
  files (the database rows and signing keys survive); its other data is
  restored from parity as usual.
- PostgreSQL stays on the root SSD, reached over `/run/postgresql`
  only; atticusd needs no other path and no outbound network.

### One-time move from `/diskpool/attic`

Nexus deploys through comin, which holds each `deploy` commit until
`comin-deploy` releases it (`custom.autoDeploy.confirm`,
`docs/auto-deploy-handbook.md`). `deploy` only moves after
`build.yml` has logged into `cache.matteopacini.me` and pushed to it. So
the old atticd must stay up until CI has built and pushed the merge, and
comin has fetched and is holding it. Only then is atticd stopped for the
final copy and the switch. Run as root, in tmux. Nothing is deleted
until the last step.

**Before merging:**

1. **Prechecks** (read-only):

   ```bash
   du -sb /diskpool/attic ; du -sb /mnt/disk*/attic 2>/dev/null
   find /diskpool/attic -type f | wc -l
   df -B1 --output=target,avail /mnt/disk8
   # duplicates across branches: must print nothing
   find /mnt/disk*/attic -type f -printf '%P\n' 2>/dev/null | sort | uniq -d | head
   ```

   disk8's free space plus its own share of `attic` (hardlinked below)
   must cover the rest of the tree plus about 1 TB of headroom. If not,
   pick another branch and change `storagePath` (`attic.nix`) and
   `alwaysOnMappers` (`hd-idle.nix`).
2. **Hold comin:** `comin-deploy mode` (note it), then
   `comin-deploy mode manual`. Release nothing from the herdr Deploy
   panel until step 8.
3. **Pre-copy, with atticd still running**, branch by branch, straight
   to disk:

   ```bash
   install -d -o atticd -g atticd -m 0750 /mnt/disk8/atticus
   cp -aln /mnt/disk8/attic/. /mnt/disk8/atticus/      # disk8's share: hardlinks
   for n in 0 1 2 3 4 5 6 7 9; do
     [ -d /mnt/disk$n/attic ] || continue
     rsync -aHAXS --info=progress2 /mnt/disk$n/attic/ /mnt/disk8/atticus/
   done
   ```

   If step 1 found duplicates, copy the merged view instead:
   `rsync -aHAXS --info=progress2 /diskpool/attic/ /mnt/disk8/atticus/`.
4. **Recipients for the database dump, and Nexus's age** (on a
   workstation with the repository; the recipients are public keys: copy
   the file to Nexus's `/root`):

   ```bash
   nix eval --raw -f lib/ssh-mesh.nix hosts --apply \
     'h: builtins.concatStringsSep "\n" (map (n: h.${n}.ageKey) [ "Nexus" "BrightFalls" "NightSprings" "NightSprings-NixOS" ])' \
     > atticd-dump.recipients
   echo "$(nix eval --raw .#nixosConfigurations.Nexus.pkgs.age.outPath)/bin/age"   # AGE below
   ```

**Merge, then cut over:**

5. **Merge.** `build.yml` pushes the new systems to the old atticd and
   moves `deploy`. On Nexus, wait until `comin status` shows the new
   generation built and waiting for confirmation.
6. **Quiesce:**

   ```bash
   systemctl stop backup.timer snapraid-scrub.timer
   systemctl is-active backup-job.service snapraid-scrub.service   # inactive
   systemctl mask --runtime --now atticd.service   # nothing starts it again until step 8
   ```

   From here until step 8, pushes and pulls fail.
7. **Dump, final copy, verify:**

   ```bash
   umask 077
   AGE=<the path from step 4, ending in /bin/age>
   sudo -u postgres pg_dump -Fc atticd \
     | AGE_PQC_REQUIRED=YES "$AGE" -R /root/atticd-dump.recipients -o /root/atticd-pre-atticus.dump.age
   "${AGE}-inspect" /root/atticd-pre-atticus.dump.age   # post-quantum
   # The delta since step 3, including CI's push from step 5; no --delete.
   cp -aln /mnt/disk8/attic/. /mnt/disk8/atticus/
   for n in 0 1 2 3 4 5 6 7 9; do
     [ -d /mnt/disk$n/attic ] || continue
     rsync -aHAXS /mnt/disk$n/attic/ /mnt/disk8/atticus/
   done
   cat /mnt/disk8/atticus/VERSION                                          # 1
   rsync -aHAXn --itemize-changes /diskpool/attic/ /mnt/disk8/atticus/ | head   # empty: nothing missing
   rsync -aHAXn --delete --itemize-changes /diskpool/attic/ /mnt/disk8/atticus/ | grep -c deleting
   ```

   The last count is the files GC deleted after the pre-copy: orphans
   in the new tree, harmless. Add `--checksum` to the first dry run for
   a full content check (reads both trees once). Keep a copy of the
   `.age` dump off Nexus too; it is encrypted, so any storage will do.
8. **Switch:**

   ```bash
   systemctl unmask --runtime atticd.service
   comin-deploy switch     # or the panel's Switch now; reboot if comin staged it for boot
   ```

   atticusd starts on `/mnt/disk8/atticus` and applies its database
   migrations (about 30 s). Check:

   ```bash
   journalctl -u atticd -b --no-pager | tail
   journalctl -u hd-idle -b | grep keeping          # keeping …/by-id/… spun up
   grep -n atticus /etc/snapraid.conf               # exclude /atticus/
   sudo nix store verify --store https://cache.matteopacini.me/main /run/current-system
   sudo attic-push-closure main /run/current-system
   find /mnt/disk8/atticus -newer /mnt/disk8/atticus/VERSION -type f | head
   ```

9. **Re-arm:** `systemctl start backup.timer snapraid-scrub.timer`, and
   `comin-deploy mode <the mode from step 2>`.
10. **Clean up** after a few days of soak:

    ```bash
    systemctl stop backup.timer
    rm -rf /mnt/disk[0-9]/attic                       # every branch, disk8's hardlinks too
    snapraid diff | tail                              # removed ≈ the old file count
    systemctl start backup.timer
    shred -u /root/atticd-pre-atticus.dump.age /root/atticd-dump.recipients
    ```

    Delete the off-box copy of the dump too, then drop the
    `/diskpool/attic` tmpfiles rule from `attic.nix`.

**Rollback** (before step 10), locally on Nexus: CI can only move
`deploy` after it has pushed to `cache.`, and the database can't serve
attic once Atticus has migrated it, so a revert can't come back through
comin until the old server runs again.

```bash
comin-deploy mode manual
systemctl mask --runtime --now atticd.service
install -m 600 -o postgres /dev/null /run/atticd.dump    # tmpfs, readable by postgres only
"$AGE" -d -i /etc/agenix/host-pq.key /root/atticd-pre-atticus.dump.age > /run/atticd.dump
sudo -u postgres dropdb atticd && sudo -u postgres createdb -O atticd atticd \
  && sudo -u postgres pg_restore -d atticd /run/atticd.dump
shred -u /run/atticd.dump
systemctl unmask --runtime atticd.service
nixos-rebuild list-generations | tail -3
nixos-rebuild switch --rollback                  # the generation before the switch
```

The old atticd then serves `/diskpool/attic`, untouched since step 6
(the restore takes about 80 s). Chunks pushed after the switch remain
on disk8 as orphans. Then revert this change on `master`; CI can reach
the old atticd again, and comin holds the revert for `comin-deploy
switch`. Restore the comin mode last.

## Gotchas

- **Self-resolution**: Nexus would resolve the cache domain via public
  DNS to its own tailnet address, tying its substituter to tailscaled,
  and `atticus.` to the WAN address. `networking.hosts."127.0.0.1"` in
  `attic.nix` pins both to loopback. LAN clients are covered by the
  router's split DNS instead.
- **fail2ban**: both cache vhosts are exempted from the
  `caddy-botsearch` jail (`fail2ban.nix`) — narinfo 404s are normal
  cache misses, and the jail would ban a legitimate client after two of
  them. The `caddy-http-auth` jail still applies to `cache.`: a client
  hammering with an expired token gets banned
  (`sudo fail2ban-client unban <ip>`). `atticus.` has its own short,
  fixed-ban jail for 401s only (see [Endpoint](#endpoint)).
- **Caddy body cap**: 8 GB per request on both cache vhosts — generous
  for the largest NARs while bounding what an attacker can stream.
- **`attic use` considered harmful**: it recreates the per-user
  overrides described above. Use `attic login` (token only) and let the
  system config handle substitution.
- **Backups**: the `atticd` PostgreSQL database is included in
  `pg_dumpall` (metadata and the sealed signing keys, small; never the
  KEK). `/mnt/disk8/atticus` chunk data is
  deliberately **not** backed up to B2 — cache contents are
  re-creatable, and backing them up would reinstate the storage costs
  this migration removed. SnapRAID excludes it too (see
  [Storage on disk8](#storage-on-disk8)).

## Changelog

| Date | Change |
|------|--------|
| 2026-06-09 | Migrated from Fly.io + R2 to self-hosted atticd on Nexus; Fly apps destroyed, R2 bucket emptied (#282) |
| 2026-06-09 | Single `main` cache; signing key trusted; hairpin loopback pin; netrc on Nexus + WorkLaptop; CI rewired (#283) |
| 2026-06-10 | Cache config moved to system nix level via `custom.nix-core.atticCache`; flake `nixConfig` dropped (#284) |
| 2026-06-10 | `attic-client` removed from systemPackages; push script + `wipe-user-nix-config.sh` added (#285) |
| 2026-06-10 | BrightFalls adopted the cache (#286) |
| 2026-06-10 | Push script generalized to `attic-push-closure`, defined once in `modules/shared/` (#287) |
| 2026-06-13 | `pr-build.yml` pushes the PR candidate toplevel to `main` so post-merge master builds are cache hits (#304) |
| 2026-07-16 | `attic-push-closure` takes the cache name as its first argument (was hardcoded to `main`) |
| 2026-12 | Server switched to Atticus (flake input `atticus`, module imported directly); storage moved to `/mnt/disk8/atticus`; cache key encryption key; public vhost `atticus.matteopacini.me` on its own port with DDNS `public.matteopacini.me`; caches `atticus` and `atticus-pr` |
