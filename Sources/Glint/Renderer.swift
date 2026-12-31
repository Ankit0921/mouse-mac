import AppKit
import Metal

/// Mirrors `struct U` in the shader: seven float4s, nothing else, so the layouts cannot drift apart.
struct Uniforms {
    var view = SIMD4<Float>()               // drawable w, h · hotspot x, y (pixels, y down)
    var screen = SIMD4<Float>()             // drawable origin inside the capture (px) · capture w, h
    var motion = SIMD4<Float>(1, 0, 1, 2)   // stretch direction x, y · stretch · pixels per design point
    var anim = SIMD4<Float>(1, 0, -1, 1)    // morph · press · click ring progress (<0 = none) · opacity
    var misc = SIMD4<Float>(0, 0, 0, 1)     // material · has screen · draw image · capture px per drawable px
    var dot = SIMD4<Float>()                // real pointer, px from hotspot x, y · on · backing scale
    var image = SIMD4<Float>(1, 1, 0, 0)    // image cursor size (pt) · its hotspot (pt)
}

final class Renderer {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let blank: MTLTexture
    private var sdfs: [CursorKind: MTLTexture] = [:]
    private var image: MTLTexture?

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: Shader.source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "vmain")
            descriptor.fragmentFunction = library.makeFunction(name: "fmain")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            NSLog("Glint: shader failed to build: \(error)")
            return nil
        }
        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.sAddressMode = .clampToEdge
        s.tAddressMode = .clampToEdge
        let one = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        guard let sampler = device.makeSamplerState(descriptor: s), let blank = device.makeTexture(descriptor: one) else { return nil }
        self.device = device
        self.queue = queue
        self.sampler = sampler
        self.blank = blank
    }

    private func sdf(_ kind: CursorKind) -> MTLTexture {
        if let t = sdfs[kind] { return t }
        let n = Shapes.resolution
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Unorm, width: n, height: n, mipmapped: false)
        guard let t = device.makeTexture(descriptor: descriptor) else { return blank }
        t.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: Shapes.sdf(kind), bytesPerRow: n * 2)
        sdfs[kind] = t
        return t
    }

    /// The picture drawn for `CursorKind.image`.
    func setImage(_ cg: CGImage) { image = texture(from: cg) }

    func texture(from cg: CGImage) -> MTLTexture? {
        let w = cg.width, h = cg.height
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        guard let t = device.makeTexture(descriptor: descriptor) else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { buffer in
            guard let c = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: Self.bgra) else { return }
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: buffer.baseAddress!, bytesPerRow: w * 4)
        }
        return t
    }

    /// An off-screen canvas, for previews and tests.
    func target(_ size: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        return device.makeTexture(descriptor: descriptor)
    }

    func cgImage(from t: MTLTexture) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: t.width * t.height * 4)
        t.getBytes(&bytes, bytesPerRow: t.width * 4, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
        return bytes.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: t.width, height: t.height, bitsPerComponent: 8, bytesPerRow: t.width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: Self.bgra)?.makeImage()
        }
    }

    private static let bgra = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// One pass: the whole cursor is a single fragment shader over the drawable.
    /// `sync` waits for the GPU, for callers that read the pixels back.
    func draw(into target: MTLTexture, from: CursorKind, to: CursorKind, screen: MTLTexture?, uniforms: Uniforms,
              present drawable: MTLDrawable? = nil, sync: Bool = false) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        var u = uniforms
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(sdf(from == .image ? .arrow : from), index: 0)
        encoder.setFragmentTexture(sdf(to == .image ? .arrow : to), index: 1)
        encoder.setFragmentTexture(screen ?? blank, index: 2)
        encoder.setFragmentTexture(image ?? blank, index: 3)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        if sync, !device.hasUnifiedMemory, let blit = buffer.makeBlitCommandEncoder() {
            blit.synchronize(resource: target)
            blit.endEncoding()
        }
        if let drawable { buffer.present(drawable) }
        buffer.commit()
        if sync { buffer.waitUntilCompleted() }
    }
}
