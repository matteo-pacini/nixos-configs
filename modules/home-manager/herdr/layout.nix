# The `workbench` layout: layouts/workbench.json (a snapshot of herdr-app's
# shipped `main` layout) adjusted for the mods that live in it. Pure: takes
# which optional mods are on, returns the layout as an attrset.
#
#   import ./layout.nix { inherit lib; } { nixpkgsPrs = false; }
#
# The adjustments find nodes by id (`main`, `work-body`, `sidebar`,
# `sidebar-lists`, `spaces`, `agents`, `status`, `tabs`, `work`); if a
# re-snapshot renames one, the matching adjustment silently stops applying;
# tests/layout.nix (the herdr-layout check) fails on that.
{ lib }:
{
  nixpkgsPrs,
}:
let
  sideBlock = mod: {
    id = mod;
    type = "block";
    content.mod = mod;
    size.px = 340;
    min = 280;
    max = 600;
  };
  sideBlocks = lib.optional nixpkgsPrs (sideBlock "nixpkgs-prs");
  adjust =
    node:
    if node.id or null == "main" then
      # lib/stage.js shows one of the two: the terminal on screen, or Show all.
      {
        id = "stage";
        type = "stack";
        active = "main";
        children = [
          (lib.recursiveUpdate node { content.pane.header.content.mod = "pane-header"; })
          {
            id = "overview";
            type = "block";
            content.mod = "overview";
          }
        ];
      }
    else if node.id or null == "work" then
      # One terminal is on screen at a time, and the tree lists them all.
      node // { children = map adjust (lib.filter (n: n.id or null != "tabs") node.children); }
    else if node.id or null == "status" then
      lib.recursiveUpdate node { content.mod = "status-bar"; }
    else if node.id or null == "sidebar" then
      # space-tree's terminal rows are drawn for a 340 px sidebar.
      node
      // {
        size.px = 340;
        children = map adjust node.children;
      }
    else if node.id or null == "work-body" then
      node // { children = map adjust node.children ++ sideBlocks; }
    else if node.id or null == "sidebar-lists" then
      # space-tree draws the agents under their spaces, so their own block goes.
      node // { children = map adjust (lib.filter (n: n.id or null != "agents") node.children); }
    else if node.id or null == "spaces" then
      node
      // {
        content = node.content // {
          mod = "space-tree";
        };
      }
    else if node ? children then
      node // { children = map adjust node.children; }
    else
      node;
in
adjust (lib.importJSON ./layouts/workbench.json) // { terminal_menu = "pane-menu"; }
