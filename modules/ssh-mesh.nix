# The SSH mesh (lib/ssh-mesh.nix) on a host that lists `ssh-mesh`, as the host
# named by custom.host.name. The system half pins the mesh's host keys and, on
# a destination, trusts the user CA; it gives the Home Manager half (host
# blocks and daily certificate renewal) to custom.host.user only.
{ modulesFor, ... }:
let
  mesh = import ../lib/ssh-mesh.nix;

  knownHosts =
    lib:
    lib.mapAttrs (_: h: {
      # known_hosts writes port 22 as a bare name and others as [name]:port.
      hostNames = map (n: if h.port == 22 then n else "[${n}]:${toString h.port}") (
        [ h.lan ] ++ lib.optional (h ? tailscale) h.tailscale
      );
      publicKey = h.hostKey;
    }) (lib.filterAttrs (_: h: h ? lan) mesh.hosts);

  isDestination =
    lib: host: lib.any (src: lib.elem host mesh.allow.${src}) (lib.attrNames mesh.allow);
in
{
  flake.modules.nixos.ssh-mesh =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      self = mesh.hosts.${config.custom.host.name};
    in
    {
      config = lib.mkMerge [
        {
          programs.ssh.knownHosts = knownHosts lib;
          home-manager.users.${config.custom.host.user}.imports = modulesFor "homeManager" [ "ssh-mesh" ];
        }
        (lib.mkIf (isDestination lib config.custom.host.name) {
          # Global directives must go in settings: extraConfig may end in a Match
          # block (Nexus), which would capture anything rendered after it.
          services.openssh.settings = {
            TrustedUserCAKeys = "${pkgs.writeText "ssh-mesh-ca.pub" mesh.caPublicKey}";
            # The path users.users.<u>.openssh.authorizedPrincipals writes to.
            AuthorizedPrincipalsFile = "/etc/ssh/authorized_principals.d/%u";
            RevokedKeys = "${pkgs.callPackage ../lib/ssh-mesh-krl.nix { }}";
          };
          users.users.${self.user}.openssh.authorizedPrincipals = [ self.principal ];
        })
      ];
    };

  flake.modules.darwin.ssh-mesh =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      self = mesh.hosts.${config.custom.host.name};
    in
    {
      config = lib.mkMerge [
        {
          programs.ssh.knownHosts = knownHosts lib;
          home-manager.users.${config.custom.host.user}.imports = modulesFor "homeManager" [ "ssh-mesh" ];
        }
        (lib.mkIf (isDestination lib config.custom.host.name) {
          services.openssh.enable = true;
          environment.etc."ssh/authorized_principals.d/${self.user}".text = self.principal + "\n";
          # Apple's sshd allows password login by default; mesh logins are cert-only.
          services.openssh.extraConfig = ''
            TrustedUserCAKeys ${pkgs.writeText "ssh-mesh-ca.pub" mesh.caPublicKey}
            # Not AuthorizedPrincipalsFile: /etc entries are symlinks into the
            # group-writable /nix/store, which StrictModes rejects. Same
            # workaround nix-darwin uses for AuthorizedKeysCommand.
            AuthorizedPrincipalsCommand /bin/cat /etc/ssh/authorized_principals.d/%u
            AuthorizedPrincipalsCommandUser _sshd
            RevokedKeys ${pkgs.callPackage ../lib/ssh-mesh-krl.nix { }}
            PasswordAuthentication no
            KbdInteractiveAuthentication no
          '';
        })
      ];
    };

  flake.modules.homeManager.ssh-mesh =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      host = config.custom.host.name;
      lanOnly = mesh.hosts.${host}.lanOnly or false;
      # Tailscale first, LAN fallback. The Match block is ordered before the Host
      # block and ssh keeps the first HostName it sees, so the Tailscale name wins
      # whenever its sshd port answers within 2 s; otherwise the LAN name applies.
      meshHostBlocks =
        name: h: user:
        {
          ${name} = {
            HostName = h.lan;
            User = user;
            IdentityFile = "~/.ssh/mesh";
            Port = toString h.port;
          };
        }
        // lib.optionalAttrs (!lanOnly && h ? tailscale) {
          "${name}-tailscale" = lib.hm.dag.entryBefore [ name ] {
            header = "Match host ${name} exec \"${lib.getExe' pkgs.netcat "nc"} -z -w 2 ${h.tailscale} ${toString h.port} >/dev/null 2>&1\"";
            HostName = h.tailscale;
          };
        };
    in
    {
      programs.ssh.settings = lib.mkMerge (
        map (
          dest: meshHostBlocks mesh.hosts.${dest}.principal mesh.hosts.${dest} mesh.hosts.${dest}.user
        ) mesh.allow.${host}
        ++ [ (meshHostBlocks "mesh-ca" mesh.hosts.${mesh.signer} "sshca") ]
      );

      home.packages = [ pkgs.ssh-mesh-renew ];

      systemd.user.services.ssh-mesh-renew = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
        Unit.Description = "Renew SSH mesh certificate";
        Service = {
          Type = "oneshot";
          ExecStart = lib.getExe pkgs.ssh-mesh-renew;
        };
      };
      systemd.user.timers.ssh-mesh-renew = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
        Unit.Description = "Renew SSH mesh certificate";
        Timer = {
          OnCalendar = "daily";
          Persistent = true;
          RandomizedDelaySec = "1h";
        };
        Install.WantedBy = [ "timers.target" ];
      };

      launchd.agents.ssh-mesh-renew = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        enable = true;
        config = {
          ProgramArguments = [ (lib.getExe pkgs.ssh-mesh-renew) ];
          RunAtLoad = true;
          StartCalendarInterval = [
            {
              Hour = 12;
              Minute = 0;
            }
          ];
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/ssh-mesh-renew.log";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/ssh-mesh-renew.log";
        };
      };
    };
}
