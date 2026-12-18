// Unit tests for the sheet-music writer. Small made-up songs only.
// run: node --test tools/musicxml.test.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  beatOf, buildGrid, buildScore, formatSheet, keyAlter, parseArgs, parseTime, readScore, selfChecks, snapPosition,
  spellPitch, splitValues, timeForCount,
} from './musicxml.mjs';

const SCRIPT = fileURLToPath(new URL('./musicxml.mjs', import.meta.url));
const S16 = 0.25; // seconds per sixteenth in the test songs: 60 quarter notes per minute
const T44 = { n: 4, d: 4 };
const T68 = { n: 6, d: 8 };

// barLens: sixteenths per bar. notes: [hand, midi, pos16, len16, finger?]. Like the tutorial videos, a note
// is released a little before its written end and the first bar line sits just before the first note.
function makeSong({ barLens = [16], notes = [], title = 'Test Song', artist = 'Someone' } = {}) {
  const bars = [-0.02];
  for (const l of barLens) bars.push(Math.round((bars[bars.length - 1] + l * S16) * 1000) / 1000);
  const list = notes.map(([hand, midi, pos, len, finger]) => {
    const n = { midi, hand, start: pos * S16, dur: len * S16 - 0.03 };
    if (finger !== undefined) n.finger = finger;
    return n;
  });
  return { title, artist, source: 'x', fps: 60, notes: list, bars, lowestMidi: 0, highestMidi: 127 };
}

const score = (song, time = T44, fifths = 0) => {
  const res = buildScore(song, { time, fifths });
  return { ...res, read: readScore(res.xml) };
};
const staff = (measure, s) => measure.notes.filter((n) => n.staff === s);
const name = (n) => n.step + (n.alter === 1 ? '#' : n.alter === -1 ? 'b' : '') + n.octave;
const allPass = (res) => assert.ok(res.checks.every((c) => c.ok), JSON.stringify(res.checks.filter((c) => !c.ok)));

// ---- helpers ---------------------------------------------------------------------------------

test('time signatures: parsing, odd bar lengths, beats', () => {
  assert.deepEqual(parseTime('4/4'), { n: 4, d: 4 });
  assert.deepEqual(parseTime('6/8'), { n: 6, d: 8 });
  for (const bad of ['4', '4/3', '0/4', 'x/4', '4/4/4', '', undefined]) assert.equal(parseTime(bad), null, String(bad));
  assert.deepEqual(timeForCount(12), { n: 3, d: 4 });
  assert.deepEqual(timeForCount(8), { n: 2, d: 4 });
  assert.deepEqual(timeForCount(20), { n: 5, d: 4 });
  assert.deepEqual(timeForCount(10), { n: 5, d: 8 });
  assert.deepEqual(timeForCount(6), { n: 3, d: 8 });
  assert.deepEqual(timeForCount(5), { n: 5, d: 16 });
  assert.equal(beatOf(T44), 4);
  assert.equal(beatOf(T68), 6);
  assert.equal(beatOf({ n: 5, d: 8 }), 2);
  assert.equal(beatOf({ n: 3, d: 4 }), 4);
});

test('splitting a length into note values: single values stay whole, the rest splits largest first at beats', () => {
  assert.deepEqual(splitValues(0, 6, 4), [6]); // dotted quarter, one value
  assert.deepEqual(splitValues(0, 5, 4), [4, 1]);
  assert.deepEqual(splitValues(3, 5, 4), [1, 4]); // off the beat: up to the beat first
  assert.deepEqual(splitValues(2, 7, 4), [2, 4, 1]);
  assert.deepEqual(splitValues(0, 10, 4), [8, 2]); // a half note from a beat to a beat may span beats
  assert.deepEqual(splitValues(0, 14, 4), [12, 2]);
  assert.deepEqual(splitValues(0, 7, 4), [4, 3]); // not 6 + 1: the dotted quarter would end off the beat
  assert.deepEqual(splitValues(0, 10, 6), [6, 4]); // 6/8: dotted quarter + quarter
  assert.deepEqual(splitValues(0, 9, 1), [8, 1]); // beat of one sixteenth: no restriction
});

