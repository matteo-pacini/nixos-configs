# Dendritic handbook: how the flake is assembled

Every configuration in this flake is built from named modules that files
under `hosts/` and `modules/` register. There is no hand-written list of
configurations in `flake.nix`, and no flake-parts: the flake evaluates its own
small module system (`lib/flake-options.nix`) over every file the walker
(`lib/walk.nix`) finds.

```nix
# flake.nix
outputs =
  inputs@{ self, nixpkgs, ... }:
  let
    walk = import ./lib/walk.nix;
  in
  (nixpkgs.lib.evalModules {
    specialArgs = { inherit inputs self; };
    modules = [ ./lib/flake-options.nix ] ++ walk ./hosts ++ walk ./modules;
  }).config.flake;
```

Two levels of module are involved, and keeping them apart is most of what
there is to understand:

- **Top-level modules** are the files the walker finds. They are evaluated
  once, by the `evalModules` above, and set `flake.modules.*`, `hosts.*` and
  other `flake.*` outputs.
- **Lower-level modules** are ordinary NixOS, nix-darwin and Home Manager
  modules. A top-level module registers them as values of
  `flake.modules.<class>.<name>`; a host's configuration is built from them.

## 1. The walker: which files are top-level modules

`lib/walk.nix` returns, in name order, for `hosts/` and for `modules/`:

- a file whose name ends in `.nix`: one top-level module;
- a directory holding `default.nix`: one top-level module, that file.
  Everything else in the directory belongs to it and is not walked; it
  imports what it needs by path (`hosts/<Host>/` and its `users/`, the herdr,
  mpv, desk and claude-code directories, `modules/nixos/desk-audio/`);
- any other directory: walked the same way (`modules/nixos/`,
  `modules/home-manager/darwin/`, …);
- a name starting with `_`: skipped, with everything under it.

So a `.nix` file that is not a top-level module (a helper function, a
`callPackage` file, a test, data) must either live inside a directory that
has a `default.nix`, or carry the `_` prefix. Today's `_` entries:
`modules/_shared/` (helper functions for nix-core and auto-deploy) and
`modules/_nvf/` (a module for nvf's own module system, imported by
`modules/home-manager/nvf.nix`). Files that are not `.nix` are never walked.

`lib/`, `overlays/`, `packages/`, `secrets/` and the rest are not walked; they
are plain files that modules import by path. `lib/ssh-mesh.nix` and
`lib/host-kinds.nix` must stay plain data: `secrets/secrets.nix` imports
`lib/ssh-mesh.nix` under the agenix CLI, outside any flake evaluation.

New files must be `git add`ed before evaluating: the flake only sees files git
knows about, and an untracked top-level module is silently missing.

## 2. Top-level module arguments

A top-level module is a function of (or attrset without) these arguments:

| Argument | What |
|---|---|
| `inputs` | the flake inputs |
| `self` | the flake itself |
| `config` | the top-level configuration: `config.flake.modules`, `config.hosts`, `config.flake.nixosConfigurations`, … |
| `lib` | nixpkgs' `lib` |
| `modulesFor` | `class: names: [ module ]`, the modules registered under those names, spliced flat (§3) |

Lower-level modules get, as `specialArgs`, `inputs` (and `flake = self` on
nix-darwin, for `system.configurationRevision`); Home Manager users get
`inputs` through `extraSpecialArgs`. They do not get the host entry: they
read `config.custom.host` (§6).

A lower-level module written inline inside a top-level file can use the
top-level arguments by closure, e.g. `modulesFor` in `modules/nixos/desk.nix`,
or `inputs` instead of the `inputs` specialArg. Its own function arguments
(`config`, `lib`, `pkgs`, …) shadow the top-level ones of the same name.

## 3. `flake.modules.<class>.<name>` and the depth rule

`flake.modules` has three classes: `nixos`, `darwin` and `homeManager`. A
name is a feature (`fonts`, `agenix`, `home-manager`), a host's own module
(`BrightFalls`, `BrightFalls-wiring`) or a bundle (`custom`). One file can
register several classes for one feature, and several files may register the
same name; the definitions are merged. To list what is registered:

