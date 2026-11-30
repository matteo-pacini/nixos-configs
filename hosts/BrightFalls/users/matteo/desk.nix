# BrightFalls' part of the desk (modules/home-manager/desk): its monitors,
# panels, the hardware the system panel reads and the binds only this machine
# has.
{
  custom.desk = {
    enable = true;

    # Connector names are the kernel's (/sys/class/drm). Five workspaces per
    # display; while a monitor is off (game mode turns DP-2 off) its
    # workspaces move to, and are created on, the remaining one, and when it
    # comes back Hyprland moves every bound workspace back to its monitor.
    # Wallpapers by description: connector numbers are shared between the two
    # GPUs and follow probe order.
    monitors = [
      # No vrr: the PG278QR has a G-Sync module and no adaptive sync, so
      # Hyprland reports it as not VRR-capable on this AMD GPU.
      {
        output = "DP-1";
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
        output = "DP-2";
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
      # Capture card.
      {
        output = "HDMI-A-1";
        disabled = true;
      }
      {
        output = "";
        mode = "preferred";
        position = "auto";
        scale = 1;
      }
    ];

    panels = {
      audio = true;
      calendar = true;
      office = true;
      system = true;
      weather = true;
    };
    secrets.officeMqtt = "brightfalls/office-mqtt";

    # The UM890 Pro (Ryzen APU) with the RX 6800 XT in the DEG1 dock.
    system = {
      machine = "um890-deg1";
      cpu.temperature = "cpu";
      gpus = [
        { kind = "amdgpu-dgpu"; }
        { kind = "amdgpu-apu"; }
      ];
      # Tctl reports no limit; 75 and 92 °C are the panel's fixed values
      # since it was written, with no source recorded.
      temperatures = [
        {
          id = "cpu";
          label = "CPU";
          source = {
            hwmon = "k10temp";
            input = "temp1";
          };
          warm = 75;
          hot = 92;
        }
      ];
      bar = [
        "cpu"
        "egpu-junction"
      ];
      hover = [
        "cpu"
        "cores"
        "egpu"
        "igpu"
        "modules"
        "nvme"
      ];
      memory.moduleSensor = "spd5118";
      storage = {
        hwmon = "nvme";
        mounts = [
          "/"
          "/home"
          "/mnt/games"
        ];
      };
    };

    gaming = true;
    # logind ignores a short press (hosts/BrightFalls/desktop-hyprland.nix).
    powerKeyMenu = true;

    # DP-1 and DP-2 back as declared if single-monitor left DP-2 off
    # (hosts/BrightFalls/display-layout.sh). Works while locked too, since the
    # lock may be on a monitor nobody can see.
    rescueBindings = ''
      rescue("Session", "SUPER + SHIFT + D", "Restore monitors", hl.dsp.exec_cmd("display-layout restore"),
          { locked = true })
    '';

    # The udev links in hosts/BrightFalls/desktop-hyprland.nix, because card
    # numbers change between boots.
    drmDevices = [
      "/dev/dri/dgpu"
      "/dev/dri/igpu"
    ];
  };
}
