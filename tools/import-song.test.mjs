// Unit tests for the song importer. Small synthetic inputs only: no video, no ffmpeg.
// run: node --test tools/
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
  DEFAULT_LAYOUT, RowAnalyser, assembleSong, boundedRuns, buildKeys, crossCheck, crossingsBetween, formatSong,
  makeClassifier, mergeLayout, noteName, parseArgs, seriesToNotes, stripClusters, whiteMidiAt, writeMidi, xToMidi,
} from './import-song.mjs';

const L = DEFAULT_LAYOUT;
const SCRIPT = fileURLToPath(new URL('./import-song.mjs', import.meta.url));

// ---- key geometry -----------------------------------------------------------------------------

test('white keys: x to MIDI, from D2 at the left edge to G6 at the right edge', () => {
  assert.equal(xToMidi(0, L), 38); // D2
  assert.equal(xToMidi(59, L), 38);
  assert.equal(xToMidi(60, L), 40); // E2 (no black key between E and F, but D to E skips D#)
  assert.equal(xToMidi(389, L), 48); // C3: white index 6
  assert.equal(xToMidi(1200 + 30, L), 72); // C5
  assert.equal(xToMidi(1919, L), 91); // G6
  assert.equal(xToMidi(-1, L), null);
  assert.equal(xToMidi(1920, L), null);
  assert.equal(whiteMidiAt(31, L), 91);
});

test('black keys: x to MIDI, centres are 54/124/230/299/368 px right of each C key', () => {
  assert.equal(xToMidi(414, L, true), 49); // C#3: C3 is at 360
  assert.equal(xToMidi(484, L, true), 51); // D#3
  assert.equal(xToMidi(590, L, true), 54); // F#3
  assert.equal(xToMidi(1499, L, true), 80); // G#5: C5 is at 1200
  assert.equal(xToMidi(1568, L, true), 82); // A#5
  assert.equal(xToMidi(64, L, true), 39); // D#2, the lowest black key
  assert.equal(xToMidi(30, L, true), null); // middle of D2: no black key there
  assert.equal(xToMidi(1499 + 19, L, true), null); // just outside the 36 px note column
});

test('key table: 32 white and 22 black keys, sorted, names as in the tutorial', () => {
  const keys = buildKeys(L);
  assert.equal(keys.filter((k) => !k.black).length, 32);
  assert.equal(keys.filter((k) => k.black).length, 22);
  assert.deepEqual(keys.map((k) => k.midi), [...keys.map((k) => k.midi)].sort((a, b) => a - b));
  const a5 = keys.find((k) => k.midi === 81);
  assert.equal(a5.name, 'A5');
  assert.deepEqual([a5.x0, a5.x1], [1502, 1557]); // 56 px note column inside the 60 px key
  const g5s = keys.find((k) => k.midi === 80);
  assert.equal(g5s.black, true);
  assert.equal(g5s.cx, 1499);
  assert.equal(noteName(61), 'C#4');
});

test('layout override merges object keys instead of replacing them', () => {
  const m = mergeLayout(L, { keyWidth: 40, colours: { R: { white: [1, 2, 3] } }, rows: { notes: 500 } });
  assert.equal(m.keyWidth, 40);
  assert.deepEqual(m.colours.R.white, [1, 2, 3]);
  assert.deepEqual(m.colours.R.black, L.colours.R.black); // untouched
  assert.deepEqual(m.colours.L, L.colours.L);
  assert.equal(m.rows.notes, 500);
  assert.equal(m.rows.whiteKeys, 1060);
  assert.equal(L.keyWidth, 60); // the default is not modified
});

// a keyboard of 26 white keys over 1920 px: each key is 73.85 px wide
const WIDE = mergeLayout(L, {
  keyWidth: 73.85, firstKeyX: -0.9, whiteKeyCount: 26, whiteNoteWidth: 70, blackNoteWidth: 44,
  blackOffsets: { 1: 66.3, 3: 153.3, 6: 283.3, 8: 368.3, 10: 453.3 },
});

