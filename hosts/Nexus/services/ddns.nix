{ config, ... }:
{
  # Keeps public.matteopacini.me on the line's dynamic WAN IPv4, the
  # address the router forwards to Caddy's public listener (caddy.nix,
  # publicPort). atticus.matteopacini.me is a CNAME to it, created once by
  # hand (docs/nexus/attic-cache-handbook.md, "Public endpoint").
  services.r53-ddns = {
    enable = true;
    zoneID = "Z2W1U3HFCO6M27"; # matteopacini.me
    hostname = "public";
    domain = "matteopacini.me";
    interval = "15min";
    ttl = 300;
    # AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY of the IAM user whose only
    # right is an A UPSERT of public.matteopacini.me (handbook, "DDNS IAM
    # policy"): not the router user Caddy and tailscale-r53 share.
    environmentFile = config.age.secrets."nexus/ddns-route53-env".path;
  };

  # agenix only copies a file that exists; say what to create instead of
  # failing on a missing store path.
  assertions = [
    {
      assertion = builtins.pathExists config.age.secrets."nexus/ddns-route53-env".file;
      message = ''
        secrets/nexus/ddns-route53-env.age is missing: the DDNS IAM user's access key.
        Create it from the repository root (docs/nexus/attic-cache-handbook.md, "DDNS IAM policy"):
          cd secrets && printf 'AWS_ACCESS_KEY_ID=%s\nAWS_SECRET_ACCESS_KEY=%s\n' "$KEY_ID" "$SECRET" | AGE_PQC_REQUIRED=YES TMPDIR=/run/user/$(id -u) agenix -e nexus/ddns-route53-env.age
      '';
    }
  ];

  # r53-ddns publishes an AAAA too when it finds a global IPv6 address. That
  # would be Nexus's own address, reaching Caddy's private :443 rather than
  # the forwarded public listener, and the IAM policy allows A only, which
  # would fail the whole change. With IPv6 denied, its AAAA lookup fails and
  # it sends the A record alone.
  systemd.services.r53-ddns.serviceConfig.IPAddressDeny = "::/0";
}
