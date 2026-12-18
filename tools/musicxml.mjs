#!/usr/bin/env node
// Sheet music from a song file: writes a two-staff piano score as MusicXML 4.0 (partwise) and a
// steps file that ties each notated position back to real time, so the app can move a cursor
// through the score.
//
// usage: node tools/musicxml.mjs <song.json> --time <n/d> --fifths <-7..7>
//   writes <song>.musicxml and <song>.sheet.json next to the song file
// exit 0 done; 1 bad arguments; 2 error; 3 written, but a self-check failed
//
// Method, in sixteenths throughout:
// 1. Grid. A normal bar holds 16*n/d sixteenths. Each bar's count is its duration divided by the local
//    sixteenth (the median duration of the normal bars within WINDOW bars either side, divided by the
//    normal count), rounded; so slow tempo drift does not change the count. Positions inside a bar are
//    spaced evenly between its two bar lines. A bar with another count gets its own time signature.
// 2. Quantise. A note start snaps to the nearest sixteenth position of the whole piece; its length to
//    a whole number of the start bar's sixteenths, at least 1.
// 3. One voice per hand. Notes of a hand on the same position form a chord; a written length ends no
//    later than the next start in that hand (and the end of the score); chord members share the
//    shortest length. A quick ornament (a short note that starts GRACE_LEAD or more before another
//    pitch of its hand on the same position) is a grace note before that position's note or chord.
// 4. Trim. Bars before the first note start are dropped, and bars after the one where the last written
//    note ends; the score and the steps file count from the first kept bar.
// 5. Notation. Lengths are split at bar lines, and a piece that is not one note value is split
//    largest value first, without crossing a beat inside the bar unless the piece starts and ends on
//    a beat. Pieces of one note are tied. Gaps become rests the same way; a gap filling a bar is a
//    whole-bar rest.
// Right hand on staff 1 (treble clef), left hand on staff 2 (bass clef). Node built-ins only.
import { readFileSync, writeFileSync } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

export const DIVISIONS = 4; // MusicXML divisions per quarter: one division is one sixteenth
export const WINDOW = 4; // bars either side whose durations give a bar's local sixteenth
export const VALUES = [16, 12, 8, 6, 4, 3, 2, 1]; // note values in sixteenths, largest first
export const GRACE_LEAD = 0.04; // s: an ornament starts at least this long before the note it leads into
export const GRACE_MAX_DUR = 0.15; // s: and lasts less than this
const NOTE_TYPE = new Map([
  [1, ['16th', 0]], [2, ['eighth', 0]], [3, ['eighth', 1]], [4, ['quarter', 0]],
  [6, ['quarter', 1]], [8, ['half', 0]], [12, ['half', 1]], [16, ['whole', 0]],
]);
const VOICE = { 1: '1', 2: '5' }; // staff -> MusicXML voice (piano scores number the lower staff's voice 5)
const SHARP_NAMES = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'];
const FLAT_NAMES = ['C', 'Db', 'D', 'Eb', 'E', 'F', 'Gb', 'G', 'Ab', 'A', 'Bb', 'B'];
const SHARP_ORDER = 'FCGDAEB';
const FLAT_ORDER = 'BEADGCF';
const ACCIDENTAL = { 1: 'sharp', [-1]: 'flat', 0: 'natural' };

// ---------------------------------------------------------------------------------------------
// Time signatures, beats, pitch spelling
// ---------------------------------------------------------------------------------------------

// "n/d" -> { n, d }, or null when it is not a usable time signature.
export function parseTime(text) {
  const m = /^(\d{1,2})\/(\d{1,2})$/.exec(text ?? '');
  if (!m) return null;
  const n = Number(m[1]), d = Number(m[2]);
  if (n < 1 || ![2, 4, 8, 16].includes(d)) return null;
  return { n, d };
}

export const timeText = (t) => `${t.n}/${t.d}`;
export const sixteenthsPerBar = (t) => (16 * t.n) / t.d;

// Signature for a bar of `count` sixteenths: x/4 when divisible by 4, else x/8 when even, else x/16.
export function timeForCount(count) {
  if (count % 4 === 0) return { n: count / 4, d: 4 };
  if (count % 2 === 0) return { n: count / 2, d: 8 };
  return { n: count, d: 16 };
}

// Beat length in sixteenths: compound meters (6/8, 9/8, 12/8, 6/16 ...) beat in dotted values,
// everything else in the denominator's value.
export function beatOf(t) {
  if (t.n % 3 === 0 && t.n > 3 && (t.d === 8 || t.d === 16)) return (3 * 16) / t.d;
  return 16 / t.d;
}

