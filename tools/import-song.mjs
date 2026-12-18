#!/usr/bin/env node
// Song importer: reads a Synthesia-style piano tutorial video and writes a song file
// (notes with key, hand, start, length; bar lines) plus a .mid copy for listening.
//
// Node built-ins and the ffmpeg binary only. The video is only ever passed to ffmpeg as an argument.
//
// usage: node tools/import-song.mjs --video <path> --out <songs/name> --title <t> --artist <a>
//                                   --source <youtube id> [--layout <json file>]
import { spawn } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

// ---------------------------------------------------------------------------------------------
// Layout: everything that describes how the video is drawn. Override with --layout <json file>
// (objects are merged key by key, so a file only needs the values that differ).
// ---------------------------------------------------------------------------------------------
export const DEFAULT_LAYOUT = {
  width: 1920,
  height: 1080,
  keyWidth: 60, // one white key, in pixels
  firstKeyX: 0, // left edge of the leftmost white key
  lowestWhiteMidi: 38, // D2
  whiteKeyCount: 32,
  whiteNoteWidth: 56, // a falling note over a white key
  blackNoteWidth: 36, // a falling note over a black key
  // black key note centres, as pixels right of the left edge of the C key of the same octave
  blackOffsets: { 1: 54, 3: 124, 6: 230, 8: 299, 10: 368 },
  rows: { notes: 600, blackKeys: 800, whiteKeys: 1060 }, // pixel rows that are sampled
  // faint bar lines: a tall strip is sampled at `columns` evenly spaced x positions; the first
  // `skipColumns` are dropped (bar numbers are drawn at the far left)
  barStrip: { top: 480, height: 240, columns: 60, skipColumns: 4 },
  background: [26, 26, 26],
  barMinPeak: 4, // a bar line is at least this much brighter than the background (peak of the row median)
  barMaxHeight: 16, // ... and at most this many rows tall
  colours: {
    R: { white: [182, 248, 0], black: [96, 150, 10] },
    L: { white: [215, 128, 255], black: [128, 96, 160] },
  },
  colourTolerance: 70, // distance in rgb space for "this pixel is that colour"
  labelMinChannel: 180, // all three channels above this = white label text
  minCover: { white: 0.43, black: 0.45 }, // share of the note width that must be coloured (black: in one closed run of its darker colour)
  scanMargin: 3, // px beyond a key's note column that are looked at to close a run
  // A frame "holds" a note although its colour dipped when the label text is in it:
  // white key (the label sits inside the note): at least minLabelPixels white pixels within
  // labelHalfWidth of the key centre; black key (the label sits between two coloured parts): any
  // white pixel in the note column.
  labelHalfWidth: 16,
  minLabelPixels: 1,
  minStretchFrames: 3, // shorter coloured stretches are dropped as slivers
  maxGap: 9, // longest gap (frames) bridged when the frames inside it hold a note
  maxLeadFrames: 7, // black keys: only a short coloured piece (the patch below the label) is joined to the body above it
  valleyFrac: 0.8, // black keys: inside one coloured stretch, a frame this narrow (share of the note width) ends one note and starts the next
  whiteValleyFrac: 0.75, // white keys: the same for two notes on one key that touch, measured as the width from the first to the last coloured pixel (a printed label leaves the full width coloured, the rounded end and start do not)
  rollMinBackground: 0.5, // a frame only counts when at least this share of the notes row has the background colour (title cards and ads cover the picture with something else)
  backgroundTolerance: 40, // per channel; wide enough for a bar line crossing the row (a few units brighter), far from the white of a card
  litChroma: 30, // a key on the keyboard is lit when its pixels are this colourful (unlit keys are grey: chroma under 5; a lit dark purple black key is 51)
  litHalfWidth: 8,
  litMinShare: 0.53,
  crossCheckTolerance: 2, // frames
  delaySearch: [10, 60], // frames between the notes row and the key lighting
};

const isPlain = (v) => v && typeof v === 'object' && !Array.isArray(v);
export function mergeLayout(base, over) {
  const out = structuredClone(base);
  for (const [k, v] of Object.entries(over || {})) out[k] = isPlain(v) && isPlain(out[k]) ? mergeLayout(out[k], v) : v;
  return out;
}

// ---------------------------------------------------------------------------------------------
// Key geometry
// ---------------------------------------------------------------------------------------------
const WHITE_STEPS = { 0: 2, 2: 2, 4: 1, 5: 2, 7: 2, 9: 2, 11: 1 }; // semitones up to the next white key
const NAMES = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'];
export const noteName = (midi) => NAMES[midi % 12] + (Math.floor(midi / 12) - 1);

export function whiteMidiAt(index, layout) {
  let midi = layout.lowestWhiteMidi;
  for (let i = 0; i < index; i++) midi += WHITE_STEPS[midi % 12];
  return midi;
}

