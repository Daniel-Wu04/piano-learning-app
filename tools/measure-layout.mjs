#!/usr/bin/env node
// Layout measurer: looks at a Synthesia-style piano tutorial video and writes the layout values that
// tools/import-song.mjs needs (keyboard size and position, which key is which, note colours, the pixel
// rows to sample). Only values that differ from the importer's DEFAULT_LAYOUT are written.
//
// Node built-ins and the ffmpeg / ffprobe binaries only. The video is only ever passed to them as an argument.
// What is measured is what the importer needs to find the keys and the notes. A layout file may carry extra
// hand-set values the measurer does not know (for example minCover); rewriting the file drops them.
//
// usage: node tools/measure-layout.mjs --video <path> --c4-near-x <px> --out <layout.json>
//   --c4-near-x  x position (in the video's pixels) of the left edge of the white key that carries the
//                printed label "C4" (read it off a still); the nearest key boundary is taken as C4.
import { spawn } from 'node:child_process';
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { DEFAULT_LAYOUT, noteName, probeVideo, whiteMidiAt } from './import-song.mjs';

// Sample rows are placed relative to the keyboard; the numbers are the distances used by DEFAULT_LAYOUT
// (the video the defaults were made for), so that video measures back to the same rows.
const NOTES_ABOVE_KEYS = 152; // notes row, px above the first row that shows white keys
const BLACK_ROW_BELOW_KEYS = 48; // black-key row, px below it
const WHITE_ROW_ABOVE_BOTTOM = 20; // white-key row, px above the bottom of the picture
const STRIP_HALF = 120; // the bar-line strip reaches this far above and below the notes row
const GLOW_ABOVE_KEYS = 70; // the note area that is analysed stops this far above the keyboard (hit glow)
const DELAY_RANGE = DEFAULT_LAYOUT.delaySearch; // frames the importer searches for the notes-row -> key delay

// ---------------------------------------------------------------------------------------------
// Frame statistics: keyboard top and black-key bottom
// ---------------------------------------------------------------------------------------------

// Per row of an rgb24 frame: share of white pixels (every channel above 200) and of dark pixels (every channel below 120).
export function rowShares(frame, W, H) {
  const white = new Float32Array(H);
  const dark = new Float32Array(H);
  for (let y = 0; y < H; y++) {
    let w = 0, d = 0;
    for (let x = 0, i = y * W * 3; x < W; x++, i += 3) {
      const r = frame[i], g = frame[i + 1], b = frame[i + 2];
      if (r > 200 && g > 200 && b > 200) w++;
      else if (r < 120 && g < 120 && b < 120) d++;
    }
    white[y] = w / W;
    dark[y] = d / W;
  }
  return { white, dark };
}

// Element-wise median of equally long typed arrays (a note or a lit key in one frame cannot move it).
export function medianArrays(list) {
  const n = list[0].length;
  const out = new Float32Array(n);
  const tmp = new Float32Array(list.length);
  for (let i = 0; i < n; i++) {
    for (let k = 0; k < list.length; k++) tmp[k] = list[k][i];
    tmp.sort();
    out[i] = tmp[tmp.length >> 1];
  }
  return out;
}

// top: the first row (below the top third of the picture) where at least 20 % of the pixels are white,
// that is the first row of white key tops between the black keys. blackBottom: the last row of the
// black keys, found by walking down while at least 15 % of the pixels are dark (gaps of up to 8 rows,
// the gloss line near the bottom of a black key, are bridged).
export function findKeyboardRows(white, dark, H) {
  let top = -1;
  for (let y = Math.floor(H / 3); y < H; y++) if (white[y] >= 0.2) { top = y; break; }
  if (top < 0) throw new Error('no keyboard found: no row with at least 20 % white pixels');
  let y = top + 20;
  if (y >= H || dark[y] < 0.15) throw new Error(`no black keys found 20 rows below the keyboard top (row ${top})`);
  let last = y, gap = 0;
  for (; y < H; y++) {
    if (dark[y] >= 0.15) { last = y; gap = 0; } else if (++gap > 8) break;
  }
  return { top, blackBottom: last };
}

// ---------------------------------------------------------------------------------------------
// Keyboard geometry from one pixel row
// ---------------------------------------------------------------------------------------------

