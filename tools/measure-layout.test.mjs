// Unit tests for the layout measurer. Small synthetic pixel rows only: no video, no ffmpeg.
// run: node --test tools/
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { DEFAULT_LAYOUT } from './import-song.mjs';
import {
  RunStats, blackKeyOffsets, darkRuns, diffLayout, findBoundaryLines, findKeyboardRows, fitKeyGrid, formatLayout, hueName,
  lowestWhiteMidiFor, measureShift, medianArrays, medianRow, nearestKeyEdge, parseArgs, pickHands, rgbToHue, rowShares,
  sampleRows, visibleKeys,
} from './measure-layout.mjs';

const SCRIPT = fileURLToPath(new URL('./measure-layout.mjs', import.meta.url));

// ---- helpers ----------------------------------------------------------------------------------

function rgbRow(W, fill = [26, 26, 26]) {
  const row = new Uint8Array(W * 3);
  for (let x = 0; x < W; x++) row.set(fill, x * 3);
  return row;
}
function paint(row, x0, x1, rgb) {
  for (let x = x0; x <= x1; x++) row.set(rgb, x * 3);
}
// white keys (255) with a 5 px dark line (200, 100, 4, 100, 200 brightness) centred on each given x
function keyRow(W, lineXs) {
  const row = rgbRow(W, [255, 255, 255]);
  for (const x of lineXs) {
    [[-2, 200], [-1, 100], [0, 4], [1, 100], [2, 200]].forEach(([d, v]) => { if (x + d >= 0 && x + d < W) row.set([v, v, v], (x + d) * 3); });
  }
  return row;
}

// ---- keyboard rows ----------------------------------------------------------------------------

test('row shares: white and dark pixels per row', () => {
  const W = 10, H = 2;
  const f = new Uint8Array(W * H * 3);
  f.fill(26); // row 0 and 1 dark
  for (let x = 0; x < 6; x++) f.set([255, 255, 255], (W + x) * 3); // row 1: 6 white
  const s = rowShares(f, W, H);
  assert.ok(Math.abs(s.white[0]) < 1e-6 && Math.abs(s.white[1] - 0.6) < 1e-6);
  assert.ok(Math.abs(s.dark[0] - 1) < 1e-6 && Math.abs(s.dark[1] - 0.4) < 1e-6);
});

test('median of arrays: one frame with a glow cannot move it', () => {
  const m = medianArrays([Float32Array.from([0, 0.5, 1]), Float32Array.from([0, 0.5, 0]), Float32Array.from([0.4, 0.5, 0])]);
  assert.deepEqual([...m], [0, 0.5, 0]);
  assert.deepEqual([...medianRow([Uint8Array.from([1, 2]), Uint8Array.from([9, 2]), Uint8Array.from([3, 2])])], [3, 2]);
});

test('keyboard rows: top = first row with 20 % white, black keys end after the dark rows (a gloss gap is bridged)', () => {
  const H = 100;
  const white = new Float32Array(H), dark = new Float32Array(H);
  dark.fill(1, 0, 40); // notes area: all background
  white.fill(0.5, 40, H); // keyboard from row 40
  dark.fill(0.4, 40, 70); // black keys rows 40..69 ...
  dark.fill(0, 62, 64); // ... with a 2-row gloss gap
  dark.fill(0.02, 70, H); // white keys only: boundary lines
  white[10] = 0.06; // a label in the notes area is no keyboard
  assert.deepEqual(findKeyboardRows(white, dark, H), { top: 40, blackBottom: 69 });
  assert.throws(() => findKeyboardRows(new Float32Array(H), dark, H), /no keyboard/);
});

// ---- key grid ---------------------------------------------------------------------------------

test('boundary lines: darkest pixel of each line; the picture edge and a lit key are not key boundaries', () => {
  const W = 400;
  const row = keyRow(W, [59, 119, 179, 239, 299, 359]);
  row.set([0, 0, 0], 0); // dark first pixel column
  row.set([0, 0, 0], (W - 1) * 3);
  assert.deepEqual(findBoundaryLines(row, W), [59, 119, 179, 239, 299, 359]);
  assert.deepEqual(findBoundaryLines(rgbRow(W, [255, 255, 255]), W), []);
});