```bash
nix eval .#modules --apply 'm: builtins.mapAttrs (_: builtins.attrNames) m' --json
```

**The depth rule.** The module system collects modules breadth-first, so the
order in which list options merge (`environment.systemPackages`,
`home.packages`, `nixpkgs.overlays`, …) depends on how deep each module sits
in the import tree, measured against nixpkgs', nix-darwin's and Home
Manager's own modules. Moving a module one level deeper reorders those lists:
the same packages, but a different toplevel drvPath.

`flake.modules` therefore uses its own type, `moduleDefs`
(`lib/flake-options.nix`), not `types.deferredModule`: the merged value of a
name is `{ imports = [ def1 def2 … ]; }`, and `modulesFor` splices those
definitions straight into a configuration's `modules` list, where they sit
exactly where a module written there by hand would. To keep that:

- register a module as a definition, never as `{ imports = [ module ]; }`
  around it (that adds a level);
- put several modules under one name with `lib.mkMerge [ a b ]`: each element
  becomes its own definition, at the same depth (see `modules/agenix.nix`,
  `modules/home-manager.nix`);
- a bundle that should import other names at their usual depth uses
  `imports = modulesFor "<class>" [ … ]` (`modules/custom.nix`, and
  `desk-audio` inside `modules/nixos/desk.nix`).

The same name may also be registered by several files: `desk` is
`modules/nixos/desk.nix` (nixos) and `modules/home-manager/desk/` (homeManager).

Each definition is given `_file` (the top-level file that wrote it), so error
messages name the right file. A directory's `default.nix` is reported as the
directory, the way Nix reports a module imported by directory path. Those
names reach derivations: the desk's `locked.json` rows name the file that
sets an option (`modules/nixos/desk.nix`, `setIn` and `definedIn`), so
renaming or moving a file that defines a networking, PipeWire or Bluetooth
option a desk host reports changes that host's drvPath. So does renaming a
file that a derivation copies by path; moving it to another directory under
the same name does not.

## 4. Deduplication: keys

Every definition gets a `key` (`flake.modules.<class>.<name>#<index>`) unless
it already has one; a path's key is the path. The module system includes a
key once per evaluation, so a name spliced twice into one configuration,
listed twice in `features` or listed and also pulled in by a bundle, adds its
modules once, at its first position. Without the keys a module that declares
options fails ("already declared"), and one that only sets list options
duplicates their entries.

Keys are unique across names. Do not set your own `key` on a registered
module unless you mean to dedupe it against something else.

## 5. The host inventory: `hosts.<name>`

One entry per configuration, in `hosts/<Host>/default.nix`. It builds
`flake.nixosConfigurations.<name>` or `flake.darwinConfigurations.<name>`.

| Field | Default | What |
|---|---|---|
| `name` | the attribute name | read-only |
| `class` | `darwin` if `lib/host-kinds.nix` says `darwin = true`, else `nixos` | which `flake.modules` class and which output |
| `system` | none | passed to the builder as `system` |
| `user` | `lib/ssh-mesh.nix` `hosts.<name>.user` | the host's main user (`custom.host.user`). Set by hand where the mesh has none: WorkLaptop (`matteo.pacini`), InstallerISO (`nixos`) |
| `inMesh` | `true` | whether `lib/ssh-mesh.nix` lists the host; InstallerISO sets `false` |
| `features` | none | names in `flake.modules.<class>`, in module order |
| `builder` | `nixpkgs.lib.nixosSystem` / `nix-darwin.lib.darwinSystem` | called with `{ system, specialArgs, modules }`. NightSprings-NixOS uses `inputs.aurora.inputs.nixpkgs.lib.nixosSystem` |

The configuration's modules are `modulesFor class features`, then the three
`custom.host` modules (§6). A name missing from `flake.modules.<class>` fails
evaluation (`no flake.modules.<class>.<name>`); nothing is dropped silently.

**The mesh check.** Evaluating any configuration first checks that the hosts
with `inMesh = true` are exactly the hosts of `lib/ssh-mesh.nix`, and throws
naming both lists if not. A new host therefore needs its mesh entry (or
`inMesh = false`) in the same change.

