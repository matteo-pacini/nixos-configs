# VM test of the temporal stack (default.nix beside it), on Nexus' packages:
#   nix build -L .#checks.x86_64-linux.nexus-temporal-tests
# The host node imports the real module. Test-only: the external interface is
# eth1, dummy files stand in for the agenix secrets, and Caddy and the backup
# copy (caddy.nix, backup.nix) are not here. The VMs have no internet, so
# Claude Code runs only offline (--version); a real API call is not tested.
#
# WaitForUpstream runs end to end against fakegh.py on the internet node,
# which the agent container reaches as api.github.com, github.com and the
# other upstream hosts (and as api.anthropic.com and evil.example for the
# proxy checks) over TLS from a test CA. Also test-only: the GitHub App's IDs
# and a throwaway key, a stub claude CLI (the runner's tests' stub_claude.py
# playing one scripted removal), and the worker's timing shortened to
# seconds. The e2e runs first with the module's hold switch on, then turns it
# off with a runtime drop-in.
#
# Network: one LAN segment carrying a private node (lan, 192.168.1.2) and an
# "internet" node on a public-looking address (internet, 203.0.113.10). The
# host is 192.168.1.1 and 203.0.113.1 on eth1, like Nexus' eno1 that reaches
# both the LAN and the internet.
{ pkgs }:
let
  inherit (pkgs) lib;
  curl = "${pkgs.curl}/bin/curl -sS -m 5 -o /dev/null -w '%{http_code}'";
  wfu = import ./wfu { inherit pkgs; };

  upstreamHosts = [
    "api.github.com"
    "github.com"
    "hydra.nixos.org"
    "gitlab.gnome.org"
    "channels.nixos.org"
    "releases.nixos.org"
    "api.anthropic.com"
    "evil.example"
  ];
  # Python's default context checks X.509 strictly, hence the explicit
  # extensions.
  pki =
    pkgs.runCommand "nexus-temporal-test-pki"
      {
        nativeBuildInputs = [ pkgs.openssl ];
        config = ''
          [req]
          distinguished_name = dn
          prompt = no
          [dn]
          CN = nexus-temporal-test
          [ca]
          basicConstraints = critical,CA:TRUE
          keyUsage = critical,keyCertSign,cRLSign
          subjectKeyIdentifier = hash
          [leaf]
          basicConstraints = critical,CA:FALSE
          keyUsage = critical,digitalSignature,keyEncipherment
          extendedKeyUsage = serverAuth
          subjectKeyIdentifier = hash
          authorityKeyIdentifier = keyid
          subjectAltName = ${lib.concatMapStringsSep "," (h: "DNS:${h}") upstreamHosts}
        '';
        passAsFile = [ "config" ];
      }
      ''
        mkdir $out
        cd $out
        openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$configPath" \
          -extensions ca -keyout ca.key -out ca.crt
        openssl req -new -newkey rsa:2048 -nodes -config "$configPath" \
          -keyout server.key -out server.csr
        openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
          -days 3650 -extfile "$configPath" -extensions leaf -out server.crt
        openssl genrsa -out app.key 2048
        openssl rsa -in app.key -pubout -out app.pub
      '';

  fakegh = {
    env = pkgs.python3.withPackages (ps: [
      ps.aiohttp
      ps.pyjwt
      ps.cryptography
    ]);
    # wfu's fakes, importable as tests.fakes.
    src = lib.fileset.toSource {
      root = ./wfu;
      fileset = lib.fileset.unions [
        ./wfu/tests/__init__.py
        ./wfu/tests/fakes
      ];
    };
  };

  # One session: edit the tag away, commit, report "removed".
  stubClaude = pkgs.writeShellScript "claude" ''
    export STUB_SCENARIO=${
      lib.escapeShellArg (
        builtins.toJSON [
          {
            assistant = [
              {
                type = "tool_use";
                id = "t1";
                name = "Edit";
                input = { };
              }
            ];
          }
          {
            write = {
              path = "overlays/a.nix";
              content = "{ pkgs, ... }:\n{\n  bar = 1;\n}\n";
            };
          }
          {
            mcp = {
              tool = "git_commit";
              args.message = "fix(overlays): drop the foo pin";
            };
          }
          {
            result.structured_output = {
              status = "removed";
              summary = "Removed the pin.";
              risk_notes = "None.";
            };
          }
        ]
      )
    }
    export STUB_LOG=/var/lib/claude-runner/stub.log
    exec ${pkgs.python3}/bin/python3 ${./wfu/tests/runner/stub_claude.py} "$@"
  '';

  fastWorker = pkgs.writeText "wfu-worker-fast.py" ''
    from datetime import timedelta

    from wfu import timing, worker

    s = timedelta(seconds=1)
    timing.POLL_INTERVAL = 15 * s
    timing.POLL_JITTER = s
    timing.EVIDENCE_REFRESH_MIN = 2 * s
    timing.CI_POLL_FIRST = 5 * s
    timing.CI_POLL_FAST = 5 * s
    timing.AWAIT_REVIEW_POLL = 5 * s
    timing.HOLD_POLL = 5 * s
    worker.main()
  '';
  web = port: {
    networking.firewall.allowedTCPPorts = [ port ];
    systemd.services.web = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        ExecStart = "${pkgs.python3}/bin/python3 -m http.server ${toString port}";
        WorkingDirectory = "/tmp";
      };
    };
  };
