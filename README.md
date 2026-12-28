# Vibe Cursor — Animated Cursor Pet & Synced Lyrics HUD

Standalone Quickshell overlay for Hyprland that floats an animated GIF + Spicy-Lyrics-style live synced karaoke HUD above your cursor whenever any MPRIS media player is playing.

Lives outside `~/.config/quickshell/` so `dots-hyprland` / dotfiles updates never wipe it.

## Requirements
- Hyprland (`hyprctl`)
- Quickshell (`qs`) with Qt 6 + `Qt5Compat.GraphicalEffects`
- Python 3 (stdlib only — no pip packages needed)

## Install via Git (recommended)
```bash
git clone https://github.com/if1eight0sty/vibe-cursor.git ~/.local/share/bongo-cursor
~/.local/share/bongo-cursor/install.sh
```

### Update later
```bash
cd ~/.local/share/bongo-cursor && git pull && systemctl --user restart bongo-cursor.service
```

## Toggle Background Mode (live, no restart needed)
Three modes: `frosted` (live Hyprland blur over hovered windows), `album` (blurred album-art tint), `none` (floating text only):
```bash
# Cycle frosted -> album -> none
qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor cycleBg

# Or set directly
qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor setBg frosted
qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor setBg album
qs -p ~/.local/share/bongo-cursor/shell.qml ipc call bongoCursor setBg none
```
You can also edit `"backgroundMode"` directly in `~/.local/share/bongo-cursor/config.json` — it hot-reloads automatically.

## Customize
- **Swap GIF:** drop a GIF into `~/.local/share/bongo-cursor/assets/`, update `gifSource` in `shell.qml`, then run `systemctl --user restart bongo-cursor.service`.
- **Lyrics providers (zero-key by default):** Spicy Lyrics API (if `"spicyLyricsApiKey"` is set in `config.json`) → LyricsPlus (Apple Music / Musixmatch / Spotify word & line sync) → LRCLIB.
- **Stop / Uninstall:**
  - Pause: `systemctl --user stop bongo-cursor.service`
  - Remove completely: `~/.local/share/bongo-cursor/install.sh --uninstall`
