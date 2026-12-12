#!/usr/bin/env node
// Turns the licence files into the text that `.soon -license` prints.
//
//   node tools/licenses.js <out.txt> <file>...
//
// The text is appended to the SOON file after the frames. It is plain ASCII
// for the Spectrum character set: Markdown marks are dropped, paragraphs are
// re-flowed and word-wrapped to 31 columns (a full 32-column line followed by
// a CR would print an empty line), lines end in CR, and a 0 byte ends it.
'use strict';
const fs = require('fs');
const path = require('path');

const WIDTH = 31;
const [out, ...files] = process.argv.slice(2);
if (!out || !files.length) {
  console.error('usage: licenses.js <out.txt> <file>...');
  process.exit(1);
}

function clean(s) {
  return s
    .replace(/\[([^\]]+)\]\(([^)]+)\)/g, '$1 ($2)')     // [text](url)
    .replace(/\*\*/g, '')                                // **bold**
    .replace(/(^|[\s"(/])[_*]([^_*]+?)[_*](?=$|[\s".,)'/:;])/g, '$1$2') // _em_ *em*
    .replace(/`/g, "'")                                  // ` is the pound sign
    .replace(/[‘’]/g, "'")
    .replace(/[“”]/g, '"')
    .replace(/[–—]/g, '-')
    .replace(/™/g, '(TM)')
    .replace(/©/g, '(c)')
    .replace(/[^\x20-\x7e]/g, '?');
}

function wrap(text, indent) {
  const lines = [];
  let line = '';
  for (let word of text.split(/\s+/).filter(Boolean)) {
    while (word.length > WIDTH - indent.length) {        // long URLs: hard break
      if (line) { lines.push(line); line = ''; }
      lines.push(indent + word.slice(0, WIDTH - indent.length));
      word = word.slice(WIDTH - indent.length);
    }
    if (!line) line = (lines.length ? indent : '') + word;
    else if (line.length + 1 + word.length <= WIDTH) line += ' ' + word;
    else { lines.push(line); line = indent + word; }
  }
  if (line) lines.push(line);
  return lines;
}

// Splits Markdown or plain text into paragraphs: blank lines, headings,
// rules and list items start new ones; other lines join the one before.
function paragraphs(src) {
  const paras = [];
  let cur = null;
  for (let raw of src.split(/\r?\n/)) {
    let l = raw.replace(/^>\s?/, '').trimEnd();
    if (!l.trim()) { cur = null; continue; }
    if (/^\s*([-=]{3,})\s*$/.test(l)) { paras.push({ rule: true }); cur = null; continue; }
    const h = l.match(/^#+\s+(.*)/);
    if (h) { paras.push({ text: h[1].toUpperCase(), heading: true }); cur = null; continue; }
    const li = l.match(/^\s*[-*]\s+(.*)/);
    if (li) { cur = { text: li[1], bullet: true }; paras.push(cur); continue; }
    if (cur) cur.text += ' ' + l.trim();
    else { cur = { text: l.trim() }; paras.push(cur); }
  }
  return paras;
}

const outLines = [];
for (const f of files) {
  const title = path.basename(f).replace(/\.md$/i, '');
  outLines.push('='.repeat(WIDTH), clean(title), '='.repeat(WIDTH), '');
  for (const p of paragraphs(fs.readFileSync(f, 'utf8'))) {
    if (p.rule) { outLines.push('-'.repeat(WIDTH), ''); continue; }
    const t = clean(p.text);
    if (p.bullet) outLines.push(...wrap('- ' + t, '  '));
    else outLines.push(...wrap(t, ''));
    outLines.push('');
  }
}
while (outLines.length && outLines[outLines.length - 1] === '') outLines.pop();

const text = outLines.join('\r') + '\r';
fs.writeFileSync(out, Buffer.concat([Buffer.from(text, 'latin1'), Buffer.from([0])]));
console.log(`${out}: ${text.length + 1} bytes, ${outLines.length} lines`);
