{
  buildNpmPackage,
  fetchFromGitHub,
}:

buildNpmPackage rec {
  pname = "calendar-card-pro";
  version = "7.0.0";

  src = fetchFromGitHub {
    owner = "alexpfau";
    repo = "calendar-card-pro";
    tag = "v${version}";
    hash = "sha256-jyx/iQe36oDe3cMbSLeKhN0LhHTD7nohFPCxz5an9BM=";
  };

  npmDepsHash = "sha256-tf8uHTqVfapmIDks2qW8rARAmkqr3c3iRTfDG6SukIA=";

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
