# Tests for ../layout.nix, as lib.runTests cases: a list of failures, empty
# when all pass.
{ lib }:
let
  layout = import ../layout.nix { inherit lib; };
  snapshot = lib.importJSON ../layouts/workbench.json;
  off = layout {
    nixpkgsPrs = false;
  };
  on = layout {
    nixpkgsPrs = true;
  };

  # The node with `id`, or { } when there is none, so a missing node fails the
  # tests that read it instead of aborting evaluation.
  find = id: node: lib.findFirst (n: n != null) { } (findAll id node);
  findAll =
    id: node:
    if node.id or null == id then [ node ] else lib.concatMap (findAll id) (node.children or [ ]);
  ids = node: lib.optional (node ? id) node.id ++ lib.concatMap ids (node.children or [ ]);
in
lib.runTests {
  # layout.nix finds these by id; a re-snapshot that renames one would
  # otherwise drop its adjustment without an error. `sidebar` is read by the
  # mods (lib/ui.js narrow()).
  testSnapshotHasAnchors = {
    expr = lib.all (id: lib.elem id (ids snapshot)) [
      "main"
      "tabs"
      "work"
      "work-body"
      "sidebar-lists"
      "spaces"
      "agents"
      "sidebar"
      "status"
      "panel"
      "panel-body"
    ];
    expected = true;
  };
  testPaneHeader = {
    expr = (find "main" off).content.pane.header.content.mod or null;
    expected = "pane-header";
  };
  # lib/stage.js switches between the two by these ids.
  testStageHasTheTerminalAndTheCards = {
    expr = map (n: n.id) ((find "stage" off).children or [ ]);
    expected = [
      "main"
      "overview"
    ];
  };
  testStageStartsOnTheTerminal = {
    expr = {
      type = (find "stage" off).type or null;
      active = (find "stage" off).active or null;
    };
    expected = {
      type = "stack";
      active = "main";
    };
  };
  testOverviewDrawsItsMod = {
    expr = (find "overview" off).content.mod or null;
    expected = "overview";
  };
  testNoTabsBar = {
    expr = lib.elem "tabs" (ids off);
    expected = false;
  };
  testStatusBar = {
    expr = (find "status" off).content.mod or null;
    expected = "status-bar";
  };
  # Only the mod changes: the block keeps its size.
  testStatusBarKeepsTheBlock = {
    expr = (find "status" off).size or null;
    expected = {
      px = 28;
    };
  };
  testSidebarFitsTheRows = {
    expr = (find "sidebar" off).size or null;
    expected = {
      px = 340;
    };
  };
  testTerminalMenu = {
    expr = off.terminal_menu;
    expected = "pane-menu";
  };

  testSpacesIsTheTree = {
    expr = (find "spaces" off).content.mod or null;
    expected = "space-tree";
  };
  # Only the mod changes: the block keeps its size and the rest of its content.
  testTreeKeepsTheBlock = {
    expr =
      removeAttrs (find "spaces" off) [ "content" ] == removeAttrs (find "spaces" snapshot) [ "content" ];
    expected = true;
  };
  # The tree is the sidebar's only list.
  testNoAgentsBlock = {
    expr = map (n: n.id) ((find "sidebar-lists" off).children or [ ]);
    expected = [ "spaces" ];
  };

  testOffAddsNoBlocks = {
    expr = lib.filter (id: lib.elem id (ids off)) [ "nixpkgs-prs" ];
    expected = [ ];
  };
  testOnAppendsSideBlocksInOrder = {
    expr = lib.drop (lib.length ((find "work-body" off).children or [ ])) (
      map (n: n.id) ((find "work-body" on).children or [ ])
    );
    expected = [ "nixpkgs-prs" ];
  };
  testSideBlockDrawsItsMod = {
    expr = (find "nixpkgs-prs" on).content.mod or null;
    expected = "nixpkgs-prs";
  };
}
