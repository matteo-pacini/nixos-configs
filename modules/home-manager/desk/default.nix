# The user side of the Hyprland session (UWSM): the desktop's config files,
# its helpers, the Quickshell service and the wallpapers.
{
  config,
  options,
  osConfig,
  lib,
  pkgs,
  ...
}:
let
  # Run by activation only, not put on PATH.
  deskReload = pkgs.writeShellApplication {
    name = "desk-reload";
    runtimeInputs = with pkgs; [
      coreutils
      quickshell
    ];
    text = builtins.readFile ./desk-reload.sh;
  };

  # Run by the KVM switch's user units, not put on PATH (README.md, "KVM
  # switch").
  deskKvm = pkgs.writeShellApplication {
    name = "desk-kvm";
    runtimeInputs = with pkgs; [
      coreutils
      hyprland
      systemd
    ];
    text = builtins.readFile ./desk-kvm.sh;
  };

  # Recovery from a text console when the lock screen dies (README.md, "Lock
  # screen").
  deskUnlock = pkgs.writeShellApplication {
    name = "desk-unlock";
    runtimeInputs = with pkgs; [
      hyprland
      procps
      systemd
    ];
    text = builtins.readFile ./desk-unlock.sh;
  };

  # The Tailscale panel's mesh hosts (README.md, "Tailscale: status and mesh
  # hosts"): every host in
  # lib/ssh-mesh.nix with a Tailscale name.
  mesh = import ../../../lib/ssh-mesh.nix;
  kinds = import ../../../lib/host-kinds.nix;
  tailscaleHosts = lib.mapAttrsToList (name: host: {
    label = name;
    dns = host.tailscale;
    alias = host.principal;
    sshd = host ? port;
    inherit (kinds.${name}) device;
  }) (lib.filterAttrs (_: host: host ? tailscale) mesh.hosts);

  cfg = config.custom.desk;

  # The replay buffer (README.md, "Recording"). The encoder settings in the
  # recording locked.json's last row are desk-replay.py's gsr_args().
  replay = pkgs.callPackage ./desk-replay.nix {
    xdg-desktop-portal-hyprland = osConfig.programs.hyprland.portalPackage;
  };
  replayKbps = 40000;
  # xdph reads only $XDG_CONFIG_HOME/hypr/xdph.conf, and ~/.config/hypr is
  # the shared user/hypr tree, so the portal service alone gets this as its
  # XDG_CONFIG_HOME (the drop-in below).
  xdphConfigHome = pkgs.writeTextDir "hypr/xdph.conf" ''
    screencopy {
        custom_picker_binary = ${lib.getExe replay.desk-share-picker}
    }
  '';
  repo = toString ../../..;
  # The repo files that define an option, relative to the repo root. A
  # module imported as a directory is reported as the directory.
  setIn =
    option:
    lib.concatStringsSep ", " (
      map (f: lib.removePrefix "${repo}/" f + lib.optionalString (lib.pathIsDirectory f) "/default.nix") (
        lib.filter (lib.hasPrefix "${repo}/") (map toString option.files)
      )
    );
  recordingRows =
    let
      o = options.custom.desk.recording;
    in
    [
      {
        label = "Replay length ${toString cfg.recording.replaySeconds} s";
        file = setIn o.replaySeconds;
      }
      {
        label = "Clips in ${cfg.recording.directory}";
        file = setIn o.directory;
      }
      {
        label = "HEVC, ${toString (replayKbps / 1000)} Mb/s CBR, mkv, 60 fps, two audio tracks (output and microphone), buffer in RAM";
        file = "modules/home-manager/desk/default.nix";
      }
    ];

  # Lua literals for the generated host.lua. Strings go through toJSON, whose
  # escapes for quotes, backslashes, tabs and newlines Lua reads the same;
  # other control characters it writes as \uXXXX, which Lua does not.
  luaValue =
    v:
    if lib.isBool v then
      lib.boolToString v
    else if lib.isInt v then
      toString v
    else if lib.isFloat v then
      lib.strings.floatToString v
    else
      builtins.toJSON v;
  luaFields = fields: lib.concatStringsSep ", " (map (f: "${f.name} = ${luaValue f.value}") fields);
  # Keys in a fixed order (output, mode, position, scale, disabled), then the
  # extra ones sorted.
  monitorRule =
    m:
    let
      fields = [
        {
          name = "output";
          value = m.output;
        }
      ]
      ++
        lib.concatMap
          (
            k:
            lib.optional (m.${k} != null) {
              name = k;
              value = m.${k};
            }
          )
          [
            "mode"
            "position"
            "scale"
          ]
      ++ lib.optional m.disabled {
        name = "disabled";
        value = true;
      }
      ++ lib.mapAttrsToList lib.nameValuePair m.extra;
    in
    "hl.monitor({ ${luaFields fields} })";
  # The first workspace of each monitor is its default.
  workspaceRules =
    m:
    lib.imap0 (
      i: ws:
      "hl.workspace_rule({ ${
        luaFields [
          {
            name = "workspace";
            value = toString ws;
          }
          {
            name = "monitor";
            value = m.output;
          }
          {
            name = "default";
            value = i == 0;
          }
        ]
      } })"
    ) m.workspaces;
  indent =
    text:
    lib.concatMapStrings (l: if l == "" then "\n" else "        ${l}\n") (
      lib.splitString "\n" (lib.removeSuffix "\n" text)
    );
  hostLua = ''
    -- This host's part of the Hyprland config, generated by Home Manager from
    -- custom.desk (modules/home-manager/desk/default.nix in nixos-configs).
    -- Read by monitors.lua, bindings.lua, rules.lua and rescue.lua.
    return {
        panels = { ${luaFields (lib.mapAttrsToList lib.nameValuePair cfg.panels)} },
        gaming = ${luaValue cfg.gaming},
        powerKeyMenu = ${luaValue cfg.powerKeyMenu},
    ${
      lib.optionalString (cfg.internalOutput != null) "    internal = ${luaValue cfg.internalOutput},\n"
    }${lib.optionalString (cfg.lidSwitch != null) "    lid = ${luaValue cfg.lidSwitch},\n"}${
      lib.optionalString (cfg.lidLock != null) "    lidLock = ${luaValue cfg.lidLock},\n"
    }${
      lib.optionalString (cfg.kvm.hub != null)
        "    kvm = { ${lib.concatMapStringsSep ", " luaValue kvmOutputs} },\n"
    }${
      lib.optionalString (cfg.backlight != null) "    backlight = ${luaValue cfg.backlight},\n"
    }${lib.optionalString cfg.power.enable "    power = true,\n"}${lib.optionalString cfg.screenshotKeys "    screenshotKeys = true,\n"}${lib.optionalString cfg.naturalScroll "    naturalScroll = true,\n"}${lib.optionalString cfg.maicord "    maicord = true,\n"}    monitors = function()
    ${
      lib.concatMapStrings (l: "        ${l}\n") (
        map monitorRule cfg.monitors ++ lib.concatMap workspaceRules cfg.monitors
      )
    }    end,
        rescue = function(rescue)
    ${indent cfg.rescueBindings}    end,
    }
  '';

  # The shell's part (user/quickshell/Host.qml reads it).
  hostJson = {
    inherit (cfg) panels;
    workspaceMonitors = lib.listToAttrs (
      map (m: lib.nameValuePair m.output m.workspaces) (lib.filter (m: m.workspaces != [ ]) cfg.monitors)
    );
    weatherConfig = if cfg.panels.weather then secretPath cfg.secrets.weather else null;
    inherit (cfg) system;
  }
  // lib.optionalAttrs (cfg.internalOutput != null) { inherit (cfg) internalOutput; }
  // lib.optionalAttrs (cfg.backlight != null) { inherit (cfg) backlight; }
  // lib.optionalAttrs (cfg.lidLock != null) { lidLock = true; }
  // lib.optionalAttrs cfg.panels.recording { recording = { inherit (cfg.recording) directory; }; }
  // lib.optionalAttrs cfg.power.enable {
    power = {
      inherit (cfg.power) low critical efficientRefresh;
    }
    // lib.optionalAttrs cfg.power.sysfsCapacity { sysfsCapacity = true; }
    // lib.optionalAttrs (cfg.power.presets != allPresets) { inherit (cfg.power) presets; };
  };

  allPresets = [
    "power-saver"
    "balanced"
    "performance"
  ];

  secretPath = name: osConfig.age.secrets.${name}.path;

  # The monitors behind the KVM switch, by their rule's output.
  kvmOutputs = map (m: m.output) (lib.filter (m: m.kvm) cfg.monitors);
  kvmArgs = "${cfg.kvm.hub.vendor}:${cfg.kvm.hub.product} ${cfg.kvm.hub.port}";
  # desk-kvm starts this system unit (modules/nixos/desk.nix) at a switch back
  # and at the session's start.
  kvmReprobe = lib.optionalAttrs cfg.kvm.typecReprobe {
    Environment = "DESK_KVM_REPROBE=desk-typec-reprobe.service";
  };

  # Wallpapers by description where one is given: connector numbers are
  # shared between GPUs and follow probe order. hyprpaper compares `desc:` as
  # a prefix of the wl_output description ("make model serial") with the
  # trailing "(port)" removed. "##" is hyprlang's escape for a literal "#",
  # which otherwise starts a comment.
  hyprpaperConf = pkgs.writeText "hyprpaper.conf" (
    ''
      splash = false
      ipc = false
    ''
    + lib.concatMapStrings (m: ''

      wallpaper {
          monitor = ${
            if m.description != null then
              "desc:${lib.replaceStrings [ "#" ] [ "##" ] m.description}"
            else
              m.output
          }
          path = ${m.wallpaper}
          fit_mode = cover
      }
    '') (lib.filter (m: m.wallpaper != null) cfg.monitors)
  );

  monitorType = lib.types.submodule {
    options = {
      output = lib.mkOption {
        type = lib.types.str;
        description = "Hyprland's monitor match: a connector name (`DP-1`), `desc:<description>`, or `\"\"` for every monitor no other rule names.";
      };
      mode = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "2560x1440@144";
      };
      position = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "0x0";
      };
      scale = lib.mkOption {
        type = lib.types.nullOr lib.types.number;
        default = null;
      };
      disabled = lib.mkOption {
        type = lib.types.bool;
        default = false;
      };
      extra = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.oneOf [
            lib.types.str
            lib.types.int
            lib.types.bool
            lib.types.float
          ]
        );
        default = { };
        example = {
          cm = "srgb";
        };
        description = "More keys of the `hl.monitor` rule.";
      };
      workspaces = lib.mkOption {
        type = lib.types.listOf lib.types.int;
        default = [ ];
        description = "Workspaces bound to this monitor, the first one its default; also the bar's workspaces for it, which it finds by connector name.";
      };
      description = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "The monitor's description (make, model and serial) as Wayland gives it; hyprpaper matches the wallpaper by it when set, else by `output`.";
      };
      kvm = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "The monitor comes through the KVM switch of `custom.desk.kvm.hub`: Hyprland turns it off while that hub is gone.";
      };
      wallpaper = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
      };
    };
  };
  secretOption =
    default:
    lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      inherit default;
      description = "An agenix secret's name in the system's `age.secrets`; its path is read only while the panel that needs it is on.";
    };

  # The system panel's description (README.md, "System panel").
  sensorSource = lib.types.submodule {
    options = {
      hwmon = lib.mkOption {
        type = lib.types.str;
        description = "The hwmon device's `name`; of several, the first by device path.";
      };
      input = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "temp1";
        description = "The channel by its file name: `<input>_input` is read.";
      };
      label = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "The channel whose `_label` file is exactly this.";
      };
      labelPrefix = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Every channel whose `_label` starts with this; the highest reading is shown.";
      };
    };
  };
  temperatureType = lib.types.submodule {
    options = {
      id = lib.mkOption {
        type = lib.types.str;
        description = "The name `bar`, `hover` and the CPU, cluster and GPU entries refer to it by.";
      };
      label = lib.mkOption {
        type = lib.types.str;
        description = "Its row's label in the hover list.";
      };
      source = lib.mkOption { type = sensorSource; };
      warm = lib.mkOption {
        type = lib.types.number;
        description = "°C from which it shows orange. The host's choice: say in its definition where the figure comes from.";
      };
      hot = lib.mkOption {
        type = lib.types.number;
        description = "°C from which it shows red.";
      };
    };
  };
  # Row names in `bar` and `hover` that are not a temperature's id.
  systemNamedRows = {
    bar = [ "egpu-junction" ];
    hover = [
      "cores"
      "egpu"
      "igpu"
      "modules"
      "nvme"
    ];
  };
  systemSources = s: map (t: t.source) s.temperatures ++ s.fans ++ map (p: p.source) s.power;
