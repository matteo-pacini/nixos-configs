# xdph's share-picker drop-in and its restart, read from each desk host's
# evaluated Home Manager configuration (homes: host name to its desk user's
# home-manager.users entry). With panels.recording: the drop-in sets the
# restart flag on change, the activation step that restarts xdph runs after
# onFilesChange and reloadSystemd and reloads the user manager first, and the
# XDG_CONFIG_HOME it names holds hypr/xdph.conf with the picker, so a change to
# xdph.conf is a change to the drop-in. Without it: neither. Every failure is
# printed by the build, prefixed with its host. Only a host of the check's own
# platform has its xdph.conf built and read; another host's would need its
# platform's desk-share-picker built, which CI's runner cannot.
{ pkgs, homes }:
let
  inherit (pkgs) lib;
  dropIn = "systemd/user/xdg-desktop-portal-hyprland.service.d/desk-share-picker.conf";
  # The XDG_CONFIG_HOME a drop-in sets, or null; with the text's context, so a
  # build that reads it has the store path.
  configHomeOf =
    f:
    let
      found = lib.concatMap (
        l:
        let
          m = builtins.match "Environment=XDG_CONFIG_HOME=(.*)" l;
        in
        if m == null then [ ] else m
      ) (lib.splitString "\n" f.text);
    in
    if found == [ ] then null else lib.addContextFrom f.text (lib.head found);

  failuresOf =
    home:
    let
      f = home.xdg.configFile.${dropIn} or null;
      step = home.home.activation.deskRestartXdph or null;
      recording = home.custom.desk.panels.recording;
    in
    if !recording then
      lib.optional (f != null) "the drop-in exists without panels.recording"
      ++ lib.optional (step != null) "home.activation.deskRestartXdph exists without panels.recording"
    else
      lib.optional (f == null) "the drop-in is missing"
      ++ lib.optional (
        f != null && f.onChange != "deskRestartXdph=1"
      ) "the drop-in's onChange is \"${f.onChange or ""}\", not \"deskRestartXdph=1\""
      ++ lib.optional (step == null) "home.activation.deskRestartXdph is missing"
      ++ lib.optionals (step != null) (
        map (d: "home.activation.deskRestartXdph is not after ${d}") (
          lib.filter (d: !(lib.elem d step.after)) [
            "onFilesChange"
            "reloadSystemd"
          ]
        )
        ++ lib.optional (
          builtins.match ".*deskRestartXdph.*daemon-reload.*try-restart xdg-desktop-portal-hyprland\\.service.*" step.data
          == null
        ) "home.activation.deskRestartXdph does not daemon-reload, then try-restart xdph, on the flag"
      )
      ++ lib.optional (f != null && configHomeOf f == null) "the drop-in sets no XDG_CONFIG_HOME";

  failures = lib.concatLists (
    lib.mapAttrsToList (host: home: map (f: "${host}: ${f}") (failuresOf home)) homes
  );
  # The XDG_CONFIG_HOME each recording host of this platform names, checked at
  # build.
  configHomes = lib.filter (d: d != null) (
    lib.mapAttrsToList (
      _: home:
      let
        f = home.xdg.configFile.${dropIn} or null;
      in
      if f == null || home.home.path.system != pkgs.stdenv.hostPlatform.system then
        null
      else
        configHomeOf f
    ) homes
  );
in
pkgs.runCommand "xdph-restart-tests"
  {
    failures = lib.concatLines failures;
    inherit configHomes;
  }
  ''
    if [ -n "$failures" ]; then
      printf '%s' "$failures" | sed 's/^/FAIL /'
      exit 1
    fi
    for d in $configHomes; do
      if ! grep -q 'custom_picker_binary = /nix/store/.*/bin/desk-share-picker' "$d/hypr/xdph.conf"; then
        echo "FAIL $d/hypr/xdph.conf does not set the picker"
        exit 1
      fi
      echo "ok   $d/hypr/xdph.conf sets the picker"
    done
    touch $out
  ''
