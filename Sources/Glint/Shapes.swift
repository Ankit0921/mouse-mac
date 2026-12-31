import AppKit

enum CursorKind: Int, CaseIterable {
    case arrow, hand, iBeam, crosshair, openHand, closedHand
    case resizeH, resizeV, resizeNWSE, resizeNESW, move
    case zoomIn, zoomOut
    case image   // a system cursor we have no shape for: drawn as it is, but it still glides
}

/// Every shape is drawn once into a signed distance field. The shader gets its edge, its bevel
/// and the morph between two shapes out of that one texture.
enum Shapes {
    static let canvas: CGFloat = 96   // points per side, the hotspot sits in the middle
    static let range: CGFloat = 12    // distances are stored clamped to ±range points
    static let resolution = 192       // texels per side

    /// Draws `kind` in white. Origin = hotspot, y runs down, units are points.
    static func draw(_ kind: CursorKind, in c: CGContext) {
        c.setFillColor(gray: 1, alpha: 1)
        c.setStrokeColor(gray: 1, alpha: 1)
        c.setLineCap(.round)
        switch kind {
        case .arrow:
            // The head of the ordinary pointer, straight left edge and all, without its tail.
            // The rounded tip lands on the hotspot, so the first vertex sits a little outside it.
            poly(c, [(-0.6, -1.5, 1.0), (16.4, 15.9, 1.6), (6.1, 16.5, 1.2), (-0.6, 22.5, 1.6)])
        case .hand:
            cap(c, 0, 3.8, 0, 20, 7.6)                                         // index finger
            cap(c, 7.3, 11.5, 7.3, 22, 7.0)
            cap(c, 14.0, 13.0, 14.0, 22, 6.8)
            cap(c, 20.3, 15.0, 20.3, 22, 6.4)
            rrect(c, CGRect(x: -3.8, y: 16, width: 27.3, height: 17.5), 8)     // palm
            cap(c, -9.6, 17.5, -1.5, 26, 7.2)                                  // thumb
        case .iBeam:
            cap(c, 0, -11, 0, 11, 4.2)
            cap(c, -4, -12, 4, -12, 3.6)
            cap(c, -4, 12, 4, 12, 3.6)
        case .crosshair:
            cap(c, -12, 0, 12, 0, 4)
            cap(c, 0, -12, 0, 12, 4)
        case .openHand:
            rrect(c, CGRect(x: -11, y: -3, width: 22, height: 17), 7.5)
            cap(c, -8.1, -10, -8.1, 2, 5.6)
            cap(c, -2.7, -13, -2.7, 2, 5.6)
            cap(c, 2.7, -12.5, 2.7, 2, 5.6)
            cap(c, 8.1, -9.5, 8.1, 2, 5.6)
            cap(c, -15, -1.5, -8.5, 6.5, 5.8)
        case .closedHand:
            rrect(c, CGRect(x: -11, y: -4, width: 22, height: 17), 7.5)
            for x in [-8.1, -2.7, 2.7, 8.1] { cap(c, x, -5.5, x, 2, 5.6) }
            cap(c, -12.5, 1, -9, 6, 5.6)
        case .resizeH: doubleArrow(c, 0)
        case .resizeV: doubleArrow(c, .pi / 2)
        case .resizeNWSE: doubleArrow(c, .pi / 4)
        case .resizeNESW: doubleArrow(c, -.pi / 4)
        case .move:
            doubleArrow(c, 0)
            doubleArrow(c, .pi / 2)
        case .zoomIn, .zoomOut:
            c.setLineWidth(3.8)
            c.strokeEllipse(in: CGRect(x: -9.5, y: -9.5, width: 19, height: 19))
            cap(c, 7.6, 7.6, 14.5, 14.5, 5)
            cap(c, -4.2, 0, 4.2, 0, 2.8)
            if kind == .zoomIn { cap(c, 0, -4.2, 0, 4.2, 2.8) }
        case .image:
            break
        }
    }

    private static func cap(_ c: CGContext, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ width: CGFloat) {
        c.setLineWidth(width)
        c.move(to: CGPoint(x: x1, y: y1))
        c.addLine(to: CGPoint(x: x2, y: y2))
        c.strokePath()
    }

    private static func rrect(_ c: CGContext, _ rect: CGRect, _ radius: CGFloat) {
        c.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        c.fillPath()
    }

