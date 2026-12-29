#!/bin/bash
# draw.sh: paints the land that goes on the message bar, piece by piece, from the app's own code into web/land/.
# It reads app/ and changes nothing in it. Needs a Mac with Xcode, and /usr/bin/python3 with numpy and Pillow.
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"; WORLD="$HERE/../../../app/Agent/World"; OUT="$HERE/../../land"; B=$(mktemp -d); trap 'rm -r "$B"' EXIT
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}"
M=$(TOOLCHAINS=Metal xcrun -sdk macosx -f metal)
"$M" -isysroot "$(xcrun -sdk macosx --show-sdk-path)" -target air64-apple-macos15.0 -DSRC="\"$WORLD/AnimalHome.metal\"" -c "$HERE/pieces.metal" -I "$WORLD" -o "$B/p.air"
"$(dirname "$M")/metallib" "$B/p.air" -o "$B/p.metallib"
xcrun -sdk macosx swiftc -O -swift-version 5 -suppress-warnings -o "$B/draw" "$HERE/draw.swift"
mkdir -p "$B/raw" "$OUT"; "$B/draw" "$B/p.metallib" "$B/raw"
/usr/bin/python3 "$HERE/sheet.py" "$B/raw" "$OUT"
