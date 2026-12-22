# herdr-core and the desktop app, the CPU and memory sampler the workbench's
# machine headings run, Claude sessions that survive a reboot, the Claude Code
# mod behind the workbench's keep-cache-warm switch, and the hook that gives a
# Claude session the name its terminal was renamed to.
{
  config,
  lib,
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

  # Prints one sample of this machine's CPU and memory for the space-tree mod,
  # which runs it here and on the other machines by name (see the script's
  # header). On macOS it needs herdr-cpu-ticks: no shipped command prints the
  # CPU counters.
  cpuTicks = pkgs.runCommandCC "herdr-cpu-ticks" { } ''
    mkdir -p $out/bin
    $CC -O2 -Wall -o $out/bin/herdr-cpu-ticks ${./scripts/cpu-ticks.c}
  '';
  metrics = pkgs.writeShellApplication {
    name = "herdr-metrics";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
    ]
    ++ lib.optional pkgs.stdenv.hostPlatform.isDarwin cpuTicks;
    text = builtins.readFile ./scripts/metrics.sh;
  };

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
  config = lib.mkIf cfg.enable {
    home.packages = [
      pkgs.herdr-core
      metrics
    ]
    ++ lib.optional cfg.desktop pkgs.herdr-desktop;

    # Offered in the desktop app's theme picker. Only the theme file is managed:
    # the picked theme lives in herdr-app's own writable layout state.
    xdg.configFile."herdr-app/themes/dracula.json" = lib.mkIf cfg.desktop {
      source = ./themes/dracula.json;
    };

    # Declared here because the claude-code module rewrites settings.json on
    # every activation, dropping hooks added any other way. Every herdr hook is
    # in this one definition: extraSettings is `types.attrs`, which merges
    # definitions shallowly, so a second `hooks` elsewhere would replace this one.
    custom.claude-code.extraSettings = lib.mkIf config.custom.claude-code.enable {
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
        # rest. A denied prompt that ends the turn fires Interrupt, not Stop.
        PermissionRequest = agentAskHook;
        PostToolUse = agentAskHook;
        UserPromptSubmit = agentAskHook ++ claudeTitleHook;
        Stop = agentAskHook;
        Interrupt = agentAskHook;
      };
      # Every Claude Code session loads the mods, which act only in a herdr-core
      # terminal: keep-warm pings in one whose switch is on, subagents labels
      # it with the session's running sub-agents. See their headers. Colon
      # separated, and it takes `~`.
      env.CLAUDE_CODE_PLUGIN_DIRS = lib.concatMapStringsSep ":" (
        m: "~/.claude/herdr-mods/${m}"
      ) claudeMods;
    };

    home.activation.herdrClaudeMods = lib.mkIf config.custom.claude-code.enable (
      lib.hm.dag.entryAfter [ "writeBoundary" ] (
        "run mkdir -p \"$HOME/.claude/herdr-mods\"\n"
        + lib.concatMapStrings (m: ''
          run rm -rf "$HOME/.claude/herdr-mods/${m}"
          run cp -R --no-preserve=mode ${./claude-mods + "/${m}"} "$HOME/.claude/herdr-mods/${m}"
        '') claudeMods
      )
    );

    # The service's first `hc` call starts the core, whose terminals inherit
    # the user manager's environment as it is at that moment. With the app on
    # this machine there is a graphical session, so start after it: before
    # it, that environment has no WAYLAND_DISPLAY or DISPLAY, and programs in
    # the terminals cannot reach the clipboard. An `hc` call before the
    # session (from another machine) still starts the core without them.
    systemd.user.services.herdr-claude-resume = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
      Unit = {
        Description = "Resume Claude sessions in recovered herdr-core terminals";
      }
      // lib.optionalAttrs cfg.desktop { After = [ "graphical-session.target" ]; };
      Service = {
        ExecStart = lib.getExe claudeResume;
        Restart = "always";
        RestartSec = 5;
      };
      Install.WantedBy = [ (if cfg.desktop then "graphical-session.target" else "default.target") ];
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

  };
}
