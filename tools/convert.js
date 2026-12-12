#!/usr/bin/env node
// Converts raw 256x192 RGB frames into a Layer 2 delta stream for .soon.
//
//   node tools/convert.js <frames.rgb> <delays> <outdir> [--preview]
//
// <frames.rgb> raw 8-bit RGB, 256x192 per frame, every frame of the GIF
//              (build.sh makes it with ImageMagick).
// <delays>     comma-separated frame delays in 1/100 s, one per frame.
//
// Outputs in <outdir>:
//   soon_stream.bin  the frames as a lossless delta stream (below), a whole
//                    number of 512-byte sectors
//   soon_data.inc    frame count, stream size and loop point, delay table,
//                    palette and transparency colour for src/soon.asm
//   preview.ppm      (--preview) a strip of frames as the Next will show them
//
// THE STREAM
//
// The player reads it straight from the SD card's data port, so it is cut
// into 512-byte sectors and no op crosses a sector boundary. A frame is a
// list of ops that change the hidden Layer 2 buffer, which holds the frame
// before last; a frame that starts with $7D has the player copy the frame
// on show into it first (zxnDMA), and is then coded against that. Writing
// starts at the top of the buffer's first 8K page.
//
//   $00 lo hi   end of sector: (hi:lo) padding bytes follow to the end of it
//   $01-$7C     skip n bytes
//   $7D         (first in a frame) copy the frame on show into the buffer
//   $7E         end of frame
//   $7F         go to the start of the next 8K page of the buffer
//   $80-$BD     copy $BE - op bytes (1..62) that follow
//   $C0-$FD v   fill $FE - op bytes (1..62) with v
//
// Copy and fill codes, doubled, are the low byte of a jump into a table of
// INIs or of LD (HL),E : INC HL that does exactly that many (src/soon.asm).
//
// Stream order: frame 0 in full (every byte written, so the buffer needs no
// clearing), then from sector LOOP_SECTOR the loop: frames 1..N-1 and frame 0
// again, each against the frame before. The player goes back to LOOP_SECTOR
// at the end.
'use strict';
const fs = require('fs');
const path = require('path');

const W = 256, H = 192, FS = W * H;

const [inFile, delayArg, outDir] = process.argv.slice(2);
if (!inFile || !delayArg || !outDir) {
  console.error('usage: convert.js <frames.rgb> <delays> <outdir> [--preview]');
  process.exit(1);
}
const PREVIEW = process.argv.includes('--preview');

const raw = fs.readFileSync(inFile);
if (raw.length % (FS * 3)) throw new Error('input is not a whole number of 256x192 RGB frames');
const N = raw.length / (FS * 3);
const delays = delayArg.split(',').map(Number);
if (delays.length !== N) throw new Error(`${N} frames but ${delays.length} delays`);
if (N > 255) throw new Error('at most 255 frames');

// ---- the Next's 9-bit colour space, 4x4 ordered dither -------------------
// Ordered dither keeps still areas still from frame to frame (no crawling
// noise), and 3 bits a channel is what Layer 2's 9-bit palette entries hold.
const BAYER = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5];
const lvl = (v, t) => Math.min(7, Math.floor((v * 7) / 255 + t));
const L2V = (l) => Math.round((l * 255) / 7);
const c9rgb = (c) => [L2V(c >> 6), L2V((c >> 3) & 7), L2V(c & 7)];

const hist = new Uint32Array(512);
const q9 = [];
for (let f = 0; f < N; f++) {
  const rgb = raw.subarray(f * FS * 3, (f + 1) * FS * 3);
  const q = new Uint16Array(FS);
  for (let i = 0; i < FS; i++) {
    const t = (BAYER[((i >> 8) & 3) * 4 + (i & 3)] + 0.5) / 16;
    q[i] = (lvl(rgb[i * 3], t) << 6) | (lvl(rgb[i * 3 + 1], t) << 3) | lvl(rgb[i * 3 + 2], t);
    hist[q[i]]++;
  }
  q9.push(q);
}

