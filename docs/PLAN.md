# Overnight build plan

Written 2026-12-16. Status: **approved ("go") and built overnight, steps 1 to 8 plus a step 9 of tap tests**. Nothing is committed.

## What exists by morning

An iPad app that runs in the iPad Simulator on the Mac, with three songs, falling keys, finger numbers,
sheet music, and three ways to play. Installing it on the real iPad and testing with the real piano
happen in the morning, because both need Daniel (see "Morning checklist").

## Decisions already made

| Subject | Decision |
| --- | --- |
| App type | Native iPad app in Swift. A web app cannot work: no iPad version of Safari can receive MIDI (the piano's key-press messages). |
| Piano | Yamaha P-143 or P-145, connected by USB cable to the iPad. |
| Song source | Notes are read from falling-notes piano tutorial videos by a script. No AI model is involved. |
| Difficulty | Easy versions first. |
| Wrong key | The key flashes red, the song keeps waiting, and mistakes are counted for a total at the end. |
| Long notes | Pressing is enough. Holding for the full length is not checked. |
| Ways to play | Wait for me, Listen, Play in time. |
| One-hand practice | The other hand's notes fall in a dim colour and are played for you. |
| Sound | The piano plays the app's notes (sent down the USB cable). **Unverified**: Yamaha's manual could not be read, so this is confirmed in the morning. |
| Keyboard on screen | Zoomed to the range the song uses, C keys labelled (C3, C4). |
| Letters on notes | On at first, with a switch to turn them off. |
| Sheet music | A button swaps the top of the screen between falling keys and sheet music. One continuous scrolling line, current notes highlighted, turning green when played. |
| Fingering | Every note shows which finger to use (1 = thumb to 5 = little finger), worked out from standard piano fingering rules, with a switch to hide it. |
| Colours | As in the tutorial: green right hand, purple left hand, darker shade for black keys, dark background. |
| Git | Nothing is committed or pushed overnight. `songs/` and videos never go to GitHub (copyright). |

## Steps

Each step has a written spec, is built by a builder agent, and is re-checked by the lead before
the next one starts.

### 1. Song importer, finished for River Flows in You

- **Files:** `tools/import-song.mjs`, `tools/import-song.test.mjs`, `.gitignore`,
  `songs/river-flows-in-you.json`, `songs/river-flows-in-you.mid`.
- **What it does:** takes a downloaded video and writes a song file: every note with its key,
  hand, start and length, plus bar lines and tempo. The `.mid` copy is for listening in GarageBand.
- **Starting point:** the test run already read 522 notes (437 right hand, 85 left) at 65 beats
  per minute, and all 522 matched a lit key on the video's keyboard.
- **Done when:**
  - black-key notes start on time (the test run had them about 0.13 s late);
  - every note matches a lit key, and every lit key matches a note, with the 5 leftover lit
    stretches from the test run explained;
  - bar lines are read from whole frames and line up with the notes;
  - the tests pass.

### 2. The other two songs

- **Files:** `songs/daylight.json`, `songs/a-thousand-years.json`, and their `.mid` copies.
- **Done when:** the same checks as step 1 pass for each song.
- **If a video's layout differs** (other colours, other keyboard range): the importer measures
  the layout from the video instead of assuming it. If that still fails, the song is skipped and
  logged, not patched by hand.

### 3. Fingering

- **Files:** `tools/fingering.mjs`, `tools/fingering.test.mjs`; the three song files gain a
  finger number (1 = thumb to 5 = little finger) on every note.
- **What it does:** works out which finger should play each note, per hand, by the standard
  rules piano teachers and method books use: keep the hand in one position while the notes
  fit under five fingers, cross the thumb under (or a finger over) only where a run needs it,
  keep the thumb and little finger off black keys where possible, and prefer comfortable
  stretches between neighbouring fingers. The method is the published one for this problem
  (Parncutt and others' ergonomic fingering model): score every possible fingering of a phrase
  by how awkward it is and keep the least awkward.
- **Where it shows:** a small number on each falling note beside its letter, on the lit key,
  and above the notes in sheet music. One switch turns the numbers off.
- **Done when:**
  - the tests reproduce textbook fingerings for reference passages: C major scale right hand
    up (1 2 3 1 2 3 4 5) and left hand up (5 4 3 2 1 3 2 1), a scale with black keys, a broken
    chord, and a five-finger pattern that must not shift position;
  - no note in the three songs asks for an impossible stretch, and both hands of every chord
    get different fingers.
- **Known limit:** these are sound recommendations, not a teacher's markings for these exact
  arrangements. Fingering is partly taste, so a number can be overridden per note in the song
  file once Daniel has played it.

### 4. Practice engine (no screen)

- **Files:** a Swift package in `PianoCore/` with its tests.
- **What it does:** loads a song file and holds all the rules: which notes are due, wait for the
  right keys, wrong-key counting, speed, looping a section, left / right / both hands, and the
  timing judgement for Play in time.
- **Play in time scoring (default, change if wanted):** a note counts as hit if the right key is
  pressed within 0.15 s of its time at full speed (wider when slowed down). The score is the
  percentage of notes hit.
- **Done when:** its tests pass on the Mac, including chords, repeated notes and loop edges.

### 5. iPad app with falling keys

- **Files:** `PianoApp/` (the Xcode project, made with the `xcodegen` tool from a short settings
  file), with a song list, the falling-keys screen and an on-screen keyboard that can be tapped.
- **Done when:** it builds, runs in the iPad Simulator, and screenshots show the notes, colours,
  letters, finger numbers and key labels matching the tutorial's look for the same moment of the song.

### 6. Piano connection

- **Files:** `PianoApp/MIDI/` and its tests.
- **What it does:** receives key presses over USB, shows connected / not connected, and sends
  notes to the piano for Listen mode and the other hand.
- **Done when:** the tests pass against a fake piano. The real piano is a morning check.

### 7. Ways to play and controls

- **Files:** changes to the practice screen in `PianoApp/`.
- **What it adds:** Wait for me, Listen, Play in time; speed; loop a section; hand choice; the
  letters and finger-number switches; the mistake total and score at the end.
- **Done when:** a script drives each control in the Simulator and the result is checked.

### 8. Sheet music

- **Files:** `tools/musicxml.mjs` (built as its own tool, not inside the importer), which writes `songs/<song>.musicxml`
  (sheet music as data), the `opensheetmusicdisplay` library bundled in the app, and a sheet
  screen in `PianoApp/`.
- **Done when:** each song shows as two staves (right hand on top, left below) with correct key
  signature, bar lines and finger numbers, the current notes are highlighted, and played notes turn green.
- **Known limit:** it will be plainer than a published score. No expression marks,
  and the rhythm spelling may look odd in places. Expect a round of fixes after Daniel sees it.

## How the run behaves

- **Builders:** Sonnet first. If a step fails, Opus gets one attempt. If that fails, the step is
  logged in `docs/LOG.md` and left for Daniel.
- **Order:** steps 1, 4 and 5 are the spine; a failure there stops the run. Step 2 can fail per
  song. If step 3 fails, the app is built without finger numbers. Steps 6, 7 and 8 do not depend on each other, so one failing does not block the others.
- **No reviews, no paid API calls.** Agents run on the Ultra login.
- **New tools installed:** `xcodegen` (Homebrew, the XcodeGen project by yonaskolb) and
  `opensheetmusicdisplay` (npm, BSD licence). Both were checked to be the real packages.
- **Videos:** downloaded to a temp folder outside the repo.

## What tonight cannot do

- Install on the iPad: the Mac has no signing identity yet, and making one needs Daniel to sign
  in to Xcode with his Apple ID.
- Test with the real piano.
- Judge by eye or ear: how the screens look and whether the songs sound right are Daniel's call.

## Morning checklist (about 20 minutes)

1. Read the report: what passed, what failed, what is left.
2. Open the three `.mid` files in GarageBand and say whether each song sounds right.
3. Sign in to Xcode with your Apple ID and plug in the iPad, so the app can be installed.
   With a free Apple ID the app must be reinstalled every 7 days.
4. Plug the piano into the iPad. Check: the app shows "connected", pressing a key lights it on
   screen, and Listen mode makes the piano play.
5. Play the first bars of River Flows in You in Wait for me.

## Day 2 (2026-12-16): decisions and steps 9 to 12

Step 9 (tap tests of every control, `PianoApp/UITests/`) was added and finished after the
overnight run. Daniel then asked for three more things and said go to all three, in this order.

### Decisions (Daniel, 2026-12-16)

| Subject | Decision |
|---|---|
| Scrolling | Drag the falling notes (up/down) or the sheet (left/right) to move through the song, back and forward. |
| Where a drag lands | Near the start of a bar or a note: snap to it. Otherwise stay exactly where it was dropped. "Near" is 0.12 s (my number). A bar wins over a note. |
| After a drag | The song carries on playing if it was playing. |
| Look | Cyberpunk: right hand electric blue, left hand neon red, yellow highlights, cut-corner shapes, grid, glitch title. Replaces "colours as the tutorial". Mockup: scratchpad `mockup/index.html` (not in the repo). |
| Hit effects | Yes: a visible effect when a right key lands, and a shake on a wrong key. |
| Letters and finger numbers | They clashed. The note letter has priority; when both do not fit, the letter shows. Finger numbers stay a switch (View menu). |
| Sharps on black-key notes | The label sits on its own plate, wider than the note. |
| Rewind on mistakes | A switch. 3 wrong keys within 3 s of real time: jump back 5 s, then to the start of that bar; a 4 s countdown; then the song starts. |

Not chosen (he wanted to see visuals first): streak and accuracy counter, stars and best scores.
Song cards drawn from each song's notes are in the mockup he approved.

### Step 10: scrolling through the song by dragging

- New `PianoCore/Sources/PianoCore/ScrubSnap.swift` + tests; changes in `FallingNotesView`,
  `PracticeModel`, `SheetView`, `SheetWeb/sheet.js`, `SheetWeb/index.html`, `sheet.test.mjs`, UI tests.
- Done when: snap rule unit-tested; a drag on the keys view and on the sheet moves song time in
  a tap test; the song keeps playing after a drag; all earlier tests still pass.

### Step 11: Rewind on mistakes

- New `PianoCore/Sources/PianoCore/MistakeRewind.swift` + tests, `PianoApp/Sources/CountdownOverlay.swift`,
  `PianoApp/UITests/RewindTests.swift`; changes in `PracticeModel`, `PracticeView`, `ControlsBar`,
  `PracticePreferences`, `LaunchOptions`.
- Works in Wait for me and Play in time. Keys pressed during the countdown light up but are not
  judged. Never rewinds past the start of a loop.

### Step 12: the Cyberpunk look

- New `PianoApp/Sources/HitEffects.swift`, fonts under `PianoApp/Resources/Fonts/`; changes in
  `Theme`, `FallingNotesView`, `KeyboardView`, `ControlsBar`, `PracticeView`, `ProgressStrip`,
  `SummaryCard`, `SongListView`, `project.yml`, the sheet page's colours, and the tap tests.
- Judged by Daniel's eye against the mockup.
- **Top bar (Daniel, 2026-12-16):** one slim row replaces today's two: song on the left; restart,
  play/pause and speed in the middle; Keys/Sheet, one "Practice" button and the piano status on
  the right. "Practice" opens a panel with way to play, hands, loop, rewind on mistakes, note
  letters and finger numbers. Built in step 12; the tap tests that use the pickers open the panel first.
- **Top bar, refined (Daniel, 2026-12-16):** dropdowns that show the current choice replace the
  three-wide pickers: "way to play" and "hands" are dropdown buttons in the bar itself; the
  Practice panel keeps loop, rewind on mistakes, note letters and finger numbers. Keys/Sheet stays a
  two-way switch. Every control is at least 44 pt tall (iPad finger target); the layout is drawn
  for 1180 x 820 pt, his iPad Air in landscape. The mockup shows it.
- **Finger numbers at hand shifts (Daniel's idea, 2026-12-16):** the finger setting has three
  values: "At hand shifts" (default), "Always", "Off". A hand shift (my rule, measured): the
  hand's place, counted in white keys as where its thumb would sit, moved more than 2 keys from
  where it last was, or the hand returns after a rest of 1.5 s or more; the first note of each
  hand counts too. Numbers shown under this rule: River 76 of 527 notes, Daylight 21 of 532,
  A Thousand Years 60 of 739. The rule goes in PianoCore so it is unit-tested. Built in step 12.
- **Speed control (Daniel, 2026-12-16):** easier than tapping − and +: tapping the speed number
  opens a slider (25 to 150 %, steps of 5) and preset buttons every 20 % (40, 60, 80, 100, 120,
  140). The − and + buttons stay. Built in step 12; shown in the mockup.
- **Themes (Daniel, 2026-12-16):** the app gets Cyberpunk now, built "picker-ready": a look is one
  swappable value (colours, fonts, shapes, effects) so Warm studio and Bold arcade can be added
  later as a small step. No theme picker in the app yet.
- **App icon (Daniel, 2026-12-16):** "Icon B: Glitch keys": a white three-key mark with a red and
  blue offset edge on dark, a yellow line under it. Source drawing: scratchpad `icon/icons.html`.
- **Song library (Daniel, 2026-12-16):** not now. Sizing given to him: one add-song command and
  MIDI import are small; a library screen and adding songs on the iPad are medium; reading any
  tutorial channel automatically is hard.
- **Parallel agents (Daniel, 2026-12-16):** asked for, to go faster. Each agent gets its own copy
  of the tree, its own simulator clone and a disjoint file set; the lead merges and tests.
- **Hand colours, final (Daniel, 2026-12-16):** right hand electric blue, left hand vivid purple,
  a wrong key red (red means only "wrong"). This replaces "blue and red". Reason he gave: the old
  yellow-green was not visible on white keys, so hand colours must be strong on white.
- **Step 11 verified (2026-12-16):** core 156 tests, tools 96, sheet page all PASS, tap tests 19 of
  19, self-play 58 of 58. Still open from it: three wrong keys during the count-in jump forward to
  the start (fix: never rewind to a later time than now).
- **Step 12 groundwork (lead, 2026-12-16), before the parallel wave:** `Theme.swift` (one `Look`
  value), `AppFonts.swift`, `LookControls.swift` (button style, glitch title), fonts, app icon,
  `HandShift` in PianoCore, and in `PracticeModel`: `fingerDisplay`, `showsFinger(forNote:)`,
  `hitMarks`. Sheet-only test helpers moved to `UITests/SheetSupport.swift`.
- **Small look choices made by the lead (Daniel can overrule):** the sheet page gets a yellow
  cursor band, green for a note played right and red for a missed one (it has no hand colours);
  the sheet shows all finger numbers unless the setting is Off; hit sparks also show for notes
  the app plays (Listen), as in the mockup; a finger number shows on a falling note only when the
  note is tall enough for both letter and number (the key to press still shows it).
- **Start button (Daniel, 2026-12-16):** a song must not play by itself when first opened. It
  opens standing still with one large "Start" button over the notes; Start, the play button or
  Restart begins it (same 2 s count-in). Keys pressed before that light up but are not judged.
  "Restart" and "Play again" still start at once. Built by the lead right after the step 12 merge:
  new `StartOverlay.swift`, `UITests/StartTests.swift` (test22); changes in `PracticeModel`
  (`awaitingStart`, `beginSong()`), `PracticeView`, `LaunchOptions` (`-autostart`, which the tap
  tests pass; `-autohit` and `-paused` open without the button), `UITests/Support.swift`.
- **Bluetooth headphones (asked 2026-12-16, nothing built):** possible through the iPad (the P-143
  lists a USB audio interface) but Bluetooth delays sound by roughly 150 to 300 ms, which is
  unpleasant for playing. Recommendation given: stay wired, or a low-latency transmitter.
- **Tap the notes to pause (Daniel, 2026-12-16):** a tap anywhere on the falling notes pauses or
  resumes (before the song has started it starts it); a drag still scrolls and never pauses. A
  play or pause symbol flashes briefly as feedback (lead's addition). The sheet keeps its own tap
  (jump to that bar); a tap that closes an open dropdown does not pause. Built by the lead after
  the step 12 merge: `FallingNotesView.swift`, test23 in `UITests/StartTests.swift`.
- **Step 12 merge fixes (lead, 2026-12-16):** the compact piano dot is 28 pt wide again (44 pt
  overflowed the top bar and widened the screen); tap and drag on the falling notes are one
  gesture, drag first (a short drag up was taken as a tap).

### Step 13: "My pace" mode and the rewind picker (Daniel, 2026-12-16, "Go")

- **"My pace", a fourth mode.** His words: "add a fourth mode that mives the scroll as i play the
  notes so its not time paced". Nothing moves by itself: each right press slides the notes so the
  next note is on the line at once (about 0.15 s). Practising one hand, the other hand's notes
  **sound as they pass** (his answer), each for at least 0.3 s. Lead's choices: the name "My pace";
  the speed slider has no effect in it; no countdown after a rewind in it.
- **Rewind picker.** His words: "rewind five secs is too much maybe make it a couple notes back or
  right before the hard section" and "or rewind it to the last long held note before the messed up
  section, but let us select what sort of rewind method we want". Four methods in the Practice
  panel under the Rewind switch: **2 notes back (default, his answer)**, Bar start, Last long note,
  5 seconds (the old one). All measure from the first of the three wrong keys. "Long" = held at
  least twice the song's median note length (measured: one every 1.2 to 1.8 s in the three songs).
  The 4 s countdown stays (his earlier ruling), except in "My pace".
- **Original versions of the songs (asked 2026-12-16, answer "Later").** The left hand is single
  notes because the sources are EASY tutorials (A Thousand Years: 181 single, 10 two-note; Daylight
  88 single; River 85 single). He wants the easy versions kept and the originals added. Paths
  discussed: River from the original solo-piano recording by audio transcription (free, local);
  the two sung songs from full falling-notes videos. Nothing built.
- **Song note check (researcher, 2026-12-16):** the three song files match their tutorial videos:
  0 confirmed note differences (82 audio flags and 8 label misses all looked at on frames). The
  check caught 95 of 110 planted errors on River. So "A Thousand Years sounds a bit off" is not a
  copying error. Left as likely causes, none built: the app sends no sustain pedal and ends each
  note at its drawn end (the tutorial's sound rings on; weak measurement); the tutorial is in C
  major while the published original is in B-flat major; the easy arrangement's single-note left
  hand. Findings: scratchpad `song-check/FINDINGS.md` (not kept in the repo).
- **Step 13 verified and installed (2026-12-16):** built by two agents in parallel (engine:
  `PracticeSession.swift`; rewind: `MistakeRewind.swift`, model, panel, saved setting,
  `-rewindmethod`), merged by the lead with one fix (the hand colour of a note the app starts
  during a long My pace slide, reasoned from the code, not reproduced). Merged run: core 204
  tests, tools 96, sheet page all PASS, tap tests 30 of 30, self-play 58 of 58; installed on the
  iPad over Wi-Fi. Measured: "2 notes back" is about 0.7 to 1 s back with both hands or the right
  hand, 2.4 to 5.5 s with the left hand alone (its notes are that far apart in the easy versions).
  Not checked by eye or ear: the slide on the real iPad, how the other hand's notes sound through
  the piano in My pace, the open "Rewind to" list.

### Step 14: Sustain for the notes the app plays (Daniel, 2026-12-16, "sure")

- His words: "we do have a sustain pedal on the piano maybe have the sustain wor when we are doing
  slower practice on the non palyin hand, like the left hand notes when i practice my right side".
- Agreed shape: a "Sustain" switch in the Practice panel, on by default, remembered for the whole
  app. With it on, a key the app plays is not let go where its falling bar ends but held until
  the next bar line (a pedal change per bar), never shorter than drawn. Every note the app plays:
  the other hand in Wait for me, Play in time and My pace, both hands in Listen. Let go at once
  on pause, a drag, a jump, a rewind, a loop wrap, a settings change and the end of the song.
  The lit key on screen still follows the drawn note. No pedal message is sent (it might also
  blur the player's own notes; not checked on his piano).
- Also from him the same day: the piano dot shows the piano as connected.
- **Step 14 verified and installed (2026-12-16):** built by one agent (model, saved switch,
  `-sustain`, panel row, `UITests/SustainTests.swift` test29 to test31). Merged run: core 204,
  tools 96, sheet page all PASS, tap tests 33 of 33, self-play 58 of 58; installed on the iPad
  over Wi-Fi (the app could not be opened remotely because the iPad was locked). Not checked: the
  sound on the real piano; a loop wrap or the song's end while keys are held (coded, no test).

## Day 3 (2026-12-17): fixes after the first evening on the real piano

Daniel's report: the loop should start at the bar the app is on; "the save is glitchy"; the rewind
does not go back the way the "Rewind to" choice says; countdown shorter; with no cable the
microphone should hear the piano; after a rewind the first note keeps counting as wrong. He asked
for several agents and a bug review.

### What was found (two read-only bug hunts, every item shown by a probe)

- **Saving works.** Every choice is written and read back. What looked like a save fault:
  the way to play was kept per song (the next song opened in Wait for me); a rewind stuck on a
  bar's first note moved 0.02 s (bar lines sit 1 to 20 ms before their first note in all three
  songs), so the countdown showed and nothing went back; keys were judged while paused, so three
  wrong keys rewound a paused song.
- **First note wrong after a rewind:** the landing was the moment the note is due; Play in time
  gives 0.15 s. Reproduced on River bar 5: the right key 0.25 s after the countdown is "wrong".
- Engine: "2 notes back" went 3 back where steps are under 0.15 s apart (River, 10 places); with
  one hand, the app's hand lost a note starting up to 30 ms before the landing or played it during
  the countdown; a note that could never be hit after a drag released inside a spread chord or a
  hands switch while waiting; a drag past a loop's end counted a loop per frame; the note after a
  loop's end was judged; the score counted replayed notes twice.

### Decisions (Daniel, 2026-12-17)

| Subject | Decision |
|---|---|
| After a rewind | "Notes fall in": countdown with the song still, then the notes fall for 1 second before the first one reaches the line; keys pressed in that second are never wrong. |
| Countdown | 3 seconds (was 4). |
| Loop editor | Opens with "From" on the bar the song is on. Lead's addition: "To" is three bars later; a loop that is on still shows its own bars. |
| Way to play | One choice for the whole app. Hands, speed and loop stay per song. |
| Score | Each note counts once, by the latest try at it, out of the notes played through. |
| Microphone | Measure first: a listener prototype scored on the three songs rendered with a piano sound; no app change until he has seen the numbers. |

Lead's choices he can overrule: the run-up is 1 real second at any speed (the notes start closer
at slow speeds); "Loop this section" and a song opened with a saved loop get the same run-up;
Restart with a loop on goes to the loop; in Wait for me the next step's keys count when pressed
early during a run-up; the keys are not judged while the song is paused or dragged; leaving the
app pauses the song; a change of the way to play cancels a countdown.

### Step 15: the fixes ("go", 2026-12-17)

- Engine (`PracticeSession.swift`, `MistakeRewind.swift`, tests): `seek(to:runUp:)`; keys before
  the landing forgiven; a landing inside a chord moves to the chord's first note; the step cursor
  never skips a note still to play; loop rules (seek past the end, restart, nothing judged after
  the end); the score by latest try; countdown 3 s; the "2 notes back" trouble step.
- App (`PracticeModel`, `PracticePanel`, `PracticePreferences`, `PracticeView`, tap tests 32 to 37
  in `UITests/FixTests.swift`): the run-up after a rewind and for a loop, `currentBar`, keys judged
  only while the song runs, silence on a settings change while paused, the whole-app way to play
  (key `playMode`), pause on leaving the app.

### Left out of step 15

- My pace with a loop in which the chosen hand has no notes spins about 6 loops a second, and a
  loop restart cuts the app's last notes after 75 ms. The plain fix lets the end of a loop play by
  itself, against "nothing moves by itself"; needs Daniel's call.
- A Thousand Years: the song file has an extra bar line at -2.01 s, so app bar N is sheet measure
  N - 1. A data and importer fix; a saved loop for that song would shift by one.
- Loop stepper edits are dropped when the panel closes without "Loop this section".
- Seen, not fixed: a piano key held while the piano is unplugged stays drawn as held; a song opened
  with `-seek` on a note the app plays can send that note from `init`.

### Step 15: checked and on the iPad (2026-12-17)

- Engine 245 tests, tools 96, sheet page 48: all pass. Tap tests: 39; 37 pass with four simulators
  at once, `RewindTests.test15` and `FixTests.test36` fail there (taps over 3 s apart on the loaded
  Mac) and pass alone. Self-play: 58 of 58.
- Three tap tests were brought in line with step 15's rules: `ControlsTests.test11` (a jump 0.02 s
  after a chord now lands on the chord, so it jumps 0.1 s after), `SheetTests.test09b` (keys are
  judged only while the song runs, so it presses play first).
- Installed on the iPad at about 17:10.

### Microphone: what was measured, and the decisions (Daniel, 2026-12-17)

Measured on the three songs rendered with a piano sound (an upper bound for a real room): told the
next 2 steps, the listener hears 96.9 % of notes with 1.0 false keys per 100 notes, 36 ms after the
note starts; blind 92.3 % and 2.7. A fixed loudness bar fails when the sound is 6 dB louder or
quieter. Talking or a TV is heard as keys (15 a minute when told what to expect, 163 blind).

| Question | Decision |
|---|---|
| Build it? | Build it in, try it on the iPad the same evening. |
| Wrong keys heard by the microphone | Flash red and count as wrong, never count towards Rewind on mistakes. |
| When it listens | Whenever no piano is connected and a song is open. A "Microphone" switch in the Practice panel, on by default, remembered for the whole app. |

Known limits told to him: Play in time is judged about 40 ms plus the iPad's input delay late;
talking is heard as keys; the hand the app plays is silent without a cable (the app has no sound
of its own); tap tests cannot test hearing, only the wiring.

### Step 16: the microphone ("go", 2026-12-17)

- Engine and listener: `PianoCore/Sources/PianoCore/PianoListener.swift` (the study's listener plus
  loudness adapting), `PracticeSession.expectedKeys(steps:)`, tests.
- App: `PianoApp/Sources/Mic/MicInput.swift` (audio session `.record` + `.measurement`, input tap,
  listener on its own queue), the model's third input, the switch, `-mic on|off|test`, `-miclog`,
  tap tests 38 to 40 with a test microphone (on-screen keys counted as heard).

### Rewind without a countdown (Daniel, 2026-12-17 evening)

- Decision: "rewind on mistake actually doesnt have a count down just do it a prior to the bar
  start ... i dont like waiting when im trying to repeat one bar. i like how it starts a little
  before the bar." A rewind now runs on at once from one run-up (1 real second) before its landing.
- Built by the lead: `PracticeModel.rewind` no longer starts a countdown; `RewindTests` 15, 26, 28
  and `FixTests` 36 assert no countdown. The countdown code and `CountdownOverlay` are kept,
  unused, until he has tried it.
- Checked: engine 245, tools 96, sheet page 48, self-play 58 of 58, tap tests 39 of 39 (four rewind
  tests only when run alone; `SustainTests` and `PreferencesTests` run separately because the
  four-way run shared simulator wave-C with the microphone builder). On the iPad at 17:39.

### Right key at the wrong time (Daniel, 2026-12-17 evening)

- Found in the code: in Play in time a key counts only within 0.15 s of its note; a right key
  outside that is a red wrong key, counts towards the rewind, and the note is missed as well. In
  Wait for me a right key more than 0.3 s ahead is wrong.
- Decision: "Early/Late label, still rewinds": an off-time right key flashes amber with "Early" or
  "Late" and how much, is not a wrong key, still counts towards the rewind; a rewind caused by
  timing says "Too fast" or "Too slow". He saw it in Play in time.
- He also asked to "learn where i mess up" on the screen. Not built yet; file list put to him.

### Step 17: timing feedback and where the slips are (Daniel's picks are the go, 2026-12-17 evening)

He picked all three: a tag where a note was late, early or missed; marks on the song strip; the
worst bars on the end card with "Loop it". With the earlier pick ("Early/Late label, still
rewinds") that is:

- Engine: `Event.offTime(noteIndex:offset:)`, `earlyCount`, `lateCount`. Play in time: the right
  key up to 0.6 s off (or while its note still sounds) is early or late, not wrong. Wait for me:
  the waited step's key pressed too early is early, not wrong. The 0.15 s hit window is unchanged
  until his own numbers are seen.
- App: amber key flash and a `late 0.18s` / `early 0.18s` / `missed` label at the hit line; a
  rewind caused by timing says "Too fast" or "Too slow"; a slip log for the run, drawn as red and
  amber ticks on the song strip; the three worst bars on the end card, each with "Loop it".
- Lead's choices he can overrule: off-time keys count towards the rewind like wrong keys; slips
  stay through loops and rewinds and clear on Restart; the label shows real seconds.

### Step 16: the microphone, first build on the iPad (2026-12-17, 18:32)

- Merged: the listener with `expectedKeys(steps:)` (engine, 260 tests) and the app wiring
  (`Sources/Mic/MicInput.swift`, the model's third input, the "Microphone" switch after "Sustain",
  `-mic on|off|test`, `-miclog`, tap tests 38 to 40). Checked: tools 96, sheet page 48, tap tests
  42 of 42 in one run (rewind, fix and microphone classes one at a time), self-play 58 of 58.
- The real audio path ran on the simulator (builder's log: `mic: listening rate=44100 ...`,
  `first block frames=4410`, heard keys). Not yet proven on the iPad.
- Loudness adapting is switched off in `MicWorker.begin` (`settings.autoLevel = false`): with it on,
  quiet talking gave 189 to 252 stray keys a minute against 9 off. A gated version is being
  measured; the line goes when it meets the target.
- Open: the input tap delivers blocks of 0.1 s on the simulator (1024 frames were asked for), so a
  heard key can arrive up to 0.1 s late on top of the listener's 36 ms. Fine in Wait for me; in
  Play in time it eats most of the 0.15 s window. Next step if the iPad shows the same block size:
  a low-latency capture and judging a heard key at the time it sounded.
- 18:55: the gated loudness adapting is merged (engine 262 tests) and switched back on in the app
  (`MicWorker.begin` as the builder wrote it). The listener turns itself up only while at least 8
  notes were heard in the last 10 s, and always down for a loud piano. Builder's numbers on the
  rendered songs: quiet talking while expecting 9 stray keys a minute (as with adapting off; 189
  before the gate); next 2 steps at -12 dB 96.9 % right against 93.2 % off. Not yet on the iPad:
  it goes with the next install.

### Step 17 on the iPad (2026-12-17, 19:06)

- Merged from the builder's tree before its report, three-way with the microphone changes
  (`PracticeModel.swift` and `UITests/Support.swift` had overlapping places: both sides kept).
  Lead's addition in the merge: an off-time key heard by the microphone does not count towards the
  rewind, like a wrong key heard by it.
- Checked: engine 280, tools 96, sheet page 48, tap tests 46 (45 in the run;
  `ControlsTests.test05` read "Finished" where it expected "Score" in the four-way run and passed
  alone), self-play 58 of 58. The install also carries the gated loudness adapting.
- Still owed: the builder's report and its last change to `UITests/TimingTests.swift`.
- 19:38 (reinstalled): the builder's report arrived. One change was newer than the merged copy: the end card's
  rows are laid out in a `Grid` (the first layout stretched the card edge to edge). Copied in,
  `TimingTests.test44`, `ControlsTests`, `PaceTests`, `KeyboardTests` pass alone (14 tests), and
  reinstalled. Builder's open points, not decided: "Loop it" on the bar after the last bar line
  loops the bar before it; a row in a song with fewer than two bar lines has a button that does
  nothing; a missed note just before a loop's start can be judged late after a wrap; two engine
  test names still say "wrong" where they now assert early.