test('key table: a key width that is not a whole number still gives whole pixel columns', () => {
  const keys = buildKeys(WIDE);
  assert.equal(keys.filter((k) => !k.black).length, 26);
  assert.ok(keys.every((k) => Number.isInteger(k.x0) && Number.isInteger(k.x1)));
  const c4 = keys.find((k) => k.midi === 60);
  assert.deepEqual([c4.x0, c4.x1], [960, 1029]); // key 13 starts at -0.9 + 13 * 73.85 = 959.15, plus 1 px inset
  const c4s = keys.find((k) => k.midi === 61);
  assert.equal(c4s.black, true);
  assert.deepEqual([c4s.x0, c4s.x1], [1003, 1047]); // C4 + 66.3 = 1025.45, 44 px wide
  assert.equal(xToMidi(1000, WIDE), 60);
});

// ---- pixels -----------------------------------------------------------------------------------

test('pixel classes: both hands, white-key and black-key shades, label text, background', () => {
  const cls = makeClassifier(L);
  assert.equal(cls(182, 248, 0), 1);
  assert.equal(cls(96, 150, 10), 2);
  assert.equal(cls(215, 128, 255), 3);
  assert.equal(cls(128, 96, 160), 4);
  assert.equal(cls(255, 255, 253), 5);
  assert.equal(cls(26, 26, 26), 0);
});

test('closed runs: a run that touches the edge of the scanned span is not counted', () => {
  const row = new Uint8Array(100);
  row.fill(2, 40, 70); // 30 px, closed on both sides
  assert.deepEqual(boundedRuns(row, 40, 69, 3), [30, 0]);
  const wide = new Uint8Array(100);
  wide.fill(2, 20, 80); // 60 px: runs past the column on both sides
  assert.deepEqual(boundedRuns(wide, 40, 69, 3), [0, 0]);
  const edge = new Uint8Array(100);
  edge.fill(4, 50, 90); // starts inside the column, carries on past the right margin
  assert.deepEqual(boundedRuns(edge, 40, 69, 3), [0, 0]);
  const left = new Uint8Array(100);
  left.fill(4, 44, 60); // left hand, 16 px, closed
  assert.deepEqual(boundedRuns(left, 40, 69, 3), [0, 16]);
});

// ---- per-frame series -> notes ----------------------------------------------------------------

const rep = (v, n) => Array(n).fill(v);

test('series: one white-key note becomes on/off frames', () => {
  const states = [0, 0, ...rep(1, 10), 0, 0];
  const holds = rep(0, states.length);
  const r = seriesToNotes(states, holds);
  assert.deepEqual(r.notes, [{ on: 2, off: 12, hand: 'R' }]);
});

test('series: a dip while the label is drawn stays one note; a real gap makes two notes on the same key', () => {
  // 10 on, 2 dipped frames with label text, 10 on: one note
  const dip = [...rep(1, 10), 0, 0, ...rep(1, 10)];
  const dipHolds = [...rep(0, 10), 1, 1, ...rep(0, 10)];
  assert.deepEqual(seriesToNotes(dip, dipHolds).notes, [{ on: 0, off: 22, hand: 'R' }]);
  // 10 on, ONE empty frame with nothing in it, 10 on: a repeated note, two notes
  const rep1 = [...rep(1, 10), 0, ...rep(1, 10)];
  assert.deepEqual(seriesToNotes(rep1, rep(0, rep1.length)).notes, [
    { on: 0, off: 10, hand: 'R' },
    { on: 11, off: 21, hand: 'R' },
  ]);
  // the usual repeat: 8 empty frames between two notes
  const rep8 = [...rep(1, 10), ...rep(0, 8), ...rep(1, 10)];
  assert.deepEqual(seriesToNotes(rep8, rep(0, rep8.length)).notes.map((n) => [n.on, n.off]), [[0, 10], [18, 28]]);
  // a gap longer than maxGap is never bridged, label text or not
  const far = [...rep(1, 10), ...rep(0, 12), ...rep(1, 10)];
  assert.equal(seriesToNotes(far, rep(1, far.length)).notes.length, 2);
});

