{ lib, ... }:

{
  users.users."nzbget" = {
    extraGroups = [ "downloads" ];
  };

  systemd.tmpfiles.rules = [
    "d /downloads/usenet 2770 nzbget downloads"
  ];

  services.nzbget = {
    enable = true;
    group = "downloads";
    # Clients that skip the login: HOME VLAN and tailnet. NZBGet matches
    # wildcards, not CIDR, and 100.* would also cover public addresses, so
    # 100.64.0.0/10 is spelled out per second octet.
    settings.AuthorizedIP = lib.concatStringsSep "," (
      [
        "127.0.0.1"
        "192.168.10.*"
      ]
      ++ map (n: "100.${toString n}.*") (lib.range 64 127)
    );
  };
}
