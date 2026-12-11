{ ... }:

{
  services.nzbhydra2 = {
    enable = true;
  };

  systemd.services.nzbhydra2.environment.NZBHYDRA_DISABLE_UPDATE = "true";
}
