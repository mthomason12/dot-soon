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
   Next's 9-bit colours, 4×4 ordered dither) and writes the raw frames, the
   palette and the frame delays.
3. `tools/licenses.js` turns the files in `licenses/` into plain text
   wrapped for a 32-column screen.
4. `src/soon.asm` is assembled to exactly 8 KB, and the frames (91 × 48 KB)
   and the licence text are appended to it, giving a 4.4 MB `SOON`. It is
   the only file to copy: `.soon -license` prints the licences from it.

## How it plays

NextZXOS loads only the first 8 KB of a dot command and leaves its file open.
`.soon` reads that file's map of SD card addresses, then streams each frame
straight from the card into the hidden Layer 2 buffer and flips buffers in
the border when the frame is due (the GIF's own delays: 50 ms a frame, one
100 ms frame). It needs 13 RAM pages from NextZXOS and puts every NextReg,
the second Layer 2 palette and the border back as they were.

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