The order of `features` is module order, so it is part of the drvPath. Each
host lists `overlays` (after `aurora` on NightSprings-NixOS; InstallerISO
starts with `installer` and has no overlays), `custom`, `desk` (BrightFalls
and NightSprings-NixOS), `ssh-mesh` (not on InstallerISO), its own module
`<Host>`, its `<Host>-wiring` module (its overlay from `overlays/<host>.nix`,
`home-manager.users` and its own `age.secrets`),
then `agenix`, `home-manager` (or `home-manager-aurora`) and, per host,
`openrouter`, `BrightFalls-disko`, `mac-app-util` and `homebrew`. The relative order of
those last ones differs between hosts; it is whatever keeps each host's
drvPath, so keep it unless the gate allows otherwise.

Last come the OS-level features that have no `enable` option and are not in
the `custom` bundle, in this order: `nix-core` (every host),
`system-defaults` (the Macs), `locale`,
`bluetooth`, `fonts` (every host but Nexus and InstallerISO), `kernel`, `apcupsd-multi` (Nexus), `nix-index`, `auto-deploy`
(every host but InstallerISO), `xcode` (NightSprings). A list option
merges the definitions of deeper modules first, and within one depth those
of later modules first. So these features' definitions merge after those of
every module at depth 2 (the bundle's members, the host's imports, nix-darwin's
own modules, `aurora`'s imports) and before those of every other feature.

## 6. `custom.host`

`lib/host.nix` declares `custom.host = { name; class; system; user; }`, a
read-only option. The builder adds, after the features:

1. `lib/host.nix` itself;
2. `{ custom.host = <the inventory entry's fields>; }`;
3. a module that, when the configuration has Home Manager
   (`options ? home-manager`, tested under `config`, since a module whose
   top-level shape depends on `options` recurses infinitely), adds
   `lib/host.nix` and `{ custom.host = config.custom.host; }` to
   `home-manager.sharedModules`.

So every system and every Home Manager user can read
`config.custom.host.name` (in Home Manager, `class` is the system's class).
Nothing may define it elsewhere. Use it instead of writing a host name or the
main user's name by hand.

A host's name comes from it: each NixOS host sets `networking.hostName =
config.custom.host.name` in its own files (`hosts/<Host>/networking.nix`, or
the host module on NightSprings-NixOS), and on the Macs the `auto-deploy`
module sets `services.comin.hostname` to it. `networking.hostName` stays in
the host's files rather than in a shared feature because the desk's
`locked.json` names the file that sets it (§3).

## 7. Where things live

| Path | Registers |
|---|---|
| `hosts/<Host>/default.nix` | `hosts.<Host>`, `flake.modules.<class>.<Host>` (the host's own module, which imports the rest of `hosts/<Host>/`), `<Host>-wiring`, and host-only features (`BrightFalls-disko`, `aurora`, `installer`) |
| `modules/nixos/*.nix`, `modules/darwin/*.nix` | one feature each, `flake.modules.nixos.<file>` / `flake.modules.darwin.<file>` |
| `modules/home-manager/*.nix` and its directories | `flake.modules.homeManager.<name>`; `bundles.nix` registers the per-user bundles (§11) |
| `modules/custom.nix` | the `custom` bundle of each class: the homeManager one holds the `custom.*` option modules every Home Manager user imports, in a fixed order; the nixos and darwin ones are empty |
| `modules/overlays.nix`, `modules/agenix.nix` | `overlays` and `agenix` for nixos and darwin |
| `modules/nix-core.nix` | `nix-core` for nixos and darwin: Nix settings, garbage collection, the attic cache and the remote builders (`custom.nix-core.*`) |
| `modules/fonts.nix` | `fonts` for nixos and darwin: Fira Code and `custom.fonts.extraPackages` |
| `modules/nix-index.nix` | `nix-index` for nixos and darwin: nix-index with the prebuilt database, and `custom.nix-index.comma` |
| `modules/auto-deploy.nix` | `auto-deploy` for nixos and darwin: comin pull deployments of the `deploy` branch (`custom.autoDeploy.*`, docs/auto-deploy-handbook.md) |
| `modules/openrouter.nix` | `openrouter` for nixos and darwin: the shared `openrouter.env` secret, owned by `custom.host.user` |
| `modules/ssh-mesh.nix` | `ssh-mesh` for nixos, darwin and homeManager: the SSH mesh (`lib/ssh-mesh.nix`, `docs/ssh-mesh-handbook.md`) as the host `custom.host.name`. The system halves add the homeManager half to `home-manager.users.<custom.host.user>` only |
| `modules/nixos/desk.nix`, `modules/home-manager/desk/` | `desk` for nixos and homeManager: the Hyprland session and its Quickshell shell (`modules/home-manager/desk/README.md`), with `desk-audio` and the CalDAV and weather secrets. The nixos half adds the homeManager half to `home-manager.users.<custom.host.user>` only, and writes its `locked.json` files there |
| `modules/home-manager.nix` | `home-manager`, `home-manager-aurora` (nixos) and `home-manager` (darwin): Home Manager inside the system, with `nvf`'s module and the homeManager `custom` bundle in `sharedModules` (on the Macs also mac-app-util's, `sleepmode` and `desk-wallpaper`) |
| `modules/darwin/mac-app-util.nix`, `modules/darwin/homebrew.nix` | the two Mac-only features; `homebrew` sets `nix-homebrew.user` to `custom.host.user` |
| `modules/outputs.nix` | `flake.checks`, `flake.apps`, `flake.formatter` |

`flake.*` is freeform: any top-level module can add an output. Check names
are CI attribute paths (`.github/workflows/pr-build.yml`); keep them.

The `custom.*` option modules left in the homeManager bundle have `enable`
options, and a user enables what they use: listing `custom` imports them all,
gated. A feature can leave the bundle and become a name hosts list on their
own (dropping its `enable` option), as every nixos and darwin one has, or,
for a Home Manager feature, a name users list (§11); the bundle's order is
then no longer that feature's order, which the gate decides on (§5).

## 8. How to add a feature

1. Create `modules/<class>/<name>.nix` (or a directory with `default.nix`, if
   it needs private files), and `git add` it:

   ```nix
   { inputs, ... }:
   {
     flake.modules.nixos.<name> =
       { config, lib, pkgs, ... }:
       {
         # an ordinary NixOS module
       };
   }
   ```

   A cross-class feature registers each class it has in the same file
   (`flake.modules.nixos.<name>`, `flake.modules.darwin.<name>`,
   `flake.modules.homeManager.<name>`).
   A Home Manager half that only the host's main user should get is added
   by the system half, as `modules/ssh-mesh.nix` does:
   `home-manager.users.${config.custom.host.user}.imports = modulesFor
   "homeManager" [ "<name>" ];` (`modulesFor` by closure, §2). It then sits
   in that user's modules, not in `sharedModules`, so its `home.packages`
   merge in a different place than a bundle's.
2. Add `"<name>"` to the `features` of each host that should have it, at the
   position its module order needs; or, for a Home Manager feature, to the list
   of each user that should have it (§11).
3. Run the gate (§10) and the host's eval or build.

A feature that writes into another feature's options unguarded only
evaluates where the target is also imported. desk writes
`custom.fonts.extraPackages`, so it imports `fonts` itself
(`imports = modulesFor "nixos" [ … "fonts" ]`; a host that also lists fonts
gets it once, §4); it also writes, for its user,
`custom.herdr.workbench.claudeLimitsFile.enable`, so every desk user lists
herdr. herdr guards its writes into
`custom.claude-code`, since a herdr user need not list claude-code (§11).

## 9. How to add a host

1. `hosts/<Host>/default.nix` with the inventory entry, the host's own module
   and its wiring:

   ```nix
   {
     hosts.<Host> = {
       system = "x86_64-linux";
       features = [ "overlays" "custom" "<Host>" "<Host>-wiring" "agenix" "home-manager" ];
     };

     flake.modules.nixos.<Host> =
       { config, pkgs, ... }:
       {
         imports = [ ./hardware.nix ];
         # host settings, custom.X.enable = true; …
       };

     flake.modules.nixos.<Host>-wiring = {
       nixpkgs.overlays = [ (import ../../overlays/<host>.nix) ];
       home-manager.users.<user> = import ./users/<user>;  # or a feature list, §11
       age.secrets."<host>/attic-netrc".file = ../../secrets/<host>/attic-netrc.age;
     };
   }
   ```

2. Its entry in `lib/ssh-mesh.nix` (or `inMesh = false`), and in
   `lib/host-kinds.nix` (a Mac needs `darwin = true` there, or `class =
   "darwin"` in the entry).
3. Its secrets in `secrets/secrets.nix`.
4. CI: the host matrices in `.github/workflows/`.

## 10. The gate: `scripts/eval-gate.sh`

```bash
scripts/eval-gate.sh <base-ref>            # strict
scripts/eval-gate.sh --content <base-ref>  # content
scripts/eval-gate.sh --jobs 2 <base-ref>   # fewer parallel evaluations (default 4)
```

It evaluates the working tree (as a flake: tracked and staged files only; it
warns about untracked `.nix` files) and `<base-ref>` (checked out in a
temporary worktree, removed afterwards), and prints a unified diff, base on
the left. It exits 0 only if nothing differs and nothing failed to evaluate.
Base results are cached in `${XDG_CACHE_HOME:-~/.cache}/eval-gate/`, keyed by
the base commit, the mode and the script's own hash. A strict run takes
about a minute on BrightFalls with a warm store.

**Strict** (default) compares derivation paths:

- the toplevel of every `nixosConfigurations` and `darwinConfigurations`
  entry. Darwin is evaluated with `system.configurationRevision` pinned
  (through `extendModules`), since it embeds the git revision and changes on
  every commit. InstallerISO is evaluated `--impure` with
  `ATTIC_NETRC_FILE` pointing at a dummy netrc the script writes; the other
  configurations are pure (impure evaluation of NightSprings-NixOS reads
  `/boot/vendorfw`);
- every check on every system (names enumerated, not listed);
- every app's `program` and every formatter.

Use strict for every refactor that should change nothing. A strict pass
means the built systems are bit-identical.

**Content** (`--content`) is for a change that must reorder a list (moving a
module to another depth, splitting a bundle) and so cannot keep drvPaths. It
compares, per configuration, one line per element:

- sorted `environment.systemPackages` names;
- sorted `home.packages` names per Home Manager user;
- the attribute names of `systemd.services`, `launchd.agents`,
  `launchd.daemons`, `programs.ssh.knownHosts`, and each user's
  `systemd.user.services` and `launchd.agents`.

Duplicates are kept, so a module included twice shows. Content mode does not
compare checks, and it does not see the contents of generated files; for the
files a change touches, compare them by hand, e.g.:

```bash
git worktree add --detach "$tmp/base" <base-ref>
attr='nixosConfigurations.<Host>.config.environment.etc."<file>".text'
nix eval --raw "$tmp/base#$attr" >old
nix eval --raw ".#$attr" >new
diff old new
git worktree remove "$tmp/base"
```

and for Home Manager files `…config.home-manager.users.<user>.home.file."<path>".text`
(or `.source` for a store path, then diff the files). CI's closure diff
(`dix`, on pull requests) shows package changes too. A commit gated on
content says so, and why, in its message.

## 11. Home Manager users: the features each one lists

A Home Manager feature is enabled for a user by listing it for that user; a
user who does not list it does not import it, so its options are not even
declared there. Each user's list lives next to the user in the host's
`<Host>-wiring` module (`hosts/<Host>/default.nix`, whose top-level function
takes `lib` and `modulesFor`):

```nix
flake.modules.nixos.<Host>-wiring = {
  home-manager.users.<user> = lib.mkMerge (
    modulesFor "homeManager" [
      "matteo-desktop"
      "phone-scrcpy"
    ]
    ++ [ (import ./users/<user>) ]
  );
};
```

A user who lists nothing keeps `home-manager.users.<user> = import
./users/<user>;`. Every user has a list of their own, also where a host has
several users (CauldronLake).

**Why `lib.mkMerge`.** Each element becomes its own definition of
`home-manager.users.<user>`, and Home Manager wraps every definition once, so
the features sit at the same depth as the user's own module and as the
members of the homeManager `custom` bundle (a `sharedModules` entry whose
`imports` are its members). Writing `home-manager.users.<user>.imports =
modulesFor … ++ [ ./users/<user> ]` puts the features and the user's module
one level deeper, which reorders list merges (§3): it changed the toplevel of
every host it was tried on. The user's module stays `(import ./users/<user>)`,
a value, not a path, for the same reason.

**Order.** A user's features merge after everything in `sharedModules` (the
`custom` bundle, nvf's module, mac-app-util's, `sleepmode`, `desk-wallpaper`)
and before the user's own module, so their contributions to a list or a
`lines` option (`home.packages`, `programs.zsh.initContent`, …) follow those
of Home Manager's own modules: dracula's `EZA_COLORS` export follows Home
Manager's prompt and hook lines in `.zshrc`. Among themselves they keep the
order of the `order` list in `modules/home-manager/bundles.nix`, which
bundles apply. A feature listed beside a bundle comes after all of the
bundle's (`phone-scrcpy` on BrightFalls: no list it writes to changes
order); a change of order is gated on content (§10).

**Bundles of features.** Features and settings several users share are
registered under one name, in `modules/home-manager/bundles.nix`, and listed
like a feature:

| Bundle | Users | Holds |
|---|---|---|
| `matteo-cli` | matteo on CauldronLake | zsh, starship, release-check |
| `matteo-dev` | matteo on Nexus | `matteo-cli`'s, dracula, git, atuin, shell-tools, nvf, claude-code, codex, opencode, herdr; dracula's eza, fzf and bat themes, git commit signing |
| `matteo-desktop` | matteo on BrightFalls, NightSprings, NightSprings-NixOS; matteo.pacini on WorkLaptop | `matteo-dev`'s, firefox, nushell, mpv, ghostty, hex; nvimdiff as git's diff and merge tool, zsh's suggestion aliases, jellyfin-mpv-shim |
| `matteo-darwin` | the two Mac users, beside `matteo-desktop` | settings only: the Darwin aliases of zsh and nushell, dracula's Xcode theme |

Each of the first three is whole, a superset of the one before, so a user
lists exactly one. Values that differ per host (atuin's sync address, the
signing key, packages, herdr's options) stay in the user's own files;
debora has her own list. A feature only one user has is listed beside the
bundle (`phone-scrcpy` on BrightFalls).

A bundle is
`flake.modules.homeManager.<bundle> = lib.mkMerge (modulesFor "homeManager" [ … ] ++ [ settings ]);`:
`lib.mkMerge`, not `imports`, so the members splice in flat (§3) at the
position a direct listing would give them. `bundles.nix` splices features in
one fixed order (its `order` list, the old `custom` bundle's), so a user's
features keep their relative order whichever bundle brings them; a new
feature must be added there. A feature or a keyed settings module reached
twice, directly and through a bundle, is included once (§4).
`flake.modules.<class>` is `lazyAttrsOf` for this: a name defined from other
names would otherwise need every name merged first, itself included.

**Is feature X present.** From another Home Manager module, test something
the feature declares or always sets, under `config` (a module whose top-level
shape depends on `options` recurses infinitely):

- an option it declares: `options ? dracula`,
  `options.programs.firefox ? customization`, `options.custom ? <name>`;
- a value it always sets: firefox sets `programs.firefox.enable = true` and
  nothing else does, so `dracula.firefox` tests
  `config.programs.firefox.enable`. A feature that declares no options
  (codex) can only be tested this way: herdr tests
  `config.programs.codex.enable`.

A module that writes into the options of a feature its user may not list
must guard the write the same way, e.g.
`config = lib.optionalAttrs (options ? dracula) { dracula.bat.enable = true; };`.
A false `mkIf` is not enough: a definition of an option that does not exist
fails whatever its condition (herdr's writes into `custom.claude-code`,
`modules/home-manager/herdr/core.nix`).
From the system, read the user's configuration:
`config.home-manager.users.<user>.programs.firefox.enable`.