// Pixel-wise median of several rgb24 rows.
export function medianRow(rows) {
  const out = new Uint8Array(rows[0].length);
  const tmp = new Uint8Array(rows.length);
  for (let i = 0; i < out.length; i++) {
    for (let k = 0; k < rows.length; k++) tmp[k] = rows[k][i];
    tmp.sort();
    out[i] = tmp[tmp.length >> 1];
  }
  return out;
}

// The thin dark lines between white keys, on a row that crosses only white keys. Returns the x of the
// darkest pixel of each line (the leftmost one of a flat bottom). The outermost 3 pixel columns are
// ignored: the picture edge is dark in some videos and is not a key boundary.
export function findBoundaryLines(row, W, { maxBrightness = 110, radius = 3 } = {}) {
  const br = new Float32Array(W);
  for (let x = 0; x < W; x++) br[x] = (row[3 * x] + row[3 * x + 1] + row[3 * x + 2]) / 3;
  const out = [];
  for (let x = 3; x < W - 3; x++) {
    if (br[x] >= maxBrightness) continue;
    let min = true;
    for (let k = 1; k <= radius && min; k++) {
      if (x - k >= 0 && br[x - k] <= br[x]) min = false;
      if (x + k < W && br[x + k] < br[x]) min = false;
    }
    if (min) out.push(x);
  }
  return out;
}

// Line n is at x = a + keyWidth * n (n is any integer; the first line found is n = 0). The key to the
// right of line n spans a + keyWidth * n + 1 .. a + keyWidth * (n + 1) + 1: the line is drawn on the last
// pixel of the key to its left.
// Least-squares fit of the evenly spaced lines; a missed line (a gap of two key widths) is tolerated.
export function fitKeyGrid(allLines) {
  if (allLines.length < 8) throw new Error(`only ${allLines.length} key boundaries found; need at least 8`);
  const d = allLines.slice(1).map((v, i) => v - allLines[i]).sort((p, q) => p - q);
  let kw = d[d.length >> 1];
  // of two lines closer together than 0.6 key widths (a lit key's edge, a glitch) only the first is kept
  const lines = allLines.filter((p, i, arr) => i === 0 || p - arr[i - 1] >= 0.6 * kw);
  if (lines.length < 8) throw new Error(`only ${lines.length} key boundaries found; need at least 8`);
  let a = lines[0];
  let idx = [];
  for (let it = 0; it < 4; it++) {
    idx = lines.map((p) => Math.round((p - lines[0]) / kw));
    if (new Set(idx).size !== idx.length) throw new Error('two key boundaries fall on the same grid position');
    const n = lines.length;
    let sx = 0, sy = 0, sxx = 0, sxy = 0;
    lines.forEach((p, i) => { sx += idx[i]; sy += p; sxx += idx[i] * idx[i]; sxy += idx[i] * p; });
    kw = (n * sxy - sx * sy) / (n * sxx - sx * sx);
    a = (sy - kw * sx) / n;
  }
  let maxResidual = 0;
  lines.forEach((p, i) => { maxResidual = Math.max(maxResidual, Math.abs(p - (a + kw * idx[i]))); });
  if (maxResidual > 1.5) throw new Error(`key boundaries are not evenly spaced (worst miss ${maxResidual.toFixed(2)} px)`);
  return { keyWidth: kw, a, maxResidual };
}

// White keys whose centre is inside the picture: first and last line index n, count, left edge of the first.
export function visibleKeys(a, kw, W) {
  const first = Math.ceil((-1 - kw / 2 - a) / kw);
  const last = Math.ceil((W - 1 - kw / 2 - a) / kw) - 1;
  return { first, last, count: last - first + 1, firstKeyX: a + kw * first + 1 };
}

// The key boundary nearest x (as a line index n), or null if none is within half a key.
export function nearestKeyEdge(a, kw, x) {
  const n = Math.round((x - 1 - a) / kw);
  return Math.abs(a + kw * n + 1 - x) <= kw / 2 ? n : null;
}

const PREV_WHITE_STEP = { 0: 1, 2: 2, 4: 2, 5: 1, 7: 2, 9: 2, 11: 2 }; // semitones down to the white key below
// MIDI number of the leftmost white key when C4 (MIDI 60) is `index` white keys to its right.
export function lowestWhiteMidiFor(index) {
  let m = 60;
  for (let i = 0; i < index; i++) m -= PREV_WHITE_STEP[m % 12];
  return m;
}

