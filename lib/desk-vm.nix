# desk-vm: the desk (Hyprland session and Quickshell shell) of a desk host in
# a headless x86_64 VM, on fake data, and its launcher. How to use it:
# modules/home-manager/desk/README.md, "desk-vm".
#
# A VM is a NixOS test (runNixOSTest) whose one node imports only the
# desk's modules (modules/nixos/desk.nix, fonts.nix and modules/home-manager)
# and is given the host's own custom.desk values, read from its evaluated
# nixosConfigurations entry. Nothing else of the host comes along: no
# hardware, services, secrets or host keys. The guest has no NIC; every
# helper that would reach outside is replaced on the shell's PATH by a fake
# (modules/home-manager/desk/vm/fakes.py) replaying a fixture chosen at run
# time. Monitors become virtio-gpu heads drawn by Mesa's llvmpipe.
#
# The real hosts are not touched: nothing here is imported by mkHost, and the
# hosts' configurations are only read.
{ inputs, self }:
let
  pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  inherit (pkgs) lib;
  vmDir = ../modules/home-manager/desk/vm;

  # The fakes, laid out as fakes.py expects (vm/fixtures beside tests/), and
  # one link per name in bin/.
  fakes = pkgs.runCommand "desk-vm-fakes" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    root=$out/share/desk-vm
    mkdir -p $root/vm $out/bin
    install -m 755 ${vmDir}/fakes.py $root/vm/fakes.py
    cp -r ${vmDir}/fixtures $root/vm/fixtures
    ln -s ${../modules/home-manager/desk/tests} $root/tests
    patchShebangs $root/vm/fakes.py
    for n in $(python3 $root/vm/fakes.py --names); do
      ln -s $root/vm/fakes.py $out/bin/$n
    done
  '';

  # The panels named in vm/fixtures/index, in order.
  indexPanels = lib.unique (
    lib.concatMap (
      line:
      let
        words = lib.filter (w: w != "") (lib.splitString " " (lib.head (lib.splitString "#" line)));
      in
      lib.optional (lib.length words >= 2) (lib.head words)
    ) (lib.splitString "\n" (builtins.readFile (vmDir + "/fixtures/index")))
  );

  /**
    A desk VM for one desk host, as a NixOS test: build its `.driver` (or
    `.driverInteractive`, whose QEMU can open a window) and run it through
    the launcher, which sets the environment vm/driver.py reads.

    - name: the VM's name in the launcher and in screenshot file names.
    - host: a nixosConfigurations attribute with the desk enabled.
    - outputs: the host's monitor rules, by `output`, that become heads
      Virtual-1, Virtual-2, ... in this order; null: every enabled rule but
      the catch-all.
    - headSize: every head's preferred mode, WxH (virtio-gpu has one for all
      heads); null: the first head's mode.
    - fixtures: panel -> fixture name written before boot, under the
      launcher's own choices; unset panels take the index's default.

    passthru.deskVM: heads (the guest's connector names), panels (the
    fixture panels this host runs) and host.
  */
  mkDeskVM =
    {
      name,
      host,
      outputs ? null,
      headSize ? null,
      fixtures ? { },
    }:
    let
      hostCfg = self.nixosConfigurations.${host}.config;
      user = hostCfg.custom.desk.user;
      uid = 1000;
      data = hostCfg.home-manager.users.${user}.custom.desk;

      isHead = m: m.output != "" && !m.disabled;
      heads =
        if outputs == null then
          lib.filter isHead data.monitors
        else
          map (
            o: lib.findFirst (m: m.output == o) (throw "desk-vm: no monitor ${o} on ${host}") data.monitors
          ) outputs;
      virtual = i: "Virtual-${toString (i + 1)}";
      headNames = lib.imap0 (i: _: virtual i) heads;
      renames = lib.listToAttrs (lib.imap0 (i: m: lib.nameValuePair m.output (virtual i)) heads);
      size = m: lib.head (lib.splitString "@" m.mode);
      firstSize =
        if headSize != null then
          headSize
        else if
          heads != [ ]
          && !(lib.elem (lib.head heads).mode [
            null
            "preferred"
          ])
        then
          size (lib.head heads)
        else
          "1920x1080";
      wh = lib.splitString "x" firstSize;

      # Head rules keep position, scale, workspaces, wallpaper and extra keys
      # (transform, cm). The mode loses its refresh rate (QEMU offers 60 and
      # 75 Hz) and the description goes, so that rules and the wallpaper
      # match by connector. Rules for monitors that are not heads are
      # dropped, except the catch-all.
      monitors =
        lib.imap0 (
          i: m:
          m
          // {
            output = virtual i;
            mode =
              if
                lib.elem m.mode [
                  null
                  "preferred"
                ]
              then
                m.mode
              else
                size m;
            description = null;
            kvm = false;
          }
        ) heads
        ++ lib.filter (m: m.output == "") data.monitors;

      # The host's desk values, minus what names its hardware: DRM devices
      # and the KVM switch's hub.
      deskData = {
        inherit monitors;
        inherit (data)
          panels
          system
          power
          gaming
          powerKeyMenu
          screenshotKeys
          naturalScroll
          maicord
          rescueBindings
          lidSwitch
          lidLock
          backlight
          secrets
          ;
        fleet.repo = data.fleet.repo;
        recording.directory = data.recording.directory;
        internalOutput =
          if data.internalOutput == null then null else renames.${data.internalOutput} or null;
        drmDevices = null;
        kvm.hub = null;
        kvm.typecReprobe = false;
      };

      panelOn = {
        weather = data.panels.weather;
        office = data.panels.office;
        calendar = data.panels.calendar;
        recording = data.panels.recording;
        power = data.power.enable;
      };
      panels = lib.filter (p: panelOn.${p} or true) indexPanels;

      # agenix is not imported: a stub `age.secrets.<n>.path` for each secret
      # the desk names, each a store file of invented content.
      secretNames = lib.filter (n: n != null) (lib.attrValues data.secrets);
      fakeSecret =
        n:
        pkgs.writeText "desk-vm-secret" (
          if lib.hasInfix "caldav-url" n then
            "https://dav.example.org/remote.php/dav/\n"
          else
            "desk-vm-fake\n"
        );
      ageStub = {
        options.age.secrets = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule {
              freeformType = lib.types.attrs;
              options.path = lib.mkOption { type = lib.types.str; };
            }
          );
          default = { };
        };
        config.age.secrets = lib.genAttrs secretNames (n: {
          path = "${fakeSecret n}";
        });
      };

      identity = {
        imports = [ ./host.nix ];
        custom.host = {
          name = host;
          inherit user;
          system = "x86_64-linux";
        };
      };

      # Before the shell starts: the fakes' control/ is the run's, and the
      # place fixtures' files are written. The audio fixture's microphones go
      # into the guest's PipeWire; a failure there must not stop the shell.
      shellPre = pkgs.writeShellScript "desk-vm-shell-pre" ''
        set -eu
        export DESK_VM_STATE=$HOME/.local/state/desk-vm
        mkdir -p "$DESK_VM_STATE"
        ln -sfn /run/desk-vm/control "$DESK_VM_STATE/control"
        ${lib.concatMapStrings (p: "${fakes}/bin/desk-vm-place ${p}\n") (
          lib.intersectLists [
            "calendar"
            "limits"
            "recording"
          ] panels
        )}
        ${lib.optionalString (lib.elem "audio" panels) "${fakes}/bin/desk-vm-place audio || true"}
      '';
    in
    pkgs.testers.runNixOSTest {
      name = "desk-vm-${name}";
      node.pkgsReadOnly = false;
      node.specialArgs = { inherit inputs; };
      # A served VM runs until `quit`; the launcher ends it on exit.
      globalTimeout = 12 * 3600;
      passthru.deskVM = {
        heads = headNames;
        inherit panels host;
      };
      nodes.machine =
        { lib, ... }:
        {
          imports = [
            identity
            ageStub
            ../modules/nixos/fonts.nix
            ../modules/nixos/desk.nix
            inputs.home-manager.nixosModules.home-manager
          ];
          nixpkgs.overlays = [ (import ../overlays/shared.nix { inherit inputs; }) ];
          nixpkgs.config.allowUnfreePredicate = p: lib.getName p == "ookla-speedtest";

          virtualisation = {
            vlans = lib.mkForce [ ];
            qemu.networkingOptions = lib.mkForce [ ];
            cores = 4;
            memorySize = 4096;
            qemu.options = [
              "-vga none"
              "-device virtio-gpu-pci,id=gpu0,max_outputs=${toString (lib.max 1 (lib.length heads))},xres=${lib.elemAt wh 0},yres=${lib.elemAt wh 1}"
            ];
            # The launcher's run directory: control/ (the chosen fixtures)
            # and sync/ (a checkout's shell). No cache: the fakes poll
            # control/ and must see each change.
            sharedDirectories.desk-vm = {
              source = ''"''${DESK_VM_SHARE:?desk-vm: start the VM with the desk-vm launcher}"'';
              target = "/run/desk-vm";
              cache = "never";
            };
          };
          networking.useDHCP = false;
          networking.hostName = lib.mkForce "deskvm";
          time.timeZone = hostCfg.time.timeZone;
          # Heads past the first are connected only once a QEMU display
          # enables them; force each on, at the head size.
          boot.kernelParams = map (h: "video=${h}:${lib.elemAt wh 0}x${lib.elemAt wh 1}e") headNames;

          users.users.${user} = {
            isNormalUser = true;
            inherit uid;
          };

          custom.desk.enable = true;
          # The audio panel's noise filter unit, as on the host; the audio
          # fixtures put it on their microphones through desk-noise-filter.
          custom.desk.audio.noiseFilter = hostCfg.custom.desk.audio.noiseFilter;
          # The audio fixtures' microphones are test tones (vm/fakes.py).
          services.pipewire.extraConfig.pipewire."90-desk-vm-testsrc"."context.spa-libs" = {
            audiotestsrc = "audiotestsrc/libspa-audiotestsrc";
          };
          custom.fonts.enable = true;
          # The recording panel's assertion; gsr itself never runs here.
          programs.gpu-screen-recorder.enable = data.panels.recording;
          home-manager = {
            useGlobalPkgs = true;
            useUserPackages = true;
            extraSpecialArgs = { inherit inputs; };
            # The desk module sets custom.herdr, which needs the rest of
            # modules/home-manager (and nvf through it).
            sharedModules = [
              identity
              inputs.nvf.homeModules.default
              ../modules/home-manager
            ];
            users.${user} = {
              home.stateVersion = "25.11";
              custom.desk = deskData;
              # There is no server; desk-vm-place writes the export instead.
              systemd.user.timers.calendar-sync.Install.WantedBy = lib.mkForce [ ];
              # No gsr in the guest; desk-vm-place writes the recorder's state instead.
              systemd.user.services.desk-replay = lib.mkIf data.panels.recording {
                Install.WantedBy = lib.mkForce [ ];
              };
              systemd.user.services.quickshell.Service = {
                Environment = [
                  "DESK_VM_STATE=%h/.local/state/desk-vm"
                  "PATH=${fakes}/bin:/run/wrappers/bin:/etc/profiles/per-user/${user}/bin:/run/current-system/sw/bin"
                ];
                ExecStartPre = [ "${shellPre}" ];
              };
            };
          };
        };
      testScript = ''
        VM = ${builtins.toJSON name}
        USER = ${builtins.toJSON user}
        UID = ${toString uid}
        HEADS = ${builtins.toJSON headNames}
        PANELS = ${builtins.toJSON panels}
        DEFAULTS = ${builtins.toJSON fixtures}
        FAKES = "${fakes}"
      ''
      + builtins.readFile (vmDir + "/driver.py");
    };

  vms = {
    brightfalls = mkDeskVM {
      name = "brightfalls";
      host = "BrightFalls";
    };
    nightsprings-nixos-laptop = mkDeskVM {
      name = "nightsprings-nixos-laptop";
      host = "NightSprings-NixOS";
      outputs = [ "eDP-1" ];
      headSize = "3456x2160";
    };
    nightsprings-nixos-docked = mkDeskVM {
      name = "nightsprings-nixos-docked";
      host = "NightSprings-NixOS";
      headSize = "2560x1440";
      fixtures.power = "05-limited";
    };
  };

  # The launcher names the drivers by their .drv path with the string context
  # dropped: with it, the launcher's build would build every VM (a drvPath's
  # context makes all of that derivation's outputs an input). Evaluating the
  # launcher writes those .drv files; it builds only the VM asked for, when
  # it starts.
  launcher = pkgs.writeShellApplication {
    name = "desk-vm";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      pkgs.git
      pkgs.procps
      pkgs.util-linux
    ];
    text = ''
      fakes=${fakes}
      declare -A driver driverInteractive panels
      ${lib.concatStrings (
        lib.mapAttrsToList (n: vm: ''
          driver[${n}]=${builtins.unsafeDiscardStringContext vm.driver.drvPath}
          driverInteractive[${n}]=${builtins.unsafeDiscardStringContext vm.driverInteractive.drvPath}
          panels[${n}]=${lib.escapeShellArg (toString vm.deskVM.panels)}
        '') vms
      )}
    ''
    + builtins.readFile (vmDir + "/desk-vm.sh");
  };
in
{
  inherit mkDeskVM vms launcher;
}
