import QuartzCore

/// Calls a handler once per screen refresh with the display link's timestamp (seconds).
/// The practice model turns the difference between two timestamps into the elapsed real
/// time it passes to `PracticeSession.advance(by:)`.
@MainActor
final class FrameClock: NSObject {
    private var link: CADisplayLink?
    private var handler: (@MainActor (CFTimeInterval) -> Void)?

    func start(_ handler: @escaping @MainActor (CFTimeInterval) -> Void) {
        stop()
        self.handler = handler
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        handler = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        handler?(link.timestamp)
    }
}
