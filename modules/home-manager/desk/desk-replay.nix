# The replay buffer's daemon and command, `desk-replay` (protocol:
# desk-replay.py), and the portal's share picker that answers for it,
# `desk-share-picker` (desk-share-picker.py).
#
# The tools are pinned by store path. gpu-screen-recorder's own wrapper puts
# /run/wrappers/bin first on its PATH, where programs.gpu-screen-recorder
# installs gsr-kms-server with the capability KMS capture needs.
{
  lib,
  writers,
  coreutils,
  gpu-screen-recorder,
  hyprland,
  pipewire,
  systemd,
  quickshell,
  sound-theme-freedesktop,
  xdg-desktop-portal-hyprland,
}:
let
  sounds = "${sound-theme-freedesktop}/share/sounds/freedesktop/stereo";
  python =
    name: substitutions: file:
    writers.writePython3Bin name
      {
        flakeIgnore = [
          "E501"
          "W503"
        ];
      }
      (
        builtins.replaceStrings (map (n: "@${n}@") (
          lib.attrNames substitutions
        )) (lib.attrValues substitutions) (builtins.readFile file)
      );
in
{
  desk-replay = python "desk-replay" {
    gsr = lib.getExe' gpu-screen-recorder "gpu-screen-recorder";
    stdbuf = lib.getExe' coreutils "stdbuf";
    gsrCli = lib.getExe' gpu-screen-recorder "gsr-cli";
    hyprctl = lib.getExe' hyprland "hyprctl";
    pwPlay = lib.getExe' pipewire "pw-play";
    busctl = lib.getExe' systemd "busctl";
    qs = lib.getExe' quickshell "qs";
    soundSaved = "${sounds}/camera-shutter.oga";
    soundFailed = "${sounds}/dialog-warning.oga";
  } ./desk-replay.py;

  desk-share-picker = python "desk-share-picker" {
    sharePicker = lib.getExe' xdg-desktop-portal-hyprland "hyprland-share-picker";
  } ./desk-share-picker.py;
}
