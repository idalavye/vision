#!/bin/sh
# Builds the SwiftPM executable and wraps it in Vision.app, so macOS treats it as a real app
# (its own Dock icon, notifications, accessibility). Prints the bundle path.
set -e
cd "$(dirname "$0")/.."
swift build -c "${1:-debug}" >&2
APP=".build/Vision.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ../CHANGELOG.md "$APP/Contents/Resources/CHANGELOG.md"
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
# An ad hoc signature changes with every build, so the Keychain asks again for each saved key. A real identity keeps
# the signature's requirement the same across builds, and "Always Allow" then holds: VISION_DEV_IDENTITY, or the
# Apple Development identity in your keychain, or else a Developer ID one. With none, the build is signed ad hoc.
IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null | sed -n -E 's/.*"((Apple Development|Developer ID Application)[^"]*)".*/\1/p')"
# Apple Development first: it is the one meant for builds that stay on this Mac.
IDENTITY="${VISION_DEV_IDENTITY:-$(printf '%s\n' "$IDENTITIES" | sort | head -1)}"
if [ -n "$IDENTITY" ] && codesign --force --sign "$IDENTITY" "$APP" >&2; then
	echo "signed as: $IDENTITY" >&2
else
	echo "signed ad hoc: the Keychain will ask again after each build" >&2
	codesign --force --sign - "$APP" >&2
fi
echo "$PWD/$APP"
