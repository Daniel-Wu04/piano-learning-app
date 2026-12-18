import UIKit
import XCTest

/// Reads the pixels of a screenshot of one element.
struct Pixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    /// Draws the image upright at one pixel per point.
    init(_ image: UIImage) {
        let width = Int(image.size.width)
        let height = Int(image.size.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            UIGraphicsPushContext(context)
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
            UIGraphicsPopContext()
        }
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    func rgb(x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
        let offset = (y * width + x) * 4
        return (Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2]))
    }
}

extension PianoUITestCase {
    /// The sheet music's web view.
    var sheetView: XCUIElement {
        app.webViews["sheet-view"]
    }

    /// Columns (in points, from the sheet's left edge) where the sheet's cursor is drawn: the band's
    /// left edge is a tall line in yellow (rgba(252, 238, 10, 0.85) over the dark page, about
    /// (215, 203, 11)). Notation is near white, noteheads coloured as hit are green and missed ones red,
    /// so none of them matches the yellow; a column counts only when at least `minimumHeight` points
    /// of it are that yellow.
    func cursorColumns(minimumHeight: Int = 80) -> [Int] {
        let shot = sheetView.screenshot()
        let pixels = Pixels(shot.image)
        var columns: [Int] = []
        for x in 0..<pixels.width {
            var yellow = 0
            for y in 0..<pixels.height {
                let p = pixels.rgb(x: x, y: y)
                if p.r >= 170, p.g >= 160, p.b <= 80 { yellow += 1 }
            }
            if yellow >= minimumHeight { columns.append(x) }
        }
        return columns
    }

    /// Fails unless the sheet's cursor is inside the visible part of the score. Attaches the screenshot.
    func assertCursorVisible(_ when: String, file: StaticString = #filePath, line: UInt = #line) {
        let columns = cursorColumns()
        if columns.isEmpty {
            attachScreenshot("cursor not visible \(when)")
        }
        XCTAssertFalse(columns.isEmpty, "the sheet's cursor is not visible \(when)", file: file, line: line)
    }
}
