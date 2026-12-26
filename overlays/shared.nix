{ inputs }:
(
  self: super:
  let
    # Bleeding-edge packages sourced from the nixpkgs-master input instead of
    # the flake's nixos-unstable pin. Imported with the host's own nixpkgs
    # config (carries allowUnfree, needed for claude-code). Bump the lot with
    # `nix flake update nixpkgs-master`.
    masterPkgs = import inputs.nixpkgs-master {
      inherit (super.stdenv.hostPlatform) system;
      config = super.config;
    };
  in
  {
    # gh: disable telemetry (https://cli.github.com/telemetry). Nixpkgs does not
    # disable it by default; wrap the binary so every invocation has the env var.
    gh = super.gh.overrideAttrs (old: {
      nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ super.makeWrapper ];
      postInstall = (old.postInstall or "") + ''
        wrapProgram $out/bin/gh --set GH_TELEMETRY false
      '';
    });

    # Per-host GitHub SSH key rotation (auth + signing). self.callPackage so it
    # picks up the telemetry-wrapped gh above.
    rotate-github-key = self.callPackage ../packages/rotate-github-key.nix { };

    ssh-mesh-renew = self.callPackage ../packages/ssh-mesh-renew.nix { };

    desk-wallpaper = self.callPackage ../packages/desk-wallpaper { };

    # Claude Code: sourced from the nixpkgs-master input (see masterPkgs above)
    # so we track upstream faster than the flake's nixos-unstable pin. Bump with
    # `nix flake update nixpkgs-master`.
    #
    # Wrapper additions on top of upstream (last reviewed against v2.1.123):
    #   - PATH: nodejs is bundled onto claude's wrapped PATH instead of being
    #     installed user-wide. It satisfies the statusLine command
    #     (`npx -y ccstatusline@latest`). This is unrelated to upstream bugs —
    #     pure local-tooling concern.
    #   - PATH (Linux only): wl-clipboard and xclip. Claude shells out to them
    #     for clipboard access; image paste has no fallback without them, and
    #     screenshot-to-clipboard only tries xclip (via Xwayland on Wayland).
    #   - CLAUDE_CODE_AUTO_COMPACT_WINDOW=1000000: partial workaround for the
    #     autocompact threshold collapsing on Opus 4.7 [1m] variants
    #     (https://github.com/anthropics/claude-code/issues/43989, closed as
    #     stale 2026-07-11 without a fix). The
    #     trigger is min(WINDOW_env, detected) × 0.95, and the runtime misreads
    #     `detected` as ~200K for the [1m] variant, so as of v2.1.141+ the
    #     threshold sits at ~190K despite this override — it no longer restores
    #     the full 1M, but dropping it would make the cap worse. Nothing upstream
    #     left to wait on: re-evaluate on claude-code bumps.
    #     WAIT-FOR manual: https://github.com/anthropics/claude-code/issues/43989 (checked 2026-11-03)
    #   - CLAUDE_CODE_CERT_STORE=bundled (Darwin, default only): upstream's
    #     wrapper sets CLAUDE_CODE_CERT_STORE=system (NixOS/nixpkgs#576509), and
    #     on Darwin that store fails OAuth and API calls with
    #     UNABLE_TO_GET_ISSUER_CERT_LOCALLY, even with NODE_EXTRA_CA_CERTS
    #     pointing at the system bundle. Bun's bundled roots are safe from
    #     Bun 1.4.4 (oven-sh/bun#46159): no emSign roots, no Comodo AAA. Before
    #     a claude-code bump, check its embedded Bun is still >= 1.4.4. nixpkgs
    #     has since fixed the Darwin case by exporting NODE_EXTRA_CA_CERTS
    #     (already in the master pin), which is what failed for us above: drop
    #     this only once claude signs in and calls the API on a Mac without it.
    #     WAIT-FOR manual: https://github.com/NixOS/nixpkgs/pull/579756 (checked 2026-11-03)
    #
    # Issues to keep an eye on (no action yet — no clean Nix-level fix today,
    # but watch for upstream changes that would let us address them here):
    #   - #46917: server bills ~20K extra cache-creation tokens per request on
    #     all 2.1.100+ builds. UA-spoof workaround is dead; waiting for a
    #     client-side opt-out flag from Anthropic.
    #     WATCH: https://github.com/anthropics/claude-code/issues/46917
    #   - #28240: `cd` re-prompts on compound bash (`git add && git commit`).
    #     Fixable via a PreToolUse hook in the claude-code module's settings.json
    #     template (not an overlay change) — implement if the friction grows.
    #     WATCH: https://github.com/anthropics/claude-code/issues/28240
    #   - #36168: `--dangerously-skip-permissions` broken since 2.1.78. Only
    #     "fix" is pinning <=v2.1.77, which defeats tracking nixpkgs master.
    #     WATCH: https://github.com/anthropics/claude-code/issues/36168
    claude-code = masterPkgs.claude-code.overrideAttrs (old: {
      postInstall = (old.postInstall or "") + ''
        wrapProgram $out/bin/claude \
          --prefix PATH : ${
            super.lib.makeBinPath (
              [ super.nodejs ]
              ++ super.lib.optionals super.stdenv.hostPlatform.isLinux [
                super.wl-clipboard
                super.xclip
              ]
            )
          } \
          --set CLAUDE_CODE_AUTO_COMPACT_WINDOW 1000000 ${super.lib.optionalString super.stdenv.hostPlatform.isDarwin "\\
          --set-default CLAUDE_CODE_CERT_STORE bundled"}
      '';
    });

    # opencode sourced from the master pin: it moves fast, so it tracks
    # master ahead of nixos-unstable (see nixpkgs-master in flake.nix).
    opencode = masterPkgs.opencode;

    # Tailscale from the master pin: from 1.106, WireGuard handshakes between
    # two peers both on 1.106 or later add ML-KEM-768
    # (https://tailscale.com/changelog#client). services.tailscale's default
    # package (NixOS and nix-darwin) is pkgs.tailscale, so every host that
    # enables it picks this up.
    # WAIT-FOR unstable: NixOS/nixpkgs#596873
    tailscale = masterPkgs.tailscale;

    # gnustep-base (Bottles needs it, through patool and unar): its configure
    # script rejects Clang 23. Same two upstream patches as the nixpkgs fix.
    # WAIT-FOR unstable: NixOS/nixpkgs#607236
    gnustep-base = super.gnustep-base.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [
        (super.fetchpatch {
          url = "https://github.com/gnustep/libs-base/commit/bace6f54fd5fb882cb3adc79c87cc82d5c6d9c70.patch";
          hash = "sha256-+dYOpMulyB2A4O2yILrE0EhrerEmhmN1jY4xwgdxcYo=";
        })
        (super.fetchpatch {
          url = "https://github.com/gnustep/libs-base/commit/4a61eee44f537e5f83f68d447c29a6e5b6e40fdc.patch";
          hash = "sha256-f3v4JxHnUnIoyfecXx4B051OKyWXLLpHrUZbP9N4WYI=";
        })
      ];
    });

    # zig 0.16 (herdr-core needs it), Darwin only: Clang 23 rejects the C that
    # zig bootstraps from, which passes uintptr_t * (unsigned long) where
    # uint64_t * (unsigned long long) is expected. Both are 64-bit there.
    # WAIT-FOR manual: none (checked 2026-12-26)
    zig_0_16 =
      if super.stdenv.hostPlatform.isDarwin then
        super.zig_0_16.overrideAttrs (old: {
          env = old.env // {
            NIX_CFLAGS_COMPILE = "-Wno-error=incompatible-pointer-types";
          };
        })
      else
        super.zig_0_16;

    # jellyfin-mpv-shim, all platforms: the shim's health check only checks
    # that its DeviceId is listed in GET /Sessions, but the server keeps a
    # session listed after the WebSocket dies while dropping remote control
    # with it. The half-dead session then reads as healthy forever: the
    # device stays in the server's device list but vanishes from the cast
    # menu. The patch also requires SupportsRemoteControl, so the existing
    # reconnect path runs. See the patch header.
    # WAIT-FOR closed: jellyfin/jellyfin-mpv-shim#461
    #
    # Darwin only, on top of that: nixpkgs marks the package Linux-only, and
    # no python-mpv test can pass in the Darwin build sandbox. Most need an
    # Xvfb display that nixpkgs provides only on Linux, and the rest abort
    # in mpv_initialize, where libmpv 0.42 sets up its Touch Bar through
    # AppKit. Hydra has no aarch64-darwin python-mpv for that reason. Skip
    # its tests (the import check still runs) and lift the platform gate.
    # Drop this half once nixpkgs lists darwin in
    # pkgs/by-name/je/jellyfin-mpv-shim/package.nix.
    # WAIT-FOR manual: none (checked 2026-11-17)
    jellyfin-mpv-shim =
      let
        isDarwin = super.stdenv.hostPlatform.isDarwin;

        # .override re-runs the package function and would discard anything
        # added by overridePythonAttrs, so it has to come first.
        base =
          if isDarwin then
            super.jellyfin-mpv-shim.override {
              python3Packages = super.python3Packages.overrideScope (
                _: pysuper: {
                  mpv = pysuper.mpv.overridePythonAttrs { doCheck = false; };
                }
              );
            }
          else
            super.jellyfin-mpv-shim;
      in
      base.overridePythonAttrs (old: {
        patches = (old.patches or [ ]) ++ [
          ../patches/jellyfin-mpv-shim/001-health-check-remote-control.patch
        ];
        meta =
          old.meta
          // super.lib.optionalAttrs isDarwin {
            platforms = old.meta.platforms ++ super.lib.platforms.darwin;
          };
      });

    # deepfilternet's LADSPA plugin (the desk's noise filter,
    # modules/nixos/desk-audio/noise-filter.nix). 001 makes the plugin take
    # back the latency it adds after an underrun, 002 ends the worker thread
    # of a dropped instance; see their headers.
    #
    # panic = "abort": the ladspa crate catches every panic at the plugin's
    # entry points, so a failed instantiate (a sample rate other than 48 kHz)
    # or the "Processing too slow" panic, which repeats on every run() once
    # the plugin has fallen a second behind, leaves the host process alive and
    # outputting nothing, and a panic on the plugin's worker thread leaves
    # run() waiting forever. Aborting ends the process instead, which the
    # filter's unit restarts or, past its start limit, gives up on.
    # WAIT-FOR manual: none (checked 2026-12-04)
    deepfilternet = super.deepfilternet.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [
        ../patches/deepfilternet/001-latency-decrease.patch
        # WAIT-FOR merged: https://github.com/Rikorose/DeepFilterNet/pull/714
        ../patches/deepfilternet/002-worker-exit-on-drop.patch
      ];
      env = (old.env or { }) // {
        CARGO_PROFILE_RELEASE_PANIC = "abort";
      };
    });
  }
)
