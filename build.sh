#!/bin/sh
# Builds build/SOON, the .soon dot command, from an animated GIF.
#
#   ./build.sh [path/to/soon.gif]
#
# Needs ImageMagick (magick), Node.js and z88dk (z88dk-z80asm).
# Copy build/SOON to the /dot folder of the Next's SD card.
set -e
cd "$(dirname "$0")"

GIF="${1:-$HOME/Downloads/soon.gif}"
# The GIF is 498x498; the Next's Layer 2 is 256x192 (4:3). Keep the full
# width and the band of rows that holds all the text, then scale.
CROP="498x374+0+100"

mkdir -p build
magick "$GIF" -coalesce -crop "$CROP" +repage -resize '256x192!' -depth 8 rgb:build/frames.rgb
DELAYS=$(magick identify -format "%T," "$GIF")
node tools/convert.js build/frames.rgb "${DELAYS%,}" build --preview
# the licences that .soon -license prints, appended after the frames
node tools/licenses.js build/licenses.txt licenses/gitinit2gameshit-LICENSE \
    licenses/playvid-CREDITS.md licenses/playvid-LICENSE-NEXT.md

( cd build && z88dk-z80asm -mz80n -b -m -I. -o=soon.bin ../src/soon.asm )
test "$(wc -c < build/soon.bin)" -eq 8192

cat build/soon.bin build/soon_frames.bin build/licenses.txt > build/SOON
rm -f build/frames.rgb src/soon.o
echo "built build/SOON ($(wc -c < build/SOON) bytes)"
