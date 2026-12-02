# The custom.* nix-darwin modules every Darwin configuration imports.
{
  imports = [
    ./nix-core.nix
    ./system-defaults.nix
    ./fonts.nix
    ./nix-index.nix
    ./ssh-mesh.nix
    ./auto-deploy.nix
    ./xcode.nix
  ];
}
