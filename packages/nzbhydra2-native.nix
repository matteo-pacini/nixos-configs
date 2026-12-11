{
  lib,
  stdenv,
  makeWrapper,
  python3,
  nixosTests,
  maven,
  fetchFromGitHub,
  fetchurl,
  buildNpmPackage,
  graalvmPackages,
  nodejs_26,
  nix-update-script,
  xmlstarlet,
}:

let
  version = "9.4.0";

  graalvm = graalvmPackages.graalvm-ce;

  src = fetchFromGitHub {
    owner = "theotherp";
    repo = "nzbhydra2";
    tag = "v${version}";
    hash = "sha256-Hl6WmvE0KgaxmuybOqmvaZ2i1nS6eJUyw2kYMyMiwnA=";
  };

  # Version must match graalvm.metadata.version in core/pom.xml.
  reachabilityMetadata = fetchurl {
    url = "https://github.com/oracle/graalvm-reachability-metadata/releases/download/1.0.7/graalvm-reachability-metadata-1.0.7.zip";
    hash = "sha256-RoHKEDYONQVR34JrNHzxnx7Byi3CGBv+GnFzyBOyqF0=";
  };

  # Skip some plugins not required for NixOS packaging to reduce required dependencies.
  # Also skip the integration tests because they don't work in the sandbox.
  projectFilter = "--projects ${
    lib.concatMapStringsSep "," (x: "!org.nzbhydra:${x}") [
      "github-release-plugin"
      "discordreleaser"
      "releases"
      "generic-release"
      "linux-amd64-release"
      "linux-arm64-release"
      "windows-release"
      "tests"
    ]
  },!org.nzbhydra.tests:system";

  timestampParameter = "-Dproject.build.outputTimestamp=1980-01-01T00:00:02Z";

  # Same profiles as upstream's release build (misc/buildLinuxCore/amd64/buildInContainer.sh).
  # They are also active in the deps fetch, so that it downloads native-maven-plugin.
  nativeParameters = lib.concatStringsSep " " [
    timestampParameter
    "-Dexec.skip=true"
    "-Pnative,strictReflection"
    # Heap of the native-image builder, in GB.
    "-Dnative-maven-plugin.xmx=8"
  ];

  # The UI is built by the `frontend` derivation; the exec plugin would run `npm ci`, which needs network access.
  parameters = "${projectFilter} ${nativeParameters}";

  frontend = buildNpmPackage {
    pname = "nzbhydra2-frontend";
    inherit version src;

    sourceRoot = "${src.name}/core/ui-react";

    nodejs = nodejs_26;

    npmDepsHash = "sha256-qG6LMORc2Gr9sxOR4zdnxDnNX10RIW3xukF8V42y71g=";

    installPhase = ''
      runHook preInstall

      cp -r dist $out

      runHook postInstall
    '';
  };

  copyFrontend = ''
    mkdir -p core/target/classes/static
    cp -r ${frontend} core/target/classes/static/react
    chmod -R u+w core/target/classes/static/react
  '';
in
maven.buildMavenPackage {
  pname = "nzbhydra2";
  inherit version src;

  mvnHash = "sha256-WxZe8g99Aaezi3YaRv49dtJYduU7LCYGMQFFjPUEnWY=";

  # The localReachabilityMetadata profile in core/pom.xml activates when this file exists,
  # so native-maven-plugin reads the metadata from it instead of downloading it.
  postPatch = ''
    cp ${reachabilityMetadata} core/graalvm-reachability-metadata.zip
  '';

  mvnFetchExtraArgs.preBuild = ''
    mvn -nsu "${timestampParameter}" --projects org.nzbhydra:github-release-plugin "-Dmaven.repo.local=$out/.m2" clean install
  ''
  + copyFrontend;

  mvnFetchExtraArgs.postInstall = ''
    ${lib.getExe xmlstarlet} ed -L -u "/metadata/versioning/lastUpdated" -v "0" $out/.m2/org/nzbhydra/github-release-plugin/maven-metadata-local.xml
  '';

  # Spring AOT processing (process-aot, in the native profile) starts the application; this makes it use an
  # in-memory database. Build time only: at runtime it would do the same, so it must not reach the wrapper.
  mvnFetchExtraArgs.env.HYDRA_NATIVE_BUILD = "true";
  env = {
    HYDRA_NATIVE_BUILD = "true";
  }
  // lib.optionalAttrs (stdenv.hostPlatform.isLinux && stdenv.hostPlatform.isAarch64) {
    # Read by native-image in addition to the buildArgs in core/pom.xml. The image runs only on kernels whose
    # page size is at most this, and aarch64 kernels use 4K, 16K or 64K. Same as buildGraalvmNativeImage.
    NATIVE_IMAGE_OPTIONS = "-H:PageSize=64K";
  };

  mvnJdk = graalvm;

  # The tests are not part of upstream's native build, and they would add their dependencies to the deps fetch.
  doCheck = false;

  # `native:compile` on core needs the other modules in the local repository.
  mvnGoal = "install";
  mvnDepsParameters = parameters;
  mvnParameters = parameters;

  nativeBuildInputs = [
    makeWrapper
  ];

  preBuild = copyFrontend;

  postBuild = ''
    mvn -o -nsu "-Dmaven.repo.local=$mvnDeps/.m2" -DskipTests ${nativeParameters} \
      --projects org.nzbhydra:core native:compile
  '';

  requiredSystemFeatures = [ "big-parallel" ];

  # Upstream's release ships core/target/core without the JDK libraries native-image writes next to it;
  # with libawt.so present the folder browser aborts the process (misc/run_systemtest.py).
  installPhase = ''
    runHook preInstall

    install -D -m 755 core/target/core "$out/lib/nzbhydra2/core"
    touch "$out/lib/nzbhydra2/readme.md"
    install -D -m 755 "other/wrapper/nzbhydra2wrapperPy3.py" "$out/lib/nzbhydra2/nzbhydra2wrapperPy3.py"

    makeWrapper ${lib.getExe python3} "$out/bin/nzbhydra2" \
      --add-flags "$out/lib/nzbhydra2/nzbhydra2wrapperPy3.py"

    runHook postInstall
  '';

  disallowedReferences = [ graalvm ];

  passthru = {
    inherit frontend;
    tests = {
      inherit (nixosTests) nzbhydra2;
    };
    updateScript = nix-update-script {
      extraArgs = [
        "--subpackage"
        "frontend"
      ];
    };
  };

  meta = {
    description = "Usenet meta search";
    homepage = "https://github.com/theotherp/nzbhydra2";
    changelog = "https://github.com/theotherp/nzbhydra2/releases/tag/v${version}";
    license = lib.licenses.gpl3Only;
    maintainers = with lib.maintainers; [
      AAAAAASomeThingsFailToEvaluate
    ];
    platforms = lib.platforms.linux;
    mainProgram = "nzbhydra2";
  };
}
