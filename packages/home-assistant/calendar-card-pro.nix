{
  buildNpmPackage,
  fetchFromGitHub,
}:

buildNpmPackage rec {
  pname = "calendar-card-pro";
  version = "7.2.0";

  src = fetchFromGitHub {
    owner = "alexpfau";
    repo = "calendar-card-pro";
    tag = "v${version}";
    hash = "sha256-HLNrIfByQLfI++KbxEoCYo+dlkPKXxZN/mjwQQXcLLk=";
  };

  npmDepsHash = "sha256-/9ncAeB64su+YBcH8yr9pWk61QTOlyLze137//oXkd4=";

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