test('key grid: integer key width, and a non-integer one (26 keys over 1920 px = 73.846 px each)', () => {
  const g60 = fitKeyGrid([59, 119, 179, 239, 299, 359, 419, 479, 539]);
  assert.equal(g60.keyWidth, 60);
  assert.equal(g60.a, 59);
  const lines = [];
  for (let n = 1; n < 26; n++) lines.push(Math.round(73.846 * n - 1.85));
  const g = fitKeyGrid(lines);
  assert.ok(Math.abs(g.keyWidth - 73.846) < 0.02, `key width ${g.keyWidth}`);
  assert.ok(g.maxResidual <= 0.6);
  const v = visibleKeys(g.a, Math.round(g.keyWidth * 100) / 100, 1920);
  assert.equal(v.count, 26);
  assert.ok(Math.abs(v.firstKeyX - -0.85) < 0.1, `first key x ${v.firstKeyX}`);
});

test('key grid: a missed line and a stray line next to a real one are tolerated; uneven lines are an error', () => {
  const lines = [59, 119, 179, 299, 359, 419, 479, 539, 599]; // 239 missing
  assert.equal(fitKeyGrid(lines).keyWidth, 60);
  const stray = [59, 119, 179, 239, 244, 299, 359, 419, 479, 539];
  assert.equal(fitKeyGrid(stray).keyWidth, 60);
  assert.throws(() => fitKeyGrid([59, 119, 179, 249, 299, 359, 419, 479, 539]), /not evenly spaced/); // one line 10 px off its place
  assert.throws(() => fitKeyGrid([10, 70, 130]), /at least 8/);
});

test('visible keys: the keyboard of the default layout (32 keys of 60 px from x=0) measures back to itself', () => {
  const lines = [];
  for (let n = 1; n < 32; n++) lines.push(60 * n - 1);
  const g = fitKeyGrid(lines);
  const v = visibleKeys(g.a, g.keyWidth, 1920);
  assert.deepEqual([v.count, v.firstKeyX], [32, 0]);
});

test('C4: the nearest key boundary, and the lowest white key counted down from it', () => {
  assert.equal(nearestKeyEdge(59, 60, 780), 12); // line n is at 59 + 60n and key n starts one pixel after it: 60 + 60n = 780 -> n 12
  assert.equal(nearestKeyEdge(59, 60, 781), 12);
  assert.equal(nearestKeyEdge(59, 60, 760), 12); // 20 px off is still nearest to the boundary at 780
  assert.equal(nearestKeyEdge(59, 60, 745), 11); // 25 px from the boundary at 720, 35 from 780
  assert.equal(lowestWhiteMidiFor(0), 60);
  assert.equal(lowestWhiteMidiFor(7), 48); // C3
  assert.equal(lowestWhiteMidiFor(12), 40); // E2: the keyboard that has 12 white keys left of C4
  assert.equal(lowestWhiteMidiFor(13), 38); // D2
});

// ---- black keys -------------------------------------------------------------------------------

test('dark runs: the gloss line down a black key does not split it', () => {
  const W = 120;
  const row = rgbRow(W, [255, 255, 255]);
  paint(row, 20, 56, [2, 2, 2]);
  paint(row, 40, 41, [55, 55, 55]); // gloss, still under the limit
  paint(row, 80, 83, [0, 0, 0]);
  assert.deepEqual(darkRuns(row, W), [{ a: 20, e: 56 }, { a: 80, e: 83 }]);
  const gap = rgbRow(W, [255, 255, 255]);
  paint(gap, 10, 20, [0, 0, 0]);
  paint(gap, 24, 40, [0, 0, 0]); // 3 px light gap: bridged
  paint(gap, 60, 70, [0, 0, 0]);
  paint(gap, 90, 100, [0, 0, 0]); // 19 px gap: separate
  assert.deepEqual(darkRuns(gap, W).map((r) => [r.a, r.e]), [[10, 40], [60, 70], [90, 100]]);
});