// Runs of dark pixels (every channel below maxChannel) on an rgb24 row; gaps of up to `bridge` px are
// closed (the gloss line down a black key).
export function darkRuns(row, W, { maxChannel = 60, bridge = 6 } = {}) {
  const dark = (x) => row[3 * x] < maxChannel && row[3 * x + 1] < maxChannel && row[3 * x + 2] < maxChannel;
  const runs = [];
  let x = 0;
  while (x < W) {
    if (!dark(x)) { x++; continue; }
    let e = x;
    for (let y = x + 1; y < W && y <= e + bridge + 1; y++) if (dark(y)) e = y;
    runs.push({ a: x, e });
    x = e + 1;
  }
  return runs;
}

const WHITES_FROM_C = { 0: 0, 2: 1, 4: 2, 5: 3, 7: 4, 9: 5, 11: 6 };

// Black key centres (x), as pixels right of the left edge of the C key of the same octave, averaged per
// pitch class (1, 3, 6, 8, 10). Pitch classes that were not seen are missing from the result.
export function blackKeyOffsets(centres, a, kw, firstLine, lowestWhiteMidi) {
  const sums = {};
  for (const c of centres) {
    const n = Math.round((c - a) / kw); // the black key sits on the boundary left of white key n
    if (Math.abs(c - (a + kw * n)) > 0.35 * kw) continue;
    const i = n - 1 - firstLine; // index of the white key to its left
    if (i < 0) continue;
    const mLeft = whiteMidiAt(i, { lowestWhiteMidi });
    const pc = (mLeft % 12) + 1;
    if (![1, 3, 6, 8, 10].includes(pc)) continue;
    const cLeft = a + kw * (n - 1 - WHITES_FROM_C[mLeft % 12]) + 1;
    (sums[pc] ||= []).push(c - cLeft);
  }
  const out = {};
  for (const pc of Object.keys(sums)) out[pc] = Math.round((sums[pc].reduce((p, q) => p + q, 0) / sums[pc].length) * 10) / 10;
  return out;
}

// ---------------------------------------------------------------------------------------------
// Note colours: wide flat runs of colour in the area where notes fall
// ---------------------------------------------------------------------------------------------

export function rgbToHue([r, g, b]) {
  const mx = Math.max(r, g, b), mn = Math.min(r, g, b);
  if (mx === mn) return 0;
  let h;
  if (mx === r) h = ((g - b) / (mx - mn) + 6) % 6;
  else if (mx === g) h = (b - r) / (mx - mn) + 2;
  else h = (r - g) / (mx - mn) + 4;
  return Math.round(h * 60) % 360;
}

const hueGap = (p, q) => Math.min(Math.abs(p - q), 360 - Math.abs(p - q));
const dist3 = (p, q) => Math.hypot(p[0] - q[0], p[1] - q[1], p[2] - q[2]);

export function hueName(h) {
  if (h < 12 || h >= 345) return 'red';
  if (h < 35) return 'orange';
  if (h < 65) return 'yellow';
  if (h < 160) return 'green';
  if (h < 185) return 'teal';
  if (h < 255) return 'blue';
  if (h < 300) return 'purple';
  return 'pink';
}

// A note is a block of one flat colour. Letters, outlines, anti-aliased edges and the hit glow are
// narrow or not flat, so only horizontal runs of nearly one colour that are between minWidth and
// maxWidth pixels wide and clearly coloured are collected (title cards are far wider than a key).
export class RunStats {
  constructor({ minWidth, maxWidth, tol = 12, minChroma = 40 }) {
    this.minWidth = minWidth;
    this.maxWidth = maxWidth;
    this.tol = tol;
    this.minChroma = minChroma;
    this.bins = new Map();
  }

  // row: rgb24 bytes of one pixel row, W pixels
  addRow(row, W) {
    const { tol } = this;
    let x = 0;
    while (x < W) {
      const i = 3 * x;
      const r0 = row[i], g0 = row[i + 1], b0 = row[i + 2];
      let e = x;
      while (e + 1 < W) {
        const j = 3 * (e + 1);
        if (Math.abs(row[j] - r0) > tol || Math.abs(row[j + 1] - g0) > tol || Math.abs(row[j + 2] - b0) > tol) break;
        e++;
      }
      const w = e - x + 1;
      if (w >= this.minWidth && w <= this.maxWidth) {
        const m = 3 * ((x + e) >> 1);
        const r = row[m], g = row[m + 1], b = row[m + 2];
        if (Math.max(r, g, b) - Math.min(r, g, b) >= this.minChroma) this.add(r, g, b, (x + e) / 2, w);
      }
      x = e + 1;
    }
  }

