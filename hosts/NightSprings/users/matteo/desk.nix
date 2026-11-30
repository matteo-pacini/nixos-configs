# NightSprings-NixOS' part of the desk (modules/home-manager/desk): its
# monitors and panels.
{
  custom.desk = {
    enable = true;

    # The built-in panel is on only while neither external is (KVM switched
    # away, dock unplugged); its workspaces are then all ten.
    internalOutput = "eDP-1";

    # Externals by description: connector numbers depend on port and boot
    # order.
    monitors = [
      # cm stays sRGB (also the default) here and in the catch-all because the
      # display controller refuses BT2020 modes, so wide colour must never be
      # picked.
      # WAIT-FOR closed: aurora-silicon/linux#3570
      {
        output = "eDP-1";
        mode = "preferred";
        position = "auto";
        scale = 1;
        extra.cm = "srgb";
        wallpaper = ../../../../assets/wallpapers/left.png;
      }
      {
        output = "desc:ASUSTek COMPUTER INC ROG PG278QR #ASO0f7HLJ+Pd";
        mode = "2560x1440@144";
        position = "0x0";
        scale = 1;
        workspaces = [
          1
          2
          3
          4
          5
        ];
        description = "ASUSTek COMPUTER INC ROG PG278QR #ASO0f7HLJ+Pd";
        wallpaper = ../../../../assets/wallpapers/left.png;
      }
      {
        output = "desc:Dell Inc. DELL U2719D 7CGY223";
        mode = "2560x1440@60";
        position = "2560x0";
        scale = 1;
        workspaces = [
          6
          7
          8
          9
          10
        ];
        description = "Dell Inc. DELL U2719D 7CGY223";
        wallpaper = ../../../../assets/wallpapers/right.png;
      }
      {
        output = "";
        mode = "preferred";
        position = "auto";
        scale = 1;
        extra.cm = "srgb";
      }
    ];

    panels = {
      audio = true;
      calendar = true;
      weather = true;
    };
  };
}