test('black key offsets: pixels right of the C key of the same octave, per pitch class', () => {
  // key grid of the default layout: line n at 60n - 1, first key D2 (38)
  const a = 59, kw = 60, first = -1, lowest = 38;
  // black key centres seen on the video's row: D#2 64, F#2 169.5, C#3 413.5 (C3 is at 360)
  const o = blackKeyOffsets([64, 169.5, 413.5, 484.5], a, kw, first, lowest);
  assert.deepEqual(o, { 1: 53.5, 3: 124.3 /* mean of 124 and 124.5 */, 6: 229.5 });
  // a run in the middle of a white key is no black key
  assert.deepEqual(blackKeyOffsets([30], a, kw, first, lowest), {});
});

// ---- colours ----------------------------------------------------------------------------------

test('hue and colour names', () => {
  assert.equal(rgbToHue([182, 248, 0]), 76);
  assert.equal(hueName(rgbToHue([182, 248, 0])), 'green');
  assert.equal(hueName(rgbToHue([215, 128, 255])), 'purple');
  assert.equal(hueName(rgbToHue([255, 150, 109])), 'orange');
  assert.equal(hueName(rgbToHue([66, 184, 212])), 'blue');
  assert.equal(hueName(rgbToHue([255, 213, 17])), 'yellow');
});

function notesRow(W) {
  const row = rgbRow(W);
  paint(row, 300, 355, [215, 128, 255]); // left hand, white-key note, 56 px
  paint(row, 900, 955, [182, 248, 0]); // right hand, 56 px
  paint(row, 560, 563, [215, 128, 255]); // a thin outline: 4 px, no note
  return row;
}

test('hands: two colour families, left hand = further left; widths from the flat runs; title bars and outlines ignored', () => {
  const W = 1920;
  const stats = new RunStats({ minWidth: 24, maxWidth: 60 });
  for (let i = 0; i < 50; i++) stats.addRow(notesRow(W), W);
  stats.addRow(rgbRow(W, [0, 134, 187]), W); // a full-width title bar
  const h = pickHands(stats);
  assert.equal(hueName(h.left.hue), 'purple');
  assert.equal(hueName(h.right.hue), 'green');
  assert.deepEqual(h.left.white.rgb, [215, 128, 255]);
  assert.equal(h.left.white.width, 56);
  assert.equal(h.right.white.width, 56);
  assert.equal(h.left.black, null);
  assert.equal(h.right.black, null);
});

test('hands: a darker shade of the same hue, narrower, in numbers worth counting, is the black-key colour; a few dark pixels are not', () => {
  const W = 1920;
  const stats = new RunStats({ minWidth: 24, maxWidth: 60 });
  for (let i = 0; i < 60; i++) {
    const row = notesRow(W);
    if (i < 20) paint(row, 1200, 1233, [89, 152, 2]); // right-hand black-key note, 34 px
    if (i < 20) paint(row, 1500, 1533, [129, 94, 154]); // left-hand black-key note (further right here, still joins the purple family)
    if (i < 1) paint(row, 1700, 1741, [54, 0, 0]); // dark red speck: not a hue family member
    stats.addRow(row, W);
  }
  const h = pickHands(stats);
  assert.deepEqual(h.right.black.rgb, [89, 152, 2]);
  assert.equal(h.right.black.width, 34);
  assert.deepEqual(h.left.black.rgb, [129, 94, 154]);
  assert.throws(() => pickHands(new RunStats({ minWidth: 24, maxWidth: 60 })), /no coloured notes/);
  const one = new RunStats({ minWidth: 24, maxWidth: 60 });
  const r = rgbRow(W); paint(r, 300, 355, [215, 128, 255]);
  one.addRow(r, W);
  assert.throws(() => pickHands(one), /only one note colour/);
});

// ---- fall speed -------------------------------------------------------------------------------

test('fall speed: the vertical shift between two frames, to a fraction of a pixel', () => {
  const W = 40, H = 120;
  let seed = 7;
  const rnd = () => { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return seed % 256; };
  const prof = Array.from({ length: H + 20 }, () => Array.from({ length: W }, () => rnd()));
  const a = new Uint8Array(W * H), b = new Uint8Array(W * H);
  for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) { a[y * W + x] = prof[y + 10][x]; b[y * W + x] = prof[y + 10 - 5][x]; } // b = a moved down 5 px
  const r = measureShift(a, b, W, H, 2, 16, { colStep: 1 });
  assert.ok(Math.abs(r.shift - 5) < 0.01, `shift ${r.shift}`);
  assert.ok(r.ratio < 0.05);
  const same = measureShift(a, a, W, H, 2, 16, { colStep: 1 });
  assert.ok(same.ratio > 0.5); // nothing moved: no clear match for any shift
});

