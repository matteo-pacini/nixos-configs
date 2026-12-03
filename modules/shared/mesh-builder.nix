# nix.buildMachines entry for a remote builder reached over the SSH mesh:
# Nexus (x86_64-linux), NightSprings (aarch64-darwin) or NightSprings-NixOS
# (aarch64-linux). The connection is made by nix-daemon (root), which reads
# the user's mesh key; ssh loads the adjacent mesh-cert.pub automatically.
# publicHostKey is left unset: the ssh-mesh modules pin each builder's host
# key in the system known_hosts, which root's ssh reads.
#
# Shared by the NixOS and Darwin nix-core modules. host is the builder,
# fromHost the host using it: when fromHost is lanOnly in lib/ssh-mesh.nix
# (no Tailscale), the builder is reached over the LAN.
{
  host,
  fromHost,
  sshKey,
}:
let
  mesh = import ../../lib/ssh-mesh.nix;
  dest = mesh.hosts.${host};
  lanOnly = mesh.hosts.${fromHost}.lanOnly or false;

  machines = {
    Nexus = {
      # Native only: aarch64-linux goes to NightSprings-NixOS.
      systems = [ "x86_64-linux" ];
      # Each job gets Nexus's own `cores` (8), so 8 jobs use 64 of its 72
      # threads and leave ~15 GiB RAM per job, with headroom for its services.
      maxJobs = 8;
      speedFactor = 100;
      supportedFeatures = [
        "big-parallel"
        "benchmark"
      ];
    };
    # The M1 Max booted into macOS.
    NightSprings = {
      systems = [ "aarch64-darwin" ];
      # NightSprings runs with cores = 0 (each job may use all 10 cores), so a
      # few concurrent jobs already saturate it; it is also a laptop in daily use.
      maxJobs = 4;
      speedFactor = 50;
      # Its own system-features, minus nixos-test (no aarch64-darwin derivation
      # needs it).
      supportedFeatures = [
        "apple-virt"
        "benchmark"
        "big-parallel"
      ];
    };
    # The M1 Max booted into Aurora NixOS, a native aarch64-linux builder. It
    # answers only while the Mac runs NixOS.
    "NightSprings-NixOS" = {
      systems = [ "aarch64-linux" ];
      # The same machine and limits as NightSprings: cores = 0 lets each job
      # use all 10 cores, so a few concurrent jobs already saturate it, and it
      # is a laptop in daily use.
      maxJobs = 4;
      speedFactor = 50;
      # Its own system-features, minus gccarch-armv8-a.
      supportedFeatures = [
        "benchmark"
        "big-parallel"
        "kvm"
        "nixos-test"
      ];
    };
  };
in
{
  protocol = "ssh-ng";
  hostName = "${if lanOnly then dest.lan else dest.tailscale}:${toString dest.port}";
  sshUser = dest.user;
  inherit sshKey;
}
// machines.${host}