test('pitch spelling: sharps for fifths >= 0, flats below; key-signature alterations', () => {
  assert.deepEqual(spellPitch(60, 0), { step: 'C', alter: 0, octave: 4 });
  assert.deepEqual(spellPitch(61, 3), { step: 'C', alter: 1, octave: 4 });
  assert.deepEqual(spellPitch(61, -1), { step: 'D', alter: -1, octave: 4 });
  assert.deepEqual(spellPitch(81, 3), { step: 'A', alter: 0, octave: 5 });
  assert.deepEqual(spellPitch(80, 3), { step: 'G', alter: 1, octave: 5 });
  assert.deepEqual(spellPitch(59, 0), { step: 'B', alter: 0, octave: 3 });
  assert.equal(keyAlter('F', 3), 1);
  assert.equal(keyAlter('G', 3), 1);
  assert.equal(keyAlter('D', 3), 0);
  assert.equal(keyAlter('B', -2), -1);
  assert.equal(keyAlter('E', -2), -1);
  assert.equal(keyAlter('A', -2), 0);
});

test('arguments: positional song plus --time and --fifths', () => {
  assert.deepEqual(parseArgs(['s.json', '--time', '6/8', '--fifths', '-2']).args, { song: 's.json', time: T68, fifths: -2 });
  for (const argv of [[], ['s.json'], ['s.json', '--time', '4/4'], ['--time', '4/4', '--fifths', '0'], ['s.json', '--time', '4/4', '--fifths', '8'],
    ['s.json', '--time', '4/5', '--fifths', '0'], ['s.json', 't.json', '--time', '4/4', '--fifths', '0'], ['s.json', '--bogus', '--time', '4/4', '--fifths', '0'],
    ['s.json', '--time', '4/4', '--fifths']]) {
    assert.ok(parseArgs(argv).error, JSON.stringify(argv));
  }
});

// ---- grid ------------------------------------------------------------------------------------

test('slow tempo drift across bars does not change the sixteenth count', () => {
  // 20 bars of 4/4, each 1% longer than the one before: 4.00 s up to 4.83 s
  const barDur = (i) => 4 * 1.01 ** i;
  const bars = [0];
  for (let i = 0; i < 20; i++) bars.push(Math.round((bars[i] + barDur(i)) * 1000) / 1000);
  // the test means something: a sixteenth taken from the first bar would count the last bar as 19
  assert.equal(Math.round((bars[20] - bars[19]) / (4 / 16)), 19);
  const g = buildGrid(bars, T44);
  assert.deepEqual(g.measures.map((m) => m.length16), new Array(20).fill(16));
  assert.ok(g.measures.every((m) => !m.unusual));
  // a short bar inside the drift is still found
  const withShort = [0];
  for (let i = 0; i < 20; i++) withShort.push(Math.round((withShort[i] + (i === 9 ? 0.75 : 1) * barDur(i)) * 1000) / 1000);
  const g2 = buildGrid(withShort, T44);
  assert.deepEqual(g2.measures.filter((m) => m.unusual).map((m) => [m.index, m.length16]), [[10, 12]]);
});

test('a note just before a bar line snaps to the next bar\'s first position', () => {
  const song = makeSong({ barLens: [16, 16], notes: [['R', 72, 0, 4], ['R', 74, 15.7, 4]] });
  const g = buildGrid(song.bars, T44);
  assert.equal(snapPosition(g, song.notes[1].start), 16);
  const res = score(song);
  assert.equal(res.sheet.steps[1].measure, 2);
  assert.equal(res.sheet.steps[1].pos16, 16);
  allPass(res);
});

// ---- notation ----------------------------------------------------------------------------------

