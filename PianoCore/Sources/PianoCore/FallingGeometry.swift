import Foundation

/// Where notes sit in a falling-notes view. Pure arithmetic: no UI types, so it is tested here
/// and the app only turns the numbers into pixels.
///
/// The view's bottom edge is the hit line. A note's bottom edge touches it at the note's start
/// time and the note then falls through it, so a note being played has its bottom below the
/// view and its top still above the line. The whole view height stands for `secondsVisible`
/// seconds, so a note starting `secondsVisible` seconds ahead has its bottom on the top edge.
public enum FallingGeometry {
    /// How many seconds ahead of the hit line the view shows.
    public static let defaultSecondsVisible = 2.7
    /// A falling note is this fraction of its key's width, so neighbouring notes do not touch.
    public static let defaultNoteWidthRatio = 0.93

    /// Vertical extent of one note, in view coordinates (y grows downward, 0 = top edge).
    public struct Vertical: Sendable, Equatable {
        public let top: Double
        public let bottom: Double
        /// True when any part of the note is inside the view (0 ..< viewHeight). A note that
        /// only touches the top edge, or whose top is exactly on the hit line, is not visible.
        public let isVisible: Bool

        public init(top: Double, bottom: Double, isVisible: Bool) {
            self.top = top
            self.bottom = bottom
            self.isVisible = isVisible
        }
    }

    /// Horizontal extent of one note, in view coordinates.
    public struct Horizontal: Sendable, Equatable {
        public let x: Double
        public let width: Double

        public init(x: Double, width: Double) {
            self.x = x
            self.width = width
        }
    }

    /// Height in the view of the moment `time`: the view height at `songTime` (the hit line),
    /// 0 at `songTime + secondsVisible`. A `secondsVisible` of 0 or less puts everything on the
    /// hit line.
    public static func y(
        atTime time: Double,
        songTime: Double,
        secondsVisible: Double = defaultSecondsVisible,
        viewHeight: Double
    ) -> Double {
        viewHeight - (time - songTime) * pixelsPerSecond(secondsVisible: secondsVisible, viewHeight: viewHeight)
    }

    /// Top and bottom y of a note that starts at `start` and lasts `duration` seconds, and
    /// whether any of it is inside the view.
    public static func vertical(
        songTime: Double,
        secondsVisible: Double = defaultSecondsVisible,
        viewHeight: Double,
        start: Double,
        duration: Double
    ) -> Vertical {
        let bottom = y(atTime: start, songTime: songTime, secondsVisible: secondsVisible, viewHeight: viewHeight)
        let top = bottom - duration * pixelsPerSecond(secondsVisible: secondsVisible, viewHeight: viewHeight)
        return Vertical(top: top, bottom: bottom, isVisible: bottom > 0 && top < viewHeight)
    }

    /// x and width of the note for `midi`: its key's position in `viewWidth`, narrowed to
    /// `widthRatio` of the key and centred on it.
    public static func horizontal(
        layout: KeyLayout,
        viewWidth: Double,
        midi: Int,
        widthRatio: Double = defaultNoteWidthRatio
    ) -> Horizontal {
        let keyX = layout.x(midi) * viewWidth
        let keyWidth = layout.width(midi) * viewWidth
        let width = keyWidth * widthRatio
        return Horizontal(x: keyX + (keyWidth - width) / 2, width: width)
    }

    /// How many song seconds a finger drag of `points` along the view stands for (the notes follow
    /// the finger, so a drag down is forward in time). 0 when the view or the window has no height.
    public static func seconds(
        forDrag points: Double,
        secondsVisible: Double = defaultSecondsVisible,
        viewHeight: Double
    ) -> Double {
        let perSecond = pixelsPerSecond(secondsVisible: secondsVisible, viewHeight: viewHeight)
        return perSecond > 0 ? points / perSecond : 0
    }

    private static func pixelsPerSecond(secondsVisible: Double, viewHeight: Double) -> Double {
        secondsVisible > 0 ? viewHeight / secondsVisible : 0
    }
}
