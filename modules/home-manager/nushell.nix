{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.custom.nushell;
in
{
  options.custom.nushell = {
    enable = lib.mkEnableOption "Nushell, launched on demand from the login shell";
    darwinAliases = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Enable Darwin-specific commands (reloadDock)";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        programs.nushell = {
          enable = true;
          loadSessionVariables = true;

          # `ls` stays Nushell's structured builtin; eza gets its own name.
          shellAliases = {
            ll = "${lib.getExe pkgs.eza} --icons --color=always";
          };

          settings = {
            # Colours resolvable and unresolvable externals differently, the way
            # zsh-syntax-highlighting does. Off by default.
            highlight_resolved_externals = true;
          };

          # An `alias` body is a single expression, so this has to be a `def`.
          extraConfig = ''
            def nix-gc [] {
              nix-collect-garbage --delete-old
              sudo nix-collect-garbage --delete-old
              nix-store --optimize -v
            }
          '';
        };
        programs.carapace.enable = true;
      }
      (lib.mkIf cfg.darwinAliases {
        programs.nushell.extraConfig = ''
          def reloadDock [] {
            defaults write com.apple.dock ResetLaunchPad -bool true
            killall Dock
            defaults write com.apple.dock ResetLaunchPad -bool false
          }
        '';
      })
    ]
  );
}
