# The top-level modules under a directory, as a list of paths, in name order:
# - a file whose name ends in .nix is one module;
# - a directory holding default.nix is one module, that file; everything
#   else in it belongs to that module, which imports it by path;
# - any other directory is walked the same way;
# - a name starting with "_" is skipped, with everything under it.
let
  walk =
    dir:
    let
      entries = builtins.readDir dir;
      visit =
        name:
        let
          path = dir + "/${name}";
          type = entries.${name};
        in
        if builtins.substring 0 1 name == "_" then
          [ ]
        else if type == "directory" then
          if builtins.pathExists (path + "/default.nix") then [ (path + "/default.nix") ] else walk path
        else if type == "regular" && builtins.match ".*\\.nix" name != null then
          [ path ]
        else
          [ ];
    in
    builtins.concatMap visit (builtins.attrNames entries);
in
walk
