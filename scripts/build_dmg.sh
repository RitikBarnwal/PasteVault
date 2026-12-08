#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# build_dmg.sh — Build a signed, distributable DMG for PasteVault
#
# Usage:
#   ./scripts/build_dmg.sh [release|debug]
#
# Prerequisites:
#   - Xcode Command Line Tools installed
#   - (Optional) SIGN_IDENTITY set to your "Developer ID Application: …" cert
#   - (Optional) TEAM_ID set to your 10-character Apple Team ID
#
# Output:
#   .build/PasteVault-<VERSION>.dmg
#
# What this script does:
#   1. Builds the .app via build_app.sh (swift build + codesign)
#   2. Creates a read-write DMG staging image
#   3. Copies the .app into the staging image
#   4. Adds an /Applications symlink (drag-to-install UX)
#   5. Converts staging image to a compressed, read-only DMG
#   6. Signs the final DMG (if SIGN_IDENTITY is set)
#   7. Prints the DMG's size and SHA-256 hash (to publish alongside it)
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
APP_DIR="$ROOT/.build/PasteVault.app"
VERSION=$(defaults read "$ROOT/Resources/Info.plist" CFBundleShortVersionString 2>/dev/null || echo "1.1.0")
DMG_NAME="PasteVault-${VERSION}"
DMG_STAGING="/tmp/${DMG_NAME}-staging.dmg"
DMG_FINAL="/tmp/${DMG_NAME}.dmg"
FINAL_OUT="$ROOT/.build/${DMG_NAME}.dmg"
VOLUME_NAME="PasteVault ${VERSION}"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
TEAM_ID="${TEAM_ID:-}"

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  PasteVault DMG Builder — v${VERSION}"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# ── Step 1: Build the .app ────────────────────────────────────────────────────
echo ""
echo "[1/5] Building .app bundle..."
"$ROOT/scripts/build_app.sh" "$CONFIG"

if [ ! -d "$APP_DIR" ]; then
    echo "ERROR: .app not found at: $APP_DIR"
    exit 1
fi

# ── Step 2: Clean previous staging/final DMGs ─────────────────────────────────
echo ""
echo "[2/5] Preparing staging area..."
rm -f "$DMG_STAGING" "$DMG_FINAL" "$FINAL_OUT"

# ── Step 3: Create staging DMG ───────────────────────────────────────────────
# Size: 100 MB (plenty for the .app; adjust if your binary grows)
hdiutil create \
    -size 100m \
    -fs HFS+ \
    -volname "$VOLUME_NAME" \
    -ov \
    "$DMG_STAGING"

# Mount the staging image
MOUNT_DIR=$(hdiutil attach "$DMG_STAGING" -noautoopen -nobrowse | grep -o '/Volumes/.*')
echo "   Mounted at: $MOUNT_DIR"

# Copy .app into the volume (ditto preserves the code signature and metadata)
ditto "$APP_DIR" "$MOUNT_DIR/$(basename "$APP_DIR")"

# Create /Applications symlink for drag-to-install
ln -s /Applications "$MOUNT_DIR/Applications"

# Optional: set the window layout with AppleScript. Skipped on CI (CI=true),
# where Finder automation can hang waiting for a permission prompt.
if [ -z "${CI:-}" ]; then
osascript 2>/dev/null <<APPLESCRIPT || true
tell application "Finder"
    tell disk "$VOLUME_NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set bounds of container window to {100, 100, 640, 400}
        set arrangement of icon view options of container window to not arranged
        set icon size of icon view options of container window to 96
        set position of item "PasteVault.app" of container window to {140, 170}
        set position of item "Applications" of container window to {400, 170}
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT
fi

# Unmount (retry: the volume can stay busy for a moment after copying)
for attempt in 1 2 3 4 5; do
    if hdiutil detach "$MOUNT_DIR" -quiet; then break; fi
    if [ "$attempt" -eq 5 ]; then hdiutil detach "$MOUNT_DIR" -force; break; fi
    sleep 2
done

# ── Step 4: Convert to compressed read-only DMG ───────────────────────────────
echo ""
echo "[3/5] Converting to compressed DMG..."
hdiutil convert "$DMG_STAGING" \
    -format UDZO \
    -imagekey zlib-level=9 \
    -o "$DMG_FINAL"

rm -f "$DMG_STAGING"

# ── Step 5: Sign the DMG ─────────────────────────────────────────────────────
echo ""
echo "[4/5] Signing DMG..."
if [ -n "$SIGN_IDENTITY" ]; then
    codesign \
        --force \
        --sign "$SIGN_IDENTITY" \
        --timestamp \
        "$DMG_FINAL"
    echo "   Signed with: $SIGN_IDENTITY"
    codesign --verify --verbose=1 "$DMG_FINAL"
else
    echo "   No SIGN_IDENTITY — skipping DMG signature (set SIGN_IDENTITY to sign)."
fi

# Move the final DMG to the build directory
mv "$DMG_FINAL" "$FINAL_OUT"
DMG_FINAL="$FINAL_OUT"

# ── Step 6: Print results ─────────────────────────────────────────────────────
DMG_SIZE=$(wc -c < "$DMG_FINAL" | tr -d ' ')
DMG_SHA=$(shasum -a 256 "$DMG_FINAL" | awk '{print $1}')

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "[5/5] Done!"
echo ""
echo "  DMG:        $DMG_FINAL"
echo "  Size:       $DMG_SIZE bytes"
echo "  DMG SHA256: $DMG_SHA"
echo ""
if [ -n "$TEAM_ID" ]; then
    echo "Next step — notarize (required for Gatekeeper):"
    echo "  xcrun notarytool submit '$DMG_FINAL' \\"
    echo "      --apple-id your@email.com \\"
    echo "      --team-id $TEAM_ID \\"
    echo "      --password <app-specific-password> \\"
    echo "      --wait"
    echo "  xcrun stapler staple '$DMG_FINAL'"
    echo ""
fi
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
