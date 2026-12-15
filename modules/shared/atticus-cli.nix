# Run any atticus client subcommand against the self-hosted cache,
# authenticating with the agenix netrc token. The login is ephemeral: it
# writes no client config, and its private copy of the token is removed
# on exit.
#
# e.g.: atticus-cli cache info main
#       atticus-cli cache configure main --upstream-cache-key-name noop
#
# Shared by the NixOS and Darwin nix-core modules; exposed on hosts
# with custom.nix-core.atticusCache wired up.
{ pkgs, netrcFile }:
let
  atticus = import ../../lib/atticus-cache.nix;
in
pkgs.writeShellApplication {
  name = "atticus-cli";
  runtimeInputs = [
    pkgs.atticus-client
    pkgs.gawk
  ];
  text = ''
    if [ "$#" -lt 1 ]; then
      echo "usage: atticus-cli <atticus-subcommand>..." >&2
      echo "e.g.:  atticus-cli cache info ${atticus.cache}" >&2
      exit 64
    fi
    if [ "$(id -u)" -ne 0 ]; then
      echo "must run as root: the atticus token is root-readable only" >&2
      exit 1
    fi
    # The token goes in on stdin: an argument would show in every user's ps.
    # Assigned first, so a failed login stops the script instead of
    # eval-ing nothing.
    setup=$(awk '/^password/ { print $2 }' "${toString netrcFile}" \
      | atticus login --ephemeral nexus ${atticus.endpoint} -)
    eval "$setup"
    trap 'rm -rf "$ATTICUS_EPHEMERAL_DIR"' EXIT
    atticus "$@"
  '';
}
