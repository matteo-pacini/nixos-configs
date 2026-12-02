{
  hosts.NightSprings = {
    system = "aarch64-darwin";
    features = [
      "overlays"
      "custom"
      "NightSprings"
      "NightSprings-wiring"
      "mac-app-util"
      "home-manager"
      "homebrew"
      "agenix"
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
      # networking.hostName is unset here; comin needs the darwinConfigurations name.
      services.comin.hostname = "NightSprings";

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

  # The host's overlay, Home Manager user, Homebrew user and secrets.
  flake.modules.darwin.NightSprings-wiring = {
    nixpkgs.overlays = [ (import ../../overlays/nightsprings.nix) ];
    home-manager.backupFileExtension = "backup";
    home-manager.users.matteo = import ./users/matteo;
    nix-homebrew.user = "matteo";
    age.secrets."nightsprings/attic-netrc".file = ../../secrets/nightsprings/attic-netrc.age;
    age.secrets."openrouter.env" = {
      file = ../../secrets/shared/openrouter.env.age;
      owner = "matteo"; # opencode launcher runs as the user; default root:root 0400 would block it
    };
  };
}
