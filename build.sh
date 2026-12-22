#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="build/Headroom.app"
mkdir -p build
core=(Sources/Language.swift Sources/Config.swift Sources/SMC.swift Sources/Hardware.swift Sources/Compatibility.swift Sources/FanController.swift)
flags=(-target arm64-apple-macosx14.0 -framework IOKit)
if [[ "${1:-}" == check ]]; then
    swiftc "${flags[@]}" -D CHECK Sources/*.swift Tests/Check.swift -o build/check
    build/check
    exit
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/Headroom.iconset
swiftc "${flags[@]}" -O Sources/*.swift -o "$app/Contents/MacOS/Headroom"
swiftc "${flags[@]}" -O -D SERVICE "${core[@]}" Service/main.swift -o build/fancurved
swift Tools/Icon.swift build/Headroom.iconset
iconutil -c icns build/Headroom.iconset -o "$app/Contents/Resources/Headroom.icns"
cp LICENSE FanCurve-LICENSE.txt "$app/Contents/Resources/"
cp -R Resources/*.lproj "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
codesign --force --sign - build/fancurved
mkdir -p "$app/Contents/Helpers"
install -m 755 build/fancurved "$app/Contents/Helpers/"
install -m 755 install-service.sh "$app/Contents/Resources/"
install -m 644 Service/default.json "$app/Contents/Resources/"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
codesign --verify --strict build/fancurved
