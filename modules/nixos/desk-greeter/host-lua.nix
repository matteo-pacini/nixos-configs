# The login screen's host.lua, from the desk user's generated one
# (modules/home-manager/desk/default.nix, hostLua): the same, without
# `lidLock`, so closing the lid at the login screen never starts the lock
# screen (internal.lua). Shared with the hypr-config check.
{ lib }:
text:
let
  lines = lib.splitString "\n" text;
  kept = lib.filter (l: !lib.hasPrefix "    lidLock = " l) lines;
  result = lib.concatStringsSep "\n" kept;
in
assert lib.assertMsg (
  !lib.hasInfix "lidLock" result
) "desk-greeter: host.lua sets lidLock in a form host-lua.nix does not remove";
result
