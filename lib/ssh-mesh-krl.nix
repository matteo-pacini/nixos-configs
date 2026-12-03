# OpenSSH key revocation list for the mesh CAs, built from
# revokedKeyIds in lib/ssh-mesh.nix. Used as sshd's RevokedKeys; an empty
# list yields a valid empty KRL, so the setting never needs to be toggled.
{
  lib,
  runCommand,
  writeText,
  openssh,
}:
let
  mesh = import ./ssh-mesh.nix;
in
runCommand "ssh-mesh-revoked.krl"
  {
    nativeBuildInputs = [ openssh ];
    spec = builtins.concatStringsSep "" (map (id: "id: ${id}\n") mesh.revokedKeyIds);
    passAsFile = [ "spec" ];
  }
  ''
    # A key ID revocation applies only to certs from the CA given with -s,
    # so the list repeats it under every trusted CA.
    ssh-keygen -k -f "$out" /dev/null
    for ca in ${lib.escapeShellArgs (map (k: writeText "ssh-mesh-ca.pub" k) mesh.trustedCaKeys)}; do
      ssh-keygen -k -u -f "$out" -s "$ca" "$specPath"
    done
  ''
