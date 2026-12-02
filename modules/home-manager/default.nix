# The custom.* Home Manager modules every Home Manager user imports. The
# Darwin-only ones in ./darwin are added by lib/mk-host.nix.
{
  imports = [
    ./firefox.nix
    ./dracula.nix
    ./git.nix
    ./ssh.nix
    ./atuin.nix
    ./zsh.nix
    ./nushell.nix
    ./shell-tools.nix
    ./nvf.nix
    ./mpv
    ./starship.nix
    ./ghostty.nix
    ./claude-code.nix
    ./codex.nix
    ./opencode.nix
    ./phone-scrcpy.nix
    ./herdr
    ./hex.nix
    ./desk
    ./release-check.nix
  ];
}
