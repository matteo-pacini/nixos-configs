{
  flake.modules.homeManager.mpv =
    {
      lib,
      pkgs,
      ...
    }:
    {
      imports = [
        ./config.nix
        ./profiles.nix
        ./bindings.nix
        ./scripts.nix
        ./jellyfin-shim.nix
      ];

      config = {
        programs.mpv = {
          enable = true;
          scripts = [
            pkgs.mpvScripts.autoload
            pkgs.mpvScripts.thumbfast
          ];
          # Expose only the discrete GPU to Vulkan so libplacebo can never land
          # on llvmpipe, which runs the nnedi3 shader on the CPU at ~1 fps.
          extraMakeWrapperArgs = lib.optionals pkgs.stdenv.hostPlatform.isLinux [
            "--set"
            "MESA_VK_DEVICE_SELECT"
            "discrete!"
          ];
        };

        home.packages = [ pkgs.optipng ];
      };
    };
}
