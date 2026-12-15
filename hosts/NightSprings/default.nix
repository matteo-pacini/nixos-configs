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
    trustedUsers = [
      "root"
      "matteo"
    ];
    atticusCache = {
      enable = true;
      netrcFile = config.age.secrets."nightsprings/atticus-netrc".path;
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

  programs.zsh.enable = true;

  system.stateVersion = 6;
}
