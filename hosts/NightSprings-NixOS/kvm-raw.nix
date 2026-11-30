# The kvm-raw specialisation: this configuration with the desk's KVM switch
# handling and held hot-plug recovery off, so a KVM switch away and back
# shows the kernel's own behaviour, for aurora-silicon/linux#3703. How to
# enter, leave and capture: README.md, "NightSprings-NixOS".
{ config, lib, ... }:
let
  # The parent's monitors: the hub's assertion wants no `kvm` monitor without
  # a hub.
  inherit (config.home-manager.users.matteo.custom.desk) monitors;
in
{
  specialisation.kvm-raw.configuration = {
    system.nixos.tags = [ "kvm-raw" ];

    home-manager.users.matteo.custom.desk = {
      kvm.hub = lib.mkForce null;
      kvm.typecReprobe = lib.mkForce false;
      monitors = lib.mkForce (map (m: m // { kvm = false; }) monitors);
    };
  };
}
