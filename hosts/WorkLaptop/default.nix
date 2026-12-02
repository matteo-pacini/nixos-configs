{
  hosts.WorkLaptop = {
    system = "aarch64-darwin";
    # lib/ssh-mesh.nix has no user for it: nothing logs into it.
    user = "matteo.pacini";
    features = [
      "overlays"
      "custom"
      "WorkLaptop"
      "WorkLaptop-wiring"
      "agenix"
      "mac-app-util"
      "home-manager"
      "homebrew"
    ];
  };

  flake.modules.darwin.WorkLaptop =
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
        nightspringsNixosBuilder.enable = true;
        # Disk-pressured work SSD: stricter retention than the 30d default.
        gc.deleteOlderThan = "7d";
        trustedUsers = [
          "@admin"
        ];
        atticCache = {
          enable = true;
          netrcFile = config.age.secrets."worklaptop/attic-netrc".path;
        };
      };

      # Free disk mid-build when it runs low (platform-agnostic daemon GC),
      # complementing the weekly scheduled GC on this space-constrained host.
      nix.settings = {
        min-free = 3221225472; # 3 GiB
        max-free = 10737418240; # 10 GiB
      };

      custom.fonts.enable = true;
      custom.nix-index.enable = true;

      custom.autoDeploy = {
        enable = true;
        confirm = true;
      };
      # networking.hostName is unset here; comin needs the darwinConfigurations name.
      services.comin.hostname = "WorkLaptop";

      environment.systemPackages = [ pkgs.nix-output-monitor ];

      users.users."matteo.pacini" = {
        home = "/Users/matteo.pacini";
        # Required after home-manager commit a521eab added home.uid option.
        # The nix-darwin integration unconditionally accesses users.users.<name>.uid
        # which fails if not set. See: https://github.com/nix-community/home-manager/commit/a521eab
        uid = 501;
      };

      system.primaryUser = "matteo.pacini";

      programs.zsh.enable = true;

      system.stateVersion = 6;

      nixpkgs.hostPlatform = "aarch64-darwin";

      system.configurationRevision = flake.rev or flake.dirtyRev or null;
    };

  # The host's overlay, Home Manager user, Homebrew user and secrets.
  flake.modules.darwin.WorkLaptop-wiring = {
    nixpkgs.overlays = [ (import ../../overlays/worklaptop.nix) ];
    home-manager.backupFileExtension = "backup";
    home-manager.users."matteo.pacini" = import ./users/matteo.pacini;
    nix-homebrew.user = "matteo.pacini";
    age.secrets."worklaptop/attic-netrc".file = ../../secrets/worklaptop/attic-netrc.age;
    age.secrets."openrouter.env" = {
      file = ../../secrets/shared/openrouter.env.age;
      owner = "matteo.pacini"; # opencode launcher runs as the user; default root:root 0400 would block it
    };
  };
}
