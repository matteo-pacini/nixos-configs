{ config, pkgs, ... }:
let
  securityHeaders = ''
    header {
      -Server  # Hide Caddy version (security hardening)
      X-Content-Type-Options nosniff
      X-Frame-Options SAMEORIGIN
      Referrer-Policy no-referrer
      Strict-Transport-Security "max-age=31536000; includeSubDomains"
    }
  '';

  # Address range the tailnet policy assigns to tag:ci (GitHub Actions
  # runners, nodeAttrs ipPool). The tailnet ACL can only grant them nexus:443,
  # which every vhost shares, so every vhost except the cache turns them away.
  ciPool = "100.99.0.0/24";

  # Gate for vhosts that must not answer the internet. Nothing is
  # port-forwarded to :443, but this source-IP check is what keeps the
  # services private if that ever changes.
  privateOnly = ''
    @external not remote_ip 192.168.10.0/24 192.168.20.0/24 100.64.0.0/10 127.0.0.1/8
    respond @external 403
    @ci remote_ip ${ciPool}
    respond @ci 403
  '';
in
{
  services.caddy = {
    enable = true;

    # Caddy built with the Route53 DNS provider so ACME can solve the
    # DNS-01 challenge instead of HTTP-01 — no inbound port 80 needed.
    package = pkgs.caddy.withPlugins {
      plugins = [ "github.com/caddy-dns/route53@v1.6.2" ];
      hash = "sha256-cd6f3A2BdmOmi8excEfqT0bghmF40tI6zlABQmw/eqw=";
    };

    # AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY for the Route53 plugin.
    # Same IAM user (router) and secret tailscale-r53 uses.
    environmentFile = config.age.secrets."nexus/route53-env".path;

    # Solve every cert via DNS-01 over Route53. Plugin reads the AWS
    # credentials from the environment (SDK default chain).
    globalConfig = ''
      acme_dns route53
    '';

    email = "m+acme@matteopacini.me";

    virtualHosts = {
      "jellyfin.matteopacini.me" = {
        logFormat = ''
          output file /var/log/caddy/access.log
          format json
        '';
        extraConfig = ''
          ${securityHeaders}

          ${privateOnly}

          # Limit request body size (streaming only, no large uploads expected)
          request_body {
            max_size 10MB
          }

          reverse_proxy 127.0.0.1:8096
        '';
      };

      "nextcloud.matteopacini.me" = {
        logFormat = ''
          output file /var/log/caddy/access.log
          format json
        '';
        extraConfig = ''
          ${securityHeaders}

          ${privateOnly}

          # Large upload limit for file sync
          request_body {
            max_size 16GB
          }

          reverse_proxy 127.0.0.1:8085
        '';
      };

      "cache.matteopacini.me" = {
        logFormat = ''
          output file /var/log/caddy/access.log
          format json
        '';
        extraConfig = ''
          ${securityHeaders}

          # LAN and tailnet, including CI (tag:ci, ciPool): the one vhost the
          # runners may reach. The WorkLaptop has no Tailscale and pulls over
          # the LAN.
          @external not remote_ip 192.168.10.0/24 192.168.20.0/24 100.64.0.0/10 127.0.0.1/8
          respond @external 403

          # Generous limit: the largest NARs (CUDA, kernels) run to a
          # few GB; this just bounds what a single request can stream
          request_body {
            max_size 8GB
          }

          reverse_proxy 127.0.0.1:8080
        '';
      };

      "home.matteopacini.me" = {
        logFormat = ''
          output file /var/log/caddy/access.log
          format json
        '';
        extraConfig = ''
          ${securityHeaders}

          ${privateOnly}

          # Moderate limit for backups and configuration uploads
          request_body {
            max_size 50MB
          }

          reverse_proxy 127.0.0.1:8123
        '';
      };

      "grafana.matteopacini.me" = {
        logFormat = ''
          output file /var/log/caddy/access.log
          format json
        '';
        extraConfig = ''
          ${securityHeaders}

          # LAN-only: no public A record exists, and this gates by source IP
          # (LAN + tailnet) so a forwarded :443 could not reach it either.
          @external not remote_ip 192.168.10.0/24 192.168.20.0/24 100.64.0.0/10 127.0.0.1/8
          respond @external 403
          @ci remote_ip ${ciPool}
          respond @ci 403

          # Reverse proxy to Grafana (loopback; see services.grafana settings).
          # WebSocket support (live panels) is automatic.
          reverse_proxy 127.0.0.1:${toString config.services.grafana.settings.server.http_port}
        '';
      };

      "metrics.matteopacini.me" = {
        logFormat = ''
          output file /var/log/caddy/access.log
          format json
        '';
        extraConfig = ''
          ${securityHeaders}

          # Read-only window onto VictoriaMetrics, whose own listener is
          # loopback-only.
          #
          # Everything is wrapped in `route` so the directives run top to
          # bottom. Caddy's default ordering puts reverse_proxy after respond
          # but handle before it, and a gate that runs after the thing it
          # guards is not a gate.
          route {
            # LAN, tailnet, and the host itself. If a DNS record is ever
            # added for this name it should CNAME to nexus-ts like grafana,
            # and this source-IP gate stays the thing that actually enforces
            # reachability.
            @external not remote_ip 192.168.10.0/24 192.168.20.0/24 100.64.0.0/10 127.0.0.1/8
            respond @external 403
            @ci remote_ip ${ciPool}
            respond @ci 403

            # VictoriaMetrics takes no credentials, so the allowlist is the
            # only thing standing between this vhost and /api/v1/write or
            # /api/v1/admin/tsdb/delete_series. A stray write corrupts a
            # series the recorder can no longer rebuild: it keeps 30 days
            # (see purge_keep_days) and this archive keeps 100 years.
            @readonly path /api/v1/query /api/v1/query_range /api/v1/series /api/v1/labels /api/v1/label/*
            reverse_proxy @readonly 127.0.0.1:${builtins.elemAt (builtins.split ":" config.services.victoriametrics.listenAddress) 2}

            respond "victoriametrics: read-only proxy" 403
          }
        '';
      };

      "docs.matteopacini.me" = {
        logFormat = ''
          output file /var/log/caddy/access.log
          format json
        '';
        extraConfig = ''
          header {
            -Server  # Hide Caddy version (security hardening)
            X-Content-Type-Options nosniff
            X-Frame-Options SAMEORIGIN
            # same-origin rather than the shared no-referrer: under
            # no-referrer Chrome sends "Origin: null" on form POSTs, and
            # Django rejects the Paperless login with "Origin checking
            # failed". Cross-origin requests still send no referrer.
            Referrer-Policy same-origin
            Strict-Transport-Security "max-age=31536000; includeSubDomains"
          }

          # LAN and tailnet. The name CNAMEs to nexus-ts, a 100.x address
          # nothing off-tailnet can route, and this source-IP gate is what
          # keeps everyone else off the document archive.
          @external not remote_ip 192.168.10.0/24 192.168.20.0/24 100.64.0.0/10 127.0.0.1/8
          respond @external 403
          @ci remote_ip ${ciPool}
          respond @ci 403

          # Documents are uploaded whole through the web UI; the ceiling has
          # to clear the largest scan.
          request_body {
            max_size 1GB
          }

          # Reverse proxy to Paperless (port tracks services.paperless.port).
          # WebSocket (/ws/status consumer progress) is automatic.
          reverse_proxy 127.0.0.1:${toString config.services.paperless.port}
        '';
      };

      "photos.matteopacini.me" = {
        logFormat = ''
          output file /var/log/caddy/access.log
          format json
        '';
        extraConfig = ''
          ${securityHeaders}

          # LAN-only: no public A record exists, and this gates by source IP
          # (LAN + tailnet) so a forwarded :443 could not reach it either.
          @external not remote_ip 192.168.10.0/24 192.168.20.0/24 100.64.0.0/10 127.0.0.1/8
          respond @external 403
          @ci remote_ip ${ciPool}
          respond @ci 403

          # Immich uploads each asset in a single request (no client-side
          # chunking), so the ceiling must clear the largest video/motion
          # photo. Generous, matching the other large-upload hosts.
          request_body {
            max_size 20GB
          }

          # Reverse proxy to Immich (port tracks services.immich.port)
          # WebSocket support (real-time events) is automatic
          reverse_proxy 127.0.0.1:${toString config.services.immich.port}
        '';
      };
    };
  };
}
