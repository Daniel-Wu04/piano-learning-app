# Lab log

Append-only. Each entry: tried / result / do instead.

## 2026-12-16 Reading notes from one pixel row per frame

- Tried: sampling a single pixel row of the video per frame to find notes and bar lines.
- Result: notes read fine, but bar lines were mostly missed (a 1-2 px line moves about 4.5 px per
  frame, so it slips between samples), black-key notes started 8 frames late (their label sits
  below the note), and five re-struck keys were merged into the note before.
- Do instead: read bar lines from a tall strip; start black-key notes at the label patch; bridge a
  gap only when label text is seen inside it. All in `tools/import-song.mjs`.

## 2026-12-16 `node --test tools/`

- Tried: `node --test tools/` as a done-criterion.
- Result: Node 24 treats the directory as a module and fails with "Cannot find module".
- Do instead: `node --test` from the repo root, or name the test file.

## 2026-12-16 Fingering: making slow steps fully free

- Tried: treating any step of 0.75 s or more as a free hand move (no cost at all).
- Result: with no context the cost model drifts to the thumb. River's left hand, one note every
  1.85 s, came out using only fingers 1 and 2.
- Do instead: on a slow step drop only the leap costs (stretch, jump, same finger) and keep the
  hand-position costs.

## 2026-12-16 Fingering: matching repeats by phrase and rounded timing

- Tried: cutting each hand into phrases at free moves and matching phrases by pitch plus
  start-to-start timing rounded to 0.05 s.
- Result: almost nothing matched on River. Phrase cuts differ between two statements of the same
  tune, and one note length measures 217 or 233 ms from 60 fps video, either side of the rounding
  boundary.
- Do instead: match runs of at least 6 events by pitch only, longest first.

## 2026-12-16 Pickers in a view redrawn every frame drop taps

- Tried: the controls bar read mode, hands and speed from the practice session, which the app
  replaces on every display frame.
- Result: with the song running, 0 of 5 mode taps and 0 of 4 hand taps took effect; paused, 10 of 10.
  SwiftUI redrew the segmented pickers mid-tap.
- Do instead: controls read a separate settings copy that changes only when a setting changes.

## 2026-12-16 Screen position checked only with simctl launches

- Tried: judging layout from simctl screenshots; two steps saw the screen about 20 px off and
  could not explain it.
- Result: iPadOS gives this landscape-only window a 10 pt top inset when the device is held in
  portrait, 0 in landscape. simctl launches (portrait device) and XCUITest launches differ.
- Do instead: the practice screen ignores the top and bottom safe area and keeps a fixed 20 pt
  bottom margin. In XCUITest set the device orientation to landscape before every launch, or
  element frames come back in portrait coordinates and key taps miss.

## 2026-12-16 Reading app state once right after a tap

- Tried: a UI test read the test-state line immediately after tapping.
- Result: the value was sometimes one render old; a 0.3 s red flash was caught 2 times in 5.
- Do instead: wait for the expected change with a timeout; count events (flashes started) instead
  of sampling a short-lived flag.

## 2026-12-16 Picker taps still dropped after the first fix (about 1 tap in 20)

- Tried: moving the controls' settings off per-frame state (entry above) and calling it fixed
  after 10 of 10 taps.
- Result: over 13 runs the mode-picker test failed twice. The screen's own body still read
  per-frame state (the status text, "is finished"), so it rebuilt the controls bar every frame;
  SwiftUI at times set the old segment back between touch-up and the picker's action.
- Do instead: only small leaf views read per-frame state (the top bar is now its own view). Judge
  an intermittent fix by repetition (40 clean runs), not by ten taps.

## 2026-12-16 Opening a Simulator window for hands-on use

- Tried: `open -a Simulator`, the Simulator.app path under `xcode-select -p`, and
  `open -b com.apple.iphonesimulator`.
- Result: all three fail on this Mac (Xcode 27.3); no Simulator.app was found. Simulators boot and
  run headless through `simctl`, which is all the tests need.
- Do instead: hands-on use goes to the real iPad. Do not promise a simulator window.

## 2026-12-16 `log stream` from the Bash tool

- Tried: `log stream ...` typed directly in the tool's shell (zsh).
- Result: "log: too many arguments": zsh has its own `log` builtin. Inside a `bash script.sh` it works.
- Do instead: always call `/usr/bin/log`.

## 2026-12-16 UI test for "the song does not advance while a finger is down"

- Tried: drag and release, then compare song time.
- Result: passes even with the guard removed, because every drag move sets an absolute time.
- Do instead: hold the finger still at the end of the drag (4 s) at a low playback speed, then
  check the time did not run on.

## 2026-12-16 Break-it proof for a check the engine already makes

