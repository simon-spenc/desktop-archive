#!/bin/bash
# Build Desktop Archive from source and install it for the current user.
#   ./install.sh
# Safe to re-run: it upgrades in place and keeps your settings (time, archive location).
# Requires the Xcode Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"

LABEL="com.simon.desktop-archive"
MENU_LABEL="$LABEL-menu"
APP="/Applications/Desktop Archive.app"
[ -w /Applications ] || APP="$HOME/Applications/Desktop Archive.app"
BIN="$APP/Contents/MacOS/DesktopArchive"
AGENTS="$HOME/Library/LaunchAgents"
LOGS="$HOME/Library/Logs"
DOMAIN="gui/$(id -u)"

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Swift compiler not found. Install the Xcode Command Line Tools first:  xcode-select --install" >&2
  exit 1
fi

echo "Building…"
BUILD="$(mktemp -d)/Desktop Archive.app"
mkdir -p "$BUILD/Contents/MacOS" "$BUILD/Contents/Resources"
xcrun swiftc -swift-version 5 -O -framework AppKit -framework SwiftUI -o "$BUILD/Contents/MacOS/DesktopArchive" main.swift
cp Info.plist "$BUILD/Contents/Info.plist"
cp desktop-archive.sh "$BUILD/Contents/Resources/desktop-archive.sh"
chmod +x "$BUILD/Contents/Resources/desktop-archive.sh"
codesign --force --sign - "$BUILD"

# Stop the running copy (bootout, not kill: the menu agent is KeepAlive and would restart).
launchctl bootout "$DOMAIN/$MENU_LABEL" 2>/dev/null || true
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true

mkdir -p "$(dirname "$APP")" "$AGENTS" "$LOGS"
rm -rf "$APP"
mv "$BUILD" "$APP"

# Schedule agent: checks every 5 minutes whether the daily sweep is due (see main.swift --tick).
cat > "$AGENTS/$LABEL.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$BIN</string>
    <string>--tick</string>
  </array>
  <key>StartInterval</key><integer>300</integer>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>$LOGS/desktop-archive.log</string>
  <key>StandardErrorPath</key><string>$LOGS/desktop-archive.log</string>
</dict>
</plist>
EOF

# Menu bar agent: starts at login, restarts if it crashes (but not after Quit).
cat > "$AGENTS/$MENU_LABEL.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$MENU_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$BIN</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key><false/>
  </dict>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardErrorPath</key><string>$LOGS/desktop-archive-menu.log</string>
</dict>
</plist>
EOF

launchctl bootstrap "$DOMAIN" "$AGENTS/$LABEL.plist"
launchctl bootstrap "$DOMAIN" "$AGENTS/$MENU_LABEL.plist"

echo "Installed $APP"
echo "Look for the tray icon in the menu bar. Sweeps daily (default 4:00 PM; change it in Settings…)."