// Palette: the colours used, most used first. 512 colours exist; if more
// than 256 are used, the rest map to their nearest palette colour.
const used = [...hist.keys()].filter((c) => hist[c]).sort((a, b) => hist[b] - hist[a]);
const palette = used.slice(0, 256);
const map9 = new Int16Array(512).fill(-1);
palette.forEach((c, i) => (map9[c] = i));
for (const c of used.slice(256)) {
  const [r, g, b] = c9rgb(c);
  let best = 0, bd = Infinity;
  palette.forEach((p, i) => {
    const [pr, pg, pb] = c9rgb(p);
    const d = (r - pr) ** 2 + (g - pg) ** 2 + (b - pb) ** 2;
    if (d < bd) { bd = d; best = i; }
  });
  map9[c] = best;
}
while (palette.length < 256) palette.push(0);

// Layer 2 shows the layer below through any pixel whose colour (RRRGGGBB,
// the top 8 bits of the 9-bit entry) equals the global transparency colour.
// Pick one that no palette entry has.
const used8 = new Set(palette.map((c) => c >> 1));
let trans = 0xe3;
while (used8.has(trans)) trans = (trans + 1) & 255;

// ---- delta stream ----------------------------------------------------------
const PAGE = 8192, SECTOR = 512, ROOM = SECTOR - 3;   // 3 bytes kept for the sector end
const MAXRUN = 62, MAXSKIP = 124;
const idx = [];
for (let f = 0; f < N; f++) {
  const fr = new Uint8Array(FS);
  for (let i = 0; i < FS; i++) fr[i] = map9[q9[f][i]];
  idx.push(fr);
}

// What the player spends on each op, in T-states at 28 MHz: fitted to the
// player's measured times in jNext (to 0.35 ms a frame), which run above the
// instruction counts in src/soon.asm.
const T = {
  copy: (n) => 71 + 16.2 * n,
  fill: (n) => 85 + 15 * n,
  skip: 88,
  page: 110,
  end: 60,
  sector: 1660,                      // pad, CRC, raster poll, next token
  dma: 6 * 25400,                    // copying the frame on show
};
// At 50 Hz a frame is on show for 2 or 3 vblanks in turn (40 or 60 ms), so
// every frame must be drawn within 40 ms; the encoder aims for BUDGET_MS.
// A sector is cut short when its ops would take more than SECTOR_T, as the
// player only looks at the raster between sectors.
const BUDGET_MS = 37;
const SECTOR_T = 56000;

class Out {
  constructor(base) { this.b = []; this.base = base; this.secT = 0; this.t = 0; }
  at() { return (this.base + this.b.length) % SECTOR; }
  closeSector() {
    const pad = SECTOR - this.at() - 3;
    this.b.push(0, pad & 255, pad >> 8);
    for (let i = 0; i < pad; i++) this.b.push(0);
    this.secT = 0;
    this.t += T.sector;
  }
  op(bytes, t) {                     // an op never crosses a sector
    if (this.at() + bytes.length > ROOM || this.secT + t > SECTOR_T) this.closeSector();
    this.b.push(...bytes);
    this.secT += t;
    this.t += t;
  }
}