// Alteration the key signature gives a step: +1, -1 or 0.
export function keyAlter(step, fifths) {
  if (fifths > 0 && SHARP_ORDER.slice(0, fifths).includes(step)) return 1;
  if (fifths < 0 && FLAT_ORDER.slice(0, -fifths).includes(step)) return -1;
  return 0;
}

// MIDI number -> { step, alter, octave }: sharps when fifths >= 0, flats otherwise.
export function spellPitch(midi, fifths) {
  const name = (fifths >= 0 ? SHARP_NAMES : FLAT_NAMES)[midi % 12];
  const alter = name.length === 1 ? 0 : name[1] === '#' ? 1 : -1;
  return { step: name[0], alter, octave: Math.floor(midi / 12) - 1 };
}

const pitchName = (midi, fifths) => {
  const p = spellPitch(midi, fifths);
  return p.step + (p.alter === 1 ? '#' : p.alter === -1 ? 'b' : '') + p.octave;
};

// ---------------------------------------------------------------------------------------------
// 1. Grid
// ---------------------------------------------------------------------------------------------

function median(values) {
  const s = [...values].sort((a, b) => a - b);
  const k = s.length >> 1;
  return s.length % 2 ? s[k] : (s[k - 1] + s[k]) / 2;
}

// bars: bar-line times in seconds; time: the normal signature. Returns the measures and the time of
// every sixteenth position.
export function buildGrid(bars, time) {
  if (!Array.isArray(bars) || bars.length < 2) throw new Error('the song needs at least two bar lines');
  const normal = sixteenthsPerBar(time);
  const durs = bars.slice(1).map((b, i) => b - bars[i]);
  if (durs.some((d) => !(d > 0))) throw new Error('bar lines must be strictly increasing');
  const measures = [];
  let start16 = 0;
  durs.forEach((dur, i) => {
    const near = durs.slice(Math.max(0, i - WINDOW), i + WINDOW + 1);
    const rough = median(near) / normal;
    const normals = near.filter((d) => Math.round(d / rough) === normal);
    const local16 = (normals.length ? median(normals) : median(near)) / normal;
    const length16 = Math.max(1, Math.round(dur / local16));
    const t = length16 === normal ? time : timeForCount(length16);
    measures.push({
      index: i + 1, start16, length16, startTime: bars[i], endTime: bars[i + 1],
      step: dur / length16, local16, time: t, beat: beatOf(t), unusual: length16 !== normal,
    });
    start16 += length16;
  });
  const total = start16;
  const times = new Float64Array(total);
  const measureAt = new Int32Array(total);
  for (const m of measures) {
    for (let k = 0; k < m.length16; k++) {
      times[m.start16 + k] = m.startTime + k * m.step;
      measureAt[m.start16 + k] = m.index - 1;
    }
  }
  return { time, normal, measures, total, times, measureAt, endTime: bars[bars.length - 1] };
}

// Nearest sixteenth position (0 .. total-1) to time t; a tie goes to the earlier position.
export function snapPosition(grid, t) {
  const { times, total } = grid;
  let lo = 0, hi = total - 1;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (times[mid] < t) lo = mid + 1;
    else hi = mid;
  }
  if (lo > 0 && t - times[lo - 1] <= times[lo] - t) return lo - 1;
  return lo;
}

// ---------------------------------------------------------------------------------------------
// 2. Quantise, 3. one voice per hand
// ---------------------------------------------------------------------------------------------

export function quantise(notes, grid) {
  return notes.map((n, index) => {
    if (n.hand !== 'R' && n.hand !== 'L') throw new Error(`note ${index}: hand must be "R" or "L"`);
    const pos = snapPosition(grid, n.start);
    const at = grid.times[pos];
    const m = grid.measures[grid.measureAt[pos]];
    const len = Math.max(1, Math.round(n.dur / m.step));
    // half the gap between the snapped position and its neighbour on the note's side
    let gap;
    if (n.start >= at) gap = (pos + 1 < grid.total ? grid.times[pos + 1] : grid.endTime) - at;
    else gap = pos > 0 ? at - grid.times[pos - 1] : m.step;
    const moved = Math.abs(n.start - at);
    return { index, hand: n.hand, midi: n.midi, start: n.start, dur: n.dur, pos, len, moved, far: moved > gap / 2 + 1e-9 };
  });
}

