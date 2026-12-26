# Bongo Cursor — Animated Cursor Pet & Synced Lyrics HUD

Standalone Quickshell overlay for Hyprland that floats an animated GIF + Spicy-Lyrics-style live synced karaoke HUD above your cursor whenever any MPRIS media player is playing.

Lives outside `~/.config/quickshell/` so `dots-hyprland` / dotfiles updates never wipe it.

## Requirements
- Hyprland (`hyprctl`)
- Quickshell (`qs`) with Qt 6 + `Qt5Compat.GraphicalEffects`
- Python 3 (stdlib only — no pip packages needed)

## Install via Git (recommended)
```bash
git clone <your-repo-url> ~/.local/share/bongo-cursor
~/.local/share/bongo-cursor/install.sh
```

### Update later
```bash
cd ~/.local/share/bongo-cursor && git pull && systemctl --user restart bongo-cursor.service
```

## Customize
- **Swap GIF:** drop a GIF into `~/.local/share/bongo-cursor/assets/`, update `gifSource` in `shell.qml`, then run `systemctl --user restart bongo-cursor.service`.
- **Optional Spicy Lyrics true syllable sync:** copy `config.example.json` to `config.json` (gitignored so your key stays private) and set `"spicyLyricsApiKey"`. Works out of the box without a key via LRCLIB.
- **Stop / Uninstall:**
  - Pause: `systemctl --user stop bongo-cursor.service`
  - Remove completely: `~/.local/share/bongo-cursor/install.sh --uninstall`
