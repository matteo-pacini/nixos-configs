# PLACEHOLDER until the Aurora Installer has run on this Mac.
#
# The installer writes /etc/nixos/machine.nix. Compare its
# `aurora.imageLayout` (rootUUID, bootUUID, efiUUID) and `system.stateVersion`
# with the values here and in default.nix, and copy over any that differ.
# The values below are Aurora's `minimal` image identities
# (images/layouts.json on channel-testing).
#
# aurora.nixosModules.image declares the filesystems on these identities:
# Btrfs subvolumes `root` (/) and `home` (/home), ext4 /boot and FAT
# /boot/efi. Do not add the fileSystems from nixos-generate-config.
{ lib, ... }:
{
  aurora.imageLayout = lib.mkForce {
    rootUUID = "3e38403c-c023-5cd8-ad8a-2b5201ea9a1e";
    bootUUID = "8fa8c04c-7c24-55db-bbf5-5b077e43a6a5";
    efiUUID = "1F0F-7CA6";
  };
}
