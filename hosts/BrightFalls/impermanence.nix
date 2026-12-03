{ lib, ... }:
{
  # impermanence asserts it; disko does not set it for btrfs subvolumes.
  fileSystems."/persist".neededForBoot = true;
  # Mounted in the initrd so the users activation creates /home/matteo on
  # @home, not on the tmpfs root it would otherwise run against.
  fileSystems."/home".neededForBoot = true;
  services.btrfs.autoScrub.enable = true;

  environment.persistence."/persist" = {
    hideMounts = true;
    directories = [
      "/var/lib/nixos"
      "/var/log"
      "/var/lib/systemd/timers"
      "/var/lib/systemd/coredump"
      "/var/lib/NetworkManager"
      {
        directory = "/etc/NetworkManager/system-connections";
        mode = "0700";
      }
      {
        directory = "/var/lib/tailscale";
        mode = "0700";
      }
      {
        directory = "/var/lib/bluetooth";
        mode = "0700";
      }
      "/etc/mullvad-vpn"
      # Not declared through services.lact.settings: a store link would stop
      # the LACT GUI from saving.
      "/etc/lact"
      "/var/lib/comin"
      {
        directory = "/var/lib/comin-deploy";
        group = "wheel";
        mode = "0775";
      }
      {
        directory = "/var/lib/fwupd";
        user = "fwupd-refresh";
        group = "fwupd-refresh";
      }
      "/var/lib/libvirt"
    ];
    files = [
      "/etc/machine-id"
      # systemd-creds host key; libvirt's secret encryption refuses one on tmpfs.
      "/var/lib/systemd/credential.secret"
    ];
  };

  # Read straight from /persist: agenix decrypts before impermanence's binds
  # exist. mkForce: mkHost's /etc/ssh entry would otherwise be merged in.
  age.identityPaths = lib.mkForce [ "/persist/etc/ssh/ssh_host_ed25519_key" ];
  services.openssh.hostKeys = [
    {
      type = "rsa";
      bits = 4096;
      path = "/persist/etc/ssh/ssh_host_rsa_key";
    }
    {
      type = "ed25519";
      path = "/persist/etc/ssh/ssh_host_ed25519_key";
    }
    {
      type = "mldsa44-ed25519";
      path = "/persist/etc/ssh/ssh_host_mldsa44_ed25519_key";
    }
  ];

  # /var/log and the coredump directory are on the btrfs pool shared with /nix and /home.
  systemd.coredump.settings.Coredump = {
    MaxUse = "2G";
    ExternalSizeMax = "2G";
  };
  services.journald.settings.Journal.SystemMaxUse = "2G";
}
