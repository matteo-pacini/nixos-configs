# Named Home Manager bundles: the features and settings several of matteo's
# users share, listed by a user like a feature (docs/dendritic-handbook.md
# §11). Each bundle is whole: a user lists one of matteo-cli, matteo-dev and
# matteo-desktop, and matteo-darwin beside matteo-desktop on a Mac.
{ lib, modulesFor, ... }:
let
  # Module order of the features a bundle may hold. A bundle splices its
  # features in this order, whatever order it names them in, so list options
  # (home.packages, programs.zsh.initContent, …) merge as they would from a
  # user's own list.
  order = [
    "ssh"
    "firefox"
    "dracula"
    "git"
    "atuin"
    "zsh"
    "nushell"
    "shell-tools"
    "nvf"
    "mpv"
    "starship"
    "ghostty"
    "claude-code"
    "codex"
    "opencode"
    "phone-scrcpy"
    "hex"
    "release-check"
    "herdr"
  ];
  features =
    names:
    assert lib.assertMsg (lib.all (
      n: lib.elem n order
    ) names) "bundles.nix: add new features to `order`";
    modulesFor "homeManager" (lib.filter (n: lib.elem n names) order);

  cli = [
    "ssh"
    "zsh"
    "starship"
    "release-check"
  ];
  dev = cli ++ [
    "dracula"
    "git"
    "atuin"
    "shell-tools"
    "nvf"
    "claude-code"
    "codex"
    "opencode"
    "herdr"
  ];
  desktop = dev ++ [
    "firefox"
    "nushell"
    "mpv"
    "ghostty"
    "hex"
  ];

  # Keyed, so a user reaching one through two bundles gets it once.
  devSettings = {
    key = "flake.modules.homeManager.matteo-dev#settings";
    dracula.eza.enable = true;
    dracula.fzf.enable = true;
    dracula.bat.enable = true;
    custom.git.signing.enable = true;
  };
  desktopSettings = {
    key = "flake.modules.homeManager.matteo-desktop#settings";
    custom.git.diffMergeTool = "nvimdiff";
    custom.zsh.suggestionAliases = true;
    custom.mpv.jellyfinShim.enable = true;
  };
in
{
  # Every matteo.
  flake.modules.homeManager.matteo-cli = lib.mkMerge (features cli);

  # The machines matteo works on from a shell: Nexus and every desktop.
  flake.modules.homeManager.matteo-dev = lib.mkMerge (features dev ++ [ devSettings ]);

  # The machines with a screen: BrightFalls, NightSprings, NightSprings-NixOS,
  # WorkLaptop.
  flake.modules.homeManager.matteo-desktop = lib.mkMerge (
    features desktop
    ++ [
      devSettings
      desktopSettings
    ]
  );

  # Settings for the Macs, beside matteo-desktop.
  flake.modules.homeManager.matteo-darwin = {
    custom.zsh.darwinAliases = true;
    custom.nushell.darwinAliases = true;
    dracula.xcode.enable = true;
  };
}
