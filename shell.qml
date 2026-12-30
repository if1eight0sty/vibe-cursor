//@ pragma Env QS_NO_RELOAD_POPUP=1
pragma ComponentBehavior: Bound

import QtQuick
import Qt5Compat.GraphicalEffects
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Mpris

// Standalone animated cursor pet + Spicy-Lyrics-inspired live karaoke HUD.
// Lives in ~/.local/share/bongo-cursor so dots-hyprland updates never overwrite it.
ShellRoot {
    id: root

    // Swap the GIF anytime by placing a file in ./assets/ and updating this path.
    readonly property url gifSource: Qt.resolvedUrl("assets/dance-anime.gif")
    readonly property string lyricsScript: Quickshell.shellPath("fetch_lyrics.py").toString().replace(/^file:\/\//, "")
    readonly property string configPath: Quickshell.shellPath("config.json").toString().replace(/^file:\/\//, "")

    // Background mode: "frosted" (live blur of hovered window), "album" (album-art tint), or "none"
    property string backgroundMode: "frosted"
    property var configData: ({})
    readonly property bool showBackground: backgroundMode !== "none"
    readonly property bool isFrostedBg: backgroundMode === "frosted"
    readonly property bool isAlbumBg: backgroundMode === "album"
    readonly property int petSize: 100
    readonly property int lyricMaxWidth: 480
    readonly property int lyricGap: 10
    readonly property int offsetX: 25
    readonly property int offsetY: 25
    // Sync offsets (negative = delay lyrics / slower, positive = advance lyrics / faster)
    // Persisted in config.json; Bluetooth A2DP latency is auto-compensated when bluez_output is active.
    property real lyricOffsetSeconds: 0.0
    property real bluetoothOffsetSeconds: -0.25
    property bool isBluetoothAudio: false
    readonly property real effectiveOffsetSeconds: lyricOffsetSeconds + (isBluetoothAudio ? bluetoothOffsetSeconds : 0.0)

    property MprisPlayer activePlayer: null
    property bool isPlaying: false
    property bool hasCursorPos: false
    property real cursorX: 0
    property real cursorY: 0

    // High-frequency interpolated playback position (smooth 30fps karaoke sweep, low D-Bus load)
    property real anchorPos: 0
    property double anchorWallMs: 0
    property real livePos: 0

    // Lyrics state
    property string lastTrackKey: ""
    property string pendingTrackKey: ""
    property var syncedLines: []
    property bool hasLyrics: syncedLines.length > 0
    property int activeLineIndex: -1
    property var activeWords: []
    property string activeLineText: ""
    property string previousLyric: ""
    property string nextLyric: ""
    property bool isInstrumental: false
    property real instrumentalProgress: 0.0
    property real animClock: 0.0

    readonly property bool showLyricPill: root.hasLyrics && (root.activeWords.length > 0 || root.isInstrumental)
    readonly property url artUrl: root.activePlayer?.trackArtUrl ?? ""

    readonly property var focusedMonitor: Hyprland.focusedMonitor
    readonly property real monitorX: focusedMonitor?.x ?? 0
    readonly property real monitorY: focusedMonitor?.y ?? 0

    // Non-music web apps (AI voice bots, calls, meetings) where the cursor pet & lyrics stay hidden
    property var ignoredDomains: [
        "chatgpt.com",
        "chat.openai.com",
        "claude.ai",
        "gemini.google.com",
        "perplexity.ai",
        "grok.com",
        "poe.com",
        "character.ai",
        "copilot.microsoft.com",
        "aistudio.google.com",
        "meet.google.com",
        "zoom.us",
        "teams.microsoft.com",
        "discord.com",
        "slack.com",
        "web.whatsapp.com",
        "web.telegram.org",
        "messenger.com"
    ]

    function isIgnoredPlayer(player: MprisPlayer): bool {
        if (!player) return true;
        const meta = player.metadata ?? {};
        const url = String(meta["xesam:url"] ?? "").toLowerCase();
        const album = String(player.trackAlbum ?? "").toLowerCase();
        const haystack = `${url} ${album}`;
        for (let i = 0; i < root.ignoredDomains.length; i++) {
            const domain = String(root.ignoredDomains[i] ?? "").toLowerCase();
            if (domain.length > 0 && haystack.indexOf(domain) !== -1) {
                return true;
            }
        }
        return false;
    }

    function updatePlayingState(): void {
        let playingPlayer = null;
        for (const player of Mpris.players.values) {
            if (player && (player.playbackState === MprisPlaybackState.Playing || player.isPlaying) && !isIgnoredPlayer(player)) {
                playingPlayer = player;
                break;
            }
        }
        const playerChanged = root.activePlayer !== playingPlayer;
        root.activePlayer = playingPlayer;
        root.isPlaying = playingPlayer !== null;

        if (!root.isPlaying) {
            root.hasCursorPos = false;
        } else {
            if (playerChanged) {
                syncAnchorFromPlayer(true);
            }
            scheduleTrackCheck();
        }
    }

    function applyPositionSample(posSec: real, forceSnap: bool): void {
        const now = Date.now();
        const estimated = root.anchorWallMs > 0
            ? root.anchorPos + (now - root.anchorWallMs) / 1000.0
            : posSec;

        // Lock tightly to real D-Bus playback position (zero cumulative drift)
        if (forceSnap || Math.abs(posSec - estimated) > 0.08) {
            root.anchorPos = posSec;
            root.anchorWallMs = now;
            root.livePos = posSec;
        }
    }

    function syncAnchorFromPlayer(forceSnap: bool): void {
        if (!root.activePlayer) return;
        const bus = String(root.activePlayer.dbusName ?? "");
        const playerName = bus.replace(/^org\.mpris\.MediaPlayer2\./, "");

        if (playerName.length > 0 && !posProbeProc.running) {
            posProbeProc.forceSnapNext = forceSnap;
            posProbeProc.command = ["playerctl", "-p", playerName, "position"];
            posProbeProc.running = true;
            if (!forceSnap) return;
        }

        // Immediate fallback while playerctl probe is in flight (or if playerctl unavailable)
        root.activePlayer.positionChanged();
        applyPositionSample(root.activePlayer.position ?? 0, forceSnap);
    }

    function tickInterpolatedPos(): void {
        if (!root.isPlaying || !root.hasLyrics) return;
        const now = Date.now();
        if (root.anchorWallMs > 0) {
            root.livePos = root.anchorPos + (now - root.anchorWallMs) / 1000.0;
        }
        root.animClock = (now % 100000) / 1000.0;
        updateCurrentLyric();
    }

    function buildTrackKey(player: MprisPlayer): string {
        if (!player) return "";
        const title = (player.trackTitle ?? "").trim();
        const artist = (player.trackArtist ?? "").trim();
        const dur = Math.round(player.length ?? 0);
        if (!title) return "";
        return `${title}||${artist}||${dur}`;
    }

    function clearLyrics(): void {
        root.syncedLines = [];
        root.activeLineIndex = -1;
        root.activeWords = [];
        root.activeLineText = "";
        root.previousLyric = "";
        root.nextLyric = "";
        root.isInstrumental = false;
        root.instrumentalProgress = 0.0;
    }

    function scheduleTrackCheck(): void {
        trackDebounceTimer.restart();
    }

    function checkAndFetchLyrics(): void {
        const player = root.activePlayer;
        const key = buildTrackKey(player);
        if (!key) {
            root.lastTrackKey = "";
            clearLyrics();
            return;
        }
        if (key === root.lastTrackKey) {
            syncAnchorFromPlayer(true);
            updateCurrentLyric();
            return;
        }

        root.lastTrackKey = key;
        root.pendingTrackKey = key;
        clearLyrics();
        syncAnchorFromPlayer(true);

        const meta = player.metadata ?? {};
        const trackId = String(meta["mpris:trackid"] ?? "");
        const trackUrl = String(meta["xesam:url"] ?? "");

        if (lyricsProc.running) {
            lyricsProc.running = false;
        }
        lyricsProc.command = [
            "python3",
            root.lyricsScript,
            "--title", player.trackTitle ?? "",
            "--artist", player.trackArtist ?? "",
            "--album", player.trackAlbum ?? "",
            "--duration", String(Math.round(player.length ?? 0)),
            "--track-id", trackId,
            "--track-url", trackUrl
        ];
        lyricsProc.running = true;
    }

    // O(log n) binary search for active lyric line + instrumental break detection
    function updateCurrentLyric(): void {
        if (!root.activePlayer || !root.hasLyrics) {
            if (root.activeLineIndex !== -1) clearLyrics();
            return;
        }

        const lines = root.syncedLines;
        const pos = root.livePos + root.effectiveOffsetSeconds;

        // Intro instrumental dots before the first vocal line (no dead gap before line 0)
        const firstLine = lines[0];
        if (pos < firstLine.t) {
            if (firstLine.t >= 2.5) {
                root.nextLyric = firstLine.text ?? "";
                root.isInstrumental = true;
                root.instrumentalProgress = Math.max(0, Math.min(1, pos / Math.max(1, firstLine.t)));
            } else {
                root.isInstrumental = false;
            }
            if (root.activeLineIndex !== -1) {
                root.activeLineIndex = -1;
                root.activeWords = [];
                root.activeLineText = "";
            }
            return;
        }

        let lo = 0;
        let hi = lines.length - 1;
        let idx = -1;
        while (lo <= hi) {
            const mid = (lo + hi) >> 1;
            if (lines[mid].t <= pos) {
                idx = mid;
                lo = mid + 1;
            } else {
                hi = mid - 1;
            }
        }

        if (idx < 0) {
            root.isInstrumental = false;
            root.activeWords = [];
            root.activeLineText = "";
            return;
        }

        const line = lines[idx];
        const nextLine = (idx + 1 < lines.length) ? lines[idx + 1] : null;

        // Explicit instrumental marker or long pause after current line ended
        // (stays active right up to nextLine.t so the pill never blinks out)
        const isGapAfterLine = !line.instrumental
            && nextLine !== null
            && line.end > line.t
            && (nextLine.t - line.end) >= 2.6
            && pos > (line.end + 0.45);

        const isOutroDone = !line.instrumental
            && nextLine === null
            && line.end > line.t
            && pos > (line.end + 2.5);

        if (isOutroDone) {
            root.isInstrumental = false;
            if (root.activeLineIndex !== -2) {
                root.activeLineIndex = -2;
                root.activeWords = [];
                root.activeLineText = "";
                root.nextLyric = "";
            }
            return;
        }

        if (line.instrumental || isGapAfterLine) {
            const gapStart = line.instrumental ? line.t : line.end;
            const gapEnd = nextLine ? nextLine.t : (gapStart + 4.0);
            const gapSpan = Math.max(0.5, gapEnd - gapStart);

            root.isInstrumental = nextLine !== null;
            root.instrumentalProgress = Math.max(0, Math.min(1, (pos - gapStart) / gapSpan));

            if (root.activeLineIndex !== -3) {
                root.activeLineIndex = -3;
                root.activeWords = [];
                root.activeLineText = "";
                root.nextLyric = nextLine ? (nextLine.text ?? "") : "";
            }
            return;
        }

        // Populate activeWords BEFORE clearing isInstrumental so showLyricPill never dips to false
        if (root.activeLineIndex !== idx) {
            root.previousLyric = root.activeLineText;
            root.activeLineIndex = idx;
            root.activeWords = line.words ?? [];
            root.activeLineText = line.text ?? "";

            // Find next non-empty line for subtle upcoming preview
            let upcoming = "";
            for (let j = idx + 1; j < lines.length && j <= idx + 2; j++) {
                if (!lines[j].instrumental && lines[j].text && lines[j].text.length > 0) {
                    upcoming = lines[j].text;
                    break;
                }
            }
            root.nextLyric = upcoming;
            root.isInstrumental = false;
            lineEnterAnim.restart();
        } else {
            root.isInstrumental = false;
        }
    }

    Component.onCompleted: updatePlayingState()

    // Live config reader (auto-reloads when config.json changes)
    FileView {
        id: configFile
        path: root.configPath
        watchChanges: true
        onFileChanged: reload()
        onLoadedChanged: {
            if (!loaded) return;
            try {
                const parsed = JSON.parse(text());
                if (parsed && typeof parsed === "object") {
                    root.configData = parsed;
                    const mode = String(parsed.backgroundMode ?? "frosted");
                    if (mode === "frosted" || mode === "album" || mode === "none") {
                        root.backgroundMode = mode;
                    }
                    if (typeof parsed.lyricOffsetSeconds === "number" && !isNaN(parsed.lyricOffsetSeconds)) {
                        root.lyricOffsetSeconds = parsed.lyricOffsetSeconds;
                    }
                    if (typeof parsed.bluetoothOffsetSeconds === "number" && !isNaN(parsed.bluetoothOffsetSeconds)) {
                        root.bluetoothOffsetSeconds = parsed.bluetoothOffsetSeconds;
                    }
                    if (Array.isArray(parsed.ignoredDomains)) {
                        root.ignoredDomains = parsed.ignoredDomains;
                    }
                }
            } catch (e) {
                // Keep defaults on malformed JSON
            }
        }
    }

    function saveConfigPatch(patch: var): void {
        const nextCfg = Object.assign({}, root.configData, patch);
        root.configData = nextCfg;
        configFile.setText(JSON.stringify(nextCfg, null, 2) + "\n");
    }

    function setBackgroundMode(mode: string): string {
        if (mode !== "frosted" && mode !== "album" && mode !== "none") {
            return `invalid mode: ${mode} (use frosted, album, or none)`;
        }
        root.backgroundMode = mode;
        saveConfigPatch({ backgroundMode: mode });
        return mode;
    }

    function setSyncOffset(sec: real): string {
        const clamped = Math.round(Math.max(-3.0, Math.min(3.0, sec)) * 1000) / 1000;
        root.lyricOffsetSeconds = clamped;
        saveConfigPatch({ lyricOffsetSeconds: clamped });
        updateCurrentLyric();
        return `offset=${clamped}s (bt=${root.isBluetoothAudio ? root.bluetoothOffsetSeconds : 0}s, effective=${Math.round(root.effectiveOffsetSeconds * 1000)}ms)`;
    }

    // Live IPC controls:
    //   qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor cycleBg
    //   qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor setBg frosted|album|none
    //   qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor nudgeSync -0.1
    //   qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor getSync
    IpcHandler {
        target: "bongoCursor"

        function cycleBg(): string {
            const order = ["frosted", "album", "none"];
            const idx = order.indexOf(root.backgroundMode);
            return root.setBackgroundMode(order[(idx + 1) % order.length]);
        }

        function setBg(mode: string): string {
            return root.setBackgroundMode(mode);
        }

        function getBg(): string {
            return root.backgroundMode;
        }

        function nudgeSync(delta: real): string {
            return root.setSyncOffset(root.lyricOffsetSeconds + delta);
        }

        function setSync(seconds: real): string {
            return root.setSyncOffset(seconds);
        }

        function getSync(): string {
            return `offset=${root.lyricOffsetSeconds}s bt=${root.isBluetoothAudio} (${root.bluetoothOffsetSeconds}s) effective=${Math.round(root.effectiveOffsetSeconds * 1000)}ms pos=${root.livePos.toFixed(2)}s`;
        }
    }

    // Auto-detect Bluetooth A2DP audio output (e.g. bluez_output.*) for automatic latency compensation
    Process {
        id: sinkProbeProc
        command: ["pactl", "get-default-sink"]
        stdout: StdioCollector {
            onStreamFinished: {
                const sink = text.trim();
                if (sink.length > 0) {
                    root.isBluetoothAudio = sink.indexOf("bluez") !== -1;
                }
            }
        }
    }

    Timer {
        interval: 8000
        repeat: true
        triggeredOnStart: true
        running: root.isPlaying
        onTriggered: {
            if (!sinkProbeProc.running) {
                sinkProbeProc.running = true;
            }
        }
    }

    // Watch every MPRIS player reactively (handles multiple players & hot-plugging)
    Instantiator {
        model: Mpris.players
        onObjectAdded: root.updatePlayingState()
        onObjectRemoved: root.updatePlayingState()

        Connections {
            required property MprisPlayer modelData
            target: modelData

            function onPlaybackStateChanged(): void {
                root.updatePlayingState();
            }

            function onTrackAlbumChanged(): void {
                root.updatePlayingState();
            }

            function onTrackTitleChanged(): void {
                root.updatePlayingState();
            }
        }
    }

    // Watch metadata changes on the currently playing player
    Connections {
        target: root.activePlayer

        function onTrackTitleChanged(): void { root.scheduleTrackCheck(); }
        function onTrackArtistChanged(): void { root.scheduleTrackCheck(); }
        function onTrackAlbumChanged(): void { root.scheduleTrackCheck(); }
        function onLengthChanged(): void { root.scheduleTrackCheck(); }
    }

    // Debounce bursty metadata updates (Spotify emits title/artist/length separately)
    Timer {
        id: trackDebounceTimer
        interval: 250
        repeat: false
        onTriggered: root.checkAndFetchLyrics()
    }

    // Fetch synced lyrics via Spicy Lyrics API (if key set) or LRCLIB fallback
    Process {
        id: lyricsProc
        stdout: StdioCollector {
            onStreamFinished: {
                if (root.pendingTrackKey !== root.lastTrackKey) {
                    return;
                }
                try {
                    const data = JSON.parse(text.trim());
                    if (data && data.synced && Array.isArray(data.lines) && data.lines.length > 0) {
                        root.syncedLines = data.lines;
                        root.syncAnchorFromPlayer(true);
                        root.updateCurrentLyric();
                    } else {
                        root.clearLyrics();
                    }
                } catch (e) {
                    root.clearLyrics();
                }
            }
        }
    }

    // Query exact live D-Bus playback position via playerctl (prevents Quickshell position cache drift)
    Process {
        id: posProbeProc
        property bool forceSnapNext: false
        stdout: StdioCollector {
            onStreamFinished: {
                const parsed = parseFloat(text.trim());
                if (!isNaN(parsed) && parsed >= 0) {
                    root.applyPositionSample(parsed, posProbeProc.forceSnapNext);
                    posProbeProc.forceSnapNext = false;
                }
            }
        }
    }

    // Sync D-Bus position anchor every 1s (tight lock, catches seeks & prevents any drift)
    Timer {
        interval: 1000
        repeat: true
        triggeredOnStart: true
        running: root.isPlaying && root.hasLyrics && root.activePlayer !== null
        onTriggered: root.syncAnchorFromPlayer(false)
    }

    // Smooth 30fps local clock interpolation for silky Spicy-style word glow
    Timer {
        interval: 33
        repeat: true
        running: root.isPlaying && root.hasLyrics && root.activePlayer !== null
        onTriggered: root.tickInterpolatedPos()
    }

    // Poll Hyprland for global cursor coordinates ("x, y") while media is playing
    Process {
        id: cursorPosProc
        command: ["hyprctl", "cursorpos"]
        stdout: StdioCollector {
            onStreamFinished: {
                const parts = text.trim().split(",");
                if (parts.length >= 2) {
                    const x = parseFloat(parts[0]);
                    const y = parseFloat(parts[1]);
                    if (!isNaN(x) && !isNaN(y)) {
                        root.cursorX = x;
                        root.cursorY = y;
                        root.hasCursorPos = true;
                    }
                }
            }
        }
    }

    Timer {
        interval: 60
        repeat: true
        triggeredOnStart: true
        running: root.isPlaying
        onTriggered: {
            if (!cursorPosProc.running) {
                cursorPosProc.running = true;
            }
        }
    }

    PanelWindow {
        id: petWindow

        visible: root.isPlaying && root.hasCursorPos
        screen: Quickshell.screens.find(s => s.name === root.focusedMonitor?.name)
            ?? Quickshell.screens[0]
            ?? null

        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "quickshell:bongoCursor"
        exclusionMode: ExclusionMode.Ignore
        exclusiveZone: 0

        readonly property int edgePad: 18
        readonly property int shadowPad: 18
        readonly property int stackGap: 6
        readonly property real screenW: petWindow.screen?.width ?? 1920
        readonly property real screenH: petWindow.screen?.height ?? 1080

        color: "transparent"
        implicitWidth: root.hasLyrics
            ? (root.petSize + root.lyricGap + root.lyricMaxWidth + shadowPad * 2 + 24)
            : (root.petSize + shadowPad * 2)
        implicitHeight: root.hasLyrics
            ? (root.petSize + 156 + shadowPad * 2)
            : (root.petSize + shadowPad * 2)

        // Fully click-through so neither the pet nor the lyrics ever block mouse input
        mask: Region {
            item: null
        }

        property real localX: root.cursorX - root.monitorX
        property real localY: root.cursorY - root.monitorY

        // Stack GIF above lyrics when approaching the right edge of the screen (with hysteresis)
        property bool isStacked: false
        readonly property real activePillW: root.showLyricPill ? lyricContainer.targetW : 0
        readonly property real activePillH: root.showLyricPill ? lyricContainer.targetH : 0
        readonly property real sideBySideW: root.petSize + (root.showLyricPill ? (root.lyricGap + activePillW) : 0)

        function updateStackState(): void {
            if (!root.showLyricPill) {
                isStacked = false;
                return;
            }
            const rightEdge = localX + root.offsetX + sideBySideW;
            if (!isStacked && rightEdge > screenW - edgePad) {
                isStacked = true;
            } else if (isStacked && rightEdge < screenW - edgePad - 32) {
                isStacked = false;
            }
        }

        onLocalXChanged: updateStackState()
        onSideBySideWChanged: updateStackState()
        onScreenWChanged: updateStackState()

        readonly property real visW: isStacked
            ? Math.max(root.petSize, activePillW)
            : sideBySideW
        readonly property real visH: isStacked
            ? (activePillH + stackGap + root.petSize)
            : (root.showLyricPill ? Math.max(root.petSize + 26, activePillH + 28) : root.petSize)

        // Desired screen-space position of the ACTUAL visible content (reaches all the way to screen edges)
        readonly property real targetLeft: Math.max(
            edgePad,
            Math.min(screenW - visW - edgePad, localX + root.offsetX)
        )
        readonly property real targetTop: Math.max(
            edgePad,
            Math.min(screenH - visH - edgePad, localY - visH - root.offsetY)
        )

        readonly property int winLeft: Math.max(0, Math.min(screenW - implicitWidth, Math.round(targetLeft - shadowPad)))
        readonly property int winTop: Math.max(0, Math.min(screenH - implicitHeight, Math.round(targetTop - shadowPad)))

        anchors {
            left: true
            top: true
        }

        margins {
            left: petWindow.winLeft
            top: petWindow.winTop
        }

        Item {
            id: contentGroup
            x: petWindow.targetLeft - petWindow.winLeft
            y: petWindow.targetTop - petWindow.winTop
            width: petWindow.visW
            height: petWindow.visH

            AnimatedImage {
                id: petImage
                width: root.petSize
                height: root.petSize

                // In stacked mode, keep the GIF tracking the cursor under the lyric card (no jump to the far end)
                readonly property real stackedX: Math.max(
                    0,
                    Math.min(
                        Math.max(0, contentGroup.width - width),
                        (petWindow.localX + root.offsetX) - petWindow.targetLeft
                    )
                )
                x: petWindow.isStacked ? stackedX : 0
                y: petWindow.isStacked
                    ? (petWindow.activePillH + petWindow.stackGap)
                    : (contentGroup.height - height)

                Behavior on x {
                    NumberAnimation { duration: 90; easing.type: Easing.OutCubic }
                }
                Behavior on y {
                    NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
                }

                source: root.gifSource
                smooth: true
                cache: true
                fillMode: Image.PreserveAspectFit
                paused: !(root.isPlaying && petWindow.visible)

                layer.enabled: true
                layer.effect: DropShadow {
                    horizontalOffset: 0
                    verticalOffset: 2
                    radius: 8
                    samples: 14
                    color: Qt.rgba(0, 0, 0, 0.4)
                }
            }

            // Spicy-Lyrics-inspired ambient glass HUD pill (floats slightly above the pet like a singing/thought bubble)
            Item {
                id: lyricContainer
                x: petWindow.isStacked
                    ? (contentGroup.width - width)
                    : (root.petSize + root.lyricGap)
                y: 0

                Behavior on x {
                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                }
                Behavior on y {
                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                }

                visible: opacity > 0.01
                opacity: root.showLyricPill ? 1.0 : 0.0

                Behavior on opacity {
                    NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
                }

                TextMetrics {
                    id: activeLineMetrics
                    font.pixelSize: 20
                    font.weight: Font.Bold
                    text: root.activeLineText
                }

                TextMetrics {
                    id: nextLineMetrics
                    font.pixelSize: 15
                    font.weight: Font.Normal
                    text: root.nextLyric
                }

                readonly property real innerMaxW: root.lyricMaxWidth - 28
                readonly property real vocalContentW: Math.min(
                    innerMaxW,
                    Math.max(
                        Math.ceil(activeLineMetrics.advanceWidth) + 12,
                        root.nextLyric.length > 0 ? Math.ceil(nextLineMetrics.advanceWidth) + 4 : 0
                    )
                )
                readonly property real targetW: root.isInstrumental
                    ? Math.max(84, Math.min(innerMaxW, root.nextLyric.length > 0 ? Math.ceil(nextLineMetrics.advanceWidth) + 28 : 84))
                    : Math.max(64, vocalContentW + 28)
                readonly property real targetH: root.isInstrumental
                    ? (instrumentalCol.implicitHeight + 18)
                    : (lyricCol.implicitHeight + 20)

                width: targetW
                height: targetH

                Behavior on width {
                    NumberAnimation { duration: 420; easing.type: Easing.OutQuint }
                }
                Behavior on height {
                    NumberAnimation { duration: 420; easing.type: Easing.OutQuint }
                }

                // Soft outer drop shadow (used in album-art mode; skipped in frosted mode so Hyprland blur stays razor-sharp)
                Rectangle {
                    id: shadowCaster
                    visible: root.isAlbumBg
                    anchors.fill: parent
                    radius: 9
                    color: Qt.rgba(0.05, 0.05, 0.09, 0.78)
                    layer.enabled: root.isAlbumBg
                    layer.effect: DropShadow {
                        horizontalOffset: 0
                        verticalOffset: 4
                        radius: 14
                        samples: 18
                        color: Qt.rgba(0, 0, 0, 0.52)
                    }
                }

                // Real Hyprland frosted-glass backdrop (blurs whatever window/content it hovers on)
                Rectangle {
                    id: frostedBg
                    visible: root.isFrostedBg
                    anchors.fill: parent
                    radius: 9
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: Qt.rgba(0.11, 0.12, 0.17, 0.32) }
                        GradientStop { position: 1.0; color: Qt.rgba(0.06, 0.07, 0.11, 0.38) }
                    }
                }

                // Clipped ambient album-art glass backdrop (when backgroundMode === "album")
                Item {
                    id: glassBg
                    visible: root.isAlbumBg
                    anchors.fill: parent
                    layer.enabled: root.isAlbumBg
                    layer.effect: OpacityMask {
                        maskSource: Rectangle {
                            width: glassBg.width
                            height: glassBg.height
                            radius: 9
                        }
                    }

                    // Base dark surface
                    Rectangle {
                        anchors.fill: parent
                        color: "#101018"
                    }

                    // GPU-lightweight album-art ambient gradient mesh (16x16 smooth upscale)
                    Image {
                        anchors.fill: parent
                        source: root.artUrl
                        sourceSize: Qt.size(16, 16)
                        fillMode: Image.PreserveAspectCrop
                        smooth: true
                        asynchronous: true
                        opacity: status === Image.Ready ? 0.58 : 0.0

                        Behavior on opacity {
                            NumberAnimation { duration: 400 }
                        }
                    }

                    // Frosted dark glass scrim for crisp text legibility on bright covers
                    Rectangle {
                        anchors.fill: parent
                        gradient: Gradient {
                            GradientStop { position: 0.0; color: Qt.rgba(0.05, 0.05, 0.09, 0.56) }
                            GradientStop { position: 1.0; color: Qt.rgba(0.03, 0.03, 0.06, 0.74) }
                        }
                    }
                }

                // Clipped viewport inside the pill so sliding lines emerge cleanly
                Item {
                    anchors.fill: parent
                    clip: true

                    // Outgoing ghost line — glides up & fades out smoothly instead of vanishing in 1 frame
                    Text {
                        id: outgoingLineText
                        visible: !root.isInstrumental && root.previousLyric.length > 0 && opacity > 0.01
                        x: lyricCol.x
                        y: lyricCol.y
                        width: lyricCol.width
                        text: root.previousLyric
                        color: Qt.rgba(1, 1, 1, 0.9)
                        font.pixelSize: 20
                        font.weight: Font.Bold
                        wrapMode: Text.WordWrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        renderType: Text.QtRendering
                        style: !root.showBackground ? Text.Outline : Text.Normal
                        styleColor: Qt.rgba(0, 0, 0, 0.85)

                        opacity: 0.0
                        property real slideY: 0
                        transformOrigin: Item.Left
                        transform: Translate { y: outgoingLineText.slideY }
                    }

                    // ── Vocal Lyrics Mode (Word/Syllable Karaoke Sweep + Lift) ──
                    Column {
                        id: lyricCol
                        visible: !root.isInstrumental && root.activeWords.length > 0
                        anchors.centerIn: parent
                        width: lyricContainer.width - 28
                        spacing: 4

                        Item {
                            id: activeLineWrap
                            width: parent.width
                            height: wordFlow.implicitHeight

                            property real slideY: 0
                            transformOrigin: Item.Left
                            transform: Translate { y: activeLineWrap.slideY }

                            ParallelAnimation {
                                id: lineEnterAnim

                                // 1. Outgoing active line glides smoothly up & out
                                NumberAnimation {
                                    target: outgoingLineText
                                    property: "slideY"
                                    from: 0
                                    to: -24
                                    duration: 400
                                    easing.type: Easing.OutQuint
                                }
                                NumberAnimation {
                                    target: outgoingLineText
                                    property: "scale"
                                    from: 1.0
                                    to: 0.94
                                    duration: 400
                                    easing.type: Easing.OutQuint
                                }
                                NumberAnimation {
                                    target: outgoingLineText
                                    property: "opacity"
                                    from: 0.85
                                    to: 0.0
                                    duration: 340
                                    easing.type: Easing.OutCubic
                                }

                                // 2. New active line rises smoothly from the bottom slot into the hero spotlight
                                NumberAnimation {
                                    target: activeLineWrap
                                    property: "slideY"
                                    from: 22
                                    to: 0
                                    duration: 440
                                    easing.type: Easing.OutQuint
                                }
                                NumberAnimation {
                                    target: activeLineWrap
                                    property: "scale"
                                    from: 0.90
                                    to: 1.0
                                    duration: 440
                                    easing.type: Easing.OutQuint
                                }
                                NumberAnimation {
                                    target: activeLineWrap
                                    property: "opacity"
                                    from: 0.35
                                    to: 1.0
                                    duration: 360
                                    easing.type: Easing.OutCubic
                                }

                                // 3. Upcoming bottom line glides softly in from below
                                NumberAnimation {
                                    target: nextLineText
                                    property: "slideY"
                                    from: 18
                                    to: 0
                                    duration: 460
                                    easing.type: Easing.OutQuint
                                }
                                NumberAnimation {
                                    target: nextLineText
                                    property: "opacity"
                                    from: 0.0
                                    to: 1.0
                                    duration: 400
                                    easing.type: Easing.OutCubic
                                }
                            }

                            Flow {
                                id: wordFlow
                                width: parent.width
                                spacing: 6

                                Repeater {
                                    model: root.activeWords

                                    // One word (contains 1 token for LRC/Line, or N glued syllables for Spicy Syllable)
                                    Row {
                                        id: wordRow
                                        required property var modelData
                                        spacing: 0

                                        Repeater {
                                            model: wordRow.modelData

                                            Item {
                                                id: sylItem
                                                required property var modelData

                                                readonly property real tStart: modelData.t ?? 0
                                                readonly property real tEnd: modelData.end ?? (tStart + 0.2)
                                                readonly property real span: Math.max(0.05, tEnd - tStart)
                                                readonly property real curTime: root.livePos + root.effectiveOffsetSeconds
                                                readonly property real progress: Math.max(0, Math.min(1, (curTime - tStart) / span))
                                                readonly property bool isSinging: progress > 0.0 && progress < 1.0
                                                readonly property bool isDone: progress >= 1.0

                                                width: baseText.implicitWidth
                                                height: baseText.implicitHeight

                                                // Spicy subtle vertical lift while actively sung
                                                property real liftY: isSinging ? -1.8 : 0.0
                                                Behavior on liftY {
                                                    NumberAnimation { duration: 130; easing.type: Easing.OutCubic }
                                                }
                                                transform: Translate { y: sylItem.liftY }

                                                // Dimmed upcoming text layer (QtRendering = subpixel-smooth animation)
                                                Text {
                                                    id: baseText
                                                    text: sylItem.modelData.text ?? ""
                                                    color: !root.showBackground ? Qt.rgba(1, 1, 1, 0.55) : Qt.rgba(1, 1, 1, 0.38)
                                                    font.pixelSize: 20
                                                    font.weight: Font.Bold
                                                    renderType: Text.QtRendering
                                                    style: !root.showBackground ? Text.Outline : Text.Normal
                                                    styleColor: Qt.rgba(0, 0, 0, 0.85)
                                                }

                                                // Glowing left-to-right karaoke fill layer
                                                Item {
                                                    anchors.left: parent.left
                                                    anchors.top: parent.top
                                                    height: parent.height
                                                    width: parent.width * sylItem.progress
                                                    clip: true

                                                    Text {
                                                        text: sylItem.modelData.text ?? ""
                                                        color: sylItem.isSinging ? "#FFFFFF" : Qt.rgba(1, 1, 1, 0.94)
                                                        font.pixelSize: 20
                                                        font.weight: Font.Bold
                                                        renderType: Text.QtRendering
                                                        style: !root.showBackground ? Text.Outline : (sylItem.isSinging ? Text.Raised : Text.Normal)
                                                        styleColor: !root.showBackground ? Qt.rgba(0, 0, 0, 0.9) : Qt.rgba(1, 1, 1, 0.28)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Subtle upcoming line preview (glides up smoothly on line change)
                        Text {
                            id: nextLineText
                            width: parent.width
                            visible: root.nextLyric.length > 0
                            text: root.nextLyric
                            color: !root.showBackground ? Qt.rgba(1, 1, 1, 0.68) : Qt.rgba(1, 1, 1, 0.48)
                            font.pixelSize: 15
                            font.weight: Font.Normal
                            maximumLineCount: 1
                            elide: Text.ElideRight
                            renderType: Text.QtRendering
                            style: !root.showBackground ? Text.Outline : Text.Normal
                            styleColor: Qt.rgba(0, 0, 0, 0.8)

                            property real slideY: 0
                            transform: Translate { y: nextLineText.slideY }
                        }
                    }

                    // ── Instrumental Break Mode (Spicy Pulsing • • • Dots) ──
                    Column {
                        id: instrumentalCol
                        visible: root.isInstrumental
                        anchors.centerIn: parent
                        width: lyricContainer.width - 28
                        spacing: 5

                        Row {
                            anchors.horizontalCenter: parent.horizontalCenter
                            spacing: 7

                            Repeater {
                                model: 3

                                Rectangle {
                                    required property int index
                                    readonly property real phase: Math.max(0, Math.min(1, (root.instrumentalProgress * 3.0) - index))
                                    readonly property real wave: 0.5 + 0.5 * Math.sin(root.animClock * 4.2 - index * 0.95)
                                    readonly property real strength: Math.max(phase, 0.28 + 0.32 * wave)

                                    width: 7
                                    height: 7
                                    radius: 3.5
                                    color: "#FFFFFF"
                                    border.color: !root.showBackground ? Qt.rgba(0, 0, 0, 0.7) : "transparent"
                                    border.width: !root.showBackground ? 1 : 0
                                    opacity: 0.25 + 0.75 * strength
                                    scale: 0.82 + 0.34 * strength
                                    transform: Translate { y: -2.2 * wave }
                                }
                            }
                        }

                        Text {
                            width: parent.width
                            visible: root.nextLyric.length > 0
                            text: root.nextLyric
                            horizontalAlignment: Text.AlignHCenter
                            color: !root.showBackground ? Qt.rgba(1, 1, 1, 0.65) : Qt.rgba(1, 1, 1, 0.44)
                            font.pixelSize: 15
                            font.weight: Font.Normal
                            maximumLineCount: 1
                            elide: Text.ElideRight
                            renderType: Text.NativeRendering
                            style: !root.showBackground ? Text.Outline : Text.Normal
                            styleColor: Qt.rgba(0, 0, 0, 0.8)
                        }
                    }
                }
            }
        }
    }
}
