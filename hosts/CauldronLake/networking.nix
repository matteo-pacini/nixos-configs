{
  config,
  pkgs,
  lib,
  ...
}:
{
  networking.hostName = config.custom.host.name;

  networking.firewall = {
    enable = true;
    trustedInterfaces = [ "tailscale0" ];
  };

  networking.networkmanager.enable = true;

  services.tailscale.enable = true;
}
