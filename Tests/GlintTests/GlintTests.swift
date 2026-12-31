import AppKit
import XCTest
@testable import Glint

final class GlintTests: XCTestCase {
    // MARK: spring

    func testSpringLandsExactlyOnThePointerForEveryFeel() {
        let target = CGPoint(x: 400, y: -250)
        for feel in Feel.allCases {
            for fps in [30.0, 60, 120] {
                var spring = Spring()
                for _ in 0..<Int(fps * 2) { spring.step(to: target, dt: 1 / fps, omega: feel.spring.omega, zeta: feel.spring.zeta) }
                XCTAssertEqual(spring.pos, target, "\(feel.title) at \(fps) fps")
                XCTAssertEqual(spring.vel, .zero)
            }
        }
    }

    func testSpringNeverRunsAwayFromAJitteryPointer() {
        var spring = Spring()
        var worst = 0.0
        for i in 0..<2000 {
            let target = CGPoint(x: i % 2 == 0 ? 0 : 900, y: i % 3 == 0 ? 500 : 0)
            spring.step(to: target, dt: 1.0 / 30, omega: Feel.crisp.spring.omega, zeta: Feel.crisp.spring.zeta)
            XCTAssertFalse(spring.pos.x.isNaN || spring.pos.y.isNaN)
            worst = max(worst, abs(spring.pos.x), abs(spring.pos.y))
        }
        XCTAssertLessThan(worst, 2000)
    }

    /// A soft spring reads as drag delay and as missing the target: the cursor has to stay with the hand.
    func testEveryFeelKeepsUpAndNeverOvershoots() {
        for feel in Feel.allCases {
            var spring = Spring(), peak: CGFloat = 0
            for _ in 0..<240 {
                spring.step(to: CGPoint(x: 100, y: 0), dt: 1.0 / 120, omega: feel.spring.omega, zeta: feel.spring.zeta)
                peak = max(peak, spring.pos.x)
            }
            XCTAssertLessThan(peak, 101, "\(feel.title) overshoots")
        }
        // Behind a hand sweeping at 1500 points a second, the default feel trails by under 20 points.
        var spring = Spring(), x = 0.0
        let feel = Settings.shared.feel.spring
        for _ in 0..<240 {
            x += 1500.0 / 120
            spring.step(to: CGPoint(x: x, y: 0), dt: 1.0 / 120, omega: feel.omega, zeta: feel.zeta)
        }
        XCTAssertLessThan(x - spring.pos.x, 20)
    }

    func testSpringSnapsWhenThePointerIsWarped() {
        var spring = Spring()
        spring.step(to: CGPoint(x: 5000, y: 0), dt: 1.0 / 60, omega: 44, zeta: 0.82)
        XCTAssertEqual(spring.pos, CGPoint(x: 5000, y: 0))
    }

    // MARK: shake

    func testShakeFiresOnAHardZigZag() {
        var shake = ShakeDetector(), fired = false, t = 0.0
        for swing in 0..<8 {
            for _ in 0..<5 {
                t += 0.012
                if shake.feed(dx: swing % 2 == 0 ? 40 : -40, at: t) { fired = true }
            }
        }
        XCTAssertTrue(fired)
    }

    func testShakeIgnoresStraightSlowAndSmallMoves() {
        var shake = ShakeDetector(), t = 0.0
        for _ in 0..<200 { t += 0.008; XCTAssertFalse(shake.feed(dx: 30, at: t)) }             // one long sweep
        for i in 0..<200 { t += 0.008; XCTAssertFalse(shake.feed(dx: i % 2 == 0 ? 6 : -6, at: t)) }   // hand tremor
        for swing in 0..<8 {                                                                   // big, but lazy
            for _ in 0..<5 { t += 0.1; XCTAssertFalse(shake.feed(dx: swing % 2 == 0 ? 40 : -40, at: t)) }
        }
    }

    // MARK: shapes

    /// Distance in points at a design position (origin = hotspot, y down).
    private func distance(_ sdf: [UInt16], _ x: CGFloat, _ y: CGFloat) -> CGFloat {
        let n = Shapes.resolution, scale = CGFloat(n) / Shapes.canvas
        let tx = min(n - 1, max(0, Int((x + Shapes.canvas / 2) * scale))), ty = min(n - 1, max(0, Int((y + Shapes.canvas / 2) * scale)))
        return (CGFloat(sdf[ty * n + tx]) / 65535 * 2 - 1) * Shapes.range
    }

    func testArrowTipSitsOnTheHotspot() {
        let sdf = Shapes.sdf(.arrow)
        XCTAssertEqual(distance(sdf, 0, 0), 0, accuracy: 0.8)     // the tip touches the hotspot
        XCTAssertGreaterThan(distance(sdf, 4, 10), 2)             // the body hangs below the tip
        XCTAssertLessThan(distance(sdf, -5, -5), -3)              // nothing above or to the left
        XCTAssertLessThan(distance(sdf, -3, 12), 0)               // the left edge is straight, as on the ordinary pointer
        XCTAssertLessThan(distance(sdf, 10, 22), 0)               // no tail
    }