// Every key whose note column fits in the picture: { midi, name, black, x0, x1, cx }.
// x0..x1 is where a falling note over this key is drawn (inclusive); cx is the key centre.
export function buildKeys(layout) {
  const keys = [];
  const kw = layout.keyWidth;
  const wInset = Math.floor((kw - layout.whiteNoteWidth) / 2);
  let midi = layout.lowestWhiteMidi;
  for (let i = 0; i < layout.whiteKeyCount; i++) {
    const left = layout.firstKeyX + i * kw;
    const x0 = Math.round(left + wInset); // pixel columns are whole numbers even when the key width is not
    keys.push({ midi, name: noteName(midi), black: false, x0, x1: x0 + layout.whiteNoteWidth - 1, cx: left + kw / 2 });
    midi += WHITE_STEPS[midi % 12];
  }
  // left edge of the C key at or below the leftmost white key
  const lowPc = layout.lowestWhiteMidi % 12;
  let cBelow = 0;
  for (let pc = lowPc - 1; pc >= 0; pc--) if (pc in WHITE_STEPS) cBelow++;
  const cLeft0 = layout.firstKeyX - cBelow * kw;
  const cMidi0 = layout.lowestWhiteMidi - lowPc;
  const half = layout.blackNoteWidth / 2;
  for (let oct = 0; ; oct++) {
    const cLeft = cLeft0 + oct * 7 * kw;
    if (cLeft > layout.width) break;
    for (const [semi, dx] of Object.entries(layout.blackOffsets)) {
      const c = cLeft + dx;
      const m = cMidi0 + oct * 12 + Number(semi);
      if (m < layout.lowestWhiteMidi || c - half < 0 || c + half >= layout.width) continue;
      if (c < layout.firstKeyX || c > layout.firstKeyX + layout.whiteKeyCount * kw) continue;
      keys.push({ midi: m, name: noteName(m), black: true, x0: Math.round(c - half), x1: Math.round(c + half), cx: c });
    }
  }
  keys.sort((a, b) => a.midi - b.midi);
  return keys;
}

// Which key is at pixel column x? `black` picks the black key whose note column holds x
// (black columns overlap the white ones, so the caller says which kind it is looking for).
export function xToMidi(x, layout, black = false) {
  if (!black) {
    const i = Math.floor((x - layout.firstKeyX) / layout.keyWidth);
    if (i < 0 || i >= layout.whiteKeyCount) return null;
    return whiteMidiAt(i, layout);
  }
  const hit = buildKeys(layout).find((k) => k.black && x >= k.x0 && x <= k.x1);
  return hit ? hit.midi : null;
}

// ---------------------------------------------------------------------------------------------
// Pixel classes on the notes row: 0 other, 1 right hand (white-key colour), 2 right hand (black-key
// colour), 3 left hand (white-key colour), 4 left hand (black-key colour), 5 white label text.
// ---------------------------------------------------------------------------------------------
export function makeClassifier(layout) {
  const refs = [layout.colours.R.white, layout.colours.R.black, layout.colours.L.white, layout.colours.L.black];
  const tol2 = layout.colourTolerance * layout.colourTolerance;
  const lab = layout.labelMinChannel;
  return (r, g, b) => {
    if (r > lab && g > lab && b > lab) return 5;
    let best = 0;
    let bd = tol2 + 1;
    for (let k = 0; k < 4; k++) {
      const dr = r - refs[k][0], dg = g - refs[k][1], db = b - refs[k][2];
      const d = dr * dr + dg * dg + db * db;
      if (d < bd) { bd = d; best = k + 1; }
    }
    return best;
  };
}

