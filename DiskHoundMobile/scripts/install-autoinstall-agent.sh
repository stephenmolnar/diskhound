#!/bin/bash
# Registers the LaunchAgent that installs queued DiskHoundMobile builds once a minute.
set -euo pipefail
CONF="$(cd "$(dirname "$0")/.." && pwd)/local.conf"
if [ -f "$CONF" ]; then . "$CONF"; fi
LABEL="${AUTOINSTALL_LABEL:-com.example.diskhound-ios-autoinstall}"
SCRIPT="$(cd "$(dirname "$0")" && pwd)/install-pending.sh"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$SCRIPT</string></array>
  <key>StartInterval</key><integer>60</integer>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>/dev/null</string>
  <key>StandardErrorPath</key><string>/dev/null</string>
</dict></plist>
PL
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "registered $LABEL"
