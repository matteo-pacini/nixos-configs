# The user side of the Hyprland session that desktop.nix starts through UWSM.
{ ... }:
{
  xdg.configFile."hypr/hyprland.lua".source = ./hyprland.lua;

  # Every app the launcher starts gets its own UWSM unit, as the binds in
  # hyprland.lua do.
  programs.fuzzel = {
    enable = true;
    settings.main.launch-prefix = "uwsm app --";
  };

  services.hyprpolkitagent.enable = true;
}