// ---------------------------------------------------------------------------------------------
// Per-frame on/off series -> notes (one key)
// states: 0 off, 1 right hand, 2 left hand, one entry per frame
// holds:  1 where the frame still holds a note although its colour dipped (white-key label drawn inside
//         the note, black-key label text between the coloured parts)
// levels: optional width in px of the coloured part per frame. With valleyMax > 0, a frame inside one
//         coloured stretch that is at most valleyMax wide and narrower than the frame before it (the
//         rounded end of one note, then the rounded start of the next one with no empty frame between)
//         ends the note: the next note starts on the following frame.
// Coloured pieces of the same hand are joined across a gap of up to maxGap frames when at least
// one frame of the gap holds a note and the piece before the gap is at most maxLead frames
// long (a black-key note is a short patch below its label, a gap with the label text, then the body).
// A one-frame gap with nothing in it is a real gap: two notes on the same key.
// Pieces shorter than minFrames are dropped.
// ---------------------------------------------------------------------------------------------
export function seriesToNotes(states, holds, { levels = null, valleyMax = 0, maxLead = Infinity, minFrames = 3, maxGap = 9 } = {}) {
  const F = states.length;
  const raw = [];
  for (let f = 0; f < F; ) {
    if (states[f] === 0) { f++; continue; }
    let e = f;
    while (e + 1 < F && states[e + 1] === states[f]) e++;
    raw.push({ a: f, b: e, hand: states[f] });
    f = e + 1;
  }
  let splits = 0;
  let pieces = raw;
  if (valleyMax > 0 && levels) {
    pieces = [];
    for (const s of raw) {
      let a = s.a;
      for (let m = s.a + 1; m < s.b; m++) {
        if (m > a && levels[m] <= valleyMax && levels[m] < levels[m - 1] && levels[m] <= levels[m + 1]) {
          pieces.push({ a, b: m, hand: s.hand });
          a = m + 1;
          splits++;
        }
      }
      pieces.push({ a, b: s.b, hand: s.hand });
    }
  }
  const notes = [];
  const dropped = [];
  let bridged = 0;
  let i = 0;
  while (i < pieces.length) {
    const cur = { ...pieces[i] };
    i++;
    while (i < pieces.length) {
      const nx = pieces[i];
      const gap = nx.a - cur.b - 1;
      if (nx.hand !== cur.hand || gap < 1 || gap > maxGap || cur.b - cur.a + 1 > maxLead) break;
      let held = 0;
      for (let x = cur.b + 1; x < nx.a; x++) held += holds[x];
      if (held < 1) break;
      cur.b = nx.b;
      bridged++;
      i++;
    }
    const n = { on: cur.a, off: cur.b + 1, hand: cur.hand === 1 ? 'R' : 'L' };
    if (n.off - n.on >= minFrames) notes.push(n); else dropped.push(n);
  }
  return { notes, dropped, bridged, splits };
}

// ---------------------------------------------------------------------------------------------
// Frame analysis (rows pass): three 1-px rows per frame stacked: notes row, black-key row, white-key row
// ---------------------------------------------------------------------------------------------
// Longest run of right-hand (class 2) and of left-hand (class 4) black-key colour inside x0..x1 that
// is closed on both sides by a different pixel, looking `margin` px beyond x0..x1. A run that touches
// the edge of the scanned span is not a black-key note: it is the edge blend or the dark label
// background of a white-key note next to it, which carries on past the black key's column.
export function boundedRuns(cls, x0, x1, margin = 3) {
  const s = Math.max(0, x0 - margin);
  const e = Math.min(cls.length - 1, x1 + margin);
  const best = [0, 0];
  [2, 4].forEach((code, idx) => {
    let x = s;
    while (x <= e) {
      if (cls[x] !== code) { x++; continue; }
      let y = x;
      while (y + 1 <= e && cls[y + 1] === code) y++;
      if (x > s && y < e && y - x + 1 > best[idx]) best[idx] = y - x + 1;
      x = y + 1;
    }
  });
  return best;
}

class GrowBuf {
  constructor() { this.a = new Uint8Array(1 << 14); this.n = 0; }
  push(v) {
    if (this.n === this.a.length) { const b = new Uint8Array(this.a.length * 2); b.set(this.a); this.a = b; }
    this.a[this.n++] = v;
  }
  done() { return this.a.slice(0, this.n); }
}

export class RowAnalyser {
  constructor(layout) {
    this.layout = layout;
    this.keys = buildKeys(layout);
    this.classify = makeClassifier(layout);
    this.W = layout.width;
    this.frameSize = this.W * 3 * 3;
    this.cls = new Uint8Array(this.W);
    const mk = () => this.keys.map(() => new GrowBuf());
    this.state = mk(); // 0 off, 1 right hand, 2 left hand
    this.level = mk(); // width in px of the coloured part
    this.hold = mk(); // the frame still holds a note although its colour dipped
    this.span = mk(); // white keys: width from the first to the last pixel of the note colour
    this.lit = mk(); // the key is lit on the keyboard
    this.frames = 0;
    const cov = layout.minCover;
    this.need = {
      white: Math.round(layout.whiteNoteWidth * cov.white),
      black: Math.round(layout.blackNoteWidth * cov.black),
    };
  }

