import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Renders cursors off screen: the material tiles in the panel, and `Glint --sheet out.png`,
/// a contact sheet of every shape in every material for checking the look without touching the real cursor.
enum Preview {
    /// Something for the glass to bend. `style` is "white", "black" or anything else for a busy page.
    static func backdrop(_ w: Int, _ h: Int, style: String = "busy") -> CGImage? {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: w, height: h)
        if style == "white" || style == "black" {
            c.setFillColor(gray: style == "white" ? 1 : 0, alpha: 1)
            c.fill(all)
            return c.makeImage()
        }
        let colors = [CGColor(red: 0.13, green: 0.20, blue: 0.52, alpha: 1), CGColor(red: 0.96, green: 0.48, blue: 0.36, alpha: 1)] as CFArray
        if let gradient = CGGradient(colorsSpace: srgb, colors: colors, locations: [0, 1]) {
            c.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: h), options: [])
        }
        c.setFillColor(gray: 1, alpha: 0.92)   // a white "page" across the middle, with text on it
        c.fill(CGRect(x: 0, y: h / 3, width: w, height: h / 3))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        let text = String(repeating: "Glass that bends what is behind it. ", count: 12)
        for (row, y) in stride(from: 6, to: h, by: 22).enumerated() {
            let onPage = y >= h / 3 - 10 && y < h * 2 / 3 - 10
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 15, weight: row % 3 == 0 ? .bold : .regular),
                .foregroundColor: onPage ? NSColor.black : NSColor.white.withAlphaComponent(0.85),
            ]
            (text as NSString).draw(at: CGPoint(x: -CGFloat(row % 4) * 30, y: CGFloat(y)), withAttributes: attributes)
        }
        NSGraphicsContext.restoreGraphicsState()
        return c.makeImage()
    }

    /// One cursor on a transparent square, hotspot in the middle. `origin` is the square's top-left corner inside `backdrop`.
    static func cursor(_ r: Renderer, _ kind: CursorKind, _ material: Material, pixelsPerPoint: CGFloat, size: Int,
                       backdrop: MTLTexture?, origin: CGPoint = .zero) -> CGImage? {
        guard let target = r.target(size) else { return nil }
        var u = Uniforms()
        u.view = SIMD4(Float(size), Float(size), Float(size) / 2, Float(size) / 2)
        u.motion.w = Float(pixelsPerPoint)
        u.misc = SIMD4(Float(material.rawValue), backdrop == nil ? 0 : 1, 0, 1)
        if let backdrop { u.screen = SIMD4(Float(origin.x), Float(origin.y), Float(backdrop.width), Float(backdrop.height)) }
        r.draw(into: target, from: kind, to: kind, screen: backdrop, uniforms: u, sync: true)
        return r.cgImage(from: target)
    }

    /// The arrow in `material`, for the panel.
    static func tile(_ r: Renderer, _ material: Material) -> NSImage? {
        let size = 128
        guard let back = backdrop(size, size), let texture = r.texture(from: back),
              let arrow = cursor(r, .arrow, material, pixelsPerPoint: 3.4, size: size, backdrop: texture),
              let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: size, height: size)
        c.draw(back, in: all)
        c.draw(arrow, in: all.offsetBy(dx: -34, dy: 34))   // the hotspot is the centre: nudge the body back into view
        return c.makeImage().map { NSImage(cgImage: $0, size: NSSize(width: 64, height: 64)) }
    }

    /// Every shape (columns) in every material (rows), without and then with screen access for glass.
    static func writeSheet(to path: String, style: String) -> Bool {
        guard let r = Renderer() else { return false }
        let kinds = CursorKind.allCases.filter { $0 != .image }
        let cell = 200, columns = 7
        let rows = (kinds.count + columns - 1) / columns
        let bands: [(Material, Bool)] = [(.glass, true), (.glass, false), (.metal, true), (.ink, true), (.clay, true)]
        let w = cell * columns, h = cell * rows * bands.count
        guard let back = backdrop(w, h, style: style), let texture = r.texture(from: back),
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        c.draw(back, in: CGRect(x: 0, y: 0, width: w, height: h))
        for (band, (material, screen)) in bands.enumerated() {
            for (i, kind) in kinds.enumerated() {
                let x = (i % columns) * cell, y = (band * rows + i / columns) * cell   // top-left, y down
                guard let image = cursor(r, kind, material, pixelsPerPoint: 2.6, size: cell, backdrop: screen ? texture : nil,
                                         origin: CGPoint(x: x, y: y)) else { return false }
                c.draw(image, in: CGRect(x: x, y: h - y - cell, width: cell, height: cell))
            }
        }
        guard let image = c.makeImage(),
              let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }
}