// Quick ornaments: a note is one when another pitch of its hand snaps to the same position, starting
// GRACE_LEAD or more after it, and the note lasts less than GRACE_MAX_DUR. Returns their song indexes.
export function findGraces(q) {
  const groups = new Map();
  for (const x of q) {
    const k = x.hand + x.pos;
    if (!groups.has(k)) groups.set(k, []);
    groups.get(k).push(x);
  }
  const graces = new Set();
  for (const xs of groups.values()) {
    for (const a of xs) {
      if (!(a.dur < GRACE_MAX_DUR)) continue;
      if (xs.some((b) => b.midi !== a.midi && b.start - a.start >= GRACE_LEAD - 1e-9)) graces.add(a.index);
    }
  }
  return graces;
}

// Per hand: events { pos, len, notes: [song indexes, low to high], graces: [song indexes, in start
// order] } with written lengths. total: the score's length in sixteenths (Infinity: no end cut).
export function voices(q, total, graces = new Set()) {
  const shortened = new Set();
  const endCut = new Set();
  const out = { R: [], L: [] };
  for (const hand of ['R', 'L']) {
    const own = q.filter((x) => x.hand === hand && !graces.has(x.index)).sort((a, b) => a.pos - b.pos || a.midi - b.midi || a.index - b.index);
    const ornaments = q.filter((x) => x.hand === hand && graces.has(x.index)).sort((a, b) => a.start - b.start || a.midi - b.midi || a.index - b.index);
    const chords = [];
    for (const x of own) {
      if (chords.length && chords[chords.length - 1].pos === x.pos) chords[chords.length - 1].members.push(x);
      else chords.push({ pos: x.pos, members: [x] });
    }
    chords.forEach((c, k) => {
      const next = k + 1 < chords.length ? chords[k + 1].pos : Infinity;
      const cut = c.members.map((x) => Math.min(x.pos + x.len, next) - x.pos);
      const w = Math.min(...cut);
      const len = Math.min(w, total - c.pos);
      for (const x of c.members) {
        if (w < x.len) shortened.add(x.index);
        else if (len < x.len) endCut.add(x.index);
      }
      const lead = ornaments.filter((x) => x.pos === c.pos).map((x) => x.index);
      out[hand].push({ pos: c.pos, len, notes: c.members.map((x) => x.index), graces: lead });
    });
  }
  return { R: out.R, L: out.L, shortened, endCut };
}

// Keeps measures firstMi..lastMi (0-based) and renumbers them from 1, positions from 0.
export function trimGrid(grid, firstMi, lastMi) {
  const kept = grid.measures.slice(firstMi, lastMi + 1);
  const offset = kept[0].start16;
  const measures = kept.map((m, k) => ({ ...m, index: k + 1, start16: m.start16 - offset }));
  const total = measures.reduce((a, m) => a + m.length16, 0);
  const measureAt = grid.measureAt.slice(offset, offset + total).map((mi) => mi - firstMi);
  return {
    ...grid, measures, total, times: grid.times.slice(offset, offset + total), measureAt,
    endTime: kept[kept.length - 1].endTime, offset, dropped: { before: firstMi, after: grid.measures.length - 1 - lastMi },
  };
}

// ---------------------------------------------------------------------------------------------
// 4. Notation: splitting lengths into note values
// ---------------------------------------------------------------------------------------------

// A piece of r sixteenths starting p sixteenths into a bar, inside that bar -> note values.
export function splitValues(p, r, beat) {
  if (VALUES.includes(r)) return [r];
  const out = [];
  while (r > 0) {
    for (const v of VALUES) {
      if (v > r) continue;
      const e = p + v;
      const crosses = (Math.floor(p / beat) + 1) * beat < e;
      if (crosses && !(p % beat === 0 && e % beat === 0)) continue;
      out.push(v);
      p = e;
      r -= v;
      break;
    }
  }
  return out;
}

