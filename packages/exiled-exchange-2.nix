{
  lib,
  buildNpmPackage,
  fetchFromGitHub,
  electron_43,
  makeWrapper,
  jq,
  node-gyp,
  libx11,
  libxcb,
  libxrandr,
  libxt,
  libxtst,
  xorgproto,
}:

let
  # On Electron 44 and 45 the price-check widget only flashes over the game
  # (Hyprland, XWayland); 43 keeps it up, as the upstream AppImage's 40 does.
  # The AppImage's own app code behaves the same on each, so it is Electron.
  # WAIT-FOR manual: none (checked 2026-12-04)
  electron = electron_43;
in
buildNpmPackage (finalAttrs: {
  pname = "exiled-exchange-2";
  version = "0.16.3";

  src = fetchFromGitHub {
    owner = "Kvan7";
    repo = "Exiled-Exchange-2";
    tag = "v${finalAttrs.version}";
    hash = "sha256-yGP9u4lidmzKJgryW1oS5ooZ2OUdtZ5afy9RtAEUQZI=";
  };

  sourceRoot = "${finalAttrs.src.name}/main";

  npmDepsHash = "sha256-goAtiS7vF6rtwdkImtLa/wXL9DARsf7vcKhbGSjgBeo=";

  env = {
    ELECTRON_SKIP_BINARY_DOWNLOAD = "1";
    # build/script.mjs imports the electron npm package, which throws unless
    # it finds a binary.
    ELECTRON_OVERRIDE_DIST_PATH = electron.dist;
    # electron-overlay-window 4.0.2, the version upstream's lockfile pins,
    # fails on GCC >= 14; 4.1.0 has the fix. Drop this once EE2's
    # main/package-lock.json has electron-overlay-window >= 4.1.0.
    # WAIT-FOR manual: https://github.com/SnosMe/electron-overlay-window/pull/52 (checked 2026-12-04)
    NIX_CFLAGS_COMPILE = "-Wno-error=incompatible-pointer-types";
  };

  # The native modules' install scripts would pick their bundled prebuilt
  # .node files; preBuild builds them from source instead.
  npmRebuildFlags = [ "--ignore-scripts" ];

  nativeBuildInputs = [
    makeWrapper
    jq
    node-gyp
  ];

  buildInputs = [
    libx11
    libxcb
    libxrandr
    libxt
    libxtst
    xorgproto
  ];

  preBuild = ''
    for module in uiohook-napi electron-overlay-window; do
      pushd node_modules/$module
      rm -r prebuilds
      node-gyp rebuild --nodedir=${electron.headers}
      find build -type f -not -regex 'build/Release/[^/]*\.node' -delete
      find build -type d -empty -delete
      popd
    done
  '';

  installPhase = ''
    runHook preInstall

    # electron-overlay-window's peer dependency on electron would keep the npm
    # electron package and its downloader in the production tree; the app
    # gets electron from the runtime.
    jq 'del(.packages."node_modules/electron-overlay-window".peerDependencies)' \
      package-lock.json > package-lock.json.new
    mv package-lock.json.new package-lock.json
    npm prune --omit=dev --omit=optional --no-save
    find node_modules -maxdepth 1 -type d -empty -delete

    app=$out/share/exiled-exchange-2
    mkdir -p $app
    jq '.main = "main.js" | del(.scripts, .devDependencies, .optionalDependencies)' \
      package.json > $app/package.json
    cp dist/main.js dist/vision.js $app/
    cp -r ${finalAttrs.passthru.renderer}/. $app/
    cp -r node_modules $app/

    makeWrapper ${lib.getExe electron} $out/bin/exiled-exchange-2 \
      --add-flags $app

    # ee2 forces X11 mode (Electron on Wayland is broken for this app).
    makeWrapper $out/bin/exiled-exchange-2 $out/bin/ee2 \
      --set XDG_SESSION_TYPE x11 \
      --add-flags "--ozone-platform=x11"

    runHook postInstall
  '';

  passthru.renderer = buildNpmPackage {
    pname = "exiled-exchange-2-renderer";
    inherit (finalAttrs) version src;

    sourceRoot = "${finalAttrs.src.name}/renderer";

    # nix-update moves this hash only with `--subpackage renderer` (packages.sh passes it).
    npmDepsHash = "sha256-xFIvx5K9ZUMhpgmAnKiNxuGSBHlf8UdXBVXCsZDlcnQ=";

    preBuild = ''
      npm run make-index-files
    '';

    installPhase = ''
      runHook preInstall
      cp -r dist $out
      runHook postInstall
    '';
  };

  meta = {
    description = "Path of Exile 2 trade overlay";
    homepage = "https://github.com/Kvan7/Exiled-Exchange-2";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
    mainProgram = "ee2";
  };
})
