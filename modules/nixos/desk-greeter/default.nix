# greetd and the desk's login screen, part of the desk feature
# (modules/nixos/desk.nix imports it).
# The first login of each boot is greetd's initial_session, with no
# password (the whole system is encrypted). After a logout, greetd's greeter
# is desk-greeter: a Hyprland of its own with the session's monitor and
# input rules, running the login screen (user/quickshell/greeter.qml in
# modules/home-manager/desk) as the greeter user. If that ends without a
# session, Quickshell fails to load or crashes, or Ctrl+Alt+BackSpace ends
# it, desk-greeter starts tuigreet on VT 1 instead (desk-greeter.sh).
#
# Everything the greeter user reads is in the store: the scripts, the Lua
# and QML trees, the palette, and the desk user's generated host.lua, read
# from their Home Manager configuration at evaluation, less lidLock
# (host-lua.nix).
{
  flake.modules.nixos.desk-greeter =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      deskUser = config.custom.host.user;
      # The Exec line of hyprland-uwsm.desktop.
      session = "${lib.getExe config.programs.uwsm.package} start -e -D Hyprland hyprland.desktop";
      desk = config.home-manager.users.${deskUser}.custom.desk;
      homeData = config.home-manager.users.${deskUser}.xdg.dataFile;
      user = ../../home-manager/desk/user;
      hyprland = config.programs.hyprland.package;
      hub = desk.kvm.hub;
      kvmHub = lib.optionalString (hub != null) "${hub.vendor}:${hub.product} ${hub.port}";

      # The session's own monitor and input files beside the login screen's
      # entry point, which requires them from its directory.
      # Copies, not links: Hyprland's require() looks beside the entry point's
      # resolved path.
      hyprConfig = pkgs.runCommand "desk-greeter-hypr" { } ''
        mkdir $out
        cp ${./hyprland.lua} $out/hyprland.lua
        # lock.lua: internal.lua requires it; it runs it only with lidLock,
        # which the login screen's host.lua does not have (host-lua.nix).
        for f in monitors input internal kvm lock; do
          cp ${user + "/hypr"}/$f.lua $out/
        done
      '';
      hostData = pkgs.writeTextDir "desk/hypr/host.lua" (
        import ./host-lua.nix { inherit lib; } homeData."desk/hypr/host.lua".text
      );
      # Theme.qml reads $XDG_CONFIG_HOME/desk/theme.json.
      qsConfig = pkgs.linkFarm "desk-greeter-config" {
        "desk/theme.json" = user + "/desk/theme.json";
      };

      # As the session's KVM units run it (modules/home-manager/desk/default.nix).
      deskKvm = pkgs.writeShellApplication {
        name = "desk-kvm";
        runtimeInputs = with pkgs; [
          coreutils
          hyprland
          systemd
        ];
        text = builtins.readFile ../../home-manager/desk/desk-kvm.sh;
      };

      greeterShell = pkgs.writeShellApplication {
        name = "desk-greeter-shell";
        runtimeInputs = [
          pkgs.coreutils
          hyprland
          pkgs.quickshell
          pkgs.systemd
        ];
        text = ''
          qml="${user + "/quickshell"}/greeter.qml"
          qs_config="${qsConfig}"
          kvm="${lib.optionalString (hub != null) (lib.getExe deskKvm)}"
          kvm_hub="${kvmHub}"
        ''
        + builtins.readFile ./desk-greeter-shell.sh;
      };

      greeter = pkgs.writeShellApplication {
        name = "desk-greeter";
        # Also the PATH Hyprland, the Lua it runs (internal.lua's busctl) and
        # Quickshell inherit.
        runtimeInputs = [
          pkgs.coreutils
          hyprland
          pkgs.quickshell
          pkgs.systemd
        ];
        text = ''
          hyprland="${lib.getExe' hyprland "Hyprland"}"
          hypr_config="${hyprConfig}"
          host_data="${hostData}"
          shell="${lib.getExe greeterShell}"
          kvm_hub="${kvmHub}"
          fallback=(${lib.getExe pkgs.tuigreet} --time --remember --cmd ${lib.escapeShellArg session})
          export DESK_GREETER_USER=${lib.escapeShellArg deskUser}
          export DESK_GREETER_SESSION=${lib.escapeShellArg session}
        ''
        + builtins.readFile ./desk-greeter.sh;
      };
    in
    {
      config = {
        # For building and inspecting it alone.
        system.build.deskGreeter = greeter;

        services.greetd = {
          enable = true;
          # tuigreet, the fallback, draws on VT 1 itself: no boot messages over it.
          useTextGreeter = true;
          settings = {
            initial_session = {
              user = deskUser;
              command = session;
            };
            default_session.command = lib.getExe greeter;
          };
        };
      };
    };
}
