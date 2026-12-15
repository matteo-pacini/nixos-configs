{
  pkgs,
  inputs,
  config,
  ...
}:
{
  imports = [
    ./system.nix
    ./secrets.nix
  ];

  home-manager.backupFileExtension = "backup";

  custom.nix-core = {
    enable = true;
    nexusBuilder.enable = true;
    nightspringsNixosBuilder.enable = true;
    # Disk-pressured work SSD: stricter retention than the 30d default.
    gc.deleteOlderThan = "7d";
    trustedUsers = [
      "@admin"
    ];
    atticusCache = {
      enable = true;
      netrcFile = config.age.secrets."worklaptop/atticus-netrc".path;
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

  environment.systemPackages = [ pkgs.nix-output-monitor ];

  programs.zsh.enable = true;

  system.stateVersion = 6;
}
