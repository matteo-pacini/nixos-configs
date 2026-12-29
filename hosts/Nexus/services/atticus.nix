{ config, inputs, ... }:
{
  # Also disables nixpkgs' services.atticd.
  imports = [ inputs.atticus.nixosModules.atticusd ];

  # The module defaults to DynamicUser, whose UID is recycled
  # across restarts and so can't safely own storage on /mnt/disk8.
  # Defining the user statically makes systemd use it instead
  # (systemd.exec(5), DynamicUser=), and enables Postgres peer auth.
  users.users.atticd = {
    isSystemUser = true;
    group = "atticd";
  };
  users.groups.atticd = { };

  # The cache lives on disk8 itself, outside the mergerfs pool, which keeps
  # disk8 as a branch for other files (so it also shows at /diskpool/atticus).
  # Its reads and writes wake one disk, which hd-idle.nix never spins down,
  # instead of whichever pool disks mfs spread the chunks over. SnapRAID
  # leaves it out of parity (snapraid.nix): the cache is re-creatable.
  systemd.tmpfiles.rules = [
    "d /mnt/disk8/atticus 0750 atticd atticd"
  ];

  # Public DNS resolves cache.matteopacini.me to Nexus's own tailnet
  # address; pin it to loopback (Caddy listens on *:443) so Nexus's
  # substituter does not depend on tailscaled. LAN clients get the LAN
  # IP via the router's split DNS.
  networking.hosts."127.0.0.1" = [ "cache.matteopacini.me" ];

  custom.nix-core.atticusCache = {
    enable = true;
    netrcFile = config.age.secrets."nexus/atticus-netrc".path;
  };

  # Token generation, one subject per host so each can be revoked alone:
  #   sudo atticusd-atticusadm make-token --sub <host> --validity 79y \
  #     --pull main --push main
  services.atticusd = {
    enable = true;

    # ATTICUS_SERVER_TOKEN_ALGORITHM=hs256 and ATTICUS_SERVER_TOKEN_SECRET_BASE64
    environmentFile = config.age.secrets."nexus/atticus-env".path;

    # Encrypts the cache signing keys in the database. Without it they
    # cannot be decrypted: the cache needs a new keypair, and every client
    # its new public key.
    cacheKekFile = config.age.secrets."nexus/atticus-cache-kek".path;

    settings = {
      listen = "127.0.0.1:8080"; # Exposed via Caddy only
      api-endpoint = "https://cache.matteopacini.me/";
      allowed-hosts = [ "cache.matteopacini.me" ];

      # user= must be explicit: under sqlx 0.9 (SeaORM 2.0) a username-less
      # URL makes the client connect as "anonymous", breaking peer auth.
      # https://github.com/zhaofengli/attic/issues/352
      database.url = "postgresql:///atticd?host=/run/postgresql&user=atticd";
      # The default 30s ran out during a disk stall on 2026-12-26: uploads failed with HTTP 500.
      database.acquire-timeout = "90s";

      storage = {
        type = "local";
        path = "/mnt/disk8/atticus";
      };

      # Large chunks: fewer files on disk8.
      # (Atticus's own defaults are 16-256KB chunks, tuned for dedup.)
      chunking = {
        nar-size-threshold = 1048576; # 1MB - don't chunk small packages
        min-size = 65536; # 64KB min
        avg-size = 262144; # 256KB target
        max-size = 1048576; # 1MB max
      };

      compression.type = "zstd";

      # Collects what nobody has pushed or pulled for this long. main also
      # mirrors cache.nixos.org paths (its upstream key list is "disabled"),
      # a hedge against cache.nixos.org's own garbage collection, so it keeps
      # them for longer than a cache of our own builds would need.
      garbage-collection = {
        interval = "12 hours";
        default-retention-period = "6 months";
      };

      # Every cache signing key is encrypted under the KEK; refuse any that
      # is not, such as one written into the database directly.
      cache-key-encryption.require-encrypted = true;
    };
  };
}
