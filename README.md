# .SOON

A ZX Spectrum Next dot command that plays the "Soon™" animation on Layer 2,
looping until a key is pressed, then returns to NextZXOS.

```
.soon           play
.soon -v        version information
.soon -license  the licences of the code it uses
.soon -? -help  help
```

## Install

Copy `build/SOON` to the `/dot` folder of the SD card.

## Build

```
./build.sh [path/to/soon.gif]
```

Needs ImageMagick (`magick`), Node.js and z88dk (`z88dk-z80asm`). The GIF
defaults to `assets/soon.gif`, the animation in this repository.

1. ImageMagick crops the 498×498 GIF to the 4:3 band that holds the text and
   scales it to 256×192.
2. `tools/convert.js` maps every frame to a 256-colour Layer 2 palette (the
   Next's 9-bit colours, 4×4 ordered dither), then codes the frames as a
   lossless delta stream (below), writing it with the palette and the frame
   delays. It plays the stream back itself and stops if any frame comes out
   different from the original by a single pixel.
3. `tools/licenses.js` turns the files in `licenses/` into plain text
   wrapped for a 32-column screen.
4. `src/soon.asm` is assembled to exactly 8 KB, and the stream and the
   licence text are appended to it, giving a 2.5 MB `SOON` (the 91 raw
   frames would be 4.4 MB). It is the only file to copy: `.soon -license`
   prints the licences from it.

## How it plays

NextZXOS loads only the first 8 KB of a dot command and leaves its file open.
`.soon` reads that file's map of SD card addresses, then streams the frames
straight from the card into the hidden Layer 2 buffer and flips buffers in
the border when the frame is due (the GIF's own delays: 50 ms a frame, one
100 ms frame). It needs 13 RAM pages from NextZXOS and puts every NextReg,
the second Layer 2 palette and the border back as they were.

Each frame in the stream holds only what changed: skips, fills, and runs of
new bytes that go from the card into Layer 2 with `INI`. The hidden buffer
holds the frame before last; where it makes the frame smaller, the frame
first has the zxnDMA copy the frame on show into it and is coded against
that instead. Copy and fill ops jump into a table of unrolled `INI`s and
stores, so the twinkling stars (thousands of small changes a frame) stay
cheap. At 50 Hz a frame is on show for 40 or 60 ms in turn, so the encoder
picks, frame by frame, the smallest coding that the player can draw in
37 ms at 28 MHz, using op costs measured in jNext.

If the SD card can't keep up, playback slows down rather than breaking.
Run `.DEFRAG /dot/SOON` if it reports `Cannot map .SOON file` (the file is in
more than 900 pieces on the card).

## Credits

(c) M Thomason 2026.

The card streaming follows the fast file reads of
[gitinit2gameshit](https://github.com/StalePixels/gitinit2gameshit) (dev
branch, `src/file/sp_file_map_*`) and its PLAYVID video player
(`src/vidplayer`, by aralbrec). Their licences are in `licenses/`, and
built into `SOON`: `.soon -license` shows them.