in
pkgs.testers.runNixOSTest {
  name = "nexus-temporal";

  # Addresses pinned: the driver numbers nodes alphabetically (host .1,
  # internet .2, lan .3).
  nodes.lan =
    { lib, ... }:
    {
      imports = [ (web 80) ];
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
        {
          address = "192.168.1.2";
          prefixLength = 24;
        }
      ];
      # Forwarded LAN traffic passes the host's temporal-stack table, so
      # probes from here reach the temporal container's own firewall.
      networking.interfaces.eth1.ipv4.routes = [
        {
          address = "10.250.0.0";
          prefixLength = 24;
          via = "192.168.1.1";
        }
      ];
    };

  nodes.internet =
    { lib, ... }:
    {
      imports = [ (web 80) ];
      networking.firewall.allowedTCPPorts = [ 443 ];
      networking.firewall.allowedUDPPorts = [ 53 ];
      # Logs every datagram to port 53: whose DNS packets leave the agent.
      systemd.services.udp53 = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 -u ${pkgs.writeText "udp53.py" ''
          import socket

          s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
          s.bind(("0.0.0.0", 53))
          while True:
              print("udp53", repr(s.recv(512)))
        ''}";
      };
      systemd.services.fakegh = {
        wantedBy = [ "multi-user.target" ];
        path = [ pkgs.git ];
        environment = {
          PYTHONPATH = "${fakegh.src}";
          HOME = "/var/lib/fakegh";
          FAKEGH_STATE = "/var/lib/fakegh";
          FAKEGH_CERT = "${pki}/server.crt";
          FAKEGH_KEY = "${pki}/server.key";
          FAKEGH_APP_PUBLIC_KEY = "${pki}/app.pub";
          FAKEGH_COMMITS_SH = "${../../../../.github/scripts/lint/commits.sh}";
        };
        serviceConfig = {
          ExecStart = "${fakegh.env}/bin/python3 ${./fakegh.py}";
          StateDirectory = "fakegh";
        };
      };
      environment.systemPackages = [ pkgs.curl ];
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
        {
          address = "203.0.113.10";
          prefixLength = 24;
        }
        # The containers' nameserver, so their DNS queries reach udp53.
        {
          address = "1.1.1.1";
          prefixLength = 32;
        }
      ];
    };

  nodes.host =
    { lib, ... }:
    {
      imports = [
        ./.
        (web 8000)
        # agenix stand-in: the module only reads the secret's path.
        {
          options.age.secrets = lib.mkOption {
            type = lib.types.attrsOf (lib.types.attrsOf lib.types.str);
          };
          config.age.secrets."nexus/claude-oauth".path = "/etc/test-claude-oauth";
          config.age.secrets."nexus/github-app-key".path = "/etc/test-github-app-key";
        }
      ];
      containers.agent.config = {
        networking.hosts."203.0.113.10" = upstreamHosts;
        # Nothing answers DNS here, and without nscd's negative cache every
        # lookup that goes past /etc/hosts (seen: github.com) waits out the
        # resolver's timeout.
        networking.resolvconf.extraOptions = [
          "timeout:1"
          "attempts:1"
        ];
        security.pki.certificateFiles = [ "${pki}/ca.crt" ];
        # The App fakegh plays (tests/fakes/hub.py: APP, BOT).
        systemd.services.wfu-worker = {
          environment = {
            GITHUB_APP_CLIENT_ID = lib.mkForce "Iv1.test";
            WFU_APP_SLUG = lib.mkForce "wfu-test";
            WFU_BOT_USER_ID = lib.mkForce "4242";
            # The e2e starts held whatever the production default is.
            WFU_HOLD_BEFORE_EDIT = lib.mkForce "1";
          };
          serviceConfig.ExecStart = lib.mkForce "${
            pkgs.python3.withPackages (_: [ wfu.package ])
          }/bin/python3 ${fastWorker}";
        };
        systemd.services."claude-runner@".environment.WFU_CLAUDE_BIN = lib.mkForce "${stubClaude}";
      };
      virtualisation.memorySize = 4096;
      virtualisation.cores = 4;
      virtualisation.diskSize = 4096;
      # Nexus' kernel series (custom.kernel). On the test default (6.18) the
      # containers' idmapped /nix/store bind failed: "Failed to clone
      # /nix/store: Invalid argument".
      boot.kernelPackages = pkgs.linuxPackages_7_3;

      # Nexus' networking (networking.nix).
      networking.useNetworkd = true;
      networking.nameservers = [ "1.1.1.1" ];
      networking.nftables = {
        enable = true;
        flushRuleset = true;
      };
      networking.firewall.filterForward = false;
      networking.interfaces.eth1.ipv4.addresses = [
        {
          address = "203.0.113.1";
          prefixLength = 24;
        }
      ];
      networking.interfaces.eth1.ipv4.routes = [
        {
          address = "1.1.1.1";
          prefixLength = 32;
          via = "203.0.113.10";
        }
      ];
      networking.nat.externalInterface = lib.mkForce "eth1";

      environment.etc."test-claude-oauth".text = "test-dummy-token";
      environment.etc."test-github-app-key".source = "${pki}/app.key";
      environment.systemPackages = [ pkgs.curl ];
    };

  testScript = ''
    import json
    import re
    import shlex

    T = "10.250.0.2"
    TOKEN = "test-dummy-token"
    CURL = "${curl}"
    TCLI = "${pkgs.temporal-cli}/bin/temporal --namespace default"

    def tcp(addr, port):
        return f"timeout 5 bash -c '</dev/tcp/{addr}/{port}'"

    def tc(cmd):
        return "nixos-container run temporal -- bash -c " + shlex.quote(cmd)

    def ac(cmd, user=None):
        if user:
            cmd = f"runuser -u {user} -- bash -c {shlex.quote(cmd)}"
        return "nixos-container run agent -- bash -c " + shlex.quote(cmd)

    def dump():
        for c in ("temporal", "agent"):
            host.execute(f"nixos-container run {c} -- journalctl -b --no-pager -o short-monotonic -n 300 >&2")
            host.execute(f"nixos-container run {c} -- systemctl status --no-pager --state=failed -n 50 >&2")
        host.execute("nixos-container run agent -- journalctl -b --no-pager -o short-monotonic -n 300 -u wfu-worker -u 'claude-runner@*' >&2")
        internet.execute("journalctl -b --no-pager -o short-monotonic -n 200 -u fakegh >&2")

    def wait_temporal():
        host.wait_until_succeeds(tc("systemctl is-active temporal-schema.service"), timeout=300)
        host.wait_until_succeeds(
            tc("${pkgs.grpc-health-probe}/bin/grpc-health-probe -addr=127.0.0.1:7233"
               " -service=temporal.api.workflowservice.v1.WorkflowService"),
            timeout=300,
        )
        host.wait_until_succeeds(
            tc("${pkgs.temporal-cli}/bin/temporal operator namespace describe --namespace default"
               " --address 127.0.0.1:7233"),
            timeout=300,
        )

    def wait_worker():
        host.wait_until_succeeds(ac("journalctl -u agent-worker -b -o cat | grep -q 'polling task queue agent'"), timeout=180)

    runs = 0
    def hello():
        global runs
        runs += 1
        wid = f"hello-{runs}"
        # Started from the temporal container, so only the worker can put
        # "@agent" in the history.
        tcli = f"{TCLI} --address 127.0.0.1:7233"
        out = host.wait_until_succeeds(
            tc(f"{tcli} workflow execute --task-queue agent --type Hello"
               f" --workflow-id {wid} --input '\"World\"'"),
            timeout=180,
        )
        assert "Hello, World!" in out, out
        d = json.loads(host.succeed(tc(f"{tcli} workflow describe -w {wid} --output json")))
        assert d["workflowExecutionInfo"]["status"] == "WORKFLOW_EXECUTION_STATUS_COMPLETED", d
        # A worker's identity is pid@hostname.
        events = json.loads(host.succeed(tc(f"{tcli} workflow show -w {wid} --output json")))["events"]
        ids = [e["activityTaskStartedEventAttributes"]["identity"] for e in events if "activityTaskStartedEventAttributes" in e]
        assert ids and all(i.endswith("@agent") for i in ids), ids

    def blocked(cmd):
        host.fail(cmd)

    PY = "${pkgs.python3}/bin/python3"
    SOCK = "/run/claude-runner.sock"
    PROXY = "http://127.0.0.1:8888"

    def unix(user, script):
        # A Python snippet as `user` in the agent, with `s` connected to the
        # runner socket.
        return ac(PY + " -c " + shlex.quote(
            "import json, socket\n"
            "s = socket.socket(socket.AF_UNIX)\n"
            "s.settimeout(30)\n"
            f"s.connect({SOCK!r})\n" + script
        ), user)

    def runner_unit():
        out = host.succeed(ac("systemctl list-units 'claude-runner@*' --plain --no-legend --state=active"))
        units = [l.split()[0] for l in out.splitlines() if l.strip()]
        assert len(units) == 1, out
        return units[0]

    def claude_egress(api, evil, direct):
        # uid claude: through the proxy to the allowlisted host (api) and to
        # another (evil), and straight to the internet node (direct).
        via = CURL + f" -x {PROXY}"
        (host.succeed if api else host.fail)(ac(via + " https://api.anthropic.com/ | grep -x 200", "claude"))
        (host.succeed if evil else host.fail)(ac(via + " https://evil.example/ | grep -x 200", "claude"))
        (host.succeed if direct else host.fail)(ac(CURL + " http://203.0.113.10/ | grep -x 200", "claude"))

    try:
        start_all()
        lan.wait_for_unit("web.service")
        internet.wait_for_unit("web.service")
        internet.wait_for_unit("fakegh.service")
        host.wait_for_unit("web.service")
        host.wait_for_unit("container@temporal.service")
        host.wait_for_unit("container@agent.service")

        with subtest("schema oneshot and Temporal up"):
            wait_temporal()

        with subtest("PostgreSQL: peer auth over the socket, no password"):
            out = host.succeed(tc("runuser -u temporal -- env -u PGPASSWORD psql -d temporal -tAc 'select current_user'"))
            assert out.strip() == "temporal", out
            for db in ("temporal", "temporal_visibility"):
                host.succeed(tc(f"runuser -u temporal -- psql -d {db} -tAc 'select 1 from schema_version'"))
            # Root may not claim the role: auth is peer, not trust.
            out = host.fail(tc("psql -U temporal -d temporal -c 'select 1' 2>&1"))
            assert "Peer authentication failed" in out, out

        with subtest("cross-container hello workflow completes on the agent's worker"):
            wait_worker()
            host.succeed(ac("journalctl -u agent-worker -b -o cat | grep -q '^claude_agent_sdk '"))
            hello()

        with subtest("UI answers the host"):
            host.wait_until_succeeds(CURL + f" http://{T}:8233/ | grep -x 200", timeout=120)

        with subtest("temporal's firewall: 7233 only from the agent, 8233 only from the host"):
            for port in (7233, 8233, 6933):
                host.succeed(tc(tcp(T, port)))
            lan.succeed(f"ping -c 1 -W 2 {T}")
            for port in (7233, 8233, 6933):
                lan.fail(tcp(T, port))
            host.fail(tcp(T, 7233))

        with subtest("the agent reaches temporal only on 7233"):
            host.succeed(ac(tcp(T, 7233)))
            for port in (8233, 6933):
                blocked(ac(tcp(T, port)))

        with subtest("agent egress: internet yes, LAN and host no"):
            host.succeed(ac(CURL + " http://203.0.113.10/ | grep -x 200"))
            internet.wait_until_succeeds("journalctl -u web -o cat | grep -q '^203.0.113.1 '")
            host.succeed(CURL + " http://192.168.1.2/ | grep -x 200")
            blocked(ac(CURL + " http://192.168.1.2/"))
            lan.succeed(CURL + " http://192.168.1.1:8000/ | grep -x 200")
            blocked(ac(CURL + " http://192.168.1.1:8000/"))
            blocked(ac(CURL + " http://10.250.0.5:8000/"))
            blocked(ac(CURL + " http://203.0.113.1:8000/"))

        with subtest("temporal opens no connection out"):
            blocked(tc(CURL + " http://203.0.113.10/"))
            blocked(tc(CURL + " http://192.168.1.2/"))
            blocked(tc(CURL + " http://10.250.0.1:8000/"))
            # Control: without the temporal-stack table the same probes get through.
            host.succeed("nft flush table inet temporal-stack")
            host.succeed(tc(CURL + " http://203.0.113.10/ | grep -x 200"))
            host.succeed(tc(CURL + " http://192.168.1.2/ | grep -x 200"))
            host.succeed(tc(CURL + " http://10.250.0.1:8000/ | grep -x 200"))
            host.succeed("systemctl restart nftables.service")
            blocked(tc(CURL + " http://203.0.113.10/"))

        with subtest("containers resolve with their own nameservers"):
            for c in (tc, ac):
                out = host.succeed(c("grep ^nameserver /etc/resolv.conf"))
                assert out.strip() == "nameserver 1.1.1.1", out

        with subtest("nix isolation"):
            # The daemon logs every connection it accepts; the host's own
            # client is the control.
            def accepted():
                return int(host.succeed("journalctl -u nix-daemon -o cat | grep -c '^accepted connection' || true"))
            before = accepted()
            host.succeed("nix --extra-experimental-features nix-command store info --store daemon")
            assert accepted() == before + 1, "the host's client did not reach the daemon"
            before = accepted()
            for run in (tc, ac, lambda c: ac(c, "agent-worker")):
                host.succeed(run("test -x ${pkgs.hello}/bin/hello && ls /nix/store > /dev/null"))
                host.succeed(run("${pkgs.hello}/bin/hello"))
                for cmd in (
                    "f=$(mktemp) && echo x > $f && nix-store --store daemon --add $f",
                    "nix --extra-experimental-features nix-command store info --store daemon",
                ):
                    out = host.fail(run(cmd + " 2>&1"))
                    host.log(out)
                    assert "cannot connect to socket" in out, out
                blocked(run("touch /nix/store/x"))
            assert accepted() == before, "a container reached the daemon"
            for c in ("temporal", "agent"):
                run = tc if c == "temporal" else ac
                # Container root is not host root.
                assert host.succeed(run("cat /proc/self/uid_map")).split()[:2] != ["0", "0"]
                leader = host.succeed(f"machinectl show {c} -p Leader --value").strip()
                assert host.succeed(f"stat -c %u /proc/{leader}").strip() != "0"
                blocked(run("umount /nix/var/nix/daemon-socket"))
                blocked(run("mount -o remount,rw /nix/store"))

        with subtest("Claude Code: offline smoke test in the worker's environment"):
            pid = host.succeed(ac("systemctl show -p MainPID --value agent-worker.service")).strip()
            env = dict(
                kv.split("=", 1)
                for kv in host.succeed(ac(f"cat /proc/{pid}/environ")).split("\0")
                if "=" in kv
            )
            assert env.get("CLAUDE_CODE_OAUTH_TOKEN") == TOKEN, "token did not reach the worker"
            assert env["CLAUDE_CONFIG_DIR"] == "/var/lib/agent-worker/.claude", env["CLAUDE_CONFIG_DIR"]
            assert not [k for k in env if k.startswith("ANTHROPIC_")], [k for k in env if k.startswith("ANTHROPIC_")]
            keep = " ".join(shlex.quote(f"{k}={env[k]}") for k in ("PATH", "HOME", "CLAUDE_CONFIG_DIR"))
            out = host.succeed(ac(f"env -i {keep} claude --version", "agent-worker"))
            host.log("claude --version: " + out)
            assert "Claude Code" in out, out
            host.succeed(ac(f"mkdir -p {env['CLAUDE_CONFIG_DIR']} && test -w {env['CLAUDE_CONFIG_DIR']}", "agent-worker"))
            host.succeed(ac("stat -c %U /var/lib/agent-worker | grep -x agent-worker"))
            uid = int(host.succeed(ac("id -u agent-worker")))
            assert uid < 1000, uid
            # Readable by the worker's user only.
            cred = "/run/credentials/agent-worker.service/claude-oauth"
            host.succeed(ac(f"test -r {cred}"))
            blocked(ac(f"cat {cred}", "nobody"))
            blocked(ac(f"journalctl -b --no-pager | grep -q {TOKEN}"))

        def namespace_applied():
            host.wait_until_succeeds(tc("systemctl show -p SubState --value temporal-namespace | grep -x exited"), timeout=120)
            host.succeed(tc("systemctl show -p ExecMainStatus temporal-namespace | grep -x ExecMainStatus=0"))
            tcli = f"{TCLI} --address 127.0.0.1:7233"
            d = json.loads(host.succeed(tc(f"{tcli} operator namespace describe -o json")))
            assert d["config"]["workflowExecutionRetentionTtl"] == "2592000s", d["config"]
            sas = json.loads(host.succeed(tc(f"{tcli} operator search-attribute list -o json")))
            for name in ("WfuState", "WfuKey"):
                assert sas["customAttributes"].get(name) == "INDEXED_VALUE_TYPE_KEYWORD", sas

        with subtest("namespace: 30d retention, WaitForUpstream search attributes"):
            namespace_applied()

        with subtest("WaitForUpstream: runner socket for uid wfu only"):
            host.wait_for_unit("multi-user.target")
            host.succeed(ac(f"stat -c '%U %a' {SOCK} | grep -x 'wfu 600'"))
            for user in ("claude", "nobody"):
                blocked(unix(user, "pass"))

        with subtest("WaitForUpstream: stderr stays off the protocol"):
            host.succeed(ac("systemctl show -p StandardError --value claude-runner@x.service | grep -x journal"))
            out = host.succeed(unix("wfu",
                "s.sendall(b'not a request\\n'); s.shutdown(socket.SHUT_WR)\n"
                "buf = bytes()\n"
                "while chunk := s.recv(65536): buf += chunk\n"
                "lines = [l for l in buf.split(b'\\n') if l]\n"
                "assert all(json.loads(l)['type'] for l in lines), buf\n"
                "print(len(lines))"))
            host.log(f"runner answered {out.strip()} protocol lines")

        with subtest("WaitForUpstream: one runner at a time; credentials confined per uid"):
            host.succeed(ac(f"systemd-run --unit=hold-runner -p User=wfu {PY} -c "
                + shlex.quote(f"import socket, time; s = socket.socket(socket.AF_UNIX); s.connect({SOCK!r}); time.sleep(600)")))
            host.wait_until_succeeds(ac("systemctl list-units 'claude-runner@*' --plain --no-legend --state=active | grep -q ."), timeout=30)
            unit = runner_unit()
            # A second connection is closed without a byte; no second instance.
            host.succeed(unix("wfu", "assert not s.recv(1)"))
            assert runner_unit() == unit
            runner_cred = f"/run/credentials/{unit}/claude-oauth"
            host.succeed(ac(f"grep -qx {TOKEN} {runner_cred}", "claude"))
            worker_cred = "/run/credentials/wfu-worker.service/github-app-key"
            host.succeed(ac(f"grep -q 'PRIVATE KEY' {worker_cred}", "wfu"))
            for user in ("wfu", "agent-worker", "nobody"):
                blocked(ac(f"cat {runner_cred}", user))
            for user in ("claude", "agent-worker", "nobody"):
                blocked(ac(f"cat {worker_cred}", user))
            assert host.succeed(ac(f"ls /run/credentials/{unit}")).split() == ["claude-oauth"]
            assert host.succeed(ac("ls /run/credentials/wfu-worker.service")).split() == ["github-app-key"]
            # The container's own copies, from nspawn's --load-credential.
            for name in ("claude-oauth", "github-app-key"):
                host.succeed(ac(f"test -s /run/credentials/@system/{name}"))
                for user in ("claude", "wfu", "agent-worker"):
                    blocked(ac(f"cat /run/credentials/@system/{name}", user))
            for user in ("claude", "wfu"):
                uid = int(host.succeed(ac(f"id -u {user}")))
                assert uid < 1000, (user, uid)
            # Each side's state directory: the worker's clone and evidence
            # cache, the runner's jobs.
            blocked(ac("ls /var/lib/wfu", "claude"))
            blocked(ac("ls /var/lib/claude-runner", "wfu"))
            props = dict(
                line.split("=", 1)
                for line in host.succeed(ac(
                    f"systemctl show -p RuntimeMaxUSec -p NoNewPrivileges -p PrivateTmp {unit}"
                )).splitlines()
            )
            assert props == {"RuntimeMaxUSec": "40min", "NoNewPrivileges": "yes", "PrivateTmp": "yes"}, props
            pid = host.succeed(ac(f"systemctl show -p MainPID --value {unit}")).strip()
            env = dict(
                kv.split("=", 1)
                for kv in host.succeed(ac(f"cat /proc/{pid}/environ")).split("\0")
                if "=" in kv
            )
            assert env["HTTPS_PROXY"] == PROXY, env
            assert not [k for k in env if k.startswith("ANTHROPIC_")], env
            host.succeed(ac("systemctl stop hold-runner"))
            host.wait_until_succeeds(ac("! systemctl list-units 'claude-runner@*' --plain --no-legend --state=active | grep -q ."), timeout=30)

        with subtest("WaitForUpstream egress: uid claude only through the proxy, to the API only"):
            host.wait_until_succeeds(ac("systemctl is-active tinyproxy"), timeout=60)
            host.succeed(ac(tcp(T, 7233), "wfu"))
            host.succeed(ac(CURL + " http://203.0.113.10/ | grep -x 200", "wfu"))
            claude_egress(api=True, evil=False, direct=False)
            for addr, port in ((T, 7233), ("10.250.0.5", 8000), ("203.0.113.1", 8000), ("203.0.113.10", 443), ("192.168.1.2", 80)):
                blocked(ac(tcp(addr, port), "claude"))
            # CONNECT to the allowlisted host on another port.
            blocked(ac(CURL + f" -x {PROXY} -p http://api.anthropic.com:80/ | grep -x 200", "claude"))

        with subtest("WaitForUpstream egress: nft alone (proxy stopped)"):
            host.succeed(ac("systemctl stop tinyproxy"))
            claude_egress(api=False, evil=False, direct=False)
            blocked(ac(tcp("203.0.113.10", 443), "claude"))
            blocked(ac(tcp(T, 7233), "claude"))
            host.succeed(ac(tcp("203.0.113.10", 443), "wfu"))
            host.succeed(ac("systemctl start tinyproxy"))
            host.wait_until_succeeds(ac(tcp("127.0.0.1", 8888), "claude"), timeout=30)

        with subtest("WaitForUpstream egress: proxy alone (nft table removed)"):
            host.succeed(ac("nft delete table inet claude-egress"))
            # Control: without the table, uid claude gets straight out.
            claude_egress(api=True, evil=False, direct=True)
            blocked(ac(CURL + f" -x {PROXY} -p http://api.anthropic.com:80/ | grep -x 200", "claude"))
            blocked(ac(CURL + f" -x {PROXY} http://evil.example/ | grep -x 200", "claude"))
            host.succeed(ac("systemctl restart nftables"))
            claude_egress(api=True, evil=False, direct=False)

        with subtest("WaitForUpstream egress: no nscd, so uid claude's DNS packets are its own and dropped"):
            host.succeed(ac("! test -e /run/nscd/socket && ! systemctl is-active nscd"))
            # The lookup nscd would have made for claude from its own uid.
            # Nothing answers, so both fail; only wfu's query arrives.
            host.fail(ac("getent hosts claude-probe.invalid", "claude"))
            host.fail(ac("getent hosts wfu-probe.invalid", "wfu"))
            internet.wait_until_succeeds("journalctl -u udp53 -o cat | grep -qF 'wfu-probe'", timeout=30)
            internet.fail("journalctl -u udp53 -o cat | grep -q claude-probe")

            def claude_dropped():
                out = host.succeed(ac("nft list table inet claude-egress"))
                m = re.search(r"counter packets (\d+)", out)
                assert m, out
                return int(m[1])

            # The real CLI, as the runner starts it: it reaches the proxy
            # without a lookup of its own (the drop counter stays put).
            dropped = claude_dropped()
            since = host.succeed(ac("date +%s")).strip()
            out = host.execute(ac(
                "cd $(mktemp -d) && env HOME=$PWD HTTPS_PROXY=" + PROXY
                + " CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 ENABLE_CLAUDEAI_MCP_SERVERS=false"
                + " DISABLE_TELEMETRY=1 DISABLE_ERROR_REPORTING=1 CLAUDE_CODE_OAUTH_TOKEN=dummy"
                + " timeout 20 ${pkgs.claude-code}/bin/claude -p hi 2>&1",
                "claude",
            ))
            host.log(f"claude -p (expected to fail, the fake is not Anthropic): {out}")
            proxy_log = host.succeed(ac(f"journalctl -u tinyproxy -o cat --since @{since}"))
            host.log(proxy_log)
            assert "CONNECT api.anthropic.com:443" in proxy_log, proxy_log
            assert claude_dropped() == dropped, (dropped, claude_dropped())

        with subtest("restart container@temporal: schema reruns cleanly, workflows still run"):
            host.succeed("systemctl restart container@temporal.service")
            host.wait_for_unit("container@temporal.service")
            wait_temporal()
            host.succeed(tc("systemctl show -p ExecMainStatus temporal-schema | grep -x ExecMainStatus=0"))
            namespace_applied()
            hello()

        with subtest("restart container@agent: worker returns, workflows still run"):
            host.succeed("systemctl restart container@agent.service")
            host.wait_for_unit("container@agent.service")
            wait_worker()
            hello()

        with subtest("WaitForUpstream end to end: WAITING, HELD, released, DONE, the agent restarted in WAIT_CI"):
            import datetime
            import hashlib
            tcli = f"{TCLI} --address 127.0.0.1:7233"
            wid = "wfu-" + hashlib.sha256(b"merged github.com/up/stream/1").hexdigest()[:16]
            bot_email = "4242+wfu-test[bot]@users.noreply.github.com"

            def ctl(action, **body):
                data = shlex.quote(json.dumps(body))
                return json.loads(internet.succeed(
                    "curl -sS -f -X POST -H 'Content-Type: application/json'"
                    f" -d {data} http://127.0.0.1:8080/ctl/{action}"
                ))

            def wait_phase(phase, timeout=300):
                query = shlex.quote(f"WorkflowId='{wid}' AND WfuState='{phase}'")
                host.wait_until_succeeds(tc(f"{tcli} workflow list -q {query} -o json | grep -q workflowId"), timeout=timeout)

            def record_bodies():
                return [c["body"] for c in ctl("state")["comments"] if c["issue"] == 590 and f"wfu:record {wid[4:]} " in c["body"]]

            def sessions():
                return host.succeed(ac("cat /var/lib/claude-runner/stub.log 2>/dev/null | grep -c argv || true")).strip()

            def table_held():
                # A held phase cell of the tracking table (record comments say
                # "`held`, attempts"); ctl fails the test if fakegh does.
                return "| `held` |" in ctl("state")["tracking_issue"]["body"]

            def worker_up():
                host.wait_until_succeeds(ac("systemctl is-active wfu-worker"), timeout=120)
                host.wait_until_succeeds(tc(f"{tcli} schedule describe --schedule-id wfu-reconcile"), timeout=120)

            worker_up()
            host.succeed(tc(f"{tcli} schedule trigger --schedule-id wfu-reconcile"))
            wait_phase("waiting")
            assert ctl("state")["pulls"] == []

            ctl("upstream-merged")
            wait_phase("held", timeout=600)
            host.succeed(tc(f"{tcli} schedule trigger --schedule-id wfu-reconcile"))
            retry(lambda _: table_held(), timeout=datetime.timedelta(seconds=120))
            st = ctl("state")
            assert st["pulls"] == [], st["pulls"]
            assert not [b for b in st["branches"] if b.startswith("wait-for/")], st["branches"]
            [held] = record_bodies()
            assert "`held`" in held and "hold switch" in held and "Delete this comment" not in held, held
            assert sessions() == "0"

            # Release: a runtime drop-in in /run turns the switch off. The
            # container restart below wipes /run, so the drop-in is created
            # again after it and the key stays released for the rest of the
            # e2e (WAIT_CI's and AWAIT_REVIEW's marker updates go through).
            release = ac(
                "mkdir -p /run/systemd/system/wfu-worker.service.d"
                " && printf '[Service]\\nEnvironment=WFU_HOLD_BEFORE_EDIT=0\\n'"
                " > /run/systemd/system/wfu-worker.service.d/hold.conf"
                " && systemctl daemon-reload && systemctl restart wfu-worker"
            )
            host.succeed(release)
            wait_phase("wait_ci", timeout=600)
            st = ctl("state")
            assert len(st["pulls"]) == 1, st["pulls"]
            pr = st["pulls"][0]
            commits = st["commits"][str(pr["number"])]
            assert commits and all(
                c["commit"]["author"]["email"] == bot_email == c["commit"]["committer"]["email"]
                for c in commits
            ), commits

            host.succeed("systemctl restart container@agent.service")
            host.wait_for_unit("container@agent.service")
            worker_up()
            host.succeed(release)
            worker_up()
            assert "WFU_HOLD_BEFORE_EDIT=0" in host.succeed(ac("systemctl show -p Environment wfu-worker"))
            wait_phase("wait_ci")

            ctl("ci-green", sha=commits[0]["sha"], branch=pr["head"]["ref"])
            wait_phase("await_review")
            # Released after the restart: AWAIT_REVIEW's marker update went through.
            [marker] = [c["body"] for c in ctl("state")["comments"] if c["issue"] == pr["number"] and "wfu:log" in c["body"]]
            assert '"await_review_started_at": null' not in marker, marker
            ctl("merge", number=pr["number"])
            wait_phase("done")
            host.wait_until_succeeds(
                tc(f"{tcli} workflow describe -w {wid} -o json | grep -q WORKFLOW_EXECUTION_STATUS_COMPLETED"),
                timeout=120,
            )

            st = ctl("state")
            assert len(st["pulls"]) == 1 and st["pulls"][0]["merged"], st["pulls"]
            pr = st["pulls"][0]
            assert not pr["draft"], pr
            assert pr["requested_reviewers"] == [{"login": "matteo-pacini"}], pr
            assert "deploy" in pr["body"], pr["body"]
            assert st["branch_pushes"] == {pr["head"]["ref"]: 1}, st["branch_pushes"]
            assert "up/stream#1" not in st["master_tag_file"], st["master_tag_file"]
            assert [c for c in st["comments"] if c["issue"] == pr["number"]], st["comments"]
            # The held record, never deleted, was rewritten on release and
            # closed at DONE; the table no longer lists the key.
            [record] = record_bodies()
            assert "`done`" in record and "held" not in record, record
            host.succeed(tc(f"{tcli} schedule trigger --schedule-id wfu-reconcile"))
            retry(lambda _: not table_held(), timeout=datetime.timedelta(seconds=120))
            assert "<!-- wfu:table -->" in ctl("state")["tracking_issue"]["body"]
            assert sessions() == "1", sessions()
    except Exception:
        dump()
        raise
  '';
}