  // frame: Buffer of 3 rows of width*3 bytes (notes, black keys, white keys)
  push(frame) {
    const { W, cls, layout } = this;
    let nbg = 0;
    const [b0, b1, b2] = layout.background;
    const bt = layout.backgroundTolerance;
    for (let x = 0, i = 0; x < W; x++, i += 3) {
      cls[x] = this.classify(frame[i], frame[i + 1], frame[i + 2]);
      if (Math.abs(frame[i] - b0) <= bt && Math.abs(frame[i + 1] - b1) <= bt && Math.abs(frame[i + 2] - b2) <= bt) nbg++;
    }
    const roll = nbg >= layout.rollMinBackground * W;
    const L = layout;
    this.keys.forEach((k, ki) => {
      let st = 0;
      let level = 0;
      let hold = 0;
      let span = 0;
      const zc = Math.round(k.cx);
      if (!roll) {
        // not the piano roll (a title card, an ad): nothing is a note and no key is lit
        this.state[ki].push(0); this.level[ki].push(0); this.hold[ki].push(0); this.span[ki].push(0); this.lit[ki].push(0);
        return;
      }
      if (!k.black) {
        let r = 0, l = 0, w5 = 0, rf = -1, rl = -1, lf = -1, ll = -1;
        for (let x = k.x0; x <= k.x1; x++) {
          const v = cls[x];
          if (v === 1) { r++; if (rf < 0) rf = x; rl = x; } else if (v === 3) { l++; if (lf < 0) lf = x; ll = x; } else if (v === 5) w5++;
        }
        const need = this.need.white;
        if (r >= need) st = 1; else if (l >= need) st = 2;
        // the printed label sits inside the note: its text pixels count as part of the note, provided at
        // least half of the needed colour is there too (a wide letter can leave less than the minimum coloured)
        else {
          // the very first row of a white-key note is an edge blend that reads as the black-key colour:
          // a closed run of it as wide as a note counts as the note's first frame
          const [rd, ld] = boundedRuns(cls, k.x0, k.x1, L.scanMargin);
          if (rd >= this.need.white) st = 1; else if (ld >= this.need.white) st = 2;
        }
        level = Math.max(r, l);
        span = r === 0 && l === 0 ? 0 : r >= l ? rl - rf + 1 : ll - lf + 1;
        let w = 0;
        for (let x = zc - L.labelHalfWidth; x <= zc + L.labelHalfWidth; x++) if (cls[x] === 5) w++;
        hold = w >= L.minLabelPixels ? 1 : 0;
      } else {
        const [rBest, lBest] = boundedRuns(cls, k.x0, k.x1, L.scanMargin);
        if (rBest >= this.need.black) st = 1; else if (lBest >= this.need.black) st = 2;
        level = Math.max(rBest, lBest);
        for (let x = k.x0; x <= k.x1; x++) if (cls[x] === 5) { hold = 1; break; }
      }
      this.state[ki].push(st);
      this.level[ki].push(Math.min(255, level));
      this.hold[ki].push(hold);
      this.span[ki].push(Math.min(255, span));
      // keyboard: is this key lit? (colourful pixels around the key centre, on a row independent of the notes row)
      const rowOff = (k.black ? 1 : 2) * W * 3;
      let n = 0;
      const half = L.litHalfWidth;
      for (let x = zc - half; x <= zc + half; x++) {
        const i = rowOff + x * 3;
        const r = frame[i], g = frame[i + 1], b = frame[i + 2];
        const mx = Math.max(r, g, b), mn = Math.min(r, g, b);
        if (mx - mn > L.litChroma) n++;
      }
      this.lit[ki].push(n >= Math.round((2 * half + 1) * L.litMinShare) ? 1 : 0);
    });
    this.frames++;
  }

  finish() {
    return {
      keys: this.keys,
      state: this.state.map((g) => g.done()),
      level: this.level.map((g) => g.done()),
      hold: this.hold.map((g) => g.done()),
      span: this.span.map((g) => g.done()),
      lit: this.lit.map((g) => g.done()),
      frames: this.frames,
    };
  }
}

// ---------------------------------------------------------------------------------------------
// Bar lines. The strip pass gives, per frame, `columns` x `height` pixels (rgb24). Per row, the median
// over the columns is taken (a note covering a few columns cannot move it). A bar line is a faint,
// blurred band a few rows tall that falls 4-5 px per frame; the band centre is tracked and the moment
// it crosses the notes row is interpolated between the two frames around the crossing.
// ---------------------------------------------------------------------------------------------
export function stripClusters(frame, layout) {
  const { columns, height, top, skipColumns } = layout.barStrip;
  const bg = (layout.background[0] + layout.background[1] + layout.background[2]) / 3;
  const n = columns - skipColumns;
  const tmp = new Uint8Array(n);
  const excess = new Float32Array(height);
  for (let y = 0; y < height; y++) {
    for (let c = skipColumns; c < columns; c++) {
      const i = (y * columns + c) * 3;
      tmp[c - skipColumns] = (frame[i] + frame[i + 1] + frame[i + 2]) / 3;
    }
    tmp.sort();
    excess[y] = tmp[n >> 1] - bg;
  }
  const out = [];
  let y = 0;
  while (y < height) {
    if (excess[y] < 1) { y++; continue; }
    let e = y;
    while (e + 1 < height && excess[e + 1] >= 1) e++;
    let peak = 0, sw = 0, sy = 0;
    for (let r = y; r <= e; r++) { peak = Math.max(peak, excess[r]); sw += excess[r]; sy += excess[r] * r; }
    const touchesEdge = y === 0 || e === height - 1;
    if (!touchesEdge && peak >= layout.barMinPeak && e - y + 1 <= layout.barMaxHeight) out.push({ y: top + sy / sw, peak });
    y = e + 1;
  }
  return out;
}

