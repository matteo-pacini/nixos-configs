# Filesystem identities from the /etc/nixos/machine.nix the Aurora Installer
# wrote on this Mac (2026-11-29). They are Aurora's `minimal` image identities
# (images/layouts.json); the installer kept them.
#
# aurora.nixosModules.image declares the filesystems on these identities:
# Btrfs subvolumes `root` (/) and `home` (/home) inside the LUKS volume that
# Aurora's initrd unlocks, ext4 /boot and FAT /boot/efi. Do not add the
# fileSystems or LUKS devices from nixos-generate-config.
{ lib, ... }:
{
  aurora.imageLayout = lib.mkForce {
    rootUUID = "3e38403c-c023-5cd8-ad8a-2b5201ea9a1e";
    bootUUID = "8fa8c04c-7c24-55db-bbf5-5b077e43a6a5";
    efiUUID = "1F0F-7CA6";
  };
}
