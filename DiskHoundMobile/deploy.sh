#!/bin/bash
# Build DiskHoundMobile and install it on the paired iPhone over Wi-Fi.
# If the phone isn't reachable, the build is queued and the autoinstall
# LaunchAgent installs it as soon as the phone shows up on the network.
# Personal settings come from local.conf (see local.conf.example).
set -euo pipefail
cd "$(dirname "$0")"
if [ -f local.conf ]; then . ./local.conf; fi
[ -n "${DEVELOPMENT_TEAM:-}" ] || { echo "Set DEVELOPMENT_TEAM in local.conf (copy local.conf.example)"; exit 1; }
BUNDLE_ID="${BUNDLE_ID:-com.example.diskhoundmobile}"
AUTOINSTALL_LABEL="${AUTOINSTALL_LABEL:-com.example.diskhound-ios-autoinstall}"

SCHEME="DiskHoundMobile"
DD="build/DerivedData"
PENDING="$HOME/Library/Application Support/DiskHound/ios-pending"
ASC_JSON="$HOME/.appstoreconnect/asc_api.json"
# App Store Connect API key if present; otherwise the Apple ID signed in to Xcode.
AUTH=()
if [ -f "$ASC_JSON" ]; then
  KEYID=$(python3 -c "import json;print(json.load(open('$ASC_JSON'))['keyId'])")
  ISSUER=$(python3 -c "import json;print(json.load(open('$ASC_JSON'))['issuerId'])")
  AUTH=(-authenticationKeyPath "$HOME/.appstoreconnect/private_keys/AuthKey_${KEYID}.p8" -authenticationKeyID "$KEYID" -authenticationKeyIssuerID "$ISSUER")
fi

# Auto-pairing: this phone is installed from this Mac, so hand it the Mac's API
# token as a build setting. It lands only in the built app's Info.plist (build/
# is gitignored), never in the source tree.
TOKEN_FILE="$HOME/Library/Application Support/DiskHound/api-token.txt"
PAIR_TOKEN=""; MAC_NAME="$(scutil --get ComputerName)"
if [ -s "$TOKEN_FILE" ]; then PAIR_TOKEN="$(tr -d '[:space:]' < "$TOKEN_FILE")"; echo "   auto-pair: baking token for $MAC_NAME"
else echo "   auto-pair: DiskHound.app hasn't created its API token yet — phone will fall back to the pairing code"; fi

echo "==> Building for device (Debug, automatic signing)…"
xcodebuild -project "$SCHEME.xcodeproj" -scheme "$SCHEME" \
  -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath "$DD" -allowProvisioningUpdates \
  ${AUTH[@]+"${AUTH[@]}"} \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
  DH_PAIR_TOKEN="$PAIR_TOKEN" DH_MAC_NAME="$MAC_NAME" \
  build >/tmp/diskhoundmobile-build.log 2>&1 || {
    if grep -q -E "Program License Agreement|doesn't include the Push Notifications|aps-environment" /tmp/diskhoundmobile-build.log; then
      echo "⚠️  Apple won't issue a push profile yet (Program License Agreement needs accepting at developer.apple.com)."
      echo "   Building WITHOUT push so live monitoring still works; re-run deploy.sh after accepting to enable pushes."
      xcodebuild -project "$SCHEME.xcodeproj" -scheme "$SCHEME" \
        -configuration Debug -destination 'generic/platform=iOS' \
        -derivedDataPath "$DD" CODE_SIGN_ENTITLEMENTS=DiskHoundMobile-nopush.entitlements \
        DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
        DH_PAIR_TOKEN="$PAIR_TOKEN" DH_MAC_NAME="$MAC_NAME" \
        build >/tmp/diskhoundmobile-build.log 2>&1 || { echo "❌ Fallback build failed:"; grep -E "error:" /tmp/diskhoundmobile-build.log | head -20; exit 1; }
    else
      echo "❌ Build failed:"; grep -E "error:" /tmp/diskhoundmobile-build.log | head -30; exit 1
    fi
  }

APP="$DD/Build/Products/Debug-iphoneos/$SCHEME.app"
[ -d "$APP" ] || { echo "❌ Built .app not found at $APP"; exit 1; }
codesign -d --entitlements :- "$APP" 2>/dev/null | grep -q aps-environment && echo "   push entitlement: present" || echo "   WARNING: aps-environment missing"

echo "==> Queueing build for Wi-Fi install…"
mkdir -p "$PENDING"
rm -rf "$PENDING/$SCHEME.app"
cp -R "$APP" "$PENDING/"

launchctl print "gui/$(id -u)/$AUTOINSTALL_LABEL" >/dev/null 2>&1 \
  || bash scripts/install-autoinstall-agent.sh

echo "==> Installing over Wi-Fi…"
bash scripts/install-pending.sh
if [ -n "${POST_INSTALL_CMD:-}" ]; then eval "$POST_INSTALL_CMD" || true; fi
if [ -d "$PENDING/$SCHEME.app" ]; then
  echo "📶 Build queued: the iPhone isn't advertising its wireless-pairing service right now."
  echo "   It installs automatically (checked every minute) as soon as the phone reappears on Wi-Fi."
  echo "   Check: /usr/bin/log show --last 10m --predicate 'process == \"remotepairingd\"' | grep 'Resolved bonjour'"
  echo "   (log: ~/Library/Logs/DiskHound-ios-autoinstall.log)"
else
  echo "✅ Installed $SCHEME  $(date '+%Y-%m-%d %H:%M:%S')"
fi
