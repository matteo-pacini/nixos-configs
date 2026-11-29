{
  buildNpmPackage,
  fetchFromGitHub,
}:

buildNpmPackage rec {
  pname = "calendar-card-pro";
  version = "6.1.1";

  src = fetchFromGitHub {
    owner = "alexpfau";
    repo = "calendar-card-pro";
    tag = "v${version}";
    hash = "sha256-3dTQJDYblcFIduamKbcbQbvEBbqS60A5tZygVSza/sM=";
  };

  npmDepsHash = "sha256-3s5LBRMMYaVOzVieN+rV1bdFDBtFjoOdgwBjFraxvWQ=";

  # Ships chunks beside the card: it lazily imports ./editor.js, which loads
  # ./editor-<locale>.js for its translations, so every one must land in the
  # merged lovelace module dir. No other module on Nexus ships an editor*.js,
  # so the buildEnv merge is safe.
  installPhase = ''
    runHook preInstall

    mkdir $out
    cp dist/*.js $out/

    runHook postInstall
  '';
}
