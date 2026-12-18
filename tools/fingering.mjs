#!/usr/bin/env node
// Piano fingering for song files: adds "finger": 1..5 (1 = thumb, 5 = little finger) to every
// note, per hand, and prints a summary per hand.
//
// usage: node tools/fingering.mjs <song.json> [--out <file>]
// exit 0 done; 1 bad arguments; 2 error; 3 written, but a hard constraint could not be met
//
// Without --out the song file is rewritten in place. Each note gains "finger" as its last key;
// every other byte of the file stays as it was. A note may carry "fingerFixed": n (a human
// override): that note keeps finger n and the rest of the hand is fitted around it.
//
// Method: the ergonomic model of Parncutt, Sloboda, Clarke, Raekallio and Desain (1997),
// "An ergonomic model of keyboard fingering for melodic fragments". Every fingering of a hand
// is scored by how awkward it is (stretches, hand-position changes, weak fingers, thumb and
// little finger on black keys, ...) and the least awkward one is kept. The search is dynamic
// programming over events (a single note or a chord). The left hand is the right hand mirrored:
// its pitches are negated, so one rule set serves both; black/white is always read from the
// real key. After a rest the hand moves freely; on a slow step (SLOW_MOVE or more from one start
// to the next, nothing held) only the costs of a leap are dropped. A run of notes that comes back
// (REPEAT_MIN_EVENTS or more events with the same pitches) gets one fingering when that costs
// little. Node built-ins only.
import { readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

export const CHORD_WINDOW = 0.03; // s: notes starting this close together form one chord
export const HOLD_TOLERANCE = 0.03; // s: a note ending less than this after the next start counts as released
export const SILENCE = 0.5; // s: a rest longer than this lets the hand move freely
export const SLOW_MOVE = 0.75; // s: this long from one start to the next, with nothing held, makes a leap cost nothing
export const REPEAT_MIN_EVENTS = 6; // a repeated run is at least this many events with the same pitches
export const REPEAT_BUDGET = 6; // points the hand's cost may rise per occurrence changed to unify a repeated run

// Right hand, lower finger -> higher finger, interval in semitones from the lower finger's key to
// the higher finger's key (negative = the higher finger plays below, i.e. a crossing).
// Columns: MinPrac, MinComf, MinRel, MaxRel, MaxComf, MaxPrac.
export const SPANS = {
  '1-2': [-5, -3, 1, 5, 8, 10],
  '1-3': [-4, -2, 3, 7, 10, 12],
  '1-4': [-3, -1, 5, 9, 12, 14],
  '1-5': [-1, 1, 7, 10, 13, 15],
  '2-3': [1, 1, 1, 2, 3, 5],
  '2-4': [1, 1, 3, 4, 5, 7],
  '2-5': [2, 2, 5, 6, 8, 10],
  '3-4': [1, 1, 1, 2, 2, 4],
  '3-5': [1, 1, 3, 4, 5, 7],
  '4-5': [1, 1, 1, 2, 3, 5],
};
// One finger moving to another key: no span is comfortable except staying put.
const SAME_FINGER = [0, 0, 0, 0, 0, 0];
const MIN_PRAC = 0, MIN_COMF = 1, MIN_REL = 2, MAX_REL = 3, MAX_COMF = 4, MAX_PRAC = 5;

// Points per rule. Starting values follow the paper as remembered (not checked against it);
// "tuned" marks a value raised so the reference passages in fingering.test.mjs come out as in
// method books, "added" a rule that is not in the paper.
export const WEIGHTS = {
  stretch: 2, // per semitone outside the comfortable span
  smallSpanThumb: 1, // per semitone below the relaxed span, finger pair with the thumb
  smallSpan: 2, // the same, finger pair without the thumb
  largeSpanThumb: 1, // per semitone above the relaxed span, finger pair with the thumb
  largeSpan: 2, // the same, finger pair without the thumb
  jump: 2, // added: a move beyond the practical span (allowed only as a hand-position change)
  sameFinger: 8, // added: one finger moving straight on to another key, so the line cannot be joined
  positionFull: 2, // full change of hand position (first and third of three notes, thumb between)
  positionHalf: 1, // any other change of hand position
  positionSize: 1, // per semitone that a position change reaches beyond the comfortable span
  weak4: 2, // tuned (from 1): each use of finger 4, the least independent finger
  weak5: 1, // each use of finger 5
  threeFourFive: 1, // fingers 3, 4 and 5 on three notes in a row, in any order
  threeToFour: 1, // finger 3 followed by finger 4
  fourToThree: 1, // added: finger 4 followed by finger 3
  fourOnBlack: 1, // finger 4 on a black key with white keys before and after
  thumbOnBlack: 1, // thumb on a black key ...
  thumbOnBlackNeighbour: 4, // tuned (from 2): ... plus this for a white key before, and again for one after
  fiveOnBlackNeighbour: 2, // little finger on a black key: this for a white key before, and again after
  passSameLevel: 2, // tuned (from 1): thumb passes under (or a finger over) between two white or two black keys
  passThumbOnBlack: 3, // ... from a white key below to the thumb on a black key above
  violation: 1e6, // a hard constraint broken (only when nothing else is possible)
};

const EPS = 1e-9;
const NAMES = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'];
export const noteName = (midi) => NAMES[((midi % 12) + 12) % 12] + (Math.floor(midi / 12) - 1);
const isBlack = (midi) => [1, 3, 6, 8, 10].includes(((midi % 12) + 12) % 12);

// The span between finger fa on (mirrored) pitch pa and finger fb on pb, as the table reads it.
function span(fa, pa, fb, pb) {
  if (fa === fb) return { row: SAME_FINGER, d: pb - pa, thumb: fa === 1 };
  if (fa < fb) return { row: SPANS[`${fa}-${fb}`], d: pb - pa, thumb: fa === 1 };
  return { row: SPANS[`${fb}-${fa}`], d: pa - pb, thumb: fb === 1 };
}
const practical = (row, d) => d >= row[MIN_PRAC] && d <= row[MAX_PRAC];
const comfortable = (row, d) => d >= row[MIN_COMF] && d <= row[MAX_COMF];

// Stretch rule (left out on a slow step) + small-span and large-span rules.
function spanCost({ row, d, thumb }, W, stretch = true) {
  let c = 0;
  if (stretch && d > row[MAX_COMF]) c += W.stretch * (d - row[MAX_COMF]);
  else if (stretch && d < row[MIN_COMF]) c += W.stretch * (row[MIN_COMF] - d);
  if (d > row[MAX_REL]) c += (thumb ? W.largeSpanThumb : W.largeSpan) * (d - row[MAX_REL]);
  else if (d < row[MIN_REL]) c += (thumb ? W.smallSpanThumb : W.smallSpan) * (row[MIN_REL] - d);
  return c;
}

// Finger fa on key ka, then finger fb on key kb, where kb belongs to event `step`. After a rest
// (step.rest) the hand moves freely; on a slow step (step.slow) the leap costs are left out: the
// stretch beyond the comfortable span, the jump and the same-finger cost.
function horizontalCost(fa, ka, fb, kb, step, W) {
  let c = 0;
  if (fa === 3 && fb === 4) c += W.threeToFour;
  if (fa === 4 && fb === 3) c += W.fourToThree;
  if (step.rest || (fa === fb && ka.p === kb.p)) return c;
  const s = span(fa, ka.p, fb, kb.p);
  c += spanCost(s, W, !step.slow);
  if (!step.slow && !practical(s.row, s.d)) c += W.jump;
  if (!step.slow && fa === fb) c += W.sameFinger;
  if (fa !== fb && (fa === 1 || fb === 1) && s.d < 0) {
    // thumb passing: the other finger plays below the thumb
    const thumbKey = fa === 1 ? ka : kb, other = fa === 1 ? kb : ka;
    if (thumbKey.black === other.black) c += W.passSameLevel;
    else if (thumbKey.black) c += W.passThumbOnBlack;
  }
  return c;
}

// Position-change count and size rules: first and third of three consecutive events.
function positionChangeCost(fa, ka, fc, kc, middle, W) {
  if (fa === fc && ka.p === kc.p) return 0;
  const s = span(fa, ka.p, fc, kc.p);
  if (comfortable(s.row, s.d)) return 0;
  const lo = Math.min(ka.p, kc.p), hi = Math.max(ka.p, kc.p);
  const full = !practical(s.row, s.d) && middle.some((m) => m.f === 1 && m.key.p > lo && m.key.p < hi);
  const size = s.d > s.row[MAX_COMF] ? s.d - s.row[MAX_COMF] : s.row[MIN_COMF] - s.d;
  return (full ? W.positionFull : W.positionHalf) + W.positionSize * size;
}

// ---------------------------------------------------------------------------------------------
// Events: notes of one hand that start together (within CHORD_WINDOW). Same pitch twice in one
// event is one key. Each event knows the keys still held from earlier events.
// ---------------------------------------------------------------------------------------------
function buildEvents(notes, hand, allowed) {
  const sign = hand === 'L' ? -1 : 1;
  const order = notes.map((_, i) => i).sort((a, b) => notes[a].start - notes[b].start || notes[a].midi - notes[b].midi || a - b);
  const events = [];
  for (const i of order) {
    const n = notes[i];
    let ev = events[events.length - 1];
    if (!ev || n.start - ev.start > CHORD_WINDOW + EPS) {
      ev = { start: n.start, keys: [] };
      events.push(ev);
    }
    let key = ev.keys.find((k) => k.midi === n.midi);
    if (!key) {
      key = { midi: n.midi, p: sign * n.midi, black: isBlack(n.midi), start: n.start, end: n.start + n.dur, notes: [], allowed: [1, 2, 3, 4, 5] };
      ev.keys.push(key);
    }
    key.notes.push(i);
    key.end = Math.max(key.end, n.start + n.dur);
    if (allowed && allowed[i]) {
      key.fixed = true;
      const both = key.allowed.filter((f) => allowed[i].includes(f));
      if (both.length) key.allowed = both;
    }
  }
  let active = [];
  let lastEnd = -Infinity;
  events.forEach((ev, i) => {
    ev.keys.sort((a, b) => a.p - b.p);
    ev.keys.forEach((k, j) => { k.ev = i; k.j = j; });
    const struck = new Set(ev.keys.map((k) => k.midi));
    active = active.filter((k) => k.end > ev.start + HOLD_TOLERANCE + EPS && !struck.has(k.midi));
    ev.held = active.slice();
    // a rest before this event, or a slow step with nothing held
    ev.rest = i > 0 && ev.start - lastEnd > SILENCE + EPS;
    ev.slow = i > 0 && !ev.rest && ev.start - events[i - 1].start >= SLOW_MOVE - EPS && !ev.held.length;
    for (const k of ev.keys) {
      active.push(k);
      lastEnd = Math.max(lastEnd, k.end);
    }
    ev.sounding = [...ev.held, ...ev.keys];
    ev.heldSet = new Set(ev.held);
  });
  events.forEach((ev, i) => {
    const white = (e) => e && e.keys.every((k) => !k.black);
    ev.prevWhite = white(events[i - 1]);
    ev.nextWhite = white(events[i + 1]);
    // where each held key sits in the previous event's sounding list
    ev.heldFrom = i > 0 ? ev.held.map((k) => events[i - 1].sounding.indexOf(k)) : [];
    ev.cands = candidates(ev.keys);
  });
  return events;
}

// Finger tuples for an event's keys (low to high): strictly increasing, from each key's allowed
// fingers, in lexicographic order. Falls back to tuples that break the order only when no
// ordered one exists (conflicting fixed fingers, or more than five keys).
function candidates(keys) {
  const out = [];
  const rec = (j, min, cur) => {
    if (j === keys.length) return out.push(cur.slice());
    for (const f of keys[j].allowed) if (f >= min) { cur.push(f); rec(j + 1, f + 1, cur); cur.pop(); }
  };
  rec(0, 1, []);
  if (out.length) return out;
  if (keys.length > 5) return [keys.map((k, j) => (k.allowed.length === 1 ? k.allowed[0] : Math.min(j + 1, 5)))];
  const any = (j, cur) => {
    if (j === keys.length) return out.push(cur.slice());
    for (const f of keys[j].allowed) { cur.push(f); any(j + 1, cur); cur.pop(); }
  };
  any(0, []);
  return out;
}

// Cost of one event on its own: finger choice, key colours, and every pair of keys sounding
// together (the event's chord, and keys still held from before).
function unaryCost(ev, f, W, problems) {
  const nh = ev.held.length;
  let c = 0;
  for (let j = nh; j < f.length; j++) {
    const k = ev.sounding[j], fj = f[j];
    if (fj === 4) c += W.weak4;
    if (fj === 5) c += W.weak5;
    if (k.black) {
      const nb = (ev.prevWhite ? 1 : 0) + (ev.nextWhite ? 1 : 0);
      if (fj === 1) c += W.thumbOnBlack + W.thumbOnBlackNeighbour * nb;
      if (fj === 5) c += W.fiveOnBlackNeighbour * nb;
      if (fj === 4 && ev.prevWhite && ev.nextWhite) c += W.fourOnBlack;
    }
  }
  for (let y = nh; y < f.length; y++) {
    for (let x = 0; x < y; x++) {
      const kx = ev.sounding[x], ky = ev.sounding[y];
      let bad = null;
      const s = span(f[x], kx.p, f[y], ky.p);
      if (f[x] === f[y]) bad = x < nh ? `finger ${f[x]} is still holding ${noteName(kx.midi)}` : `finger ${f[x]} on two keys of one chord`;
      else if (x >= nh && f[x] > f[y]) bad = `fingers ${f[x]} and ${f[y]} cross inside a chord`;
      else if (!practical(s.row, s.d)) bad = `stretch of ${Math.abs(kx.p - ky.p)} semitones between fingers ${f[x]} and ${f[y]} is beyond reach${x < nh ? ` while ${noteName(kx.midi)} is held` : ''}`;
      c += spanCost(s, W); // also when broken, so the least bad option wins
      if (bad) {
        c += W.violation;
        if (problems) problems.push({ key: ky, reason: bad });
      }
    }
  }
  return c;
}

// The new keys of event `prev` that are no longer held when event `ev` starts.
const released = (prev, ev) => prev.keys.map((k, j) => [k, j]).filter(([k]) => !ev.heldSet.has(k));

function pairCost(prev, ev, ta, tb, W) {
  const from = released(prev, ev);
  if (!from.length) return 0;
  let c = 0;
  for (const [ka, ja] of from) for (let jb = 0; jb < ev.keys.length; jb++) c += horizontalCost(ta[ja], ka, tb[jb], ev.keys[jb], ev, W);
  return c / (from.length * ev.keys.length);
}

function tripleCost(e0, e1, e2, t0, t1, t2, W) {
  let c = 0;
  const from = released(e0, e2);
  if (from.length && !e1.rest && !e2.rest) {
    const middle = e1.keys.map((key, j) => ({ key, f: t1[j] }));
    let s = 0;
    for (const [ka, ja] of from) for (let jc = 0; jc < e2.keys.length; jc++) s += positionChangeCost(t0[ja], ka, t2[jc], e2.keys[jc], middle, W);
    c += s / (from.length * e2.keys.length);
  }
  let n345 = 0;
  for (const a of t0) for (const b of t1) for (const d of t2) if (a !== b && b !== d && a !== d && a >= 3 && b >= 3 && d >= 3) n345++;
  return c + (W.threeFourFive * n345) / (t0.length * t1.length * t2.length);
}

// ---------------------------------------------------------------------------------------------
// Search
// ---------------------------------------------------------------------------------------------

// notes: one hand's notes [{ midi, start, dur }]. allowed: optional per-note list of allowed
// fingers (a fixed finger is a list of one). Returns the finger of every note, the total cost,
// hard-constraint problems, and statistics.
export function fingerHand(notes, hand, { allowed, weights = WEIGHTS } = {}) {
  const W = weights;
  const events = buildEvents(notes, hand, allowed);
  const n = events.length;
  const fingers = new Array(notes.length).fill(null);
  if (!n) return { fingers, cost: 0, problems: [], stats: { ...handStats(events, [], W), repeats: unifyRepeats(events, [], W).repeats } };

  // States: the fingers of every key sounding at an event (held keys first, then the event's own).
  const states = [];
  const succ = []; // succ[i][a][t]: state at event i reached from state a at event i-1 with tuple t
  states[0] = events[0].cands.map((t, ti) => ({ f: t, t: ti }));
  for (let i = 1; i < n; i++) {
    const ev = events[i];
    const map = new Map();
    const list = [];
    succ[i] = states[i - 1].map((A) => {
      const held = ev.heldFrom.map((pos) => A.f[pos]);
      return ev.cands.map((t, ti) => {
        const f = [...held, ...t];
        const id = f.join(',');
        if (!map.has(id)) {
          map.set(id, list.length);
          list.push({ f, t: ti });
        }
        return map.get(id);
      });
    });
    states[i] = list;
  }

  const unary = states.map((list, i) => list.map((S) => unaryCost(events[i], S.f, W)));
  const pairCache = events.map(() => new Map());
  const P = (i, ta, tb) => {
    const k = ta * 4096 + tb;
    let v = pairCache[i].get(k);
    if (v === undefined) pairCache[i].set(k, (v = pairCost(events[i - 1], events[i], events[i - 1].cands[ta], events[i].cands[tb], W)));
    return v;
  };
  const tripleCache = events.map(() => new Map());
  const T = (i, t0, t1, t2) => {
    const k = (t0 * 4096 + t1) * 4096 + t2;
    let v = tripleCache[i].get(k);
    if (v === undefined) tripleCache[i].set(k, (v = tripleCost(events[i - 2], events[i - 1], events[i], events[i - 2].cands[t0], events[i - 1].cands[t1], events[i].cands[t2], W)));
    return v;
  };

  // V[i][a * |cands_i| + t]: least cost of events i+1.. given state a at i-1 and tuple t at i.
  const V = [];
  if (n > 1) V[n - 1] = new Float64Array(states[n - 2].length * events[n - 1].cands.length);
  // step(i, a, t): options for event i+1, given state a at i-1 and tuple t at i
  const options = (i, a, t) => {
    const B = succ[i][a][t];
    const tA = states[i - 1][a].t;
    const nu = events[i + 1].cands.length;
    const vals = new Float64Array(nu);
    for (let u = 0; u < nu; u++) {
      const C = succ[i + 1][B][u];
      vals[u] = unary[i + 1][C] + P(i + 1, t, u) + T(i + 1, tA, t, u) + V[i + 1][B * nu + u];
    }
    return { B, vals };
  };
  for (let i = n - 2; i >= 1; i--) {
    const nt = events[i].cands.length;
    V[i] = new Float64Array(states[i - 1].length * nt);
    for (let a = 0; a < states[i - 1].length; a++) {
      for (let t = 0; t < nt; t++) V[i][a * nt + t] = Math.min(...options(i, a, t).vals);
    }
  }
  const pickLowest = (vals) => {
    let best = Infinity;
    for (const v of vals) if (v < best) best = v;
    for (let j = 0; j < vals.length; j++) if (vals[j] <= best + EPS) return j;
    return 0;
  };

  const path = new Array(n);
  if (n === 1) {
    path[0] = pickLowest(unary[0]);
  } else {
    // first two events together; ties go to the lowest fingers of the first event, then the second
    const nt = events[1].cands.length;
    const starts = new Float64Array(states[0].length * nt);
    for (let a = 0; a < states[0].length; a++) {
      for (let t = 0; t < nt; t++) {
        const B = succ[1][a][t];
        starts[a * nt + t] = unary[0][a] + unary[1][B] + P(1, states[0][a].t, t) + V[1][a * nt + t];
      }
    }
    const j = pickLowest(starts);
    let a = Math.floor(j / nt), t = j % nt;
    path[0] = a;
    for (let i = 1; i < n; i++) {
      const B = succ[i][a][t];
      path[i] = B;
      if (i === n - 1) break;
      const { vals } = options(i, a, t);
      a = B;
      t = pickLowest(vals);
    }
  }

  const searched = path.map((s, i) => events[i].cands[states[i][s].t]);
  const { tuples, repeats } = unifyRepeats(events, searched, W);
  const final = evaluate(events, tuples, 0, n - 1, W);
  events.forEach((ev, i) => ev.keys.forEach((k, j) => { for (const ni of k.notes) fingers[ni] = tuples[i][j]; }));
  return { fingers, cost: final.cost, problems: final.problems, stats: { ...handStats(events, tuples, W), repeats } };
}

// Fingers of every key sounding at event i (held keys first), given each event's finger tuple.
const soundingFingers = (events, tuples, i) => [...events[i].held.map((k) => tuples[k.ev][k.j]), ...tuples[i]];

// Cost and hard-constraint problems of events a..b under the given tuples (costs that reach
// outside a..b are left out).
function evaluate(events, tuples, a, b, W) {
  const problems = [];
  let cost = 0;
  for (let i = a; i <= b; i++) {
    cost += unaryCost(events[i], soundingFingers(events, tuples, i), W, problems);
    if (i > a) cost += pairCost(events[i - 1], events[i], tuples[i - 1], tuples[i], W);
    if (i > a + 1) cost += tripleCost(events[i - 2], events[i - 1], events[i], tuples[i - 2], tuples[i - 1], tuples[i], W);
  }
  return { cost, problems };
}

// Repeated runs: stretches of at least REPEAT_MIN_EVENTS consecutive events whose pitch sets equal
// an earlier, non-overlapping stretch (timing is ignored). Longest first, so a long repeat is
// claimed before its sub-runs; an event belongs to at most one group, and an event with a fixed
// finger ends a run. Returns [{ len, starts }].
function findRepeats(events, minEvents = REPEAT_MIN_EVENTS) {
  const n = events.length;
  const ids = new Map();
  const sig = new Array(n);
  let unique = -1;
  events.forEach((ev, i) => {
    if (ev.keys.some((k) => k.fixed)) { sig[i] = unique--; return; }
    const key = ev.keys.map((k) => k.midi).join(',');
    if (!ids.has(key)) ids.set(key, ids.size);
    sig[i] = ids.get(key);
  });
  const groups = [];
  for (;;) {
    // longest common stretch ending at i and j (i < j) that does not overlap: length <= j - i
    let best = 0, bestEnd = -1;
    let prev = new Int32Array(n), cur = new Int32Array(n);
    for (let i = 0; i < n; i++) {
      cur.fill(0);
      for (let j = i + 1; j < n; j++) {
        if (sig[i] !== sig[j]) continue;
        const len = Math.min((j > 0 ? prev[j - 1] : 0) + 1, j - i);
        cur[j] = len;
        if (len > best) { best = len; bestEnd = i; }
      }
      [prev, cur] = [cur, prev];
    }
    if (best < minEvents) break;
    const pattern = sig.slice(bestEnd - best + 1, bestEnd + 1);
    const starts = [];
    for (let p = 0; p + best <= n;) {
      let match = true;
      for (let x = 0; x < best && match; x++) if (sig[p + x] !== pattern[x]) match = false;
      if (match) { starts.push(p); p += best; } else p++;
    }
    for (const p of starts) for (let x = 0; x < best; x++) sig[p + x] = unique--;
    groups.push({ len: best, starts });
  }
  return groups;
}

// Each repeated run gets one fingering where that costs little. The candidates are the fingerings
// its occurrences got from the search; each is tried on every occurrence and the whole hand is
// costed, so the joins before and after each occurrence count. The cheapest (ties: the earliest
// occurrence's) is applied when it breaks no hard constraint and raises the hand's cost by at most
// REPEAT_BUDGET per occurrence it changes; otherwise the group is left as searched.
function unifyRepeats(events, searched, W) {
  const n = events.length;
  const groups = findRepeats(events);
  let tuples = searched.slice();
  let current = evaluate(events, tuples, 0, n - 1, W);
  const repeats = { groups: groups.length, notes: 0, unified: 0, alreadySame: 0, leftDifferent: 0 };
  const same = (a, b) => a.every((t, x) => t.join() === b[x].join());
  for (const g of groups) {
    for (const p of g.starts) for (let x = 0; x < g.len; x++) repeats.notes += events[p + x].keys.reduce((s, k) => s + k.notes.length, 0);
    const cands = g.starts.map((p) => tuples.slice(p, p + g.len));
    let best = null;
    cands.forEach((c, k) => {
      if (cands.slice(0, k).some((d) => same(c, d))) return;
      const trial = tuples.slice();
      for (const p of g.starts) for (let x = 0; x < g.len; x++) trial[p + x] = c[x];
      const res = evaluate(events, trial, 0, n - 1, W);
      if (!best || res.cost < best.cost - EPS) best = { ...res, trial, c };
    });
    const changed = cands.filter((c) => !same(c, best.c)).length;
    if (!changed) {
      repeats.unified++;
      repeats.alreadySame++;
    } else if (best.problems.length <= current.problems.length && best.cost - current.cost <= REPEAT_BUDGET * changed + EPS) {
      tuples = best.trial;
      current = best;
      repeats.unified++;
    } else repeats.leftDifferent++;
  }
  return { tuples, repeats };
}

// Summary numbers for one hand's chosen fingering.
function handStats(events, tuples, W) {
  const use = { 1: 0, 2: 0, 3: 0, 4: 0, 5: 0 };
  let changes = 0, jumps = 0;
  let largest = null;
  const tuple = (i) => tuples[i];
  const consider = (fa, ka, fb, kb) => {
    if (fa === fb) return;
    const s = span(fa, ka.p, fb, kb.p);
    if (!practical(s.row, s.d)) return;
    const size = Math.abs(ka.p - kb.p);
    if (!largest || size > largest.size) largest = { size, fa, fb, a: ka, b: kb, reach: s.d >= 0 ? s.row[MAX_PRAC] : -s.row[MIN_PRAC] };
  };
  events.forEach((ev, i) => {
    const t = tuple(i);
    ev.keys.forEach((k, j) => { use[t[j]] += k.notes.length; });
    const f = soundingFingers(events, tuples, i);
    for (let y = ev.held.length; y < f.length; y++) for (let x = 0; x < y; x++) consider(f[x], ev.sounding[x], f[y], ev.sounding[y]);
    if (i === 0 || ev.rest) return;
    const prev = events[i - 1], tp = tuple(i - 1);
    let change = false, jump = false;
    for (const [ka, ja] of released(prev, ev)) {
      ev.keys.forEach((kb, jb) => {
        const fa = tp[ja], fb = t[jb];
        if (fa === fb && ka.p === kb.p) return;
        const s = span(fa, ka.p, fb, kb.p);
        if (!comfortable(s.row, s.d)) change = true;
        if (!practical(s.row, s.d)) jump = true;
        else consider(fa, ka, fb, kb);
      });
    }
    if (i >= 2 && !prev.rest) {
      const t0 = tuple(i - 2);
      for (const [ka, ja] of released(events[i - 2], ev)) {
        ev.keys.forEach((kc, jc) => {
          if (t0[ja] === t[jc] && ka.p === kc.p) return;
          const s = span(t0[ja], ka.p, t[jc], kc.p);
          if (!comfortable(s.row, s.d)) change = true;
        });
      }
    }
    if (change) changes++;
    if (jump) jumps++;
  });
  return { use, changes, jumps, largest };
}

// song: a parsed song file. Returns the finger of every note (same order as song.notes), and
// per hand the problems and statistics.
export function fingerSong(song) {
  const fingers = new Array(song.notes.length).fill(null);
  const hands = {};
  song.notes.forEach((n, i) => {
    if (n.hand !== 'R' && n.hand !== 'L') throw new Error(`note ${i}: hand must be "R" or "L", not ${JSON.stringify(n.hand)}`);
    if (n.fingerFixed !== undefined && ![1, 2, 3, 4, 5].includes(n.fingerFixed)) {
      throw new Error(`note ${i}: fingerFixed must be a whole number from 1 to 5, not ${JSON.stringify(n.fingerFixed)}`);
    }
  });
  for (const hand of ['R', 'L']) {
    const idx = [];
    song.notes.forEach((n, i) => { if (n.hand === hand) idx.push(i); });
    const notes = idx.map((i) => song.notes[i]);
    const allowed = notes.map((n) => (n.fingerFixed !== undefined ? [n.fingerFixed] : null));
    const res = fingerHand(notes, hand, { allowed });
    res.fingers.forEach((f, j) => { fingers[idx[j]] = f; });
    hands[hand] = { notes: notes.length, ...res, problems: res.problems.map((p) => ({ ...p, notes: p.key.notes.map((j) => idx[j]) })) };
  }
  return { fingers, hands };
}

// ---------------------------------------------------------------------------------------------
// Writing: insert or replace "finger" in each note object of the original text, so nothing else
// in the file changes.
// ---------------------------------------------------------------------------------------------
function scanJson(text) {
  let i = 0;
  const skip = () => { while (i < text.length && ' \t\n\r'.includes(text[i])) i++; };
  const string = () => {
    i++;
    while (text[i] !== '"') i += text[i] === '\\' ? 2 : 1;
    i++;
  };
  const value = () => {
    skip();
    const start = i;
    if (text[i] === '{') {
      i++;
      const members = [];
      skip();
      if (text[i] === '}') { i++; return { type: 'object', start, end: i, members }; }
      for (;;) {
        skip();
        const keyStart = i;
        string();
        const keyEnd = i;
        skip();
        i++; // ':'
        const v = value();
        members.push({ key: JSON.parse(text.slice(keyStart, keyEnd)), keyStart, keyEnd, value: v });
        skip();
        if (text[i++] === ',') continue;
        return { type: 'object', start, end: i, members };
      }
    }
    if (text[i] === '[') {
      i++;
      const items = [];
      skip();
      if (text[i] === ']') { i++; return { type: 'array', start, end: i, items }; }
      for (;;) {
        items.push(value());
        skip();
        if (text[i++] === ',') continue;
        return { type: 'array', start, end: i, items };
      }
    }
    if (text[i] === '"') { string(); return { type: 'string', start, end: i }; }
    while (i < text.length && !' \t\n\r,]}'.includes(text[i])) i++;
    return { type: 'scalar', start, end: i };
  };
  return value();
}

export function writeFingers(text, fingers) {
  const song = JSON.parse(text);
  const root = scanJson(text);
  const notesMember = root.type === 'object' && root.members.find((m) => m.key === 'notes');
  if (!notesMember || notesMember.value.type !== 'array') throw new Error('song file has no "notes" array');
  const items = notesMember.value.items;
  if (items.length !== fingers.length) throw new Error(`song file has ${items.length} notes but ${fingers.length} fingers were given`);
  const edits = [];
  items.forEach((obj, n) => {
    if (obj.type !== 'object') throw new Error(`note ${n} is not an object`);
    const f = String(fingers[n]);
    const ms = obj.members;
    const fi = ms.findIndex((m) => m.key === 'finger');
    if (fi >= 0 && fi === ms.length - 1) {
      edits.push({ start: ms[fi].value.start, end: ms[fi].value.end, text: f });
      return;
    }
    const colon = ms.length ? text.slice(ms[0].keyEnd, ms[0].value.start) : ':';
    const sep = ms.length > 1 ? text.slice(ms[0].value.end, ms[1].keyStart) : ',';
    if (fi > 0) edits.push({ start: ms[fi - 1].value.end, end: ms[fi].value.end, text: '' });
    else if (fi === 0) edits.push({ start: ms[0].keyStart, end: ms[1].keyStart, text: '' });
    const others = ms.length - (fi >= 0 ? 1 : 0);
    const at = ms.length ? ms[ms.length - 1].value.end : obj.start + 1;
    edits.push({ start: at, end: at, text: (others ? sep : '') + '"finger"' + colon + f });
  });
  edits.sort((a, b) => a.start - b.start);
  const parts = [];
  let pos = 0;
  for (const e of edits) {
    parts.push(text.slice(pos, e.start), e.text);
    pos = e.end;
  }
  parts.push(text.slice(pos));
  const out = parts.join('');

  // check: the result parses to the original with only "finger" set as each note's last key
  const expect = { ...song, notes: song.notes.map((nt, n) => { const { finger, ...rest } = nt; return { ...rest, finger: fingers[n] }; }) };
  if (JSON.stringify(JSON.parse(out)) !== JSON.stringify(expect)) throw new Error('internal error: rewriting the song file would change more than the fingers');
  return out;
}

// ---------------------------------------------------------------------------------------------
// CLI
// ---------------------------------------------------------------------------------------------
const USAGE = 'usage: node tools/fingering.mjs <song.json> [--out <file>]';

export function parseArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--out') {
      if (argv[i + 1] === undefined || args.out !== undefined) return { error: `missing or repeated value for --out` };
      args.out = argv[++i];
    } else if (!a.startsWith('-') && args.song === undefined) args.song = a;
    else return { error: `unknown argument: ${a}` };
  }
  if (args.song === undefined) return { error: 'missing song file' };
  return { args };
}

