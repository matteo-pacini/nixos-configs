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
  meshHostNames = lib.concatLists (
    lib.mapAttrsToList (_: h: [ h.lan ] ++ lib.optional (h ? tailscale) h.tailscale) (
      lib.filterAttrs (_: h: h ? lan) mesh.hosts
    )
  );
  caKeysFile = pkgs.writeText "ssh-mesh-ca.pub" (lib.concatLines mesh.trustedCaKeys);
  krl = pkgs.callPackage ../../lib/ssh-mesh-krl.nix { };
in
{
  options.custom.sshMesh.enable = lib.mkEnableOption "SSH mesh for custom.host.name: user CA trust, pinned mesh host keys, sshd on a mesh destination, and the main user's host blocks and certificate renewal (modules/home-manager/ssh.nix)";
  options.custom.sshMesh.pqOnlyKex = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = ''
      On a mesh destination, have sshd offer only the hybrid post-quantum key
      exchanges in lib/ssh-mesh.nix (pqKexAlgorithms). A client offering none
      of them fails at key exchange, before authentication. The initrd sshd
      (boot.initrd.network.ssh) copies services.openssh.settings.KexAlgorithms,
      so it follows this too.
    '';
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        programs.ssh.knownHosts =
          let
            # known_hosts writes port 22 as a bare name and others as [name]:port.
            endpoint = port: n: if port == 22 then n else "[${n}]:${toString port}";
            # One entry per key, as an entry's publicKey holds a single key.
            pins =
              entry: hostNames:
              map (
                k:
                lib.nameValuePair "${entry}-${lib.head (lib.splitString " " k)}" {
                  inherit hostNames;
                  publicKey = k;
                }
              );
            hostPins =
              name: h:
              pins name (map (endpoint h.port) ([ h.lan ] ++ lib.optional (h ? tailscale) h.tailscale)) h.hostKeys
              # The initrd sshd is reached on the lan name only (ProxyJump for
              # the tailnet), on its own port, so its keys never match the
              # booted system's endpoints.
              ++ lib.optionals (h ? initrd) (
                pins "${name}-initrd" [ (endpoint h.initrd.port h.lan) ] h.initrd.hostKeys
              );
          in
          lib.listToAttrs (
            lib.concatLists (lib.mapAttrsToList hostPins (lib.filterAttrs (_: h: h ? lan) mesh.hosts))
          );
        # root (nix-daemon reaching remote builders, modules/shared/mesh-builder.nix)
        # uses mesh hosts' lan/tailscale names and has no Home Manager ssh
        # config, so the system ssh_config restricts host key types for them.
        programs.ssh.extraConfig = ''
          Host ${lib.concatStringsSep " " meshHostNames}
            HostKeyAlgorithms ${lib.concatStringsSep "," mesh.hostKeyAlgorithms.linux}
          # Ends the Host block, so config appended after it stays unconditional.
          Match all
        '';
      }
      (lib.mkIf isDestination {
        services.openssh = {
          enable = true;
          ports = [ self.port ];
          # Aurora (NightSprings-NixOS) defaults this to false.
          openFirewall = true;
          # nixpkgs' default list plus ECDSA P-384, which Apple's OpenSSH 10.5
          # (both Macs' clients) can verify; it has no ML-DSA. Setting this
          # replaces the default, so the default's keys are listed again.
          # sshd-keygen creates any missing key before sshd starts. Not
          # ssh_host_ecdsa_key: a P-256 key left there would be kept, as
          # sshd-keygen skips a path that holds a key.
          hostKeys = [
            {
              type = "rsa";
              bits = 4096;
              path = "/etc/ssh/ssh_host_rsa_key";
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
            {
              type = "mldsa44-ed25519";
              path = "/etc/ssh/ssh_host_mldsa44_ed25519_key";
            }
          ];
          # Global directives must go in settings: extraConfig may end in a Match
          # block (Nexus), which would capture anything rendered after it.
          settings = {
            PermitRootLogin = "no";
            PasswordAuthentication = false;
            # NixOS defaults this to true, which lets PAM prompt for a password.
            # A host's initrd sshd (BrightFalls' LUKS unlock) has its own config.
            KbdInteractiveAuthentication = false;
            TrustedUserCAKeys = "${caKeysFile}";
            # The path users.users.<u>.openssh.authorizedPrincipals writes to.
            AuthorizedPrincipalsFile = "/etc/ssh/authorized_principals.d/%u";
            RevokedKeys = "${krl}";
            KexAlgorithms = lib.mkIf cfg.pqOnlyKex mesh.pqKexAlgorithms;
          };
        };
        users.users.${self.user}.openssh.authorizedPrincipals = [ self.principal ];
      })
      # The initrd sshd (remote LUKS unlock) accepts the same certs as the main
      # sshd, for root. Its files are placed at fixed /etc/ssh paths in the
      # initrd (systemd stage 1, boot.initrd.systemd.contents), so the config
      # names no store paths.
      (lib.mkIf (isDestination && config.boot.initrd.network.ssh.enable) {
        boot.initrd.systemd.contents = {
          "/etc/ssh/ssh-mesh-ca.pub".source = caKeysFile;
          "/etc/ssh/authorized_principals.d/root".text = self.principal + "\n";
          "/etc/ssh/ssh-mesh-revoked.krl".source = krl;
        };
        boot.initrd.network.ssh.extraConfig = ''
          TrustedUserCAKeys /etc/ssh/ssh-mesh-ca.pub
          AuthorizedPrincipalsFile /etc/ssh/authorized_principals.d/%u
          RevokedKeys /etc/ssh/ssh-mesh-revoked.krl
        '';
      })
    ]
  );
}
