# disko's VM of this layout, for rehearsing it without the hardware:
#
#   nix build .#nixosConfigurations.BrightFalls.config.system.build.vmWithDisko
#   QEMU_OPTS=-nographic QEMU_KERNEL_PARAMS=console=ttyS0 ./result/bin/disko-vm
#
# Run it with a short $TMPDIR: virtiofsd's sockets go there and a long path
# (over 108 bytes) stops it starting.
#
# The LUKS passphrase and both passwords are "rehearsal". Nothing here
# changes the real system.
{ lib, pkgs, ... }:
{
  virtualisation.vmVariantWithDisko = {
    # qemu-vm.nix replaces fileSystems with virtualisation.fileSystems, so
    # the neededForBoot flags from impermanence.nix have to be set there too.
    virtualisation.fileSystems."/persist".neededForBoot = true;
    virtualisation.fileSystems."/home".neededForBoot = true;

    # The image builder VM and the VM itself; argon2id is formatted and
    # unlocked with its full 4 GiB.
    disko.memSize = 6144;
    # Default 2G; the swap LV alone is 36G. qcow2, so it grows only as written.
    disko.devices.disk.nvme.imageSize = "48G";
    disko.devices.disk.nvme.content.partitions.luks.content.passwordFile = lib.mkForce (
      toString (pkgs.writeText "luks-rehearsal" "rehearsal")
    );

    # Its host key is under /persist, absent from the image, and the VM boots
    # without a bootloader that could carry initrd secrets.
    boot.initrd.network.ssh.enable = lib.mkForce false;

    # agenix cannot decrypt without the real host key.
    users.users.matteo = {
      hashedPasswordFile = lib.mkForce null;
      password = "rehearsal";
    };
    users.users.root.password = "rehearsal";
  };
}
