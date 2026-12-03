{
  lib,
  writers,
  writeText,
  coreutils,
  openssh,
  util-linux,
  # Path to the CA private key, readable by the signing user.
  caKey,
  # Public keys of the CAs whose certs callers may authenticate with.
  trustedCaKeys,
  # Attrset: source key ID -> list of cert principals.
  principals,
  # Key types the signer certifies (userKeyTypes in lib/ssh-mesh.nix).
  userKeyTypes,
}:

(writers.writeNuBin "ssh-mesh-sign" {
  makeWrapperArgs = [
    "--prefix"
    "PATH"
    ":"
    (lib.makeBinPath [
      coreutils
      openssh
      util-linux
    ])
    "--set"
    "MESH_CA_KEY"
    caKey
    "--set"
    "MESH_TRUSTED_CAS"
    (writeText "ssh-mesh-trusted-cas.pub" (lib.concatLines trustedCaKeys))
    "--set"
    "MESH_PRINCIPALS"
    (writeText "ssh-mesh-principals.json" (builtins.toJSON principals))
    "--set"
    "MESH_USER_KEY_TYPES"
    (lib.concatStringsSep "," userKeyTypes)
  ];
} ./ssh-mesh-sign.nu).overrideAttrs
  (old: {
    meta = old.meta // {
      description = "Sign SSH mesh user certificates (ForceCommand for the sshca user)";
    };
  })
