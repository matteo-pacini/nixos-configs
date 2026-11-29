{
  buildNpmPackage,
  fetchFromGitHub,
}:

buildNpmPackage rec {
  pname = "calendar-card-pro";
  version = "4.0.0";

  src = fetchFromGitHub {
    owner = "alexpfau";
    repo = "calendar-card-pro";
    tag = "v${version}";
    hash = "sha256-ZwCJZHRoyie/WkwsNATD5iDlDqJOIPg35C/gwCOap0I=";
  };

  npmDepsHash = "sha256-+HILd9NxNmMoW6VkDdUW4CGQ4xAUjQ0+V5qMHyafmow=";

  # Ships two chunks: the card lazily imports ./editor.js, so both must land in
  # the merged lovelace module dir. No other module on Nexus ships an
  # editor.js, so the buildEnv merge is safe.
  installPhase = ''
    runHook preInstall

    mkdir $out
    cp dist/calendar-card-pro.js dist/editor.js $out/

    runHook postInstall
  '';
}
