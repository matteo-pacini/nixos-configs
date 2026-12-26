{ config, ... }:
{
  users.users."radarr" = {
    extraGroups = [
      "media"
      "downloads"
    ];
  };

  services.radarr = {
    enable = true;
    group = "media";
    openFirewall = false; # tailnet + trusted-device rule in ../networking.nix
    # Counts the tailnet (100.64.0.0/10) as local. It only skips the login while
    # Authentication Required is "Disabled for Local Addresses" in Radarr itself.
    settings.auth.trustCgnatIpAddresses = true;
  };

  systemd.services.radarr = {
    requires = [ "postgresql.service" ];
    after = [ "postgresql.service" ];
    serviceConfig = {
      # Allow changing ownership of imported files from download clients
      AmbientCapabilities = [
        "CAP_CHOWN"
        "CAP_FOWNER"
      ];
      CapabilityBoundingSet = [
        "CAP_CHOWN"
        "CAP_FOWNER"
      ];
    };
  };
}
