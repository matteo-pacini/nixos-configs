# The noise filter's conf generator (../noise-filter-conf.nix) against the
# state files in noise-filter-conf/fixtures; the cases are in run.sh. The
# plugin is a stand-in path: the conf only names it.
{ pkgs }:
let
  gen = pkgs.callPackage ../noise-filter-conf.nix {
    deepfilternet = pkgs.runCommand "deepfilternet-stand-in" { } ''
      mkdir -p $out/lib/ladspa
      touch $out/lib/ladspa/libdeep_filter_ladspa.so
    '';
  };
in
pkgs.runCommand "noise-filter-conf-tests"
  {
    nativeBuildInputs = [
      pkgs.jq
      pkgs.pipewire
    ];
  }
  ''
    bash ${./noise-filter-conf/run.sh} ${pkgs.lib.getExe gen} ${./noise-filter-conf/fixtures}
    touch $out
  ''
