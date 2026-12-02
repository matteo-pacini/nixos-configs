# The top-level option set that every file under hosts/ and modules/
# contributes to (see docs/dendritic-handbook.md).
#
# flake.modules.<class>.<name>: a module of class nixos, darwin or homeManager.
#   Several files may define the same name; their definitions are merged.
# hosts.<name>: the host inventory, one entry per configuration. Builds
#   flake.<class>Configurations.<name> from the modules named in `features`,
#   in that order, each looked up in flake.modules.<class>.
# flake.*: anything else is passed through as a flake output (checks, apps,
#   formatter).
{
  lib,
  config,
  inputs,
  self,
  ...
}:
let
  inherit (lib) mkOption types;
  kinds = import ./host-kinds.nix;
  mesh = import ./ssh-mesh.nix;

  # types.deferredModule, minus its per-definition { _file; imports } wrapper.
  # Modules are collected breadth-first, so each wrapper level moves a module
  # against nixpkgs' and Home Manager's own modules and reorders list merges
  # (environment.systemPackages, home.packages): a different drvPath.
  # modulesFor splices the definitions in at the depth they would have had
  # if written straight into a modules list.
  #
  # Each definition gets a key, unless it has one (a path's key is the path):
  # the module system includes a key once per evaluation, so a name spliced
  # twice into one configuration (listed twice, or also through a bundle)
  # adds its modules once.
  moduleDefs = types.mkOptionType {
    name = "moduleDefs";
    description = "module";
    inherit (types.deferredModule) check;
    merge = loc: defs: {
      imports = lib.imap0 (
        i: d:
        let
          # A directory's default.nix is reported as the directory, the
          # way Nix reports a module imported by directory path. The file
          # names reach a derivation: the desk's locked.json rows name the
          # file that sets an option (modules/nixos/desk.nix).
          file = if lib.hasSuffix "/default.nix" d.file then dirOf d.file else d.file;
          meta = {
            _file = file;
            key = "${lib.showOption loc}#${toString i}";
          };
        in
        if builtins.isAttrs d.value then
          meta // d.value
        else if builtins.isFunction d.value then
          lib.setFunctionArgs (args: meta // d.value args) (lib.functionArgs d.value)
        else
          d.value
      ) defs;
    };
  };
  modulesFor =
    class: names:
    builtins.concatMap (
      n: (config.flake.modules.${class}.${n} or (throw "no flake.modules.${class}.${n}")).imports
    ) names;

  host = types.submodule (
    { name, config, ... }:
    {
      options = {
        name = mkOption {
          type = types.str;
          default = name;
          readOnly = true;
        };
        class = mkOption {
          type = types.enum [
            "nixos"
            "darwin"
          ];
          default = if kinds.${name}.darwin or false then "darwin" else "nixos";
          description = "Module class; defaults from lib/host-kinds.nix.";
        };
        system = mkOption { type = types.str; };
        user = mkOption {
          type = types.str;
          default = mesh.hosts.${name}.user;
          description = "The host's main user (custom.host.user); defaults from lib/ssh-mesh.nix.";
        };
        inMesh = mkOption {
          type = types.bool;
          default = true;
          description = "Whether lib/ssh-mesh.nix lists this host. Checked when a configuration is evaluated.";
        };
        features = mkOption {
          type = types.listOf types.str;
          description = "Names in flake.modules.<class>, in module order.";
        };
        builder = mkOption {
          type = types.raw;
          default =
            if config.class == "darwin" then
              inputs.nix-darwin.lib.darwinSystem
            else
              inputs.nixpkgs.lib.nixosSystem;
          description = "Called with { system, specialArgs, modules }.";
        };
      };
    }
  );

  # custom.host (./host.nix) on the system, forwarded to every Home Manager
  # user. Listed after the features.
  identity = h: [
    ./host.nix
    {
      custom.host = {
        inherit (h)
          name
          class
          system
          user
          ;
      };
    }
    (
      {
        config,
        options,
        lib,
        ...
      }:
      {
        # Under `config`: a module whose top-level shape depends on
        # `options` recurses infinitely.
        config = lib.optionalAttrs (options ? home-manager) {
          home-manager.sharedModules = [
            ./host.nix
            { custom.host = config.custom.host; }
          ];
        };
      }
    )
  ];

  build =
    h:
    h.builder {
      inherit (h) system;
      specialArgs = {
        inherit inputs;
      }
      // lib.optionalAttrs (h.class == "darwin") { flake = self; };
      modules = modulesFor h.class h.features ++ identity h;
    };

  meshNames = builtins.attrNames mesh.hosts;
  inventoryNames = builtins.attrNames (lib.filterAttrs (_: h: h.inMesh) config.hosts);
  checkMesh =
    x:
    if inventoryNames == meshNames then
      x
    else
      throw "hosts with inMesh = true (${toString inventoryNames}) differ from lib/ssh-mesh.nix hosts (${toString meshNames})";
  configurations =
    class: checkMesh (lib.mapAttrs (_: build) (lib.filterAttrs (_: h: h.class == class) config.hosts));
in
{
  options = {
    hosts = mkOption {
      type = types.attrsOf host;
      default = { };
    };
    flake = mkOption {
      type = types.submodule {
        freeformType = types.lazyAttrsOf (types.lazyAttrsOf types.raw);
        options.modules = mkOption {
          # Lazy: a name defined from other names (a bundle, lib.mkMerge
          # (modulesFor …)) would otherwise need every name merged first, itself
          # included.
          type = types.lazyAttrsOf (types.lazyAttrsOf moduleDefs);
          default = { };
        };
      };
      default = { };
    };
  };

  config._module.args = { inherit modulesFor; };

  config.flake = {
    nixosConfigurations = configurations "nixos";
    darwinConfigurations = configurations "darwin";
  };
}
