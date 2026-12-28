# Vibe Cursor

An animated cursor pet & **Spicy-Lyrics-style** live synced karaoke HUD for **Hyprland + Quickshell**.

Whenever any MPRIS media player (Spotify, browser, mpv, etc.) is playing, an animated GIF follows your cursor with a floating frosted-glass thought bubble displaying real-time word-highlighted synced lyrics.

Lives cleanly in `~/.local/share/bongo-cursor` as a self-healing `systemd --user` service, so `dots-hyprland` / dotfiles updates and `killall qs` reloads never wipe it out.

## Features
- **Live Synced Karaoke Lyrics:** 30fps word/syllable highlight sweep with subtle lift animation, smooth upward line transitions, and pulsing `• • •` dots during instrumental breaks.
- **3-Tier Lyrics Engine (zero keys required):**
  1. Official **Spicy Lyrics API** (optional, true TTML syllable sync via `config.json`)
  2. **LRCLIB** (Spotify-exact timestamps, free & zero-key)
  3. **LyricsPlus** (Apple Music / Musixmatch / Spotify fallback for regional & rare tracks)
  - Cached locally in `~/.cache/bongo-cursor/` for instant offline replays.
- **Tight D-Bus Clock Lock:** stays dead-on beat via live `playerctl` position syncing — zero cumulative drift on long tracks.
- **3 Live Background Modes:**
  - `frosted` — native Hyprland dual-kawase frosted glass blurring whatever window you hover over
  - `album` — GPU-lightweight blurred album-art ambient glow
  - `none` — borderless floating lyrics with crisp outline
- **Smart Edge Tracking & Auto-Stacking:** smoothly stacks the lyrics card directly above the pet when your cursor reaches the right edge of the monitor.
- **100% Click-Through & Multi-Monitor:** never steals mouse input and follows your cursor seamlessly across monitors.

## Requirements
- Hyprland (`hyprctl`)
- Quickshell (`qs`) with Qt 6 + `Qt5Compat.GraphicalEffects`
- Python 3 (stdlib only — no pip packages needed)
- `playerctl` (recommended for tight D-Bus position sync)

## Install
```bash
git clone https://github.com/if1eight0sty/vibe-cursor.git ~/.local/share/bongo-cursor
~/.local/share/bongo-cursor/install.sh
```

### Update
```bash
cd ~/.local/share/bongo-cursor && git pull && systemctl --user restart bongo-cursor.service
```

## Live Controls
Toggle background modes on the fly (persisted to `config.json`, no restart required):
```bash
# Cycle frosted -> album -> none
qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor cycleBg

# Or set directly
qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor setBg frosted
qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor setBg album
qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor setBg none

# Fine-tune lyric sync live (negative = slower/later, positive = faster/earlier)
qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor nudgeSync -0.1
qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor nudgeSync 0.1
qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor getSync
```
Bluetooth A2DP sinks (`bluez_output`) automatically apply `-0.25s` latency compensation (`bluetoothOffsetSeconds` in `config.json`). You can also edit `config.json` directly — it hot-reloads automatically.

## Customize
- **Swap the GIF:** drop any `.gif` into `~/.local/share/bongo-cursor/assets/`, update `gifSource` in `shell.qml`, and run `systemctl --user restart bongo-cursor.service`.
- **Optional Spicy Lyrics API key:** add `"spicyLyricsApiKey": "sl_sk_..."` to `~/.local/share/bongo-cursor/config.json` (gitignored so secrets stay local).
- **Pause / Uninstall:**
  - Pause: `systemctl --user stop bongo-cursor.service`
  - Uninstall: `~/.local/share/bongo-cursor/install.sh --uninstall`