test('a plain 4/4 bar of eighths, with the score header', () => {
  const midis = [72, 74, 76, 77, 79, 77, 76, 74];
  const song = makeSong({ notes: midis.map((m, i) => ['R', m, 2 * i, 2]), title: 'Tom & Jerry' });
  const res = score(song);
  allPass(res);
  const [bar] = res.read;
  const rh = staff(bar, 1);
  assert.equal(rh.length, 8);
  assert.deepEqual(rh.map(name), ['C5', 'D5', 'E5', 'F5', 'G5', 'F5', 'E5', 'D5']);
  assert.ok(rh.every((n) => n.type === 'eighth' && n.duration === 2 && n.dots === 0 && !n.tieStart && !n.tieStop && n.voice === '1'));
  assert.deepEqual(rh.map((n) => n.beams), [[[1, 'begin']], [[1, 'end']], [[1, 'begin']], [[1, 'end']], [[1, 'begin']], [[1, 'end']], [[1, 'begin']], [[1, 'end']]]);
  const lh = staff(bar, 2);
  assert.equal(lh.length, 1);
  assert.ok(lh[0].measureRest && lh[0].duration === 16 && lh[0].type === null && lh[0].voice === '5');
  assert.equal(bar.time, '4/4');
  assert.deepEqual(bar.backups, [16]);
  assert.match(res.xml, /<score-partwise version="4\.0">/);
  assert.match(res.xml, /<work-title>Tom &amp; Jerry<\/work-title>/);
  assert.match(res.xml, /<creator type="composer">Someone<\/creator>/);
  assert.match(res.xml, /<divisions>4<\/divisions>/);
  assert.match(res.xml, /<key>\s*<fifths>0<\/fifths>\s*<\/key>/);
  assert.match(res.xml, /<staves>2<\/staves>/);
  assert.match(res.xml, /<clef number="1">\s*<sign>G<\/sign>\s*<line>2<\/line>\s*<\/clef>/);
  assert.match(res.xml, /<clef number="2">\s*<sign>F<\/sign>\s*<line>4<\/line>\s*<\/clef>/);
  assert.match(res.xml, /<per-minute>60<\/per-minute>/);
  assert.match(res.xml, /<sound tempo="60"\/>/);
});

test('a note crossing a bar line is split there and tied', () => {
  const song = makeSong({ barLens: [16, 16], notes: [['R', 72, 12, 8]] });
  const res = score(song);
  allPass(res);
  const [b1, b2] = res.read.map((m) => staff(m, 1));
  assert.deepEqual(b1.map((n) => [n.rest, n.type, n.dots, n.tieStart, n.tieStop]), [[true, 'half', 1, false, false], [false, 'quarter', 0, true, false]]);
  assert.deepEqual(b2.map((n) => [n.rest, n.type, n.dots, n.tieStart, n.tieStop]), [[false, 'quarter', 0, false, true], [true, 'half', 1, false, false]]);
  assert.equal((res.xml.match(/<tied type="start"\/>/g) || []).length, 1);
  assert.equal((res.xml.match(/<tied type="stop"\/>/g) || []).length, 1);
  assert.equal(res.stats.tied, 1);
});

test('dotted values are written as one note with a dot', () => {
  const song = makeSong({ notes: [['R', 72, 0, 6], ['R', 74, 6, 2], ['R', 76, 8, 3], ['R', 77, 11, 1], ['R', 79, 12, 4]] });
  const res = score(song);
  allPass(res);
  const rh = staff(res.read[0], 1);
  assert.deepEqual(rh.map((n) => [n.type, n.dots, n.duration]), [['quarter', 1, 6], ['eighth', 0, 2], ['eighth', 1, 3], ['16th', 0, 1], ['quarter', 0, 4]]);
  assert.ok(rh.every((n) => !n.tieStart && !n.tieStop));
  // dotted eighth + sixteenth: one beam, the sixteenth's second beam hooks back
  assert.deepEqual(rh[2].beams, [[1, 'begin']]);
  assert.deepEqual(rh[3].beams, [[1, 'end'], [2, 'backward hook']]);
});