  add(r, g, b, x, w) {
    const k = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4);
    let o = this.bins.get(k);
    if (!o) { o = { n: 0, sr: 0, sg: 0, sb: 0, sx: 0, widths: new Map() }; this.bins.set(k, o); }
    o.n += w; o.sr += r * w; o.sg += g * w; o.sb += b * w; o.sx += x * w;
    o.widths.set(w, (o.widths.get(w) || 0) + 1);
  }

  // The bins as { n, rgb, x, widths } sorted by pixel count, biggest first.
  list() {
    return [...this.bins.values()]
      .map((o) => ({ n: o.n, rgb: [o.sr / o.n, o.sg / o.n, o.sb / o.n], x: o.sx / o.n, widths: o.widths, sr: o.sr, sg: o.sg, sb: o.sb, sx: o.sx }))
      .sort((p, q) => q.n - p.n);
  }
}

function mergeBins(bins) {
  const t = { n: 0, sr: 0, sg: 0, sb: 0, sx: 0, widths: new Map() };
  for (const b of bins) {
    t.n += b.n; t.sr += b.sr; t.sg += b.sg; t.sb += b.sb; t.sx += b.sx;
    for (const [w, c] of b.widths) t.widths.set(w, (t.widths.get(w) || 0) + c);
  }
  const mode = [...t.widths.entries()].sort((p, q) => q[1] - p[1] || q[0] - p[0])[0];
  return { n: t.n, rgb: [t.sr / t.n, t.sg / t.n, t.sb / t.n].map(Math.round), x: t.sx / t.n, width: mode ? mode[0] : 0 };
}

// The two hands: the two biggest colour families (hues at least 45 degrees apart). Inside a family the
// biggest shade is the white-key colour; a clearly darker shade (at most 0.8 as bright, narrower, and at
// least `minBlackShare` as many pixels) is the black-key colour. The left hand is the family whose
// notes sit further left (lower) on the keyboard on average.
export function pickHands(stats, { minBlackShare = 0.02 } = {}) {
  const bins = stats.list();
  if (!bins.length) throw new Error('no coloured notes found in the sampled frames');
  const hue = (b) => rgbToHue(b.rgb);
  const seeds = [bins[0]];
  const other = bins.find((b) => hueGap(hue(b), hue(bins[0])) >= 45);
  if (!other) throw new Error('only one note colour family found; need two hands');
  seeds.push(other);
  const hands = seeds.map((seed) => {
    const fam = bins.filter((b) => hueGap(hue(b), hue(seed)) <= 25);
    const white = mergeBins(fam.filter((b) => dist3(b.rgb, seed.rgb) <= 28));
    const vWhite = Math.max(...white.rgb);
    const dark = fam.filter((b) => Math.max(...b.rgb) <= 0.8 * vWhite && Math.max(...b.rgb) >= 0.35 * vWhite);
    let black = null;
    if (dark.length) {
      const darkSeed = dark[0];
      const cand = mergeBins(dark.filter((b) => dist3(b.rgb, darkSeed.rgb) <= 28));
      if (cand.n >= minBlackShare * white.n && cand.width > 0 && cand.width <= 0.8 * white.width) black = cand;
    }
    return { white, black, hue: hue(white), x: (white.x * white.n + (black ? black.x * black.n : 0)) / (white.n + (black ? black.n : 0)) };
  });
  hands.sort((p, q) => p.x - q.x);
  return { left: hands[0], right: hands[1] };
}

// ---------------------------------------------------------------------------------------------
// Fall speed
// ---------------------------------------------------------------------------------------------

// Vertical shift in px between two grey frames W x H (b is a later than a), searched from minShift to
// maxShift; the best whole-pixel shift is refined with a parabola through its neighbours. Returns
// { shift, ratio } where ratio is the best mean difference over the median mean difference (small =
// a clear match). `x0` skips the left edge of the picture, where static text sits.
export function measureShift(a, b, W, H, minShift, maxShift, { colStep = 2, x0 = 0 } = {}) {
  const sad = [];
  for (let s = minShift; s <= maxShift; s++) {
    let sum = 0, cnt = 0;
    for (let y = s; y < H; y++) {
      const ro = y * W, ra = (y - s) * W;
      for (let x = x0; x < W; x += colStep) { sum += Math.abs(b[ro + x] - a[ra + x]); cnt++; }
    }
    sad.push(cnt ? sum / cnt : Infinity);
  }
  let best = 0;
  sad.forEach((v, i) => { if (v < sad[best]) best = i; });
  let frac = 0;
  if (best > 0 && best < sad.length - 1) {
    const l = sad[best - 1], c = sad[best], r = sad[best + 1];
    const den = l - 2 * c + r;
    if (den > 0) frac = (l - r) / (2 * den);
  }
  const sorted = [...sad].sort((p, q) => p - q);
  return { shift: minShift + best + frac, ratio: sad[best] / (sorted[sorted.length >> 1] || 1) };
}

