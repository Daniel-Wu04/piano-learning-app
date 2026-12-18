# Piano learning app

An iPad app for learning songs on a real digital piano. Notes fall towards an on-screen keyboard, the app follows the keys you press, and it waits for you, scores you or takes you back a few notes, depending on how you choose to practise.

I built it for my own practice on a Yamaha P-143 and an iPad Air. It hears the piano over a USB cable (MIDI, the piano's key-press messages) or, with no cable, through the iPad's microphone.

## What it does

- **Four ways to play.** *Wait for me* holds the song until you press the right keys. *Listen* plays it for you. *Play in time* keeps moving and scores your timing. *My pace* moves the notes only when you play, so nothing is on a clock.
- **One hand at a time.** Practise the left or the right hand while the app plays the other one through the piano's own speakers.
- **Feedback on timing, not only on wrong keys.** A right key pressed off the beat is marked early or late with how much. Slips are drawn on the song's progress strip, and the end card lists the bars that went worst, each with a button to loop it.
- **Rewind on mistakes.** Three wrong keys in three seconds take you back: two notes, to the start of the bar, to the last long note, or five seconds, whichever you pick.
- **Loop a section, change the speed** (25 to 150 %), and drag the notes to move through the song.
- **Sheet music.** One switch swaps the falling notes for a scrolling score with a cursor; notes turn green as you play them.
- **Finger numbers.** Each note carries a suggested finger, worked out by a script from an ergonomic model of piano fingering. The app can show them always, only where the hand moves, or not at all.
- **No cable needed.** With no piano connected the app listens through the microphone and works out which keys were played. Sound is not recorded or sent anywhere.

## How it is put together

| Folder | What is in it |
| --- | --- |
| `PianoCore/` | A Swift package with every rule of practising and no screen code: which notes are due, how a key is judged, loops, rewinds, scoring, and the listener that turns microphone samples into keys. It runs on the Mac, so its tests need no iPad. |
| `PianoApp/` | The iPad app in SwiftUI: the falling notes, keyboard, controls, the piano connection (`Sources/MIDI/`) and the microphone (`Sources/Mic/`). `UITests/` holds tap tests that drive every control in the simulator. |
| `PianoApp/SheetWeb/` | The sheet music page shown inside the app. It draws the score with [OpenSheetMusicDisplay](https://opensheetmusicdisplay.org), which is bundled with its licence. |
| `tools/` | Node scripts with no dependencies that prepare a song: `import-song.mjs` reads a falling-notes tutorial video frame by frame (through `ffmpeg`) and writes the notes as data, `measure-layout.mjs` measures a video's keyboard layout, `fingering.mjs` adds finger numbers, and `musicxml.mjs` writes the sheet music. |
| `docs/` | `PLAN.md` is the build plan with every decision in order. `LOG.md` records what was tried and did not work. |

The Xcode project is not in the repo. It is generated from `PianoApp/project.yml` by [XcodeGen](https://github.com/yonaskolb/XcodeGen), so the project settings are a short text file that can be read and reviewed.

## Songs are not included

The songs I practise are arrangements of copyrighted music, so their files stay off GitHub. A fresh build has one built-in song, a C major scale, which is enough to try every way to play.

A song is a JSON file of notes (key, hand, start time, length, finger) plus bar lines; `PianoApp/Resources/demo-c-major.json` shows the format. Files placed in a `songs/` folder at the top of the repo are picked up by the next build. A song gets sheet music when `<name>.musicxml` and `<name>.sheet.json`, both written by `tools/musicxml.mjs`, sit next to it.

## Build and run

You need a Mac with Xcode (built with Xcode 27.3) and XcodeGen (`brew install xcodegen`). The app targets iPad on iOS 17 or later, landscape only.

```sh
cd PianoApp
xcodegen generate
open PianoApp.xcodeproj
```

Run the `PianoApp` scheme on an iPad simulator, where the on-screen keys can be tapped. To install it on an iPad, choose your own team under Signing & Capabilities first.

## Tests

```sh
cd PianoCore && swift test        # the practice rules and the listener
node --test tools/*.test.mjs      # the song tools (Node 24)
```

The tap tests run from the `PianoApp` scheme in Xcode. Some of them, and the sheet page check (`node PianoApp/SheetWeb/sheet.test.mjs`), expect song files that are not in the repo.

## Credits

- Sheet music drawing: OpenSheetMusicDisplay (BSD licence, in `PianoApp/SheetWeb/`).
- Fonts: Orbitron and Rajdhani (SIL Open Font Licence, in `PianoApp/Resources/Fonts/`).
