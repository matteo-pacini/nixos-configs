# Push one or more store-path closures to the self-hosted atticus cache,
# authenticating with the agenix netrc token. The login is ephemeral: it
# writes no client config, and its private copy of the token is removed
# on exit.
#
# Shared by the NixOS and Darwin nix-core modules; exposed on hosts
# with custom.nix-core.atticusCache wired up.
{ pkgs, netrcFile }:
let
  atticus = import ../../lib/atticus-cache.nix;
in
pkgs.writeShellApplication {
  name = "atticus-push-closure";
  runtimeInputs = [
    pkgs.atticus-client
    pkgs.gawk
  ];
  text = ''
    if [ "$#" -lt 2 ]; then
      echo "usage: atticus-push-closure <cache> <store-path>..." >&2
      echo "e.g.:  atticus-push-closure ${atticus.cache} /run/current-system" >&2
      exit 64
    fi
    cache=$1
    shift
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
    atticus push "$cache" "$@"
  '';
}