// ---------------------------------------------------------------------------------------------
// Layout assembly and comparison with the default
// ---------------------------------------------------------------------------------------------

const isPlain = (v) => v && typeof v === 'object' && !Array.isArray(v);

// The parts of `measured` that differ from `base`. Colours (3 numbers under `colours`) count as the same
// within colourTol in rgb distance (the importer matches colours within 70, so a few units do not
// matter); black key offsets within offsetTol px (the edge pixels of a black key are not sharp).
export function diffLayout(measured, base, { colourTol = 20, offsetTol = 1 } = {}, path = []) {
  const out = {};
  for (const [k, v] of Object.entries(measured)) {
    const b = base[k];
    const here = [...path, k];
    if (isPlain(v)) {
      const sub = diffLayout(v, isPlain(b) ? b : {}, { colourTol, offsetTol }, here);
      if (Object.keys(sub).length) out[k] = sub;
    } else if (Array.isArray(v)) {
      const same = Array.isArray(b) && b.length === v.length && (here.includes('colours') ? dist3(v, b) <= colourTol : v.every((x, i) => x === b[i]));
      if (!same) out[k] = v;
    } else {
      const tol = here.includes('blackOffsets') ? offsetTol : 0;
      if (typeof b !== 'number' || Math.abs(v - b) > tol) out[k] = v;
    }
  }
  return out;
}

// Layout file text: 2-space indent, arrays of numbers on one line, newline at the end.
export function formatLayout(obj) {
  return JSON.stringify(obj, null, 2).replace(/\[\s+([-\d.,\s]+?)\s+\]/g, (_, inner) => '[' + inner.replace(/\s+/g, ' ') + ']') + '\n';
}

const round = (v, d) => Math.round(v * 10 ** d) / 10 ** d;

// Sample rows from the keyboard position (and, when it is known, the fall speed). The notes row is kept
// far enough above the keys that a note needs between 20 and 50 frames to reach them, which keeps the
// notes-row -> key-lit delay inside the importer's search range.
export function sampleRows(kbTop, H, speed = null) {
  let above = NOTES_ABOVE_KEYS;
  let delayAdjusted = false;
  if (speed) {
    const lo = Math.round(speed * 20), hi = Math.round(speed * 50);
    const clamped = Math.min(Math.max(above, lo), hi);
    if (clamped !== above) { above = clamped; delayAdjusted = true; }
  }
  const notes = kbTop - above;
  return { notes, blackKeys: kbTop + BLACK_ROW_BELOW_KEYS, whiteKeys: H - WHITE_ROW_ABOVE_BOTTOM, stripTop: notes - STRIP_HALF, delayAdjusted };
}

// ---------------------------------------------------------------------------------------------
// ffmpeg
// ---------------------------------------------------------------------------------------------

function runCollect(cmd, args) {
  return new Promise((res, rej) => {
    const child = spawn(cmd, args, { stdio: ['ignore', 'pipe', 'pipe'] });
    const out = [];
    let err = '';
    child.stdout.on('data', (d) => out.push(d));
    child.stderr.on('data', (d) => { if (err.length < 4000) err += d; });
    child.on('error', rej);
    child.on('close', (code) => (code === 0 ? res(Buffer.concat(out)) : rej(new Error(`${cmd} exited with ${code}: ${err.trim()}`))));
  });
}

async function probeDuration(video) {
  const out = await runCollect('ffprobe', ['-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', 'file:' + video]);
  const d = Number(out.toString().trim());
  if (!(d > 0)) throw new Error('could not read the video duration from ffprobe');
  return d;
}

