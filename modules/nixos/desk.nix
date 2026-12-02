# The system half of the desk (modules/home-manager/desk): the Hyprland
# session (UWSM), which greetd starts, and what its desktop shell needs from
# the system.
{ modulesFor, ... }:
{
  flake.modules.nixos.desk =
    {
      config,
      options,
      lib,
      pkgs,
      ...
    }:
    let
      repo = toString ../..;
      # The repo files that define an option, relative to the repo root.
      setIn =
        option:
        lib.concatStringsSep ", " (
          map (lib.removePrefix "${repo}/") (
            lib.filter (lib.hasPrefix "${repo}/") (map toString option.files)
          )
        );
      net = config.networking;
      wolInterfaces = lib.attrNames (lib.filterAttrs (_: i: i.wakeOnLan.enable) net.interfaces);
      # The unit that turns the Wi-Fi radio off at boot (hosts/BrightFalls/networking.nix).
      wifiOffUnit = "wifi-radio-off-at-boot";

      # The network panel's "Set in Nix" rows
      # (modules/home-manager/desk/user/quickshell/Network.qml). A row is present
      # only while its setting has the value it states.
      lockedRows =
        lib.optional config.services.tailscale.enable {
          id = "tailscale";
          label = "Tailscale enabled";
          file = setIn options.services.tailscale.enable;
        }
        ++ lib.optional (!net.enableIPv6) {
          id = "ipv6";
          label = "IPv6 off";
          file = setIn options.networking.enableIPv6;
        }
        ++ lib.optional (wolInterfaces != [ ]) {
          id = "wol";
          label = "Wake-on-LAN on ${lib.concatStringsSep ", " wolInterfaces}";
          file = setIn options.networking.interfaces;
        }
        ++ lib.optional (net.hostName != "") {
          id = "hostname";
          label = "Hostname ${net.hostName}";
          file = setIn options.networking.hostName;
        }
        ++ lib.optional net.firewall.enable {
          id = "firewall";
          label = "Firewall on";
          file = setIn options.networking.firewall.enable;
        }
        ++ lib.optional (config.systemd.services.${wifiOffUnit}.enable or false) {
          id = "wifi-boot";
          label = "Wi-Fi off at every boot";
          file = definedIn options.systemd.services (v: v ? ${wifiOffUnit});
        };

      pw = config.services.pipewire;
      # Repo files whose definition of `option` satisfies `pred`, for options
      # such as extraConfig that several files add to. A module imported as a
      # directory is reported as the directory.
      definedIn =
        option: pred:
        let
          file =
            d: toString d.file + lib.optionalString (lib.pathIsDirectory (toString d.file)) "/default.nix";
        in
        lib.concatStringsSep ", " (
          map (d: lib.removePrefix "${repo}/" (file d)) (
            lib.filter (
              d: lib.hasPrefix "${repo}/" (toString d.file) && lib.isAttrs d.value && pred d.value
            ) option.definitionsWithLocations
          )
        );
      dropIns = lib.filter lib.isAttrs (lib.attrValues pw.extraConfig.pipewire);
      # A context property from the pipewire.conf drop-ins, or null.
      pwProperty =
        key: lib.findFirst (v: v != null) null (map (c: c."context.properties".${key} or null) dropIns);
      pwFile =
        key:
        definedIn options.services.pipewire.extraConfig.pipewire (
          v: lib.any (c: lib.isAttrs c && c ? "context.properties".${key}) (lib.attrValues v)
        );
      alsaRules = lib.concatMap (c: c."monitor.alsa.rules" or [ ]) (
        lib.filter lib.isAttrs (lib.attrValues pw.wireplumber.extraConfig)
      );
      # A WirePlumber node.name match: "~" starts a regex.
      matchesName =
        name: pattern:
        if lib.hasPrefix "~" pattern then
          builtins.match (lib.removePrefix "~" pattern) name != null
        else
          pattern == name;
      matchesNode = name: r: lib.any (m: m ? "node.name" && matchesName name m."node.name") r.matches;
      # The update-props WirePlumber gives the node called `name`.
      propsFor =
        name:
        lib.foldl' (acc: r: acc // (r.actions."update-props" or { })) { } (
          lib.filter (matchesNode name) alsaRules
        );
      # Files whose rules set `key` on the node called `name`.
      wpFile =
        name: key:
        definedIn options.services.pipewire.wireplumber.extraConfig (
          v:
          lib.any (
            c:
            lib.isAttrs c
            && lib.any (r: matchesNode name r && r.actions."update-props" or { } ? ${key}) (
              c."monitor.alsa.rules" or [ ]
            )
          ) (lib.attrValues v)
        );
      # 44100 -> "44.1", 96000 -> "96".
      khz =
        rate:
        let
          tenths = rate / 100 - rate / 1000 * 10;
        in
        toString (rate / 1000) + lib.optionalString (tenths != 0) ".${toString tenths}";
      rates =
        let
          allowed = pwProperty "default.clock.allowed-rates";
        in
        if allowed == null then [ ] else lib.sort lib.lessThan allowed;
      minQuantum = pwProperty "default.clock.min-quantum";
      quality = pwProperty "resample.quality";
      cfg = config.custom.desk;
      # The rules that apply to the named output and input, {} when unnamed.
      dacProps = if cfg.audio.output == null then { } else propsFor cfg.audio.output.node;
      micProps = if cfg.audio.input == null then { } else propsFor cfg.audio.input.node;

      # The audio panel's "Set in Nix" rows
      # (modules/home-manager/desk/user/quickshell/Audio.qml), on the same terms
      # as the network panel's.
      audioRows =
        # With no default.clock.rate the graph takes the first stream's rate.
        lib.optional (lib.length rates > 1 && pwProperty "default.clock.rate" == null) {
          id = "rates";
          label = "Rates ${khz (lib.head rates)} to ${khz (lib.last rates)} kHz, following the program";
          file = pwFile "default.clock.allowed-rates";
        }
        ++ lib.optional (lib.hasPrefix "S24" (dacProps."audio.format" or "")) {
          id = "format";
          label = "${cfg.audio.output.label} opened as 24 bit";
          file = wpFile cfg.audio.output.node "audio.format";
        }
        # resample.quality in pipewire.conf reaches the daemon's own nodes, not
        # the streams of clients, which resample with their client.conf's.
        ++ lib.optional (minQuantum != null) {
          id = "buffer";
          label =
            "Buffer ${toString minQuantum} frames"
            + lib.optionalString (quality != null) " · daemon resampler quality ${toString quality}";
          file = pwFile "default.clock.min-quantum";
        }
        # ALSA inputs get 2000 plus their profile's priority (2009 and 2109 here).
        ++ lib.optional ((micProps."priority.session" or 0) >= 3000) {
          id = "input";
          label = "${cfg.audio.input.label} ranked first among inputs";
          file = wpFile cfg.audio.input.node "priority.session";
        };

      # The system panel's Nix-set values
      # (modules/home-manager/desk/user/quickshell/System.qml), on the same terms.
      # `khz` is the cap the panel compares with the chip's maximum.
      cpuMax = config.powerManagement.cpufreq.max;
      systemRows =
        lib.optional (cpuMax != null) {
          id = "cpu-max";
          label = "CPU clock limit";
          khz = cpuMax;
          file = setIn options.powerManagement.cpufreq.max;
        }
        # Only the daemon is declared; its fan curve lives in /etc/lact/config.yaml,
        # written by LACT itself.
        ++ lib.optional config.services.lact.enable {
          id = "lact";
          label = "LACT daemon enabled";
          file = setIn options.services.lact.enable;
        };

      # The Bluetooth panel's "Set in Nix" rows
      # (modules/home-manager/desk/user/quickshell/BluetoothPanel.qml).
      bluetoothRows =
        lib.optional (config.hardware.bluetooth.enable && config.hardware.bluetooth.powerOnBoot)
          {
            id = "power";
            label = "Bluetooth on at boot";
            file = setIn options.hardware.bluetooth.powerOnBoot;
          };
    in
    {
      imports = modulesFor "nixos" [ "desk-audio" ];

      options.custom.desk =
        let
          device =
            kind:
            lib.mkOption {
              type = lib.types.nullOr (
                lib.types.submodule {
                  options = {
                    node = lib.mkOption {
                      type = lib.types.str;
                      description = "The ALSA ${kind}'s PipeWire node name, as WirePlumber's rules match it.";
                    };
                    label = lib.mkOption {
                      type = lib.types.str;
                      description = "Its name in the audio panel's \"Set in Nix\" rows.";
                    };
                  };
                }
              );
              default = null;
              description = "The ${kind} whose WirePlumber rules the audio panel reports; null for none.";
            };
        in
        {
          enable = lib.mkEnableOption "the desk's system half: Hyprland under UWSM, greetd, and the services its shell uses";
          user = lib.mkOption {
            type = lib.types.str;
            description = "The desk's user: greetd logs them in at the first login of a boot, and their Home Manager configuration gets the generated locked.json files.";
          };
          audio.output = device "output";
          audio.input = device "input";
        };

      # The Hyprland block comes first: the order of custom.fonts.extraPackages
      # (fira-sans, then adwaita-fonts) is part of the font derivations, so
      # swapping the blocks rebuilds them.
      config = lib.mkIf config.custom.desk.enable (
        lib.mkMerge [
          # Every NixOS host imports this module, and mkIf still names the options
          # it guards, so on a host without the Home Manager NixOS module (the
          # installer ISO) the definition must not exist at all.
          (lib.optionalAttrs (options ? home-manager) {
            home-manager.users.${cfg.user}.xdg.dataFile = {
              "desk/network/locked.json".text = builtins.toJSON lockedRows;
              "desk/audio/locked.json".text = builtins.toJSON audioRows;
              "desk/system/locked.json".text = builtins.toJSON systemRows;
              "desk/bluetooth/locked.json".text = builtins.toJSON bluetoothRows;
            };
          })
          {
            programs.hyprland = {
              enable = true;
              withUWSM = true;
              # Everything here assumes the UWSM session, so a session chooser must not
              # offer the plain hyprland.desktop. It stays installed, with NoDisplay, not
              # Hidden or removed: hyprland-uwsm.desktop execs `uwsm start …
              # hyprland.desktop`, which looks the entry up under
              # $XDG_DATA_DIRS/wayland-sessions and rejects Hidden entries.
              # A symlinkJoin, not overrideAttrs, so Hyprland is not rebuilt from source.
              # makeOverridable because the module's package apply calls .override.
              package = lib.makeOverridable (
                args:
                let
                  hyprland = pkgs.hyprland.override args;
                in
                pkgs.symlinkJoin {
                  inherit (hyprland)
                    name
                    version
                    passthru
                    ;
                  # The join has only `out`, so the man output goes in it rather than in
                  # outputsToInstall.
                  meta = removeAttrs hyprland.meta [ "outputsToInstall" ];
                  paths = [
                    hyprland
                    hyprland.man
                  ];
                  postBuild = ''
                    entry=$out/share/wayland-sessions/hyprland.desktop
                    rm "$entry"
                    sed '/^\[Desktop Entry\]$/a NoDisplay=true' \
                      ${hyprland}/share/wayland-sessions/hyprland.desktop > "$entry"
                  '';
                }
              ) { };
            };

            # font_ui in the desktop palette (modules/home-manager/desk/user/desk/theme.json).
            custom.fonts.extraPackages = [ pkgs.fira-sans ];

            # The lock screen's password check
            # (modules/home-manager/desk/user/quickshell/lock.qml): the user's
            # password through pam_unix, with no delay or lockout beyond pam_unix's
            # own.
            security.pam.services.desk-lock.enableGnomeKeyring = true;
          }
          {
            # Hyprland on VT 1. The first login of each boot needs no password (the
            # whole system is encrypted). After a logout, tuigreet asks for the password.
            services.greetd = {
              enable = true;
              useTextGreeter = true;
              settings =
                let
                  # The Exec line of hyprland-uwsm.desktop.
                  session = "${lib.getExe config.programs.uwsm.package} start -e -D Hyprland hyprland.desktop";
                in
                {
                  initial_session = {
                    inherit (cfg) user;
                    command = session;
                  };
                  default_session.command = "${lib.getExe pkgs.tuigreet} --time --remember --cmd '${session}'";
                };
            };

            programs.dconf.enable = true;

            # The secret service and the SSH agent (SSH_AUTH_SOCK is
            # $XDG_RUNTIME_DIR/gcr/ssh, set by the agent's socket unit).
            services.gnome.gnome-keyring.enable = true;
            services.gnome.gcr-ssh-agent.enable = true;
            programs.seahorse.enable = true;
            # Trash, mounts and network locations in Nautilus and the GTK file chooser.
            services.gvfs.enable = true;
            services.udisks2.enable = true;
            # TLS for GIO, which gvfs network locations use.
            services.gnome.glib-networking.enable = true;
            services.upower.enable = true;
            # Nautilus's Space preview.
            services.gnome.sushi.enable = true;

            # Hyprland has no file chooser or settings portal; gtk provides them.
            xdg.portal.config.hyprland = {
              default = [
                "hyprland"
                "gtk"
              ];
              "org.freedesktop.impl.portal.Secret" = [ "gnome-keyring" ];
            };

            # Adwaita Sans and Mono, the GTK interface fonts.
            custom.fonts.extraPackages = [ pkgs.adwaita-fonts ];

            environment.systemPackages = with pkgs; [
              nautilus
              loupe
              papers
              file-roller
              htop
              dua
              adwaita-icon-theme
              # Nautilus thumbnails: images, and audio and video.
              glycin-thumbnailer
              gst-thumbnailers
            ];
          }
          (
            let
              hub = config.home-manager.users.${cfg.user}.custom.desk.kvm.hub;
            in
            lib.mkIf (hub != null) {
              # The KVM switch's USB hub (custom.desk.kvm.hub, Home Manager side) as
              # a device unit, which wants the desk user's desk-kvm@ instance for it
              # in every user manager: by port, vendor and product, so the hubs
              # behind it (other ports) never match. Not on remove: the device unit
              # goes by itself. On every other event, change included: a device
              # loses the tag on an event no rule tags.
              services.udev.extraRules = ''
                ACTION!="remove", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", KERNEL=="${hub.port}", ATTR{idVendor}=="${hub.vendor}", ATTR{idProduct}=="${hub.product}", TAG+="systemd", ENV{SYSTEMD_USER_WANTS}+="desk-kvm@.service"
              '';
            }
          )
          (
            let
              reprobe = pkgs.writeShellApplication {
                name = "desk-typec-reprobe";
                runtimeInputs = with pkgs; [
                  coreutils
                  findutils
                  hyprland
                  jq
                  util-linux
                ];
                text = builtins.readFile ../home-manager/desk/desk-typec-reprobe.sh;
              };
              hub = config.home-manager.users.${cfg.user}.custom.desk.kvm.hub;
              # Nothing is rebound while the KVM switch is away: its hub not at
              # its port, or the desk user's desk-kvm-away file there.
              environment = lib.optionalAttrs (hub != null) {
                DESK_TYPEC_HUB = "${hub.vendor}:${hub.product} ${hub.port}";
                DESK_TYPEC_USER = cfg.user;
              };
            in
            # The held hot-plug recovery (custom.desk.kvm.typecReprobe, Home Manager
            # side; README.md, "Held hot-plug"). desk-typec-reprobe.service is one
            # pass, which the desk user may start and nothing else: desk-kvm starts
            # it. desk-typec-watch runs a pass every 5 s, and also rebinds a port
            # whose connector stays connected with no CRTC or no EDID while
            # desk-kvm and Hyprland want it lit; without a mapping from
            # controllers to connectors (DRM not up yet at boot) it exits 1 and is
            # tried again a minute later.
            # Until drm/apple reconnects a Type-C sink dropped after the relink
            # window while its port still has HPD high (no upstream issue or PR yet):
            # WAIT-FOR manual: none (checked 2026-11-30)
            lib.mkIf config.home-manager.users.${cfg.user}.custom.desk.kvm.typecReprobe {
              assertions = [
                {
                  assertion = hub != null;
                  message = "custom.desk.kvm.typecReprobe needs custom.desk.kvm.hub: it does nothing while the KVM switch is away.";
                }
              ];
              systemd.services.desk-typec-reprobe = {
                description = "Rebind a Type-C controller whose port holds hot-plug for a disconnected display";
                inherit environment;
                serviceConfig = {
                  Type = "oneshot";
                  ExecStart = lib.getExe reprobe;
                };
              };
              systemd.services.desk-typec-watch = {
                description = "Check every 5 s for a Type-C port holding hot-plug for a dark display";
                wantedBy = [ "multi-user.target" ];
                inherit environment;
                serviceConfig = {
                  ExecStart = "${lib.getExe reprobe} watch";
                  Restart = "on-failure";
                  RestartSec = 60;
                };
              };
              # Exactly `systemctl start desk-typec-reprobe.service`, for the desk
              # user: no other verb, no other unit, and the unit takes no arguments.
              security.polkit.extraConfig = ''
                polkit.addRule(function (action, subject) {
                  if (action.id == "org.freedesktop.systemd1.manage-units" &&
                      action.lookup("unit") == "desk-typec-reprobe.service" &&
                      action.lookup("verb") == "start" &&
                      subject.user == "${cfg.user}") {
                    return polkit.Result.YES;
                  }
                });
              '';
            }
          )
        ]
      );
    };
}
