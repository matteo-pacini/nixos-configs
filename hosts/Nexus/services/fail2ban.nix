{ config, ... }:
{
  services.fail2ban = {
    enable = true;

    maxretry = 5;
    ignoreIP = [
      "127.0.0.0/8"
      "::1"
      "192.168.10.0/24" # HOME VLAN
      "192.168.20.0/24" # GUEST VLAN
      # Tailnet, both families. Devices here are already authenticated by
      # Tailscale before they reach Caddy, so banning them buys nothing — and
      # the caddy-http-auth failregex matches 403 as well as 401, which the
      # LAN-only vhosts (photos, metrics) return by design to
      # anyone outside the allowlist. With bantime-increment overalljails, a
      # few mistyped passwords would otherwise lock this machine out of every
      # service at once. Caddy listens dual-stack and every Tailscale node
      # holds an address in both ranges, so exempting only the v4 one leaves
      # half the exemption unwritten.
      "100.64.0.0/10"
      "fd7a:115c:a1e0::/48"
    ];
    bantime = "1h";
    bantime-increment = {
      enable = true;
      multipliers = "1 2 4 8 16 32 64";
      maxtime = "1536h"; # 64 days
      overalljails = true;
    };

    jails = {
      sshd = {
        settings = {
          enabled = true;
          port = builtins.toString (builtins.head config.services.openssh.ports);
          filter = "sshd";
          maxretry = 3;
        };
      };

      # 8443: Caddy's public listener (caddy.nix), where the router forwards
      # the internet's HTTPS. A ban must cover it, not just 443.
      caddy-http-auth = {
        settings = {
          enabled = true;
          filter = "caddy-http-auth";
          port = "http,https,8443";
          logpath = "/var/log/caddy/access.log";
          backend = "auto"; # Required for file-based monitoring
          maxretry = 5;
        };
      };

      caddy-botsearch = {
        settings = {
          enabled = true;
          filter = "caddy-botsearch";
          port = "http,https,8443";
          logpath = "/var/log/caddy/access.log";
          backend = "auto"; # Required for file-based monitoring
          maxretry = 2;
        };
      };

      jellyfin-auth = {
        settings = {
          enabled = true;
          filter = "jellyfin-auth";
          port = "http,https";
          logpath = "${config.services.jellyfin.logDir}/*.log";
          backend = "auto"; # Required when monitoring log files
          maxretry = 3;
          findtime = "43200"; # 12 hours (as recommended by Jellyfin docs)
          bantime = "86400"; # 24 hours (as recommended by Jellyfin docs)
        };
      };

      nextcloud-auth = {
        settings = {
          enabled = true;
          filter = "nextcloud-auth";
          port = "http,https";
          logpath = "/var/log/nextcloud/nextcloud.log";
          backend = "auto";
          maxretry = 3;
          findtime = "43200"; # 12 hours
          bantime = "86400"; # 24 hours
        };
      };

      hass-auth = {
        settings = {
          enabled = true;
          filter = "hass-auth";
          port = "http,https";
          logpath = "${config.services.home-assistant.configDir}/home-assistant.log";
          backend = "auto"; # Required when monitoring log files
          maxretry = 3;
          findtime = "43200"; # 12 hours
          bantime = "86400"; # 24 hours
        };
      };
    };
  };

  environment.etc."fail2ban/filter.d/caddy-http-auth.conf".text = ''
    [Definition]
    failregex = "client_ip":"<HOST>"(?:.*)"status":(?:401|403)
    datepattern = "ts":{Epoch}
    ignoreregex =
  '';

  # Custom filter for Caddy bot search attempts (JSON format)
  # Matches 404 (Not Found) and 400 (Bad Request) responses
  # Ignores services with dedicated auth jails, and the binary caches
  # (cache, atticus): 404s on narinfo lookups are normal operation (cache
  # misses), not bot probing.
  # photos is a single-page app: it probes for optional assets and API
  # endpoints on every load, so a handful of 404s is normal operation. With
  # maxretry = 2 that was enough to ban a legitimate user mid-session.
  # metrics answers a malformed MetricsQL query, a bad duration or a bad
  # step with 400, which is a routine result of composing a query, not bot
  # probing.
  environment.etc."fail2ban/filter.d/caddy-botsearch.conf".text = ''
    [Definition]
    failregex = "client_ip":"<HOST>"(?:.*)"status":(?:404|400)
    datepattern = "ts":{Epoch}
    ignoreregex = "host":"(?:home|jellyfin|nextcloud|cache|atticus|photos|metrics)\.matteopacini\.me"
  '';

  # Custom filter for Nextcloud authentication failures
  # Based on official Nextcloud documentation:
  # https://docs.nextcloud.com/server/23/admin_manual/installation/harden_server.html
  # Uses _groupsre to match JSON keys in any order
  environment.etc."fail2ban/filter.d/nextcloud-auth.conf".text = ''
    [Definition]
    _groupsre = (?:(?:,?\s*"\w+":(?:"[^"]+"|\\w+))*?)
    failregex = ^\{%%(_groupsre)s,?\s*"remoteAddr":"<HOST>"%%(_groupsre)s,?\s*"message":"Login failed:
                ^\{%%(_groupsre)s,?\s*"remoteAddr":"<HOST>"%%(_groupsre)s,?\s*"message":"Trusted domain error.
    datepattern = ,?\s*"time"\s*:\s*"%%Y-%%m-%%d[T ]%%H:%%M:%%S(%%z)?"
    ignoreregex =
  '';

  # Custom filter for Jellyfin authentication failures
  # Based on official Jellyfin documentation: https://jellyfin.org/docs/general/post-install/networking/advanced/fail2ban/
  # Monitors Jellyfin's native log files for failed authentication attempts
  environment.etc."fail2ban/filter.d/jellyfin-auth.conf".text = ''
    [Definition]
    failregex = ^.*Authentication request for .* has been denied \(IP: "<ADDR>"\)\.
    ignoreregex =
  '';

  # Custom filter for Home Assistant authentication failures
  # Based on official Home Assistant documentation: https://www.home-assistant.io/integrations/fail2ban/
  # Monitors Home Assistant's log file for failed login attempts
  environment.etc."fail2ban/filter.d/hass-auth.conf".text = ''
    [INCLUDES]
    before = common.conf

    [Definition]
    failregex = ^%(__prefix_line)s.*Login attempt or request with invalid authentication from <HOST>.*$
    ignoreregex =

    [Init]
    datepattern = ^%%Y-%%m-%%d %%H:%%M:%%S
  '';
}