    func testEveryShapeIsDrawnAndStaysInsideItsCanvas() {
        let n = Shapes.resolution
        for kind in CursorKind.allCases where kind != .image {
            let sdf = Shapes.sdf(kind)
            XCTAssertGreaterThan(sdf.max()!, 38000, "\(kind) has no body")
            for i in 0..<n {
                for texel in [sdf[i], sdf[(n - 1) * n + i], sdf[i * n], sdf[i * n + n - 1]] {
                    XCTAssertLessThan(texel, 600, "\(kind) runs into the edge, the shadow would be cut off")
                }
            }
        }
    }

    func testShapesThatMeanDifferentThingsLookDifferent() {
        XCTAssertNotEqual(Shapes.sdf(.zoomIn), Shapes.sdf(.zoomOut))
        XCTAssertNotEqual(Shapes.sdf(.openHand), Shapes.sdf(.closedHand))
        XCTAssertNotEqual(Shapes.sdf(.resizeNWSE), Shapes.sdf(.resizeNESW))
    }

    // MARK: catalog

    func testCatalogTellsTheStandardCursorsApart() {
        let catalog = CursorCatalog()
        let expected: [(NSCursor, CursorKind)] = [
            (.arrow, .arrow), (.iBeam, .iBeam), (.pointingHand, .hand), (.openHand, .openHand), (.closedHand, .closedHand),
            (.crosshair, .crosshair), (.resizeLeftRight, .resizeH), (.resizeUpDown, .resizeV),
            (.dragCopy, .image), (.operationNotAllowed, .image),
        ]
        for (cursor, kind) in expected {
            XCTAssertEqual(catalog.kind(of: cursor), kind)
        }
    }

    /// The system hands older cursors back redrawn in the user's pointer colour: the outline has to be enough.
    func testARecolouredCursorIsStillRecognisedByItsOutline() {
        func tinted(_ cursor: NSCursor) -> NSCursor {
            let size = cursor.image.size
            var rect = CGRect(origin: .zero, size: size)
            let source = cursor.image.cgImage(forProposedRect: &rect, context: nil, hints: nil)!
            let c = CGContext(data: nil, width: Int(size.width) * 3, height: Int(size.height) * 3, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let full = CGRect(x: 0, y: 0, width: c.width, height: c.height)
            c.draw(source, in: full)
            c.setBlendMode(.sourceAtop)
            c.setFillColor(CGColor(red: 0.6, green: 0.2, blue: 0.9, alpha: 1))
            c.fill(full)
            return NSCursor(image: NSImage(cgImage: c.makeImage()!, size: size), hotSpot: cursor.hotSpot)
        }
        let catalog = CursorCatalog()
        XCTAssertEqual(catalog.kind(of: tinted(.openHand)), .openHand)
        XCTAssertEqual(catalog.kind(of: tinted(.closedHand)), .closedHand)
        XCTAssertEqual(catalog.kind(of: tinted(.crosshair)), .crosshair)
        XCTAssertEqual(catalog.kind(of: tinted(.resizeUpDown)), .resizeV)
        // Copy and "not allowed" share one outline and differ only in the sign: never guess between them.
        XCTAssertEqual(catalog.kind(of: tinted(.dragCopy)), .image)
    }

    func testAnUnknownCursorFallsBackToItsOwnPicture() {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            NSColor.systemPink.setFill()
            rect.fill()
            return true
        }
        let custom = NSCursor(image: image, hotSpot: .zero)
        XCTAssertEqual(CursorCatalog().kind(of: custom), .image)
    }

    // MARK: renderer

    func testEveryMaterialDrawsAnOpaqueBodyAndLeavesTheCornersClear() throws {
        let renderer = try XCTUnwrap(Renderer(), "no Metal device")
        let backdrop = try XCTUnwrap(Preview.backdrop(64, 64).flatMap(renderer.texture))
        for material in Material.allCases {
            for kind in [CursorKind.arrow, .hand, .iBeam] {
                let image = try XCTUnwrap(Preview.cursor(renderer, kind, material, pixelsPerPoint: 2, size: 200, backdrop: backdrop))
                let data = try XCTUnwrap(image.dataProvider?.data as Data?)
                func alpha(_ x: Int, _ y: Int) -> UInt8 { data[y * image.bytesPerRow + x * 4 + 3] }
                let inside = kind == .arrow ? (118, 118) : kind == .hand ? (118, 150) : (100, 100)
                XCTAssertGreaterThan(alpha(inside.0, inside.1), 250, "\(material.title) \(kind) body")
                XCTAssertEqual(alpha(2, 2), 0, "\(material.title) \(kind) corner")
            }
        }
    }
}
