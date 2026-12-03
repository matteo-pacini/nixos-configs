{
  lib,
  writeShellApplication,
  writeText,
  coreutils,
  gnugrep,
  gnused,
  jq,
  openssh,
  util-linux,
  # Path to the CA private key, readable by the signing user.
  caKey,
  # Public keys of the CAs whose certs callers may authenticate with.
  trustedCaKeys,
  # Attrset: source key ID -> list of cert principals.
  principals,
}:

writeShellApplication {
  name = "ssh-mesh-sign";
  runtimeInputs = [
    coreutils
    gnugrep
    gnused
    jq
    openssh
    util-linux
  ];
  runtimeEnv = {
    MESH_CA_KEY = caKey;
    MESH_TRUSTED_CAS = writeText "ssh-mesh-trusted-cas.pub" (lib.concatLines trustedCaKeys);
    MESH_PRINCIPALS = writeText "ssh-mesh-principals.json" (builtins.toJSON principals);
  };
  text = builtins.readFile ./ssh-mesh-sign.sh;
  meta.description = "Sign SSH mesh user certificates (ForceCommand for the sshca user)";
}