// Frame (fractional) at which a line moving down passes row refY, from two consecutive frames.
export function crossingsBetween(prev, cur, frameIndex, refY, maxStep = 12) {
  const out = [];
  for (const a of prev) {
    for (const b of cur) {
      if (a.y < refY && refY <= b.y && b.y - a.y <= maxStep) out.push(frameIndex + (refY - a.y) / (b.y - a.y));
    }
  }
  return out;
}

export class StripAnalyser {
  constructor(layout) {
    this.layout = layout;
    this.frameSize = layout.barStrip.columns * layout.barStrip.height * 3;
    this.prev = [];
    this.frames = 0;
    this.raw = [];
  }
  push(frame) {
    const cur = stripClusters(frame, this.layout);
    if (this.frames > 0) this.raw.push(...crossingsBetween(this.prev, cur, this.frames - 1, this.layout.rows.notes));
    this.prev = cur;
    this.frames++;
  }
  // one crossing per line: events closer than `window` frames belong to the same line
  finish(window = 20) {
    const out = [];
    for (const t of this.raw) if (!out.length || t - out[out.length - 1] > window) out.push(t);
    return { crossings: out, frames: this.frames };
  }
}

// ---------------------------------------------------------------------------------------------
// Keyboard cross-check
// ---------------------------------------------------------------------------------------------
function litStretches(lit) {
  const out = [];
  let f = 0;
  while (f < lit.length) {
    if (!lit[f]) { f++; continue; }
    let e = f;
    while (e + 1 < lit.length && lit[e + 1]) e++;
    out.push({ a: f, b: e });
    f = e + 1;
  }
  return out;
}

// notes: [{midi, on, off}] (frames); litByMidi: Map midi -> Uint8Array of 0/1 per frame.
// Finds the one constant delay between the notes row and the key lighting, then checks both ways:
// every note's key lights within `tol` frames of (on + delay), and every lit stretch of
// `minFrames`+ frames starts within `tol` frames of (on + delay) of some note on that key.
export function crossCheck(notes, litByMidi, { tol = 2, minFrames = 3, delayRange = [10, 60] } = {}) {
  const stretchesByMidi = new Map();
  for (const [m, lit] of litByMidi) stretchesByMidi.set(m, litStretches(lit));
  const starts = new Map(); // midi -> sorted onset frames of lit stretches
  for (const [m, st] of stretchesByMidi) starts.set(m, st.map((s) => s.a));
  const nearest = (arr, t) => {
    let best = null;
    for (const v of arr) if (best === null || Math.abs(v - t) < Math.abs(best - t)) best = v;
    return best;
  };
  let bestD = delayRange[0], bestKey = null;
  for (let d = delayRange[0]; d <= delayRange[1]; d++) {
    let ok = 0, dist = 0;
    for (const n of notes) {
      const e = nearest(starts.get(n.midi) || [], n.on + d);
      if (e !== null && Math.abs(e - (n.on + d)) <= tol) { ok++; dist += Math.abs(e - (n.on + d)); }
    }
    const key = ok * 1e6 - dist;
    if (bestKey === null || key > bestKey) { bestKey = key; bestD = d; }
  }
  const missing = [];
  const offsets = {};
  let matched = 0;
  for (const n of notes) {
    const e = nearest(starts.get(n.midi) || [], n.on + bestD);
    if (e !== null && Math.abs(e - (n.on + bestD)) <= tol) {
      matched++;
      const o = e - (n.on + bestD);
      offsets[o] = (offsets[o] || 0) + 1;
    } else missing.push({ midi: n.midi, on: n.on, expectedLit: n.on + bestD, nearestLit: e });
  }
  const orphans = [];
  let stretches = 0;
  for (const [m, st] of stretchesByMidi) {
    const noteStarts = notes.filter((n) => n.midi === m).map((n) => n.on + bestD);
    for (const s of st) {
      if (s.b - s.a + 1 < minFrames) continue;
      stretches++;
      const near = nearest(noteStarts, s.a);
      if (near === null || Math.abs(near - s.a) > tol) orphans.push({ midi: m, a: s.a, b: s.b });
    }
  }
  orphans.sort((x, y) => x.a - y.a || x.midi - y.midi);
  missing.sort((x, y) => x.on - y.on || x.midi - y.midi);
  return {
    delay: bestD, tol, notes: notes.length, matched, missing, offsets,
    stretches, stretchesWithNote: stretches - orphans.length, orphans,
    ok: missing.length === 0 && orphans.length === 0,
  };
}

