{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.custom.sshMesh;
  mesh = import ../../lib/ssh-mesh.nix;
  inherit (config.custom.host) name;
  self = mesh.hosts.${name};
  isDestination = lib.any (src: lib.elem name mesh.allow.${src}) (lib.attrNames mesh.allow);
in
{
  options.custom.sshMesh.enable = lib.mkEnableOption "SSH mesh for custom.host.name: user CA trust, pinned mesh host keys, sshd on a mesh destination, and the main user's host blocks and certificate renewal (modules/home-manager/ssh.nix)";

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        programs.ssh.knownHosts = lib.mapAttrs (_: h: {
          # known_hosts writes port 22 as a bare name and others as [name]:port.
          hostNames = map (n: if h.port == 22 then n else "[${n}]:${toString h.port}") (
            [ h.lan ] ++ lib.optional (h ? tailscale) h.tailscale
          );
          publicKey = h.hostKey;
        }) (lib.filterAttrs (_: h: h ? lan) mesh.hosts);
      }
      (lib.mkIf isDestination {
        services.openssh = {
          enable = true;
          ports = [ self.port ];
          # Aurora (NightSprings-NixOS) defaults this to false.
          openFirewall = true;
          # Global directives must go in settings: extraConfig may end in a Match
          # block (Nexus), which would capture anything rendered after it.
          settings = {
            PermitRootLogin = "no";
            PasswordAuthentication = false;
            # NixOS defaults this to true, which lets PAM prompt for a password.
            # A host's initrd sshd (BrightFalls' LUKS unlock) has its own config.
            KbdInteractiveAuthentication = false;
            TrustedUserCAKeys = "${pkgs.writeText "ssh-mesh-ca.pub" (lib.concatLines mesh.trustedCaKeys)}";
            # The path users.users.<u>.openssh.authorizedPrincipals writes to.
            AuthorizedPrincipalsFile = "/etc/ssh/authorized_principals.d/%u";
            RevokedKeys = "${pkgs.callPackage ../../lib/ssh-mesh-krl.nix { }}";
          };
        };
        users.users.${self.user}.openssh.authorizedPrincipals = [ self.principal ];
      })
    ]
  );
}
