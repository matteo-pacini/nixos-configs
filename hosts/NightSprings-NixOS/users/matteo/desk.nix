# NightSprings-NixOS' part of the desk (modules/home-manager/desk): its
# monitors, panels and the hardware the system panel reads.
{
  custom.desk = {
    enable = true;

    # The built-in panel is on only while neither external is (KVM switched
    # away, dock unplugged); its workspaces are then all ten.
    internalOutput = "eDP-1";
    # The lid keeps it off while closed, docked or not; Hyprland lists the
    # SMC's lid switch under this name.
    lidSwitch = "Apple SMC power/lid events";
    # On battery, a lid closed locks the session; AC is the SMC's charger.
    lidLock = "/sys/class/power_supply/macsmc-ac/online";
    # The DCP-driven panel backlight, F1 and F2 on the built-in keyboard.
    backlight = "apple-panel-bl";

    # Externals by description: connector numbers depend on port and boot
    # order.
    monitors = [
      # cm stays sRGB (also the default) here and in the catch-all because the
      # display controller refuses BT2020 modes, so wide colour must never be
      # picked.
      # WAIT-FOR closed: aurora-silicon/linux#3570
      {
        output = "eDP-1";
        # 3456x2160 at 120 Hz; scale 2 for the 254 dpi panel: 1728x1080
        # logical, an integer factor.
        mode = "preferred";
        position = "auto";
        scale = 2;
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
        kvm = true;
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
        kvm = true;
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

    # Both externals come through a KVM switch that does not always drop
    # their hot-plug signal when it switches away; its USB hub always goes.
    # The hubs behind it (other ports) are not it.
    # WAIT-FOR manual: none (checked 2026-11-30)
    kvm.hub = {
      vendor = "05e3";
      product = "0610";
      port = "5-1";
    };
    # With HPD held high the display firmware can drop a monitor while it is
    # switched away, and nothing connects it again until its Type-C controller
    # is rebound (README.md, "Held hot-plug").
    kvm.typecReprobe = true;

    # The battery item and the power panel; the built-in panel runs at 60 Hz
    # in Efficient on battery. The percent is the SMC's, as its charge limit
    # sees it.
    power = {
      enable = true;
      efficientRefresh = 60;
      sysfsCapacity = true;
      # Performance runs the same CPU settings as Balanced here (measured).
      presets = [
        "power-saver"
        "balanced"
      ];
    };

    # The MacBook keyboard and the ALT keyboard have no Print key.
    screenshotKeys = true;

    # Scroll on the trackpad as macOS does: the content follows the fingers.
    naturalScroll = true;

    panels = {
      audio = true;
      calendar = true;
      system = true;
      weather = true;
    };

    # The MacBook Pro 16 (M1 Max): sensors from the SMC's hwmon by label, the
    # GPU from Aurora's driver. Its drawing does not exist yet, so none shows.
    system =
      let
        smc = label: {
          hwmon = "macsmc_hwmon";
          inherit label;
        };
        smcAll = labelPrefix: {
          hwmon = "macsmc_hwmon";
          inherit labelPrefix;
        };
        # The SMC reports no limits (no _max or _crit), so these are chosen
        # here with no source: 85 °C well above the 61 °C the die read idle,
        # 100 °C for a die under heavy load. To be tuned once the machine has
        # been seen under sustained load.
        warm = 85;
        hot = 100;
      in
      {
        machine = "mbp16-m1max";
        cpu = {
          temperature = "soc";
          # cpufreq policies as read on the machine: E is cpu0-1, the two
          # P clusters cpu2-5 and cpu6-9.
          clusters = [
            {
              name = "E";
              cpus = [
                0
                1
              ];
              policy = 0;
              temperature = "e-cluster";
              kind = "efficiency";
            }
            {
              name = "P0";
              cpus = [
                2
                3
                4
                5
              ];
              policy = 2;
              temperature = "p0-cluster";
              kind = "performance";
            }
            {
              name = "P1";
              cpus = [
                6
                7
                8
                9
              ];
              policy = 6;
              temperature = "p1-cluster";
              kind = "performance";
            }
          ];
        };
        gpus = [
          {
            kind = "aurora";
            name = "Apple M1 Max";
            cores = 32;
            path = "/sys/devices/platform/soc/406400000.gpu";
            temperature = "gpu";
          }
        ];
        temperatures = [
          {
            id = "soc";
            label = "SoC";
            source = smc "SoC Die Temperature";
            inherit warm hot;
          }
          {
            id = "e-cluster";
            label = "E cluster";
            source = smcAll "E-cluster ";
            inherit warm hot;
          }
          {
            id = "p0-cluster";
            label = "P0 cluster";
            source = smcAll "P0-cluster ";
            inherit warm hot;
          }
          {
            id = "p1-cluster";
            label = "P1 cluster";
            source = smcAll "P1-cluster ";
            inherit warm hot;
          }
          {
            id = "gpu";
            label = "GPU";
            source = smcAll "GPU Tg";
            inherit warm hot;
          }
        ];
        bar = [ "soc" ];
        hover = [
          "soc"
          "e-cluster"
          "p0-cluster"
          "p1-cluster"
          "gpu"
          "nvme"
        ];
        memory.unified = true;
        storage = {
          hwmon = "nvme";
          # The NVMe controller is a platform device; its namespaces 2 and 3
          # are firmware's.
          block = "nvme0n1";
          mounts = [
            "/"
            "/home"
          ];
        };
        fans = [
          {
            hwmon = "macsmc_hwmon";
            input = "fan1";
          }
          {
            hwmon = "macsmc_hwmon";
            input = "fan2";
          }
        ];
        power = [
          {
            label = "system";
            source = smc "Total System Power";
          }
        ];
        ac = "macsmc-ac";
        lid = true;
      };
  };
}