test('series: a black-key note starts at its colour patch, below the label gap', () => {
  // patch (3 frames), label gap (5 frames, text seen in 3 of them), body (8 frames)
  const states = [0, 0, ...rep(1, 3), ...rep(0, 5), ...rep(1, 8), 0, 0];
  const holds = [0, 0, 0, 0, 0, 0, 1, 1, 1, 0, ...rep(0, 10)];
  const opts = { maxLead: 7 };
  assert.deepEqual(seriesToNotes(states, holds, opts).notes, [{ on: 2, off: 18, hand: 'R' }]);
  // without label evidence in the gap, the body is a separate note (and starts late)
  const noLabel = seriesToNotes(states, rep(0, states.length), opts).notes;
  assert.deepEqual(noLabel.map((n) => n.on), [2, 10]);
});

test('series: repeated black-key note, 7 frames apart, is two notes (the body before the gap is too long to be a patch)', () => {
  const note = [...rep(1, 3), ...rep(0, 5), ...rep(1, 12)]; // patch, label gap, body
  const noteHolds = [0, 0, 0, 0, 1, 1, 1, 0, ...rep(0, 12)];
  const states = [...note, ...rep(0, 7), ...note];
  // the neighbouring white note's label shows up in the gap between the two notes
  const holds = [...noteHolds, ...rep(1, 7), ...noteHolds];
  const r = seriesToNotes(states, holds, { maxLead: 7 });
  assert.deepEqual(r.notes.map((n) => [n.on, n.off]), [[0, 20], [27, 47]]);
});

test('series: a black-key note straight after another one (no empty frame) is split at the narrow frame', () => {
  // coloured widths per frame: the first note ends with a rounded top (36, 34, 24), the next begins
  // with a rounded bottom (29, 35, 36). states stay on throughout.
  const levels = [36, 36, 36, 36, 34, 24, 29, 35, 36, 36, 36];
  const states = rep(1, levels.length);
  const r = seriesToNotes(states, rep(0, states.length), { levels, valleyMax: 29, maxLead: 7 });
  assert.deepEqual(r.notes.map((n) => [n.on, n.off]), [[0, 6], [6, 11]]);
  assert.equal(r.splits, 1);
  // a note whose widths never get narrow is left alone
  const flat = seriesToNotes(states, rep(0, states.length), { levels: rep(36, levels.length), valleyMax: 29 });
  assert.deepEqual(flat.notes, [{ on: 0, off: 11, hand: 'R' }]);
});

test('series: two white-key notes that touch are split where the coloured width narrows; a label dip (full width) is not a split', () => {
  // coloured width from the first to the last pixel per frame, 66 px notes: the first ends with a rounded
  // end, the next one starts with a rounded start, no empty frame between (states stay on)
  const span = [66, 66, 66, 58, 35, 29, 58, 66, 66, 66];
  const r = seriesToNotes(rep(1, span.length), rep(0, span.length), { levels: span, valleyMax: 50 });
  assert.deepEqual(r.notes.map((n) => [n.on, n.off]), [[0, 6], [6, 10]]);
  assert.equal(r.splits, 1);
  const label = rep(66, 10); // a printed letter takes colour out of the middle but the note still spans the full width
  assert.equal(seriesToNotes(rep(1, 10), rep(0, 10), { levels: label, valleyMax: 50 }).notes.length, 1);
});

test('series: hands are kept apart, slivers are dropped', () => {
  const r = seriesToNotes([1, 1, 1, 1, 2, 2, 2, 2, 0, 1, 1, 0, 0], rep(0, 13));
  assert.deepEqual(r.notes, [{ on: 0, off: 4, hand: 'R' }, { on: 4, off: 8, hand: 'L' }]);
  assert.equal(r.dropped.length, 1); // the 2-frame piece
});

// ---- one frame through the row analyser ------------------------------------------------------

// 3 rows (notes, black keys, white keys) of the default layout's width. `paintNotes(row)` edits the notes row.
function frameOf(fill, paintNotes = () => {}, keyRow = [255, 255, 255]) {
  const W = L.width;
  const f = Buffer.alloc(W * 9);
  const row = (k, rgb) => { for (let x = 0; x < W; x++) f.set(rgb, (k * W + x) * 3); };
  row(0, fill);
  row(1, keyRow);
  row(2, keyRow);
  paintNotes((x0, x1, rgb) => { for (let x = x0; x <= x1; x++) f.set(rgb, x * 3); });
  return f;
}
function analyse(frame) {
  const a = new RowAnalyser(L);
  a.push(frame);
  return a.finish();
}
const GREEN = [182, 248, 0];

