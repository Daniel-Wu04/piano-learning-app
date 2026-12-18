import XCTest

/// Test 1: the song list.
@MainActor
final class SongListTests: PianoUITestCase {
    func test01_songListOpensPracticeAndBackReturns() {
        launch(song: nil)
        let expected = [
            ("a-thousand-years", "A Thousand Years"),
            ("demo-c-major", "C major scale (demo)"),
            ("daylight", "Daylight"),
            ("river-flows-in-you", "River Flows in You"),
        ]
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'song-'"))
        XCTAssertTrue(app.buttons["song-demo-c-major"].waitForExistence(timeout: 10), "the song list did not show")
        XCTAssertEqual(rows.count, 4, "the list should have four rows")

        // The four cards, in reading order (a later card is lower, or in the same row and further
        // right), each showing its title.
        var last: CGRect?
        for (id, title) in expected {
            let row = app.buttons["song-\(id)"]
            XCTAssertTrue(row.exists, "no row for \(id)")
            XCTAssertTrue(row.label.hasPrefix(title), "row \(id) reads \"\(row.label)\", expected it to start with \"\(title)\"")
            let frame = row.frame
            if let last {
                let lower = frame.minY > last.minY + 1
                let sameRowFurtherRight = abs(frame.minY - last.minY) <= 1 && frame.minX > last.minX
                XCTAssertTrue(lower || sameRowFurtherRight, "row \(id) is out of order")
            }
            last = frame
        }

        // Tapping the demo opens practice for it.
        openSong("demo-c-major")
        XCTAssertEqual(app.staticTexts["song-title"].label, "C major scale (demo)")
        XCTAssertTrue(keyboard.exists)

        // Back returns to the list.
        app.buttons["back"].tap()
        assertSongListShowing()
        XCTAssertEqual(rows.count, 4)
    }
}
