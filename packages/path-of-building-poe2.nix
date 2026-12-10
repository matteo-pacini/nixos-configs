{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  rsync,
  rusty-path-of-building,
  writeShellScript,
}:

let
  # rusty-path-of-building must be at least the version listed for this
  # release in https://github.com/meehl/rusty-pob-manifest/blob/main/Compatibility_pob2.lua
  version = "0.24.0";
  rsyncBin = "${rsync}/bin/rsync";

  launcher = writeShellScript "pob2" ''
    set -euo pipefail
    base="''${XDG_DATA_HOME:-$HOME/.local/share}/path-of-building-poe2"
    dir="$base/native"
    userdir="$dir/userdata/Path of Building (PoE2)"
    # Builds and settings from the portable Windows layout in app/, copied once.
    if [ ! -e "$userdir" ] && [ -d "$base/app/Builds" ]; then
      mkdir -p "$userdir"
      cp -a "$base/app/Builds" "$userdir/"
      if [ -f "$base/app/Settings.xml" ]; then
        cp -a "$base/app/Settings.xml" "$userdir/"
      fi
    fi
    mkdir -p "$dir"
    chmod -R u+w "$dir"
    # rusty-path-of-building uses the cwd as the script dir (skipping its own
    # downloader) only when it holds Launch.lua; it resolves symlinks, so the
    # tree is copied, not linked, and userdata/ lives next to it.
    ${rsyncBin} -a --delete --chmod=u+w --exclude /userdata "@shareDir@/" "$dir/"
    cd "$dir"
    exec ${lib.getExe rusty-path-of-building} poe2 "$@"
  '';
in

stdenvNoCC.mkDerivation {
  pname = "path-of-building-poe2";
  inherit version;

  src = fetchFromGitHub {
    owner = "PathOfBuildingCommunity";
    repo = "PathOfBuilding-PoE2";
    tag = "v${version}";
    hash = "sha256-/ppUyo48NRS0dgsrvPMvPIrQa08kCwHUwOJeEh03DCo=";
  };

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    shareDir="$out/share/path-of-building-poe2"
    mkdir -p "$shareDir" "$out/bin"
    cp -r src/. "$shareDir/"
    cp -r runtime/lua "$shareDir/lua"
    cp manifest.xml help.txt changelog.txt LICENSE.md "$shareDir/"
    # A branch and platform take PoB out of dev mode; the stub turns off its
    # updater, since the version is pinned here.
    substituteInPlace "$shareDir/manifest.xml" \
      --replace-fail '<Version number="${version}" />' \
        '<Version number="${version}" branch="master" platform="linux" />'
    echo 'return "none"' > "$shareDir/UpdateCheck.lua"
    substitute ${launcher} "$out/bin/pob2" \
      --replace-fail "@shareDir@" "$shareDir"
    chmod +x "$out/bin/pob2"
    runHook postInstall
  '';

  meta = {
    description = "Path of Building Community fork for Path of Exile 2, run by rusty-path-of-building";
    homepage = "https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
    mainProgram = "pob2";
  };
}
