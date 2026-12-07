# Temporal and an agent worker, in two NixOS containers on routed veths.
#
# temporal (10.250.0.2): PostgreSQL 16, the Temporal server and its web UI.
#   It may answer the agent on 7233 and the host on 8233 (Caddy), and opens
#   no connection out of the container.
# agent (10.250.0.6): the hello worker, with Claude Code on its PATH and the
#   subscription token as a systemd credential, and WaitForUpstream (wfu/):
#   wfu-worker (uid wfu) holds the GitHub App key, and hands each edit over
#   claude-runner.socket to a claude-runner@ instance (uid claude) holding the
#   subscription token. uid claude reaches nothing but loopback, and through
#   tinyproxy only api.anthropic.com:443; with nscd off, even its DNS lookups
#   are its own packets, which that rule drops. The container may reach the
#   internet and temporal:7233, nothing on the LAN, the tailnet or the host.
#
# Isolation from the host's Nix: a container gets the host's /nix/store and
# nix DB read-only and its nix-daemon socket, and container root talks to that
# daemon as host root, a trusted user that can add paths to the host store.
# Both containers get the socket covered by an inaccessible node
# (--inaccessible, applied after the module's binds); the store stays
# readable. That needs privateUsers = "pick" beside it: without a user
# namespace, container root keeps CAP_SYS_ADMIN, unmounts the node and is
# back to trusted. With one, the node is locked in place, and container uids
# map to an unprivileged host range, so an escape is not host root either.
# privateUsers binds /nix with idmapped mounts, which the store's filesystem
# must support. The VM test in test.nix checks both pieces.
#
# State lives in /var/lib/nixos-containers/<name>, which no module deletes when
# a container is removed. Temporal's database is dumped nightly inside its
# container and copied out by backup.nix.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  temporal = {
    hostAddress = "10.250.0.1";
    localAddress = "10.250.0.2";
  };
  agent = {
    hostAddress = "10.250.0.5";
    localAddress = "10.250.0.6";
  };
  frontendPort = 7233;
  uiPort = 8233;

  wfu = import ./wfu { inherit pkgs; };
  runnerSocket = "/run/claude-runner.sock";
  proxyPort = 8888;
  # The WaitForUpstream GitHub App (design §6.4). clientId is on the App's
  # settings page, slug is its URL name, and botUserId is the id field of
  # `gh api '/users/<slug>[bot]'`.
  githubApp = {
    clientId = "Iv23lilAbYDrGhc4hyTr";
    slug = "matteopacini-nixos-configs-bot";
    botUserId = "365894721";
  };
  # While on, WaitForUpstream makes no Claude edit, no push and no PR create or
  # update; keys stop in HELD. Comments and draft conversion on an existing PR
  # still happen. While held, a failed or NEEDS_HUMAN condition check parks the
  # key as in WAITING, and a PENDING one with an open PR parks it as
  # condition_flapped; such a park is not a hold, and turning this off does not
  # undo it. Bot PRs must wait until bot-PR CI hardening is on master and the
  # Bot fence ruleset is enabled. Held keys proceed once it is off. The worker
  # holds unless the variable is exactly "0".
  holdBeforeEdit = true;

  isolation = {
    privateUsers = "pick";
    # container@ waits for the whole boot, and temporal's first one runs
    # initdb and the schema setup; the default is 1min.
    timeoutStartSec = "5min";
    extraFlags = [ "--inaccessible=/nix/var/nix/daemon-socket" ];
  };

  # The host's resolver is the stub at 127.0.0.53, which does not exist in a
  # container's network namespace.
  resolver.networking = {
    useHostResolvConf = false;
    inherit (config.networking) nameservers;
  };

  sqlStore = databaseName: {
    sql = {
      pluginName = "postgres12_pgx";
      inherit databaseName;
      # Peer auth over the socket: connectAttributes.host is the socket
      # directory; the plugin still requires an address.
      connectAddr = "localhost:5432";
      connectProtocol = "tcp";
      connectAttributes.host = "/run/postgresql";
      user = "temporal";
      password = "";
      maxConns = 20;
      maxIdleConns = 20;
      maxConnLifetime = "1h";
    };
  };