// `count` consecutive frames from time t, cropped to the top `cropH` rows, as one Buffer per frame.
async function grabFrames(video, t, count, W, cropH, fmt, bytesPerPixel) {
  const args = ['-hide_banner', '-nostdin', '-v', 'error', '-ss', String(t), '-i', 'file:' + video, '-frames:v', String(count),
    '-vf', `crop=${W}:${cropH}:0:0,format=${fmt}`, '-f', 'rawvideo', '-pix_fmt', fmt, 'pipe:1'];
  const buf = await runCollect('ffmpeg', args);
  const size = W * cropH * bytesPerPixel;
  const frames = [];
  for (let o = 0; o + size <= buf.length; o += size) frames.push(buf.subarray(o, o + size));
  return frames;
}

// One streaming pass over the whole video at `fpsExpr` frames per second, cropped to the top cropH rows.
function streamFrames(video, fpsExpr, W, cropH, onFrame) {
  const size = W * cropH * 3;
  const child = spawn('ffmpeg', ['-hide_banner', '-nostdin', '-v', 'error', '-i', 'file:' + video, '-vf', `fps=${fpsExpr},crop=${W}:${cropH}:0:0,format=rgb24`, '-f', 'rawvideo', 'pipe:1'],
    { stdio: ['ignore', 'pipe', 'pipe'] });
  let err = '';
  child.stderr.on('data', (d) => { if (err.length < 4000) err += d; });
  const closed = new Promise((res, rej) => {
    child.on('error', rej);
    child.on('close', (code) => (code === 0 ? res() : rej(new Error(`ffmpeg exited with ${code}: ${err.trim()}`))));
  });
  const frame = Buffer.allocUnsafe(size);
  let fill = 0, n = 0;
  return (async () => {
    for await (const chunk of child.stdout) {
      let off = 0;
      while (off < chunk.length) {
        const take = Math.min(size - fill, chunk.length - off);
        chunk.copy(frame, fill, off, off + take);
        fill += take; off += take;
        if (fill === size) { onFrame(frame); fill = 0; n++; }
      }
    }
    await closed;
    return n;
  })();
}

// ---------------------------------------------------------------------------------------------
// CLI
// ---------------------------------------------------------------------------------------------
export const USAGE = `usage: node tools/measure-layout.mjs --video <path> --c4-near-x <px> --out <layout.json>
  --c4-near-x  x of the left edge of the white key labelled C4 (read it off a still; the nearest key boundary is used)
  writes <layout.json> with only the values that differ from the importer's default layout`;

const OPTIONS = ['video', 'c4-near-x', 'out'];

export function parseArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (!a.startsWith('--') || !OPTIONS.includes(a.slice(2))) return { error: `unknown argument: ${a}` };
    const v = argv[i + 1];
    if (v === undefined) return { error: `missing value for ${a}` };
    args[a.slice(2)] = v;
    i++;
  }
  for (const k of OPTIONS) if (args[k] === undefined) return { error: `missing --${k}` };
  const x = Number(args['c4-near-x']);
  if (!Number.isFinite(x)) return { error: `--c4-near-x must be a number, got ${args['c4-near-x']}` };
  return { args: { video: args.video, c4NearX: x, out: args.out } };
}

const rgbText = (c) => `rgb(${c.join(',')})`;

