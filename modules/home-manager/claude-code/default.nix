{
  flake.modules.homeManager.claude-code =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.custom.claude-code;

      baseSettings = {
        idleCompaction = false;
        # Auto memory lives in ~/.claude/projects/*/memory on each machine, outside
        # the repo, so agents on different hosts work from different notes. The env
        # var outranks the key, so /memory can't turn it back on for a session.
        autoMemoryEnabled = false;
        env.CLAUDE_CODE_DISABLE_AUTO_MEMORY = "1";
        statusLine = {
          type = "command";
          # Relies on nodejs being on claude's PATH (set in overlays/shared.nix).
          command = "npx -y ccstatusline@latest";
          padding = 0;
          refreshInterval = 10;
        };
      };
    in
    {
      options.custom.claude-code = {
        enable = lib.mkEnableOption "Claude Code with managed settings.json, ccstatusline, and CLAUDE.md";

        chrome.enable = lib.mkEnableOption ''
          Claude in Chrome browser control. Installs Chromium and opts the CLI in.
          The Chrome Web Store extension must still be installed by hand; Claude
          Code writes its native-messaging manifest under
          ~/.config/chromium/NativeMessagingHosts itself at runtime
        '';

        extraSettings = lib.mkOption {
          type = lib.types.attrs;
          default = { };
          description = ''
            Extra keys merged into ~/.claude/settings.json on top of the base
            settings (statusLine). Use this for per-host overrides
            like permissions.allow, enabledPlugins, effortLevel, etc.
          '';
        };
      };

      config = lib.mkMerge [
        (lib.mkIf cfg.enable {
          # nodejs is NOT installed user-wide — it's bundled onto claude's wrapped
          # PATH via overlays/shared.nix (needed by the npx-based statusLine).
          home.packages = [
            pkgs.claude-code
            (pkgs.callPackage ./wipe-memories.nix { })
          ];

          home.file.".config/ccstatusline/settings.json".source = ./ccstatusline.json;

          # Copied (not symlinked) into place: Claude Code writes to this file at
          # runtime (/model, /config, effort), which errors on a read-only store
          # symlink. Each activation clobbers runtime edits — declared state wins.
          home.activation.claudeSettings =
            let
              settingsFile = pkgs.writeText "claude-settings.json" (
                builtins.toJSON (
                  baseSettings
                  // cfg.extraSettings
                  # Shallow merge: herdr's extraSettings.env would replace the base env.
                  // {
                    env = baseSettings.env // (cfg.extraSettings.env or { });
                  }
                )
              );
            in
            lib.hm.dag.entryAfter [ "writeBoundary" ] ''
              run mkdir -p "$HOME/.claude"
              run install -m 644 "${settingsFile}" "$HOME/.claude/settings.json"
            '';

          home.file.".claude/CLAUDE.md".source = ./CLAUDE.md;
        })

        (lib.mkIf (cfg.enable && cfg.chrome.enable) {
          # Only Chromium-family browsers are in Claude Code's browser registry;
          # Firefox has no code path there.
          home.packages = [ pkgs.chromium ];

          # Opt in here rather than through ~/.claude.json: that file is runtime
          # state (auth, project history) and its claudeInChromeDefaultEnabled key
          # is toggleable from /config. The env var takes precedence over it.
          home.sessionVariables.CLAUDE_CODE_ENABLE_CFC = "1";
        })
      ];
    };
}
