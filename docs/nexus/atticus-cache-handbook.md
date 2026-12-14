# Nexus Atticus Cache Handbook

Self-hosted Nix binary cache, run with
[atticus](https://github.com/matteo-pacini/atticus), a fork of attic that
speaks the same protocol. It replaced the former Fly.io + Cloudflare R2
deployment on 2026-06-09/10 (PRs #282–#287), and attic itself on
2026-12-14, with an empty cache.

## Quick Reference

| Item | Value |
|------|-------|
| Public URL | `https://cache.matteopacini.me` (`lib/atticus-cache.nix`) |
| Cache name | `main` (single cache, all hosts + CI) |
| Cache visibility | private (token required for pull and push) |
| Signing key | `publicKey` in `lib/atticus-cache.nix` |
| NAR/chunk storage | `/mnt/disk8/atticus` (owner `atticd:atticd`), outside the pool, never spun down, no parity |
| Metadata DB | PostgreSQL, database `atticd`, socket peer auth |
| atticusd listen | `127.0.0.1:8080` (Caddy-only), unit `atticd.service` |
| Server config | `hosts/Nexus/services/atticus.nix` |
| Client wiring | `custom.nix-core.atticusCache` (NixOS + Darwin modules) |
| Server JWT secret | agenix `nexus/atticus-env` (HS256) |
| Cache key KEK | agenix `nexus/atticus-cache-kek` |
| Client tokens (netrc) | agenix `<host>/atticus-netrc`, one subject per adopter host |
| Admin CLI (server) | `atticusd-atticusadm` (on Nexus) |
| Push helper (clients) | `atticus-push-closure <cache> <store-path>...` |

## Architecture Overview

```mermaid
flowchart LR
    subgraph clients [Clients]
        U[user nix commands] --> D[nix-daemon]
        R[sudo rebuilds] --> D
        CI[GitHub Actions<br/>atticus client]
    end

    D -->|"substitution<br/>netrc auth"| C
    CI -->|"atticus push main"| C

    subgraph nexus [Nexus]
        C[Caddy :443<br/>cache.matteopacini.me] -->|reverse proxy| A[atticusd :8080<br/>127.0.0.1 only]
        A --> S[("/mnt/disk8/atticus<br/>zstd chunks")]
        A --> P[("PostgreSQL<br/>atticd db")]
    end
```

Key properties:

- **One cache (`main`) for everything.** Atticus deduplicates chunks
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
- **One disk, always spinning.** The chunks live on disk8 itself, not on
  the mergerfs pool, so a lookup wakes no other disk; `hd-idle.nix` never
  spins disk8 down. disk8 stays a pool branch for other files, so the
  same directory also shows at `/diskpool/atticus`. SnapRAID leaves
  `/atticus/` out of parity (`snapraid.nix`): see
  [Gotchas](#gotchas) for what a disk8 failure means.

## How Clients Are Wired

Adopter hosts enable the shared module option:

```nix
custom.nix-core.atticusCache = {
  enable = true;
  netrcFile = config.age.secrets."<host>/atticus-netrc".path;
};
```

This lands three settings in the **system** `nix.conf`
(`modules/shared/nix-core-common.nix`, imported on NixOS and Darwin):

- `extra-substituters = https://cache.matteopacini.me/main`
- `extra-trusted-public-keys = main:...`
- `netrc-file = /run/agenix/<host>/atticus-netrc`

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
   `"<host>/atticus-netrc.age"` for it.
3. Create the secret (netrc format, see below) encrypted to that key,
   under `secrets/<host>/atticus-netrc.age`.
4. Wire `age.secrets."<host>/atticus-netrc"` in `hosts/<host>/secrets.nix`
   (`lib/mk-host.nix` already imports agenix and sets `age.identityPaths`).
5. Enable `custom.nix-core.atticusCache` as above; rebuild.

### The installer ISO exception

`nixosConfigurations.InstallerISO` also enables `atticusCache`, but has no
host SSH key, so agenix can't decrypt a netrc at boot. Instead the ISO
**bakes** an existing host's decrypted netrc into the image at build
time (`ATTICUS_NETRC_FILE` + `--impure`, see
`hosts/InstallerISO/default.nix`) with `netrcFile = "/etc/nix/netrc"`.
The token sits world-readable in the ISO's nix store — keep the image
private.

## Authentication & Tokens

- The **server** signs and verifies client tokens (HS256 JWTs) with the
  secret in the agenix secret `nexus/atticus-env`
  (`ATTICUS_SERVER_TOKEN_ALGORITHM=hs256`,
  `ATTICUS_SERVER_TOKEN_SECRET_BASE64`). HMAC-SHA256 with a 256-bit key
  is already post-quantum: Grover's algorithm at best halves it to about
  128 bits. ML-DSA-44 would only pay off on a server that verifies tokens
  without minting them, and its ~3.6 KB tokens sit close to the
  4096-byte netrc password limit, past which Nix ignores the password.
- **Clients** authenticate with a token embedded in a netrc file:

  ```
  machine cache.matteopacini.me
  password <token>
  ```

  Nix sends it as HTTP basic auth; atticus reads the password field as
  the bearer token.

### Generating tokens

On Nexus. `make-token` records each token in the database (the subject,
grants and expiry, never the token), so it needs the running server's
database, and `list-tokens` shows them. One subject per host, so each can
be revoked alone:

```bash
# a host's netrc (secrets/<host>/atticus-netrc.age)
sudo atticusd-atticusadm make-token --sub <host> --validity 79y \
  --pull main --push main

# CI (the ATTICUS_TOKEN repository secret)
sudo atticusd-atticusadm make-token --sub github-actions --validity 1y \
  --pull main --push main

# interactive / personal (every permission on every cache)
sudo atticusd-atticusadm make-token --sub matteo --validity 79y \
  --pull '*' --push '*' --delete '*' --create-cache '*' \
  --configure-cache '*' --configure-cache-retention '*' --destroy-cache '*'

sudo atticusd-atticusadm list-tokens
```

`--validity` cannot reach past 2106-02-07: atticus caps `exp` at
2^32 − 1 seconds and silently clamps anything later. `79y` lands in 2105.

### Issuing a host's netrc

Keep the token off the terminal and the unencrypted root filesystem: on
Nexus, write it to root-only tmpfs and encrypt it there with the age that
agenix uses (`nix eval --raw .#nixosConfigurations.Nexus.config.age.ageBin`
on the workstation; age ≥ 1.3 is needed for post-quantum recipients):

```bash
sudo -i
umask 077
mkdir -m 700 /run/atticus-token
AGE=<the path above, ending in /bin/age>
atticusd-atticusadm make-token --sub <host> --validity 79y --pull main --push main \
  | awk '{ print "machine cache.matteopacini.me"; print "password " $0 }' \
  | "$AGE" -r "<the host's ageKey from lib/ssh-mesh.nix>" -o /run/atticus-token/atticus-netrc.age
```

Copy only the ciphertext to the workstation as
`secrets/<host>/atticus-netrc.age`, then `rm -r /run/atticus-token`.
Deploy the host.

### Revoking a token

Revocation is per subject, and running servers apply it within about 10
seconds:

```bash
sudo atticusd-atticusadm revoke-token --sub <host> --reason "<why>"
```

Tokens minted after the command returns are unaffected, so issue the host
a new one ([Issuing a host's netrc](#issuing-a-hosts-netrc)), or update
the `ATTICUS_TOKEN` GitHub Actions secret for `github-actions`. Scrub the
old token from shell history if it was ever pasted into a terminal (see
[Cleaning Up Legacy Client State](#cleaning-up-legacy-client-state)).

### Rotating the server signing key

Only needed if `nexus/atticus-env` itself leaked: a new secret invalidates
**every** token at once.

1. On the workstation, write the new secret straight into age, encrypted
   to Nexus's `ageKey` (`nix shell nixpkgs#age`):

   ```bash
   printf 'ATTICUS_SERVER_TOKEN_ALGORITHM=hs256\nATTICUS_SERVER_TOKEN_SECRET_BASE64=%s\n' \
     "$(head -c 32 /dev/urandom | base64)" \
     | age -r "$(nix eval --raw -f lib/ssh-mesh.nix hosts.Nexus.ageKey)" \
       -o secrets/nexus/atticus-env.age
   ```

2. Deploy Nexus. atticusd reads the key only when it starts, and a switch
   that changes only the secret does not restart it: `sudo systemctl
   restart atticd` after the switch (or wait for the next boot). From then
   on every old token gets 401s.
3. Issue every host a new netrc and CI a new token (above), and deploy
   the hosts.
4. Each other host gets 401s from the cache until it deploys its new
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

Rules that make this safe where `atticus use` is not:

- **Always `extra-substituters` / `extra-trusted-public-keys`** — the
  un-prefixed keys *replace* the system lists instead of appending,
  which silently disconnects you from every other cache.
- `netrc-file` must be an absolute path (no `~` expansion in nix.conf).
- If your user is not trusted by the daemon, `extra-substituters` is
  honored only if the admin lists the cache in `trusted-substituters`.
- Never run `atticus use` — it writes un-prefixed overrides (see
  [Gotchas](#gotchas)).

## Pushing to the Cache

### `atticus-push-closure` (adopter hosts)

```bash
sudo atticus-push-closure main /run/current-system     # the usual case
sudo atticus-push-closure main ./result                # a build output
```

Defined once in `modules/shared/atticus-push-closure.nix`; `atticus-cli
<subcommand>...` (`modules/shared/atticus-cli.nix`) runs any other client
command the same way. Both are root-only (the token lives in the
root-readable netrc) and log in with `atticus login --ephemeral`, which
writes no client config: the token goes in on stdin, not as an argument
other users could see in `ps`, and its private copy is removed on exit.

### Ad-hoc (any machine, nothing installed)

```bash
nix shell github:matteo-pacini/atticus#atticus-client
eval "$(atticus login --ephemeral nexus https://cache.matteopacini.me -)"   # paste the token, then Ctrl-D
atticus push main /run/current-system
rm -rf "$ATTICUS_EPHEMERAL_DIR"
```

### CI

All three workflows (`build.yml`, `pr-build.yml`, `build-package.yml`)
push build results to `main` with the `ATTICUS_TOKEN` repository secret.
They read the endpoint, cache name and public key from
`lib/atticus-cache.nix`, and never run `atticus login`: `ATTICUS_ENDPOINT`
and `ATTICUS_TOKEN` in the environment define the client's server.

Atticus has no public binary cache, so CI writes the netrc and the
substituter lines into `~/.config/nix` itself, with no client, and only
then builds the client from the locked `atticus` input
(`nix build --inputs-from . atticus#atticus-client`). Each push includes
the client, so the next run substitutes it from `main` instead of
compiling it; the first run after an atticus or nixpkgs bump compiles it.

`pr-build.yml` pushes the PR's candidate toplevel (`result`) so the
post-merge master build in `build.yml` is a cache hit rather than a
full rebuild. Because atticus dedups chunks globally, this adds only the
PR's delta over what `build.yml` already pushed — not a second copy of
the closure. Merged paths get re-pinned by `build.yml`; abandoned-PR
paths carry no special retention and simply age out under the
server-wide GC window. This is why a separate short-retention "PR
cache" was not created: global dedup already makes the second push
disk-cheap, and a second cache would only add a substituter lookup per
build plus its own token and upkeep.

## Cache Administration (on Nexus)

### One-shot authenticated admin session

`atticus cache configure` needs permissions the hosts' tokens do not
have. Mint a short-lived admin token and log in ephemerally with it,
piped straight from `make-token`:

```bash
nix shell github:matteo-pacini/atticus#atticus-client
eval "$(sudo atticusd-atticusadm make-token --sub admin --validity 1h \
  --pull main --configure-cache main --configure-cache-retention main \
  | atticus login --ephemeral nexus https://cache.matteopacini.me -)"

# ... admin commands here ...

rm -rf "$ATTICUS_EPHEMERAL_DIR"
```

The commands below assume this session.

### Retention period

```bash
atticus cache configure main --retention-period "1 year"
atticus cache info main      # verify
```

Per-cache retention (stored in the DB) overrides the server-wide
`default-retention-period` in `hosts/Nexus/services/atticus.nix`, which
keeps applying to any future caches. Prefer editing `atticus.nix` while
`main` is the only cache — it lives in git.

### Mirroring upstream (cache.nixos.org) paths

By default atticus skips paths signed by `cache.nixos.org-1` on push
(shown as `N in upstream`). cache.nixos.org is **not** append-only
anymore — its first real GC ran 2026-02-19 (~100 TiB of image
artifacts) and broader NAR GC is openly planned — so mirroring what
you depend on is a legitimate hedge.

```bash
# replace the upstream key list with a nonexistent key name
atticus cache configure main --upstream-cache-key-name disabled
```

After this, pushes include nixpkgs-built paths; pair it with a long
retention period or the mirror gets GC'd anyway. Trade-offs: the first
full-closure push uploads everything upstream used to absorb, and CI
pushes grow accordingly. Pull preference is unaffected
(cache.nixos.org priority 40 beats this cache's 41; ours is the
fallback).

```mermaid
flowchart TD
    A[atticus push main PATH] --> B{path signed by an<br/>upstream key name?}
    B -- "yes (default: cache.nixos.org-1)" --> C[skipped - 'in upstream']
    B -- "no / key list set to 'disabled'" --> D[uploaded + stored]
```

### Checking cache size

```bash
du -sh /mnt/disk8/atticus        # actual disk usage (compressed, deduped)

sudo -u postgres psql atticd -c \
  "SELECT count(*) AS chunks,
          pg_size_pretty(sum(file_size)::bigint)  AS on_disk,
          pg_size_pretty(sum(chunk_size)::bigint) AS uncompressed
   FROM chunk;"
```

### Regenerating the signing keypair

```bash
atticus cache configure main --regenerate-keypair
```

Blast radius: every previously-pushed path becomes untrusted, and the
new public key must go into `publicKey` in `lib/atticus-cache.nix`, which
every host's `extra-trusted-public-keys` and CI read. Avoid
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

## Gotchas

- **Self-resolution**: Nexus would resolve the cache domain via public
  DNS to its own tailnet address, tying its substituter to tailscaled.
  `networking.hosts."127.0.0.1"` in `atticus.nix` pins it to loopback.
  LAN clients are covered by the router's split DNS instead.
- **fail2ban**: the cache vhost is exempted from the `caddy-botsearch`
  jail (`fail2ban.nix`) — narinfo 404s are normal cache misses, and the
  jail would ban a legitimate client after two of them. The
  `caddy-http-auth` jail still applies: a client hammering with an
  expired token gets banned (`sudo fail2ban-client unban <ip>`).
- **Caddy body cap**: 8 GB per request on the cache vhost — generous
  for the largest NARs while bounding what an attacker can stream.
- **`atticus use` considered harmful**: it recreates the per-user
  overrides described above. Use `atticus login --ephemeral` (token
  only) and let the system config handle substitution.
- **Backups**: the `atticd` PostgreSQL database is included in
  `pg_dumpall` (metadata only, small). `/mnt/disk8/atticus` chunk data is
  deliberately **not** backed up to B2 — cache contents are
  re-creatable, and backing them up would reinstate the storage costs
  this migration removed — nor covered by SnapRAID parity.
- **disk8 failure loses the cache**, while the database still lists its
  chunks. After replacing disk8 (`docs/nexus/disk-failure-handbook.md`),
  start the cache over: stop `atticd`, drop and recreate the `atticd`
  database (`sudo -u postgres dropdb atticd && sudo -u postgres createdb
  -O atticd atticd`), start `atticd`, recreate `main` with an admin
  session (`atticus cache create main`; caches are private by default), and roll out its new
  public key as in
  [Regenerating the signing keypair](#regenerating-the-signing-keypair).
- **The KEK** (`nexus/atticus-cache-kek`) decrypts every cache signing
  key in the database. Without it they are unusable, and `main` needs a
  new keypair. It is backed up as its agenix ciphertext in git, apart
  from the database dumps. `sudo atticusd-atticusadm cache-keys status`
  shows how each key is stored.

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
| 2026-12-14 | attic replaced by atticus on the server, every host and CI, starting from an empty cache: HS256 tokens, one subject per host, cache signing keys encrypted under a KEK, storage on `/mnt/disk8/atticus` outside the pool, renames to `atticusCache`, `atticus-netrc`, `atticus-push-closure`, `atticus-cli` |