    /// Filled polygon, each vertex is (x, y, corner radius).
    private static func poly(_ c: CGContext, _ v: [(CGFloat, CGFloat, CGFloat)]) {
        let n = v.count
        c.move(to: CGPoint(x: (v[n - 1].0 + v[0].0) / 2, y: (v[n - 1].1 + v[0].1) / 2))
        for i in 0..<n {
            let next = v[(i + 1) % n]
            c.addArc(tangent1End: CGPoint(x: v[i].0, y: v[i].1), tangent2End: CGPoint(x: next.0, y: next.1), radius: v[i].2)
        }
        c.closePath()
        c.fillPath()
    }

    private static func doubleArrow(_ c: CGContext, _ angle: CGFloat) {
        c.saveGState()
        c.rotate(by: angle)
        cap(c, -8, 0, 8, 0, 4.4)
        poly(c, [(-15, 0, 1.6), (-7.5, -7, 1.6), (-7.5, 7, 1.6)])
        poly(c, [(15, 0, 1.6), (7.5, 7, 1.6), (7.5, -7, 1.6)])
        c.restoreGState()
    }

    /// Signed distance to the edge of `kind`, positive inside, mapped from ±range points to 0...65535.
    /// Row 0 is the top row.
    static func sdf(_ kind: CursorKind) -> [UInt16] {
        let ss = 3, n = resolution * ss   // rasterise bigger, then average down
        var mask = [UInt8](repeating: 0, count: n * n)
        mask.withUnsafeMutableBytes { buffer in
            guard let c = CGContext(data: buffer.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            c.translateBy(x: CGFloat(n) / 2, y: CGFloat(n) / 2)
            c.scaleBy(x: CGFloat(n) / canvas, y: -CGFloat(n) / canvas)
            draw(kind, in: c)
        }
        let toOutside = squaredDistance(to: mask.map { $0 < 128 }, n)
        let toInside = squaredDistance(to: mask.map { $0 >= 128 }, n)
        let pixelsPerPoint = Float(n) / Float(canvas)
        var out = [UInt16](repeating: 0, count: resolution * resolution)
        for y in 0..<resolution {
            for x in 0..<resolution {
                var sum: Float = 0
                for j in 0..<ss {
                    for i in 0..<ss {
                        let k = (y * ss + j) * n + x * ss + i
                        sum += mask[k] >= 128 ? toOutside[k].squareRoot() - 0.5 : 0.5 - toInside[k].squareRoot()
                    }
                }
                let points = sum / Float(ss * ss) / pixelsPerPoint
                out[y * resolution + x] = UInt16(max(0, min(1, points / Float(range) * 0.5 + 0.5)) * 65535)
            }
        }
        return out
    }

    /// Exact Euclidean distance transform (Felzenszwalb & Huttenlocher): for every cell, the squared
    /// distance to the nearest cell where `target` is true.
    private static func squaredDistance(to target: [Bool], _ n: Int) -> [Float] {
        let far: Float = 1e20
        var grid = target.map { $0 ? Float(0) : far }
        var f = [Float](repeating: 0, count: n)
        var v = [Int](repeating: 0, count: n)
        var z = [Float](repeating: 0, count: n + 1)
        func line(_ start: Int, _ stride: Int) {
            for i in 0..<n { f[i] = grid[start + i * stride] }
            var k = 0
            v[0] = 0
            z[0] = -.infinity
            z[1] = .infinity
            for q in 1..<n {
                var s: Float = 0
                while true {
                    let p = v[k]
                    s = ((f[q] + Float(q * q)) - (f[p] + Float(p * p))) / Float(2 * (q - p))
                    if s <= z[k], k > 0 { k -= 1 } else { break }
                }
                k += 1
                v[k] = q
                z[k] = s
                z[k + 1] = .infinity
            }
            k = 0
            for q in 0..<n {
                while z[k + 1] < Float(q) { k += 1 }
                let p = v[k]
                grid[start + q * stride] = Float((q - p) * (q - p)) + f[p]
            }
        }
        for x in 0..<n { line(x, n) }
        for y in 0..<n { line(y * n, 1) }
        return grid
    }
}

/// Tells which system cursor is showing. Newer cursors come back from the system byte for byte as
/// AppKit hands them out, so a hash settles it. Older ones (hands, crosshair, resize arrows) come back
/// redrawn, and recoloured if the pointer colour was changed in Accessibility: those are matched by
/// silhouette. Anything unknown or ambiguous is `.image`, so the worst case is the stock picture.
struct CursorCatalog {
    private static let grid = 16
    private var exact: [UInt64: CursorKind] = [:]
    private var silhouettes: [(mask: [UInt8], kind: CursorKind)] = []

