#!/usr/bin/env bash
set -euo pipefail

APP_NAME="bongo-cursor"
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/$APP_NAME"
SERVICE_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
SERVICE_FILE="$SERVICE_DIR/$APP_NAME.service"

if [[ "${1:-}" == "--uninstall" ]]; then
    systemctl --user disable --now "$APP_NAME.service" 2>/dev/null || true
    rm -f "$SERVICE_FILE"
    systemctl --user daemon-reload
    rm -rf "$INSTALL_DIR"
    echo "Uninstalled $APP_NAME."
    exit 0
fi

# Verify required runtime dependencies
missing=()
for cmd in qs hyprctl python3; do
    command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
done
if (( ${#missing[@]} > 0 )); then
    echo "Missing required dependencies: ${missing[*]}" >&2
    echo "Install Quickshell, Hyprland, and Python 3 first, then re-run ./install.sh" >&2
    exit 1
fi

QS_BIN="$(command -v qs)"

# Copy files into ~/.local/share/bongo-cursor (if running from an extracted archive or repo)
mkdir -p "$INSTALL_DIR/assets"
if [[ "$SRC_DIR" != "$INSTALL_DIR" ]]; then
    cp "$SRC_DIR/shell.qml" "$INSTALL_DIR/shell.qml"
    cp "$SRC_DIR/fetch_lyrics.py" "$INSTALL_DIR/fetch_lyrics.py"
    cp "$SRC_DIR/install.sh" "$INSTALL_DIR/install.sh"
    [[ -f "$SRC_DIR/README.md" ]] && cp "$SRC_DIR/README.md" "$INSTALL_DIR/README.md"
    cp -r "$SRC_DIR/assets/." "$INSTALL_DIR/assets/"
    # Preserve existing config.json (e.g. API key) if already present
    if [[ ! -f "$INSTALL_DIR/config.json" ]]; then
        if [[ -f "$SRC_DIR/config.json" ]]; then
            cp "$SRC_DIR/config.json" "$INSTALL_DIR/config.json"
        elif [[ -f "$SRC_DIR/config.example.json" ]]; then
            cp "$SRC_DIR/config.example.json" "$INSTALL_DIR/config.json"
        else
            printf '{\n  "spicyLyricsApiKey": "",\n  "backgroundMode": "frosted"\n}\n' > "$INSTALL_DIR/config.json"
        fi
    fi
elif [[ ! -f "$INSTALL_DIR/config.json" ]]; then
    if [[ -f "$INSTALL_DIR/config.example.json" ]]; then
        cp "$INSTALL_DIR/config.example.json" "$INSTALL_DIR/config.json"
    else
        printf '{\n  "spicyLyricsApiKey": "",\n  "backgroundMode": "frosted"\n}\n' > "$INSTALL_DIR/config.json"
    fi
fi

chmod +x "$INSTALL_DIR/fetch_lyrics.py" "$INSTALL_DIR/install.sh"

# Add update-safe Hyprland layer rules for real frosted-glass backdrop blur
HYPR_CUSTOM_LUA="${XDG_CONFIG_HOME:-$HOME/.config}/hypr/custom/rules.lua"
if [[ -f "$HYPR_CUSTOM_LUA" ]] && ! grep -q "quickshell:bongoCursor" "$HYPR_CUSTOM_LUA"; then
    cat >> "$HYPR_CUSTOM_LUA" <<'EOF'

-- Bongo Cursor: real frosted-glass backdrop blur over whatever window it hovers on
hl.layer_rule({ match = { namespace = "quickshell:bongoCursor" }, blur = true })
hl.layer_rule({ match = { namespace = "quickshell:bongoCursor" }, xray = false })
hl.layer_rule({ match = { namespace = "quickshell:bongoCursor" }, ignore_alpha = 0.28 })
hl.layer_rule({ match = { namespace = "quickshell:bongoCursor" }, no_anim = true })
EOF
    hyprctl reload >/dev/null 2>&1 || true
fi

# Install self-healing systemd user service (survives reboots, dotfiles updates, and killall qs)
mkdir -p "$SERVICE_DIR"
cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Bongo Cursor — animated cursor pet & synced lyrics HUD
After=graphical-session.target
PartOf=graphical-session.target
StartLimitIntervalSec=0

[Service]
Type=simple
ExecStart=$QS_BIN -p $INSTALL_DIR/shell.qml
Restart=always
RestartSec=2
TimeoutStopSec=5

[Install]
WantedBy=graphical-session.target
EOF

systemctl --user daemon-reload
systemctl --user enable --now "$APP_NAME.service"
systemctl --user restart "$APP_NAME.service"

echo "Installed and started $APP_NAME.service ($INSTALL_DIR)"