test('a length of 5 sixteenths is split and tied, from the beat or up to the beat', () => {
  const song = makeSong({ notes: [['R', 72, 0, 5], ['R', 74, 7, 5]] });
  const res = score(song);
  allPass(res);
  const rh = staff(res.read[0], 1);
  assert.deepEqual(rh.map((n) => [n.rest ? 'rest' : name(n), n.type, n.tieStart, n.tieStop]), [
    ['C5', 'quarter', true, false], ['C5', '16th', false, true],
    ['rest', 'eighth', false, false],
    ['D5', '16th', true, false], ['D5', 'quarter', false, true],
    ['rest', 'quarter', false, false],
  ]);
  assert.equal(res.stats.tied, 2);
});

test('6/8: a 10-sixteenth note is a dotted quarter tied to a quarter; eighths beam in threes', () => {
  const song = makeSong({ barLens: [12, 12], notes: [['R', 72, 0, 10], ['R', 74, 10, 2], ...[0, 2, 4, 6, 8, 10].map((p) => ['L', 48, 12 + p, 2])] });
  const res = score(song, T68);
  allPass(res);
  const rh = staff(res.read[0], 1);
  assert.deepEqual(rh.map((n) => [n.type, n.dots, n.tieStart, n.tieStop]), [['quarter', 1, true, false], ['quarter', 0, false, true], ['eighth', 0, false, false]]);
  const lh = staff(res.read[1], 2);
  assert.deepEqual(lh.map((n) => n.beams[0][1]), ['begin', 'continue', 'end', 'begin', 'continue', 'end']);
  assert.equal(res.read[0].time, '6/8');
});

test('a short bar gets its own time signature and the normal one returns', () => {
  const song = makeSong({ barLens: [16, 12, 16, 8, 16], notes: [['R', 72, 0, 16], ['R', 74, 16, 12], ['R', 76, 28, 16], ['R', 77, 44, 8], ['R', 79, 52, 16]] });
  const res = score(song);
  allPass(res);
  assert.deepEqual(res.read.map((m) => m.time), ['4/4', '3/4', '4/4', '2/4', '4/4']);
  assert.deepEqual(res.grid.measures.filter((m) => m.unusual).map((m) => m.index), [2, 4]);
  assert.deepEqual(res.read.map((m) => staff(m, 1)[0].type), ['whole', 'half', 'whole', 'half', 'whole']);
  assert.deepEqual(res.read.map((m) => staff(m, 1)[0].dots), [0, 1, 0, 0, 0]);
  // whole-bar rests on the left hand take each bar's own length
  assert.deepEqual(res.read.map((m) => staff(m, 2)[0].duration), [16, 12, 16, 8, 16]);
  assert.deepEqual(res.sheet.measures.map((m) => [m.start16, m.length16]), [[0, 16], [16, 12], [28, 16], [44, 8], [52, 16]]);
});

test('a chord: one hand on one position, members after the first marked <chord/>, shortest length for all', () => {
  const song = makeSong({ notes: [['R', 60, 0, 8], ['R', 64, 0, 4], ['R', 67, 0, 4], ['L', 48, 0, 16]] });
  const res = score(song);
  allPass(res);
  const rh = staff(res.read[0], 1);
  // the 12-sixteenth gap is one note value, so it stays one dotted half rest
  assert.deepEqual(rh.map((n) => [n.rest ? 'rest' : name(n), n.chord, n.duration]), [['C4', false, 4], ['E4', true, 4], ['G4', true, 4], ['rest', false, 12]]);
  assert.deepEqual([...res.voices.shortened], [0]); // C4 asked for 8, written 4 like the rest of its chord
  assert.equal(res.sheet.steps.length, 1);
  assert.deepEqual(res.sheet.steps[0].notes, [0, 1, 2, 3]);
});

