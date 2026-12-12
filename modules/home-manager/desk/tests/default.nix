# The desk's tests, as flake checks; each says below what it
# covers. One check: nix build .#checks.x86_64-linux.<name>
# All but hypr-config, through one attribute (what CI builds):
#   nix build -L .#checks.x86_64-linux.brightfalls-tests
# homes: every desk host's Home Manager configuration for its desk user, by
# host name; desk-config-links reads each, and the checks of the Hyprland
# config and the generated per-host files read BrightFalls' and
# NightSprings-NixOS'.
# systems: BrightFalls' NixOS system (nixosSystem's result), whose tmpfiles
# rules host-files reads, as is and with its replays folder under home.
# deskOptions: the custom.desk option declarations, which readme-options
# checks the README documents.
# deskVMs: the desk VMs (lib/desk-vm.nix), which desk-vm-eval evaluates.
{
  pkgs,
  homes,
  systems,
  deskOptions,
  deskVMs,
}:
let
  bf = homes.BrightFalls;
  # BrightFalls' generated host.lua (custom.desk), laid out by the checks
  # beside rescue.lua.
  bfHostLua = bf.xdg.dataFile."desk/hypr/host.lua".source;
  # NightSprings-NixOS' generated files, written again from their text: its
  # own copies are aarch64 derivations, which this system cannot build.
  ns = homes."NightSprings-NixOS";
  nsHostLua = pkgs.writeText "host.lua" ns.xdg.dataFile."desk/hypr/host.lua".text;
  nsHostJson = pkgs.writeText "host.json" ns.xdg.dataFile."desk/host.json".text;
  # The tmpfiles lines that name a configuration's replays folder, each
  # after "system " or "user ".
  recordingTmpfiles =
    name: config:
    let
      home = config.home-manager.users.matteo;
      naming = pkgs.lib.filter (pkgs.lib.hasInfix " ${home.custom.desk.recording.directory} ");
    in
    pkgs.writeText name (
      pkgs.lib.concatMapStrings (rule: "system ${rule}\n") (naming config.systemd.tmpfiles.rules)
      + pkgs.lib.concatMapStrings (rule: "user ${rule}\n") (naming home.systemd.user.tmpfiles.rules)
    );
  bfRecordingTmpfiles = recordingTmpfiles "tmpfiles.conf" systems.BrightFalls.config;
  # BrightFalls with its replays folder under the home directory: an
  # evaluation, nothing of it is built.
  bfHomeRecordingTmpfiles =
    recordingTmpfiles "tmpfiles-home.conf"
      (systems.BrightFalls.extendModules {
        modules = [
          (
            { lib, ... }:
            {
              home-manager.users.matteo.custom.desk.recording.directory =
                lib.mkForce "/home/matteo/Videos/Recordings";
            }
          )
        ];
      }).config;
  # A host.lua as the login screen gets it (modules/nixos/desk-greeter).
  greeterHostLua =
    hostLua:
    pkgs.writeText "greeter-host.lua" (
      import ../../../nixos/desk-greeter/host-lua.nix { inherit (pkgs) lib; } (builtins.readFile hostLua)
    );
  calendarExport = import ../calendar-export.nix { inherit pkgs; };
  # The work directory is only known at build time; substituted below.
  khalConfig = calendarExport.khalConfig {
    workDir = "@workDir@";
    timeZone = "Europe/London";
  };
  # desk-replay and desk-share-picker built against the fakes in
  # replay/fakes/ (their protocol is at the top of each), and coreutils'
  # own stdbuf. fake-gsr-info prints a file through C stdio, so a pipe
  # gets it only when its stdout is line-buffered (stdbuf -oL), as gsr's;
  # with a second argument it then hangs, as gsr waiting on the portal.
  replayFakes = pkgs.symlinkJoin {
    name = "desk-replay-fakes";
    paths =
      map (name: pkgs.writeShellScriptBin name (builtins.readFile (./replay/fakes + "/${name}"))) [
        "gpu-screen-recorder"
        "gsr-cli"
        "hyprctl"
        "pw-play"
        "busctl"
        "qs"
        "hyprland-share-picker"
      ]
      ++ [
        (pkgs.writeCBin "fake-gsr-info" ''
          #include <stdio.h>
          #include <unistd.h>
          int main(int argc, char **argv) {
            char line[512];
            FILE *f = fopen(argv[1], "r");
            if (!f)
              return 1;
            while (fgets(line, sizeof line, f))
              fputs(line, stdout);
            if (argc > 2)
              pause();
            return 0;
          }
        '')
      ];
  };
  replayTools = pkgs.callPackage ../desk-replay.nix {
    gpu-screen-recorder = replayFakes;
    hyprland = replayFakes;
    pipewire = replayFakes;
    systemd = replayFakes;
    quickshell = replayFakes;
    xdg-desktop-portal-hyprland = replayFakes;
  };
