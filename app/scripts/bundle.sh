#!/bin/sh
# Builds the SwiftPM executable and wraps it in Vision.app, so macOS treats it as a real app
# (its own Dock icon, notifications, accessibility). Prints the bundle path.
set -e
cd "$(dirname "$0")/.."
swift build -c "${1:-debug}" >&2
APP=".build/Vision.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp ".build/${1:-debug}/Vision" "$APP/Contents/MacOS/Vision"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>Vision</string>
	<key>CFBundleIdentifier</key><string>local.vision.app</string>
	<key>CFBundleName</key><string>Vision</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>0.1.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>LSMinimumSystemVersion</key><string>15.0</string>
	<key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP" >&2
echo "$PWD/$APP"
