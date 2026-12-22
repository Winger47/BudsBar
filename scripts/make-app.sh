#!/bin/bash
# Builds BudsBar.app in this folder and signs it for use on this Mac.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP="BudsBar.app"

# An old copy that is still running would keep the earbuds' control channel busy.
pkill -x BudsBar || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/BudsBar" "$APP/Contents/MacOS/BudsBar"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>local.budsbar</string>
    <key>CFBundleName</key><string>BudsBar</string>
    <key>CFBundleExecutable</key><string>BudsBar</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>BudsBar uses Bluetooth to read and change your earbuds' settings.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $PWD/$APP"