// ---------------------------------------------------------------------------------------------
// Song assembly and MIDI writer
// ---------------------------------------------------------------------------------------------
const round3 = (v) => Math.round(v * 1000) / 1000;

// frameNotes: [{midi, hand, on, off}] in frames; barFrames: fractional frames
export function assembleSong({ title, artist, source, fps }, frameNotes, barFrames) {
  const sorted = [...frameNotes].sort((a, b) => a.on - b.on || a.midi - b.midi);
  const t0 = sorted.length ? sorted[0].on : 0;
  const notes = sorted.map((n) => ({
    midi: n.midi,
    hand: n.hand,
    start: round3((n.on - t0) / fps),
    dur: round3((n.off - n.on) / fps),
  }));
  const bars = barFrames.map((t) => round3((t - t0) / fps));
  const midis = notes.map((n) => n.midi);
  return {
    title, artist, source, fps, notes, bars,
    lowestMidi: midis.length ? Math.min(...midis) : null,
    highestMidi: midis.length ? Math.max(...midis) : null,
  };
}

// One note per line, so the file stays readable and diffable.
export function formatSong(song) {
  const head = ['title', 'artist', 'source', 'fps'].map((k) => `  ${JSON.stringify(k)}: ${JSON.stringify(song[k])}`);
  const notes = song.notes.map((n) => '    ' + JSON.stringify({ midi: n.midi, hand: n.hand, start: n.start, dur: n.dur }));
  return [
    '{',
    head.join(',\n') + ',',
    '  "notes": [',
    notes.join(',\n'),
    '  ],',
    `  "bars": ${JSON.stringify(song.bars)},`,
    `  "lowestMidi": ${JSON.stringify(song.lowestMidi)},`,
    `  "highestMidi": ${JSON.stringify(song.highestMidi)}`,
    '}',
    '',
  ].join('\n');
}

function vlq(n) {
  const bytes = [n & 0x7f];
  while ((n >>= 7) > 0) bytes.unshift((n & 0x7f) | 0x80);
  return bytes;
}

function trackChunk(events) {
  const body = Buffer.from(events);
  const head = Buffer.alloc(8);
  head.write('MTrk', 0, 'latin1');
  head.writeUInt32BE(body.length, 4);
  return Buffer.concat([head, body]);
}

// Standard MIDI file, format 1, two tracks: right hand then left hand. 480 ticks per quarter at a
// fixed tempo of 500000 us per quarter (120 bpm), so one second is 960 ticks. The tempo is written
// in the first track.
export function writeMidi(notes, { ticksPerQuarter = 480, microsPerQuarter = 500000, velocity = 80 } = {}) {
  const ticksPerSecond = (ticksPerQuarter * 1e6) / microsPerQuarter;
  const head = Buffer.alloc(14);
  head.write('MThd', 0, 'latin1');
  head.writeUInt32BE(6, 4);
  head.writeUInt16BE(1, 8);
  head.writeUInt16BE(2, 10);
  head.writeUInt16BE(ticksPerQuarter, 12);
  const tracks = [];
  [['R', 'Right hand', 0], ['L', 'Left hand', 1]].forEach(([hand, name, channel], idx) => {
    const ev = [];
    const evts = []; // {tick, order, midi}
    for (const n of notes) {
      if (n.hand !== hand) continue;
      const on = Math.round(n.start * ticksPerSecond);
      const off = Math.max(on + 1, Math.round((n.start + n.dur) * ticksPerSecond));
      evts.push({ tick: on, order: 1, midi: n.midi });
      evts.push({ tick: off, order: 0, midi: n.midi }); // off sorts before on at the same tick
    }
    evts.sort((a, b) => a.tick - b.tick || a.order - b.order || a.midi - b.midi);
    const nameBytes = [...Buffer.from(name, 'latin1')];
    ev.push(0, 0xff, 0x03, nameBytes.length, ...nameBytes);
    if (idx === 0) ev.push(0, 0xff, 0x51, 0x03, (microsPerQuarter >> 16) & 0xff, (microsPerQuarter >> 8) & 0xff, microsPerQuarter & 0xff);
    ev.push(0, 0xc0 | channel, 0); // piano
    let last = 0;
    for (const e of evts) {
      ev.push(...vlq(e.tick - last));
      last = e.tick;
      if (e.order === 1) ev.push(0x90 | channel, e.midi, velocity);
      else ev.push(0x80 | channel, e.midi, 0);
    }
    ev.push(0, 0xff, 0x2f, 0);
    tracks.push(trackChunk(ev));
  });
  return Buffer.concat([head, ...tracks]);
}

