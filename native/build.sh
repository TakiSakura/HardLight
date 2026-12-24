#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
temp=$(mktemp -d "$PWD/build/tmp.XXXXXX")
trap 'rm -rf "$temp"' EXIT
app="$temp/HardLight.app"
res="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$res"
cp Info.plist "$app/Contents/"
cp Light.metal ../src/LICENSE "$res/"
swift Tools/Compile.swift Landmarks.mlpackage "$res/Landmarks.mlmodelc"
swiftc -target arm64-apple-macos14.0 Tracking.swift Fingertips.swift Snow.swift Duo.swift Stack.swift Gesture.swift Renderer.swift Spatial/Occlusion.swift Tools/Verify.swift -o "$temp/verify"
"$temp/verify" "$res"
iconutil -c icns "$res/HardLight.iconset" -o "$res/HardLight.icns"
rm -r "$res/HardLight.iconset"
swiftc -O -whole-module-optimization -target arm64-apple-macos14.0 -parse-as-library *.swift Spatial/*.swift -o "$app/Contents/MacOS/HardLight"
codesign --force --sign - "$app"
codesign -v --strict "$app"
rm -rf build/HardLight.app
mv "$app" build/
echo "Ready: $PWD/build/HardLight.app"