test('row analyser: a note over the lowest key is on, spans the key, and a printed letter does not take the note away', () => {
  const plain = analyse(frameOf([26, 26, 26], (p) => p(2, 57, GREEN)));
  assert.deepEqual([plain.state[0][0], plain.level[0][0], plain.span[0][0]], [1, 56, 56]);
  const lettered = analyse(frameOf([26, 26, 26], (p) => { p(2, 57, GREEN); p(20, 40, [255, 255, 255]); }));
  assert.deepEqual([lettered.state[0][0], lettered.level[0][0], lettered.span[0][0], lettered.hold[0][0]], [1, 35, 56, 1]);
  const rounded = analyse(frameOf([26, 26, 26], (p) => p(20, 40, GREEN))); // only the middle of the note: a narrow span
  assert.equal(rounded.span[0][0], 21);
});

test('row analyser: a bar line over the whole row (a few units brighter) still counts as the piano roll', () => {
  const r = analyse(frameOf([38, 38, 38], (p) => p(2, 57, GREEN)));
  assert.equal(r.state[0][0], 1);
});

test('row analyser: a title card or ad (not the background colour) has no notes and no lit keys, even where it is coloured', () => {
  const colourful = [44, 200, 164]; // chroma well over the lit limit on the key rows
  const card = analyse(frameOf([255, 255, 255], (p) => p(2, 57, GREEN), colourful));
  assert.equal(card.state.every((s) => s[0] === 0), true);
  assert.equal(card.lit.every((s) => s[0] === 0), true);
  const roll = analyse(frameOf([26, 26, 26], () => {}, colourful)); // the same key rows on the piano roll: keys do light
  assert.equal(roll.lit.some((s) => s[0] === 1), true);
});

// ---- bar lines --------------------------------------------------------------------------------

function stripFrame(lineRows) {
  const { columns, height } = L.barStrip;
  const buf = Buffer.alloc(columns * height * 3, 26);
  for (const [y, v] of lineRows) for (let c = 0; c < columns; c++) buf.fill(v, (y * columns + c) * 3, (y * columns + c) * 3 + 3);
  return buf;
}

test('bar line: a faint blurred band is found, its centre is the weighted row', () => {
  const profile = [[100, 28], [101, 30], [102, 33], [103, 34], [104, 33], [105, 30], [106, 28]];
  const c = stripClusters(stripFrame(profile), L);
  assert.equal(c.length, 1);
  assert.ok(Math.abs(c[0].y - (L.barStrip.top + 103)) < 0.01);
  assert.deepEqual(stripClusters(stripFrame([]), L), []); // nothing on a clean background
  assert.deepEqual(stripClusters(stripFrame([[50, 28]]), L), []); // too faint to be a bar line
});

test('bar line: a note over a few columns does not hide it (median over the columns)', () => {
  const buf = stripFrame([[100, 30], [101, 34], [102, 30]]);
  for (let y = 0; y < 240; y++) for (let c = 10; c < 14; c++) buf.fill(200, (y * 60 + c) * 3, (y * 60 + c) * 3 + 3);
  assert.equal(stripClusters(buf, L).length, 1);
});

test('bar line: the crossing of the notes row is interpolated between two frames', () => {
  const t = crossingsBetween([{ y: 598 }], [{ y: 602.5 }], 100, 600);
  assert.equal(t.length, 1);
  assert.ok(Math.abs(t[0] - (100 + 2 / 4.5)) < 1e-9);
  assert.deepEqual(crossingsBetween([{ y: 590 }], [{ y: 594.5 }], 100, 600), []); // has not reached the row yet
  assert.deepEqual(crossingsBetween([{ y: 610 }], [{ y: 614.5 }], 100, 600), []); // already past it
});

// ---- keyboard cross-check ---------------------------------------------------------------------

function litSeries(F, starts, len) {
  const a = new Uint8Array(F);
  for (const s of starts) a.fill(1, s, s + len);
  return a;
}