test('rule 3: a held note is cut at the next start in its hand, not the other hand', () => {
  const song = makeSong({ notes: [['R', 72, 0, 8], ['R', 74, 2, 2], ['L', 48, 0, 8], ['L', 52, 8, 8]] });
  const res = score(song);
  allPass(res);
  const rh = staff(res.read[0], 1);
  assert.deepEqual(rh.map((n) => [n.rest ? 'rest' : name(n), n.duration]), [['C5', 2], ['D5', 2], ['rest', 12]]);
  const lh = staff(res.read[0], 2);
  assert.deepEqual(lh.map((n) => [name(n), n.duration]), [['C3', 8], ['E3', 8]]);
  assert.deepEqual([...res.voices.shortened], [0]);
});

test('rests fill gaps, split like notes; an empty bar gets a whole-bar rest', () => {
  // right hand plays in bar 1 only, left hand in bar 3 only: bar 2 is empty on both staves
  const song = makeSong({ barLens: [16, 16, 16], notes: [['R', 72, 4, 4], ['R', 74, 10, 1], ['L', 48, 32, 16]] });
  const res = score(song);
  allPass(res);
  const [b1, b2, b3] = res.read;
  assert.deepEqual(staff(b1, 1).map((n) => [n.rest, n.type, n.dots, n.duration]), [
    [true, 'quarter', 0, 4], [false, 'quarter', 0, 4], [true, 'eighth', 0, 2], [false, '16th', 0, 1], [true, '16th', 0, 1], [true, 'quarter', 0, 4],
  ]);
  for (const [bar, s] of [[b2, 1], [b3, 1], [b1, 2], [b2, 2]]) assert.deepEqual(staff(bar, s).map((n) => [n.measureRest, n.duration]), [[true, 16]]);
  assert.deepEqual(staff(b3, 2).map((n) => [name(n), n.type]), [['C3', 'whole']]);
});

test('trimming: empty bars before the first note start are dropped, and the score counts from the new first bar', () => {
  // like A Thousand Years: a short empty lead-in bar (10 sixteenths in 6/8), then the song
  const song = makeSong({ barLens: [10, 12, 12, 12], notes: [['R', 72, 10, 6], ['L', 48, 10, 12], ['R', 74, 16, 6], ['R', 76, 22, 12], ['L', 50, 34, 12]] });
  const res = score(song, T68);
  allPass(res);
  assert.equal(res.read.length, 3);
  assert.deepEqual(res.read.map((m) => m.number), [1, 2, 3]);
  assert.equal(res.read[0].time, '6/8');
  assert.deepEqual(res.grid.measures.filter((m) => m.unusual), []);
  assert.deepEqual(res.stats.dropped, { before: 1, after: 0 });
  assert.deepEqual(res.sheet.measures, [
    { index: 1, start16: 0, length16: 12, startTime: 2.48 },
    { index: 2, start16: 12, length16: 12, startTime: 5.48 },
    { index: 3, start16: 24, length16: 12, startTime: 8.48 },
  ]);
  assert.deepEqual(res.sheet.steps.map((s) => [s.pos16, s.measure, s.notes]), [[0, 1, [0, 1]], [6, 1, [2]], [12, 2, [3]], [24, 3, [4]]]);
  assert.equal(res.sheet.steps[0].time, 2.5);
  // two empty bars in front are both dropped
  const two = makeSong({ barLens: [16, 16, 16], notes: [['R', 72, 32, 16]] });
  const r2 = score(two);
  allPass(r2);
  assert.equal(r2.read.length, 1);
  assert.deepEqual(r2.stats.dropped, { before: 2, after: 0 });
  assert.deepEqual(r2.sheet.steps, [{ pos16: 0, measure: 1, time: 8, notes: [0], grace: [] }]);
});

test('trimming: empty bars after the last note are dropped, but the bar where a held note ends is kept', () => {
  // the last note starts in bar 2 and is held into bar 3; bars 4 and 5 are empty
  const held = makeSong({ barLens: [16, 16, 16, 16, 16], notes: [['R', 72, 0, 16], ['R', 74, 28, 8]] });
  const r1 = score(held);
  allPass(r1);
  assert.equal(r1.read.length, 3);
  assert.deepEqual(r1.stats.dropped, { before: 0, after: 2 });
  assert.deepEqual(staff(r1.read[2], 1).map((n) => [n.rest, n.type, n.dots, n.tieStop]), [[false, 'quarter', 0, true], [true, 'half', 1, false]]);
  // a last note that ends exactly on a bar line does not keep the bar after it
  const exact = makeSong({ barLens: [16, 16, 16, 16], notes: [['R', 72, 0, 16], ['R', 74, 24, 8]] });
  const r2 = score(exact);
  allPass(r2);
  assert.equal(r2.read.length, 2);
  assert.deepEqual(r2.stats.dropped, { before: 0, after: 2 });
  assert.equal(r2.voices.endCut.size, 0);
});

