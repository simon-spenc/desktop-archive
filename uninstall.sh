#!/bin/bash
# Remove Desktop Archive. Your archived files and archive.log are left where they are.
set -u
LABEL="com.simon.desktop-archive"
DOMAIN="gui/$(id -u)"

for l in "$LABEL-menu" "$LABEL"; do
  launchctl bootout "$DOMAIN/$l" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/$l.plist"
done
rm -rf "/Applications/Desktop Archive.app" "$HOME/Applications/Desktop Archive.app"

if [ "${1:-}" = "--forget-settings" ]; then
  defaults delete "$LABEL" 2>/dev/null || true
  echo "Settings removed."
fi
echo "Desktop Archive uninstalled. Archived files were not touched."
