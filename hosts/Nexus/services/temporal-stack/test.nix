# VM test of the temporal stack (default.nix beside it), on Nexus' packages:
#   nix build -L .#checks.x86_64-linux.nexus-temporal-tests
# The host node imports the real module. Test-only: the external interface is
# eth1, a dummy token stands in for the agenix secret, and Caddy and the
# backup copy (caddy.nix, backup.nix) are not here. The VMs have no internet,
# so Claude Code runs only offline (--version); a real API call is not tested.
#
# Network: one LAN segment carrying a private node (lan, 192.168.1.2) and an
# "internet" node on a public-looking address (internet, 203.0.113.10). The
# host is 192.168.1.1 and 203.0.113.1 on eth1, like Nexus' eno1 that reaches
# both the LAN and the internet.
{ pkgs }:
let
  curl = "${pkgs.curl}/bin/curl -sS -m 5 -o /dev/null -w '%{http_code}'";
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
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
        {
          address = "203.0.113.10";
          prefixLength = 24;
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
        }
      ];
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
      networking.nat.externalInterface = lib.mkForce "eth1";

      environment.etc."test-claude-oauth".text = "test-dummy-token";
      environment.systemPackages = [ pkgs.curl ];
    };

  testScript = ''
    import json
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

    try:
        start_all()
        lan.wait_for_unit("web.service")
        internet.wait_for_unit("web.service")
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

        with subtest("host table: the agent reaches temporal only on 7233"):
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

        with subtest("restart container@temporal: schema reruns cleanly, workflows still run"):
            host.succeed("systemctl restart container@temporal.service")
            host.wait_for_unit("container@temporal.service")
            wait_temporal()
            host.succeed(tc("systemctl show -p ExecMainStatus temporal-schema | grep -x ExecMainStatus=0"))
            hello()

        with subtest("restart container@agent: worker returns, workflows still run"):
            host.succeed("systemctl restart container@agent.service")
            host.wait_for_unit("container@agent.service")
            wait_worker()
            hello()
    except Exception:
        dump()
        raise
  '';
}
