(
  self: super:
  let
    optimizedForNexus = import ../lib/optimise-for.nix "-ftree-vectorize -march=sandybridge -mtune=sandybridge";
  in
  {
    # Posts $1 to the Telegram chat in $TELEGRAM_ENV_FILE (BOT_TOKEN, CHANNEL_ID)
    # using legacy Markdown; callers must escape _ * ` [ in untrusted text.
    # $TELEGRAM_PREFIX, if set, is prepended verbatim.
    telegram-notify = super.writeShellScriptBin "telegram-notify" ''
      set -euo pipefail

      if [[ -z "''${TELEGRAM_ENV_FILE:-}" ]]; then
        echo "Error: TELEGRAM_ENV_FILE not set" >&2
        exit 1
      fi

      if [[ ! -f "$TELEGRAM_ENV_FILE" ]]; then
        echo "Error: $TELEGRAM_ENV_FILE not found" >&2
        exit 1
      fi

      source "$TELEGRAM_ENV_FILE"

      ${super.curl}/bin/curl -s -X POST "https://api.telegram.org/bot$BOT_TOKEN/sendMessage" \
        --data chat_id="$CHANNEL_ID" \
        --data parse_mode="Markdown" \
        --data-urlencode "text=''${TELEGRAM_PREFIX:-}$1"
    '';
    jellyfin = super.jellyfin.override ({
      jellyfin-ffmpeg = optimizedForNexus (
        super.jellyfin-ffmpeg.override ({
          ffmpeg_8-full = super.ffmpeg_8-full.override ({
            withHeadlessDeps = true;
            withNvcodec = true;
          });
        })
      );
    });
    # GraalVM native image of nzbhydra2 in place of nixpkgs' JVM build.
    nzbhydra2 = super.callPackage ../packages/nzbhydra2-native.nix { };
    # snapraid 14.9 and 15.0: the direct-I/O test invoked with
    # --test-io-advise-direct fails with EINVAL because O_DIRECT is unsupported
    # on the Nix build sandbox filesystem. This is an environment limitation,
    # not evidence that SnapRAID's direct I/O is broken on the Nexus disks.
    # snapraid 14.7 already had doCheck enabled and passed; this regression
    # arrived with the nixpkgs 14.7 -> 14.9 version bump.
    #
    # optimizedForNexus adds Sandy Bridge CPU flags, changing the derivation so
    # cache.nixos.org cannot substitute it. Whenever the snapraid derivation
    # changes, Nexus must build it from source and cannot have this failure
    # masked by the binary cache.
    #
    # Tracking: https://github.com/NixOS/nixpkgs/issues/505793
    # (OPEN, no fix PR found as of 2026-11-03; 15.0 still fails this way).
    # WAIT-FOR closed: https://github.com/NixOS/nixpkgs/issues/505793
    #
    # doCheck = false disables the full test suite of a parity/data-integrity
    # tool; this is a deliberate trade-off to keep the host buildable. Drop
    # this override once nixos-unstable ships a snapraid whose tests pass in
    # the sandbox: either a release after 15.0 or a nixpkgs-side guard for the
    # direct-I/O test.
    snapraid = optimizedForNexus (super.snapraid.overrideAttrs { doCheck = false; });
  }
)