    init() {
        add(.arrow, .arrow)
        add(.iBeam, .iBeam)
        add(.pointingHand, .hand)
        add(.openHand, .openHand)
        add(.closedHand, .closedHand)
        add(.crosshair, .crosshair)
        for c in [NSCursor.resizeLeftRight, .resizeLeft, .resizeRight] { add(c, .resizeH) }
        for c in [NSCursor.resizeUpDown, .resizeUp, .resizeDown] { add(c, .resizeV) }
        // An arrow with a small sign on it. The sign is the message, so these keep their own picture.
        for c in [NSCursor.dragCopy, .dragLink, .contextualMenu, .operationNotAllowed, .disappearingItem] { add(c, .image) }
        if #available(macOS 15, *) {
            add(.zoomIn, .zoomIn)
            add(.zoomOut, .zoomOut)
            let frame: [(NSCursor.FrameResizePosition, CursorKind)] = [
                (.left, .resizeH), (.right, .resizeH), (.top, .resizeV), (.bottom, .resizeV),
                (.topLeft, .resizeNWSE), (.bottomRight, .resizeNWSE), (.topRight, .resizeNESW), (.bottomLeft, .resizeNESW),
            ]
            for directions in [NSCursor.FrameResizeDirection.Set.all, .inward, .outward] {
                for (position, kind) in frame { add(.frameResize(position: position, directions: directions), kind) }
            }
            for d in [NSHorizontalDirection.Set.all, .left, .right] { add(.columnResize(directions: d), .resizeH) }
            for d in [NSVerticalDirection.Set.all, .up, .down] { add(.rowResize(directions: d), .resizeV) }
        }
        // ponytail: public cursors only. AppKit's unlisted ones (_moveCursor and friends) still answer
        // responds(to:) but throw when called, which would take the app down at launch.
    }

    func kind(of cursor: NSCursor, fingerprint: UInt64? = nil) -> CursorKind {
        if let print = fingerprint ?? Self.fingerprint(cursor), let kind = exact[print] { return kind }
        let mask = Self.silhouette(cursor)
        var nearest: [CursorKind: Int] = [:]
        for entry in silhouettes {
            let d = zip(mask, entry.mask).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            nearest[entry.kind] = min(nearest[entry.kind] ?? .max, d)
        }
        guard let best = nearest.min(by: { $0.value < $1.value }) else { return .image }
        let rival = nearest.filter { $0.key != best.key }.values.min() ?? .max
        // Close to one shape (mean error under 8 of 255) and clearly closer than to any other.
        let cells = Self.grid * Self.grid
        return best.value < 8 * cells && rival - best.value > 3 * cells ? best.key : .image
    }

    private mutating func add(_ cursor: NSCursor, _ kind: CursorKind) {
        if let print = Self.fingerprint(cursor), exact[print] == nil { exact[print] = kind }
        silhouettes.append((Self.silhouette(cursor), kind))
    }

    /// FNV-1a over a sample of the image bytes: cheap, and the same cursor always gives the same bytes.
    static func fingerprint(_ cursor: NSCursor) -> UInt64? {
        guard let data = cursor.image.tiffRepresentation else { return nil }
        var hash: UInt64 = 0xcbf29ce484222325 ^ UInt64(data.count)
        data.withUnsafeBytes { bytes in
            for i in stride(from: 0, to: bytes.count, by: 5) { hash = (hash ^ UInt64(bytes[i])) &* 0x100000001b3 }
        }
        return hash
    }

    /// The cursor's alpha channel squeezed onto a small grid: its outline, whatever its colour or size.
    static func silhouette(_ cursor: NSCursor) -> [UInt8] {
        let n = grid
        var cells = [UInt8](repeating: 0, count: n * n)
        cells.withUnsafeMutableBytes { buffer in
            var rect = CGRect(x: 0, y: 0, width: n, height: n)
            guard let c = CGContext(data: buffer.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
                  let image = cursor.image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return }
            c.interpolationQuality = .high   // averages on the way down, so a big source and a small one agree
            c.draw(image, in: rect)
        }
        return cells
    }
}
