{
  writeShellApplication,
  pipewire,
  jq,
  coreutils,
}:
# desk-noise-filter: the noise filter's on/off and its saved state
# (desk-noise-filter.sh; README.md, "Audio panel"). The audio panel runs it.
writeShellApplication {
  name = "desk-noise-filter";
  runtimeInputs = [
    pipewire # pw-dump, pw-cli
    jq
    coreutils # mktemp, timeout
  ];
  text = builtins.readFile ./desk-noise-filter.sh;
}
