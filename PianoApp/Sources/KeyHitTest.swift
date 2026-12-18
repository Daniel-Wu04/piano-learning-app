import Foundation
import PianoCore

/// Which key is under a point of the keyboard view. Pure, so it can be checked without a screen.
enum KeyHitTest {
    /// `x` and `y` are in the keyboard view (origin top left); `width` and `height` are its size.
    /// Black keys sit on top of the white keys and only cover the top `blackKeyHeightRatio`.
    static func key(
        atX x: Double,
        y: Double,
        width: Double,
        height: Double,
        layout: KeyLayout,
        blackKeyHeightRatio: Double
    ) -> Int? {
        guard width > 0, height > 0, x >= 0, x < width, y >= 0, y < height else { return nil }
        let fraction = x / width
        if y < height * blackKeyHeightRatio {
            for midi in layout.lowMidi...layout.highMidi where layout.isBlack(midi) {
                if covers(midi, fraction: fraction, layout: layout) { return midi }
            }
        }
        for midi in layout.lowMidi...layout.highMidi where !layout.isBlack(midi) {
            if covers(midi, fraction: fraction, layout: layout) { return midi }
        }
        return nil
    }

    private static func covers(_ midi: Int, fraction: Double, layout: KeyLayout) -> Bool {
        let left = layout.x(midi)
        return fraction >= left && fraction < left + layout.width(midi)
    }
}
