# Centralized key management for agenix
#
# Recipients are the hosts' keys in lib/ssh-mesh.nix: ageKey (post-quantum),
# or hostKey (/etc/ssh/ssh_host_ed25519_key.pub) for a host without one.
#
# To re-encrypt all secrets after modifying this file, on a host they are
# encrypted to (only Nexus' post-quantum identity is backed up):
#   cd secrets && agenix --rekey -i /etc/agenix/host-pq.key
# Piping a new value into `agenix -e` needs no identity. `agenix -c` checks
# ssh recipients only, so it reports every post-quantum file as failed.
# repo-secrets (tests/repo/secrets.nix) checks every host can decrypt what it
# reads. Values committed before 2026-12, and any file on ssh recipients, are
# classical X25519 in public git history: treat them as public; re-encrypting
# an old value does not protect it, a new value does.

let
  inherit (import ../lib/ssh-mesh.nix) hosts;
  # Post-quantum recipients (ageKey). A file moves to them whole: age cannot mix post-quantum and ssh-ed25519 recipients.
  nexusPq = hosts.Nexus.ageKey;
  brightfallsPq = hosts.BrightFalls.ageKey;
  nightspringsPq = hosts.NightSprings.ageKey;
  nightspringsNixosPq = hosts."NightSprings-NixOS".ageKey;
  worklaptopPq = hosts.WorkLaptop.ageKey;
in
{
  "nexus/disk0.age".publicKeys = [ nexusPq ];
  "nexus/disk1.age".publicKeys = [ nexusPq ];
  "nexus/disk2.age".publicKeys = [ nexusPq ];
  "nexus/disk3.age".publicKeys = [ nexusPq ];
  "nexus/disk4.age".publicKeys = [ nexusPq ];
  "nexus/disk5.age".publicKeys = [ nexusPq ];
  "nexus/disk6.age".publicKeys = [ nexusPq ];
  "nexus/disk7.age".publicKeys = [ nexusPq ];
  "nexus/disk8.age".publicKeys = [ nexusPq ];
  "nexus/disk9.age".publicKeys = [ nexusPq ];

  "nexus/atticus-env.age".publicKeys = [ nexusPq ];
  "nexus/atticus-cache-kek.age".publicKeys = [ nexusPq ];
  "nexus/atticus-netrc.age".publicKeys = [ nexusPq ];
  # Telegram bot credentials for Nexus's alerts (telegram-notify, smartd).
  "nexus/janitor.env.age".publicKeys = [ nexusPq ];
  "nexus/restic-env.age".publicKeys = [ nexusPq ];
  "nexus/restic-password.age".publicKeys = [ nexusPq ];
  "nexus/route53-env.age".publicKeys = [ nexusPq ];
  "nexus/fpnas-sync-key.age".publicKeys = [ nexusPq ];
  "nexus/zigbee2mqtt.env.age".publicKeys = [ nexusPq ];
  "nexus/fuel-finder.age".publicKeys = [ nexusPq ];
  "nexus/fuel-finder-station.age".publicKeys = [ nexusPq ];
  "nexus/ssh-mesh-ca.age".publicKeys = [ nexusPq ];

  "worklaptop/atticus-netrc.age".publicKeys = [ worklaptopPq ];

  "brightfalls/atticus-netrc.age".publicKeys = [ brightfallsPq ];
  # MQTT broker and Zigbee2MQTT device names for the office panel's desk-mqtt.
  "brightfalls/office-mqtt.age".publicKeys = [ brightfallsPq ];

  "nightsprings/atticus-netrc.age".publicKeys = [ nightspringsPq ];
  "nightsprings-nixos/atticus-netrc.age".publicKeys = [ nightspringsNixosPq ];

  "shared/openrouter.env.age".publicKeys = [
    nexusPq
    brightfallsPq
    nightspringsPq
    worklaptopPq
  ];
  # CalDAV base URL, user and app password for the read-only calendar sync
  # (BrightFalls and NightSprings desktops).
  "shared/caldav-url.age".publicKeys = [
    brightfallsPq
    nightspringsNixosPq
  ];
  "shared/caldav-user.age".publicKeys = [
    brightfallsPq
    nightspringsNixosPq
  ];
  "shared/caldav-password.age".publicKeys = [
    brightfallsPq
    nightspringsNixosPq
  ];
  # Location, warnings region and broker for the weather panel's desk-weather
  # (BrightFalls and NightSprings).
  "shared/weather.age".publicKeys = [
    brightfallsPq
    nightspringsNixosPq
  ];
}
