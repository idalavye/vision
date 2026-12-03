#!/bin/sh
# Builds the styled disk image: `app/scripts/make-dmg.sh <Vision.app> <volume name> <out.dmg>`.
#
# The image is made writable first, given its volume icon and its window layout on the mounted volume, then
# compressed. Nothing here talks to Finder, so it runs the same on a runner with nobody at the screen. The art is
# app/Resources/installer (redraw it with app/scripts/make-installer-art.sh). Any step that fails stops the build:
# there is no unstyled fallback.
set -eu
APP=$1
VOLUME=$2
DMG=$3
APPDIR=$(cd "$(dirname "$0")/.." && pwd)
ART="$APPDIR/Resources/installer"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/vision-dmg.XXXXXX")
MOUNT="$WORK/mount"
cleanup() {
	if [ -d "$MOUNT/Vision.app" ]; then hdiutil detach "$MOUNT" -force >&2 || true; fi
	# Never delete through a volume that is still mounted.
	if [ ! -d "$MOUNT/Vision.app" ]; then rm -rf "$WORK"; fi
}
trap cleanup EXIT
trap 'exit 1' INT TERM

mkdir "$WORK/stage" "$MOUNT"
cp -R "$APP" "$WORK/stage/Vision.app"
ln -s /Applications "$WORK/stage/Applications"
# One file holding both resolutions, so the picture is sharp on a Retina screen.
tiffutil -cathidpicheck "$ART/background.png" "$ART/background@2x.png" -out "$WORK/stage/.background.tiff" >&2
cp "$ART/VolumeIcon.icns" "$WORK/stage/.VolumeIcon.icns"

# Some room beyond the files, for the layout and the file system's own records. HFS+, which the picture's alias needs.
SIZE=$(($(du -sm "$WORK/stage" | cut -f1) * 12 / 10 + 20))
hdiutil create -volname "$VOLUME" -srcfolder "$WORK/stage" -fs HFS+ -format UDRW -size "${SIZE}m" "$WORK/rw.dmg" >&2
# Mounted at a folder of our own, so a Vision volume already open on this Mac is left alone.
hdiutil attach "$WORK/rw.dmg" -nobrowse -noautoopen -mountpoint "$MOUNT" >&2

# "This volume has its own icon": byte 8 of the root folder's Finder info.
xattr -wx com.apple.FinderInfo "0000000000000000040000000000000000000000000000000000000000000000" "$MOUNT"
/usr/bin/python3 -I "$APPDIR/scripts/dmg/layout.py" "$MOUNT" "$VOLUME"
rm -rf "$MOUNT/.fseventsd"
sync

# Spotlight can hold a fresh volume for a few seconds.
tries=0
until hdiutil detach "$MOUNT" >&2; do
	tries=$((tries + 1))
	[ "$tries" -lt 6 ] || { echo "make-dmg: could not detach $MOUNT" >&2; exit 1; }
	sleep 5
done
hdiutil convert "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG" >&2