// One staff: items per measure. An item is a written note, chord or rest:
// { pos, len, rest, whole, notes, graces, first, tieStart, tieStop }; graces only on a note's first piece.
function staffItems(events, grid, stats) {
  const items = grid.measures.map(() => []);
  const span = (pos, len, ev) => {
    const pieces = [];
    const end = pos + len;
    let p = pos;
    while (p < end) {
      const m = grid.measures[grid.measureAt[p]];
      const mEnd = m.start16 + m.length16;
      const pe = Math.min(end, mEnd);
      if (!ev && p === m.start16 && pe === mEnd) pieces.push({ mi: m.index - 1, pos: p, len: pe - p, whole: true });
      else {
        let q = p;
        for (const v of splitValues(p - m.start16, pe - p, m.beat)) {
          pieces.push({ mi: m.index - 1, pos: q, len: v, whole: false });
          q += v;
        }
      }
      p = pe;
    }
    pieces.forEach((pc, k) => {
      items[pc.mi].push({
        pos: pc.pos, len: pc.len, whole: pc.whole, rest: !ev, notes: ev ? ev.notes : [],
        graces: ev && k === 0 ? ev.graces ?? [] : [],
        first: k === 0, tieStart: !!ev && k < pieces.length - 1, tieStop: !!ev && k > 0,
      });
    });
    if (ev && pieces.length > 1) stats.tied += ev.notes.length;
  };
  let cur = 0;
  for (const ev of events) {
    if (ev.pos > cur) span(cur, ev.pos - cur, null);
    span(ev.pos, ev.len, ev);
    cur = ev.pos + ev.len;
  }
  if (cur < grid.total) span(cur, grid.total - cur, null);
  return items;
}

// Beams per item (index -> [[level, value], ...]): eighths and sixteenths inside one beat, two or more in a row.
function beams(list, m) {
  const out = new Map();
  const beamable = (it) => !it.rest && it.len <= 3;
  const beatIndex = (it) => {
    const a = Math.floor((it.pos - m.start16) / m.beat);
    const b = Math.floor((it.pos + it.len - 1 - m.start16) / m.beat);
    return a === b ? a : null;
  };
  let i = 0;
  while (i < list.length) {
    const b = beamable(list[i]) ? beatIndex(list[i]) : null;
    if (b === null) { i++; continue; }
    let j = i + 1;
    while (j < list.length && beamable(list[j]) && beatIndex(list[j]) === b) j++;
    if (j - i >= 2) {
      const group = list.slice(i, j);
      group.forEach((it, k) => {
        const lv = [[1, k === 0 ? 'begin' : k === group.length - 1 ? 'end' : 'continue']];
        if (it.len === 1) {
          const left = k > 0 && group[k - 1].len === 1;
          const right = k < group.length - 1 && group[k + 1].len === 1;
          lv.push([2, left && right ? 'continue' : left ? 'end' : right ? 'begin' : k > 0 ? 'backward hook' : 'forward hook']);
        }
        out.set(i + k, lv);
      });
    }
    i = j;
  }
  return out;
}

// ---------------------------------------------------------------------------------------------
// 5. Score
// ---------------------------------------------------------------------------------------------

const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&apos;');

function noteXml(lines, it, staff, extra) {
  const ind = '      ';
  const [type, dots] = NOTE_TYPE.get(it.len) ?? [null, 0];
  lines.push('    <note>');
  if (extra.chord) lines.push(ind + '<chord/>');
  if (it.rest) lines.push(ind + (it.whole ? '<rest measure="yes"/>' : '<rest/>'));
  else {
    const p = extra.pitch;
    lines.push(ind + '<pitch>');
    lines.push(ind + `  <step>${p.step}</step>`);
    if (p.alter) lines.push(ind + `  <alter>${p.alter}</alter>`);
    lines.push(ind + `  <octave>${p.octave}</octave>`);
    lines.push(ind + '</pitch>');
  }
  lines.push(ind + `<duration>${it.len}</duration>`);
  if (it.tieStop) lines.push(ind + '<tie type="stop"/>');
  if (it.tieStart) lines.push(ind + '<tie type="start"/>');
  lines.push(ind + `<voice>${VOICE[staff]}</voice>`);
  if (!it.whole) {
    lines.push(ind + `<type>${type}</type>`);
    for (let k = 0; k < dots; k++) lines.push(ind + '<dot/>');
  }
  if (extra.accidental) lines.push(ind + `<accidental>${extra.accidental}</accidental>`);
  lines.push(ind + `<staff>${staff}</staff>`);
  for (const [level, value] of extra.beams ?? []) lines.push(ind + `<beam number="${level}">${value}</beam>`);
  const notations = [];
  if (it.tieStop) notations.push('<tied type="stop"/>');
  if (it.tieStart) notations.push('<tied type="start"/>');
  if (extra.finger) notations.push(`<technical><fingering>${extra.finger}</fingering></technical>`);
  if (notations.length) {
    lines.push(ind + '<notations>');
    for (const n of notations) lines.push(ind + '  ' + n);
    lines.push(ind + '</notations>');
  }
  lines.push('    </note>');
}