// Encodes cur against ref, the frame the hidden buffer will hold. With dma
// the player first copies the frame on show into it. Unchanged runs up to
// gap bytes inside a change go out in the copy (fewer ops, more bytes);
// runs of fillMin equal bytes or more become fills.
function encodeFrame(o, cur, ref, dma, gap, fillMin) {
  if (dma) { o.op([0x7d], T.dma); o.secT -= T.dma; }
  let page = 0;
  let i = 0;
  for (;;) {
    let j = i;
    while (j < FS && cur[j] === ref[j]) j++;
    if (j === FS) break;
    while ((j >> 13) > page) { o.op([0x7f], T.page); page++; i = page * PAGE; }
    for (let skip = j - i; skip > 0; skip -= MAXSKIP) o.op([Math.min(MAXSKIP, skip)], T.skip);
    // the changed span, which stays inside this page
    const end = (page + 1) * PAGE;
    let e = j;
    for (;;) {
      while (e < end && cur[e] !== ref[e]) e++;
      let g = e;
      while (g < end && g - e <= gap && cur[g] === ref[g]) g++;
      if (g < end && g - e <= gap && cur[g] !== ref[g]) e = g; else break;
    }
    let k = j;
    let lit = [];
    const flush = () => {
      while (lit.length) {
        const n = Math.min(MAXRUN, lit.length, ROOM - o.at() - 1);
        if (n < 1 || o.secT + T.copy(n) > SECTOR_T) { o.closeSector(); continue; }
        o.op([0xbe - n, ...lit.slice(0, n)], T.copy(n));
        lit = lit.slice(n);
      }
    };
    while (k < e) {
      let r = k + 1;
      while (r < e && cur[r] === cur[k] && r - k < MAXRUN) r++;
      if (r - k >= fillMin) { flush(); o.op([0xfe - (r - k), cur[k]], T.fill(r - k)); }
      else for (let m = k; m < r; m++) lit.push(cur[m]);
      k = r;
    }
    flush();
    i = e;
  }
  o.op([0x7e], T.end);
}

// Every frame is tried against the frame before (with the DMA copy) and the
// one before that (no copy), with several gap and fill settings; the
// smallest that fits the budget wins, else the quickest.
const GAPS = [2, 3, 4, 6, 8, 12, 16, 32, 64, 8192], FILLS = [4, 8, 99];
const stream = new Out(0);
const chosen = [];
function encodeBest(f, cur, prev, prev2) {
  let best = null;
  for (const [ref, dma] of [[prev, true], [prev2, false]]) {
    if (!ref) continue;
    for (const gap of GAPS) for (const fill of FILLS) {
      const o = new Out(stream.b.length);
      encodeFrame(o, cur, ref, dma, gap, fill);
      const ms = o.t / 28000, fits = ms <= BUDGET_MS;
      const c = { dma, gap, fill, ms, bytes: o.b.length, fits };
      if (!best || (fits && (!best.fits || c.bytes < best.bytes)) || (!fits && !best.fits && ms < best.ms)) best = c;
    }
  }
  encodeFrame(stream, cur, best.dma ? prev : prev2, best.dma, best.gap, best.fill);
  chosen.push({ f, ...best });
}

const blank = new Uint8Array(FS);
encodeBest(0, idx[0], null, idx[0].map((v) => v ^ 0xff));     // every byte written
if (stream.at()) stream.closeSector();
const loopSector = stream.b.length / SECTOR;
// frame 1 must copy: the first time round the hidden buffer holds nothing
encodeBest(1, idx[1], idx[0], null);
for (let f = 2; f < N; f++) encodeBest(f, idx[f], idx[f - 1], idx[f - 2]);
encodeBest(0, idx[0], idx[N - 1], idx[N - 2]);
if (stream.at()) stream.closeSector();
const streamBuf = Buffer.from(stream.b);
const frameBytes = chosen.map((c) => c.bytes);