test('a quick ornament before a note on the same position becomes a grace note', () => {
  // B5 lasts 0.1 s and starts 0.11 s before A5; both snap to sixteenth 6 (like River's ornaments)
  const song = makeSong({ notes: [['R', 81, 0, 4, 3], ['R', 76, 4, 2, 1], ['R', 81, 6, 2, 3], ['R', 79, 8, 8, 2], ['L', 45, 0, 16, 5]] });
  song.notes.push({ midi: 83, hand: 'R', start: 6 * S16 - 0.11, dur: 0.1, finger: 4 });
  song.notes.sort((a, b) => a.start - b.start || a.midi - b.midi);
  const graceIndex = song.notes.findIndex((n) => n.midi === 83);
  const mainIndex = song.notes.findIndex((n) => n.midi === 81 && n.start === 6 * S16);
  assert.ok(graceIndex >= 0 && mainIndex >= 0);
  const res = score(song);
  allPass(res);
  const rh = staff(res.read[0], 1);
  const g = rh.findIndex((n) => n.grace);
  assert.ok(g > 0);
  assert.deepEqual([name(rh[g]), rh[g].type, rh[g].duration, rh[g].fingering, rh[g].chord], ['B5', 'eighth', null, 4, false]);
  assert.match(res.xml, /<grace slash="yes"\/>/);
  // the main note follows directly, as a plain note, not a chord member
  assert.deepEqual([name(rh[g + 1]), rh[g + 1].chord, rh[g + 1].grace, rh[g + 1].duration], ['A5', false, false, 2]);
  assert.equal(rh.filter((n) => n.chord).length, 0);
  const step = res.sheet.steps.find((s) => s.pos16 === 6);
  assert.deepEqual(step.notes, [graceIndex, mainIndex].sort((a, b) => a - b));
  assert.deepEqual(step.grace, [graceIndex]);
  assert.ok(res.sheet.steps.filter((s) => s !== step).every((s) => s.grace.length === 0));
  assert.equal(res.stats.graces, 1);
});

test('notes starting within 0.03 s stay a chord, and a long earlier note is not a grace note', () => {
  // a true chord: B5 0.02 s before A5, both short
  const chord = makeSong({ notes: [['R', 81, 0, 4], ['L', 45, 0, 16]] });
  chord.notes.push({ midi: 83, hand: 'R', start: -0.02, dur: 0.1 });
  chord.notes.sort((a, b) => a.start - b.start || a.midi - b.midi);
  const r1 = score(chord);
  allPass(r1);
  assert.equal(r1.stats.graces, 0);
  assert.deepEqual(staff(r1.read[0], 1).filter((n) => !n.rest).map((n) => [name(n), n.chord, n.grace]), [['A5', false, false], ['B5', true, false]]);
  // B5 starts 0.06 s early but lasts 0.3 s: a chord member, not an ornament
  const long = makeSong({ notes: [['R', 81, 0, 4], ['L', 45, 0, 16]] });
  long.notes.push({ midi: 83, hand: 'R', start: -0.06, dur: 0.3 });
  long.notes.sort((a, b) => a.start - b.start || a.midi - b.midi);
  const r2 = score(long);
  allPass(r2);
  assert.equal(r2.stats.graces, 0);
  assert.equal((r2.xml.match(/<grace/g) || []).length, 0);
  assert.deepEqual(r2.sheet.steps.map((s) => s.grace), [[]]);
  // the other hand on the same position never makes an ornament
  const hands = makeSong({ notes: [['R', 81, 0, 4], ['L', 45, 0, 16]] });
  hands.notes[1].start = -0.1;
  hands.notes[1].dur = 0.1;
  const r3 = score(hands);
  allPass(r3);
  assert.equal(r3.stats.graces, 0);
});