test('cross-check: passes when every note lights its key and every lit stretch has a note', () => {
  const notes = [{ midi: 60, on: 10, off: 40 }, { midi: 62, on: 50, off: 70 }, { midi: 60, on: 80, off: 100 }];
  const lit = new Map([[60, litSeries(200, [39, 109], 20)], [62, litSeries(200, [79], 20)], [64, new Uint8Array(200)]]);
  const r = crossCheck(notes, lit);
  assert.equal(r.delay, 29);
  assert.equal(r.matched, 3);
  assert.equal(r.stretchesWithNote, 2 + 1);
  assert.equal(r.ok, true);
});

test('cross-check: reports a note that never lights and a lit stretch without a note, with frames', () => {
  const notes = [{ midi: 60, on: 10, off: 40 }, { midi: 62, on: 50, off: 70 }];
  const lit = new Map([[60, litSeries(200, [39], 20)], [62, new Uint8Array(200)], [64, litSeries(200, [120], 8)], [65, litSeries(200, [150], 2)]]);
  const r = crossCheck(notes, lit);
  assert.equal(r.ok, false);
  assert.deepEqual(r.missing.map((m) => [m.midi, m.on]), [[62, 50]]);
  assert.deepEqual(r.orphans.map((o) => [o.midi, o.a, o.b]), [[64, 120, 127]]); // the 2-frame flicker on 65 is ignored
});

test('cross-check: a note whose light comes more than 2 frames off the delay is an exception', () => {
  const notes = [{ midi: 60, on: 10, off: 40 }, { midi: 61, on: 10, off: 40 }];
  const lit = new Map([[60, litSeries(200, [39], 20)], [61, litSeries(200, [45], 20)]]);
  const r = crossCheck(notes, lit);
  assert.equal(r.matched, 1);
  assert.equal(r.missing.length, 1);
  assert.equal(r.orphans.length, 1);
});

// ---- song file and MIDI -----------------------------------------------------------------------

const frameNotes = [
  { midi: 81, hand: 'R', on: 560, off: 587 },
  { midi: 54, hand: 'L', on: 560, off: 670 },
  { midi: 80, hand: 'R', on: 588, off: 614 },
];

test('song: shifted so the first note is at 0, sorted by start then pitch, 3 decimals, key order fixed', () => {
  const s = assembleSong({ title: 'T', artist: 'A', source: 'S', fps: 60 }, [...frameNotes].reverse(), [558.7, 780.2]);
  assert.deepEqual(Object.keys(s), ['title', 'artist', 'source', 'fps', 'notes', 'bars', 'lowestMidi', 'highestMidi']);
  assert.deepEqual(s.notes.map((n) => [n.midi, n.start]), [[54, 0], [81, 0], [80, 0.467]]);
  assert.deepEqual(Object.keys(s.notes[0]), ['midi', 'hand', 'start', 'dur']);
  assert.equal(s.notes[0].dur, 1.833);
  assert.deepEqual(s.bars, [-0.022, 3.67]);
  assert.equal(s.lowestMidi, 54);
  assert.equal(s.highestMidi, 81);
  const back = JSON.parse(formatSong(s));
  assert.deepEqual(back, s);
  assert.deepEqual(Object.keys(back.notes[1]), ['midi', 'hand', 'start', 'dur']);
});

// minimal reader for the files we write
function readMidi(buf) {
  assert.equal(buf.toString('latin1', 0, 4), 'MThd');
  const head = { len: buf.readUInt32BE(4), format: buf.readUInt16BE(8), tracks: buf.readUInt16BE(10), division: buf.readUInt16BE(12) };
  let p = 14;
  const tracks = [];
  while (p < buf.length) {
    assert.equal(buf.toString('latin1', p, p + 4), 'MTrk');
    const len = buf.readUInt32BE(p + 4);
    const end = p + 8 + len;
    p += 8;
    const events = [];
    let tick = 0;
    while (p < end) {
      let d = 0, b;
      do { b = buf[p++]; d = (d << 7) | (b & 0x7f); } while (b & 0x80);
      tick += d;
      const st = buf[p++];
      if (st === 0xff) { const type = buf[p++]; const n = buf[p++]; events.push({ tick, meta: type, data: buf.subarray(p, p + n) }); p += n; }
      else if ((st & 0xf0) === 0xc0) { events.push({ tick, program: buf[p++], channel: st & 0xf }); }
      else { events.push({ tick, on: (st & 0xf0) === 0x90, off: (st & 0xf0) === 0x80, channel: st & 0xf, key: buf[p], vel: buf[p + 1] }); p += 2; }
    }
    tracks.push(events);
  }
  return { head, tracks };
}

