# WaitForUpstream: the wfu Python package and its test check.
#   package      wfu with the worker's dependencies; bin/wfu-worker
#   runnerEnv    Python with wfu and claude-agent-sdk; bin/claude-runner
#   tests        wfu-tests: every pytest marker, offline, in the build sandbox
#                (nix build -L .#checks.x86_64-linux.wfu-tests)
{ pkgs }:
let
  inherit (pkgs) lib;
  ps = pkgs.python3Packages;

  package = ps.buildPythonPackage {
    pname = "wfu";
    version = "0.1.0";
    pyproject = true;
    # Without tests/, so a test change rebuilds only the check.
    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [
        ./pyproject.toml
        ./src
      ];
    };
    build-system = [ ps.setuptools ];
    dependencies = with ps; [
      temporalio
      pyjwt
      cryptography
      brotli
      ijson
      pydantic
    ];
    pythonImportsCheck = [ "wfu" ];
  };

  runnerEnv = pkgs.python3.withPackages (_: [
    package
    ps.claude-agent-sdk
  ]);

  # sdk-java's test server, what start_time_skipping() would download for
  # temporalio 1.36.1; pinned here because the sandbox has no network.
  testServer = pkgs.stdenv.mkDerivation {
    pname = "temporal-test-server";
    version = "1.41.1";
    src = pkgs.fetchurl {
      url = "https://github.com/temporalio/sdk-java/releases/download/v1.41.1/temporal-test-server_1.41.1_linux_amd64.tar.gz";
      hash = "sha256-9Xf/qoDndahUpo70d2j5czfs30o/Ft/Y1RyzqnO9kFY=";
    };
    nativeBuildInputs = [ pkgs.autoPatchelfHook ];
    # A GraalVM native image; stripping it was never tried.
    dontStrip = true;
    installPhase = "install -Dm755 temporal-test-server $out/bin/temporal-test-server";
  };

  # Nix's own verdicts, so versions.py is checked against the function the
  # `version` condition mirrors: cmp is builtins.compareVersions a b.
  versionPairs = [
    [
      "1.0"
      "1.0"
    ]
    [
      "1.0"
      "1.0.0"
    ]
    [
      "1.0"
      "1.1"
    ]
    [
      "1.9"
      "1.10"
    ]
    [
      "1.2.3"
      "1.2.3.4"
    ]
    [
      "2.1.40"
      "2.1.334"
    ]
    [
      "24.05"
      "24.11"
    ]
    [
      "1.0pre"
      "1.0"
    ]
    [
      "1.0pre1"
      "1.0"
    ]
    [
      "1.0pre-git"
      "1.0"
    ]
    [
      "1.0rc1"
      "1.0"
    ]
    [
      "1.0-rc1"
      "1.0"
    ]
    [
      "0.9.9"
      "1.0rc1"
    ]
    [
      "2.0.0-alpha.1"
      "2.0.0"
    ]
    [
      "1.0alpha"
      "1.0beta"
    ]
    [
      "1.0beta"
      "1.0rc"
    ]
    [
      "1.0a"
      "1.0"
    ]
    [
      "1.2"
      "1.2a"
    ]
    [
      "1.2a"
      "1.2b"
    ]
    [
      "1.2.3"
      "1.2.3+git"
    ]
    [
      "1.0"
      "1.0-unstable-2024-05-01"
    ]
    [
      "0-unstable-2024-01-01"
      "0.1"
    ]
    [
      "unstable-2024-01-01"
      "unstable-2024-02-01"
    ]
    [
      "2024-01-01"
      "2024-1-2"
    ]
    [
      "20240101"
      "20241231"
    ]
    [
      "1.0.0"
      "v1.0.0"
    ]
    [
      "r45"
      "r123"
    ]
    [
      "1_2"
      "1.2"
    ]
    [
      ""
      "0"
    ]
  ];
  versionVectors = pkgs.writeText "wfu-version-vectors.json" (
    builtins.toJSON (
      lib.concatMap (
        p:
        let
          a = builtins.elemAt p 0;
          b = builtins.elemAt p 1;
        in
        [
          {
            inherit a b;
            cmp = builtins.compareVersions a b;
          }
          {
            a = b;
            b = a;
            cmp = builtins.compareVersions b a;
          }
        ]
      ) versionPairs
    )
  );

  testEnv = pkgs.python3.withPackages (_: [
    package
    ps.claude-agent-sdk
    ps.pytest
    ps.pytest-asyncio
    ps.pytest-xdist
    ps.aiohttp
    ps.pyyaml
  ]);

  tests =
    pkgs.runCommand "wfu-tests"
      {
        nativeBuildInputs = [
          testEnv
          pkgs.git
          pkgs.nixfmt
          pkgs.bash
        ];
        src = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.unions [
            ./pyproject.toml
            ./tests
          ];
        };
        WFU_TEMPORAL_CLI = "${pkgs.temporal-cli}/bin/temporal";
        WFU_TEST_SERVER = "${testServer}/bin/temporal-test-server";
        WFU_CLAUDE_BIN = "${pkgs.claude-code}/bin/claude";
        WFU_VERSION_VECTORS = "${versionVectors}";
        # Repository files the tests read: the parity rows (S05, P14), the CI
        # sandbox check and V04's append-only lint. Single store paths, so
        # the rest of the repo does not rebuild this check.
        WFU_WAIT_FOR_SH = "${../../../../../tests/repo/wait-for.sh}";
        WFU_COMMITS_SH = "${../../../../../.github/scripts/lint/commits.sh}";
        WFU_PR_BUILD_YML = "${../../../../../.github/workflows/pr-build.yml}";
        WFU_HISTORIES_SH = "${../../../../../.github/scripts/lint/histories.sh}";
      }
      ''
        cp -r --no-preserve=mode "$src" wfu
        cd wfu
        export HOME=$TMPDIR
        # One worker (each runs its own Temporal servers) per CPU the build
        # may use, at most 36, Nexus' budget. nproc counts the CPU affinity
        # (4 on GitHub's runners) and, where a cgroup v2 filesystem is
        # mounted, a cpu.max quota rounded to the nearest CPU (at least 1);
        # the Nix sandbox mounts none, so a quota counts only in an
        # unsandboxed run. NIX_BUILD_CORES is ignored:
        # --cores does not bound this check, and the default (8 on Nexus)
        # would cap it there.
        workers=$(nproc)
        workers=$((workers < 36 ? workers : 36))
        # tests/conftest.py makes the work units and their order, which
        # loadscope's reorder would undo.
        pytest -p no:cacheprovider -ra -n "$workers" --dist loadgroup \
          --no-loadscope-reorder --junitxml="$TMPDIR/junit.xml"
        # A skip is a harness that did not run (an unset variable, a failed
        # import), so it fails the check like a failure; -ra above says why.
        python3 -c 'import sys, xml.etree.ElementTree as E; n = sum(int(s.get("skipped", 0)) for s in E.parse(sys.argv[1]).iter("testsuite")); sys.exit(f"wfu-tests: {n} skipped" if n else 0)' "$TMPDIR/junit.xml"
        touch $out
      '';
in
{
  inherit
    package
    runnerEnv
    testServer
    tests
    ;
}