in
{
  imports = [
    ./calendar.nix
    ./desktop.nix
  ];

  options.custom.desk = {
    enable = lib.mkEnableOption "the desk: the Hyprland session's config and its Quickshell desktop shell";

    monitors = lib.mkOption {
      type = lib.types.listOf monitorType;
      default = [
        {
          output = "";
          mode = "preferred";
          position = "auto";
          scale = 1;
        }
      ];
      description = "Hyprland's monitor rules, in order, with each monitor's workspaces and wallpaper. Include a catch-all (`output = \"\"`) rule.";
    };

    panels = lib.genAttrs [ "audio" "calendar" "office" "recording" "system" "weather" ] (
      name: lib.mkEnableOption "the ${name} panel, its bar item, its binds and the helpers it runs"
    );

    internalOutput = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "eDP-1";
      description = "The built-in panel's connector: Hyprland turns it on while no other monitor is on and off while one is, live as monitors come and go. Its entry in `monitors` gives its mode; the bar shows every workspace on it. null: no built-in panel.";
    };

    lidSwitch = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "Lid Switch";
      description = "The lid's switch, by its name in `hyprctl devices` (`switches`): while the lid is closed Hyprland keeps `internalOutput` off, even with no other monitor on. Its state comes from logind's `LidClosed` when the config runs, then from the switch's events. null: the lid is not read.";
    };

    lidLock = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/sys/class/power_supply/macsmc-ac/online";
      description = "The AC supply's sysfs `online` file: the machine is on battery while it does not read `1` (missing or unreadable included). On battery, closing the lid starts the lock screen, and so does unplugging the AC while the lid is closed. Needs `lidSwitch` and `power.enable`. null: the lid never locks.";
    };

    backlight = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "apple-panel-bl";
      description = "The built-in panel's backlight, its device name under /sys/class/backlight: the display brightness keys set it through brightnessctl, and the OSD shows its level when it changes. The user needs write access to it, or a logind session brightnessctl can reach. null: no brightness keys and no brightness OSD.";
    };

    kvm.hub = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            vendor = lib.mkOption {
              type = lib.types.str;
              example = "05e3";
              description = "The hub's USB vendor id, as sysfs `idVendor` reads.";
            };
            product = lib.mkOption {
              type = lib.types.str;
              example = "0610";
              description = "The hub's USB product id, as sysfs `idProduct` reads.";
            };
            port = lib.mkOption {
              type = lib.types.str;
              example = "5-1";
              description = "The hub's USB device name (its port path), which tells it from the same hub model elsewhere, behind it included.";
            };
          };
        }
      );
      default = null;
      description = "The USB hub of the KVM switch the `kvm` monitors come through. Its leaving turns them off in Hyprland, so the built-in panel can take over even while the switch keeps their hot-plug signal up; its return turns them on, and once more any left dark (README.md, \"KVM switch\"). The system side adds the udev rule. null: none of this.";
    };

    kvm.typecReprobe = lib.mkEnableOption "the held hot-plug recovery for Apple silicon's Type-C ports (README.md, \"Held hot-plug\"): a root helper rebinds a Type-C port controller (tipd) whose port has DP and hot-plug high while its DRM connector is disconnected, from a 5 s check and from desk-kvm's switch back and session start, or, from the 5 s check only, connected with no CRTC or no EDID for 15 s while desk-kvm and an answering Hyprland want it lit; never while the KVM switch is away (`kvm.hub` gone, or desk-kvm-away there), so it needs `kvm.hub`. The system side adds the units and the polkit rule";

    power = {
      enable = lib.mkEnableOption "the power panel (Super+P) and the bar's battery item, through the `desk-power` helper (UPower and power-profiles over D-Bus)";
      low = lib.mkOption {
        type = lib.types.ints.between 0 100;
        default = 20;
        description = "Battery percent at or under which the battery shows low while on battery; UPower's warning level also counts.";
      };
      critical = lib.mkOption {
        type = lib.types.ints.between 0 100;
        default = 10;
        description = "Battery percent at or under which the battery shows critical while on battery; UPower's warning level also counts.";
      };
      efficientRefresh = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
        example = 60;
        description = "Refresh rate in Hz the helper gives `internalOutput` while the power-saver profile runs on battery; null leaves the rate alone.";
      };
      presets = lib.mkOption {
        type = lib.types.listOf (lib.types.enum allPresets);
        default = allPresets;
        example = [
          "power-saver"
          "balanced"
        ];
        description = "The power-profiles profiles the panel offers as presets (Efficient, Balanced, Performance), of those the service offers; shown and keyed 1, 2, 3 in that order whatever this list's order. An active profile not in the list shows as the nearest one, without changing it.";
      };
      sysfsCapacity = lib.mkEnableOption "showing the battery driver's `capacity` in /sys/class/power_supply instead of UPower's Percentage, for a driver whose figure is the one its charge limit acts on (macsmc-battery: UPower computes MacBooks' percent from energy, which can read 79 while the battery is held at 80)";
    };

    recording = {
      replaySeconds = lib.mkOption {
        type = lib.types.ints.between 2 86400;
        default = 120;
        description = "How many seconds the replay buffer holds (gpu-screen-recorder's `-r`), with `panels.recording`.";
      };
      directory = lib.mkOption {
        type = lib.types.strMatching "/[^[:space:]%\\\\\"']+";
        default = "${config.home.homeDirectory}/Videos/Recordings";
        defaultText = lib.literalExpression ''"''${config.home.homeDirectory}/Videos/Recordings"'';
        description = "Where saved replays go (gpu-screen-recorder's `-o`), and the folder the recording panel's O opens, with `panels.recording`: an absolute path with no spaces, `%`, `\\`, `\"` or `'`, as it is written into a tmpfiles.d line. Created when missing, owned by the desk user with mode 0755, by Home Manager's user tmpfiles under the home directory and by the system's (`modules/nixos/desk.nix`) elsewhere; an existing folder keeps its owner and mode.";
      };
    };

    gaming = lib.mkEnableOption "the Steam bind, the games window rule, and Game mode (animations and blur off) while Feral GameMode has a session, through the `desk-gamemode` user service (README.md, \"Game mode\")";
    powerKeyMenu = lib.mkEnableOption "the session menu on the power key (logind must ignore a short press)";
    screenshotKeys = lib.mkEnableOption "Super+Ctrl+3 to 6 as the screenshot binds, beside the Print keys, for a keyboard without Print";
    naturalScroll = lib.mkEnableOption "natural (macOS-style) scrolling on touchpads: the content follows the fingers. Mice keep the traditional direction";
    maicord = lib.mkEnableOption "Super+Ctrl+M and Super+Ctrl+D, maicord's own mute and deafen, through its tray menu (desk-maicord); for a host whose user runs maicord. Does not install maicord";

    rescueBindings = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Lua run at the end of rescue.lua with its `rescue(group, keys, description, dispatcher, opts)` helper: this host's binds that must survive an error in bindings.lua.";
    };

    drmDevices = lib.mkOption {
      type = lib.types.nullOr (lib.types.listOf lib.types.str);
      default = null;
      description = "Aquamarine's `AQ_DRM_DEVICES`, the cards Hyprland drives in order; null leaves it unset.";
    };

    secrets = {
      officeMqtt = secretOption null;
      weather = secretOption "shared/weather";
      caldavUrl = secretOption "shared/caldav-url";
      caldavUser = secretOption "shared/caldav-user";
      caldavPassword = secretOption "shared/caldav-password";
    };

    fleet.repo = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default =
        let
          remotes = osConfig.services.comin.remotes or [ ];
        in
        if (osConfig.services.comin.enable or false) && remotes != [ ] then
          lib.removeSuffix ".git" (lib.removePrefix "https://github.com/" (lib.head remotes).url)
        else
          null;
      defaultText = lib.literalMD "the first comin remote's GitHub `owner/name`, when comin is on";
      description = "The GitHub repository whose pipeline the fleet panel shows.";
    };

    system = {
      machine = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.enum [
            "um890-deg1"
            "mbp16-m1max"
          ]
        );
        default = null;
        description = "The machine drawn at the top of the system panel. A key with no drawing, or null, draws none.";
      };
      cpu = {
        temperature = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "The `temperatures` id shown in the CPU section's title.";
        };
        clusters = lib.mkOption {
          type = lib.types.listOf (
            lib.types.submodule {
              options = {
                name = lib.mkOption { type = lib.types.str; };
                cpus = lib.mkOption { type = lib.types.listOf lib.types.int; };
                policy = lib.mkOption {
                  type = lib.types.int;
                  description = "Its cpufreq policy number (`/sys/devices/system/cpu/cpufreq/policy<n>`).";
                };
                temperature = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                  description = "The `temperatures` id shown on its row.";
                };
                kind = lib.mkOption {
                  type = lib.types.nullOr (
                    lib.types.enum [
                      "efficiency"
                      "performance"
                    ]
                  );
                  default = null;
                  description = "Its core type. Once any cluster has one, the CPU section groups its thread bars by cluster, draws efficiency cores in cyan and adds a legend; with none, one flat row.";
                };
              };
            }
          );
          default = [ ];
          description = "CPU clusters, each with its own clock, limit and governor read from its policy. Empty: one average clock over every CPU, the limit and policy of cpu0.";
        };
      };
      gpus = lib.mkOption {
        type = lib.types.listOf (
          lib.types.submodule {
            options = {
              kind = lib.mkOption {
                type = lib.types.enum [
                  "amdgpu-dgpu"
                  "amdgpu-apu"
                  "aurora"
                ];
                description = "Its reader and section: an amdgpu card (the eGPU section) or APU (the iGPU section), found under the amdgpu driver; the Apple GPU on Aurora's driver, read from `path`.";
              };
              name = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Its name in the section title, where the hardware does not give one (aurora).";
              };
              cores = lib.mkOption {
                type = lib.types.nullOr lib.types.int;
                default = null;
              };
              path = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Its sysfs device directory (aurora).";
              };
              temperature = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "The `temperatures` id shown in its section title (aurora).";
              };
            };
          }
        );
        default = [ ];
        description = "The GPUs, in section order; one of each kind at most.";
      };
      temperatures = lib.mkOption {
        type = lib.types.listOf temperatureType;
        default = [ ];
        description = "Temperatures read from hwmon channels.";
      };
      bar = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "The bar item's temperatures, read every 5 s while the panel is closed: `temperatures` ids, or `egpu-junction`.";
      };
      hover = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "The hover list's rows in order: `temperatures` ids, or `cores` (the APU's hottest core), `egpu`, `igpu`, `modules` (the memory modules), `nvme`.";
      };
      memory = {
        unified = lib.mkEnableOption "memory shared with the GPU, said in the Memory section";
        moduleSensor = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "spd5118";
          description = "The memory modules' hwmon name; null reads none.";
        };
      };
      storage = {
        hwmon = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "nvme";
          description = "The drive's hwmon name (its `temp1`), read every 10 s at most; NVMe temperature reads are admin commands to the drive.";
        };
        block = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "nvme0n1";
          description = "The block device for read and write rates and size; null: the first one under the drive's hwmon device.";
        };
        mounts = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "/" ];
          description = "Mount points whose free space shows (df).";
        };
      };
      fans = lib.mkOption {
        type = lib.types.listOf sensorSource;
        default = [ ];
        description = "Fan channels (`fan<n>`), in rpm.";
      };
      power = lib.mkOption {
        type = lib.types.listOf (
          lib.types.submodule {
            options = {
              label = lib.mkOption { type = lib.types.str; };
              source = lib.mkOption { type = sensorSource; };
            };
          }
        );
        default = [ ];
        description = "Power channels (`power<n>`, µW), each a row in the CPU section.";
      };
      ac = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "macsmc-ac";
        description = "The mains power supply's name in /sys/class/power_supply, for the machine drawing.";
      };
      lid = lib.mkEnableOption "reading UPower's LidIsClosed while the panel is open, for the machine drawing";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.fleet.repo != null;
        message = "custom.desk.fleet.repo: set it, or turn comin on with a remote.";
      }
      {
        assertion = cfg.panels.office -> cfg.secrets.officeMqtt != null;
        message = "custom.desk.panels.office needs custom.desk.secrets.officeMqtt.";
      }
      {
        assertion =
          cfg.internalOutput != null
          -> lib.any (m: m.output == cfg.internalOutput && !m.disabled) cfg.monitors;
        message = "custom.desk.internalOutput needs an entry in custom.desk.monitors with that output, not disabled.";
      }
      {
        assertion = cfg.lidSwitch != null -> cfg.internalOutput != null;
        message = "custom.desk.lidSwitch needs custom.desk.internalOutput.";
      }
      {
        assertion = cfg.lidLock != null -> cfg.lidSwitch != null;
        message = "custom.desk.lidLock needs custom.desk.lidSwitch.";
      }
      {
        assertion = cfg.lidLock != null -> cfg.power.enable;
        message = "custom.desk.lidLock needs custom.desk.power.enable.";
      }
      {
        assertion = (cfg.kvm.hub != null) == (kvmOutputs != [ ]);
        message = "custom.desk.kvm.hub and a monitor with `kvm = true` go together.";
      }
      {
        assertion = cfg.panels.recording -> osConfig.programs.gpu-screen-recorder.enable;
        message = "custom.desk.panels.recording needs programs.gpu-screen-recorder.enable on the system: KMS capture needs its gsr-kms-server wrapper.";
      }
      {
        assertion = cfg.power.efficientRefresh != null -> cfg.internalOutput != null;
        message = "custom.desk.power.efficientRefresh needs custom.desk.internalOutput.";
      }
    ]
    ++ (
      let
        s = cfg.system;
        ids = map (t: t.id) s.temperatures;
        refs =
          lib.optional (s.cpu.temperature != null) s.cpu.temperature
          ++ lib.filter (x: x != null) (
            map (c: c.temperature) s.cpu.clusters ++ map (g: g.temperature) s.gpus
          );
        kinds = map (g: g.kind) s.gpus;
      in
      [
        {
          assertion = lib.all (r: lib.elem r ids) refs;
          message = "custom.desk.system: a cpu, cluster or GPU temperature names no id in temperatures.";
        }
        {
          assertion =
            lib.all (r: lib.elem r (ids ++ systemNamedRows.bar)) s.bar
            && lib.all (r: lib.elem r (ids ++ systemNamedRows.hover)) s.hover;
          message = "custom.desk.system: bar and hover take temperatures ids or their named rows.";
        }
        {
          assertion = lib.length kinds == lib.length (lib.unique kinds);
          message = "custom.desk.system.gpus: one GPU of each kind at most.";
        }
        {
          assertion = lib.all (g: g.kind != "aurora" || g.path != null) s.gpus;
          message = "custom.desk.system.gpus: an aurora GPU needs its path.";
        }
        {
          assertion = lib.all (
            src:
            lib.length (
              lib.filter (x: x != null) [
                src.input
                src.label
                src.labelPrefix
              ]
            ) == 1
          ) (systemSources s);
          message = "custom.desk.system: each source sets exactly one of input, label and labelPrefix.";
        }
      ]
    );

    # The two layers of the desktop's config; see README.md. defaults/ is
    # linked file by file under ~/.local/share/desk; each directory of user/ is
    # one read-only link under ~/.config.
    xdg.dataFile."desk" = {
      source = ./defaults;
      recursive = true;
    };
    # Per-host values for the static trees (README.md, "Per-host data"). A
    # change reloads the shell, as one to quickshell/ does; Hyprland takes
    # host.lua at its next reload.
    xdg.dataFile."desk/host.json" = {
      text = builtins.toJSON hostJson;
      onChange = "deskReloadShell=1";
    };
    xdg.dataFile."desk/hypr/host.lua".text = hostLua;
    xdg.dataFile."desk/tailscale/hosts.json".text = builtins.toJSON { hosts = tailscaleHosts; };
    # The weather panel's radar map draws this outline (README.md, "Weather
    # panel").
    xdg.dataFile."desk/weather/coast.json".source = pkgs.callPackage ./weather-coast.nix { };
    # The shell's token panel and bar item read the file this writes.
    custom.herdr.workbench.claudeLimitsFile.enable = true;
    # A change to quickshell/ or desk/ (the palette the shell reads) sets the
    # flag, and the shell is asked for one reload after every link is in place:
    # Quickshell does not notice a retargeted link. No Hyprland reload: it would
    # end game mode and single-monitor's rule, and a switch can come from comin
    # mid-game. onChange runs in onFilesChange, in the same shell as the entry
    # below.
    xdg.configFile."quickshell" = {
      source = ./user/quickshell;
      onChange = "deskReloadShell=1";
    };
    xdg.configFile."hypr".source = ./user/hypr;
    xdg.configFile."desk" = {
      source = ./user/desk;
      onChange = "deskReloadShell=1";
    };
    home.activation.deskReloadShell = lib.hm.dag.entryAfter [ "onFilesChange" ] ''
      if [[ -v deskReloadShell ]]; then
        run ${lib.getExe deskReload} ${config.xdg.configHome}/quickshell || true
      fi
    '';

    # Sourced by UWSM only when it starts Hyprland. The cursor variables are
    # here because UWSM sources only /etc/profile and ~/.profile, and neither
    # loads Home Manager's session variables.
    xdg.configFile."uwsm/env-hyprland".text =
      lib.optionalString (cfg.drmDevices != null) ''
        export AQ_DRM_DEVICES=${lib.concatStringsSep ":" cfg.drmDevices}
      ''
      + ''
        export XCURSOR_THEME=${config.home.pointerCursor.name}
        export XCURSOR_SIZE=${toString config.home.pointerCursor.size}
      '';

    # Commands the binds in user/hypr/bindings.lua and the shell's panels run,
    # with desk-unlock.
    home.packages =
      with pkgs;
      [
        deskUnlock
        grim
        slurp
        satty
        wl-clipboard
        playerctl
        quickshell
        # The network panel's speed-test providers (quickshell/network/SpeedTest.qml).
        cfspeedtest
        ookla-speedtest
        # gdbus: the shell's notifications from Bluetooth, the audio panel and
        # reminders, and the lock screen's watch for sleep (quickshell/Lockscreen.qml).
        glib.bin
      ]
      ++ lib.optionals cfg.panels.audio [
        (callPackage ../../nixos/desk-audio/audio-output-cycle.nix { })
        # The audio panel's N; does nothing on a host without the noise filter.
        (callPackage ./desk-noise-filter.nix { })
      ]
      ++ [ (callPackage ./bt-agent.nix { }) ]
      ++ lib.optional cfg.power.enable (callPackage ./desk-power.nix { })
      ++ lib.optional (cfg.backlight != null) brightnessctl
      ++ lib.optional cfg.maicord (callPackage ./desk-maicord.nix { })
      ++ lib.optional cfg.panels.office (
        callPackage ./desk-mqtt.nix { configFile = secretPath cfg.secrets.officeMqtt; }
      )
      ++ [
        (callPackage ./desk-fleet.nix {
          self = config.custom.host.name;
          inherit (cfg.fleet) repo;
        })
        (callPackage ./desk-tokens.nix { })
      ]
      ++ lib.optional cfg.panels.weather (
        callPackage ./desk-weather.nix { configFile = secretPath cfg.secrets.weather; }
      )
      ++ lib.optional cfg.panels.recording replay.desk-replay;

    # The desktop shell, from user/quickshell/ (installed at
    # ~/.config/quickshell, the default config `qs` runs and `qs ipc` talks to).
    # It reloads after a switch that changes that tree (deskReloadShell above)
    # and on `qs ipc call shell reload`, never on its own. It is also the
    # notification daemon, with no D-Bus activation file for that name: a
    # notification sent before the shell is up is lost.
    systemd.user.services.quickshell = {
      Unit = {
        Description = "Quickshell desktop shell";
        PartOf = [ "graphical-session.target" ];
        After = [ "graphical-session.target" ];
      };
      Service = {
        ExecStart = lib.getExe' pkgs.quickshell "qs";
        Restart = "on-failure";
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };

    # Game mode follows Feral GameMode (README.md, "Game mode"): this writes
    # $XDG_RUNTIME_DIR/desk/gamemode.json, which hypr/gamemode.lua and the
    # bar read.
    systemd.user.services.desk-gamemode = lib.mkIf cfg.gaming {
      Unit = {
        Description = "Game mode, following Feral GameMode";
        PartOf = [ "graphical-session.target" ];
        After = [ "graphical-session.target" ];
      };
      Service = {
        ExecStart = "${
          lib.getExe (pkgs.callPackage ./desk-gamemode.nix { })
        } --hyprctl ${lib.getExe' pkgs.hyprland "hyprctl"}";
        Restart = "on-failure";
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };

    # The replay buffer's daemon (README.md, "Recording"): gpu-screen-recorder
    # is its child. KillMode=mixed: the daemon stops gsr itself on SIGTERM.
    systemd.user.services.desk-replay = lib.mkIf cfg.panels.recording {
      Unit = {
        Description = "Replay buffer (GPU Screen Recorder) for the desk";
        PartOf = [ "graphical-session.target" ];
        After = [ "graphical-session.target" ];
      };
      Service = {
        ExecStart = lib.escapeShellArgs [
          (lib.getExe replay.desk-replay)
          "daemon"
          "--seconds"
          (toString cfg.recording.replaySeconds)
          "--directory"
          cfg.recording.directory
          "--kbps"
          (toString replayKbps)
        ];
        KillMode = "mixed";
        Restart = "on-failure";
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };
    # The replays' folder when it is the home directory or under it; elsewhere
    # the system creates it (modules/nixos/desk.nix, the same test negated).
    # ":" applies the mode only to a folder tmpfiles creates.
    systemd.user.tmpfiles.rules = lib.mkIf (
      cfg.panels.recording
      && (
        cfg.recording.directory == config.home.homeDirectory
        || lib.hasPrefix "${config.home.homeDirectory}/" cfg.recording.directory
      )
    ) [ "d ${cfg.recording.directory} :0755 - - -" ];
    # A drop-in, not systemd.user.services: that would write a whole unit over
    # the portal package's own. %E is the user's own config home, which
    # desk-share-picker gives back to xdph's dialog.
    xdg.configFile."systemd/user/xdg-desktop-portal-hyprland.service.d/desk-share-picker.conf" =
      lib.mkIf cfg.panels.recording
        {
          text = ''
            [Service]
            Environment=XDG_CONFIG_HOME=${xdphConfigHome}
            Environment=DESK_SHARE_PICKER_CONFIG_HOME=%E
          '';
          onChange = "deskRestartXdph=1";
        };
    # xdph reads its environment only when it starts, and sd-switch restarts
    # only units whose unit file is in ~/.config/systemd/user, never a unit
    # that has only a drop-in there. xdph.conf is in the store path the
    # drop-in names, so a change to either changes the drop-in. try-restart
    # leaves an xdph that is not running alone.
    home.activation.deskRestartXdph = lib.mkIf cfg.panels.recording (
      lib.hm.dag.entryAfter [ "onFilesChange" "reloadSystemd" ] ''
        if [[ -v deskRestartXdph ]]; then
          run env XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" \
            ${config.systemd.user.systemctlPath} --user daemon-reload || true
          run env XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" \
            ${config.systemd.user.systemctlPath} --user try-restart xdg-desktop-portal-hyprland.service || true
        fi
      ''
    );
    xdg.dataFile."desk/recording/locked.json" = lib.mkIf cfg.panels.recording {
      text = builtins.toJSON recordingRows;
    };

    # The KVM switch (README.md, "KVM switch"). The system's udev rule makes
    # the hub a device unit in every user manager and wants an instance of
    # desk-kvm@ named after its sysfs path; BindsTo stops it when the hub
    # goes, which runs ExecStop. A device's Wants act only when it appears,
    # never when it goes, so the stop is the only hook on removal. Type=exec
    # with RemainAfterExit: the unit is active while `back` still waits, so
    # a hub gone in that time still runs ExecStop.
    systemd.user.services."desk-kvm@" = lib.mkIf (cfg.kvm.hub != null) {
      Unit = {
        Description = "Monitors behind the KVM switch, while its hub %I is here";
        BindsTo = [ "%i.device" ];
        After = [ "%i.device" ];
      };
      Service = {
        Type = "exec";
        RemainAfterExit = true;
        ExecStart = "-${lib.getExe deskKvm} back ${kvmArgs}";
        ExecStop = "${lib.getExe deskKvm} away ${kvmArgs}";
      }
      // kvmReprobe;
    };
    # The hub is already here when a session starts, or gone: no event, and a
    # hub here before the user manager starts gets no desk-kvm@ from udev
    # (desk-kvm.sh). With the hub, this restarts the hub's desk-kvm@.
    systemd.user.services.desk-kvm-start = lib.mkIf (cfg.kvm.hub != null) {
      Unit = {
        Description = "Monitors behind the KVM switch, at the session's start";
        PartOf = [ "graphical-session.target" ];
        After = [ "graphical-session.target" ];
      };
      Service = {
        Type = "oneshot";
        ExecStart = "${lib.getExe deskKvm} start ${kvmArgs}";
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };

    # Wallpapers (README.md, "Wallpaper"). The config goes by store path rather
    # than through `settings`, so ~/.config/hypr is only the linked user/hypr;
    # a new picture changes ExecStart, which restarts the unit on a switch.
    services.hyprpaper.enable = true;
    systemd.user.services.hyprpaper.Service.ExecStart =
      lib.mkForce "${lib.getExe pkgs.hyprpaper} -c ${hyprpaperConf}";
  };
}
