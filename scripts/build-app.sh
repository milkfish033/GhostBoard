#!/bin/bash
# Run from anywhere. Produces an ad-hoc signed native bundle without external dependencies.
set -eu
cd "$(dirname "$0")/.."
swift build -c release
binary="$(swift build --show-bin-path -c release)/GhostBoard"
out="$PWD/dist"
app="$out/GhostBoard.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$out/AppIcon.iconset"
cp "$binary" "$app/Contents/MacOS/GhostBoard"
cp scripts/Info.plist "$app/Contents/Info.plist"
"$binary" --export-art "$out"
for points in 16 32 128 256 512; do
    sips -z "$points" "$points" "$out/Icon.png" --out "$out/AppIcon.iconset/icon_""$points""x$points.png" >/dev/null
    twice=$((points * 2))
    sips -z "$twice" "$twice" "$out/Icon.png" --out "$out/AppIcon.iconset/icon_""$points""x$points@2x.png" >/dev/null
done
iconutil -c icns "$out/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ditto -c -k --keepParent --norsrc "$app" "$out/GhostBoard-macOS.zip"
printf 'Built %s\n' "$app"