test('MIDI file: format 1, 480 ticks per quarter, two tracks (right hand, left hand), fixed 120 bpm', () => {
  const song = assembleSong({ title: 'T', artist: 'A', source: 'S', fps: 60 }, frameNotes, []);
  const { head, tracks } = readMidi(writeMidi(song.notes));
  assert.deepEqual(head, { len: 6, format: 1, tracks: 2, division: 480 });
  assert.equal(tracks.length, 2);
  const tempo = tracks[0].find((e) => e.meta === 0x51);
  assert.equal(tempo.data.readUIntBE(0, 3), 500000); // 120 bpm, so 1 s = 960 ticks
  const rOn = tracks[0].filter((e) => e.on);
  const lOn = tracks[1].filter((e) => e.on);
  assert.deepEqual(rOn.map((e) => e.key), [81, 80]);
  assert.deepEqual(lOn.map((e) => e.key), [54]);
  assert.ok([...rOn, ...lOn].every((e) => e.vel === 80));
  assert.ok(tracks[0].every((e) => e.channel === undefined || e.channel === 0));
  assert.ok(tracks[1].every((e) => e.channel === undefined || e.channel === 1));
  // real timing: 80 starts at 0.467 s = 448 ticks; 81 lasts 0.45 s = 432 ticks
  assert.equal(rOn[1].tick, Math.round(0.467 * 960));
  const off81 = tracks[0].find((e) => e.off && e.key === 81);
  assert.equal(off81.tick, Math.round(0.45 * 960));
  for (const t of tracks) assert.equal(t[t.length - 1].meta, 0x2f); // end of track
});

test('MIDI file: a repeated note is turned off before it is turned on again', () => {
  const notes = [{ midi: 60, hand: 'R', start: 0, dur: 0.5 }, { midi: 60, hand: 'R', start: 0.5, dur: 0.5 }];
  const ev = readMidi(writeMidi(notes)).tracks[0].filter((e) => e.on || e.off);
  assert.deepEqual(ev.map((e) => (e.on ? 'on' : 'off')), ['on', 'off', 'on', 'off']);
});

// ---- command line -----------------------------------------------------------------------------

test('arguments: all five required options, --layout optional, anything else is rejected', () => {
  const ok = parseArgs(['--video', 'v.mp4', '--out', 'songs/x', '--title', 'T', '--artist', 'A', '--source', 'S']);
  assert.equal(ok.error, undefined);
  assert.deepEqual(ok.args, { video: 'v.mp4', out: 'songs/x', title: 'T', artist: 'A', source: 'S' });
  assert.equal(parseArgs(['--video', 'v', '--out', 'o', '--title', 't', '--artist', 'a', '--source', 's', '--layout', 'l.json']).args.layout, 'l.json');
  assert.match(parseArgs(['--bogus']).error, /unknown argument: --bogus/);
  assert.match(parseArgs(['--video', 'v.mp4', '--wat', 'x']).error, /unknown argument/);
  assert.match(parseArgs(['video']).error, /unknown argument/);
  assert.match(parseArgs(['--video']).error, /missing value/);
  assert.match(parseArgs(['--video', 'v.mp4']).error, /missing --out/);
});

test('command line: an unknown argument prints usage and exits 1, without touching a video', () => {
  const r = spawnSync(process.execPath, [SCRIPT, '--bogus'], { encoding: 'utf8' });
  assert.equal(r.status, 1);
  assert.match(r.stderr, /unknown argument: --bogus/);
  assert.match(r.stderr, /usage: node tools\/import-song\.mjs/);
  const none = spawnSync(process.execPath, [SCRIPT], { encoding: 'utf8' });
  assert.equal(none.status, 1);
});
