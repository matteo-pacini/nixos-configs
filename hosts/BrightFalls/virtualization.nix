{ pkgs, ... }:
{
  virtualisation.spiceUSBRedirection.enable = true;

  users.users.matteo.extraGroups = [ "libvirtd" ];

  programs.virt-manager.enable = true;

  virtualisation.libvirtd = {
    enable = true;
    qemu = {
      package = pkgs.qemu_kvm;
      runAsRoot = true;
      swtpm.enable = true;
      vhostUserPackages = [ pkgs.virtiofsd ];
    };
  };
}
