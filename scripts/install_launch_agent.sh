#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_PATH="${1:-$ROOT/.build/PasteVault.app}"
EXECUTABLE="$APP_PATH/Contents/MacOS/PasteVault"
PLIST_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$PLIST_DIR/com.ritikbarnwal.pastevault.plist"

if [ ! -x "$EXECUTABLE" ]; then
    echo "ERROR: app executable not found at: $EXECUTABLE" >&2
    echo "Build it first with ./scripts/build_app.sh, or pass the .app path as the first argument." >&2
    exit 1
fi

# Escape characters that are special in XML.
xml_escape() {
    local s="$1"
    s="${s//&/&amp;}"
    s="${s//</&lt;}"
    s="${s//>/&gt;}"
    printf '%s' "$s"
}

mkdir -p "$PLIST_DIR"
cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.ritikbarnwal.pastevault</string>
    <key>ProgramArguments</key>
    <array>
        <string>$(xml_escape "$EXECUTABLE")</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
</dict>
</plist>
PLIST

launchctl unload "$PLIST_PATH" 2>/dev/null || true
launchctl load "$PLIST_PATH"

echo "Installed $PLIST_PATH"