// A grace note: slashed eighth, no duration, written just before the note or chord it leads into.
function graceXml(lines, staff, pitch, accidental, finger) {
  const ind = '      ';
  lines.push('    <note>');
  lines.push(ind + '<grace slash="yes"/>');
  lines.push(ind + '<pitch>');
  lines.push(ind + `  <step>${pitch.step}</step>`);
  if (pitch.alter) lines.push(ind + `  <alter>${pitch.alter}</alter>`);
  lines.push(ind + `  <octave>${pitch.octave}</octave>`);
  lines.push(ind + '</pitch>');
  lines.push(ind + `<voice>${VOICE[staff]}</voice>`);
  lines.push(ind + '<type>eighth</type>');
  if (accidental) lines.push(ind + `<accidental>${accidental}</accidental>`);
  lines.push(ind + `<staff>${staff}</staff>`);
  if (finger) lines.push(ind + '<notations>', ind + `  <technical><fingering>${finger}</fingering></technical>`, ind + '</notations>');
  lines.push('    </note>');
}

const fingerOf = (n) => (Number.isInteger(n.finger) && n.finger >= 1 && n.finger <= 5 ? n.finger : null);

function staffXml(lines, list, m, staff, song, fifths) {
  const accState = new Map(); // "F4" -> alteration in force in this bar and staff
  // spelling of one written pitch, with the accidental it needs here (a tied continuation never shows one)
  const spell = (midi, continuation) => {
    const pitch = spellPitch(midi, fifths);
    const key = pitch.step + pitch.octave;
    const inForce = accState.has(key) ? accState.get(key) : keyAlter(pitch.step, fifths);
    let accidental = null;
    if (!continuation && pitch.alter !== inForce) {
      accidental = ACCIDENTAL[pitch.alter];
      accState.set(key, pitch.alter);
    }
    return { pitch, accidental };
  };
  const beamMap = beams(list, m);
  list.forEach((it, i) => {
    if (it.rest) { noteXml(lines, it, staff, {}); return; }
    for (const idx of it.graces) {
      const { pitch, accidental } = spell(song.notes[idx].midi, false);
      graceXml(lines, staff, pitch, accidental, fingerOf(song.notes[idx]));
    }
    it.notes.forEach((idx, k) => {
      const n = song.notes[idx];
      const { pitch, accidental } = spell(n.midi, it.tieStop);
      const finger = it.first ? fingerOf(n) : null;
      noteXml(lines, it, staff, { chord: k > 0, pitch, accidental, finger, beams: k === 0 ? beamMap.get(i) : null });
    });
  });
}

// Bars kept: from the bar of the first note start to the bar where the last written note ends.
function keptRange(grid, q, graces) {
  const rough = voices(q, Infinity, graces);
  const events = [...rough.R, ...rough.L];
  if (!events.length) return [0, grid.measures.length - 1];
  const first = Math.min(...events.map((e) => e.pos));
  const lastEnd = Math.min(grid.total, Math.max(...events.map((e) => e.pos + e.len)));
  return [grid.measureAt[first], grid.measureAt[lastEnd - 1]];
}