// ---------------------------------------------------------------------------------------------
// ffmpeg
// ---------------------------------------------------------------------------------------------
function runFfmpeg(args) {
  const child = spawn('ffmpeg', ['-hide_banner', '-nostdin', '-v', 'error', ...args], { stdio: ['ignore', 'pipe', 'pipe'] });
  let stderr = '';
  child.stderr.on('data', (d) => { if (stderr.length < 4000) stderr += d; });
  const closed = new Promise((res, rej) => {
    child.on('error', rej);
    child.on('close', (code) => (code === 0 ? res() : rej(new Error(`ffmpeg exited with ${code}: ${stderr.trim()}`))));
  });
  return { child, closed };
}

async function readFrames(child, closed, frameSize, onFrame) {
  const frame = Buffer.allocUnsafe(frameSize);
  let fill = 0;
  let n = 0;
  for await (const chunk of child.stdout) {
    let off = 0;
    while (off < chunk.length) {
      const take = Math.min(frameSize - fill, chunk.length - off);
      chunk.copy(frame, fill, off, off + take);
      fill += take;
      off += take;
      if (fill === frameSize) { onFrame(frame); fill = 0; n++; }
    }
  }
  await closed;
  if (fill !== 0) throw new Error('ffmpeg stopped in the middle of a frame');
  return n;
}

export async function probeVideo(videoPath) {
  const child = spawn('ffmpeg', ['-hide_banner', '-nostdin', '-i', 'file:' + videoPath], { stdio: ['ignore', 'ignore', 'pipe'] });
  let text = '';
  child.stderr.on('data', (d) => { text += d; });
  await new Promise((res, rej) => { child.on('error', rej); child.on('close', res); });
  const size = text.match(/Video:.*?, (\d{2,5})x(\d{2,5})/);
  const fps = text.match(/, (\d+(?:\.\d+)?) fps/);
  if (!size || !fps) throw new Error('could not read the video size and frame rate from ffmpeg:\n' + text.trim().slice(-600));
  return { width: Number(size[1]), height: Number(size[2]), fps: Number(fps[1]) };
}

// Two ffmpeg passes in parallel: (1) three 1-px rows per frame, (2) the bar-line strip.
// A 1-px crop only works after format=rgb24 and with exact=1.
export async function analyseVideo(videoPath, layout) {
  const input = 'file:' + videoPath;
  const rows = new RowAnalyser(layout);
  const strip = new StripAnalyser(layout);
  const r = layout.rows;
  const W = layout.width;
  const rowsFilter =
    'format=rgb24,split=3[a][b][c];' +
    `[a]crop=${W}:1:0:${r.notes}:exact=1[a1];` +
    `[b]crop=${W}:1:0:${r.blackKeys}:exact=1[b1];` +
    `[c]crop=${W}:1:0:${r.whiteKeys}:exact=1[c1];` +
    '[a1][b1][c1]vstack=inputs=3';
  const bs = layout.barStrip;
  const stripFilter = `format=rgb24,crop=${W}:${bs.height}:0:${bs.top}:exact=1,scale=${bs.columns}:${bs.height}:flags=neighbor`;
  const p1 = runFfmpeg(['-an', '-sn', '-i', input, '-vf', rowsFilter, '-f', 'rawvideo', '-pix_fmt', 'rgb24', 'pipe:1']);
  const p2 = runFfmpeg(['-an', '-sn', '-i', input, '-vf', stripFilter, '-f', 'rawvideo', '-pix_fmt', 'rgb24', 'pipe:1']);
  const [n1, n2] = await Promise.all([
    readFrames(p1.child, p1.closed, rows.frameSize, (f) => rows.push(f)),
    readFrames(p2.child, p2.closed, strip.frameSize, (f) => strip.push(f)),
  ]);
  if (n1 !== n2) throw new Error(`the two ffmpeg passes disagree on the frame count (${n1} vs ${n2})`);
  return { ...rows.finish(), ...strip.finish() };
}

// ---------------------------------------------------------------------------------------------
// CLI
// ---------------------------------------------------------------------------------------------
export const USAGE = `usage: node tools/import-song.mjs --video <path> --out <songs/name> --title <title> --artist <artist> --source <youtube id> [--layout <json file>]
  writes <out>.json and <out>.mid`;

const OPTIONS = ['video', 'out', 'title', 'artist', 'source', 'layout'];
const REQUIRED = ['video', 'out', 'title', 'artist', 'source'];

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
  for (const k of REQUIRED) if (args[k] === undefined) return { error: `missing --${k}` };
  return { args };
}

