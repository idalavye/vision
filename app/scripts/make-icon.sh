#!/bin/sh
# Redraws app/Resources/AppIcon.icns from the icon the app itself draws (AppIconArt in Snapshot.swift).
# Run it after changing that drawing, and commit the result.
set -eu
cd "$(dirname "$0")/.."
swift build >&2
SET=".build/AppIcon.iconset"
rm -rf "$SET"
./.build/debug/Vision --icon "$SET" >&2
mkdir -p Resources
iconutil -c icns "$SET" -o Resources/AppIcon.icns
echo "$PWD/Resources/AppIcon.icns"
