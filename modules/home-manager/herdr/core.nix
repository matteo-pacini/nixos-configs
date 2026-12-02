# herdr-core and the desktop app, Claude sessions that survive a reboot, the
# Claude Code mod behind the workbench's keep-cache-warm switch, and the hook
# that gives a Claude session the name its terminal was renamed to.
{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  cfg = config.custom.herdr;

  # Claude panes come back from a reboot as plain shells; these two put
  # `claude --resume <id>` back in them. See the scripts' headers.
  claudeSession = pkgs.writeShellApplication {
    name = "herdr-claude-session";
    runtimeInputs = [
      pkgs.herdr-core
      pkgs.jq
    ];
    text = builtins.readFile ./scripts/claude-session.sh;
  };
  claudeResume = pkgs.writeShellApplication {
    name = "herdr-claude-resume";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.herdr-core
      pkgs.jq
    ];
    text = builtins.readFile ./scripts/claude-resume.sh;
  };

  # The Claude Code mods in claude-mods/, each a plugin of its own: Claude Code
  # takes one hooks module per plugin, and a module hooks each event once.
  # Installed as copies under ~/.claude/herdr-mods, not store paths: Claude
  # Code writes a mod's type definitions into its folder.
  claudeMods = [
    "keep-warm"
    "subagents"
  ];

  # Gives a Claude session the name its terminal was renamed to in the
  # workbench. See the script's header.
  claudeTitle = pkgs.writeShellApplication {
    name = "herdr-claude-title";
    runtimeInputs = [
      pkgs.herdr-core
      pkgs.jq
    ];
    text = builtins.readFile ./scripts/claude-title.sh;
  };
  claudeTitleHook = [
    {
      hooks = [
        {
          type = "command";
          command = lib.getExe claudeTitle;
        }
      ];
    }
  ];

  # herdr-agent-ask is installed by agent-labels.nix. Called by its path in the
  # profile, so an older copy elsewhere on PATH can't shadow it.
  agentAskHook = [
    {
      hooks = [
        {
          type = "command";
          command = "${config.home.profileDirectory}/bin/herdr-agent-ask";
        }
      ];
    }
  ];
in
{
  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        home.packages = [ pkgs.herdr-core ] ++ lib.optional cfg.desktop pkgs.herdr-desktop;

        # Offered in the desktop app's theme picker. Only the theme file is managed:
        # the picked theme lives in herdr-app's own writable layout state.
        xdg.configFile."herdr-app/themes/dracula.json" = lib.mkIf cfg.desktop {
          source = ./themes/dracula.json;
        };

        systemd.user.services.herdr-claude-resume = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
          Unit.Description = "Resume Claude sessions in recovered herdr-core terminals";
          Service = {
            ExecStart = lib.getExe claudeResume;
            Restart = "always";
            RestartSec = 5;
          };
          Install.WantedBy = [ "default.target" ];
        };

        launchd.agents.herdr-claude-resume = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
          enable = true;
          config = {
            ProgramArguments = [ (lib.getExe claudeResume) ];
            RunAtLoad = true;
            KeepAlive = true;
            StandardOutPath = "${config.home.homeDirectory}/Library/Logs/herdr-claude-resume.log";
            StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/herdr-claude-resume.log";
          };
        };
      }

      # Only for users that list the claude-code feature: its options exist nowhere
      # else, and a definition of a missing option fails even under a false mkIf.
      (lib.optionalAttrs (options.custom ? claude-code) {
        # Declared here because the claude-code module rewrites settings.json on
        # every activation, dropping hooks added any other way. Every herdr hook is
        # in this one definition: extraSettings is `types.attrs`, which merges
        # definitions shallowly, so a second `hooks` elsewhere would replace this one.
        custom.claude-code.extraSettings = {
          hooks = {
            SessionStart = [
              {
                hooks = [
                  {
                    type = "command";
                    command = "${lib.getExe claudeSession} start";
                  }
                ];
              }
            ]
            ++ claudeTitleHook;
            SessionEnd = [
              {
                hooks = [
                  {
                    type = "command";
                    command = "${lib.getExe claudeSession} end";
                  }
                ];
              }
            ];
            # agent.ask: set when a prompt shows, cleared by the
            # rest. A denied prompt fires none of them.
            PermissionRequest = agentAskHook;
            PostToolUse = agentAskHook;
            UserPromptSubmit = agentAskHook ++ claudeTitleHook;
            Stop = agentAskHook;
          };
          # Every Claude Code session loads the mods, which act only in a herdr-core
          # terminal: keep-warm pings in one whose switch is on, subagents labels
          # it with the session's running sub-agents. See their headers. Colon
          # separated, and it takes `~`.
          env.CLAUDE_CODE_PLUGIN_DIRS = lib.concatMapStringsSep ":" (
            m: "~/.claude/herdr-mods/${m}"
          ) claudeMods;
        };

        home.activation.herdrClaudeMods = lib.hm.dag.entryAfter [ "writeBoundary" ] (
          "run mkdir -p \"$HOME/.claude/herdr-mods\"\n"
          + lib.concatMapStrings (m: ''
            run rm -rf "$HOME/.claude/herdr-mods/${m}"
            run cp -R --no-preserve=mode ${./claude-mods + "/${m}"} "$HOME/.claude/herdr-mods/${m}"
          '') claudeMods
        );
      })
    ]
  );
}
