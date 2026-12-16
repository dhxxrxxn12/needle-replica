#!/bin/bash
# Build, bundle and ad-hoc sign NeedleReplica.app (no Xcode required).
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="NeedleReplica"
DIST="dist/${APP_NAME}.app"
VERSION="${VERSION:-1.0}"

echo "==> swift build -c release"
swift build -c release

echo "==> assembling ${DIST}"
rm -rf "${DIST}"
mkdir -p "${DIST}/Contents/MacOS" "${DIST}/Contents/Resources"
cp ".build/release/${APP_NAME}" "${DIST}/Contents/MacOS/${APP_NAME}"
chmod +x "${DIST}/Contents/MacOS/${APP_NAME}"

# Vendor MediaRemoteAdapter (BSD-3, see vendor/mediaremote-adapter/LICENSE):
# framework + perl driver + test client used via /usr/bin/perl for any-app
# now-playing. Not linked; loaded by the perl process at runtime.
MA_DIR="vendor/mediaremote-adapter"
if [ -d "$MA_DIR/MediaRemoteAdapter.framework" ]; then
  cp -R "$MA_DIR/MediaRemoteAdapter.framework" "${DIST}/Contents/Resources/"
  cp "$MA_DIR/mediaremote-adapter.pl" "$MA_DIR/MediaRemoteAdapterTestClient" "$MA_DIR/LICENSE" "${DIST}/Contents/Resources/"
  chmod +x "${DIST}/Contents/Resources/MediaRemoteAdapterTestClient"
  cp "$MA_DIR/LICENSE" "${DIST}/Contents/Resources/MediaRemoteAdapter-LICENSE.txt" 2>/dev/null || true
fi

cat > "${DIST}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Needle Replica</string>
    <key>CFBundleDisplayName</key><string>Needle Replica</string>
    <key>CFBundleIdentifier</key><string>local.needle-replica</string>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>Needle Replica reads what's playing in Spotify or Music to show it in the island. macOS asks once for each app.</string>
    <key>NSLocationWhenInUseUsageDescription</key>
    <string>Needle Replica shows the weather where you are in the island.</string>
    <key>NSCalendarsUsageDescription</key>
    <string>Needle Replica shows your calendar's events in the island.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>Needle Replica shows your calendar's events in the island.</string>
    <key>NSCameraUsageDescription</key>
    <string>Needle Replica shows your camera in the island's mirror while you have it turned on.</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>Needle Replica shows your AirPods' battery in the island when they connect.</string>
    <key>NSBluetoothPeripheralUsageDescription</key>
    <string>Needle Replica shows your AirPods' battery in the island when they connect.</string>
</dict>
</plist>
PLIST

echo "==> codesigning"
# Stable self-signed identity (created once in the login keychain) so macOS
# TCC grants (location/camera/calendar/screen-recording/bluetooth) persist
# across rebuilds. Ad-hoc signing changes the cdhash every build, which
# makes TCC re-prompt for every permission on every launch. Falls back to
# ad-hoc if the identity is absent.
SIGN_IDENTITY="${CODESIGN_IDENTITY:-NeedleReplica Local Signing}"
if security find-identity -v -p codesigning 2>/dev/null | grep -q "$SIGN_IDENTITY"; then
  echo "    identity: $SIGN_IDENTITY"
else
  echo "    identity not found, falling back to ad-hoc (TCC grants will NOT persist)"
  SIGN_IDENTITY="-"
fi
codesign --force --deep -s "$SIGN_IDENTITY" "${DIST}/Contents/Resources/MediaRemoteAdapter.framework" 2>/dev/null || true
codesign --force -s "$SIGN_IDENTITY" "${DIST}/Contents/Resources/MediaRemoteAdapterTestClient" 2>/dev/null || true
codesign --force --deep -s "$SIGN_IDENTITY" "${DIST}"

echo "==> built: $(pwd)/${DIST}"
codesign -dv "${DIST}" 2>&1 | head -5
ls -lh "${DIST}/Contents/MacOS/${APP_NAME}"
