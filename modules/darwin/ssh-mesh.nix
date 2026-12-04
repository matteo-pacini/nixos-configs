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
  options.custom.sshMesh.pqOnlyKex = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = ''
      On a mesh destination, have sshd offer only the hybrid post-quantum key
      exchanges in lib/ssh-mesh.nix (pqKexAlgorithms). A client offering none
      of them fails at key exchange, before authentication.
    '';
  };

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
        services.openssh.enable = true;
        # nix-darwin's default list (the keys macOS generates) plus ECDSA
        # P-384; Apple's own ECDSA key is P-256. Activation generates any
        # missing key, as root. A HostKey whose file is missing only makes
        # Apple's sshd log "Unable to load host key"; it still starts.
        services.openssh.hostKeys = [
          {
            type = "rsa";
            path = "/etc/ssh/ssh_host_rsa_key";
          }
          {
            type = "ecdsa";
            path = "/etc/ssh/ssh_host_ecdsa_key";
          }
          {
            type = "ed25519";
            path = "/etc/ssh/ssh_host_ed25519_key";
          }
          {
            type = "ecdsa";
            bits = 384;
            path = "/etc/ssh/ssh_host_ecdsa384_key";
          }
        ];
        environment.etc."ssh/authorized_principals.d/${self.user}".text = self.principal + "\n";
        # Apple's sshd allows password login by default; mesh logins are cert-only.
        services.openssh.extraConfig = ''
          TrustedUserCAKeys ${pkgs.writeText "ssh-mesh-ca.pub" (lib.concatLines mesh.trustedCaKeys)}
          # Not AuthorizedPrincipalsFile: /etc entries are symlinks into the
          # group-writable /nix/store, which StrictModes rejects. Same
          # workaround nix-darwin uses for AuthorizedKeysCommand.
          AuthorizedPrincipalsCommand /bin/cat /etc/ssh/authorized_principals.d/%u
          AuthorizedPrincipalsCommandUser _sshd
          RevokedKeys ${pkgs.callPackage ../../lib/ssh-mesh-krl.nix { }}
          PasswordAuthentication no
          KbdInteractiveAuthentication no
        '';
      })
      # Not extraConfig: sshd keeps the first value it reads for a keyword, and
      # Apple's 100-macos.conf, which sorts before 100-nix-darwin.conf,
      # includes /etc/ssh/crypto.conf and its KexAlgorithms.
      (lib.mkIf (isDestination && cfg.pqOnlyKex) {
        environment.etc."ssh/sshd_config.d/050-pq-kex.conf".text = ''
          KexAlgorithms ${lib.concatStringsSep "," mesh.pqKexAlgorithms}
        '';
      })
    ]
  );
}
