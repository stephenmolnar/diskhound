#!/bin/bash
# Install a queued DiskHoundMobile build onto the paired iPhone (run by deploy.sh
# and every minute by the autoinstall LaunchAgent).
set -uo pipefail
PENDING="$HOME/Library/Application Support/DiskHound/ios-pending"
APP="$PENDING/DiskHoundMobile.app"
LOG="$HOME/Library/Logs/DiskHound-ios-autoinstall.log"
LOCK="${TMPDIR:-/tmp}/diskhound-ios-autoinstall.lock"
log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" | tee -a "$LOG"; }

[ -d "$APP" ] || exit 0
mkdir "$LOCK" 2>/dev/null || exit 0
trap 'rmdir "$LOCK" 2>/dev/null' EXIT
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$APP/Info.plist")

TMP=$(mktemp)
xcrun devicectl list devices --json-output "$TMP" >/dev/null 2>&1 || true
read -r DEV STATE NAME < <(python3 - "$TMP" <<'PY'
import json, sys
try: d = json.load(open(sys.argv[1]))
except Exception: print("- - -"); sys.exit()
for x in d.get("result", {}).get("devices", []):
    hw, props, conn = x.get("hardwareProperties", {}), x.get("deviceProperties", {}), x.get("connectionProperties", {})
    if hw.get("deviceType") == "iPhone" and conn.get("pairingState") == "paired" and hw.get("reality") != "simulated":
        print(x.get("identifier", "-"), conn.get("tunnelState", "-"), props.get("name", "iPhone").replace(" ", "_"))
        break
else:
    print("- - -")
PY
)
rm -f "$TMP"
[ "$DEV" != "-" ] || { log "no paired iPhone"; exit 0; }
[ "$STATE" != "unavailable" ] || exit 0

log "installing queued build on $NAME ($DEV, tunnel=$STATE)…"
if xcrun devicectl device install app --device "$DEV" "$APP" >>"$LOG" 2>&1; then
  rm -rf "$APP"
  log "✓ installed"
  xcrun devicectl device process launch --terminate-existing --device "$DEV" "$BUNDLE_ID" >>"$LOG" 2>&1 && log "✓ launched" || log "installed; launch skipped (phone locked)"
  osascript -e "display notification \"Installed on ${NAME//_/ } over Wi-Fi\" with title \"DiskHound\"" 2>/dev/null || true
else
  log "install attempt failed — will retry next tick"
fi
exit 0
