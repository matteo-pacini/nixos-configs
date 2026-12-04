# The desk's Game mode watcher, `desk-gamemode` (protocol: desk-gamemode.py).
{ writers, python3Packages }:
writers.writePython3Bin "desk-gamemode" {
  libraries = [ python3Packages.dbus-fast ];
  flakeIgnore = [ "E501" ];
} (builtins.readFile ./desk-gamemode.py)