function describeHand(label, h) {
  const lines = [`${label}: ${h.notes} notes`];
  if (!h.notes) return lines;
  const u = h.stats.use;
  lines.push(`  finger use        ${[1, 2, 3, 4, 5].map((f) => `${f}: ${u[f]}`).join('  ')}`);
  lines.push(`  position changes  ${h.stats.changes}  (of which moves beyond a practical span: ${h.stats.jumps})`);
  const L = h.stats.largest;
  if (L) {
    const at = Math.min(L.a.start, L.b.start);
    lines.push(`  largest stretch   ${L.size} semitones, fingers ${L.fa} and ${L.fb} (${noteName(L.a.midi)} and ${noteName(L.b.midi)} at ${at.toFixed(2)} s); reach of that pair ${L.reach}`);
  } else lines.push('  largest stretch   none');
  const r = h.stats.repeats;
  lines.push(`  repeats           ${r.groups} repeated runs found (${r.notes} notes); unified ${r.unified} (${r.alreadySame} of them already the same); left different ${r.leftDifferent}`);
  if (!h.problems.length) lines.push('  hard constraints  all met');
  else {
    lines.push(`  hard constraints  NOT MET, ${h.problems.length} time(s):`);
    for (const p of h.problems) lines.push(`    note #${p.notes.join(', #')} (${noteName(p.key.midi)} at ${p.key.start} s): ${p.reason}`);
  }
  return lines;
}

function main(argv) {
  const parsed = parseArgs(argv);
  if (parsed.error) {
    console.error(parsed.error + '\n' + USAGE);
    return 1;
  }
  const { song: file, out } = parsed.args;
  const text = readFileSync(file, 'utf8');
  const song = JSON.parse(text);
  const res = fingerSong(song);
  const target = out ?? file;
  writeFileSync(target, writeFingers(text, res.fingers));
  const lines = [`${song.title ?? file}: ${song.notes.length} notes fingered, written to ${target}`];
  lines.push(...describeHand('right hand', res.hands.R), ...describeHand('left hand', res.hands.L));
  console.log(lines.join('\n'));
  return res.hands.R.problems.length || res.hands.L.problems.length ? 3 : 0;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try {
    process.exit(main(process.argv.slice(2)));
  } catch (err) {
    console.error(err.message || err);
    process.exit(2);
  }
}