// ---- check it: play the stream as the player does, twice round the loop ----
{
  const buf = [new Uint8Array(FS), new Uint8Array(FS)];
  let p = 0, b = 0, worstSector = 0;
  const ms = [];
  const s = streamBuf;
  for (let n = 0; n < 1 + 2 * N; n++) {
    const d = buf[b];
    let o = 0, page = 0, t = 0, ts = 0, first = true;
    for (;;) {
      if (p === s.length) p = loopSector * SECTOR;
      const v = s[p++];
      if (v === 0) {
        const pad = s[p] | (s[p + 1] << 8);
        p += 2 + pad;
        if (p % SECTOR) throw new Error('bad sector end');
        t += T.sector;
        worstSector = Math.max(worstSector, ts);
        ts = 0;
        continue;
      }
      if (v === 0x7d) {
        if (!first) throw new Error('DMA op inside a frame');
        d.set(buf[b ^ 1]);
        t += T.dma;
      } else if (v === 0x7e) { t += T.end; break; }
      else if (v === 0x7f) { page++; o = page * PAGE; t += T.page; ts += T.page; }
      else if (v < 0x80) { o += v; t += T.skip; ts += T.skip; }
      else if (v < 0xbe) { const m = 0xbe - v; for (let q = 0; q < m; q++) d[o++] = s[p++]; t += T.copy(m); ts += T.copy(m); }
      else if (v >= 0xc0 && v < 0xfe) { const m = 0xfe - v, x = s[p++]; for (let q = 0; q < m; q++) d[o++] = x; t += T.fill(m); ts += T.fill(m); }
      else throw new Error(`bad op ${v}`);
      if (o > (page + 1) * PAGE) throw new Error('op crosses a page');
      first = false;
    }
    const want = idx[n % N];
    for (let i = 0; i < FS; i++) if (d[i] !== want[i]) throw new Error(`frame ${n} differs at byte ${i}`);
    ms.push(t / 28e3);
    b ^= 1;
  }
  const loop = ms.slice(1);
  const avg = loop.reduce((a, x) => a + x, 0) / loop.length;
  const copies = chosen.slice(1).filter((c) => c.dma).length;
  console.log(`verified: ${1 + 2 * N} frames played pixel-exact; drawing a frame takes about ${avg.toFixed(1)} ms on average, ${Math.max(...loop).toFixed(1)} ms at most (budget ${BUDGET_MS}); ${copies} of ${N} frames use the DMA copy; worst sector ${(worstSector / 28e3).toFixed(2)} ms`);
}

// ---- outputs ----------------------------------------------------------------
fs.mkdirSync(outDir, { recursive: true });
fs.writeFileSync(path.join(outDir, 'soon_stream.bin'), streamBuf);
const bin = Buffer.concat(idx.map((x) => Buffer.from(x)));   // for the preview

const hex = (v) => '$' + v.toString(16).padStart(2, '0');
const inc = ['; generated by tools/convert.js - do not edit', ''];
inc.push(`defc FRAMES         = ${N}`);
inc.push(`defc TRANS_COLOUR   = ${hex(trans)}`);
inc.push(`defc STREAM_SECTORS = ${streamBuf.length / SECTOR}`);
inc.push(`defc LOOP_SECTOR    = ${loopSector}`);
inc.push('');
inc.push('; each frame\'s display time in 1/300 s (GIF delay in 1/100 s x 3)');
inc.push('delays:');
for (let i = 0; i < N; i += 16) inc.push('        defb ' + delays.slice(i, i + 16).map((d) => Math.min(255, d * 3)).join(','));
inc.push('');
inc.push('; 256 entries of (RRRGGGBB, 0000000B) for NextReg $44');
inc.push('palette:');
for (let i = 0; i < 256; i += 8) {
  const row = [];
  for (let k = i; k < i + 8; k++) row.push(`${hex(palette[k] >> 1)},${palette[k] & 1}`);
  inc.push('        defb ' + row.join(','));
}
fs.writeFileSync(path.join(outDir, 'soon_data.inc'), inc.join('\n') + '\n');

if (PREVIEW) {
  const sel = [0, 10, 16, 20, 40, 70, 80, N - 1];
  const hdr = Buffer.from(`P6 ${W} ${H * sel.length} 255\n`);
  const px = Buffer.alloc(FS * 3 * sel.length);
  let o = 0;
  for (const f of sel) for (let i = 0; i < FS; i++) {
    const c = c9rgb(palette[bin[f * FS + i]]);
    px[o++] = c[0]; px[o++] = c[1]; px[o++] = c[2];
  }
  fs.writeFileSync(path.join(outDir, 'preview.ppm'), Buffer.concat([hdr, px]));
}

console.log(`${N} frames, ${used.length} colours, stream ${streamBuf.length} bytes (raw would be ${N * FS}), largest frame ${Math.max(...frameBytes)} bytes, loop at sector ${loopSector}`);
