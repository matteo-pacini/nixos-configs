{
  lib,
  writers,
  coreutils,
  gh,
  git,
  gnused,
  openssh,
}:

(writers.writeNuBin "rotate-github-key" {
  # sudo and nixos-rebuild/darwin-rebuild are intentionally taken from the
  # user's PATH, not pinned here.
  makeWrapperArgs = [
    "--prefix"
    "PATH"
    ":"
    (lib.makeBinPath [
      coreutils
      gh
      git
      gnused
      openssh
    ])
  ];
} ./rotate-github-key.nu).overrideAttrs
  (old: {
    meta = old.meta // {
      description = "Rotate this host's GitHub SSH key (auth + signing) and update nixos-configs";
    };
  })
