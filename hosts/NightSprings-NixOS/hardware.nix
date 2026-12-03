# Filesystem identities from the /etc/nixos/machine.nix the Aurora Installer
# wrote on this Mac (2026-11-29). They are Aurora's `minimal` image identities
# (images/layouts.json); the installer kept them.
#
# aurora.nixosModules.image declares the filesystems on these identities:
# Btrfs subvolumes `root` (/) and `home` (/home) inside the LUKS volume that
# Aurora's initrd unlocks, ext4 /boot and FAT /boot/efi. Do not add the
# fileSystems or LUKS devices from nixos-generate-config.
{ config, lib, ... }:
let
  rootDevice = "/dev/disk/by-uuid/${config.aurora.imageLayout.rootUUID}";
in
{
  aurora.imageLayout = lib.mkForce {
    rootUUID = "3e38403c-c023-5cd8-ad8a-2b5201ea9a1e";
    bootUUID = "8fa8c04c-7c24-55db-bbf5-5b077e43a6a5";
    efiUUID = "1F0F-7CA6";
  };

  # This Mac's USB-C controllers (DT `apple,t6000-dwc3`) bind only to
  # dwc3-apple, which Aurora's initrd list lacks (it has dwc3 and
  # dwc3-of-simple). Without it stage 1 has no xHCI and the cd321x Type-C
  # controllers defer: no USB keyboard at the LUKS prompt, and the external
  # displays stay disconnected, so the prompt shows only on the internal
  # panel. typec_displayport brings up DP alt mode on those ports in stage 1.
  # Caveat: DP alt mode and the DCP-ext routes now come up in stage 1 and are
  # handed to stage 2; a DCP hotplug race like aurora-silicon/linux#2096 can
  # leave an external display dark after boot.
  # Drop this once Aurora's initrd list includes dwc3-apple.
  # WAIT-FOR manual: none (checked 2026-11-30)
  boot.initrd.availableKernelModules = [
    "dwc3-apple"
    "typec_displayport"
  ];

  # Aurora ships its own AVD firmware (aurora-avd-fw) and VA-API driver
  # whatever this says. Left on, nixos-apple-silicon's older avd-fw wins the
  # firmware collision on most images, so the kernel loads it instead.
  # Drop this once Aurora turns it off itself.
  # WAIT-FOR manual: none (checked 2026-11-30)
  hardware.asahi.avd.enable = false;

  # The subvolumes below live on the same btrfs as Aurora's `root` and `home`
  # and must be created on it before a build that mounts them is booted.
  # Options are lists, so these merge with Aurora's subvol= and compress=.
  fileSystems."/".options = [ "noatime" ];
  fileSystems."/home".options = [ "noatime" ];
  fileSystems."/nix" = {
    device = rootDevice;
    fsType = "btrfs";
    options = [
      "subvol=nix"
      "compress=zstd:1"
      "noatime"
    ];
  };
  fileSystems."/var/log" = {
    device = rootDevice;
    fsType = "btrfs";
    options = [
      "subvol=log"
      "compress=zstd:1"
      "noatime"
    ];
  };
  # Its own subvolume: btrfs refuses to snapshot a subvolume holding an
  # active swapfile.
  fileSystems."/swap" = {
    device = rootDevice;
    fsType = "btrfs";
    options = [
      "subvol=swap"
      "noatime"
    ];
  };

  swapDevices = [
    {
      device = "/swap/swapfile";
      size = 16 * 1024;
    }
  ];

  # The default list holds one mount point per device, so the one btrfs is
  # scrubbed once.
  services.btrfs.autoScrub.enable = true;
}
