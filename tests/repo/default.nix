# Repository-wide lints, as flake checks. `repo-lint` builds them all; CI runs
# it on every PR (pr-build.yml):
#   nix build .#checks.<system>.repo-lint
# `src` is the flake's source: only tracked files.
{ pkgs, src }:
let
  inherit (pkgs) lib;
  script =
    name: file: inputs:
    pkgs.runCommand name { nativeBuildInputs = inputs; } ''
      bash ${file} ${src}
      touch $out
    '';
  secretErrors = import ./secrets.nix { inherit lib src; };
  checks = {
    repo-secrets = pkgs.runCommand "repo-secrets" { } (
      if secretErrors == [ ] then
        "touch $out"
      else
        ''
          printf '%s\n' ${lib.escapeShellArgs secretErrors} >&2
          exit 1
        ''
    );
    repo-wait-for = script "repo-wait-for" ./wait-for.sh [ ];
    repo-doc-paths = script "repo-doc-paths" ./doc-paths.sh [ ];
    repo-package-updaters = script "repo-package-updaters" ./package-updaters.sh [ ];
    repo-nixfmt = pkgs.runCommand "repo-nixfmt" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
      cd ${src}
      find . -name '*.nix' -print0 | xargs -0 nixfmt --check
      touch $out
    '';
  };
in
checks
// {
  repo-lint = pkgs.linkFarm "repo-lint" (
    lib.mapAttrsToList (name: path: { inherit name path; }) checks
  );
}