async function measure(video, c4NearX) {
  const info = await probeVideo(video);
  const { width: W, height: H } = info;
  const duration = await probeDuration(video);
  const lines = [];
  const say = (label, text) => lines.push(label.padEnd(14) + text);
  say('video', `${W}x${H}, ${info.fps} fps, ${duration.toFixed(1)} s`);

  // 1. full frames at nine points through the video: the keyboard does not change, notes and lit keys do
  const times = [1, 2, 3, 4, 5, 6, 7, 8, 9].map((k) => (duration * k) / 10);
  const frames = [];
  for (const t of times) frames.push(...(await grabFrames(video, t, 1, W, H, 'rgb24', 3)));
  if (frames.length < 5) throw new Error(`only ${frames.length} frames could be read`);
  const shares = frames.map((f) => rowShares(f, W, H));
  const white = medianArrays(shares.map((s) => s.white));
  const dark = medianArrays(shares.map((s) => s.dark));
  const { top, blackBottom } = findKeyboardRows(white, dark, H);
  say('keyboard', `white keys start at row ${top}, black keys end at row ${blackBottom}`);

  const rowAt = (y) => medianRow(frames.map((f) => f.subarray(y * W * 3, (y + 1) * W * 3)));
  const whiteRowY = Math.min(blackBottom + 20, H - 1);
  const lineXs = findBoundaryLines(rowAt(whiteRowY), W);
  const grid = fitKeyGrid(lineXs);
  const kw = round(grid.keyWidth, 2);
  const vis = visibleKeys(grid.a, kw, W);
  const firstKeyX = round(vis.firstKeyX, 2);
  say('white keys', `${vis.count} keys, ${kw} px wide, the first starts at x=${firstKeyX} (${lineXs.length} boundaries seen, worst fit error ${grid.maxResidual.toFixed(2)} px)`);

  const nC4 = nearestKeyEdge(grid.a, kw, c4NearX);
  if (nC4 === null) throw new Error(`no key boundary within half a key of --c4-near-x ${c4NearX}`);
  const c4Index = nC4 - vis.first;
  if (c4Index < 0 || c4Index >= vis.count) throw new Error(`the key at --c4-near-x ${c4NearX} is not one of the ${vis.count} visible white keys`);
  const lowestWhiteMidi = lowestWhiteMidiFor(c4Index);
  say('C4', `left edge at x=${round(grid.a + kw * nC4 + 1, 1)} (you gave ${c4NearX}), key number ${c4Index + 1} from the left; so the leftmost key is ${noteName(lowestWhiteMidi)} (MIDI ${lowestWhiteMidi})`);

  // 2. black key centres on a row through the black keys
  const blackRowY = top + BLACK_ROW_BELOW_KEYS;
  const bodies = darkRuns(rowAt(blackRowY), W).filter((r) => r.e - r.a + 1 >= 0.45 * kw && r.e - r.a + 1 <= 0.85 * kw);
  const offsets = blackKeyOffsets(bodies.map((r) => (r.a + r.e) / 2), grid.a, kw, vis.first, lowestWhiteMidi);
  const bodyWidth = bodies.length ? bodies.map((r) => r.e - r.a + 1).sort((p, q) => p - q)[bodies.length >> 1] : null;
  const blackOffsets = {};
  for (const pc of [1, 3, 6, 8, 10]) {
    if (offsets[pc] !== undefined) blackOffsets[pc] = offsets[pc];
    else blackOffsets[pc] = round((DEFAULT_LAYOUT.blackOffsets[pc] * kw) / DEFAULT_LAYOUT.keyWidth, 1);
  }
  const missingPc = [1, 3, 6, 8, 10].filter((pc) => offsets[pc] === undefined);
  say('black keys', `${bodies.length} seen, ${bodyWidth} px wide; centres ${Object.values(blackOffsets).join(' / ')} px right of each C key (C#, D#, F#, G#, A#)` +
    (missingPc.length ? `; pitch classes ${missingPc.join(',')} not seen, scaled from the default` : ''));

  // 3. background: the commonest exact colour in the notes area of the sample frames
  const areaH = top - GLOW_ABOVE_KEYS;
  if (areaH < 100) throw new Error(`the notes area above the keyboard is only ${areaH} rows tall`);
  const counts = new Map();
  for (const f of frames) {
    for (let y = 0; y < areaH; y += 4) for (let x = 0; x < W; x += 4) {
      const i = (y * W + x) * 3;
      const k = (f[i] << 16) | (f[i + 1] << 8) | f[i + 2];
      counts.set(k, (counts.get(k) || 0) + 1);
    }
  }
  const bgKey = [...counts.entries()].sort((p, q) => q[1] - p[1])[0][0];
  const background = [(bgKey >> 16) & 255, (bgKey >> 8) & 255, bgKey & 255];
  say('background', rgbText(background));

  // 4. hand colours and note widths: one pass over the whole video, one frame every 2 s
  const stats = new RunStats({ minWidth: Math.round(0.4 * kw), maxWidth: Math.round(kw) });
  const nSampled = await streamFrames(video, '1/2', W, areaH, (f) => {
    for (let y = 0; y < areaH; y += 2) stats.addRow(f.subarray(y * W * 3, (y + 1) * W * 3), W);
  });
  const hands = pickHands(stats);
  const whiteNoteWidth = hands.left.white.width === hands.right.white.width ? hands.left.white.width
    : Math.max(hands.left.white.width, hands.right.white.width);
  say('note width', `${whiteNoteWidth} px over a white key (from ${nSampled} frames sampled)`);
  const scaleBlack = Math.round((DEFAULT_LAYOUT.blackNoteWidth * kw) / DEFAULT_LAYOUT.keyWidth);
  const seenBlack = [hands.left.black, hands.right.black].filter(Boolean);
  // a black-key note's flat colour is two pixels narrower than the window the importer uses for it
  const blackNoteWidth = seenBlack.length ? Math.max(...seenBlack.map((b) => b.width)) + 2 : scaleBlack;
  const shade = (white) => white.map((v) => Math.round(v * 0.6));
  const colours = {};
  for (const [name, h] of [['R', hands.right], ['L', hands.left]]) {
    colours[name] = { white: h.white.rgb, black: h.black ? h.black.rgb : shade(h.white.rgb) };
    say(name === 'R' ? 'right hand' : 'left hand', `${hueName(h.hue)} ${rgbText(h.white.rgb)} on white keys; ` +
      (h.black ? `${rgbText(h.black.rgb)} on black keys` : `no black-key note seen, so the black-key shade is derived (0.6 x the white-key colour) ${rgbText(colours[name].black)}`));
  }
  say('black note', seenBlack.length ? `${blackNoteWidth} px wide (seen)` : `${blackNoteWidth} px wide (no black-key note seen; scaled from the key width)`);

  // 5. fall speed: shift of the picture between each two consecutive frames, at several points of the
  // video. Some videos repeat a frame now and then (the picture does not move for one step), so pairs
  // that match no shift well are dropped and the median of the rest is taken.
  const speeds = [];
  for (const k of [2, 3, 4, 5, 6, 7, 8]) {
    const g = await grabFrames(video, (duration * k) / 10, 7, W, areaH, 'gray', 1);
    for (let i = 0; i + 1 < g.length; i++) {
      let moving = 0;
      for (let p = 0; p < g[i].length; p += 7) if (Math.abs(g[i][p] - g[i + 1][p]) > 40) moving++;
      if (moving < 300) continue; // nothing moved (a repeated frame) or too few notes in view
      const r = measureShift(g[i], g[i + 1], W, areaH, 2, 16, { x0: Math.round(0.1 * W) });
      if (r.ratio < 0.5) speeds.push(r.shift);
    }
  }
  speeds.sort((p, q) => p - q);
  const speed = speeds.length ? round(speeds[speeds.length >> 1], 2) : null;

  const rows = sampleRows(top, H, speed);
  const dist = top - rows.notes;
  say('fall speed', speed ? `${speed} px per frame (${round(speed * info.fps, 0)} px per second, median of ${speeds.length} frame pairs); a note takes about ${Math.round(dist / speed)} frames from the notes row to the keys` : 'not measured (too few notes in the sampled frames)');
  say('sample rows', `notes ${rows.notes}, black keys ${rows.blackKeys}, white keys ${rows.whiteKeys}; bar-line strip rows ${rows.stripTop}..${rows.stripTop + DEFAULT_LAYOUT.barStrip.height}` +
    (rows.delayAdjusted ? ' (notes row moved to keep the delay in the importer search range)' : ''));
  if (rows.blackKeys > blackBottom - 20) throw new Error(`the black-key row ${rows.blackKeys} is too close to the bottom of the black keys (${blackBottom})`);
  if (rows.whiteKeys < blackBottom + 15) throw new Error(`the white-key row ${rows.whiteKeys} is not below the black keys (${blackBottom})`);

  const layout = {
    width: W, height: H,
    keyWidth: kw, firstKeyX, lowestWhiteMidi, whiteKeyCount: vis.count,
    whiteNoteWidth, blackNoteWidth, blackOffsets,
    rows: { notes: rows.notes, blackKeys: rows.blackKeys, whiteKeys: rows.whiteKeys },
    barStrip: { top: rows.stripTop },
    background, colours,
  };
  return { layout, lines, info };
}

async function main(argv) {
  const parsed = parseArgs(argv);
  if (parsed.error) {
    console.error(parsed.error + '\n' + USAGE);
    return 1;
  }
  const { args } = parsed;
  const { layout, lines } = await measure(resolve(args.video), args.c4NearX);
  const diff = diffLayout(layout, DEFAULT_LAYOUT);
  const out = resolve(args.out);
  mkdirSync(dirname(out), { recursive: true });
  writeFileSync(out, formatLayout(diff));
  lines.push('wrote'.padEnd(14) + `${args.out} with ${Object.keys(diff).length} of ${Object.keys(layout).length} measured settings that differ from the default: ${Object.keys(diff).join(', ') || '(none)'}`);
  console.log(lines.join('\n'));
  return 0;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  main(process.argv.slice(2)).then(
    (code) => process.exit(code),
    (err) => { console.error(err.message || err); process.exit(2); },
  );
}
