#!/bin/sh
# Redraws the disk image's art from the drawings the app holds (InstallerArt.swift): the window background in
# app/Resources/installer/, the volume icon next to it, and PNG copies for people to look at in docs/images/installer/.
# Run it after changing those drawings, and commit the result.
set -eu
cd "$(dirname "$0")/.."
swift build >&2
ART="$PWD/.build/installer-art"
rm -rf "$ART"
./.build/debug/Vision --installer-art "$ART" >&2
mkdir -p Resources/installer ../docs/images/installer
cp "$ART/background.png" "$ART/background@2x.png" Resources/installer/
iconutil -c icns "$ART/VolumeIcon.iconset" -o Resources/installer/VolumeIcon.icns
cp "$ART/background@2x.png" ../docs/images/installer/background@2x.png
cp "$ART/VolumeIcon.iconset/icon_512x512@2x.png" ../docs/images/installer/volume-icon.png
echo "$PWD/Resources/installer"
