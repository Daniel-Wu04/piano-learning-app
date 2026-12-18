// Headless Chrome check of the sheet music page (PianoApp/SheetWeb/index.html).
// Run from anywhere: node PianoApp/SheetWeb/sheet.test.mjs
// Needs Google Chrome at the usual macOS path and the three songs in songs/. No dependencies, no network.
// Screenshots and the Chrome profile go to $SHEET_TEST_OUT (default: <system temp>/sheetweb-test).

import { spawn } from "node:child_process";
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, "../..");
const SONGS_DIR = path.join(REPO, "songs");
const OUT = process.env.SHEET_TEST_OUT || path.join(os.tmpdir(), "sheetweb-test");
const PAGE_URL = pathToFileURL(path.join(HERE, "index.html")).href;
const OWN_FILES = ["index.html", "opensheetmusicdisplay.min.js", "sheet.js"].map(
  (f) => pathToFileURL(path.join(HERE, f)).href,
);
const VIEW = { width: 1180, height: 500 };
const SONGS = ["river-flows-in-you", "daylight", "a-thousand-years"];

const HIT = "rgb(61, 255, 139)";
const MISSED = "rgb(255, 42, 61)";
const NORMAL = "rgb(230, 247, 255)";

let failures = 0;
function report(ok, label, detail = "") {
  if (!ok) failures++;
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? "  " + detail : ""}`);
}
function info(text) {
  console.log("      " + text);
}

// ---------- Chrome over the DevTools protocol ----------

function freePort() {
  return new Promise((resolve, reject) => {
    const server = net.createServer();
    server.listen(0, "127.0.0.1", () => {
      const { port } = server.address();
      server.close(() => resolve(port));
    });
    server.on("error", reject);
  });
}

async function startChrome() {
  const profile = path.join(OUT, "chrome-profile");
  fs.rmSync(profile, { recursive: true, force: true });
  fs.mkdirSync(profile, { recursive: true });
  const port = await freePort();
  const proc = spawn(
    CHROME,
    [
      "--headless=new",
      `--remote-debugging-port=${port}`,
      `--user-data-dir=${profile}`,
      "--allow-file-access-from-files",
      "--no-first-run",
      "--no-default-browser-check",
      "--disable-extensions",
      "--disable-background-networking",
      "--disable-component-update",
      `--window-size=${VIEW.width},${VIEW.height}`,
      "about:blank",
    ],
    { stdio: "ignore" },
  );
  const exited = new Promise((resolve) => proc.once("exit", resolve));
  let page;
  for (let i = 0; i < 150 && !page; i++) {
    try {
      const list = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
      page = list.find((t) => t.type === "page");
    } catch {
      // not listening yet
    }
    if (!page) await new Promise((r) => setTimeout(r, 100));
  }
  if (!page) {
    proc.kill("SIGKILL");
    throw new Error("Chrome did not start");
  }
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    ws.onopen = resolve;
    ws.onerror = () => reject(new Error("DevTools socket failed"));
  });
  let nextId = 0;
  const pending = new Map();
  const listeners = [];
  ws.onmessage = (event) => {
    const msg = JSON.parse(event.data);
    if (msg.id && pending.has(msg.id)) {
      const { resolve, reject } = pending.get(msg.id);
      pending.delete(msg.id);
      if (msg.error) reject(new Error(`${msg.error.message} (${msg.error.code})`));
      else resolve(msg.result);
    } else if (msg.method) {
      for (const listener of listeners) listener(msg);
    }
  };
  const send = (method, params = {}) =>
    new Promise((resolve, reject) => {
      const id = ++nextId;
      pending.set(id, { resolve, reject });
      ws.send(JSON.stringify({ id, method, params }));
    });
  // Runs fn(...args) in the page and returns its (awaited) JSON result.
  const run = async (fn, ...args) => {
    const expression = `(${fn.toString()})(...${JSON.stringify(args)})`;
    const r = await send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
    if (r.exceptionDetails) {
      const e = r.exceptionDetails;
      throw new Error((e.exception && (e.exception.description || e.exception.value)) || e.text);
    }
    return r.result.value;
  };
  const close = async () => {
    try {
      ws.close();
    } catch {
      // already closed
    }
    if (proc.exitCode === null) {
      proc.kill("SIGTERM"); // only the Chrome this script started, by its PID
      const timer = setTimeout(() => proc.exitCode === null && proc.kill("SIGKILL"), 5000);
      await exited;
      clearTimeout(timer);
    }
  };
  return { send, run, close, on: (f) => listeners.push(f), pid: proc.pid };
}

// ---------- page-side helpers (serialised into the page) ----------

function pageFrame() {
  return new Promise((resolve) => {
    const timer = setTimeout(resolve, 500);
    requestAnimationFrame(() =>
      requestAnimationFrame(() => {
        clearTimeout(timer);
        resolve();
      }),
    );
  });
}

// ---------- the test ----------

const songs = {};
for (const name of SONGS) {
  songs[name] = {
    xml: fs.readFileSync(path.join(SONGS_DIR, `${name}.musicxml`), "utf8"),
    sheetText: fs.readFileSync(path.join(SONGS_DIR, `${name}.sheet.json`), "utf8"),
    songText: fs.readFileSync(path.join(SONGS_DIR, `${name}.json`), "utf8"),
  };
  songs[name].sheet = JSON.parse(songs[name].sheetText);
  songs[name].song = JSON.parse(songs[name].songText);
}

fs.mkdirSync(OUT, { recursive: true });
console.log(`Page: ${PAGE_URL}`);
console.log(`Scratch output: ${OUT}`);

const chrome = await startChrome();
const requests = [];
const consoleErrors = [];
let phase = "page load";
chrome.on((msg) => {
  if (msg.method === "Network.requestWillBeSent") requests.push({ url: msg.params.request.url, phase });
  if (msg.method === "Runtime.consoleAPICalled" && (msg.params.type === "error" || msg.params.type === "assert")) {
    consoleErrors.push({ phase, text: msg.params.args.map((a) => a.value ?? a.description).join(" ") });
  }
  if (msg.method === "Runtime.exceptionThrown") {
    const d = msg.params.exceptionDetails;
    consoleErrors.push({ phase, text: "uncaught: " + ((d.exception && d.exception.description) || d.text) });
  }
  if (msg.method === "Log.entryAdded" && msg.params.entry.level === "error") {
    consoleErrors.push({ phase, text: "log: " + msg.params.entry.text + " " + (msg.params.entry.url || "") });
  }
});

async function screenshot(file) {
  await chrome.run(pageFrame);
  const shot = await chrome.send("Page.captureScreenshot", { format: "png" });
  const target = path.join(OUT, file);
  fs.writeFileSync(target, Buffer.from(shot.data, "base64"));
  return target;
}

async function loadSong(name, options) {
  const s = songs[name];
  const t0 = performance.now();
  const result = await chrome.run(
    (xml, sheet, song, opts) =>
      window.sheet.load(xml, sheet, song, opts || undefined).then((r) => ({
        ...r,
        lastLoad: window.sheet.debug.lastLoad(),
      })),
    s.xml,
    s.sheetText,
    s.songText,
    options || null,
  );
  result.wallMs = performance.now() - t0;
  return result;
}

// Positions of the cursor and of a step's first mapped notehead, in view px.
function measureStep(stepNotes) {
  const dbg = window.sheet.debug;
  const box = dbg.scrollElement.getBoundingClientRect();
  const cursor = dbg.cursorElement.getBoundingClientRect();
  let head = null;
  for (const i of stepNotes) {
    const el = dbg.notehead(i);
    if (el) {
      head = el.getBoundingClientRect();
      break;
    }
  }
  const scroller = dbg.scrollElement;
  return {
    step: dbg.cursorStep(),
    cursorLeft: cursor.left,
    cursorTop: cursor.top,
    cursorBottom: cursor.bottom,
    cursorShown: getComputedStyle(dbg.cursorElement).display !== "none",
    headLeft: head ? head.left : null,
    viewLeft: box.left + scroller.clientLeft,
    viewWidth: scroller.clientWidth,
    scrollLeft: scroller.scrollLeft,
    maxScroll: scroller.scrollWidth - scroller.clientWidth,
  };
}

function checkStepPlacement(m, stepIndex) {
  const okLeft = m.headLeft !== null && Math.abs(m.cursorLeft - m.headLeft) <= 3;
  const cursorInContent = m.cursorLeft - m.viewLeft + m.scrollLeft;
  const expected = Math.min(Math.max(cursorInContent - 0.3 * m.viewWidth, 0), m.maxScroll);
  const okScroll = Math.abs(m.scrollLeft - expected) <= 1;
  const okStep = m.step === stepIndex;
  const fraction = (m.cursorLeft - m.viewLeft) / m.viewWidth;
  return {
    ok: okLeft && okScroll && okStep && m.cursorShown,
    text:
      `step=${m.step} cursorLeft-headLeft=${m.headLeft === null ? "no head" : (m.cursorLeft - m.headLeft).toFixed(2)}px ` +
      `scrollLeft=${m.scrollLeft.toFixed(1)} expected=${expected.toFixed(1)} (max ${m.maxScroll}) ` +
      `cursor at ${(fraction * 100).toFixed(1)}% of view`,
  };
}

// Colour of every mapped notehead, and of every drawn notehead, read back from the page.
function readColors(count) {
  const dbg = window.sheet.debug;
  const mapped = [];
  for (let i = 0; i < count; i++) {
    const el = dbg.notehead(i);
    mapped.push(el ? getComputedStyle(el).fill : null);
  }
  const all = [...dbg.scrollElement.querySelectorAll(".vf-notehead")].map((el) => getComputedStyle(el).fill);
  return { mapped, all };
}

function countFingerings() {
  const root = window.sheet.debug.scrollElement;
  const labels = root.querySelectorAll(".osmd-fingering").length;
  // Grace-note fingerings are drawn by Vexflow as text in the grace note's modifiers.
  const grace = [...root.querySelectorAll(".vf-modifiers text")].filter((t) => /^[1-5]$/.test(t.textContent.trim())).length;
  return { labels, grace, total: labels + grace };
}

function systemInfo() {
  const dbg = window.sheet.debug;
  const svgs = dbg.scrollElement.querySelectorAll("svg");
  const r = svgs[0] ? svgs[0].getBoundingClientRect() : { width: 0, height: 0 };
  const g = dbg.osmd.GraphicSheet;
  return {
    svgCount: svgs.length,
    width: r.width,
    height: r.height,
    pages: g.MusicPages.length,
    systems: g.MusicPages.reduce((n, p) => n + p.MusicSystems.length, 0),
    scrollHeight: dbg.scrollElement.scrollHeight,
    clientHeight: dbg.scrollElement.clientHeight,
    docScrollHeight: document.scrollingElement.scrollHeight,
    innerHeight: window.innerHeight,
  };
}

const shots = [];
try {
  await chrome.send("Network.enable");
  await chrome.send("Runtime.enable");
  await chrome.send("Log.enable");
  await chrome.send("Page.enable");
  await chrome.send("Emulation.setDeviceMetricsOverride", {
    width: VIEW.width,
    height: VIEW.height,
    deviceScaleFactor: 2,
    mobile: false,
  });
  const loaded = new Promise((resolve) => chrome.on((m) => m.method === "Page.loadEventFired" && resolve()));
  await chrome.send("Page.navigate", { url: PAGE_URL });
  await loaded;
  const ready = await chrome.run(() => ({
    hasSheet: !!window.sheet,
    messages: window.sheet ? window.sheet.debugMessages.map((m) => m.type) : [],
  }));

  // 1. page load: only its own files, no console errors
  {
    const urls = [...new Set(requests.map((r) => r.url))];
    const foreign = urls.filter((u) => !OWN_FILES.includes(u));
    const missing = OWN_FILES.filter((u) => !urls.includes(u));
    const errors = consoleErrors.filter((e) => e.phase === "page load");
    report(
      foreign.length === 0 && missing.length === 0 && errors.length === 0 && ready.hasSheet && ready.messages[0] === "ready",
      "1. page loads from file:// with only its own 3 files and no console errors",
      `requests=${urls.length} foreign=${foreign.length} errors=${errors.length} firstMessage=${ready.messages[0]}`,
    );
    for (const u of urls) info("request: " + u.replace(pathToFileURL(HERE).href, "<SheetWeb>"));
    for (const e of errors) info("console error: " + e.text);
  }

  // 2 + 3. each song loads, maps its notes, and is one line
  const results = {};
  for (const name of SONGS) {
    phase = `load ${name}`;
    const s = songs[name];
    let r;
    try {
      r = await loadSong(name);
    } catch (e) {
      report(false, `2. ${name}: load`, e.message);
      continue;
    }
    results[name] = r;
    const okCounts = r.ok && r.steps === s.sheet.steps.length && r.measures === s.sheet.measures.length;
    report(
      okCounts,
      `2. ${name}: load resolves ok`,
      `measures=${r.measures} steps=${r.steps} mapped=${r.mappedNotes}/${s.song.notes.length} unmapped=${r.unmappedNotes.length} ` +
        `load=${r.wallMs.toFixed(0)}ms (in page ${r.lastLoad.ms.toFixed(0)}ms)`,
    );
    report(r.unmappedNotes.length === 0, `2. ${name}: every note mapped`, `unmapped=${r.unmappedNotes.length}`);
    for (const i of r.unmappedNotes) {
      const n = s.song.notes[i];
      const step = s.sheet.steps.find((st) => st.notes.includes(i));
      const grace = step && (step.grace || []).includes(i);
      info(`unmapped note ${i}: midi ${n.midi} hand ${n.hand} start ${n.start}s bar ${step ? step.measure : "?"}${grace ? " (grace note)" : ""}`);
    }
    for (const d of r.lastLoad.unmatchedDrawn) info(`drawn note with no song note: bar ${d.measure} pos16 ${d.pos16} midi ${d.midi} hand ${d.hand}${d.grace ? " grace" : ""}`);

    const sys = await chrome.run(systemInfo);
    report(
      sys.width > 5000 && sys.height <= 500 && sys.systems === 1 && sys.svgCount === 1 &&
        sys.scrollHeight <= sys.clientHeight && sys.docScrollHeight <= sys.innerHeight,
      `3. ${name}: one line`,
      `width=${sys.width.toFixed(0)}px height=${sys.height.toFixed(0)}px systems=${sys.systems} pages=${sys.pages} ` +
        `scrollHeight=${sys.scrollHeight}/${sys.clientHeight}`,
    );
    if (name === "a-thousand-years") {
      await chrome.run(() => window.sheet.setTime(0));
      shots.push(["A Thousand Years at the start", await screenshot("4-a-thousand-years-start.png")]);
    }
  }

  // 4. setTime on River
  phase = "setTime";
  const river = songs["river-flows-in-you"];
  await loadSong("river-flows-in-you");
  const steps = river.sheet.steps;
  const last = steps.length - 1;
  for (const k of [0, 1, 50, 200, last]) {
    await chrome.run((t) => window.sheet.setTime(t), steps[k].time);
    const m = await chrome.run(measureStep, steps[k].notes);
    const c = checkStepPlacement(m, k);
    report(c.ok, `4. River setTime(step ${k} time ${steps[k].time})`, c.text);
  }
  {
    const between = [];
    for (const k of [0, 1, 50, 200, last - 1]) {
      const t = (steps[k].time + steps[k + 1].time) / 2;
      const got = await chrome.run((tt) => {
        window.sheet.setTime(tt);
        return window.sheet.debug.cursorStep();
      }, t);
      between.push({ k, t, got });
    }
    const before = await chrome.run(() => {
      window.sheet.setTime(-5);
      return window.sheet.debug.cursorStep();
    });
    const after = await chrome.run(() => {
      window.sheet.setTime(100000);
      return window.sheet.debug.cursorStep();
    });
    report(
      between.every((b) => b.got === b.k) && before === 0 && after === last,
      "4. River setTime between two steps stays on the earlier one",
      between.map((b) => `t=${b.t.toFixed(3)}->${b.got}`).join(" ") + ` before-start->${before} after-end->${after}`,
    );
    const cover = await chrome.run(() => {
      const dbg = window.sheet.debug;
      window.sheet.setTime(0);
      const c = dbg.cursorElement.getBoundingClientRect();
      const staves = [...dbg.scrollElement.querySelectorAll(".vf-stave")].map((s) => s.getBoundingClientRect());
      return {
        top: c.top,
        bottom: c.bottom,
        stavesTop: Math.min(...staves.map((s) => s.top)),
        stavesBottom: Math.max(...staves.map((s) => s.bottom)),
        bg: getComputedStyle(dbg.cursorElement).backgroundColor,
      };
    });
    report(
      cover.top <= cover.stavesTop && cover.bottom >= cover.stavesBottom && /^rgba\(252, 238, 10, 0?\.\d+\)$/.test(cover.bg),
      "4. cursor is a translucent rgb(252,238,10) band covering both staves",
      `cursor ${cover.top.toFixed(0)}-${cover.bottom.toFixed(0)}px, staves ${cover.stavesTop.toFixed(0)}-${cover.stavesBottom.toFixed(0)}px, ${cover.bg}`,
    );
  }

  // 5. setNoteStates
  phase = "setNoteStates";
  const noteCount = river.song.notes.length;
  const hit = Array.from({ length: 20 }, (_, i) => 3 + i * 25);
  const missed = Array.from({ length: 5 }, (_, i) => 17 + i * 97);
  function colorCheck(colors, hitList, missedList) {
    const hitSet = new Set(hitList);
    const missSet = new Set(missedList);
    let wrong = 0;
    colors.mapped.forEach((fill, i) => {
      if (fill === null) return;
      const want = hitSet.has(i) ? HIT : missSet.has(i) ? MISSED : NORMAL;
      if (fill !== want) wrong++;
    });
    const greenAll = colors.all.filter((f) => f === HIT).length;
    const redAll = colors.all.filter((f) => f === MISSED).length;
    const otherAll = colors.all.filter((f) => f !== HIT && f !== MISSED && f !== NORMAL).length;
    return { wrong, greenAll, redAll, otherAll, ok: wrong === 0 && greenAll === hitSet.size && redAll === missSet.size && otherAll === 0 };
  }
  {
    await chrome.run((h, m) => window.sheet.setNoteStates({ hit: h, missed: m }), hit, missed);
    const c1 = colorCheck(await chrome.run(readColors, noteCount), hit, missed);
    report(
      c1.ok,
      "5. setNoteStates colours exactly 20 hit and 5 missed noteheads",
      `wrong mapped=${c1.wrong}; drawn noteheads green=${c1.greenAll} red=${c1.redAll} other=${c1.otherAll}`,
    );
    await chrome.run(() => window.sheet.setNoteStates({ hit: [], missed: [] }));
    const c2 = colorCheck(await chrome.run(readColors, noteCount), [], []);
    report(c2.ok, "5. an empty state restores every notehead", `wrong=${c2.wrong} green=${c2.greenAll} red=${c2.redAll} other=${c2.otherAll}`);
  }

  // 6. speed
  phase = "speed";
  {
    const speed = await chrome.run((lastTime, noteTotal) => {
      const s = window.sheet;
      let t0 = performance.now();
      for (let i = 0; i < 600; i++) s.setTime((lastTime * i) / 599);
      const setTimeMs = (performance.now() - t0) / 600;
      // the same with a style and layout flush after each call, as a frame would do
      t0 = performance.now();
      for (let i = 0; i < 600; i++) {
        s.setTime((lastTime * i) / 599);
        void s.debug.cursorElement.getBoundingClientRect();
      }
      const setTimeFlushMs = (performance.now() - t0) / 600;
      const states = [];
      for (let k = 0; k < 100; k++) {
        const hit = [];
        const missed = [];
        for (let j = 0; j < 200; j++) {
          const index = (k * 3 + j) % noteTotal;
          (j % 4 === 0 ? missed : hit).push(index);
        }
        states.push({ hit, missed });
      }
      t0 = performance.now();
      for (const st of states) s.setNoteStates(st);
      const statesMs = (performance.now() - t0) / 100;
      s.setNoteStates({ hit: [], missed: [] });
      return { setTimeMs, setTimeFlushMs, statesMs };
    }, steps[last].time + 1, noteCount);
    report(speed.setTimeMs < 2, "6. 600 setTime calls average under 2 ms", `${speed.setTimeMs.toFixed(3)} ms each (with a layout flush after each: ${speed.setTimeFlushMs.toFixed(3)} ms)`);
    report(speed.statesMs < 5, "6. 100 setNoteStates calls with 200 notes average under 5 ms", `${speed.statesMs.toFixed(3)} ms each`);
  }

  // 7. fingerings off and on
  phase = "fingerings";
  {
    const before = await chrome.run(countFingerings);
    report(
      before.total === noteCount,
      "7. River draws one fingering per note",
      `${before.total} drawn (${before.labels} labels + ${before.grace} grace-note fingerings) for ${noteCount} notes`,
    );
    const k = 200;
    const hit30 = [];
    for (let s = k - 1; s >= 0 && hit30.length < 30; s--) for (const i of steps[s].notes) if (hit30.length < 30) hit30.push(i);
    const missed3 = steps[k + 1].notes.concat(steps[k + 2].notes).slice(0, 3);
    await chrome.run((t, h, m) => {
      window.sheet.setTime(t);
      window.sheet.setNoteStates({ hit: h, missed: m });
    }, steps[k].time, hit30, missed3);
    const t0 = performance.now();
    await chrome.run(() => window.sheet.setOptions({ fingerings: false }));
    const toggleMs = performance.now() - t0;
    const after = await chrome.run(countFingerings);
    report(after.total === 0, "7. setOptions({fingerings:false}) removes them", `${after.total} left (re-render took ${toggleMs.toFixed(0)} ms)`);
    const m = await chrome.run(measureStep, steps[k].notes);
    const c = checkStepPlacement(m, k);
    report(c.ok, "7. cursor still on step 200 after the re-render", c.text);
    const colors = colorCheck(await chrome.run(readColors, noteCount), hit30, missed3);
    report(colors.ok, "7. note colours survive the re-render", `wrong=${colors.wrong} green=${colors.greenAll} red=${colors.redAll} other=${colors.otherAll}`);
    await chrome.run(() => window.sheet.setOptions({ fingerings: true }));
    const again = await chrome.run(countFingerings);
    const colorsAgain = colorCheck(await chrome.run(readColors, noteCount), hit30, missed3);
    report(again.total === noteCount && colorsAgain.ok, "7. setOptions({fingerings:true}) brings them back", `${again.total} drawn, colours ${colorsAgain.ok ? "kept" : "wrong"}`);
    shots.push([`River at step 200 with 30 notes hit and ${missed3.length} missed`, await screenshot("2-river-step200-hit.png")]);
    await chrome.run(() => window.sheet.setNoteStates({ hit: [], missed: [] }));
  }

  // 8. tap to seek
  phase = "seek";
  {
    await chrome.run((t) => window.sheet.setTime(t), steps[50].time);
    const target = 53;
    const pos = await chrome.run((a, b) => {
      const dbg = window.sheet.debug;
      const first = (notes) => {
        for (const i of notes) if (dbg.notehead(i)) return dbg.notehead(i).getBoundingClientRect();
        return null;
      };
      const ra = first(a);
      const rb = first(b);
      return { ax: ra.left + ra.width / 2, bx: rb.left + rb.width / 2, y: ra.top + ra.height / 2 };
    }, steps[target].notes, steps[target + 1].notes);
    async function click(x, y) {
      for (const type of ["mouseMoved", "mousePressed", "mouseReleased"]) {
        await chrome.send("Input.dispatchMouseEvent", { type, x, y, button: "left", clickCount: 1 });
      }
      return chrome.run(() => window.sheet.debugMessages[window.sheet.debugMessages.length - 1]);
    }
    const m1 = await click(pos.ax, pos.y);
    const m2 = await click(pos.ax + 0.3 * (pos.bx - pos.ax), 40); // near step 53, high above the staff
    const m3 = await click(pos.ax + 0.7 * (pos.bx - pos.ax), pos.y); // nearer step 54
    const ok =
      m1.type === "seek" && m1.time === steps[target].time &&
      m2.type === "seek" && m2.time === steps[target].time &&
      m3.type === "seek" && m3.time === steps[target + 1].time;
    report(
      ok,
      "8. a tap on the score posts seek with the nearest step's time",
      `tap on step ${target}: ${JSON.stringify(m1)}; 30% toward ${target + 1}: ${JSON.stringify(m2)}; 70%: ${JSON.stringify(m3)} ` +
        `(want ${steps[target].time}, ${steps[target].time}, ${steps[target + 1].time})`,
    );
  }

  // 11. drag through the song (real mouse events: press, move in steps, release)
  phase = "drag";
  {
    const mouse = (type, x, y, pressed) =>
      chrome.send("Input.dispatchMouseEvent", {
        type,
        x,
        y,
        button: pressed || type !== "mouseMoved" ? "left" : "none",
        buttons: pressed ? 1 : 0,
        clickCount: type === "mouseMoved" ? 0 : 1,
      });
    const place = (stepIndex) =>
      chrome.run((t) => {
        window.sheet.setTime(t);
        const el = window.sheet.debug.scrollElement;
        const box = el.getBoundingClientRect();
        window.sheet.debugMessages.splice(0);
        window.__clicks = 0;
        if (!window.__clickCounter) {
          window.__clickCounter = true;
          window.addEventListener("click", () => window.__clicks++);
        }
        return { left: box.left + el.clientLeft, width: el.clientWidth, y: box.top + box.height / 2, scrollLeft: el.scrollLeft, step: window.sheet.debug.cursorStep() };
      }, steps[stepIndex].time);
    const readScroll = () => chrome.run(() => ({ scrollLeft: window.sheet.debug.scrollElement.scrollLeft, step: window.sheet.debug.cursorStep() }));
    const readMessages = () =>
      chrome.run(() => ({
        scrub: window.sheet.debugMessages.filter((m) => m.type === "scrub"),
        seeks: window.sheet.debugMessages.filter((m) => m.type === "seek"),
        clicks: window.__clicks,
      }));
    // Press at x0, move to x1 in `count` steps (one animation frame after each), release. `during` runs after step `at`.
    async function drag(x0, x1, y, count, during) {
      await mouse("mouseMoved", x0, y, false);
      await mouse("mousePressed", x0, y, true);
      const trace = [];
      for (let i = 1; i <= count; i++) {
        const x = x0 + ((x1 - x0) * i) / count;
        await mouse("mouseMoved", x, y, true);
        await chrome.run(pageFrame);
        trace.push({ x, ...(await readScroll()) });
        if (during && i === Math.floor(count / 2)) await during(trace);
      }
      await mouse("mouseReleased", x1, y, false);
      await chrome.run(pageFrame);
      return trace;
    }
    const nonDecreasing = (list) => list.every((v, i) => i === 0 || v >= list[i - 1]);
    const nonIncreasing = (list) => list.every((v, i) => i === 0 || v <= list[i - 1]);

    // Drag left by 300 px: later in the song.
    const startStep = 100;
    const t0 = steps[startStep].time;
    const left = await place(startStep);
    const x0 = left.left + 0.75 * left.width;
    let midScroll = null;
    const leftTrace = await drag(x0, x0 - 300, left.y, 12, async (trace) => {
      // Mid-drag the app sends the time it has seek'd to: the cursor moves, the scroll stays under the finger.
      const before = await readScroll();
      await chrome.run((t) => window.sheet.setTime(t), steps[startStep + 30].time);
      const after = await readScroll();
      midScroll = { before: before.scrollLeft, after: after.scrollLeft, step: after.step };
    });
    const leftMsgs = await readMessages();
    const phases = leftMsgs.scrub.map((m) => m.phase);
    const moveTimes = leftMsgs.scrub.filter((m) => m.phase !== "begin").map((m) => m.time);
    const lastLeft = leftMsgs.scrub[leftMsgs.scrub.length - 1];
    report(
      phases[0] === "begin" && phases.filter((p) => p === "begin").length === 1 && phases.filter((p) => p === "move").length >= 1 &&
        phases.filter((p) => p === "end").length === 1 && lastLeft.phase === "end" && phases.indexOf("end") === phases.length - 1,
      "11. a 300 px drag left posts begin, moves and one end, in that order",
      `phases=${phases.join(",")}`,
    );
    report(
      moveTimes.length > 0 && moveTimes.every((t) => t > t0) && nonDecreasing(moveTimes),
      "11. dragging left posts times later than the start time, never going back",
      `start ${t0.toFixed(3)}s; times ${moveTimes.map((t) => t.toFixed(2)).join(" ")}`,
    );
    const expectedLeft = leftTrace.every((p) => Math.abs(p.scrollLeft - (left.scrollLeft + (x0 - p.x))) <= 1.5);
    report(
      expectedLeft && leftTrace[leftTrace.length - 1].scrollLeft > left.scrollLeft + 250,
      "11. during a drag left the score scrolls with the pointer (content follows the finger)",
      `scrollLeft ${left.scrollLeft.toFixed(0)} -> ${leftTrace.map((p) => p.scrollLeft.toFixed(0)).join(" ")}`,
    );
    report(
      midScroll && midScroll.step === startStep + 30 && Math.abs(midScroll.before - midScroll.after) < 0.5,
      "11. setTime during a drag moves the cursor but not the scroll",
      JSON.stringify(midScroll),
    );
    report(
      leftMsgs.seeks.length === 0 && leftMsgs.clicks >= 1,
      "11. the click that follows a drag is swallowed (no seek)",
      `clicks reaching the page=${leftMsgs.clicks} seek messages=${leftMsgs.seeks.length}`,
    );
    // After the lift the app sends the landed time: the next setTime scrolls back to the cursor even when
    // the step did not change.
    const landedStep = (await readScroll()).step;
    await chrome.run((t) => window.sheet.setTime(t), steps[landedStep].time);
    const placed = await chrome.run(measureStep, steps[landedStep].notes);
    const placement = checkStepPlacement(placed, landedStep);
    report(placement.ok, "11. after a drag the next setTime puts the score back under the cursor (same step)", placement.text);

    // A plain click right after a drag still seeks.
    {
      const here = await place(startStep);
      const x = here.left + 0.5 * here.width;
      await mouse("mouseMoved", x, here.y, false);
      await mouse("mousePressed", x, here.y, true);
      await mouse("mouseReleased", x, here.y, false);
      const m = await readMessages();
      report(m.seeks.length === 1 && m.scrub.length === 0, "11. a plain click still posts one seek and no scrub", `seeks=${m.seeks.length} scrub messages=${m.scrub.length}`);
    }

    // A press that moves 6 px stays a tap.
    {
      const here = await place(startStep);
      const x = here.left + 0.5 * here.width;
      await mouse("mouseMoved", x, here.y, false);
      await mouse("mousePressed", x, here.y, true);
      await mouse("mouseMoved", x + 6, here.y, true);
      await mouse("mouseReleased", x + 6, here.y, false);
      const m = await readMessages();
      report(m.seeks.length === 1 && m.scrub.length === 0, "11. a press that moves 6 px is still a tap (one seek, no scrub)", `seeks=${m.seeks.length} scrub messages=${m.scrub.length}`);
    }

    // Drag right by 300 px: earlier in the song.
    {
      const here = await place(startStep);
      const r0 = here.left + 0.25 * here.width;
      const rightTrace = await drag(r0, r0 + 300, here.y, 12);
      const m = await readMessages();
      const times = m.scrub.filter((p) => p.phase !== "begin").map((p) => p.time);
      report(
        m.scrub[0].phase === "begin" && m.scrub[m.scrub.length - 1].phase === "end" && times.length >= 2 && times.every((t) => t < t0) && nonIncreasing(times),
        "11. dragging right posts times earlier than the start time, never going forward",
        `start ${t0.toFixed(3)}s; times ${times.map((t) => t.toFixed(2)).join(" ")}`,
      );
      const expected = rightTrace.every((p) => Math.abs(p.scrollLeft - Math.max(here.scrollLeft - (p.x - r0), 0)) <= 1.5);
      report(
        expected && rightTrace[rightTrace.length - 1].scrollLeft < here.scrollLeft - 250,
        "11. during a drag right the score scrolls back with the pointer",
        `scrollLeft ${here.scrollLeft.toFixed(0)} -> ${rightTrace.map((p) => p.scrollLeft.toFixed(0)).join(" ")}`,
      );
      report(m.seeks.length === 0, "11. no seek after a drag right either", `seek messages=${m.seeks.length}`);
    }
    await chrome.run(() => window.sheet.setTime(0));
  }

  // 10. screenshots of River (A Thousand Years was taken during its load)
  phase = "screenshots";
  {
    await chrome.run(() => {
      window.sheet.setNoteStates({ hit: [], missed: [] });
      window.sheet.setTime(0);
    });
    shots.unshift(["River at the start", await screenshot("1-river-start.png")]);
    const graceStep = steps.findIndex((st) => st.measure === 16 && (st.grace || []).length > 0);
    await chrome.run((t) => window.sheet.setTime(t), steps[graceStep].time);
    shots.push([`River bar 16, step ${graceStep} (first grace note)`, await screenshot("3-river-bar16-grace.png")]);
  }

  // 9. broken input
  phase = "broken input";
  {
    const attempts = [
      ["broken XML", "<score-partwise><part id=\"P1\"><measure>", river.sheetText, river.songText],
      ["text that is not XML (would be a URL to OSMD)", "http://example.invalid/score.musicxml", river.sheetText, river.songText],
      ["broken sheet JSON", river.xml, "{ steps: ", river.songText],
    ];
    for (const [label, xml, sheet, song] of attempts) {
      const r = await chrome.run(
        (x, s, n) => window.sheet.load(x, s, n).then(() => ({ rejected: false }), (e) => ({ rejected: true, message: e && e.message })),
        xml,
        sheet,
        song,
      );
      report(r.rejected && typeof r.message === "string" && r.message.length > 0, `9. load with ${label} rejects`, JSON.stringify(r.message || r));
    }
    const lastMessage = await chrome.run(() => window.sheet.debugMessages[window.sheet.debugMessages.length - 1]);
    info(`last bridge message: ${JSON.stringify(lastMessage)}`);
    const r = await loadSong("river-flows-in-you");
    await chrome.run((t) => window.sheet.setTime(t), steps[50].time);
    const m = await chrome.run(measureStep, steps[50].notes);
    const c = checkStepPlacement(m, 50);
    report(r.ok && r.mappedNotes === results["river-flows-in-you"]?.mappedNotes && c.ok, "9. a valid load afterwards works", `mapped=${r.mappedNotes}; ${c.text}`);
  }

  // console errors over the whole run, and requests after page load
  {
    const later = requests.filter((q) => q.phase !== "page load");
    report(later.length === 0, "1. no requests after page load (all loads, renders, taps)", `${later.length} requests`);
    for (const q of later) info(`request during ${q.phase}: ${q.url.slice(0, 120)}`);
    report(consoleErrors.length === 0, "1. no console errors during the whole run", `${consoleErrors.length} errors`);
    for (const e of consoleErrors) info(`console error during ${e.phase}: ${e.text.slice(0, 200)}`);
  }

  // 10. list the screenshots
  for (const [what, file] of shots) report(fs.existsSync(file) && fs.statSync(file).size > 0, `10. screenshot: ${what}`, file);
} catch (e) {
  report(false, "test run", e.stack || e.message);
} finally {
  await chrome.close();
}

console.log(failures ? `\n${failures} FAIL` : "\nall PASS");
process.exit(failures ? 1 : 0);
