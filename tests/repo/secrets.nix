# Errors in the agenix wiring, as a list of strings (empty when it is sound):
# - every age.secrets.<name>.file in hosts/<Host>/secrets.nix has an entry in
#   secrets/secrets.nix that includes the host's recipient (lib/ssh-mesh.nix:
#   ageKey, or hostKey for a host without one), so the host can decrypt it;
# - no entry mixes post-quantum and ssh recipients, which age refuses;
# - every secrets/*/*.age file has an entry, and every entry a file.
{ lib, src }:
let
  mesh = (import (src + "/lib/ssh-mesh.nix")).hosts;
  entries = import (src + "/secrets/secrets.nix");
  secretsDir = toString (src + "/secrets") + "/";

  hostsWithSecrets = lib.filter (h: builtins.pathExists (src + "/hosts/${h}/secrets.nix")) (
    lib.attrNames (lib.filterAttrs (_: t: t == "directory") (builtins.readDir (src + "/hosts")))
  );

  hostErrors =
    host:
    let
      decl = import (src + "/hosts/${host}/secrets.nix");
      secrets = decl.age.secrets or { };
      recipient = mesh.${host}.ageKey or (mesh.${host}.hostKey or null);
      check =
        name: s:
        let
          rel = lib.removePrefix secretsDir (toString s.file);
          where = "hosts/${host}/secrets.nix: age.secrets.\"${name}\" reads secrets/${rel}";
        in
        if !(entries ? ${rel}) then
          [ "${where}, which has no entry in secrets/secrets.nix" ]
        else if recipient == null then
          [ "${where}, but ${host} has no ageKey or hostKey in lib/ssh-mesh.nix" ]
        else if !(lib.elem recipient entries.${rel}.publicKeys) then
          [
            "${where}, which is not encrypted to ${host} (its ${
              if mesh.${host} ? ageKey then "ageKey" else "hostKey"
            } in lib/ssh-mesh.nix)"
          ]
        else
          [ ];
    in
    if !(builtins.isAttrs decl) then
      [ "hosts/${host}/secrets.nix must be a plain attribute set (this check imports it)" ]
    else
      lib.concatLists (lib.mapAttrsToList check secrets);

  mixed = lib.filter (
    rel:
    let
      keys = entries.${rel}.publicKeys;
      pq = lib.filter (lib.hasPrefix "age1pq") keys;
    in
    pq != [ ] && pq != keys
  ) (lib.attrNames entries);

  onDisk = lib.concatLists (
    lib.mapAttrsToList (
      dir: type:
      lib.optionals (type == "directory") (
        map (f: "${dir}/${f}") (
          lib.filter (lib.hasSuffix ".age") (lib.attrNames (builtins.readDir (src + "/secrets/${dir}")))
        )
      )
    ) (builtins.readDir (src + "/secrets"))
  );
in
lib.concatMap hostErrors hostsWithSecrets
++ map (
  rel: "secrets/secrets.nix: ${rel} mixes post-quantum and ssh recipients, which age refuses"
) mixed
++ map (rel: "secrets/${rel} has no entry in secrets/secrets.nix") (
  lib.subtractLists (lib.attrNames entries) onDisk
)
++ map (rel: "secrets/secrets.nix: ${rel} has no file in secrets/") (
  lib.subtractLists onDisk (lib.attrNames entries)
)
