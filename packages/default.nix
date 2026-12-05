# Entry point for `nix-update -f packages/default.nix <attr>`: the hand-pinned
# packages, built against the nixpkgs revision locked in flake.lock. Not used
# by the flake itself. Update one from the repo root with
# .github/scripts/update/nix-update.sh <attr>; the weekly update runs every
# updater listed in .github/scripts/update/packages.sh, which must name each
# attribute here (the repo-package-updaters check).
{
  system ? "x86_64-linux",
}:
let
  lock = builtins.fromJSON (builtins.readFile ../flake.lock);
  locked = lock.nodes.${lock.nodes.root.inputs.nixpkgs}.locked;
  nixpkgs = builtins.fetchTree {
    inherit (locked)
      type
      owner
      repo
      rev
      narHash
      ;
  };
  pkgs = import nixpkgs { inherit system; };
in
{
  maicord = pkgs.callPackage ./maicord/package.nix { };
  exiled-exchange-2 = pkgs.callPackage ./exiled-exchange-2.nix { };
  path-of-building-poe2 = pkgs.callPackage ./path-of-building-poe2.nix { };
  reshade-linux = pkgs.callPackage ./reshade-linux { };

  petlibro = pkgs.callPackage ./home-assistant/petlibro.nix { };
  metron = pkgs.callPackage ./home-assistant/metron.nix { };
  calendar-card-pro = pkgs.callPackage ./home-assistant/calendar-card-pro.nix { };
  zp-cards = pkgs.callPackage ./home-assistant/zp-cards.nix { };
}
