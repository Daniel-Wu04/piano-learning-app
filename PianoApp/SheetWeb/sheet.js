/*
 * Sheet music page: draws a song's score as one horizontal line with OpenSheetMusicDisplay (OSMD),
 * moves a cursor to the current place in the song, and colours notes as they are played.
 *
 * The native app drives it through window.sheet (load, setTime, setNoteStates, setOptions) and hears
 * back through window.webkit.messageHandlers.sheet (ready, loaded, error, seek, scrub).
 * The page never fetches anything: the score and the steps file arrive as strings.
 */
(function () {
  "use strict";

  var COLOR_NORMAL = "#E6F7FF"; // rgb(230,247,255): all notation
  var COLOR_BACKGROUND = "#07060F"; // rgb(7,6,15)
  var COLOR_HIT = "rgb(61, 255, 139)"; // a note played right: neon green
  var COLOR_MISSED = "rgb(255, 42, 61)"; // a missed note: neon red
  var ZOOM = 1.25; // drawing scale; 1.0 is OSMD's default size
  var CURSOR_PAD_X = 2; // px the band reaches beyond the noteheads on each side (left stays within 3 px of the head)
  var CURSOR_PAD_Y = 8; // px the band reaches above and below the staves and the outermost noteheads
  var CURSOR_MIN_WIDTH = 14;
  var CURSOR_VIEW_FRACTION = 0.3; // the cursor sits this far from the left edge of the view
  var DRAG_START_PX = 8; // a press that moves further than this is a drag through the song, not a tap
  var MAX_MESSAGES = 50;

  var container = document.getElementById("score");
  var messages = [];

  // ---------- messages to the native app ----------

  function post(message) {
    messages.push(message);
    if (messages.length > MAX_MESSAGES) messages.splice(0, messages.length - MAX_MESSAGES);
    var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.sheet;
    if (handler && typeof handler.postMessage === "function") {
      try {
        handler.postMessage(message);
      } catch (e) {
        // the bridge refused the message (e.g. not serialisable): nothing more to do here
      }
    }
  }

  function errorText(value) {
    if (value === undefined || value === null) return "Unknown error";
    if (typeof value === "string") return value;
    if (value.message) return String(value.message);
    try {
      return String(value);
    } catch (e) {
      return "Unknown error";
    }
  }

  window.addEventListener("error", function (event) {
    post({ type: "error", message: errorText(event.error || event.message) });
  });
  window.addEventListener("unhandledrejection", function (event) {
    post({ type: "error", message: errorText(event.reason) });
  });

  // ---------- the score ----------

  if (!window.opensheetmusicdisplay || !window.opensheetmusicdisplay.OpenSheetMusicDisplay) {
    post({ type: "error", message: "opensheetmusicdisplay.min.js did not load" });
    return;
  }

  var osmd = new window.opensheetmusicdisplay.OpenSheetMusicDisplay(container, {
    backend: "svg",
    autoResize: false, // one horizontal line: its layout does not depend on the view's width
    renderSingleHorizontalStaffline: true,
    drawTitle: false,
    drawSubtitle: false,
    drawComposer: false,
    drawLyricist: false,
    drawCredits: false,
    drawPartNames: false,
    drawPartAbbreviations: false,
    defaultColorMusic: COLOR_NORMAL,
    pageBackgroundColor: COLOR_BACKGROUND,
    drawFingerings: true,
    fingeringPosition: "above",
    followCursor: false
  });
  // A staffline wider than SheetMaximumWidth (default 32767 px) would be broken into a second line.
  osmd.EngravingRules.SheetMaximumWidth = 1000000;
  osmd.Zoom = ZOOM;

  var cursorEl = document.createElement("div");
  cursorEl.id = "sheet-cursor";

  var fingerings = true;
  var loadToken = 0;
  var state = null; // everything about the loaded song, see load()
  var view = { width: 0, maxScroll: 0 };
  var drag = null; // the press in progress, see "dragging through the song"
  var swallowClick = false; // the click that follows a drag is not a tap
  var realign = false; // after a drag the next showStep scrolls the score back to the cursor

  // ---------- helpers ----------

  function parseJson(text, what) {
    if (typeof text !== "string") throw new Error(what + " must be a string");
    try {
      return JSON.parse(text);
    } catch (e) {
      throw new Error(what + " is not valid JSON: " + errorText(e));
    }
  }

  function validateSheet(sheet, song) {
    if (!sheet || typeof sheet !== "object") throw new Error("sheet JSON must be an object");
    if (!Array.isArray(sheet.measures)) throw new Error("sheet JSON has no measures list");
    if (!Array.isArray(sheet.steps)) throw new Error("sheet JSON has no steps list");
    if (!song || typeof song !== "object" || !Array.isArray(song.notes)) throw new Error("song JSON has no notes list");
    var count = song.notes.length;
    for (var s = 0; s < sheet.steps.length; s++) {
      var step = sheet.steps[s];
      if (!step || typeof step.time !== "number" || typeof step.pos16 !== "number" || !Array.isArray(step.notes)) {
        throw new Error("sheet JSON step " + s + " needs time, pos16 and notes");
      }
      for (var k = 0; k < step.notes.length; k++) {
        var index = step.notes[k];
        if (typeof index !== "number" || index < 0 || index >= count || Math.floor(index) !== index) {
          throw new Error("sheet JSON step " + s + " names note " + index + ", but the song has " + count + " notes");
        }
      }
      if (s > 0 && step.time < sheet.steps[s - 1].time) {
        throw new Error("sheet JSON steps are not in time order at step " + s);
      }
    }
  }

  function checkXml(xml) {
    if (typeof xml !== "string") throw new Error("MusicXML must be a string");
    xml = xml.replace(/^\uFEFF/, ""); // drop a byte-order mark
    // OSMD reads a string that does not start with "<" as a URL and requests it: never let that happen.
    if (!/^\s*</.test(xml)) throw new Error("MusicXML must be XML text starting with '<'");
    var doc = new DOMParser().parseFromString(xml, "application/xml");
    var parserError = doc.getElementsByTagName("parsererror")[0];
    if (parserError) {
      var detail = (parserError.textContent || "").replace(/\s+/g, " ").trim();
      throw new Error("MusicXML is not well-formed XML: " + detail);
    }
    var root = doc.documentElement && doc.documentElement.nodeName;
    if (root !== "score-partwise" && root !== "score-timewise") {
      throw new Error("MusicXML root element must be score-partwise or score-timewise, found " + root);
    }
    return xml;
  }

  function isTieContinuation(note) {
    var tie = note.NoteTie;
    return !!(tie && tie.StartNote && tie.StartNote !== note);
  }

  // Walks the cursor through the whole score once and matches the drawn notes at each position to the song notes of the
  // step at that position, by pitch and staff (right hand = upper staff). Returns song note index -> OSMD Note.
  function mapNotes(sheet, song) {
    var stepByPos = new Map();
    sheet.steps.forEach(function (step, i) {
      stepByPos.set(Math.round(step.pos16 * 1000) / 1000, i);
    });
    var graceSet = new Set();
    sheet.steps.forEach(function (step) {
      (step.grace || []).forEach(function (i) {
        graceSet.add(i);
      });
    });
    var noteOf = new Array(song.notes.length);
    var unmatchedDrawn = []; // drawn notes no song note took, for diagnostics
    var cursor = osmd.cursor;
    cursor.reset();
    var it = cursor.Iterator;
    var guard = 0;
    while (!it.EndReached && guard < 200000) {
      guard++;
      var mIndex = it.CurrentMeasureIndex;
      var measure = sheet.measures[mIndex];
      var pos16 = measure
        ? measure.start16 + it.CurrentRelativeInMeasureTimestamp.RealValue * 16
        : it.CurrentSourceTimestamp.RealValue * 16;
      pos16 = Math.round(pos16 * 1000) / 1000;
      var stepIndex = stepByPos.get(pos16);
      var remaining = stepIndex === undefined ? [] : sheet.steps[stepIndex].notes.filter(function (i) {
        return noteOf[i] === undefined;
      });
      var entries = it.CurrentVoiceEntries || [];
      for (var e = 0; e < entries.length; e++) {
        var ve = entries[e];
        for (var n = 0; n < ve.Notes.length; n++) {
          var note = ve.Notes[n];
          if (note.isRest() || isTieContinuation(note)) continue;
          var midi = note.Pitch.getHalfTone() + 12; // OSMD's half tone 48 is C4 = MIDI 60
          var hand = note.ParentStaff.idInMusicSheet === 0 ? "R" : "L";
          var grace = !!(note.IsGraceNote || ve.IsGrace);
          var pick = -1;
          for (var pass = 0; pass < 2 && pick < 0; pass++) {
            for (var r = 0; r < remaining.length; r++) {
              var idx = remaining[r];
              var sn = song.notes[idx];
              if (sn.midi !== midi || sn.hand !== hand) continue;
              if (pass === 0 && graceSet.has(idx) !== grace) continue; // first try: grace with grace
              pick = r;
              break;
            }
          }
          if (pick >= 0) {
            noteOf[remaining[pick]] = note;
            remaining.splice(pick, 1);
          } else {
            unmatchedDrawn.push({ measure: mIndex + 1, pos16: pos16, midi: midi, hand: hand, grace: grace });
          }
        }
      }
      it.moveToNext();
    }
    cursor.reset();
    return { noteOf: noteOf, unmatchedDrawn: unmatchedDrawn };
  }

  // The notehead element of one note. A chord's notes share one Vexflow note whose heads are listed together:
  // the heads are matched to the notes by height (the lowest head is the lowest pitch).
  function noteheadOf(gnote, chordCache) {
    var heads = gnote.getNoteheadSVGs() || [];
    if (heads.length <= 1) return heads[0] || null;
    var gve = gnote.parentVoiceEntry;
    var cached = chordCache.get(gve);
    if (!cached) {
      var notes = gve.notes.filter(function (g) {
        return !g.sourceNote.isRest();
      });
      cached = new Map();
      if (notes.length === heads.length) {
        var byPitch = notes.slice().sort(function (a, b) {
          return a.sourceNote.Pitch.getHalfTone() - b.sourceNote.Pitch.getHalfTone();
        });
        var byHeight = heads.map(function (h) {
          var r = h.getBoundingClientRect();
          return { el: h, y: r.top + r.height / 2 };
        }).sort(function (a, b) {
          return b.y - a.y;
        });
        byPitch.forEach(function (g, i) {
          cached.set(g, byHeight[i].el);
        });
      }
      chordCache.set(gve, cached);
    }
    return cached.get(gnote) || heads[gnote.vfnoteIndex] || heads[0];
  }

  // After every render: find the drawn elements again, measure them, and put colours and cursor back.
  function refreshGraphics() {
    if (!state) return;
    var page = container.querySelector("svg");
    container.style.paddingTop = "0px";
    if (page) {
      var free = container.clientHeight - page.getBoundingClientRect().height;
      container.style.paddingTop = Math.max(0, Math.floor(free / 2)) + "px";
    }
    if (cursorEl.parentNode !== container) container.appendChild(cursorEl);

    var box = container.getBoundingClientRect();
    var originX = box.left + container.clientLeft - container.scrollLeft;
    var originY = box.top + container.clientTop - container.scrollTop;
    var chordCache = new Map();
    var heads = new Array(state.noteOf.length);
    var rects = new Array(state.noteOf.length);
    var originalFill = new Array(state.noteOf.length);
    var headTop = Infinity;
    var headBottom = -Infinity;
    for (var i = 0; i < state.noteOf.length; i++) {
      var note = state.noteOf[i];
      if (!note) continue;
      var gnote = osmd.EngravingRules.GNote(note);
      var head = gnote ? noteheadOf(gnote, chordCache) : null;
      if (!head) continue;
      heads[i] = head;
      originalFill[i] = head.getAttribute("fill");
      var r = head.getBoundingClientRect();
      rects[i] = { left: r.left - originX, right: r.right - originX };
      headTop = Math.min(headTop, r.top - originY);
      headBottom = Math.max(headBottom, r.bottom - originY);
    }

    // The band covers both staves, and the highest and lowest noteheads on ledger lines.
    var staves = container.querySelectorAll(".vf-stave");
    var top = headTop;
    var bottom = headBottom;
    for (var s = 0; s < staves.length; s++) {
      var sr = staves[s].getBoundingClientRect();
      if (sr.height <= 0) continue;
      top = Math.min(top, sr.top - originY);
      bottom = Math.max(bottom, sr.bottom - originY);
    }
    if (!isFinite(top)) {
      top = 0;
      bottom = container.clientHeight;
    }

    var bands = new Array(state.steps.length);
    var last = null;
    for (var k = 0; k < state.steps.length; k++) {
      var first = null;
      var right = -Infinity;
      var stepNotes = state.steps[k].notes;
      for (var j = 0; j < stepNotes.length; j++) {
        var rect = rects[stepNotes[j]];
        if (!rect) continue;
        if (!first) first = rect;
        right = Math.max(right, rect.right);
      }
      if (first) {
        var left = first.left - CURSOR_PAD_X;
        var width = Math.max(CURSOR_MIN_WIDTH, right + CURSOR_PAD_X - left);
        last = { left: left, width: width, center: (first.left + first.right) / 2, drawn: true };
      } else if (last) {
        last = { left: last.left, width: last.width, center: last.center, drawn: false }; // no drawn note: stay put
      }
      bands[k] = last;
    }
    // A step before the first drawn note borrows the first drawn note's place.
    var firstBand = null;
    for (var b = 0; b < bands.length && !firstBand; b++) if (bands[b]) firstBand = bands[b];
    for (var c = 0; c < bands.length && !bands[c]; c++) bands[c] = firstBand;

    state.heads = heads;
    state.originalFill = originalFill;
    state.bands = bands;
    state.timeMap = buildTimeMap(bands, state.times);
    state.cursorTop = top - CURSOR_PAD_Y;
    state.cursorHeight = bottom - top + 2 * CURSOR_PAD_Y;
    measureView();

    // colours: the new elements start in the normal colour
    var colors = state.colors;
    state.colors = new Map();
    applyColors(colors);
    showStep(state.cursorStep, true);
  }

  function measureView() {
    view.width = container.clientWidth;
    view.maxScroll = Math.max(0, container.scrollWidth - container.clientWidth);
  }

  function showStep(index, force) {
    if (!state || !state.bands.length) return;
    if (index < 0) index = 0;
    if (index >= state.bands.length) index = state.bands.length - 1;
    // While a finger drags the score it owns the scroll: the band moves, scrollLeft does not.
    var dragging = !!(drag && drag.active);
    if (index === state.cursorStep && !force && !(realign && !dragging)) return;
    state.cursorStep = index;
    var band = state.bands[index];
    if (!band) {
      cursorEl.style.display = "none";
      return;
    }
    cursorEl.style.display = "block";
    cursorEl.style.width = band.width + "px";
    cursorEl.style.height = state.cursorHeight + "px";
    cursorEl.style.transform = "translate(" + band.left + "px," + state.cursorTop + "px)";
    var target = band.left - CURSOR_VIEW_FRACTION * view.width;
    if (target < 0) target = 0;
    if (target > view.maxScroll) target = view.maxScroll;
    if (!dragging) {
      container.scrollLeft = target;
      realign = false;
    }
  }

  // Latest step whose time is at or before t; the first step before the song starts.
  function stepAt(t) {
    var times = state.times;
    var lo = 0;
    var hi = times.length - 1;
    if (hi < 0 || t < times[0]) return 0;
    while (lo < hi) {
      var mid = (lo + hi + 1) >> 1;
      if (times[mid] <= t) lo = mid;
      else hi = mid - 1;
    }
    return lo;
  }

  // The drawn steps as { left, time } in score order, for turning a place in the score into a song time.
  // Steps before the first drawn note share that note's band: only the step that really has it is kept.
  function buildTimeMap(bands, times) {
    var list = [];
    for (var i = 0; i < bands.length; i++) {
      var band = bands[i];
      if (!band || !band.drawn) continue;
      var entry = { left: band.left, time: times[i], band: band };
      if (list.length && list[list.length - 1].band === band) list[list.length - 1] = entry;
      else list.push(entry);
    }
    return list;
  }

  // The song time at content position x (px from the left end of the score): linear between the two
  // drawn steps either side of x; the first drawn step's time at or before the first, the last's at or after it.
  function timeAtContentX(x) {
    var map = state.timeMap;
    if (!map.length) return 0;
    if (x <= map[0].left) return map[0].time;
    for (var j = 1; j < map.length; j++) {
      if (map[j].left > x) {
        var a = map[j - 1];
        var b = map[j];
        return a.time + ((x - a.left) / (b.left - a.left)) * (b.time - a.time);
      }
    }
    return map[map.length - 1].time;
  }

  function applyColors(next) {
    var heads = state.heads;
    var current = state.colors;
    current.forEach(function (color, index) {
      if (!next.has(index) && heads[index]) {
        var original = state.originalFill[index];
        if (original === null || original === undefined) heads[index].removeAttribute("fill");
        else heads[index].setAttribute("fill", original);
      }
    });
    next.forEach(function (color, index) {
      if (current.get(index) !== color && heads[index]) heads[index].setAttribute("fill", color);
    });
    state.colors = next;
  }

  function render() {
    osmd.render();
    refreshGraphics();
  }

  // ---------- the API ----------

  function load(musicXml, sheetJson, songJson, options) {
    var token = ++loadToken;
    var t0 = performance.now();
    return Promise.resolve()
      .then(function () {
        var sheet = parseJson(sheetJson, "sheet JSON");
        var song = parseJson(songJson, "song JSON");
        validateSheet(sheet, song);
        var xml = checkXml(musicXml);
        fingerings = !(options && options.fingerings === false);
        state = null;
        cursorEl.style.display = "none";
        osmd.setOptions({ drawFingerings: fingerings });
        return osmd.load(xml).then(function () {
          if (token !== loadToken) throw new Error("Superseded by a newer load");
          return { sheet: sheet, song: song };
        });
      })
      .then(function (input) {
        osmd.render();
        var mapped = mapNotes(input.sheet, input.song);
        var unmapped = [];
        var mappedCount = 0;
        for (var i = 0; i < mapped.noteOf.length; i++) {
          if (mapped.noteOf[i]) mappedCount++;
          else unmapped.push(i);
        }
        state = {
          steps: input.sheet.steps,
          times: input.sheet.steps.map(function (s) {
            return s.time;
          }),
          noteOf: mapped.noteOf,
          unmatchedDrawn: mapped.unmatchedDrawn,
          colors: new Map(),
          cursorStep: 0,
          heads: [],
          originalFill: [],
          bands: [],
          timeMap: []
        };
        container.scrollLeft = 0;
        refreshGraphics();
        var result = {
          ok: true,
          measures: osmd.Sheet.SourceMeasures.length,
          steps: input.sheet.steps.length,
          mappedNotes: mappedCount,
          unmappedNotes: unmapped
        };
        lastLoad = { ms: performance.now() - t0, unmatchedDrawn: mapped.unmatchedDrawn };
        post(Object.assign({ type: "loaded" }, result));
        return result;
      })
      .catch(function (err) {
        var message = errorText(err);
        if (token === loadToken) {
          if (state === null) {
            // The old score was already let go: show nothing rather than a half-loaded score.
            try {
              osmd.clear();
            } catch (e) {
              // nothing was loaded: nothing to clear
            }
            cursorEl.style.display = "none";
          }
          // Otherwise the input was refused before anything changed, and the old score stays usable.
          post({ type: "loaded", ok: false, measures: 0, steps: 0, mappedNotes: 0, unmappedNotes: [], error: message });
        }
        throw new Error(message);
      });
  }

  function setTime(seconds) {
    if (!state) return;
    var t = Number(seconds);
    if (!isFinite(t)) return;
    showStep(stepAt(t), false);
  }

  function setNoteStates(states) {
    if (!state) return;
    var next = new Map();
    var count = state.noteOf.length;
    function add(list, color) {
      if (!Array.isArray(list)) return;
      for (var i = 0; i < list.length; i++) {
        var index = list[i];
        if (typeof index === "number" && index >= 0 && index < count) next.set(index, color);
      }
    }
    add(states && states.missed, COLOR_MISSED);
    add(states && states.hit, COLOR_HIT); // a note listed as both counts as hit
    applyColors(next);
  }

  function setOptions(options) {
    if (!options || typeof options.fingerings !== "boolean") return;
    if (options.fingerings === fingerings) return;
    fingerings = options.fingerings;
    osmd.setOptions({ drawFingerings: fingerings });
    if (!state) return;
    // Grace-note fingerings are made with the notes, so the graphic is made again before the render.
    osmd.updateGraphic();
    render();
  }

  var lastLoad = null;

  // A tap on the score asks the app to jump to the step nearest to it horizontally.
  container.addEventListener("click", function (event) {
    if (swallowClick) {
      swallowClick = false; // this click ends a drag, it is not a tap
      return;
    }
    if (!state || !state.bands.length) return;
    var box = container.getBoundingClientRect();
    var x = event.clientX - box.left - container.clientLeft + container.scrollLeft;
    var best = -1;
    var bestDistance = Infinity;
    for (var i = 0; i < state.bands.length; i++) {
      var band = state.bands[i];
      if (!band || !band.drawn) continue;
      var d = Math.abs(band.center - x);
      if (d < bestDistance) {
        bestDistance = d;
        best = i;
      }
    }
    if (best >= 0) post({ type: "seek", time: state.steps[best].time });
  });

  // ---------- dragging through the song ----------
  //
  // A finger drags the score and the song follows: the content follows the finger, so dragging left goes
  // forward in time and right goes back. The page posts { type: "scrub", phase: "begin" | "move" | "end" }
  // ("move" and "end" with the song time under the cursor position); the app seeks and, when the finger lifts,
  // lands the song and sends the landed time back with setTime. A press that moves only a few px stays a tap.

  // Ends the drag in progress: tells the app, and drops the click that follows the lift.
  function finishDrag() {
    var d = drag;
    drag = null;
    if (d.frame) cancelAnimationFrame(d.frame);
    post({ type: "scrub", phase: "end", time: d.lastTime });
    swallowClick = true;
    realign = true;
  }

  container.addEventListener("pointerdown", function (event) {
    swallowClick = false;
    if (drag && drag.active) finishDrag(); // the lift of the earlier press never arrived
    drag = null;
    if (!event.isPrimary || event.button !== 0 || !state || !state.bands.length || !state.timeMap.length) return;
    var band = state.bands[state.cursorStep];
    if (!band) return;
    drag = { id: event.pointerId, startX: event.clientX, startY: event.clientY, anchor: band.left, active: false, lastTime: 0, frame: 0 };
    try {
      container.setPointerCapture(event.pointerId); // moves and the lift keep arriving when the finger leaves the view
    } catch (e) {
      // not capturable: the drag still works while the pointer stays over the score
    }
  });

  container.addEventListener("pointermove", function (event) {
    if (!drag || event.pointerId !== drag.id || !state) return;
    var d = drag;
    var dx = event.clientX - d.startX;
    if (!d.active) {
      var dy = event.clientY - d.startY;
      if (Math.sqrt(dx * dx + dy * dy) <= DRAG_START_PX) return;
      d.active = true;
      post({ type: "scrub", phase: "begin" });
    }
    var ref = d.anchor - dx; // the place in the score under the cursor position
    d.lastTime = timeAtContentX(ref);
    var target = ref - CURSOR_VIEW_FRACTION * view.width;
    container.scrollLeft = Math.min(Math.max(target, 0), view.maxScroll);
    if (!d.frame) {
      d.frame = requestAnimationFrame(function () {
        d.frame = 0;
        if (drag === d) post({ type: "scrub", phase: "move", time: d.lastTime });
      });
    }
  });

  container.addEventListener("pointerup", function (event) {
    if (!drag || event.pointerId !== drag.id) return;
    if (drag.active) finishDrag();
    else drag = null; // a tap: the click that follows seeks
  });

  container.addEventListener("pointercancel", function (event) {
    if (!drag || event.pointerId !== drag.id) return;
    if (drag.active) finishDrag();
    else drag = null;
  });

  window.addEventListener("resize", function () {
    if (!state) return;
    refreshGraphics();
  });

  window.sheet = {
    load: load,
    setTime: setTime,
    setNoteStates: setNoteStates,
    setOptions: setOptions,
    debugMessages: messages,
    // For tests and debugging only: read-only views of the page's state.
    debug: {
      osmd: osmd,
      cursorElement: cursorEl,
      scrollElement: container,
      notehead: function (index) {
        return state && state.heads[index] ? state.heads[index] : null;
      },
      cursorStep: function () {
        return state ? state.cursorStep : -1;
      },
      lastLoad: function () {
        return lastLoad;
      },
      fingeringsShown: function () {
        return fingerings;
      }
    }
  };

  post({ type: "ready" });
})();