- Tried: a spec proof "remove the Listen check from the rewind guard, the Listen test must fail".
- Result: the test still passed. `PracticeSession.keyDown` returns no events in Listen, so no
  wrong key ever reaches the guard; the check is unreachable (kept as a second line of defence).
- Do instead: before writing a break-it proof, follow the event from its source and confirm the
  guard is the only thing stopping it.

## 2026-12-16 UI test for "the song stands still during the countdown" in Wait for me

- Tried: asserting song time does not move during the countdown, in Wait for me.
- Result: passes with the guard removed: after a rewind the song already waits at the bar's first step.
- Do instead: test it in Play in time, where the song would run on (test15's second phase).

## 2026-12-16 A restore step that silently did nothing

- Tried: a break-it script that took a relative path and then changed directory before restoring.
- Result: the restore failed without an error and left the source file mutated; caught only
  because the next output looked wrong.
- Do instead: absolute paths in such scripts, and `cmp` the restored file against the saved copy.

## 2026-12-16 Reading the app's log lines from a simulator

- Tried: `simctl launch --console` and `log show --last`.
- Result: neither shows the app's `Logger.info` lines.
- Do instead: start `log stream --level info --predicate 'subsystem == "..."'` before the launch;
  with several simulators running use `xcrun simctl spawn <id> log stream ...` so each reads only its own.

## 2026-12-16 Swift Testing `#expect` around a mutating call

- Tried: `#expect(value.mutatingCall())`.
- Result: does not compile (`'$0' is immutable`).
- Do instead: call the mutating method first and expect on its result.

## 2026-12-16 Two things only the merge of parallel work showed

- Tried: four agents on disjoint files, each passing its own tests, merged in one pass.
- Result: 3 of 25 tap tests failed on the merged tree. (1) One agent made the compact piano dot
  44 pt wide; another had laid the top bar out to the point for the old 28 pt one, so the bar
  overflowed 1180 pt and the whole screen, keyboard included, became 6 pt wider. (2) A tap gesture
  added next to the existing drag gesture: a 45 pt drag up was taken as a tap and started the song.
- Do instead: a shared view's size goes in the wave's contract next to its name; a second gesture
  on a view is composed with the first (`drag.exclusively(before: tap)`), never added beside it.

## 2026-12-16 A cause named twice before it was probed

- Tried: explaining the drag test's failure from the code (first "the dropdown tap falls through",
  then "a short drag counts as a tap", checked with a 45 pt drag down from the middle).
- Result: both checks passed while the bug stayed; the failing drag was 45 pt up from near the keys.
- Do instead: repeat the failing step exactly as the test does it and print the state after it,
  before naming a cause. A regression case copies the failing shape, not a similar one.

## 2026-12-16 A check script that always exits 0 used as a gate

- Tried: `verify-full.sh ... && device-install.sh ...`, to install only after a pass.
- Result: `verify-full.sh` ends with a simulator shutdown, so it exits 0 whatever the tests did; a
  failing run would have been installed. Caught before it finished and stopped.
- Do instead: `scratchpad/scripts/verify-then-install.sh` reads the summary lines (core, tools,
  sheet page, tap test count with 0 failures, self-play) and installs only when all are there.

## 2026-12-16 Rewind tap tests fail on a loaded Mac

- Tried: running one agent's tap tests while another agent built.
- Result: test15 failed once: the three wrong-key taps landed 2.7, 5.4 and 8.0 s apart, outside
  the 3 s window, so no rewind was due. The tell is `wrong=3 rewinds=0` with the test's
  "tapped at" log line.
- Do instead: no heavy job next to a run whose result gates an install; a failure with that tell
  is re-run alone before anything is changed.

## 2026-12-17 Four simulators at once slow the taps too

- Tried: splitting the tap tests over four simulator clones run at the same time (full check in
  about 8 minutes instead of 14).
- Result: twice in two runs a rewind test failed with the same tell as on 2026-12-16 (`wrong=3
  rewinds=0`, or `wrong=2` with the song already finished): taps came 3.7 to 3.9 s apart, load
  average over 400 from the simulators themselves. test15 both times, test36 once. Each passes
  when run alone.
- Do instead: the four-way run stays, but the check script runs every test that failed in it
  again, one at a time on one simulator, and prints both results. A test counts as failed only
  when it also fails alone. If it keeps costing a re-run, move RewindTests and FixTests to a
  serial pass after the other three groups.

## 2026-12-17 Two test runs on one simulator

- Tried: the four-way check while the microphone builder ran its own tap tests.
- Result: both used simulator wave-C. The check's third group stopped after 6 of 10 tests
  ("Failed to send signal 19 to process"), and four rewind tests failed on slow taps (third time
  for that tell today).
- Do instead: a simulator belongs to one runner; the check gets its own clone when a builder is
  active. Rewind and fix tests run one class at a time after the parallel groups, not inside them.