// ---- layout assembly --------------------------------------------------------------------------

test('sample rows: relative to the keyboard top; moved when the fall speed would leave the importer delay search range', () => {
  assert.deepEqual(sampleRows(752, 1080), { notes: 600, blackKeys: 800, whiteKeys: 1060, stripTop: 480, delayAdjusted: false });
  assert.equal(sampleRows(752, 1080, 4.6).notes, 600); // 33 frames: fine
  const fast = sampleRows(752, 1080, 20); // 152 px would take 7.6 frames: too short
  assert.equal(fast.notes, 752 - 400);
  assert.equal(fast.delayAdjusted, true);
  assert.equal(sampleRows(752, 1080, 1).notes, 752 - 50); // 152 px would take 150 frames: too long
});

test('layout diff: only what differs; colours within 20 and black offsets within 1 px count as the default', () => {
  const same = structuredClone(DEFAULT_LAYOUT);
  assert.deepEqual(diffLayout(same, DEFAULT_LAYOUT), {});
  const near = structuredClone(DEFAULT_LAYOUT);
  near.colours.R.white = [183, 248, 1];
  near.colours.L.black = [129, 94, 154];
  near.blackOffsets = { 1: 53.5, 3: 124.4, 6: 229.5, 8: 299, 10: 368.3 };
  assert.deepEqual(diffLayout(near, DEFAULT_LAYOUT), {});
  const far = structuredClone(DEFAULT_LAYOUT);
  far.keyWidth = 73.85;
  far.rows.notes = 554;
  far.colours.R.white = [255, 150, 110];
  far.blackOffsets = { 1: 66.3, 3: 153.3, 6: 283.3, 8: 368.3, 10: 453.3 };
  far.background = [22, 22, 24];
  const d = diffLayout(far, DEFAULT_LAYOUT);
  assert.deepEqual(Object.keys(d).sort(), ['background', 'blackOffsets', 'colours', 'keyWidth', 'rows']);
  assert.deepEqual(d.rows, { notes: 554 });
  assert.deepEqual(d.colours, { R: { white: [255, 150, 110] } });
  assert.equal(d.blackOffsets[1], 66.3);
});

test('layout file text: two-space indent, number lists on one line, newline at the end', () => {
  const t = formatLayout({ keyWidth: 73.85, background: [22, 22, 24], rows: { notes: 554 } });
  assert.equal(t, '{\n  "keyWidth": 73.85,\n  "background": [22, 22, 24],\n  "rows": {\n    "notes": 554\n  }\n}\n');
});

// ---- command line -----------------------------------------------------------------------------

test('arguments: three required options, --c4-near-x a number, anything else is rejected', () => {
  const ok = parseArgs(['--video', 'v.mp4', '--c4-near-x', '958', '--out', 'l.json']);
  assert.equal(ok.error, undefined);
  assert.deepEqual(ok.args, { video: 'v.mp4', c4NearX: 958, out: 'l.json' });
  assert.match(parseArgs(['--bogus']).error, /unknown argument: --bogus/);
  assert.match(parseArgs(['--video']).error, /missing value/);
  assert.match(parseArgs(['--video', 'v.mp4', '--out', 'l.json']).error, /missing --c4-near-x/);
  assert.match(parseArgs(['--video', 'v.mp4', '--c4-near-x', 'left', '--out', 'l.json']).error, /must be a number/);
});

test('command line: an unknown argument prints usage and exits 1, without touching a video', () => {
  const r = spawnSync(process.execPath, [SCRIPT, '--bogus'], { encoding: 'utf8' });
  assert.equal(r.status, 1);
  assert.match(r.stderr, /unknown argument: --bogus/);
  assert.match(r.stderr, /usage: node tools\/measure-layout\.mjs/);
  assert.equal(spawnSync(process.execPath, [SCRIPT], { encoding: 'utf8' }).status, 1);
});
