# Credits and licence

This folder is PLAYVID, the video player dot command for the ZX Spectrum Next from the System/Next distribution (tbblue), as the framework module `vidplayer`.

## Origin

- Repository: https://gitlab.com/thesmog358/tbblue
- Commit: `44e573bd3b7d416347a23ce39535aed61b7657b4` (aralbrec, 6 November 2025), the last commit that changed the player's source.
- Source: `src/c/DotCommands/playvid/`. Every file is here unchanged, except the original Windows build (`build.bat`, `zproject-main.lst` and `zproject-ram.lst`). A framework project's Makefile builds the player instead (`docs/vidplayer.md`).
- Author: aralbrec, the author of every commit to the player's source in the tbblue repository.

`README.TXT` is the author's own description of the player and its formats.

## Licence

The player carries no licence of its own: there is no licence text in its source and no entry for it in the distribution's `docs/licenses/`. The Next License therefore applies. Its text is in `LICENSE-NEXT.md`, copied unchanged from the distribution. Under it, a software part with source under `/src/` and no licence of its own is open source under the MIT licence:

> All software parts of this _Distribution_ are considered automatically **"Closed Source"/"Further distribution denied"** individually if they are **NOT** accompanied by a license and **"Open Source"/"Further distribution permitted**" under the **MIT license** if they include source code located under */src/* even if they don't include a license. If they **DO** include a license (found under */docs/licenses*) that license shall be in force.

The distribution gives no copyright notice for the player. The MIT licence terms that apply to it:

> Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

Any copy or substantial portion of this code, in source or built form, keeps this file and `LICENSE-NEXT.md` with it.
