# OpenMono, opencode's monospace family, in its Nerd Font build: four styles
# (Regular, Italic, Bold, Bold Italic), family "OpenMono Nerd".
{
  lib,
  stdenvNoCC,
  fetchzip,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "openmono-nerd";
  version = "1.001";

  src = fetchzip {
    url = "https://github.com/anomalyco/openmono/releases/download/v${finalAttrs.version}/OpenMonoNerd-${finalAttrs.version}.zip";
    hash = "sha256-amkYYg7UxD2c70KpXrFATAtILtQ1RGYH+9dMOd/3x9w=";
  };

  installPhase = ''
    runHook preInstall
    install -Dm644 ttf/*.ttf -t $out/share/fonts/truetype/OpenMonoNerd
    install -Dm644 OFL.txt NERD-FONTS.md -t $out/share/doc/openmono-nerd
    cp -r licenses $out/share/doc/openmono-nerd/
    runHook postInstall
  '';

  meta = {
    description = "OpenMono monospace font family, patched with Nerd Fonts glyphs";
    homepage = "https://github.com/anomalyco/openmono";
    license = lib.licenses.ofl;
    platforms = lib.platforms.all;
  };
})
