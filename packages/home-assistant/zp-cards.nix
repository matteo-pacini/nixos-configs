{
  stdenvNoCC,
  fetchFromGitHub,
}:

stdenvNoCC.mkDerivation rec {
  pname = "zp-cards";
  version = "1.1.0";

  src = fetchFromGitHub {
    owner = "matteo-pacini";
    repo = "ZPCards";
    tag = "v${version}";
    hash = "sha256-dXpwQWLP5cHtfdHie/TViMSehU8WBU2yhsnkNk5qXS0=";
  };

  installPhase = ''
    runHook preInstall

    install -Dm444 zp-cards.js $out/zp-cards.js

    runHook postInstall
  '';

  passthru.entrypoint = "zp-cards.js";
}
