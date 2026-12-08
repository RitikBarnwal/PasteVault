# PasteVault

Native macOS clipboard history utility built with Swift, AppKit, SQLite, Keychain, Accessibility, and a CGEvent tap.

The app bundle uses the clipboard icon from `Resources/PasteVault.icns`.

## Download

Get the latest `.dmg` from the [Releases page](https://github.com/RitikBarnwal/PasteVault/releases/latest), open it, and drag PasteVault into Applications. Builds are not notarized yet, so the first time you open it go to **System Settings → Privacy & Security** and click **Open Anyway**. Requires macOS 14 or later.

To publish a new version, push a tag (for example `git tag v1.2.0 && git push origin v1.2.0`); the [Release workflow](.github/workflows/release.yml) builds the DMG on GitHub and attaches it to a new release.

## Build

```bash
swift build
```

Build an app bundle:

```bash
./scripts/build_app.sh release
```

Run the app bundle:

```bash
open ".build/PasteVault.app"
```

## Behavior

- Monitors `NSPasteboard.general` for copied text.
- Stores clipboard items in `~/Library/Application Support/PasteVault/pastevault.sqlite3`.
- Shows a menu bar utility via `NSStatusBar`.
- Uses Option + Command + V through `CGEventTap`.
- Swallows Option + Command + V when PasteVault handles it, preventing duplicate shortcuts in the frontmost app.
- Reads the hotkey from settings and updates the event tap matcher without restarting.
- Shows an `NSPanel` under the cursor when the hotkey is pressed, matching Windows clipboard history behavior.
- Renders popup history with a view-based `NSTableView` over `NSVisualEffectView` material for reusable rows, native keyboard navigation, and a glass-style surface.
- Supports pinned items, favorites, clear history, cleanup, and login item installation from settings. Search is available in the data layer (`HistoryManager.recent(query:)`) but not yet exposed in the UI.
- Applies cleanup setting changes immediately.
- Encrypts clipboard content with AES-256-GCM (key in Keychain); search scans decrypted history in memory, and duplicates are found by a keyed content hash.
- Excludes secure fields, concealed pasteboard types, apps in the `excluded_apps` setting (password managers by default), one-time codes, and secret-looking values (key=value secrets, bearer tokens, private keys, common API token formats).
- Offers a database reset path if the local SQLite store cannot be opened.

## Free, open source, and fully offline

PasteVault is free to use and modify. There is no license key, no activation, no telemetry, and no update check: the app makes no network connections at all. Your clipboard history never leaves your Mac.

## Permissions

macOS will require:

- Accessibility, for focus detection and paste insertion.
- Input Monitoring, for the global hotkey event tap.

## Launch Agent

On macOS Ventura and newer, the app uses `SMAppService.mainApp` for login item registration from Settings. The LaunchAgent script remains available for manual installs:

```bash
./scripts/install_launch_agent.sh
```

The settings window can also install or remove `~/Library/LaunchAgents/com.ritikbarnwal.pastevault.plist`.
