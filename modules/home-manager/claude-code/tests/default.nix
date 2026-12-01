# The claude-code module's tests, as flake checks:
#   nix build .#checks.<system>.claude-wipe-memories
{ pkgs }:
{
  claude-wipe-memories = pkgs.runCommand "claude-wipe-memories-tests" { } ''
    bash ${./run.sh} ${pkgs.lib.getExe (pkgs.callPackage ../wipe-memories.nix { })}
    touch $out
  '';
}
