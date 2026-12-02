# The shell's QML through qmllint, laid out as Quickshell's scanner sees it,
# against Quickshell's and Qt's installed QML; its `qs ipc call`s (binds and
# QML) against its IpcHandlers; its QML and JavaScript against the built-in
# methods Qt's JavaScript engine has (node, which runs the panels' tests, has
# more); then each of those on a copy with one fault planted, which must
# fail. See run.sh; accepted warnings are in allowlist.
# hostLua: a host's generated host.lua, whose rescue binds are checked too.
{ pkgs, hostLua }:
pkgs.runCommand "quickshell-lint"
  {
    nativeBuildInputs = [
      pkgs.kdePackages.qtdeclarative
      pkgs.jq
      pkgs.nodejs
    ];
    QT_PLUGIN_PATH = "${pkgs.kdePackages.qtbase}/lib/qt-6/plugins";
    QML_IMPORT_PATH = "${pkgs.kdePackages.qtdeclarative}/lib/qt-6/qml";
  }
  ''
    bash ${./.}/run.sh ${../../user/quickshell} \
      ${../../user/hypr/bindings.lua} ${../../defaults/hypr/rescue.lua} ${hostLua} \
      ${pkgs.quickshell}/lib/qt-6/qml ${pkgs.kdePackages.qtdeclarative}/lib/qt-6/qml
    touch $out
  ''