in
{
  networking.nat = {
    enable = true;
    # "ve-*", not the manual's "ve-+": under nftables the name is matched as
    # written, and "ve-+" matches no interface.
    internalInterfaces = [ "ve-*" ];
    externalInterface = "eno1";
  };

  # networkd's stock 80-container-ve.network would otherwise configure the
  # veths: its own addresses, a DHCP server, masquerading, and global IPv6
  # forwarding.
  systemd.network.networks."10-nixos-containers" = {
    matchConfig.Name = "ve-* vb-*";
    linkConfig.Unmanaged = true;
  };

  # The host firewall filters no forwarded traffic (filterForward is off), so
  # this is the containers' egress policy. A drop here is final whatever
  # another table accepts.
  networking.nftables.tables.temporal-stack = {
    family = "inet";
    content = ''
      chain input {
        type filter hook input priority filter; policy accept;
        iifname { "ve-temporal", "ve-agent" } ct state established,related accept
        iifname { "ve-temporal", "ve-agent" } drop
      }

      chain forward {
        type filter hook forward priority filter; policy accept;
        iifname "ve-temporal" ct state established,related accept
        iifname "ve-temporal" drop
        iifname "ve-agent" ip daddr ${temporal.localAddress} tcp dport ${toString frontendPort} accept
        iifname "ve-agent" ip daddr {
          0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16,
          172.16.0.0/12, 192.0.0.0/24, 192.168.0.0/16, 198.18.0.0/15,
          224.0.0.0/4, 240.0.0.0/4
        } drop
        iifname "ve-agent" meta nfproto ipv6 drop
      }
    '';
  };

  containers.temporal = isolation // {
    autoStart = true;
    privateNetwork = true;
    inherit (temporal) hostAddress localAddress;

    config = {
      imports = [ resolver ];
      system.stateVersion = "26.05";
      nixpkgs.pkgs = pkgs;

      networking.nftables.enable = true;
      networking.firewall.extraInputRules = ''
        ip saddr ${agent.localAddress} tcp dport ${toString frontendPort} accept
        ip saddr ${temporal.hostAddress} tcp dport ${toString uiPort} accept
      '';

      users.users.temporal = {
        isSystemUser = true;
        group = "temporal";
      };
      users.groups.temporal = { };

      services.postgresql = {
        enable = true;
        # Pinned: stateVersion 26.05 would pick 17, and a major bump needs a
        # manual pg_upgrade or dump and restore.
        package = pkgs.postgresql_16;
        ensureDatabases = [
          "temporal"
          "temporal_visibility"
        ];
        ensureUsers = [
          {
            name = "temporal";
            ensureDBOwnership = true;
          }
        ];
      };
      # ensureDBOwnership only covers the database named like the role.
      systemd.services.postgresql-setup.postStart = ''
        psql -tAc 'ALTER DATABASE "temporal_visibility" OWNER TO "temporal";'
      '';

      services.postgresqlBackup = {
        enable = true;
        startAt = "*-*-* 02:30:00";
      };

      # Brings both databases to the server's schema. setup-schema -v 0.0 only
      # creates the version table, so every boot can run it; never -s/-f here,
      # whose bare CREATEs fail on an existing schema.
      systemd.services.temporal-schema = {
        description = "Temporal database schema";
        before = [ "temporal.service" ];
        requiredBy = [ "temporal.service" ];
        after = [ "postgresql-setup.service" ];
        requires = [ "postgresql-setup.service" ];
        path = [ pkgs.temporal ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = "temporal";
          Group = "temporal";
        };
        script = ''
          schemas=${pkgs.temporal}/share/schema/postgresql/v12
          t() {
            temporal-sql-tool --plugin postgres12_pgx --ep localhost -p 5432 \
              -u temporal --db "$db" --ca host=/run/postgresql "$@"
          }
          for pair in temporal:temporal temporal_visibility:visibility; do
            db=''${pair%%:*}
            dir=''${pair##*:}
            t setup-schema -v 0.0
            t update-schema -d "$schemas/$dir/versioned"
          done
        '';
      };

      services.temporal = {
        enable = true;
        settings = {
          log = {
            stdout = true;
            level = "info";
          };
          # Every service binds all addresses so the agent reaches the
          # frontend; the firewall above keeps the others in.
          services =
            lib.mapAttrs
              (name: ports: {
                rpc = {
                  inherit (ports) grpcPort membershipPort;
                  bindOnIP = "0.0.0.0";
                }
                // lib.optionalAttrs (name == "frontend") { httpPort = 7243; };
              })
              {
                frontend = {
                  grpcPort = frontendPort;
                  membershipPort = 6933;
                };
                history = {
                  grpcPort = 7234;
                  membershipPort = 6934;
                };
                matching = {
                  grpcPort = 7235;
                  membershipPort = 6935;
                };
                worker = {
                  grpcPort = 7239;
                  membershipPort = 6939;
                };
              };
          # Required once services bind 0.0.0.0, or the server exits.
          global.membership.broadcastAddress = temporal.localAddress;
          persistence = {
            defaultStore = "default";
            visibilityStore = "visibility";
            # Fixed for the life of the cluster: changing it needs a new
            # database.
            numHistoryShards = 4;
            datastores.default = sqlStore "temporal";
            datastores.visibility = sqlStore "temporal_visibility";
          };
          clusterMetadata = {
            enableGlobalNamespace = false;
            failoverVersionIncrement = 10;
            masterClusterName = "active";
            currentClusterName = "active";
            clusterInformation.active = {
              enabled = true;
              initialFailoverVersion = 1;
              rpcName = "frontend";
              rpcAddress = "127.0.0.1:${toString frontendPort}";
              httpAddress = "127.0.0.1:7243";
            };
          };
          dcRedirectionPolicy.policy = "noop";
        };
      };
      # The module allows only network sockets; the database is on a Unix
      # socket. Merges with the module's list.
      systemd.services.temporal.serviceConfig.RestrictAddressFamilies = [ "AF_UNIX" ];

      # The server creates no namespace; workers use "default".
      systemd.services.temporal-namespace = {
        description = "Temporal default namespace";
        wantedBy = [ "multi-user.target" ];
        after = [ "temporal.service" ];
        requires = [ "temporal.service" ];
        path = [ pkgs.temporal-cli ];
        environment.HOME = "/tmp";
        # exec, not oneshot: the loop below must not hold up boot, or
        # container@temporal times out waiting for the container to be ready
        # and restarts it.
        serviceConfig = {
          Type = "exec";
          RemainAfterExit = true;
          DynamicUser = true;
          PrivateTmp = true;
        };
        # Waits out the frontend's start-up: both commands fail until it
        # answers. The rest retries the same way and is idempotent, so every
        # boot reapplies it.
        script = ''
          t() {
            temporal operator "$@" --namespace default \
              --address 127.0.0.1:${toString frontendPort}
          }
          until t namespace describe >/dev/null 2>&1 || t namespace create; do
            sleep 2
          done
          until t namespace update --retention 30d; do
            sleep 2
          done
          # WaitForUpstream's (wfu/src/wfu/api.py: SA_STATE, SA_KEY).
          for sa in WfuState WfuKey; do
            until t search-attribute create --name "$sa" --type Keyword; do
              sleep 2
            done
          done
        '';
      };

      environment.etc."temporal-ui/development.yaml".text = ''
        temporalGrpcAddress: 127.0.0.1:${toString frontendPort}
        host: 0.0.0.0
        port: ${toString uiPort}
        enableUi: true
        defaultNamespace: default
      '';
      systemd.services.temporal-ui-server = {
        description = "Temporal web UI";
        wantedBy = [ "multi-user.target" ];
        after = [ "temporal.service" ];
        serviceConfig = {
          ExecStart = "${pkgs.temporal-ui-server}/bin/temporal-ui-server --root / --config /etc/temporal-ui -e development start";
          DynamicUser = true;
          Restart = "on-failure";
        };
      };
    };
  };

  containers.agent = isolation // {
    autoStart = true;
    privateNetwork = true;
    inherit (agent) hostAddress localAddress;
    # A rotated token reaches the worker at the next restart of
    # container@agent. A switch restarts it only when the container's
    # configuration changes; a new token alone does not.
    extraFlags = isolation.extraFlags ++ [
      "--load-credential=claude-oauth:${config.age.secrets."nexus/claude-oauth".path}"
      "--load-credential=github-app-key:${config.age.secrets."nexus/github-app-key".path}"
    ];

    config = {
      imports = [
        resolver
        (
          { config, ... }:
          {
            assertions = [
              {
                assertion = lib.all (n: config.systemd.services.wfu-worker.environment.${n} != "") [
                  "GITHUB_APP_CLIENT_ID"
                  "WFU_APP_SLUG"
                  "WFU_BOT_USER_ID"
                ];
                message = "temporal-stack: fill in githubApp in hosts/Nexus/services/temporal-stack/default.nix once the GitHub App exists (WaitForUpstream design §6.4).";
              }
            ];
          }
        )
      ];
      system.stateVersion = "26.05";
      # The host's packages: overlays (claude-code from nixpkgs-master) and
      # allowUnfree.
      nixpkgs.pkgs = pkgs;

      # A system uid, never 1000: without privateUsers, container uids are
      # host uids, and 1000 is matteo's.
      users.users.agent-worker = {
        isSystemUser = true;
        group = "agent-worker";
        home = "/var/lib/agent-worker";
      };
      users.groups.agent-worker = { };

      systemd.services.agent-worker = {
        description = "Temporal agent worker";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        path = [ pkgs.claude-code ];
        # No ANTHROPIC_API_KEY, ANTHROPIC_AUTH_TOKEN or apiKeyHelper: each
        # outranks CLAUDE_CODE_OAUTH_TOKEN.
        environment = {
          TEMPORAL_ADDRESS = "${temporal.localAddress}:${toString frontendPort}";
          HOME = "/var/lib/agent-worker";
          CLAUDE_CONFIG_DIR = "/var/lib/agent-worker/.claude";
        };
        serviceConfig = {
          User = "agent-worker";
          Group = "agent-worker";
          StateDirectory = "agent-worker";
          StateDirectoryMode = "0700";
          LoadCredential = "claude-oauth";
          Restart = "on-failure";
          RestartSec = 10;
        };
        script = ''
          CLAUDE_CODE_OAUTH_TOKEN="$(< "$CREDENTIALS_DIRECTORY/claude-oauth")"
          export CLAUDE_CODE_OAUTH_TOKEN
          exec ${
            pkgs.writers.writePython3 "agent-worker.py" {
              libraries = [
                pkgs.python3Packages.temporalio
                pkgs.python3Packages.claude-agent-sdk
              ];
            } (builtins.readFile ./worker.py)
          }
        '';
      };

      users.users.wfu = {
        isSystemUser = true;
        group = "wfu";
        home = "/var/lib/wfu";
      };
      users.groups.wfu = { };
      users.users.claude = {
        isSystemUser = true;
        group = "claude";
        home = "/var/lib/claude-runner";
      };
      users.groups.claude = { };

      systemd.services.wfu-worker = {
        description = "WaitForUpstream Temporal worker";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        path = [
          pkgs.git
          pkgs.nixfmt
          pkgs.bash
        ];
        environment = {
          TEMPORAL_ADDRESS = "${temporal.localAddress}:${toString frontendPort}";
          HOME = "/var/lib/wfu";
          WFU_REPO = "matteo-pacini/nixos-configs";
          WFU_TRACKING_ISSUE = "590";
          GITHUB_APP_CLIENT_ID = githubApp.clientId;
          WFU_APP_SLUG = githubApp.slug;
          WFU_BOT_USER_ID = githubApp.botUserId;
          WFU_STATE_DIR = "/var/lib/wfu";
          WFU_RUNNER_SOCKET = runnerSocket;
          WFU_HOLD_BEFORE_EDIT = if holdBeforeEdit then "1" else "0";
        };
        serviceConfig = {
          ExecStart = "${wfu.package}/bin/wfu-worker";
          User = "wfu";
          Group = "wfu";
          StateDirectory = "wfu";
          StateDirectoryMode = "0700";
          LoadCredential = "github-app-key";
          MemoryMax = "1G";
          Restart = "on-failure";
          RestartSec = 10;
        };
      };

      # One connection, one runner instance; while one is open, systemd
      # accepts and closes any other unanswered.
      systemd.sockets.claude-runner = {
        description = "Claude runner for WaitForUpstream edits";
        wantedBy = [ "sockets.target" ];
        socketConfig = {
          ListenStream = runnerSocket;
          SocketUser = "wfu";
          SocketGroup = "wfu";
          SocketMode = "0600";
          Accept = true;
          MaxConnections = 1;
        };
      };
      systemd.services."claude-runner@" = {
        description = "Claude runner for one WaitForUpstream edit";
        # Never without uid claude's egress rule: a ruleset that fails to
        # load fails the job.
        requires = [ "nftables.service" ];
        after = [ "nftables.service" ];
        path = [
          pkgs.git
          pkgs.nixfmt
        ];
        # No ANTHROPIC_API_KEY, ANTHROPIC_AUTH_TOKEN or apiKeyHelper: each
        # outranks the OAuth token.
        environment = {
          HOME = "/var/lib/claude-runner";
          WFU_CLAUDE_BIN = "${pkgs.claude-code}/bin/claude";
          HTTPS_PROXY = "http://127.0.0.1:${toString proxyPort}";
          CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1";
          ENABLE_CLAUDEAI_MCP_SERVERS = "false";
          DISABLE_TELEMETRY = "1";
          DISABLE_ERROR_REPORTING = "1";
        };
        serviceConfig = {
          ExecStart = "${wfu.runnerEnv}/bin/claude-runner";
          User = "claude";
          Group = "claude";
          LoadCredential = "claude-oauth";
          # The socket carries the protocol only.
          StandardInput = "socket";
          StandardOutput = "socket";
          StandardError = "journal";
          StateDirectory = "claude-runner";
          StateDirectoryMode = "0700";
          PrivateTmp = true;
          NoNewPrivileges = true;
          RuntimeMaxSec = "40m";
        };
      };

      # uid claude's only way out: CONNECT to the Anthropic API on 443.
      services.tinyproxy = {
        enable = true;
        settings = {
          Listen = "127.0.0.1";
          Port = proxyPort;
          FilterDefaultDeny = true;
          ConnectPort = 443;
          Filter = pkgs.writeText "claude-proxy-allow" ''
            ^api\.anthropic\.com$
          '';
        };
      };

      networking.nftables = {
        enable = true;
        tables.claude-egress = {
          family = "inet";
          content = ''
            chain output {
              type filter hook output priority filter; policy accept;
              meta skuid "claude" oifname != "lo" counter drop
            }
          '';
        };
        # The build-time check runs where no user claude exists.
        preCheckRuleset = ''
          sed -i 's/skuid "claude"/skuid 0/' ruleset.conf
        '';
      };
      # nscd would resolve names for uid claude from its own uid, past the
      # rule above; without it, glibc resolves in the calling process.
      services.nscd.enable = false;
      system.nssModules = lib.mkForce [ ];
    };
  };
}
