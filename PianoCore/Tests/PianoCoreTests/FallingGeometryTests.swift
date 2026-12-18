import Testing
import PianoCore

@Suite("FallingGeometry")
struct FallingGeometryTests {
    // 540 points for 2.7 s = 200 points per second.
    private let height = 540.0
    private let seconds = 2.7

    private func vertical(songTime: Double, start: Double, duration: Double) -> FallingGeometry.Vertical {
        FallingGeometry.vertical(
            songTime: songTime,
            secondsVisible: seconds,
            viewHeight: height,
            start: start,
            duration: duration
        )
    }

    @Test func noteExactlyAtTheHitLineHasItsBottomOnTheViewBottom() {
        let result = vertical(songTime: 5, start: 5, duration: 1)
        #expect(near(result.bottom, 540))
        #expect(near(result.top, 340))
        #expect(result.isVisible)
    }

    @Test func noteStartingLaterSitsHigherByTheTimeAhead() {
        // Half of the 2.7 s window ahead: halfway up the view.
        let result = vertical(songTime: 5, start: 6.35, duration: 0.5)
        #expect(near(result.bottom, 270))
        #expect(near(result.top, 170))
        #expect(result.isVisible)
    }

    @Test func noteFullyAboveTheViewIsNotVisible() {
        let result = vertical(songTime: 5, start: 8.5, duration: 0.5)
        #expect(near(result.bottom, -160))
        #expect(near(result.top, -260))
        #expect(!result.isVisible)
    }

    @Test func noteStartingExactlyAtTheEndOfTheWindowOnlyTouchesTheTopEdge() {
        let result = vertical(songTime: 5, start: 7.7, duration: 1)
        #expect(near(result.bottom, 0))
        #expect(!result.isVisible)
    }

    @Test func noteThatHasPassedIsNotVisible() {
        // Ended one second ago: its top is 200 points below the hit line.
        let result = vertical(songTime: 5, start: 3, duration: 1)
        #expect(near(result.bottom, 940))
        #expect(near(result.top, 740))
        #expect(!result.isVisible)
    }

    @Test func noteEndingExactlyNowIsNotVisible() {
        let result = vertical(songTime: 5, start: 4, duration: 1)
        #expect(near(result.top, 540))
        #expect(!result.isVisible)
    }

    @Test func noteBeingPlayedHasItsBottomBelowTheViewAndStaysVisible() {
        let result = vertical(songTime: 5, start: 4.5, duration: 1)
        #expect(near(result.bottom, 640))
        #expect(near(result.top, 440))
        #expect(result.isVisible)
    }

    @Test func longNoteCrossingTheTopEdgeIsVisibleWithANegativeTop() {
        let result = vertical(songTime: 5, start: 7, duration: 3)
        #expect(near(result.bottom, 140))
        #expect(near(result.top, -460))
        #expect(result.isVisible)
    }

    @Test func yOfATimeMatchesTheNoteBottom() {
        #expect(near(FallingGeometry.y(atTime: 6, songTime: 5, secondsVisible: seconds, viewHeight: height), 340))
        #expect(near(FallingGeometry.y(atTime: 5, songTime: 5, secondsVisible: seconds, viewHeight: height), 540))
    }

    @Test func defaultsUseTheTutorialWindowOf2Point7Seconds() {
        #expect(FallingGeometry.defaultSecondsVisible == 2.7)
        let result = FallingGeometry.vertical(songTime: 0, viewHeight: 540, start: 1.35, duration: 0.5)
        #expect(near(result.bottom, 270))
    }

    @Test func nonPositiveWindowShowsNothingAndStaysFinite() {
        let result = FallingGeometry.vertical(songTime: 0, secondsVisible: 0, viewHeight: 540, start: 1, duration: 1)
        #expect(result.bottom.isFinite && result.top.isFinite)
        #expect(!result.isVisible)
    }

    // MARK: Drag

    @Test func dragDistanceIsTurnedIntoSecondsAtTheViewsScale() {
        // 200 points per second: dragging 200 points down is 1 s later, 100 points up is 0.5 s earlier.
        #expect(near(FallingGeometry.seconds(forDrag: 200, secondsVisible: seconds, viewHeight: height), 1))
        #expect(near(FallingGeometry.seconds(forDrag: -100, secondsVisible: seconds, viewHeight: height), -0.5))
        #expect(near(FallingGeometry.seconds(forDrag: 0, secondsVisible: seconds, viewHeight: height), 0))
    }

    @Test func dragSecondsUseTheDefaultWindowAndMatchWhereNotesAreDrawn() {
        // A note 1 s ahead is 200 points above the hit line; dragging 200 points brings it to the line.
        let drag = FallingGeometry.seconds(forDrag: 200, viewHeight: 540)
        #expect(near(drag, 1))
        let moved = FallingGeometry.y(atTime: 1, songTime: drag, viewHeight: 540)
        #expect(near(moved, 540))
    }

    @Test func dragInAViewWithNoHeightOrNoWindowMovesNothing() {
        #expect(FallingGeometry.seconds(forDrag: 50, viewHeight: 0) == 0)
        #expect(FallingGeometry.seconds(forDrag: 50, secondsVisible: 0, viewHeight: 540) == 0)
    }

    // MARK: Horizontal

    @Test func whiteKeyNoteIsCentredOnItsKeyAt93Percent() {
        // C4 ... B5: 14 white keys, so each is 100 wide in a view 1400 wide.
        let layout = KeyLayout(lowMidi: 60, highMidi: 83)
        let c4 = FallingGeometry.horizontal(layout: layout, viewWidth: 1400, midi: 60)
        #expect(near(c4.width, 93))
        #expect(near(c4.x, 3.5))
        let d4 = FallingGeometry.horizontal(layout: layout, viewWidth: 1400, midi: 62)
        #expect(near(d4.x, 103.5))
        #expect(near(d4.width, 93))
    }

    @Test func blackKeyNoteIsNarrowerAndCentredOnTheBoundary() {
        let layout = KeyLayout(lowMidi: 60, highMidi: 83)
        // C#4 straddles the boundary at x = 100 and is 60 wide, so its note is 55.8 wide.
        let note = FallingGeometry.horizontal(layout: layout, viewWidth: 1400, midi: 61)
        #expect(near(note.width, 55.8))
        #expect(near(note.x + note.width / 2, 100))
    }

    @Test func widthRatioIsAParameter() {
        let layout = KeyLayout(lowMidi: 60, highMidi: 83)
        let full = FallingGeometry.horizontal(layout: layout, viewWidth: 1400, midi: 60, widthRatio: 1)
        #expect(near(full.x, 0))
        #expect(near(full.width, 100))
    }
}
