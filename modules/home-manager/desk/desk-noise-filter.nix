{
  writeShellApplication,
  pipewire,
  systemd,
  jq,
  coreutils,
}:
# desk-noise-filter: which microphone the noise filter is on, kept in a
# runtime state file, and the start, restart or stop of its unit
# (desk-noise-filter.sh; README.md, "The noise filter"). The audio panel runs it.
writeShellApplication {
  name = "desk-noise-filter";
  runtimeInputs = [
    pipewire # pw-dump
    systemd # systemctl
    jq
    coreutils # id, mktemp, timeout
  ];
  text = builtins.readFile ./desk-noise-filter.sh;
}
