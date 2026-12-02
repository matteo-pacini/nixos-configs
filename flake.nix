{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Bleeding-edge nixpkgs master, used only to source a handful of
    # fast-moving packages (claude-code, opencode, herdr) ahead of the
    # nixos-unstable pin. Injected via overlays/shared.nix. Bump with
    # `nix flake update nixpkgs-master`.
    nixpkgs-master.url = "github:NixOS/nixpkgs/master";
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    nix-darwin.url = "github:lnl7/nix-darwin/master";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";
    nix-homebrew.url = "github:zhaofengli/nix-homebrew";
    agenix.url = "github:ryantm/agenix";
    agenix.inputs.nixpkgs.follows = "nixpkgs";
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";
    nur.url = "github:nix-community/NUR";
    nur.inputs.nixpkgs.follows = "nixpkgs";
    homebrew-core = {
      url = "github:homebrew/homebrew-core";
      flake = false;
    };
    homebrew-cask = {
      url = "github:homebrew/homebrew-cask";
      flake = false;
    };
    xcode-dracula-theme = {
      url = "github:dracula/xcode";
      flake = false;
    };
    sublime-dracula-theme = {
      url = "github:dracula/sublime";
      flake = false;
    };
    dracula-wallpaper = {
      url = "github:dracula/wallpaper";
      flake = false;
    };
    firefox-gnome-theme = {
      url = "github:rafaelmardojai/firefox-gnome-theme";
      flake = false;
    };
    mac-app-util.url = "github:hraban/mac-app-util";
    mac-app-util.inputs.nixpkgs.follows = "nixpkgs";
    mac-app-util.inputs.treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
    mac-app-util.inputs.cl-nix-lite.inputs.nixpkgs.follows = "nixpkgs";
    mac-app-util.inputs.cl-nix-lite.inputs.treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
    nvf.url = "github:NotAShelf/nvf";
    nvf.inputs.nixpkgs.follows = "nixpkgs";
    nix-index-database.url = "github:nix-community/nix-index-database";
    nix-index-database.inputs.nixpkgs.follows = "nixpkgs";
    #########
    # comin #
    #########
    # Pinned to a release: a broken comin cannot deploy its own fix.
    comin.url = "github:nlewo/comin/v0.14.0";
    comin.inputs.nixpkgs.follows = "nixpkgs";
    # Only used by comin's formatter; following avoids a second nixpkgs in the lock.
    comin.inputs.treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
    hex.url = "github:anomalyco/hex/v3.5.2";
    # Must share the system's glibc: Mesa's Vulkan drivers load into Hex's
    # process, and an older glibc leaves it with no GPU adapter.
    hex.inputs.nixpkgs.follows = "nixpkgs";
    hex.inputs.home-manager.follows = "home-manager";
    # NightSprings (Aurora NixOS). No nixpkgs follows: the host is built on
    # Aurora's own pin, which its binary cache matches. Pinned to a
    # channel-testing commit so `nix flake update` leaves it alone: it carries
    # the boot chain, so bump it by hand after reading what changed.
    aurora.url = "github:aurora-silicon/nixos-aurora/fd6219cd121d77ac0e23dbfe52299d712df90dc1";
    # Home Manager for NightSprings-NixOS only, on Aurora's hand-pinned 26.11
    # nixpkgs. HM master will move to 27.05 and may then use what 26.11
    # lacks, so this is a master commit still at 26.11, pinned by rev: bump
    # it by hand with `aurora`, and track release-26.11 once HM cuts it.
    # WAIT-FOR closed: nix-community/home-manager#10232
    home-manager-aurora.url = "github:nix-community/home-manager/5f5abf5eb8de62d954232f3797b5bf4505656b91";
    home-manager-aurora.inputs.nixpkgs.follows = "aurora/nixpkgs";
  };

  # The top-level modules under hosts/ and modules/ (lib/walk.nix says which
  # files those are) set the options declared in
  # lib/flake-options.nix; docs/dendritic-handbook.md explains the layout.
  outputs =
    inputs@{ self, nixpkgs, ... }:
    let
      walk = import ./lib/walk.nix;
    in
    (nixpkgs.lib.evalModules {
      specialArgs = { inherit inputs self; };
      modules = [ ./lib/flake-options.nix ] ++ walk ./hosts ++ walk ./modules;
    }).config.flake;
}
