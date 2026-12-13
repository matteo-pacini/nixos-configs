# What lib/ssh-mesh.nix doesn't say about each of its hosts: the kind of
# device, the drawing of the actual machine (a mods/space-tree/<drawing>.svg
# of the herdr workbench), and whether it runs nix-darwin. Read by the herdr
# workbench (space-tree) and the BrightFalls fleet helper (desk-fleet).
{
  BrightFalls = {
    device = "desktop";
    drawing = "um890-pro";
    darwin = false;
  };
  Nexus = {
    device = "server";
    drawing = "poweredge-r720xd";
    darwin = false;
  };
  CauldronLake = {
    device = "laptop";
    drawing = "blade";
    darwin = false;
  };
  NightSprings = {
    device = "laptop";
    drawing = "macbook-pro-m1-max";
    darwin = true;
  };
  "NightSprings-NixOS" = {
    device = "laptop";
    drawing = "macbook-pro-m1-max";
    darwin = false;
  };
  WorkLaptop = {
    device = "laptop";
    drawing = "macbook-pro-m4-pro";
    darwin = true;
  };
}
