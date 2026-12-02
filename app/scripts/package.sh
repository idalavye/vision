#!/bin/sh
# Builds the Vision.app people install: the Swift app, the core and a Node runtime to run it, all inside one bundle,
# then a zip and a dmg of it. Prints the folder the files are in.
#
#   app/scripts/package.sh                       an ad-hoc signed bundle, for checking the packaging on this Mac
#   VISION_SIGN_IDENTITY="Developer ID Application: …" VISION_NOTARIZE=1 app/scripts/package.sh
#                                                signed, notarized and stapled: what the release workflow runs
#
# The version is core/package.json's. Signing identities and Apple credentials come from the environment only.
set -eu
cd "$(dirname "$0")/../.."

VERSION=$(node -p "require('./core/package.json').version")
BUILD=${VISION_BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}
IDENTITY=${VISION_SIGN_IDENTITY:--}
NODE_BIN=${VISION_NODE_BINARY:-$(command -v node)}
OUT="$PWD/app/.build/release-out"
APP="$OUT/Vision.app"
NAME="Vision-$VERSION-arm64"
say() { echo "package: $*" >&2; }

file "$NODE_BIN" | grep -q "arm64" || { say "the Node binary at $NODE_BIN is not an arm64 build"; exit 1; }

rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/core"

say "building the core"
(cd core && npm run build >&2)
cp core/package.json core/package-lock.json "$APP/Contents/Resources/core/"
(cd "$APP/Contents/Resources/core" && npm ci --omit=dev --no-audit --no-fund >&2 && rm package-lock.json)
mkdir "$APP/Contents/Resources/core/dist"
# The compiled core without its test and its type declarations.
(cd core/dist && find . -type f ! -name "smoke.*" ! -name "*.d.ts" ! -name "*.map" | cpio -pdm "$APP/Contents/Resources/core/dist" 2>/dev/null)

say "building the app"
swift build -c release --arch arm64 --package-path app >&2
cp "$(swift build -c release --arch arm64 --package-path app --show-bin-path)/Vision" "$APP/Contents/MacOS/Vision"
cp "$NODE_BIN" "$APP/Contents/Helpers/node"
chmod 755 "$APP/Contents/Helpers/node"
[ -f app/Resources/AppIcon.icns ] && cp app/Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>Vision</string>
	<key>CFBundleIdentifier</key><string>com.idalavye.vision</string>
	<key>CFBundleName</key><string>Vision</string>
	<key>CFBundleDisplayName</key><string>Vision</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$VERSION</string>
	<key>CFBundleVersion</key><string>$BUILD</string>
	<key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
	<key>LSMinimumSystemVersion</key><string>15.0</string>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSHumanReadableCopyright</key><string>Vision $VERSION</string>
</dict>
</plist>
PLIST

# Sign inside out: every Mach-O file in the core's dependencies, the Node runtime, then the bundle around them.
if [ "$IDENTITY" = "-" ]; then
	say "signing ad hoc (no Developer ID given): fine for this Mac, not for anyone else's"
	sign() { codesign --force --sign - "$@" >&2; }
else
	say "signing as $IDENTITY"
	sign() { codesign --force --options runtime --timestamp --sign "$IDENTITY" "$@" >&2; }
fi
find "$APP/Contents/Resources/core" -type f \( -name "*.node" -o -name "*.dylib" -o -perm -u+x \) | while read -r candidate; do
	if file -b "$candidate" | grep -q "Mach-O"; then sign "$candidate"; fi
done
sign --entitlements app/Resources/Node.entitlements "$APP/Contents/Helpers/node"
sign --entitlements app/Resources/Vision.entitlements "$APP"
codesign --verify --deep --strict "$APP"

if [ "${VISION_NOTARIZE:-0}" = "1" ]; then
	[ "$IDENTITY" != "-" ] || { say "notarizing needs a Developer ID signature"; exit 1; }
	say "notarizing the app"
	ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
	scripts/notarize.sh "$OUT/notarize.zip"
	rm "$OUT/notarize.zip"
	xcrun stapler staple "$APP" >&2
fi

say "making $NAME.zip and $NAME.dmg"
ditto -c -k --keepParent "$APP" "$OUT/$NAME.zip"
STAGE="$OUT/dmg"
mkdir "$STAGE"
cp -R "$APP" "$STAGE/Vision.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Vision $VERSION" -srcfolder "$STAGE" -ov -format UDZO -imagekey zlib-level=9 "$OUT/$NAME.dmg" >&2
rm -rf "$STAGE"
if [ "$IDENTITY" != "-" ]; then codesign --force --timestamp --sign "$IDENTITY" "$OUT/$NAME.dmg" >&2; fi
if [ "${VISION_NOTARIZE:-0}" = "1" ]; then
	say "notarizing the disk image"
	scripts/notarize.sh "$OUT/$NAME.dmg"
	xcrun stapler staple "$OUT/$NAME.dmg" >&2
fi
(cd "$OUT" && shasum -a 256 "$NAME.zip" "$NAME.dmg" > SHA256SUMS.txt)
echo "$OUT"
