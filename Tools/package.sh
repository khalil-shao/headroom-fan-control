#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

app=build/Headroom.app
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
image="Headroom-$version-macOS-arm64.dmg"
codesign --verify --strict --deep "$app"
cmp build/fancurved "$app/Contents/Helpers/fancurved"

stage=$(mktemp -d build/package.XXXXXX)
trap 'rm -rf "$stage"' EXIT
volume="$stage/volume"
mkdir "$volume"
ditto "$app" "$volume/Headroom.app"
ln -s /Applications "$volume/Applications"
hdiutil create -ov -format UDZO -fs HFS+ -volname Headroom -srcfolder "$volume" "$stage/release.dmg"
hdiutil verify "$stage/release.dmg"
mv -f "$stage/release.dmg" "build/$image"
(cd build && shasum -a 256 "$image" | tee "$image.sha256")
