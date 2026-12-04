{
  writeShellApplication,
  systemd,
  jq,
  coreutils,
}:
# desk-maicord: maicord's own mute and deafen through its tray menu
# (desk-maicord.sh; README.md, "maicord"). The Super+Ctrl+M and Super+Ctrl+D
# binds run it.
writeShellApplication {
  name = "desk-maicord";
  runtimeInputs = [
    systemd # busctl
    jq
    coreutils # readlink
  ];
  text = builtins.readFile ./desk-maicord.sh;
}
