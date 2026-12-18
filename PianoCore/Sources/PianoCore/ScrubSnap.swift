import Foundation

/// Where a song lands when the player lets go of a drag through it. Pure arithmetic: no UI types.
///
/// A drop near the start of a bar lands exactly on that bar start; else a drop near the start of a
/// note lands exactly on that note start; else the song stays exactly where it was dropped.
public enum ScrubSnap {
    /// How close, in song seconds, a drop has to be to a bar start or a note start to snap to it.
    public static let defaultTolerance = 0.12

    /// The song time to land on for a drop at `time`. `bars` are the bar start times and
    /// `noteStarts` the note start times; neither needs to be sorted.
    ///
    /// The nearest bar start within `tolerance` wins (the earlier one when two are equally near);
    /// without one, the nearest note start within `tolerance` wins (same tie rule); otherwise `time`
    /// is returned unchanged, and so is a `time` that is not a finite number.
    public static func landing(
        for time: Double,
        bars: [Double],
        noteStarts: [Double],
        tolerance: Double = defaultTolerance
    ) -> Double {
        guard time.isFinite else { return time }
        if let bar = nearest(to: time, in: bars, within: tolerance) { return bar }
        if let note = nearest(to: time, in: noteStarts, within: tolerance) { return note }
        return time
    }

    /// The candidate closest to `time` that is at most `tolerance` away; the earlier one on a tie.
    private static func nearest(to time: Double, in candidates: [Double], within tolerance: Double) -> Double? {
        var best: Double?
        var bestDistance = Double.infinity
        for candidate in candidates where candidate.isFinite {
            let distance = abs(candidate - time)
            guard distance <= tolerance else { continue }
            if distance < bestDistance || (distance == bestDistance && candidate < (best ?? .infinity)) {
                best = candidate
                bestDistance = distance
            }
        }
        return best
    }
}
