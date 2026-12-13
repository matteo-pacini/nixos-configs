{
  config,
  inputs,
  pkgs,
  ...
}:
let
  # The cache's chunks and NARs, on one HDD branch of the pool rather than
  # through /diskpool: atticusd's reads then never wake the other disks.
  # hd-idle.nix keeps this disk spinning, snapraid.nix excludes the tree,
  # and the copy from /diskpool/attic is in docs/nexus/attic-cache-handbook.md.
  storagePath = "/mnt/disk8/atticus";

  kek = config.age.secrets."nexus/atticus-kek";
in
{
  # atticusd's static user: the module defaults to DynamicUser, whose UID is
  # recycled across restarts and so can't safely own the storage. Defining
  # the user statically makes systemd use it instead (systemd.exec(5),
  # DynamicUser=), and enables Postgres peer auth.
  users.users.atticd = {
    isSystemUser = true;
    group = "atticd";
  };
  users.groups.atticd = { };

  systemd.tmpfiles.rules = [
    # The pre-disk8 tree, kept as the rollback copy until it is deleted.
    "d /diskpool/attic 0750 atticd atticd"
    "d ${storagePath} 0750 atticd atticd"
  ];

  # atticusd creates an empty store wherever storage.path points. Without
  # disk8 mounted that would be the root filesystem, answering every NAR
  # the database lists with an error.
  systemd.services.atticd.unitConfig.RequiresMountsFor = [ storagePath ];

  # Public DNS resolves cache.matteopacini.me to Nexus's own tailnet
  # address, and atticus.matteopacini.me to the WAN address, which only
  # loops back through the router's NAT; pin both to loopback (Caddy
  # listens on *:443) so Nexus reaches its own cache without tailscaled or
  # the router. LAN clients get the LAN IP via the router's split DNS.
  networking.hosts."127.0.0.1" = [
    "cache.matteopacini.me"
    "atticus.matteopacini.me"
  ];

  custom.nix-core.atticCache = {
    enable = true;
    netrcFile = config.age.secrets."nexus/attic-netrc".path;
  };

  # The cache signing keys are sealed with this key once
  # `atticusd-atticusadm cache-keys encrypt` has run, and a server without
  # it then fails every narinfo. agenix only copies a file that exists, so
  # check here, before anything is built, rather than deploy without it.
  assertions = [
    {
      assertion = builtins.pathExists kek.file;
      message = ''
        secrets/nexus/atticus-kek.age is missing: atticusd's cache key encryption key.
        Create it from the repository root (docs/nexus/attic-cache-handbook.md, "Cache key encryption key"):
          cd secrets && openssl rand -base64 32 | AGE_PQC_REQUIRED=YES TMPDIR=/run/user/$(id -u) agenix -e nexus/atticus-kek.age
      '';
    }
  ];

  # Token generation:
  #   sudo atticusd-atticusadm make-token --sub matteo --validity 2y \
  #     --pull '*' --push '*' --create-cache '*'
  services.atticusd = {
    enable = true;
    package = inputs.atticus.packages.${pkgs.stdenv.hostPlatform.system}.atticus-server;
    # The flake input's module is imported directly (flake.nix), without the
    # overlay this would otherwise add from atticus's own flake-compat.
    useFlakeCompatOverlay = false;

    # Contains ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64
    environmentFile = config.age.secrets."nexus/attic-env".path;

    # Passed as a systemd credential to atticd and to atticusd-atticusadm.
    cacheKekFile = kek.path;

    # TODO: keep the internal caches off atticus.matteopacini.me. Through
    # that name (caddy.nix) atticusd accepts pushes and missing-paths queries
    # for any cache a token may push to, main and work included. The intended
    # scoping, once atticusd has it: atticus.matteopacini.me serves only
    # atticus and atticus-pr; cache.matteopacini.me serves main and work.
    # Whether atticusd scopes by Host (Caddy passes it unchanged) or by
    # listener (then caddy.nix's publicUpstream moves) is not decided yet.
    # Until it ships, the router must not forward WAN 443 here
    # (docs/nexus/attic-cache-handbook.md, "The Public Cache").
    # WAIT-FOR manual: none (checked 2026-12-13)

    settings = {
      listen = "127.0.0.1:8080"; # Exposed via Caddy only

      # No api-endpoint: the server then derives it from each request's
      # Host, so clients of cache.matteopacini.me (tailnet, LAN) and of
      # atticus.matteopacini.me (the internet) each push to the name they
      # used. Caddy sets X-Forwarded-Proto, which makes the scheme https.
      # The allowlist keeps any other Host from becoming an endpoint.
      allowed-hosts = [
        "cache.matteopacini.me"
        "atticus.matteopacini.me"
      ];

      # user= must be explicit: since attic-0-unstable-2026-07-06
      # (SeaORM 2.0 / sqlx 0.9 bump) a username-less URL makes the
      # client connect as "anonymous", breaking peer auth.
      # https://github.com/zhaofengli/attic/issues/352
      database.url = "postgresql:///atticd?host=/run/postgresql&user=atticd";

      storage = {
        type = "local";
        path = storagePath;
      };

      # Large chunks: fewer files on the disk.
      # (Module default is 16-64KB chunks, tuned for dedup.)
      chunking = {
        nar-size-threshold = 1048576; # 1MB - don't chunk small packages
        min-size = 65536; # 64KB min
        avg-size = 262144; # 256KB target
        max-size = 1048576; # 1MB max
      };

      compression.type = "zstd";

      # Once `atticusd-atticusadm cache-keys encrypt` has sealed every cache's
      # signing key (docs/nexus/attic-cache-handbook.md, "Cache Key Encryption
      # Key"), uncomment: atticusd then refuses to start with a plaintext key
      # and never stores a new one unsealed.
      # cache-key-encryption.require-encrypted = true;

      garbage-collection = {
        interval = "12 hours";
        default-retention-period = "3 months";
      };
    };
  };
}