in
pkgs.lib.fix (self: {
  # Every check in this set but hypr-config (and itself). hypr-config is run
  # by hand before a change to the Hyprland config: Hyprland --verify-config
  # crashes (exit 139) on the full hyprland.lua on GitHub's runners, cause
  # not known.
  brightfalls-tests = pkgs.linkFarm "brightfalls-tests" (
    builtins.removeAttrs self [
      "brightfalls-tests"
      "hypr-config"
    ]
  );

  # Evaluation only: every desk VM's drivers evaluate, its node has no
  # network, and every secret it is given is a store file of invented
  # content. Builds nothing of the VMs (they need KVM).
  desk-vm-eval = pkgs.writeText "desk-vm-eval" (
    pkgs.lib.concatStrings (
      pkgs.lib.mapAttrsToList (
        name: vm:
        let
          node = vm.nodes.machine;
          secrets = pkgs.lib.attrValues node.age.secrets;
          check = what: ok: if ok then true else throw "desk-vm-eval: ${name}: ${what}";
        in
        assert check "QEMU networking options" (node.virtualisation.qemu.networkingOptions == [ ]);
        assert check "VLANs" (node.virtualisation.vlans == [ ]);
        assert check "an interface" (node.networking.interfaces == { });
        assert check "a secret outside the store" (
          pkgs.lib.all (s: pkgs.lib.hasPrefix builtins.storeDir s.path) secrets
        );
        builtins.unsafeDiscardStringContext ''
          ${name} ${vm.driver.drvPath}
          ${name} ${vm.driverInteractive.drvPath}
        ''
      ) deskVMs
    )
  );

  # The export of calendar/fixtures/ as of CALENDAR_NOW must equal
  # calendar/expected.jsonl. Regenerating it: README.md, "Calendar events".
  calendar-export =
    pkgs.runCommand "calendar-export-tests"
      {
        nativeBuildInputs = [ pkgs.diffutils ];
        LANG = "C.UTF-8";
        CALENDAR_NOW = "2026-11-15T10:00:00+00:00";
      }
      ''
        export HOME=$PWD
        substitute ${khalConfig} khal.conf --replace-fail @workDir@ "$PWD/work"
        ${pkgs.lib.getExe calendarExport.package} \
          ${./calendar/fixtures} "$PWD/work" khal.conf "$PWD/events.jsonl"
        diff -u ${./calendar/expected.jsonl} events.jsonl

        # A second run into the same work directory after the calendars
        # change (a calendar gone, a file gone, two files edited, one of
        # them rewritten by the GMT fix), against a run from scratch.
        cp -r --no-preserve=mode ${./calendar/fixtures} vdir
        run() { # vdir, work, output
          mkdir -p "$2"
          substitute ${khalConfig} "$2.conf" --replace-fail @workDir@ "$2"
          ${pkgs.lib.getExe calendarExport.package} "$1" "$2" "$2.conf" "$3"
        }
        run vdir "$PWD/inc" first.jsonl
        diff -u ${./calendar/expected.jsonl} first.jsonl
        rm -r vdir/fixE vdir/fixA/weekly.ics
        sed -i 's/^SUMMARY:FX crosses midnight/SUMMARY:FX renamed/' vdir/fixB/midnight.ics
        sed -i 's/^SUMMARY:.*/SUMMARY:FX renamed GMT/' vdir/fixD/gmt-summer.ics
        run vdir "$PWD/inc" again.jsonl
        run vdir "$PWD/scratch" scratch.jsonl
        grep -q '"title": "FX renamed"' scratch.jsonl
        grep -q '"title": "FX renamed GMT"' scratch.jsonl
        if grep -q 'fx-weekly\|fx-alarm-' again.jsonl; then
          echo "a removed file or calendar is still exported"
          exit 1
        fi
        diff -u scratch.jsonl again.jsonl

        # A copy made by an older format is rebuilt.
        echo 0 >inc/vdir/.format
        run vdir "$PWD/inc" rebuilt.jsonl
        diff -u scratch.jsonl rebuilt.jsonl

        # khal rescans a calendar only when its directory's mtime changes:
        # a run with nothing changed leaves it alone, and an edit to a file
        # that is already copied changes it.
        before=$(stat -c %y inc/vdir/fixB)
        run vdir "$PWD/inc" same.jsonl
        [ "$(stat -c %y inc/vdir/fixB)" = "$before" ]
        sed -i 's/^SUMMARY:FX renamed$/SUMMARY:FX renamed twice/' vdir/fixB/midnight.ics
        run vdir "$PWD/inc" edited.jsonl
        grep -q '"title": "FX renamed twice"' edited.jsonl

        # A file that is not UTF-8 and one that is not iCalendar are left
        # out, counted on stderr without their names; the rest of their
        # calendar is exported as without them.
        mkdir good bad
        cp -r --no-preserve=mode ${./calendar/fixtures}/fixE good/
        cp -r good/fixE bad/
        printf 'BEGIN:VCALENDAR\r\nSUMMARY:caf\351\r\nEND:VCALENDAR\r\n' >bad/fixE/latin1.ics
        printf 'BEGIN:VCALENDAR\nBEGIN:VEVENT\nBEGIN:VALARM\nno colon here\n' >bad/fixE/broken.ics
        run good "$PWD/good-work" good.jsonl
        run bad "$PWD/bad-work" bad.jsonl 2>bad.err || {
          cat bad.err
          exit 1
        }
        diff -u good.jsonl bad.jsonl
        grep -qx 'calendar-export: .ics files skipped (not UTF-8 or not iCalendar): 2' bad.err
        if grep -q 'latin1\|broken' bad.err; then
          echo "a skipped file is named on stderr"
          exit 1
        fi
        # A file already exported that turns unreadable drops out.
        grep -q '"uid": "fx-alarm-single"' bad.jsonl
        printf 'BEGIN:VCALENDAR\r\nSUMMARY:caf\351\r\nEND:VCALENDAR\r\n' >bad/fixE/single.ics
        run bad "$PWD/bad-work" bad2.jsonl 2>bad2.err
        grep -q 'skipped (not UTF-8 or not iCalendar): 3$' bad2.err
        if grep -q 'fx-alarm-single' bad2.jsonl; then
          echo "a file that turned unreadable is still exported"
          exit 1
        fi
        touch $out
      '';

  # The panel's query library (quickshell/calendar/queries.js) against
  # invented events in calendar/panel/; the dates it asserts are London's.
  calendar-panel =
    pkgs.runCommand "calendar-panel-tests"
      {
        nativeBuildInputs = [ pkgs.nodejs ];
        TZDIR = "${pkgs.tzdata}/share/zoneinfo";
      }
      ''
        # Set here: the builder's setup sets TZ=UTC over the derivation's own.
        export TZ=Europe/London
        node ${./calendar/panel}/test-calendar.js \
          ${../user/quickshell/calendar/queries.js}
        touch $out
      '';

  # The panel's libraries (quickshell/bluetooth/services.js, devices.js)
  # against invented devices and links.
  bluetooth-panel =
    pkgs.runCommand "bluetooth-panel-tests" { nativeBuildInputs = [ pkgs.nodejs ]; }
      ''
        node ${./bluetooth/test-bluetooth.js} ${../user/quickshell/bluetooth}
        touch $out
      '';

  # desk-bt-agent (the pairing agent) against private D-Bus daemons, with the
  # test playing BlueZ and PipeWire's telephony service.
  bluetooth-agent =
    pkgs.runCommand "bluetooth-agent-tests"
      {
        nativeBuildInputs = [ (pkgs.python3.withPackages (p: [ p.dbus-fast ])) ];
      }
      ''
        mkdir work
        python3 -I ${./bluetooth/test-bt-agent.py} \
          ${pkgs.lib.getExe (pkgs.callPackage ../bt-agent.nix { })} \
          ${pkgs.lib.getExe' pkgs.dbus "dbus-daemon"} "$PWD/work"
        touch $out
      '';

  # desk-power against a private D-Bus daemon, with the test playing UPower
  # and tuned-ppd, then a fake hyprctl and Hyprland event socket for the
  # refresh rate in Efficient (its restore's Lua run under Lua 5.5).
  power-helper =
    pkgs.runCommand "power-helper-tests"
      {
        nativeBuildInputs = [ (pkgs.python3.withPackages (p: [ p.dbus-fast ])) ];
      }
      ''
        mkdir work
        python3 -I ${./power-helper/test-desk-power.py} \
          ${pkgs.lib.getExe (pkgs.callPackage ../desk-power.nix { })} \
          ${pkgs.lib.getExe' pkgs.dbus "dbus-daemon"} ${pkgs.lib.getExe pkgs.lua5_5} "$PWD/work"
        touch $out
      '';

  # desk-gamemode (Game mode following Feral GameMode): its debounce and its
  # reading of the state file on their own, then the helper against a
  # private D-Bus daemon, with the test playing gamemoded and a fake hyprctl:
  # the file it writes and the calls it makes through a launch, a relaunch,
  # its own restart mid-session and the session's end.
  gamemode-helper =
    pkgs.runCommand "gamemode-helper-tests"
      {
        nativeBuildInputs = [ (pkgs.python3.withPackages (p: [ p.dbus-fast ])) ];
      }
      ''
        mkdir work
        python3 -I ${./gamemode/test-desk-gamemode.py} ${../desk-gamemode.py} \
          ${pkgs.lib.getExe (pkgs.callPackage ../desk-gamemode.nix { })} \
          ${pkgs.lib.getExe' pkgs.dbus "dbus-daemon"} "$PWD/work"
        touch $out
      '';

  # desk-replay (the replay buffer): its pure functions, then the daemon and
  # its command line against the fakes, with the test playing desk-gamemode's
  # file and Hyprland's event socket: once per session, off until the next
  # game, the stop at a session's end (after a save in progress), the wait
  # for the game's window, the window closing (waiting again mid-session),
  # saves and their held notification, gsr failing, a restart mid-session;
  # the settings (`set`, refused while recording, persisted), gsr's --info
  # and --list-monitors, and a monitor through the portal. About 35 s.
  replay-helper = pkgs.runCommand "replay-helper-tests" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    mkdir work
    python3 -I ${./replay/test-desk-replay.py} \
      ${pkgs.lib.getExe' replayTools.desk-replay "desk-replay"} ${../desk-replay.py} "$PWD/work"
    touch $out
  '';

  # desk-share-picker (xdph's picker on a host with recording) against xdph's
  # window and output list formats and desk-replay's files: a pending request
  # for a window or an output, none (the fake dialog), the desk's window or
  # output gone, a malformed list.
  share-picker = pkgs.runCommand "share-picker-tests" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    mkdir work
    python3 -I ${./replay/test-desk-share-picker.py} \
      ${pkgs.lib.getExe' replayTools.desk-share-picker "desk-share-picker"} ${../desk-share-picker.py} \
      "$PWD/work"
    touch $out
  '';

  # The bar's workspaces per monitor (quickshell/common/workspaces.js): by
  # connector, by description, and every one on a built-in panel.
  bar-workspaces = pkgs.runCommand "bar-workspaces-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    node ${./bar-workspaces/test-workspaces.js} ${../user/quickshell/common}
    touch $out
  '';

  # The bar's panel items under the mouse (quickshell/common/bar.js): each
  # button's action, the tooltip's lines, the cheat sheet's Bar group; each
  # chord against its bind in hypr/bindings.lua, gated as its item; Super+R
  # bound once across bindings.lua, rescue.lua and BrightFalls' host.lua;
  # Bar.qml's clicks through the module, with no middle click.
  bar-items = pkgs.runCommand "bar-items-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    node ${./bar-items/test-bar-items.js} ${../user/quickshell/common} ${../user/hypr/bindings.lua} \
      ${../defaults/hypr/rescue.lua} ${bfHostLua} ${../user/quickshell/Bar.qml}
    touch $out
  '';

  # The tray menu's library (quickshell/tray/menu.js): the header's name and
  # the entries' marks, by the installed Quickshell's button-type values.
  tray-panel = pkgs.runCommand "tray-panel-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    node ${./tray/test-tray.js} ${../user/quickshell/tray} \
      ${pkgs.quickshell}/lib/qt-6/qml/Quickshell/quickshell-core.qmltypes
    touch $out
  '';

  # The login screen's library (quickshell/greeter/greeter.js): the field's
  # monitor, and greetd's events in the orders Quickshell delivers them.
  greeter = pkgs.runCommand "greeter-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    node ${./greeter/test-greeter.js} ${../user/quickshell/greeter}
    touch $out
  '';

  # desk-greeter and desk-greeter-shell (modules/nixos/desk-greeter) against
  # fakes: when the text greeter starts, greetd's signal, the KVM switch.
  # Takes about 50 s: two cases wait out the 20 s for the screen's `ready`.
  desk-greeter = pkgs.runCommand "desk-greeter-tests" { } ''
    bash ${./greeter/run.sh} ${../../../nixos/desk-greeter/desk-greeter.sh} \
      ${../../../nixos/desk-greeter/desk-greeter-shell.sh}
    touch $out
  '';

  # The shared notification sender (quickshell/common/notify.js): names that
  # gdbus would read as GVariant syntax reach the server unchanged.
  common-panel = pkgs.runCommand "common-panel-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    node ${./common-panel/test-common.js} ${../user/quickshell/common}
    touch $out
  '';

  # The office panel's library (quickshell/office/office.js) against invented
  # helper events, inline and from office-panel/fixtures/.
  office-panel = pkgs.runCommand "office-panel-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    node ${./office-panel}/test-office-panel.js ${../user/quickshell/office}
    touch $out
  '';

  # The power panel's library (quickshell/power/power.js) against desk-power
  # lines hand-written in the helper's format in power-panel/fixtures/.
  power-panel = pkgs.runCommand "power-panel-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    node ${./power-panel}/test-power-panel.js ${../user/quickshell/power}
    touch $out
  '';

  # The brightness OSD's library (quickshell/osd/backlight.js) against
  # backlight sysfs texts: the level, the first read and the settle period
  # taken in silently, changes shown.
  osd-brightness = pkgs.runCommand "osd-brightness-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    node ${./osd/test-backlight.js} ${../user/quickshell/osd}
    touch $out
  '';

  # The fleet panel's library (quickshell/fleet/fleet.js) against desk-fleet
  # lines hand-written in the helper's format in fleet-panel/fixtures/, and
  # inline events.
  fleet-panel = pkgs.runCommand "fleet-panel-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    node ${./fleet-panel}/test-fleet-panel.js ${../user/quickshell/fleet}
    touch $out
  '';

  # The Tailscale panel's library (quickshell/tailscale/tailscale.js) against
  # hand-made status answers in tailscale-panel/fixtures/.
  tailscale-panel =
    pkgs.runCommand "tailscale-panel-tests" { nativeBuildInputs = [ pkgs.nodejs ]; }
      ''
        node ${./tailscale-panel}/test-tailscale-panel.js ${../user/quickshell/tailscale}
        touch $out
      '';

  # The recording panel's library (quickshell/recording/recording.js)
  # against hand-written replay.json and gamemode.json files in
  # recording-panel/fixtures/, and its chords against the binds in
  # hypr/bindings.lua.
  recording-panel =
    pkgs.runCommand "recording-panel-tests" { nativeBuildInputs = [ pkgs.nodejs ]; }
      ''
        node ${./recording-panel}/test-recording-panel.js ${../user/quickshell/recording} \
          ${../user/hypr/bindings.lua}
        touch $out
      '';

  # The Network panel's Wi-Fi library (quickshell/network/wifi.js) against
  # invented networks in wifi-panel/fixtures/ and Quickshell's enum names;
  # those names, and Network.qml's copies, against the installed Quickshell.
  wifi-panel = pkgs.runCommand "wifi-panel-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    node ${./wifi-panel}/test-wifi-panel.js ${../user/quickshell/network} \
      ${pkgs.quickshell}/lib/qt-6/qml/Quickshell/Networking/quickshell-network.qmltypes \
      ${../user/quickshell/Network.qml}
    touch $out
  '';

  # The system panel's library (quickshell/system/decode.js) against invented
  # gpu_metrics blobs and /proc, sysfs, df and LACT texts.
  system-panel = pkgs.runCommand "system-panel-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    node ${./system/test-system.js} ${../user/quickshell/system}
    touch $out
  '';

  # The system panel's description library (quickshell/system/profile.js):
  # BrightFalls' frozen description against the reads recorded from the panel
  # before it took one, NightSprings-NixOS' against invented discovery output
  # and GPU files in system/fixtures/.
  system-profile = pkgs.runCommand "system-profile-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    node ${./system}/test-profile.js ${../user/quickshell/system} ${./host-files}
    touch $out
  '';

  # The MacBook Pro 16 drawing's library (quickshell/system/mbp16.js): which
  # displays are drawn, the wisps' drift, the paths.
  mbp16-machine = pkgs.runCommand "mbp16-machine-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    node ${./system/test-mbp16.js} ${../user/quickshell/system}
    touch $out
  '';

  # display-layout (single-monitor and the restore bind) against a fake
  # hyprctl.
  display-layout =
    pkgs.runCommand "display-layout-tests"
      {
        nativeBuildInputs = with pkgs; [
          gnugrep
          gnused
          jq
        ];
      }
      ''
        bash ${./display-layout/run.sh} ${../../../../hosts/BrightFalls/display-layout.sh} \
          ${bfHostLua}
        touch $out
      '';

  # desk-kvm (the KVM switch's user units) against a fake hyprctl, sleep and
  # sysfs: which of kvm.lua's functions it calls, in what order, with what
  # waits, as the hub stays, goes or never was.
  desk-kvm = pkgs.runCommand "desk-kvm-tests" { } ''
    bash ${./desk-kvm/run.sh} ${../desk-kvm.sh}
    touch $out
  '';

  # desk-typec-reprobe (the held hot-plug recovery) against a fake sysfs,
  # device tree, tipd debugfs and Hyprland: which controller it rebinds,
  # disconnected or connected with no CRTC, and which it leaves alone
  # (charger, USB device, unreadable guard, no mapping, rate limit, the KVM
  # away, not wanted on, too short); then, without each guard, those cases
  # must fail.
  desk-typec-reprobe =
    pkgs.runCommand "desk-typec-reprobe-tests"
      {
        nativeBuildInputs = [
          pkgs.jq
          pkgs.util-linux
        ];
      }
      ''
        bash ${./desk-typec-reprobe/run.sh} ${../desk-typec-reprobe.sh}
        touch $out
      '';

  # The Hyprland config with BrightFalls' and NightSprings-NixOS' generated
  # host.lua, laid out as installed, through Hyprland --verify-config; and
  # the login screen's (modules/nixos/desk-greeter) with each, laid out as
  # desk-greeter installs it.
  hypr-config = pkgs.runCommand "hypr-config-tests" { } ''
    for hostLua in ${bfHostLua} ${nsHostLua}; do
      echo "with $hostLua"
      bash ${./hypr/run.sh} verify ${pkgs.lib.getExe' pkgs.hyprland "Hyprland"} \
        ${../user} ${../defaults} "$hostLua"
    done
    for hostLua in ${greeterHostLua bfHostLua} ${greeterHostLua nsHostLua}; do
      echo "login screen with $hostLua"
      bash ${./greeter/hypr.sh} ${pkgs.lib.getExe' pkgs.hyprland "Hyprland"} \
        ${../../../nixos/desk-greeter/hyprland.lua} ${../user} "$hostLua"
    done
    touch $out
  '';

  # The built-in panel's handler (hypr/internal.lua) under the Lua Hyprland
  # embeds, against a model of Hyprland's monitor and workspace handling with
  # NightSprings-NixOS' host.lua: hotplug, reload and lid cases, the rule
  # changes it makes, the monitors left on, the workspaces they show, and the
  # panel's rule when it takes over.
  hypr-internal = pkgs.runCommand "hypr-internal-tests" { } ''
    ${pkgs.lib.getExe pkgs.lua5_5} ${./hypr/internal.lua} ${../user/hypr} ${nsHostLua}
    touch $out
  '';

  # input.lua's touchpad scroll direction (custom.desk.naturalScroll) with
  # BrightFalls' and NightSprings-NixOS' host.lua and with none.
  hypr-input = pkgs.runCommand "hypr-input-tests" { } ''
    ${pkgs.lib.getExe pkgs.lua5_5} ${./hypr/input.lua} ${../user/hypr} ${bfHostLua} ${nsHostLua}
    touch $out
  '';

  # gamemode.lua's Game mode at a config load, from each gamemode.json, with
  # BrightFalls' and NightSprings-NixOS' host.lua, and desk_game_mode.on().
  hypr-gamemode = pkgs.runCommand "hypr-gamemode-tests" { } ''
    mkdir -p run/desk
    ${pkgs.lib.getExe pkgs.lua5_5} ${./hypr/gamemode.lua} ${../user/hypr} ${bfHostLua} ${nsHostLua} "$PWD/run"
    touch $out
  '';

  # BrightFalls' generated per-host files against the frozen copies in
  # host-files/brightfalls/: host.lua as text, host.json as JSON, the
  # hyprpaper config with store paths written as @store@, and the tmpfiles
  # lines that create the replays folder: BrightFalls' (outside home, the
  # system's) and, with the folder moved under home, the user's alone. A
  # change to
  # custom.desk's generators or to BrightFalls' values must update them.
  # NightSprings-NixOS' host.lua and host.json likewise, in
  # host-files/nightsprings-nixos/ (its hyprpaper config is an aarch64
  # derivation, not read here).
  host-files =
    pkgs.runCommand "host-files-tests"
      {
        nativeBuildInputs = [
          pkgs.diffutils
          pkgs.jq
        ];
      }
      ''
        want=${./host-files/brightfalls}
        failed=0
        same() { # name, expected, actual
          if diff -u "$2" "$3"; then echo "ok   $1"; else echo "FAIL $1"; failed=1; fi
        }
        same host.lua $want/host.lua ${bfHostLua}
        same host.json <(jq -S . $want/host.json) <(jq -S . ${bf.xdg.dataFile."desk/host.json".source})
        same hyprpaper.conf $want/hyprpaper.conf \
          <(sed -E 's#/nix/store/[a-z0-9]{32}-#@store@/#' ${pkgs.lib.last (pkgs.lib.splitString " " (toString bf.systemd.user.services.hyprpaper.Service.ExecStart))})
        same tmpfiles.conf $want/tmpfiles.conf ${bfRecordingTmpfiles}
        same tmpfiles-home.conf $want/tmpfiles-home.conf ${bfHomeRecordingTmpfiles}
        ns=${./host-files/nightsprings-nixos}
        same "NightSprings-NixOS host.lua" $ns/host.lua ${nsHostLua}
        same "NightSprings-NixOS host.json" <(jq -S . $ns/host.json) <(jq -S . ${nsHostJson})
        [ "$failed" = 0 ]
        touch $out
      '';

  # theme.lua's reading of theme.json, under Lua alone (no Hyprland).
  hypr-theme = pkgs.runCommand "hypr-theme-tests" { nativeBuildInputs = [ pkgs.jq ]; } ''
    # lua5_5: the Lua the Hyprland package embeds.
    bash ${./hypr/run.sh} theme ${pkgs.lib.getExe pkgs.lua5_5} ${../user} ${../defaults}
    touch $out
  '';

  # desk-unlock (the recovery when the lock screen dies) against fake
  # hyprctl, systemctl and pkill.
  desk-unlock = pkgs.runCommand "desk-unlock-tests" { } ''
    bash ${./desk-unlock/run.sh} ${../desk-unlock.sh}
    touch $out
  '';

  # audio-output-cycle (Super+Shift+O) built against fake pw-dump, wpctl and
  # notify-send; their protocol is at the top of the test.
  audio-output-cycle =
    let
      cycle = pkgs.callPackage ../../../nixos/desk-audio/audio-output-cycle.nix {
        pipewire = pkgs.writeShellScriptBin "pw-dump" ''
          # One non-sink node, then the sinks.
          printf '[{"id":5,"info":{"props":{"media.class":"Audio/Source","node.name":"x","node.description":"x"}}}'
          while read -r id name desc; do
            printf ',{"id":%s,"info":{"props":{"media.class":"Audio/Sink","node.name":"%s","node.description":"%s"}}}' \
              "$id" "$name" "$desc"
          done <"$FAKE/sinks"
          printf ']\n'
        '';
        wireplumber = pkgs.writeShellScriptBin "wpctl" ''
          case "$1" in
          inspect) printf 'id 1, type PipeWire:Interface:Node\n    media.class = "Audio/Sink"\n  * node.name = "%s"\n' "$(cat "$FAKE/default")" ;;
          set-default) echo "wpctl $*" >>"$FAKE/log" ;;
          *) exit 9 ;;
          esac
        '';
        libnotify = pkgs.writeShellScriptBin "notify-send" ''
          echo "notify-send $*" >>"$FAKE/log"
          echo 7
        '';
      };
    in
    pkgs.runCommand "audio-output-cycle-tests" { nativeBuildInputs = [ pkgs.jq ]; } ''
      bash ${./audio-output-cycle/run.sh} ${pkgs.lib.getExe cycle}
      touch $out
    '';

  # desk-maicord against a fake busctl (desk-maicord/busctl.sh, answering from
  # $FAKE) and a process whose exe is named MaiCord; the cases are in run.sh.
  desk-maicord =
    let
      helper = pkgs.callPackage ../desk-maicord.nix {
        systemd = pkgs.writeShellScriptBin "busctl" (builtins.readFile ./desk-maicord/busctl.sh);
      };
    in
    pkgs.runCommand "desk-maicord-tests" { } ''
      bash ${./desk-maicord/run.sh} ${pkgs.lib.getExe helper} ${pkgs.lib.getExe pkgs.bash} ${./desk-maicord/fixtures}
      touch $out
    '';

  # desk-noise-filter (the audio panel's N) against a fake pw-dump and
  # systemctl (desk-noise-filter/pw-dump.sh, systemctl.sh) that keep the graph
  # in $FAKE and play the unit on it; the cases are in run.sh.
  desk-noise-filter =
    let
      helper = pkgs.callPackage ../desk-noise-filter.nix {
        pipewire = pkgs.writeShellScriptBin "pw-dump" (builtins.readFile ./desk-noise-filter/pw-dump.sh);
        systemd = pkgs.writeShellScriptBin "systemctl" (builtins.readFile ./desk-noise-filter/systemctl.sh);
      };
    in
    pkgs.runCommand "desk-noise-filter-tests" { nativeBuildInputs = [ pkgs.jq ]; } ''
      bash ${./desk-noise-filter/run.sh} ${pkgs.lib.getExe helper}
      touch $out
    '';

  # The noise filter's conf generator, which its unit runs at every start
  # (modules/nixos/desk-audio/noise-filter-conf.nix).
  noise-filter-conf = import ../../../nixos/desk-audio/tests/noise-filter-conf.nix { inherit pkgs; };

  # desk-mqtt (the office panel's helper) against a Mosquitto on loopback,
  # with the test playing Zigbee2MQTT under invented device names. Takes
  # about 45 s: it waits out the 5 s confirmation and two 10 s reconnects.
  office-helper =
    pkgs.runCommand "office-helper-tests"
      {
        nativeBuildInputs = [ (pkgs.python3.withPackages (p: [ p.paho-mqtt ])) ];
      }
      ''
        mkdir work
        python3 -I ${./office/test-desk-mqtt.py} \
          ${pkgs.lib.getExe (pkgs.callPackage ../desk-mqtt.nix { })} \
          ${pkgs.lib.getExe' pkgs.mosquitto "mosquitto"} "$PWD/work"
        touch $out
      '';

  # desk-fleet (the fleet panel's helper): its state model against probe
  # fixtures (fleet/fixtures, and cases built in the test), then the built
  # helper against fake ssh, comin, comin-deploy, sudo, ghostty and gh. Takes
  # about 50 s: it follows a deploy until comin has been idle for 20 s.
  fleet-helper = pkgs.runCommand "fleet-helper-tests" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    mkdir work
    python3 -I ${./fleet/test-desk-fleet.py} \
      ${pkgs.lib.getExe (pkgs.callPackage ../desk-fleet.nix { })} \
      ${../desk-fleet.py} ${./fleet/fixtures} "$PWD/work"
    touch $out
  '';

  # desk-tokens (the token panel's helper): its pure functions, then the
  # built helper against invented transcripts in temporary trees, with the
  # clock fixed and the time zone set per case.
  tokens-helper =
    pkgs.runCommand "tokens-helper-tests"
      {
        nativeBuildInputs = [ pkgs.python3 ];
        TZDIR = "${pkgs.tzdata}/share/zoneinfo";
      }
      ''
        mkdir work
        python3 -I ${./tokens/test-desk-tokens.py} \
          ${pkgs.lib.getExe (pkgs.callPackage ../desk-tokens.nix { })} \
          ${../desk-tokens.py} ${../desk-tokens-prices.json} "$PWD/work"
        touch $out
      '';

  # The token panel's library (quickshell/tokens/tokens.js) against invented
  # desk-tokens answers in tokens-panel/fixtures/; the times it asserts are
  # New York's, and some cases cross its daylight-saving change.
  tokens-panel =
    pkgs.runCommand "tokens-panel-tests"
      {
        nativeBuildInputs = [ pkgs.nodejs ];
        TZDIR = "${pkgs.tzdata}/share/zoneinfo";
      }
      ''
        # Set here: the builder's setup sets TZ=UTC over the derivation's own.
        export TZ=America/New_York
        node ${./tokens-panel}/test-tokens-panel.js ${../user/quickshell/tokens}
        touch $out
      '';

  # desk-weather (the weather panel's helper): its pure functions against
  # weather/fixtures/ and PNG tiles built in the test, then the helper built
  # with testing = true (requests to a local server, timers scaled) against a
  # Mosquitto on loopback and that server. Takes about a minute.
  weather-helper =
    pkgs.runCommand "weather-helper-tests"
      {
        nativeBuildInputs = [ (pkgs.python3.withPackages (p: [ p.paho-mqtt ])) ];
      }
      ''
        mkdir work
        python3 -I ${./weather/test-desk-weather.py} \
          ${pkgs.lib.getExe (pkgs.callPackage ../desk-weather.nix { testing = true; })} \
          ${../desk-weather.py} ${pkgs.lib.getExe' pkgs.mosquitto "mosquitto"} \
          ${./weather/fixtures} "$PWD/work"
        touch $out
      '';

  # The weather panel's library (quickshell/weather/weather.js) against
  # hand-written helper lines in weather-panel/; the times it asserts are
  # London's.
  weather-panel =
    pkgs.runCommand "weather-panel-tests"
      {
        nativeBuildInputs = [ pkgs.nodejs ];
        TZDIR = "${pkgs.tzdata}/share/zoneinfo";
      }
      ''
        # Set here: the builder's setup sets TZ=UTC over the derivation's own.
        export TZ=Europe/London
        node ${./weather-panel}/test-weather-panel.js ${../user/quickshell/weather/weather.js}
        touch $out
      '';

  # The weather drawings' geometry (quickshell/weather/paths.js): the radar
  # map's projection and the sky scene's layout for a seed.
  weather-art = pkgs.runCommand "weather-art-tests" { nativeBuildInputs = [ pkgs.nodejs ]; } ''
    node ${./weather-art}/test-weather-art.js ${../user/quickshell/weather/paths.js}
    touch $out
  '';

  # desk-reload against a fake qs: the exact call, the retries while the
  # shell refuses it, and no shell at all; it never fails.
  desk-reload = pkgs.runCommand "desk-reload-tests" { } ''
    bash ${./desk-reload}/run.sh ${../desk-reload.sh}
    touch $out
  '';

  # The config links and the reload hook, read from every desk host's Home
  # Manager configuration at evaluation; builds nothing of the system.
  desk-config-links = import ./desk-config-links.nix { inherit pkgs homes; };

  # xdph's share-picker drop-in restarts xdph when it changes, read from every
  # desk host's Home Manager configuration at evaluation, and the xdph.conf it
  # points at sets the picker.
  xdph-restart = import ./xdph-restart.nix { inherit pkgs homes; };

  quickshell-lint = import ./quickshell-lint {
    inherit pkgs;
    hostLua = bfHostLua;
  };

  # Every custom.desk option is in the README's "Per-host data" table or
  # named in backticks there.
  readme-options =
    let
      paths = map (d: pkgs.lib.last (pkgs.lib.splitString "custom.desk." d.name)) (
        builtins.filter (d: d.visible && !d.internal) (pkgs.lib.optionAttrSetToDocList deskOptions)
      );
    in
    pkgs.runCommand "desk-readme-options" { } ''
      bash ${./readme-options.sh} ${pkgs.writeText "desk-options" (pkgs.lib.concatLines paths)} ${../README.md}
      touch $out
    '';

  # user/ is shared by every desk host and goes into the store as plain
  # source: a host name there belongs in a custom.desk option (host.json or
  # host.lua), and a store path there is no reference Nix keeps alive.
  desk-user-tree = pkgs.runCommand "desk-user-tree" { } ''
    cd ${../user}
    bad=0
    if grep -rnE 'BrightFalls|NightSprings|CauldronLake|WorkLaptop|Nexus' \
      --include='*.qml' --include='*.js' --include='*.lua' .; then
      echo "host names in user/: make the value a custom.desk option" >&2
      bad=1
    fi
    if grep -rn '/nix/store/' .; then
      echo "store paths in user/: pass them on a command line" >&2
      bad=1
    fi
    [ "$bad" = 0 ] && touch $out
  '';
})