function range(notes) {
  if (!notes.length) return '-';
  const m = notes.map((n) => n.midi);
  return `${noteName(Math.min(...m))}..${noteName(Math.max(...m))}`;
}

async function main(argv) {
  const parsed = parseArgs(argv);
  if (parsed.error) {
    console.error(parsed.error + '\n' + USAGE);
    return 1;
  }
  const { args } = parsed;
  let layout = DEFAULT_LAYOUT;
  if (args.layout) layout = mergeLayout(DEFAULT_LAYOUT, JSON.parse(readFileSync(args.layout, 'utf8')));
  const video = resolve(args.video);
  const info = await probeVideo(video);
  if (info.width !== layout.width || info.height !== layout.height) {
    console.error(`the video is ${info.width}x${info.height} but the layout says ${layout.width}x${layout.height}; pass --layout with the right numbers`);
    return 2;
  }
  const res = await analyseVideo(video, layout);
  const fps = info.fps;

  // series -> notes, per key
  const frameNotes = [];
  let dropped = 0, bridged = 0, splits = 0;
  const litByMidi = new Map();
  res.keys.forEach((k, ki) => {
    const opts = { minFrames: layout.minStretchFrames, maxGap: layout.maxGap };
    if (k.black) Object.assign(opts, { levels: res.level[ki], valleyMax: Math.round(layout.valleyFrac * layout.blackNoteWidth), maxLead: layout.maxLeadFrames });
    else Object.assign(opts, { levels: res.span[ki], valleyMax: Math.round(layout.whiteValleyFrac * layout.whiteNoteWidth) });
    const r = seriesToNotes(res.state[ki], res.hold[ki], opts);
    for (const n of r.notes) frameNotes.push({ midi: k.midi, hand: n.hand, on: n.on, off: n.off });
    dropped += r.dropped.length;
    bridged += r.bridged;
    splits += r.splits;
    litByMidi.set(k.midi, res.lit[ki]);
  });
  frameNotes.sort((a, b) => a.on - b.on || a.midi - b.midi);

  const check = crossCheck(frameNotes, litByMidi, {
    tol: layout.crossCheckTolerance,
    minFrames: layout.minStretchFrames,
    delayRange: layout.delaySearch,
  });

  const song = assembleSong({ title: args.title, artist: args.artist, source: args.source, fps }, frameNotes, res.crossings);
  const out = resolve(args.out);
  mkdirSync(dirname(out), { recursive: true });
  writeFileSync(out + '.json', formatSong(song));
  writeFileSync(out + '.mid', writeMidi(song.notes));

  const R = song.notes.filter((n) => n.hand === 'R');
  const L = song.notes.filter((n) => n.hand === 'L');
  const name = (m) => noteName(m);
  const lines = [];
  lines.push(`video      ${info.width}x${info.height}, ${fps} fps, ${res.frames} frames`);
  lines.push(`notes      ${song.notes.length}  (right hand ${R.length}, left hand ${L.length})`);
  lines.push(`pitch      right hand ${range(R)}, left hand ${range(L)}  (song range ${song.notes.length ? name(song.lowestMidi) + '..' + name(song.highestMidi) : '-'})`);
  lines.push(`stretches  ${dropped} dropped as shorter than ${layout.minStretchFrames} frames; gaps bridged: ${bridged}; notes split at a rounded end touching the next start: ${splits}`);
  lines.push(`bar lines  ${song.bars.length}`);
  lines.push(`keyboard cross-check (rows ${layout.rows.blackKeys} and ${layout.rows.whiteKeys}, independent of notes row ${layout.rows.notes})`);
  lines.push(`  delay notes row -> key lit: ${check.delay} frames, tolerance +-${check.tol}`);
  lines.push(`  notes whose key lights on time: ${check.matched} / ${check.notes}   (offset from delay in frames -> count: ${JSON.stringify(check.offsets)})`);
  lines.push(`  lit stretches of ${layout.minStretchFrames}+ frames that belong to a note: ${check.stretchesWithNote} / ${check.stretches}`);
  for (const m of check.missing) lines.push(`  EXCEPTION note ${name(m.midi)} starts frame ${m.on}: key should light at frame ${m.expectedLit}, nearest lit start ${m.nearestLit}`);
  for (const o of check.orphans) lines.push(`  EXCEPTION lit stretch ${name(o.midi)} frames ${o.a}-${o.b} has no note`);
  lines.push(`  result: ${check.ok ? 'PASS' : 'FAIL'}`);
  lines.push(`wrote      ${args.out}.json and ${args.out}.mid`);
  console.log(lines.join('\n'));
  return check.ok ? 0 : 3;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  main(process.argv.slice(2)).then(
    (code) => process.exit(code),
    (err) => { console.error(err.message || err); process.exit(2); },
  );
}
