pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import qs
import "recording.js" as R

// What Bar.qml and Recording.qml share: where the panel is open, and the
// replay recorder's state as desk-replay writes it
// ($XDG_RUNTIME_DIR/desk/replay.json) with gamemoded's
// ($XDG_RUNTIME_DIR/desk/gamemode.json). Both files are replaced by rename
// and watched, on a host with the recording panel (custom.desk.panels.recording)
// only; nothing else runs while the panel is closed.
Singleton {
    id: root

    // Name of the monitor the panel is open on, or "" while it is closed.
    property string screen: ""
    readonly property bool open: screen !== ""
    readonly property bool enabled: Host.panels.recording === true
    readonly property string directory: (Quickshell.env("XDG_RUNTIME_DIR") || "/run/user/" + Quickshell.env("UID")) + "/desk"

    property string replayText: ""
    property string gamemodeText: ""
    // recording.js's reading; null while desk-replay is not running.
    readonly property var replay: R.read(replayText)
    // The newest reading that was not null, kept while desk-replay is down
    // so the panel can show its last settings; null until the first.
    property var lastReplay: null
    readonly property var gamemode: R.readGamemode(gamemodeText)
    // Goes up by one for each save seen after the first reading; the bar's
    // items blink on it.
    property int blinkCount: 0
    // lastSave.seq at the previous reading; undefined before the first.
    property var seenSeq: undefined

    // Asks Recording.qml to open the panel on `screen`, or close it.
    signal toggleRequested(string screen)

    onReplayChanged: {
        const s = R.seq(replay);
        if (R.blinks(seenSeq, s))
            blinkCount++;
        seenSeq = s;
        if (replay !== null)
            lastReplay = replay;
    }

    FileView {
        id: replayFile

        path: root.enabled ? root.directory + "/replay.json" : ""
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: root.replayText = text()
        onLoadFailed: root.replayText = ""
    }

    FileView {
        id: gamemodeFile

        path: root.enabled ? root.directory + "/gamemode.json" : ""
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: root.gamemodeText = text()
        onLoadFailed: root.gamemodeText = ""
    }

    // FileView watches its file and that file's directory, and neither can
    // be watched before it exists. Until both files are there, this watches
    // the directory and its parent, so a directory created later is seen; a
    // change reloads both, which sets up their own watches again.
    FileView {
        path: root.enabled ? root.directory : ""
        preload: false
        watchChanges: root.replayText === "" || root.gamemodeText === ""
        printErrors: false
        onFileChanged: {
            replayFile.reload();
            gamemodeFile.reload();
        }
    }
}
