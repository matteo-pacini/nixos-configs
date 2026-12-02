{ lib, modulesFor, ... }:
{
  hosts.NightSprings = {
    system = "aarch64-darwin";
    features = [
      "overlays"
      "custom"
      "ssh-mesh"
      "NightSprings"
      "NightSprings-wiring"
      "mac-app-util"
      "home-manager"
      "homebrew"
      "agenix"
      "openrouter"
    ];
  };

  flake.modules.darwin.NightSprings =
    {
      pkgs,
      inputs,
      flake,
      config,
      ...
    }:
    {
      imports = [
        ./system.nix
      ];

      custom.nix-core = {
        enable = true;
        nexusBuilder.enable = true;
        trustedUsers = [
          "root"
          "matteo"
        ];
        atticCache = {
          enable = true;
          netrcFile = config.age.secrets."nightsprings/attic-netrc".path;
        };
      };

      custom.fonts.enable = true;
      custom.nix-index.enable = true;

      custom.autoDeploy = {
        enable = true;
        confirm = true;
      };

      ids.gids.nixbld = 30000;

      environment.systemPackages = [ pkgs.nix-output-monitor ];

      users.users."matteo" = {
        home = "/Users/matteo";
        # Required after home-manager commit a521eab added home.uid option.
        # The nix-darwin integration unconditionally accesses users.users.<name>.uid
        # which fails if not set. See: https://github.com/nix-community/home-manager/commit/a521eab
        uid = 501;
      };

      system.primaryUser = "matteo";

      programs.zsh.enable = true;

      system.stateVersion = 6;

      nixpkgs.hostPlatform = "aarch64-darwin";

      system.configurationRevision = flake.rev or flake.dirtyRev or null;
    };

  # The host's overlay, Home Manager user and secrets.
  flake.modules.darwin.NightSprings-wiring = {
    nixpkgs.overlays = [ (import ../../overlays/nightsprings.nix) ];
    home-manager.backupFileExtension = "backup";
    home-manager.users.matteo = lib.mkMerge (
      modulesFor "homeManager" [
        "firefox"
        "dracula"
        "git"
        "atuin"
        "zsh"
        "nushell"
        "shell-tools"
        "nvf"
        "mpv"
        "starship"
        "ghostty"
        "claude-code"
        "codex"
        "opencode"
        "hex"
        "release-check"
      ]
      ++ [ (import ./users/matteo) ]
    );
    age.secrets."nightsprings/attic-netrc".file = ../../secrets/nightsprings/attic-netrc.age;
  };
}
