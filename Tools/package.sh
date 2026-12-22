#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

app=build/Headroom.app
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
image="build/Headroom-$version-macOS-arm64.dmg"
codesign --verify --strict --deep "$app"
codesign --verify --strict build/fancurved

stage=$(mktemp -d build/package.XXXXXX)
trap 'rm -rf "$stage"' EXIT
scripts="$stage/scripts"
volume="$stage/volume"
mkdir -p "$scripts/build" "$scripts/Service" "$volume"
install -m 755 Tools/postinstall install-service.sh "$scripts/"
install -m 755 build/fancurved "$scripts/build/"
install -m 644 Service/default.json "$scripts/Service/"
pkgbuild --nopayload --scripts "$scripts" --identifier local.breeze.fans.service \
    --version "$version" "$volume/Headroom Fan Service.pkg"

ditto "$app" "$volume/Headroom.app"
ln -s /Applications "$volume/Applications"
hdiutil create -ov -format UDZO -fs HFS+ -volname Headroom -srcfolder "$volume" "$stage/release.dmg"
hdiutil verify "$stage/release.dmg"
mv -f "$stage/release.dmg" "$image"
shasum -a 256 "$image"
