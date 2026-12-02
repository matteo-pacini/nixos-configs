# mac-app-util: trampoline .app bundles, so Spotlight and the Dock find
# Nix-installed apps. Its Home Manager half is in modules/home-manager.nix.
{ inputs, ... }:
{
  flake.modules.darwin.mac-app-util = inputs.mac-app-util.darwinModules.default;
}