export function buildScore(song, { time, fifths }) {
  const full = buildGrid(song.bars, time);
  const q0 = quantise(song.notes, full);
  const graces = findGraces(q0);
  const grid = trimGrid(full, ...keptRange(full, q0, graces));
  const q = q0.map((x) => ({ ...x, pos: x.pos - grid.offset }));
  const v = voices(q, grid.total, graces);
  const stats = { tied: 0, graces: graces.size, dropped: grid.dropped, fullBars: full.measures.length };
  const staves = { 1: staffItems(v.R, grid, stats), 2: staffItems(v.L, grid, stats) };
  const tempo = Math.round(60 / (4 * grid.measures[0].local16));

  const lines = [];
  lines.push('<?xml version="1.0" encoding="UTF-8" standalone="no"?>');
  lines.push('<!DOCTYPE score-partwise PUBLIC "-//Recordare//DTD MusicXML 4.0 Partwise//EN" "http://www.musicxml.org/dtds/partwise.dtd">');
  lines.push('<score-partwise version="4.0">');
  lines.push('  <work>');
  lines.push(`    <work-title>${esc(song.title ?? '')}</work-title>`);
  lines.push('  </work>');
  lines.push('  <identification>');
  lines.push(`    <creator type="composer">${esc(song.artist ?? '')}</creator>`);
  lines.push('    <encoding>');
  lines.push('      <software>tools/musicxml.mjs</software>');
  lines.push('    </encoding>');
  lines.push('  </identification>');
  lines.push('  <part-list>');
  lines.push('    <score-part id="P1">');
  lines.push('      <part-name>Piano</part-name>');
  lines.push('    </score-part>');
  lines.push('  </part-list>');
  lines.push('  <part id="P1">');
  let prevTime = null;
  for (const m of grid.measures) {
    lines.push(`  <measure number="${m.index}">`);
    const tText = timeText(m.time);
    const timeLines = [
      '      <time>', `        <beats>${m.time.n}</beats>`, `        <beat-type>${m.time.d}</beat-type>`, '      </time>',
    ];
    if (m.index === 1) {
      lines.push('    <attributes>');
      lines.push(`      <divisions>${DIVISIONS}</divisions>`);
      lines.push('      <key>', `        <fifths>${fifths}</fifths>`, '      </key>');
      lines.push(...timeLines);
      lines.push('      <staves>2</staves>');
      lines.push('      <clef number="1">', '        <sign>G</sign>', '        <line>2</line>', '      </clef>');
      lines.push('      <clef number="2">', '        <sign>F</sign>', '        <line>4</line>', '      </clef>');
      lines.push('    </attributes>');
      lines.push('    <direction placement="above">');
      lines.push('      <direction-type>');
      lines.push('        <metronome>', '          <beat-unit>quarter</beat-unit>', `          <per-minute>${tempo}</per-minute>`, '        </metronome>');
      lines.push('      </direction-type>');
      lines.push('      <staff>1</staff>');
      lines.push(`      <sound tempo="${tempo}"/>`);
      lines.push('    </direction>');
    } else if (tText !== prevTime) {
      lines.push('    <attributes>', ...timeLines, '    </attributes>');
    }
    prevTime = tText;
    staffXml(lines, staves[1][m.index - 1], m, 1, song, fifths);
    lines.push('    <backup>', `      <duration>${m.length16}</duration>`, '    </backup>');
    staffXml(lines, staves[2][m.index - 1], m, 2, song, fifths);
    lines.push('  </measure>');
  }
  lines.push('  </part>');
  lines.push('</score-partwise>');
  lines.push('');
  const xml = lines.join('\n');

  // steps: one per position with a note start (either hand)
  const byPos = new Map();
  for (const x of q) {
    if (!byPos.has(x.pos)) byPos.set(x.pos, []);
    byPos.get(x.pos).push(x);
  }
  const steps = [...byPos.keys()].sort((a, b) => a - b).map((pos) => {
    const xs = byPos.get(pos);
    return {
      pos16: pos, measure: grid.measureAt[pos] + 1,
      time: Math.min(...xs.map((x) => x.start)), notes: xs.map((x) => x.index).sort((a, b) => a - b),
      grace: xs.filter((x) => graces.has(x.index)).map((x) => x.index).sort((a, b) => a - b),
    };
  });
  const sheet = {
    time: timeText(time), fifths,
    measures: grid.measures.map((m) => ({ index: m.index, start16: m.start16, length16: m.length16, startTime: m.startTime })),
    steps,
  };

  const checks = selfChecks({ song, grid, q, xml, sheet, staves });
  return { xml, sheet, grid, q, voices: v, staves, stats: { ...stats, tempo }, checks };
}

export function formatSheet(sheet) {
  return [
    '{',
    `  "time": ${JSON.stringify(sheet.time)},`,
    `  "fifths": ${JSON.stringify(sheet.fifths)},`,
    '  "measures": [',
    sheet.measures.map((m) => '    ' + JSON.stringify(m)).join(',\n'),
    '  ],',
    '  "steps": [',
    sheet.steps.map((s) => '    ' + JSON.stringify(s)).join(',\n'),
    '  ]',
    '}',
    '',
  ].join('\n');
}

// ---------------------------------------------------------------------------------------------
// Reading the written score back, and the self-checks
// ---------------------------------------------------------------------------------------------

