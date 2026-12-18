// Tests for tools/fingering.mjs. Run: node --test tools/fingering.test.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { fingerHand, fingerSong, writeFingers, HOLD_TOLERANCE, WEIGHTS } from './fingering.mjs';

const SCRIPT = fileURLToPath(new URL('./fingering.mjs', import.meta.url));
const STEP = { C: 0, D: 2, E: 4, F: 5, G: 7, A: 9, B: 11 };
const midi = (name) => {
  const m = /^([A-G])(#|b)?(\d)$/.exec(name);
  return 12 * (Number(m[3]) + 1) + STEP[m[1]] + (m[2] === '#' ? 1 : m[2] === 'b' ? -1 : 0);
};
// Even eighth notes: one every 0.25 s, each lasting 0.25 s.
const eighths = (names) => names.split(' ').map((n, i) => ({ midi: midi(n), start: i * 0.25, dur: 0.25 }));
const fingers = (names, hand) => fingerHand(eighths(names), hand).fingers.join(' ');

test('right hand C major scale, one octave up and down', () => {
  assert.equal(fingers('C4 D4 E4 F4 G4 A4 B4 C5', 'R'), '1 2 3 1 2 3 4 5');
  assert.equal(fingers('C5 B4 A4 G4 F4 E4 D4 C4', 'R'), '5 4 3 2 1 3 2 1');
});

test('left hand C major scale, one octave up and down', () => {
  assert.equal(fingers('C3 D3 E3 F3 G3 A3 B3 C4', 'L'), '5 4 3 2 1 3 2 1');
  assert.equal(fingers('C4 B3 A3 G3 F3 E3 D3 C3', 'L'), '1 2 3 1 2 3 4 5');
});

test('right hand C major scale, two octaves up', () => {
  assert.equal(fingers('C4 D4 E4 F4 G4 A4 B4 C5 D5 E5 F5 G5 A5 B5 C6', 'R'), '1 2 3 1 2 3 4 1 2 3 1 2 3 4 5');
});

test('five-finger pattern stays in one position, both hands', () => {
  assert.equal(fingers('C4 D4 E4 F4 G4 F4 E4 D4 C4', 'R'), '1 2 3 4 5 4 3 2 1');
  assert.equal(fingers('C3 D3 E3 F3 G3 F3 E3 D3 C3', 'L'), '5 4 3 2 1 2 3 4 5');
});

test('scales with black keys: D major and F major, right hand up', () => {
  assert.equal(fingers('D4 E4 F#4 G4 A4 B4 C#5 D5', 'R'), '1 2 3 1 2 3 4 5');
  assert.equal(fingers('F4 G4 A4 Bb4 C5 D5 E5 F5', 'R'), '1 2 3 4 1 2 3 4');
});

test('C major broken chord, both hands', () => {
  assert.equal(fingers('C4 E4 G4 C5', 'R'), '1 2 3 5');
  assert.ok(['5 4 2 1', '5 3 2 1'].includes(fingers('C3 E3 G3 C4', 'L')), fingers('C3 E3 G3 C4', 'L'));
});

test('C major chord struck together: 1 3 5, fingers rising with pitch', () => {
  const chord = ['C4', 'E4', 'G4'].map((n) => ({ midi: midi(n), start: 0, dur: 1 }));
  assert.equal(fingerHand(chord, 'R').fingers.join(' '), '1 3 5');
  // notes up to 0.03 s apart are one chord
  const rolled = ['C4', 'E4', 'G4'].map((n, i) => ({ midi: midi(n), start: i * 0.01, dur: 1 }));
  assert.equal(fingerHand(rolled, 'R').fingers.join(' '), '1 3 5');
});

test('hard constraint: a held key keeps its finger until it is released', () => {
  // C4 lasts 1 s: it is still held when D4, E4 and F4 start, and released when G4 starts.
  const notes = eighths('C4 D4 E4 F4 G4 A4 B4 C5');
  notes[0].dur = 1.0;
  const res = fingerHand(notes, 'R');
  assert.deepEqual(res.problems, []);
  const held = notes[0], f = res.fingers[0];
  notes.forEach((n, i) => {
    if (i > 0 && n.start < held.start + held.dur - HOLD_TOLERANCE) assert.notEqual(res.fingers[i], f, `note ${i} reuses the held finger ${f}`);
  });
  // without the hold the thumb would come back on F4; with it, it may not
  assert.equal(fingers('C4 D4 E4 F4 G4 A4 B4 C5', 'R'), '1 2 3 1 2 3 4 5');
  assert.equal(res.fingers.join(' '), '1 2 3 4 1 2 3 4');
});

test('a constraint that cannot be met is reported, not hidden', () => {
  // two octaves in one hand at once: beyond any finger pair's reach
  const res = fingerHand([{ midi: midi('C3'), start: 0, dur: 1 }, { midi: midi('C5'), start: 0, dur: 1 }], 'R');
  assert.equal(res.problems.length, 1);
  assert.match(res.problems[0].reason, /beyond reach/);
});

test('after a rest of more than 0.5 s the hand moves for free', () => {
  const together = eighths('C4 D4 E4 C6 D6 E6');
  const apart = together.map((n, i) => (i >= 3 ? { ...n, start: n.start + 1 } : n));
  const a = fingerHand(apart, 'R'), b = fingerHand(together, 'R');
  assert.equal(a.fingers.join(' '), '1 2 3 1 2 3');
  assert.ok(a.cost < b.cost, `${a.cost} should be below ${b.cost}`);
});

test('a slow step drops only the leap costs; a rest drops all', () => {
  // E4 then C5 with the thumb on both: the leap costs (stretch, jump, same finger) are dropped on a
  // slow step (0.75 s start to start, E4 released), the relaxed-span cost (8 semitones) stays.
  const pair = (step, firstDur) => fingerHand(
    [{ midi: midi('E4'), start: 0, dur: firstDur }, { midi: midi('C5'), start: step, dur: 0.25 }], 'R', { allowed: [[1], [1]] });
  const slow = pair(0.75, 0.75), quick = pair(0.7, 0.7), held = pair(1, 1.5);
  assert.equal(slow.cost, WEIGHTS.largeSpanThumb * 8);
  assert.equal(quick.cost - slow.cost, WEIGHTS.stretch * 8 + WEIGHTS.jump + WEIGHTS.sameFinger);
  assert.equal(held.problems.length, 1, 'E4 is still held: not a slow step, and the thumb is busy');
  // the position-change cost stays on slow steps: C4 G4 C5 all with the thumb
  const three = (step, dur) => fingerHand(['C4', 'G4', 'C5'].map((n, i) => ({ midi: midi(n), start: i * step, dur })), 'R', { allowed: [[1], [1], [1]] });
  assert.equal(three(0.75, 0.75).cost, WEIGHTS.largeSpanThumb * (7 + 5) + WEIGHTS.positionFull + WEIGHTS.positionSize * 12);
  assert.equal(three(1, 0.25).cost, 0, 'after rests the hand moves for free');
});

test('a repeated run of 6 or more events gets one fingering', () => {
  // E4 F4 G4 A4 B4 C5 after C4, and again after C3 E3: on their own the two are fingered differently
  const R = 'E4 F4 G4 A4 B4 C5';
  assert.equal(fingers(`C4 ${R}`, 'R').split(' ').slice(1).join(' '), '2 3 1 2 3 4');
  assert.equal(fingers(`C3 E3 ${R}`, 'R').split(' ').slice(2).join(' '), '4 1 2 3 4 5');
  const res = fingerHand(eighths(`C4 ${R} C3 E3 ${R}`), 'R');
  assert.equal(res.fingers.slice(1, 7).join(' '), '2 3 1 2 4 5');
  assert.equal(res.fingers.slice(9).join(' '), '2 3 1 2 4 5');
  assert.deepEqual(res.stats.repeats, { groups: 1, notes: 12, unified: 1, alreadySame: 0, leftDifferent: 0 });
});

test('a repeated run of 5 events is not touched', () => {
  const R = 'E4 F4 G4 A4 B4';
  const res = fingerHand(eighths(`C4 ${R} C5 ${R}`), 'R');
  assert.equal(res.fingers.slice(1, 6).join(' '), '2 3 1 2 3');
  assert.equal(res.fingers.slice(7).join(' '), '1 2 3 4 5');
  assert.equal(res.stats.repeats.groups, 0);
});

test('a repeated run whose shared fingering costs too much is left different and counted', () => {
  // the same scale twice; the second time C4 is held through F4, so 1 2 3 1 ... is not allowed
  // there, and 1 2 3 4 1 2 3 4 on the first costs 9 points (budget 6 per changed occurrence)
  const first = eighths('C4 D4 E4 F4 G4 A4 B4 C5');
  const second = eighths('C4 D4 E4 F4 G4 A4 B4 C5').map((n) => ({ ...n, start: n.start + 3 }));
  second[0].dur = 1.0;
  const res = fingerHand([...first, ...second], 'R');
  assert.equal(res.fingers.join(' '), '1 2 3 1 2 3 4 5 1 2 3 4 1 2 3 4');
  assert.deepEqual(res.stats.repeats, { groups: 1, notes: 16, unified: 0, alreadySame: 0, leftDifferent: 1 });
  assert.deepEqual(res.problems, []);
});

test('a fingerFixed note ends a repeated run and keeps its finger', () => {
  const notes = eighths('C4 E4 F4 G4 A4 B4 C5 C3 E3 E4 F4 G4 A4 B4 C5');
  const allowed = notes.map(() => null);
  allowed[11] = [3]; // G4 in the second occurrence
  const res = fingerHand(notes, 'R', { allowed });
  assert.equal(res.fingers[11], 3);
  assert.equal(res.stats.repeats.groups, 0);
});

test('fingerFixed is kept and the rest of the hand is fitted around it', () => {
  const song = { notes: eighths('C4 D4 E4 F4 G4 A4 B4 C5').map((n) => ({ ...n, hand: 'R' })) };
  assert.equal(fingerSong(song).fingers.join(' '), '1 2 3 1 2 3 4 5');
  song.notes[3].fingerFixed = 4; // F4 with finger 4
  assert.equal(fingerSong(song).fingers.join(' '), '1 2 3 4 1 2 3 4');
  song.notes[3].fingerFixed = 9;
  assert.throws(() => fingerSong(song), /fingerFixed must be a whole number from 1 to 5/);
});

test('both hands are fingered separately and every note gets a finger', () => {
  const R = eighths('C4 D4 E4 F4 G4').map((n) => ({ ...n, hand: 'R' }));
  const L = eighths('C3 D3 E3 F3 G3').map((n) => ({ ...n, hand: 'L' }));
  const notes = [...R, ...L].sort((a, b) => a.start - b.start || a.midi - b.midi);
  const res = fingerSong({ notes });
  assert.equal(notes.map((n, i) => `${n.hand}${res.fingers[i]}`).join(' '), 'L5 R1 L4 R2 L3 R3 L2 R4 L1 R5');
});

// A song file in the importer's layout: one note per line.
function songText(notes, { trailingNewline = true } = {}) {
  const lines = notes.map((n) => '    ' + JSON.stringify(n));
  return [
    '{',
    '  "title": "Test",',
    '  "artist": "Nobody",',
    '  "source": "abc",',
    '  "fps": 60,',
    '  "notes": [',
    lines.join(',\n'),
    '  ],',
    '  "bars": [0,2.5],',
    '  "lowestMidi": 48,',
    '  "highestMidi": 72',
    '}',
  ].join('\n') + (trailingNewline ? '\n' : '');
}
const SONG_NOTES = [
  { midi: 48, hand: 'L', start: 0, dur: 1.5 },
  { midi: 60, hand: 'R', start: 0, dur: 0.25 },
  { midi: 62, hand: 'R', start: 0.25, dur: 0.25 },
  { midi: 64, hand: 'R', start: 0.5, dur: 0.25 },
  { midi: 65, hand: 'R', start: 0.75, dur: 0.25, fingerFixed: 4 },
  { midi: 67, hand: 'R', start: 1, dur: 0.25 },
  { midi: 55, hand: 'L', start: 1.5, dur: 1.333 },
  { midi: 72, hand: 'R', start: 1.25, dur: 1.5 },
];
const run = (...args) => spawnSync(process.execPath, [SCRIPT, ...args], { encoding: 'utf8' });
const withoutFingers = (text) => text.replace(/,"finger":\d/g, '');

test('CLI: unknown or missing arguments print usage and exit 1', () => {
  for (const args of [[], ['--bogus'], ['a.json', '--bogus'], ['a.json', 'b.json'], ['a.json', '--out']]) {
    const r = run(...args);
    assert.equal(r.status, 1, `args ${JSON.stringify(args)}`);
    assert.match(r.stderr, /usage: node tools\/fingering\.mjs <song\.json> \[--out <file>\]/);
  }
});

test('CLI: rewrites in place, only adds "finger" as the last key, byte-identical on a second run', () => {
  const dir = mkdtempSync(join(tmpdir(), 'fingering-'));
  for (const trailingNewline of [true, false]) {
    const file = join(dir, `song-${trailingNewline}.json`);
    const original = songText(SONG_NOTES, { trailingNewline });
    writeFileSync(file, original);
    const r1 = run(file);
    assert.equal(r1.status, 0, r1.stderr);
    assert.match(r1.stdout, /right hand: 6 notes/);
    assert.match(r1.stdout, /left hand: 2 notes/);
    assert.match(r1.stdout, /hard constraints {2}all met/);
    const once = readFileSync(file, 'utf8');
    assert.equal(withoutFingers(once), original, 'everything except the fingers is unchanged');
    const song = JSON.parse(once);
    song.notes.forEach((n, i) => {
      const keys = Object.keys(n);
      assert.equal(keys[keys.length - 1], 'finger');
      assert.ok([1, 2, 3, 4, 5].includes(n.finger));
      assert.deepEqual(Object.keys(SONG_NOTES[i]).concat('finger'), keys);
    });
    assert.equal(song.notes[4].finger, 4, 'fingerFixed is respected');
    assert.equal(once.endsWith('}\n'), trailingNewline);
    const r2 = run(file);
    assert.equal(r2.status, 0, r2.stderr);
    assert.equal(readFileSync(file, 'utf8'), once, 'second run is byte-identical');
    assert.equal(r2.stdout, r1.stdout);
  }
});

test('CLI: a hard constraint that cannot be met still writes the file, reports it, and exits 3', () => {
  const dir = mkdtempSync(join(tmpdir(), 'fingering-'));
  const file = join(dir, 'bad.json');
  // two octaves at once in the right hand
  writeFileSync(file, songText([{ midi: 48, hand: 'R', start: 0, dur: 1 }, { midi: 72, hand: 'R', start: 0, dur: 1 }, { midi: 36, hand: 'L', start: 0, dur: 1 }]));
  const r = run(file);
  assert.equal(r.status, 3, r.stderr);
  assert.match(r.stdout, /hard constraints {2}NOT MET, 1 time\(s\):\n {4}note #1 \(C5 at 0 s\): stretch of 24 semitones/);
  assert.ok(JSON.parse(readFileSync(file, 'utf8')).notes.every((n) => [1, 2, 3, 4, 5].includes(n.finger)));
});

test('CLI: --out writes elsewhere and leaves the input untouched', () => {
  const dir = mkdtempSync(join(tmpdir(), 'fingering-'));
  const file = join(dir, 'in.json'), out = join(dir, 'out.json');
  const original = songText(SONG_NOTES);
  writeFileSync(file, original);
  const r = run(file, '--out', out);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(readFileSync(file, 'utf8'), original);
  assert.equal(withoutFingers(readFileSync(out, 'utf8')), original);
});

test('writeFingers replaces an old finger and moves it to the end', () => {
  const text = '{"notes": [{"finger": 2, "midi": 60, "hand": "R"}, {"midi": 62, "finger": 1, "hand": "R"}, {"midi": 64, "hand": "R", "finger": 5}]}';
  assert.equal(
    writeFingers(text, [3, 4, 1]),
    '{"notes": [{"midi": 60, "hand": "R", "finger": 3}, {"midi": 62, "hand": "R", "finger": 4}, {"midi": 64, "hand": "R", "finger": 1}]}',
  );
});
