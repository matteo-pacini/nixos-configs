# The power panel's helper, `desk-power` (protocol: desk-power.py). It finds
# `hyprctl` on PATH, the running session's.
{ writers, python3Packages }:
writers.writePython3Bin "desk-power" {
  libraries = [ python3Packages.dbus-fast ];
  flakeIgnore = [ "E501" ];
} (builtins.readFile ./desk-power.py)