// Minimal reader for the MusicXML this tool writes: measures with their notes and backups.
export function readScore(xml) {
  const measures = [];
  for (const mm of xml.matchAll(/<measure number="(\d+)">([\s\S]*?)<\/measure>/g)) {
    const body = mm[2];
    const time = /<time>\s*<beats>(\d+)<\/beats>\s*<beat-type>(\d+)<\/beat-type>\s*<\/time>/.exec(body);
    const out = { number: Number(mm[1]), time: time ? `${time[1]}/${time[2]}` : null, notes: [], backups: [] };
    for (const e of body.matchAll(/<note>([\s\S]*?)<\/note>|<backup>\s*<duration>(\d+)<\/duration>\s*<\/backup>/g)) {
      if (e[2] !== undefined) { out.backups.push(Number(e[2])); continue; }
      const n = e[1];
      const get = (tag) => { const r = new RegExp(`<${tag}>([^<]*)</${tag}>`).exec(n); return r ? r[1] : null; };
      out.notes.push({
        grace: n.includes('<grace'),
        chord: n.includes('<chord/>'),
        rest: n.includes('<rest'),
        measureRest: n.includes('<rest measure="yes"/>'),
        step: get('step'), alter: get('alter') === null ? 0 : Number(get('alter')), octave: get('octave') === null ? null : Number(get('octave')),
        duration: get('duration') === null ? null : Number(get('duration')),
        tieStart: n.includes('<tie type="start"/>'), tieStop: n.includes('<tie type="stop"/>'),
        type: get('type'), dots: (n.match(/<dot\/>/g) || []).length,
        accidental: get('accidental'), staff: Number(get('staff')), voice: get('voice'),
        fingering: get('fingering') === null ? null : Number(get('fingering')),
        beams: [...n.matchAll(/<beam number="(\d)">([^<]*)<\/beam>/g)].map((b) => [Number(b[1]), b[2]]),
      });
    }
    measures.push(out);
  }
  return measures;
}

export function selfChecks({ song, grid, q, xml, sheet, staves }) {
  const checks = [];
  // measure lengths, read back from the written XML
  const read = readScore(xml);
  const badMeasures = [];
  if (read.length !== grid.measures.length) badMeasures.push(`${read.length} measures written, ${grid.measures.length} expected`);
  read.forEach((m, i) => {
    const want = grid.measures[i]?.length16;
    const sums = { 1: 0, 2: 0 };
    for (const n of m.notes) if (!n.chord && !n.grace) sums[n.staff] = (sums[n.staff] ?? 0) + n.duration;
    if (sums[1] !== want || sums[2] !== want || m.backups.length !== 1 || m.backups[0] !== want) {
      badMeasures.push(`bar ${m.number}: staff 1 = ${sums[1]}, staff 2 = ${sums[2]}, backup = ${m.backups.join(',')}, bar = ${want}`);
    }
  });
  checks.push({ name: 'every bar adds up on both staves', ok: badMeasures.length === 0, detail: badMeasures });

  // every song note in exactly one step
  const inSteps = new Array(song.notes.length).fill(0);
  for (const s of sheet.steps) for (const i of s.notes) inSteps[i]++;
  const stepBad = inSteps.map((c, i) => (c === 1 ? null : `note ${i} in ${c} steps`)).filter(Boolean);
  checks.push({ name: 'every note in exactly one step', ok: stepBad.length === 0, detail: stepBad });

  // every song note written exactly once as a note that is not a tied continuation (grace notes included)
  const written = new Array(song.notes.length).fill(0);
  for (const staff of [1, 2]) {
    for (const list of staves[staff]) {
      for (const it of list) if (!it.rest && !it.tieStop) for (const i of [...it.graces, ...it.notes]) written[i]++;
    }
  }
  const heads = read.reduce((a, m) => a + m.notes.filter((n) => !n.rest && !n.tieStop).length, 0);
  const writeBad = written.map((c, i) => (c === 1 ? null : `note ${i} written ${c} times`)).filter(Boolean);
  if (heads !== song.notes.length) writeBad.push(`${heads} note heads in the XML, ${song.notes.length} notes in the song`);
  checks.push({ name: 'every note written once (not counting tied continuations)', ok: writeBad.length === 0, detail: writeBad });

  // snap distance: notes further than half a sixteenth from their position are listed (not a failure)
  const far = q.filter((x) => x.far).map((x) => {
    const m = grid.measureAt[x.pos] + 1;
    return `note ${x.index} (${x.hand} ${pitchName(x.midi, 0)}) at ${x.start.toFixed(3)} s moved ${(x.moved * 1000).toFixed(0)} ms to bar ${m}, sixteenth ${x.pos - grid.measures[m - 1].start16 + 1}`;
  });
  checks.push({ name: 'note starts within half a sixteenth of their position', ok: true, detail: far, listed: true });
  return checks;
}

// ---------------------------------------------------------------------------------------------
// CLI
// ---------------------------------------------------------------------------------------------

export const USAGE = `usage: node tools/musicxml.mjs <song.json> --time <n/d> --fifths <-7..7>
  writes <song>.musicxml and <song>.sheet.json next to the song file`;