test('accidentals only where the pitch departs from the key or cancels an earlier one (3 sharps)', () => {
  // bar 1: F#4 F4 F4 F#4 C#5 A#4 ; bar 2: F4 (natural again), F4 again (none), tied into bar 3
  const song = makeSong({
    barLens: [16, 16, 16],
    notes: [['R', 66, 0, 2], ['R', 65, 2, 2], ['R', 65, 4, 2], ['R', 66, 6, 2], ['R', 73, 8, 2], ['R', 70, 10, 2], ['R', 65, 16, 2], ['R', 65, 28, 8]],
  });
  const res = score(song, T44, 3);
  allPass(res);
  const [b1, b2, b3] = res.read.map((m) => staff(m, 1).filter((n) => !n.rest));
  assert.deepEqual(b1.map((n) => [name(n), n.accidental]), [['F#4', null], ['F4', 'natural'], ['F4', null], ['F#4', 'sharp'], ['C#5', null], ['A#4', 'sharp']]);
  assert.deepEqual(b2.map((n) => [name(n), n.accidental, n.tieStart]), [['F4', 'natural', false], ['F4', null, true]]);
  assert.deepEqual(b3.map((n) => [name(n), n.accidental, n.tieStop]), [['F4', null, true]]); // a tied continuation repeats no accidental
  assert.match(res.xml, /<key>\s*<fifths>3<\/fifths>/);
});

test('flat keys spell with flats (2 flats): Bb and Eb plain, Ab flat, B natural, then Bb cancels it', () => {
  const song = makeSong({ notes: [['R', 70, 0, 2], ['R', 63, 2, 2], ['R', 68, 4, 2], ['R', 71, 6, 2], ['R', 70, 8, 2], ['R', 70, 10, 2]] });
  const res = score(song, T44, -2);
  allPass(res);
  const rh = staff(res.read[0], 1).filter((n) => !n.rest);
  assert.deepEqual(rh.map((n) => [name(n), n.accidental]), [['Bb4', null], ['Eb4', null], ['Ab4', 'flat'], ['B4', 'natural'], ['Bb4', 'flat'], ['Bb4', null]]);
  assert.match(res.xml, /<step>B<\/step>\s*<alter>-1<\/alter>/);
});

test('fingering is written on the first tied segment only, and only when the note has one', () => {
  const song = makeSong({ barLens: [16, 16], notes: [['R', 72, 0, 5, 3], ['R', 74, 12, 8, 4], ['L', 48, 0, 16]] });
  const res = score(song);
  allPass(res);
  const rh = res.read.flatMap((m) => staff(m, 1)).filter((n) => !n.rest);
  assert.deepEqual(rh.map((n) => [name(n), n.fingering, n.tieStop]), [['C5', 3, false], ['C5', null, true], ['D5', 4, false], ['D5', null, true]]);
  assert.equal(staff(res.read[0], 2)[0].fingering, null);
  assert.equal((res.xml.match(/<fingering>/g) || []).length, 2);
  assert.match(res.xml, /<technical>\s*<fingering>3<\/fingering>\s*<\/technical>|<technical><fingering>3<\/fingering><\/technical>/);
});

