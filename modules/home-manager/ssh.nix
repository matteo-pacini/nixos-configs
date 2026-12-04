{
  config,
  osConfig,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.custom.ssh;
  mesh = import ../../lib/ssh-mesh.nix;
  meshHost = config.custom.host.name;
  # The system's custom.sshMesh, for its main user only.
  meshEnable =
    (osConfig.custom.sshMesh.enable or false) && config.home.username == config.custom.host.user;
  lanOnly = mesh.hosts.${meshHost}.lanOnly or false;
  pqKex = lib.concatStringsSep "," mesh.pqKexAlgorithms;
  hostKeyAlgs = lib.concatStringsSep "," (
    if pkgs.stdenv.hostPlatform.isDarwin then
      mesh.hostKeyAlgorithms.darwin
    else
      mesh.hostKeyAlgorithms.linux
  );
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
        KexAlgorithms = pqKex;
        HostKeyAlgorithms = hostKeyAlgs;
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
  options.custom.ssh = {
    enable = lib.mkEnableOption "SSH configuration";
    addKeysToAgent = lib.mkOption {
      type = lib.types.str;
      default = "no";
      description = "Whether to add keys to the SSH agent";
    };
    identitiesOnly = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Only use identity files explicitly configured";
    };
    extraConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Extra SSH config lines";
    };
    brightfalls.initrd = lib.mkEnableOption "BrightFalls initrd (LUKS unlock) SSH blocks, using the mesh key and certificate";
    github = {
      enable = lib.mkEnableOption "GitHub SSH host block";
      identityFile = lib.mkOption {
        type = lib.types.str;
        default = "~/.ssh/github";
        description = "Path to GitHub identity file";
      };
    };
    extraSettings = lib.mkOption {
      type = lib.types.attrsOf lib.types.attrs;
      default = { };
      description = "Additional SSH `programs.ssh.settings` blocks (directives written directly, no `extraOptions` wrapper).";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        programs.ssh = {
          enable = true;
          enableDefaultConfig = false;
          settings."*" = {
            ForwardAgent = false;
            AddKeysToAgent = cfg.addKeysToAgent;
            Compression = true;
            ServerAliveInterval = 0;
            ServerAliveCountMax = 3;
            HashKnownHosts = false;
            UserKnownHostsFile = "~/.ssh/known_hosts";
            ControlMaster = "no";
            ControlPath = "~/.ssh/master-%r@%n:%p";
            ControlPersist = "no";
            IdentitiesOnly = cfg.identitiesOnly;
          }
          # Apple's /etc/ssh/crypto.conf puts ecdh-sha2-nistp256 first, and
          # ~/.ssh/config is read before it. "^" prepends to the default list.
          // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
            KexAlgorithms = "^mlkem768x25519-sha256,sntrup761x25519-sha512@openssh.com";
          };
        };
      }
      (lib.mkIf (cfg.extraConfig != "") {
        programs.ssh.extraConfig = cfg.extraConfig;
      })
      (lib.mkIf meshEnable {
        programs.ssh.settings = lib.mkMerge (
          map (
            dest: meshHostBlocks mesh.hosts.${dest}.principal mesh.hosts.${dest} mesh.hosts.${dest}.user
          ) mesh.allow.${meshHost}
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
      })
      (lib.mkIf cfg.brightfalls.initrd {
        programs.ssh.settings."brightfalls-stage1" = {
          HostName = "brightfalls.home.internal";
          User = "root";
          IdentityFile = "~/.ssh/mesh";
          Port = "2222";
          HostKeyAlgorithms = hostKeyAlgs;
        };
        programs.ssh.settings."brightfalls-ts-stage1" = {
          HostName = "brightfalls.home.internal";
          User = "root";
          IdentityFile = "~/.ssh/mesh";
          Port = "2222";
          ProxyJump = "nexus";
          HostKeyAlgorithms = hostKeyAlgs;
        };
      })
      (lib.mkIf cfg.github.enable {
        programs.ssh.settings."github.com" = {
          HostName = "github.com";
          User = "git";
          IdentityFile = cfg.github.identityFile;
          # github.com offers sntrup761x25519-sha512 since 2025-09-17:
          # https://github.blog/engineering/platform-security/post-quantum-security-for-ssh-access-on-github/
          KexAlgorithms = pqKex;
        };
      })
      (lib.mkIf (cfg.extraSettings != { }) {
        programs.ssh.settings = cfg.extraSettings;
      })
    ]
  );
}
