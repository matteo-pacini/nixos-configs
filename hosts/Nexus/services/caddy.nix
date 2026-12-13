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

  # The one port the router forwards from the internet (WAN TCP 443 to this
  # port). Only atticus.matteopacini.me is served on it, so no source-IP gate
  # stands between the internet and the private vhosts: they are not there.
  publicPort = 8443;

  # The atticusd listener behind atticus.matteopacini.me. Today the one in
  # services/attic.nix, which serves every cache: atticusd, not Caddy, has to
  # keep the internal caches (main, work) off this name (attic.nix). If that
  # scoping is per Host, this stays and Caddy keeps passing Host unchanged; if
  # it is per listener, point this at the public caches' own listen address.
  # WAIT-FOR manual: none (checked 2026-12-13)
  publicUpstream = "127.0.0.1:8080";
in
{
  services.caddy = {
    enable = true;

    # Caddy built with the Route53 DNS provider so ACME can solve the
    # DNS-01 challenge instead of HTTP-01 — no inbound port 80 needed.
    # And caddy-ratelimit, for the public cache vhost.
    package = pkgs.caddy.withPlugins {
      plugins = [
        "github.com/caddy-dns/route53@v1.6.2"
        "github.com/mholt/caddy-ratelimit@v0.1.1-0.20260612195517-5625512f24f6"
      ];
      hash = "sha256-CBe3wOR6Go+Dmy1CzceCzL+tmGildFY35AmebkxFXk8=";
    };

    # AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY for the Route53 plugin.
    # Same IAM user (router) and secret tailscale-r53 uses.
    environmentFile = config.age.secrets."nexus/route53-env".path;

    # Solve every cert via DNS-01 over Route53. Plugin reads the AWS
    # credentials from the environment (SDK default chain). The router
    # user's IAM policy (router-route53-min) lets it UPSERT/DELETE TXT
    # records only at the _acme-challenge.<vhost> names it lists: add a
    # new vhost's name there, or its DNS-01 challenge fails.
    #
    # key_type is the certificates' key for every site and both issuers
    # (Let's Encrypt, ZeroSSL fallback). The ACME account key stays P-256:
    # certmagic hard-codes it.
    #
    # strict_sni_host: a request's Host must equal the TLS server name it
    # came in on (421 otherwise), so a handshake made for one vhost, under its
    # TLS settings, cannot carry requests for another.
    #
    # The public listener speaks HTTP/1.1 and HTTP/2 only: HTTP/3's 0-RTT
    # requests carry no verified client address yet, so the rate limiter
    # would count them all in one bucket, and the router forwards TCP only.
    globalConfig = ''
      acme_dns route53
      key_type p384

      servers :443 {
        strict_sni_host on
      }
      servers :${toString publicPort} {
        protocols h1 h2
        strict_sni_host on
      }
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

          # Default curves, not ML-KEM-only: jellyfin-mpv-shim playback (mpv's
          # ffmpeg on nixpkgs GnuTLS, built without leancrypto) has no
          # X25519MLKEM768, and the Shield's Android TV app (OkHttp on Android
          # 11's Conscrypt) likely has none. Unblocked by GnuTLS with leancrypto
          # or ffmpeg on OpenSSL >= 3.5, and the app bundling Conscrypt >= 2.7.
          # WAIT-FOR manual: none (checked 2026-12-04)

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

          # Default curves, not ML-KEM-only: pimsync 0.7.0 (desk calendar sync)
          # uses rustls' ring provider, which has no X25519MLKEM768. Unblocked
          # by a pimsync release on the aws-lc-rs provider.
          # WAIT-FOR manual: none (checked 2026-12-04)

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

          # ML-KEM-only key exchange: the only clients are Nix (curl on
          # OpenSSL >= 3.5) and attic-client (rustls with aws-lc-rs).
          tls {
            curves x25519mlkem768
          }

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

      # The public binary cache: the caches atticus and atticus-pr of the same
      # atticusd as cache.matteopacini.me. The internet reaches it through
      # publicPort; LAN clients reach it on :443 through the router's split
      # DNS. atticusd checks every token's scopes, so pushes from CI over the
      # internet are allowed.
      "atticus.matteopacini.me" = {
        serverAliases = [ "atticus.matteopacini.me:${toString publicPort}" ];
        logFormat = ''
          output file /var/log/caddy/access.log
          format json
        '';
        extraConfig = ''
          ${securityHeaders}

          # ML-KEM-only key exchange, so TLS 1.3 only: every client is Nix
          # (curl on OpenSSL >= 3.5) or an atticus client (rustls with
          # aws-lc-rs), and a client without X25519MLKEM768 is refused.
          #
          # Let's Encrypt only, not the ZeroSSL fallback: the CAA record on
          # public.matteopacini.me, which this name CNAMEs to, allows Let's
          # Encrypt by DNS-01 alone (docs/nexus/attic-cache-handbook.md, "DNS
          # and the router").
          tls {
            protocols tls1.3
            curves x25519mlkem768
            ca https://acme-v02.api.letsencrypt.org/directory
          }

          # Above the largest NARs (CUDA, kernels: a few GB), as on the cache
          # vhost. Caddy streams the body to atticusd either way.
          request_body {
            max_size 8GB
          }

          # In order, top to bottom (see metrics.matteopacini.me).
          route {
            # Per client address, IPv6 by /64; over the limit, 429 with
            # Retry-After. Nix looks narinfos up 25 at a time (http-connections)
            # and a push is one PUT per path, so a runner at 100 ms stays well
            # under 500 a second. The limiter allocates a ring of 24 bytes per
            # event on an address's first request (12 KB here) and frees it at
            # the first sweep after the window has passed, so a flood of
            # distinct addresses costs 12 KB each for about 10 s.
            rate_limit {
              zone atticus {
                key {remote_host}
                ipv6_prefix 64
                events 500
                window 1s
              }
              sweep_interval 10s
            }

            # Only what substituting from and pushing to the public caches
            # needs, by method: pulls, the cache's config (GET; POST, PATCH and
            # DELETE there create, reconfigure and destroy it), the missing-paths
            # query and uploads. Cache administration goes through
            # cache.matteopacini.me. Pulls of the internal caches stay off this
            # name; pushes and missing-paths queries do not: they name their
            # cache in the body or a header, which Caddy does not see, and
            # atticusd checks only the token's scope (attic.nix).
            @cache expression <<CEL
              (method('GET', 'HEAD') && path('/atticus/*', '/atticus-pr/*'))
              || (method('GET') && path('/_api/v1/cache-config/atticus', '/_api/v1/cache-config/atticus-pr'))
              || (method('POST') && path('/_api/v1/get-missing-paths'))
              || (method('PUT') && path('/_api/v1/upload-path'))
              CEL
            reverse_proxy @cache ${publicUpstream}

            respond 403
          }
        '';
      };

      # Every other name on the public port, and no name: a handshake under
      # the same TLS 1.3 and ML-KEM-only settings (instead of Caddy's default
      # policy, which allows TLS 1.2 and classical groups), then the
      # connection is dropped. No internal vhost is routed on this port.
      "https://:${toString publicPort}" = {
        logFormat = ''
          output file /var/log/caddy/access.log
          format json
        '';
        extraConfig = ''
          tls {
            protocols tls1.3
            curves x25519mlkem768
          }
          abort
        '';
      };

      "home.matteopacini.me" = {
        logFormat = ''
          output file /var/log/caddy/access.log
          format json
        '';
        extraConfig = ''
          ${securityHeaders}

          # Default curves, not ML-KEM-only: the HA companion app on Android and
          # Wear OS (OkHttp on the platform Conscrypt) likely has no
          # X25519MLKEM768, and Apple devices below OS 26 have none. Unblocked
          # by the app bundling Conscrypt >= 2.7 or the platform enabling it,
          # and every Apple device on 26.
          # WAIT-FOR manual: none (checked 2026-12-04)

          ${privateOnly}

          # Moderate limit for backups and configuration uploads
          request_body {
            max_size 50MB
          }

          reverse_proxy 127.0.0.1:8123
        '';
      };

      "metrics.matteopacini.me" = {
        logFormat = ''
          output file /var/log/caddy/access.log
          format json
        '';
        extraConfig = ''
          ${securityHeaders}

          # Default curves, not ML-KEM-only: /usr/bin/curl on the Macs (LibreSSL
          # 3.3.6) offers only X25519. Unblocked by nixpkgs curl on their PATH.
          # WAIT-FOR manual: none (checked 2026-12-04)

          # Read-only window onto VictoriaMetrics, whose own listener is
          # loopback-only.
          #
          # Everything is wrapped in `route` so the directives run top to
          # bottom. Caddy's default ordering puts reverse_proxy after respond
          # but handle before it, and a gate that runs after the thing it
          # guards is not a gate.
          route {
            # LAN, tailnet, and the host itself. If a DNS record is ever
            # added for this name it should CNAME to nexus-ts, and this
            # source-IP gate stays the thing that actually enforces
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
            reverse_proxy @readonly ${config.services.victoriametrics.listenAddress}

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

          # Default curves, not ML-KEM-only: Paperless Mobile (Flutter; its Dart
          # BoringSSL predates ML-KEM by default) and /usr/bin/curl on the Macs
          # (LibreSSL 3.3.6) have no X25519MLKEM768. Unblocked by a Paperless
          # Mobile release on Dart >= 3.14 and nixpkgs curl on the Macs' PATH.
          # WAIT-FOR manual: none (checked 2026-12-04)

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

          # Default curves, not ML-KEM-only: the Immich Android app (OkHttp on the
          # platform Conscrypt) gets X25519MLKEM768 only behind an Android flag
          # whose rollout is unknown. Unblocked by that flag reaching devices or
          # Immich bundling Conscrypt >= 2.7.
          # WAIT-FOR manual: none (checked 2026-12-04)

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

  # The rate limiter's memory grows with the number of client addresses
  # (atticus.matteopacini.me). Above this the kernel reclaims Caddy's memory
  # and slows it rather than letting it grow. No MemoryMax: this one Caddy
  # fronts every Nexus service, and a kill at a hard cap would take them all
  # down at once.
  systemd.services.caddy.serviceConfig.MemoryHigh = "1G";
}
