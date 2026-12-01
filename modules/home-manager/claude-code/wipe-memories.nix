{
  writeShellApplication,
  coreutils,
  findutils,
}:
writeShellApplication {
  name = "claude-wipe-memories";
  runtimeInputs = [
    coreutils
    findutils
  ];
  text = builtins.readFile ./wipe-memories.sh;
}