export function parseArgs(argv) {
  let song = null, time = null, fifths = null;
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--time' || a === '--fifths') {
      const v = argv[i + 1];
      if (v === undefined) return { error: `missing value for ${a}` };
      i++;
      if (a === '--time') {
        time = parseTime(v);
        if (!time) return { error: `bad --time: ${v}` };
      } else {
        if (!/^[+-]?\d+$/.test(v) || Math.abs(Number(v)) > 7) return { error: `bad --fifths: ${v}` };
        fifths = Number(v);
      }
    } else if (a.startsWith('-') || song !== null) return { error: `unknown argument: ${a}` };
    else song = a;
  }
  if (song === null) return { error: 'missing <song.json>' };
  if (time === null) return { error: 'missing --time' };
  if (fifths === null) return { error: 'missing --fifths' };
  return { args: { song, time, fifths } };
}

export function outputPaths(songPath) {
  const base = basename(songPath).replace(/\.json$/i, '');
  return { xml: join(dirname(songPath), base + '.musicxml'), sheet: join(dirname(songPath), base + '.sheet.json') };
}

export function summary(song, res, paths) {
  const { grid, q, voices: v, stats, checks } = res;
  const lines = [];
  const unusual = grid.measures.filter((m) => m.unusual);
  lines.push(`song       ${song.title} - ${song.artist}: ${song.notes.length} notes`);
  lines.push(`bars       ${grid.measures.length} in ${timeText(grid.time)} (${grid.normal} sixteenths each), ${grid.total} sixteenths, tempo ${stats.tempo} quarter notes per minute`);
  lines.push(`trimmed    ${stats.fullBars} bars between the bar lines; dropped ${stats.dropped.before} before the first note start and ${stats.dropped.after} after the last note end`);
  lines.push(`unusual    ${unusual.length}${unusual.length ? ': ' + unusual.map((m) => `bar ${m.index} = ${m.length16} sixteenths (${timeText(m.time)})`).join(', ') : ''}`);
  const moved = q.map((x) => x.moved);
  const mean = moved.length ? moved.reduce((a, b) => a + b, 0) / moved.length : 0;
  const worstAt = moved.indexOf(Math.max(...moved));
  lines.push(`snapping   note starts moved: mean ${(mean * 1000).toFixed(1)} ms, worst ${moved.length ? (moved[worstAt] * 1000).toFixed(1) : '0.0'} ms${worstAt >= 0 ? ` (note ${worstAt})` : ''}`);
  lines.push(`rule 3     notes shortened to end at the next start in their hand: ${v.shortened.size}; cut at the end of the score: ${v.endCut.size}`);
  lines.push(`ties       notes split into tied notes: ${stats.tied}`);
  const graceBars = [];
  let graceCount = 0;
  for (const staff of [1, 2]) {
    res.staves[staff].forEach((list, mi) => {
      for (const it of list) if (it.graces.length) { graceCount += it.graces.length; graceBars.push(mi + 1); }
    });
  }
  const barsText = [...new Set(graceBars)].sort((a, b) => a - b).join(', ');
  lines.push(`grace      notes written as grace notes: ${graceCount}${graceCount ? ` (bars ${barsText})` : ''}`);
  for (const c of checks) {
    lines.push(`self-check ${c.name}: ${c.ok ? 'PASS' : 'FAIL'}${c.listed ? ` (${c.detail.length} listed)` : ''}`);
    for (const d of c.detail.slice(0, 20)) lines.push(`  ${c.listed ? 'listed' : 'FAIL'}: ${d}`);
    if (c.detail.length > 20) lines.push(`  ... ${c.detail.length - 20} more`);
  }
  if (paths) lines.push(`wrote      ${paths.xml} and ${paths.sheet}`);
  return lines.join('\n');
}

export function main(argv) {
  const parsed = parseArgs(argv);
  if (parsed.error) {
    console.error(parsed.error + '\n' + USAGE);
    return 1;
  }
  const { song: songPath, time, fifths } = parsed.args;
  const song = JSON.parse(readFileSync(songPath, 'utf8'));
  const res = buildScore(song, { time, fifths });
  const paths = outputPaths(songPath);
  writeFileSync(paths.xml, res.xml);
  writeFileSync(paths.sheet, formatSheet(res.sheet));
  console.log(summary(song, res, paths));
  return res.checks.every((c) => c.ok) ? 0 : 3;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  let code;
  try {
    code = main(process.argv.slice(2));
  } catch (err) {
    console.error(err.message || err);
    code = 2;
  }
  process.exit(code);
}
