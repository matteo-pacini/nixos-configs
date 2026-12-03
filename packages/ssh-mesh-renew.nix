{
  lib,
  writers,
  coreutils,
  openssh,
}:

(writers.writeNuBin "ssh-mesh-renew" {
  makeWrapperArgs = [
    "--prefix"
    "PATH"
    ":"
    (lib.makeBinPath [
      coreutils
      openssh
    ])
  ];
} ./ssh-mesh-renew.nu).overrideAttrs
  (old: {
    meta = old.meta // {
      description = "Rotate this host's SSH mesh key and renew its user certificate";
    };
  })
