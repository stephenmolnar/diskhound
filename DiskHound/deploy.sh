#!/bin/bash
# DiskHound deploy — builds, assembles /Applications/DiskHound.app, signs, and
# relaunches. Personal settings come from local.conf (see local.conf.example).
# Set SIGN_IDENTITY there so Full Disk Access / Local Network / Notification
# grants survive rebuilds; without it the app is ad-hoc signed.
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP="/Applications/DiskHound.app"
cd "$PROJECT_DIR"
if [ -f local.conf ]; then . ./local.conf; fi
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
BUNDLE_ID="${BUNDLE_ID:-com.example.diskhound}"

echo "==> Building DiskHound (release)…"
swift build -c release --product DiskHound
SRC="$PROJECT_DIR/.build/release/DiskHound"
[ -f "$SRC" ] || { echo "FATAL: build output not found at $SRC"; exit 1; }

echo "==> Quitting running instance…"
osascript -e "tell application id \"$BUNDLE_ID\" to quit" 2>/dev/null || true
sleep 1
pkill -x DiskHound 2>/dev/null || true

echo "==> Assembling bundle…"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$SRC" "$APP/Contents/MacOS/DiskHound"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plist_set() { /usr/libexec/PlistBuddy -c "Set :$1 $2" "$APP/Contents/Info.plist"; }
plist_set CFBundleIdentifier "$BUNDLE_ID"
plist_set DHVaultBundleID "${VAULT_BUNDLE_ID:-com.example.vault}"
plist_set DHAPNsTopic "${APNS_TOPIC:-}"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
rm -f "$APP/Contents/Resources/.source_path"
if [ "${STAMP_SOURCE_PATH:-0}" = 1 ]; then printf '%s\n' "$PROJECT_DIR" > "$APP/Contents/Resources/.source_path"; fi

echo "==> Signing with '$SIGN_IDENTITY'…"
codesign --force --deep --options runtime --entitlements Resources/DiskHound.entitlements --timestamp --sign "$SIGN_IDENTITY" "$APP" 2>/dev/null \
  || codesign --force --deep --options runtime --entitlements Resources/DiskHound.entitlements --sign "$SIGN_IDENTITY" "$APP"
SIG=$(codesign -dvv "$APP" 2>&1)
if echo "$SIG" | grep -q "Signature=adhoc"; then
  [ "$SIGN_IDENTITY" = "-" ] || { echo "FATAL: ad-hoc signature"; exit 1; }
  echo "WARNING: ad-hoc signed; macOS will ask for Full Disk Access again after every rebuild. Set SIGN_IDENTITY in local.conf."
else
  echo "$SIG" | grep "^Authority=" | head -1
fi

touch "$APP"
echo "==> Launching…"
open "$APP"
echo "✅ DiskHound deployed  $(stat -f '%Sm  %z bytes' "$APP/Contents/MacOS/DiskHound")"