test('steps file: one step per position with a note start, earliest real time, measure and indexes', () => {
  const song = makeSong({ barLens: [16, 12, 16], notes: [['L', 48, 0, 8], ['R', 72, 0, 4], ['R', 74, 4, 4], ['R', 76, 16, 12], ['L', 50, 28, 16]] });
  song.notes[0].start = -0.01; // left hand a little early: the step takes the earliest real start
  song.notes[1].start = 0.012;
  const res = score(song);
  allPass(res);
  assert.deepEqual(res.sheet, {
    time: '4/4', fifths: 0,
    measures: [
      { index: 1, start16: 0, length16: 16, startTime: -0.02 },
      { index: 2, start16: 16, length16: 12, startTime: 3.98 },
      { index: 3, start16: 28, length16: 16, startTime: 6.98 },
    ],
    steps: [
      { pos16: 0, measure: 1, time: -0.01, notes: [0, 1], grace: [] },
      { pos16: 4, measure: 1, time: 1, notes: [2], grace: [] },
      { pos16: 16, measure: 2, time: 4, notes: [3], grace: [] },
      { pos16: 28, measure: 3, time: 7, notes: [4], grace: [] },
    ],
  });
  assert.deepEqual(JSON.parse(formatSheet(res.sheet)), res.sheet);
});

test('self-checks: a bar that does not add up is caught', () => {
  const song = makeSong({ notes: [['R', 72, 0, 2], ['R', 74, 2, 2]] });
  const res = score(song);
  allPass(res);
  const broken = res.xml.replace('<duration>2</duration>', '<duration>3</duration>');
  const checks = selfChecks({ song, grid: res.grid, q: res.q, xml: broken, sheet: res.sheet, staves: res.staves });
  const bar = checks.find((c) => c.name.startsWith('every bar'));
  assert.equal(bar.ok, false);
  assert.match(bar.detail[0], /bar 1: staff 1 = 17/);
});

// ---- CLI ---------------------------------------------------------------------------------------

const run = (...args) => spawnSync(process.execPath, [SCRIPT, ...args], { encoding: 'utf8' });

test('CLI: unknown or missing arguments print usage and exit 1', () => {
  for (const args of [[], ['--bogus'], ['a.json'], ['a.json', '--time', '4/4'], ['a.json', '--time', '4/4', '--fifths', '0', '--bogus'],
    ['a.json', '--time', '4/4', '--fifths', '9'], ['a.json', '--time', 'four', '--fifths', '0']]) {
    const r = run(...args);
    assert.equal(r.status, 1, `args ${JSON.stringify(args)}`);
    assert.match(r.stderr, /usage: node tools\/musicxml\.mjs <song\.json> --time <n\/d> --fifths <-7\.\.7>/);
  }
});

test('CLI: writes .musicxml and .sheet.json next to the song, byte-identical on a second run', () => {
  const dir = mkdtempSync(join(tmpdir(), 'musicxml-'));
  const songPath = join(dir, 'tune.json');
  const song = makeSong({ barLens: [16, 12, 16], notes: [['R', 72, 0, 5, 1], ['R', 74, 6, 2, 2], ['L', 48, 0, 16, 5], ['R', 76, 16, 12], ['L', 50, 28, 16]] });
  const original = JSON.stringify(song);
  writeFileSync(songPath, original);
  const first = run(songPath, '--time', '4/4', '--fifths', '0');
  assert.equal(first.status, 0, first.stderr + first.stdout);
  assert.match(first.stdout, /bars {7}3 in 4\/4/);
  assert.match(first.stdout, /unusual {4}1: bar 2 = 12 sixteenths \(3\/4\)/);
  assert.match(first.stdout, /ties {7}notes split into tied notes: 1/);
  assert.match(first.stdout, /self-check every bar adds up on both staves: PASS/);
  const xml1 = readFileSync(join(dir, 'tune.musicxml'));
  const sheet1 = readFileSync(join(dir, 'tune.sheet.json'));
  const second = run('--fifths', '0', songPath, '--time', '4/4');
  assert.equal(second.status, 0);
  assert.ok(readFileSync(join(dir, 'tune.musicxml')).equals(xml1));
  assert.ok(readFileSync(join(dir, 'tune.sheet.json')).equals(sheet1));
  assert.equal(readFileSync(songPath, 'utf8'), original); // the song file itself is untouched
  const lint = spawnSync('xmllint', ['--noout', join(dir, 'tune.musicxml')], { encoding: 'utf8' });
  if (!lint.error) assert.equal(lint.status, 0, lint.stderr);
});
