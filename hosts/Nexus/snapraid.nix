{
  lib,
  pkgs,
  config,
  ...
}:
let
  diskNumbers = lib.range 0 9;
  envFile = config.age.secrets."nexus/janitor.env".path;
in
{
  services.snapraid = {
    enable = true;
    dataDisks = lib.listToAttrs (
      map (n: {
        name = "d${toString n}";
        value = "/mnt/disk${toString n}";
      }) diskNumbers
    );
    contentFiles = map (n: "/mnt/disk${toString n}/snapraid.content") diskNumbers;
    # Order is load-bearing: the module assigns parity levels by position, so
    # the first entry becomes "parity" and the second "2-parity". Never drop
    # the first to run on one parity disk — that relabels parity2's file as
    # level-1 parity and the next sync silently corrupts it. To take a parity
    # disk out of service, unmount it and pause sync + scrub instead.
    parityFiles = [
      "/mnt/parity1/snapraid.parity"
      "/mnt/parity2/snapraid.2-parity"
    ];
    exclude = [
      "*.unrecoverable"
      "/tmp/"
      "/lost+found/"
      # Immich regenerable caches: constantly rewritten (thumbnail/transcode
      # jobs) so they churn parity under a live sync, and are rebuilt on demand
      # anyway. Also omitted from the immich restic repo for the same reason.
      "/immich/thumbs/"
      "/immich/encoded-video/"
      # atticusd's chunks (/mnt/disk8/atticus, services/attic.nix): pushes and
      # GC rewrite and delete them around the clock, which leaves parity holes
      # for every other disk between syncs, and a lost cache is rebuilt by
      # pushing again. Rooted, so it matches only that tree, not /attic/.
      "/atticus/"
    ];
    touchBeforeSync = true;
    scrub = {
      interval = "Sun *-*-* 06:00:00";
      plan = 12;
      olderThan = 10;
    };
  };

  systemd.services = {
    "snapraid-scrub".serviceConfig = {
      IOSchedulingClass = "idle";
      RestrictAddressFamilies = lib.mkForce [
        "AF_UNIX"
        "AF_INET"
        "AF_INET6"
      ];
      ExecStartPre = "${pkgs.telegram-notify}/bin/telegram-notify '🔍 SnapRAID scrub starting...'";
      ExecStartPost = "${pkgs.telegram-notify}/bin/telegram-notify '✅ SnapRAID scrub completed.'";
      Environment = "TELEGRAM_ENV_FILE=${envFile}";
    };
    "snapraid-sync" = {
      wantedBy = lib.mkForce [ ];
      startAt = lib.mkForce [ ];
    };
  };

}
