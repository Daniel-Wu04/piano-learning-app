import Testing
import PianoCore

@Suite("ScrubSnap")
struct ScrubSnapTests {
    // Every time here is a multiple of 1/8, so the distances are exact in binary arithmetic and a
    // drop exactly at the tolerance is exactly at it.
    private let bars = [0.0, 2.0, 4.0]
    private let notes = [0.5, 1.0, 2.25, 3.0]

    private func landing(_ time: Double, bars: [Double]? = nil, notes: [Double]? = nil, tolerance: Double = 0.25) -> Double {
        ScrubSnap.landing(for: time, bars: bars ?? self.bars, noteStarts: notes ?? self.notes, tolerance: tolerance)
    }

    @Test func defaultToleranceIs120Milliseconds() {
        #expect(ScrubSnap.defaultTolerance == 0.12)
        #expect(near(ScrubSnap.landing(for: 4.1, bars: [4.0], noteStarts: []), 4.0))
        #expect(near(ScrubSnap.landing(for: 4.13, bars: [4.0], noteStarts: []), 4.13))
    }

    @Test func dropNearABarStartLandsOnTheBar() {
        #expect(near(landing(2.125), 2.0))
        #expect(near(landing(1.875), 2.0))
    }

    @Test func barBeatsACloserNote() {
        // 2.25 is a note start and 0.0625 away from the drop; the bar at 2.0 is 0.1875 away and still wins.
        #expect(near(landing(2.1875), 2.0))
    }

    @Test func noteWinsWhenNoBarIsNear() {
        #expect(near(landing(1.0625), 1.0))
        #expect(near(landing(3.125), 3.0))
    }

    @Test func nearestNoteWinsAmongSeveral() {
        // Both 1.0 and 1.25 are within 0.25 of 1.1875; 1.25 is nearer.
        #expect(near(landing(1.1875, notes: [1.0, 1.25]), 1.25))
    }

    @Test func dropExactlyAtTheToleranceSnaps() {
        #expect(near(landing(2.25, notes: []), 2.0))
        #expect(near(landing(1.75, notes: []), 2.0))
        #expect(near(landing(1.25, bars: []), 1.0))
    }

    @Test func dropJustBeyondTheToleranceDoesNotSnap() {
        #expect(near(landing(2.2500001, notes: []), 2.2500001))
        #expect(near(landing(1.7499999, notes: []), 1.7499999))
        #expect(near(landing(1.2500001, bars: []), 1.2500001))
    }

    @Test func nothingNearReturnsTheInputUnchanged() {
        #expect(landing(10.3) == 10.3)
        #expect(landing(-1.9) == -1.9)
    }

    @Test func emptyListsReturnTheInputUnchanged() {
        #expect(ScrubSnap.landing(for: 3.3, bars: [], noteStarts: []) == 3.3)
        #expect(ScrubSnap.landing(for: 3.3, bars: [], noteStarts: [], tolerance: 100) == 3.3)
    }

    @Test func emptyBarsFallBackToNotesAndEmptyNotesToBars() {
        #expect(near(landing(0.5625, bars: []), 0.5))
        #expect(near(landing(0.125, notes: []), 0.0))
    }

    @Test func tieBetweenTwoBarsTakesTheEarlier() {
        #expect(near(landing(3.0, bars: [2.0, 4.0], notes: [], tolerance: 1), 2.0))
        #expect(near(landing(3.0, bars: [4.0, 2.0], notes: [], tolerance: 1), 2.0))
    }

    @Test func tieBetweenTwoNotesTakesTheEarlier() {
        #expect(near(landing(1.0, bars: [], notes: [1.125, 0.875]), 0.875))
        #expect(near(landing(1.0, bars: [], notes: [0.875, 1.125]), 0.875))
    }

    @Test func listsNeedNotBeSorted() {
        #expect(near(landing(3.0625, bars: [4.0, 0.0, 2.0], notes: [3.0, 0.5, 2.25]), 3.0))
    }

    @Test func nonFiniteTimeIsReturnedUnchanged() {
        #expect(ScrubSnap.landing(for: .infinity, bars: [0], noteStarts: [0]) == .infinity)
        #expect(ScrubSnap.landing(for: -.infinity, bars: [0], noteStarts: [0]) == -.infinity)
        #expect(ScrubSnap.landing(for: .nan, bars: [0], noteStarts: [0]).isNaN)
    }

    @Test func nonFiniteCandidatesAreIgnored() {
        #expect(near(landing(1.0625, bars: [.nan, .infinity], notes: [.nan, 1.0]), 1.0))
    }
}
