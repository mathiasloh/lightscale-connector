#!/bin/sh
set -eu
cd "$(dirname "$0")"

xcrun swift build -c release --arch arm64
bin=$(xcrun swift build -c release --arch arm64 --show-bin-path)
app="dist/Lightscale Connector.app"
mkdir -p "$app/Contents/MacOS"
install -m 755 "$bin/LightscaleConnector" "$app/Contents/MacOS/LightscaleConnector"
install -m 644 Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf 'Built %s/%s\n' "$PWD" "$app"
