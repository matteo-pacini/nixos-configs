{
  pkgs,
  modulesPath,
  ...
}:
{
  imports = [
    (modulesPath + "/installer/scan/not-detected.nix")
  ];

  # Kernel modules for UM890 Pro (NVMe-only, no SATA)
  # r8169: Realtek RTL8125 2.5GbE NIC for initrd SSH (remote LUKS unlock)
  boot.initrd.availableKernelModules = [
    "nvme"
    "xhci_pci"
    "usbhid"
    "sd_mod"
    "r8169"
  ];
  boot.kernelModules = [
    "kvm-amd"
    "ntsync"
  ];

  # amd_pstate=active enables EPP (Energy Performance Preference) mode
  # On Linux 6.5+ with Zen2+, amd_pstate is default but explicit active mode
  # ensures best performance/efficiency balance for Zen4 (8845HS)
  boot.kernelParams = [
    "amd_pstate=active"
    "pcie_aspm=off"
    "iommu=pt"
    "pci=realloc,assign-busses,pcie_bus_perf"
  ];

  # Both monitors sit behind a DisplayPort KVM. Without this, switching away
  # hot-unplugs both outputs: XWayland collapses its root window to 0x0 and
  # Steam/CEF latch broken geometry until restart. Forcing connector status
  # (video=...:e) plus a firmware EDID keeps amdgpu reporting both monitors
  # connected (emulated virtual sink, no link training), so the compositor
  # never sees the unplug. EDIDs captured from the real panels via
  # /sys/class/drm/card1-DP-*/edid. Cost: real unplugs are invisible too;
  # re-capture EDID if a monitor is replaced.
  hardware.display = {
    edid.packages = [
      (pkgs.runCommand "edid-kvm-monitors" { } ''
        mkdir -p $out/lib/firmware/edid
        cp ${./edid/pg278qr.bin} $out/lib/firmware/edid/pg278qr.bin
        cp ${./edid/u2719d.bin} $out/lib/firmware/edid/u2719d.bin
      '')
    ];
    outputs."DP-1" = {
      edid = "pg278qr.bin";
      mode = "e";
    };
    outputs."DP-2" = {
      edid = "u2719d.bin";
      mode = "e";
    };
  };

  hardware.cpu.amd.updateMicrocode = true;
  hardware.firmware = [ pkgs.linux-firmware ];
  hardware.enableRedistributableFirmware = true;

  # Limit max CPU frequency to 4.5GHz for thermal/power reasons
  # With amd_pstate=active, the default powersave governor is dynamic (not fixed-min)
  powerManagement.cpufreq.max = 4500000; # kHz

  # Activate the LVM volume group inside the LUKS container
  boot.initrd.services.lvm.enable = true;

  # Flush initrd DHCP lease before stage 2 so NetworkManager can cleanly
  # acquire its own lease and configure DNS in systemd-resolved
  boot.initrd.network.flushBeforeStage2 = true;

  # Initrd networking for remote LUKS unlock via SSH
  boot.initrd.systemd.network = {
    enable = true;
    networks."10-enp2s0" = {
      matchConfig.Name = "enp2s0";
      networkConfig.DHCP = "ipv4";
    };
  };

  # Initrd SSH for remote LUKS unlock (port 2222 to avoid known_hosts conflict with main SSH on 1788)
  # Host keys must be pre-generated (the bootloader install fails on a missing one):
  #   ssh-keygen -t ed25519 -N "" -f /etc/secrets/initrd/ssh_host_ed25519_key
  #   ssh-keygen -t ecdsa -b 384 -N "" -f /etc/secrets/initrd/ssh_host_ecdsa384_key
  boot.initrd.network.ssh = {
    enable = true;
    port = 2222;
    # Mesh certs are accepted too (modules/nixos/ssh-mesh.nix); this static key
    # is the Pixel's, as ConnectBot cannot use certificates.
    authorizedKeys = [
      "ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBDOGWjEq3LkvIpljDs6atxMd+hj2ZZW2j4fxGh9JH25dzYowZpWzv7/5t3x2Vvd/DkHruIuGlF7xEYnGBnaAqTrLGK0pyzhcKIWk9ujiSjAtSUcp1YR1zb4LwHBRKE594w== Pixel 9 Fold"
    ];
    hostKeys = [
      "/etc/secrets/initrd/ssh_host_ed25519_key"
      "/etc/secrets/initrd/ssh_host_ecdsa384_key"
    ];
    extraConfig = "StrictModes no";
  };

  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];
}
