# The two monitors on the desk, which its KVM switch moves between
# BrightFalls and NightSprings-NixOS: each one's part of a custom.desk.monitors
# entry (modules/home-manager/desk) that does not depend on the host. A host
# adds `output` (its connector, or `desc:` plus the description) and `kvm`.
{
  asus = {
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
    wallpaper = ../assets/wallpapers/left.png;
  };
  dell = {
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
    wallpaper = ../assets/wallpapers/right.png;
  };
}
