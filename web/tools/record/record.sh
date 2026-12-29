#!/bin/bash
# record.sh <id> [frames a second]
# Records one animal from the app's own code into web/animals/<id>.js and web/animals/<id>/. It reads app/ and changes
# nothing in it. Needs a Mac with Xcode, and /usr/bin/python3 with numpy and Pillow.
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"; WEB="$HERE/../.."; WORLD="$WEB/../app/Agent/World"; ID=$1; FPS=${2:-60}
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}"
# From CardFilms.cuts (from, length, own, sink, near, land), then IslandAnimal.all's home (place, column, row, below, above, across),
# then how many rows of the land go by. Copy a new animal's own numbers here.
case $ID in
  wren)    N="28.958 4.625 69 0 0 34  0 77 61 34 28 .42" BAND=120 ;;
  crow)    N="32.958 4.833 69 0 0 26  1 70 67 24 40 .46" BAND=20 ;;
  whale)   N="23.875 5.542 96 36 0 0  2 71 66 20 40 .46" BAND=0 ;;
  dolphin) N="18.417 4.542 69 34 0 0  3 70 60 22 36 .46" BAND=0 ;;
  wolf)    N="75.625 5 69 0 1 71      4 61 66 16 42 .42" BAND=120 ;;
  lion)    N="36.042 5.208 69 0 0 74  5 77 67 16 43 .5" BAND=26 ;;
  bat)     N="46.958 5.417 69 0 1 40  6 62 39 52 14 .42" BAND=120; export TOLERANCE=10 ;;  # its soft edges have thousands of colors
  corgi)   N="75.292 4.417 69 0 1 115 7 76 68 13 38 .52" BAND=120 ;;
  *) echo "record.sh has no numbers for $ID yet: add its line."; exit 1 ;;
esac
NAME="$(echo ${ID:0:1} | tr a-z A-Z)${ID:1}"; B=$(mktemp -d); trap 'rm -r "$B"' EXIT
M=$(TOOLCHAINS=Metal xcrun -sdk macosx -f metal); SDK=$(xcrun -sdk macosx --show-sdk-path)
air() { "$M" -isysroot "$SDK" -target air64-apple-macos15.0 -DSRC="\"$WORLD/$1.metal\"" -DFN=islandPixel$NAME -c "$HERE/$2.metal" -I "$WORLD" -o "$B/$2.air"; }
air IslandPixel$NAME animal; air AnimalHome home
"$(dirname "$M")/metallib" "$B/animal.air" "$B/home.air" -o "$B/a.metallib"
echo "func simType() -> any IslandSimulation.Type { IslandPixel${NAME}Sim.self }" > "$B/chosen.swift"
# One line of the whale's is more than the compiler for the Mac works out in time, so its copy here says the types.
sed 's|let far = Int(((a.said + b.said + c.said) / 3 \* min(max(away / 10, 0), 1) \* Self.voiceReach).rounded())|let mean: Float = (a.said + b.said + c.said) / 3, close: Float = min(max(away / 10, 0), 1), far = Int((mean * close * Self.voiceReach).rounded())|' \
  "$WORLD/IslandPixel${NAME}Sim.swift" > "$B/sim.swift"
cp "$HERE/main.swift" "$B/main.swift"
xcrun -sdk macosx swiftc -O -swift-version 5 -suppress-warnings -o "$B/record" "$WORLD/IslandSimulation.swift" "$WORLD/TalkTrail.swift" "$B/sim.swift" "$B/chosen.swift" "$B/main.swift"
mkdir -p "$B/raw" "$WEB/animals/$ID"
"$B/record" "$B/a.metallib" "$B/raw" $FPS $N
/usr/bin/python3 "$HERE/pack.py" "$B/raw" "$ID" "$WEB/animals" $BAND
