{
  config,
  lib,
  pkgs,
  ...
}:
{
  programs.hyprland = {
    enable = true;
    withUWSM = true;
  };

  services.greetd = {
    enable = true;
    useTextGreeter = true;
    settings.default_session.command =
      let
        # The Exec line of hyprland-uwsm.desktop.
        session = "${lib.getExe config.programs.uwsm.package} start -e -D Hyprland hyprland.desktop";
      in
      "${lib.getExe pkgs.tuigreet} --time --remember --cmd '${session}'";
  };

  programs.dconf.enable = true;
}
