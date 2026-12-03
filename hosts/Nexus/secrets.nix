{
  # Post-quantum identity for the disk keys; the ssh host key from mkHost still decrypts the rest.
  age.identityPaths = [ "/etc/agenix/host-pq.key" ];

  age.secrets."nexus/disk0".file = ../../secrets/nexus/disk0.age;
  age.secrets."nexus/disk1".file = ../../secrets/nexus/disk1.age;
  age.secrets."nexus/disk2".file = ../../secrets/nexus/disk2.age;
  age.secrets."nexus/disk3".file = ../../secrets/nexus/disk3.age;
  age.secrets."nexus/disk4".file = ../../secrets/nexus/disk4.age;
  age.secrets."nexus/disk5".file = ../../secrets/nexus/disk5.age;
  age.secrets."nexus/disk6".file = ../../secrets/nexus/disk6.age;
  age.secrets."nexus/disk7".file = ../../secrets/nexus/disk7.age;
  age.secrets."nexus/disk8".file = ../../secrets/nexus/disk8.age;
  age.secrets."nexus/disk9".file = ../../secrets/nexus/disk9.age;
  age.secrets."nexus/attic-env".file = ../../secrets/nexus/attic-env.age;
  age.secrets."nexus/attic-netrc".file = ../../secrets/nexus/attic-netrc.age;
  age.secrets."nexus/janitor.env".file = ../../secrets/nexus/janitor.env.age;
  age.secrets."nexus/restic-env".file = ../../secrets/nexus/restic-env.age;
  age.secrets."nexus/restic-password".file = ../../secrets/nexus/restic-password.age;
  age.secrets."nexus/route53-env".file = ../../secrets/nexus/route53-env.age;
  age.secrets."nexus/fuel-finder".file = ../../secrets/nexus/fuel-finder.age;
  age.secrets."nexus/fuel-finder-station".file = ../../secrets/nexus/fuel-finder-station.age;
  age.secrets."nexus/fpnas-sync-key" = {
    file = ../../secrets/nexus/fpnas-sync-key.age;
    owner = "fabrizio"; # fpnas-sync runs as fabrizio so pulled files get its ownership
    mode = "400";
  };

  age.secrets."nexus/grafana-admin-password" = {
    file = ../../secrets/nexus/grafana-admin-password.age;
    owner = "grafana";
    group = "grafana";
    mode = "770";
  };
  age.secrets."nexus/grafana-secret-key" = {
    file = ../../secrets/nexus/grafana-secret-key.age;
    owner = "grafana";
    group = "grafana";
    mode = "770";
  };

  age.secrets."nexus/zigbee2mqtt.env" = {
    file = ../../secrets/nexus/zigbee2mqtt.env.age;
    owner = "zigbee2mqtt";
    group = "zigbee2mqtt";
    mode = "770";
  };
  age.secrets."nexus/ssh-mesh-ca" = {
    file = ../../secrets/nexus/ssh-mesh-ca.age;
    owner = "sshca";
    group = "sshca";
    mode = "400";
  };
  age.secrets."openrouter.env" = {
    file = ../../secrets/shared/openrouter.env.age;
    owner = "matteo"; # opencode launcher runs as the user; default root:root 0400 would block it
  };
}
