# nix.buildMachines entry for NightSprings-NixOS (the M1 Max booted into
# Aurora NixOS) as a native aarch64-linux remote builder, reached over the
# SSH mesh. As with nexus-builder.nix, nix-daemon (root) reads the user's
# mesh key and the ssh-mesh feature pins NightSprings-NixOS' host key in the
# system known_hosts. It answers only while the Mac runs NixOS.
#
# Shared by the NixOS and Darwin nix-core modules. lanOnly: the source host
# has no Tailscale (lib/ssh-mesh.nix), so reach it over the LAN.
{
  sshKey,
  lanOnly ? false,
}:
let
  host = (import ../../lib/ssh-mesh.nix).hosts."NightSprings-NixOS";
in
{
  protocol = "ssh-ng";
  hostName = "${if lanOnly then host.lan else host.tailscale}:${toString host.port}";
  sshUser = host.user;
  inherit sshKey;
  systems = [ "aarch64-linux" ];
  # The same machine and limits as nightsprings-builder.nix: cores = 0 lets
  # each job use all 10 cores, so a few concurrent jobs already saturate it,
  # and it is a laptop in daily use.
  maxJobs = 4;
  speedFactor = 50;
  # Its own system-features, minus gccarch-armv8-a.
  supportedFeatures = [
    "benchmark"
    "big-parallel"
    "kvm"
    "nixos-test"
  ];
}
