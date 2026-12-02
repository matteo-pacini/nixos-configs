{
  flake.modules.homeManager.release-check =
    {
      config,
      lib,
      ...
    }:
    {
      # Home Manager master still reports 26.11 after nixpkgs unstable moved to
      # 27.05. Silence only that pair, so any other mismatch still warns.
      # WAIT-FOR merged: https://github.com/nix-community/home-manager/pull/10233
      home.enableNixpkgsReleaseCheck =
        !(config.home.version.release == "26.11" && lib.trivial.release == "27.05");
    };
}
