import CoreMedia
import Metal
import ScreenCaptureKit

/// Feeds the glass. Streams one display into a GPU texture, with this app's own windows left out
/// so the cursor never sees itself. Frames stay on the GPU and are never stored or sent anywhere.
final class ScreenCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private let device: MTLDevice
    private let queue = DispatchQueue(label: "glint.capture")
    private let lock = NSLock()
    private var frame: (buffer: CVPixelBuffer, texture: MTLTexture)?   // the buffer is held so its surface is not recycled
    private var fresh = false
    private var textures: [IOSurfaceID: MTLTexture] = [:]   // capture queue only. The stream reuses a few surfaces: wrap each once
    private var stream: SCStream?
    private var generation = 0
    /// The display being captured, 0 when stopped. Main thread only.
    private(set) var displayID: CGDirectDisplayID = 0

    init(device: MTLDevice) { self.device = device }

    /// Asking is slow (about 10 ms) and the answer only changes when the app is reopened, so it is kept.
    private(set) static var permitted = CGPreflightScreenCaptureAccess()
    static func recheckPermission() { permitted = CGPreflightScreenCaptureAccess() }

    /// The newest frame, nil until the first one lands.
    var texture: MTLTexture? { lock.withLock { frame?.texture } }

    /// True once for each new frame, so an idle cursor is redrawn only when what is under it changed.
    func takeFresh() -> Bool {
        lock.withLock {
            defer { fresh = false }
            return fresh
        }
    }

    func start(displayID id: CGDirectDisplayID) {
        guard id != displayID else { return }
        stop()
        displayID = id
        let mine = generation
        Task { @MainActor [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                let me = content.applications.filter { $0.processID == getpid() }
                guard let self, self.generation == mine, !me.isEmpty,
                      let display = content.displays.first(where: { $0.displayID == id }) else { throw CancellationError() }
                let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
                let config = SCStreamConfiguration()
                config.width = Int(CGFloat(display.width) * CGFloat(filter.pointPixelScale))
                config.height = Int(CGFloat(display.height) * CGFloat(filter.pointPixelScale))
                config.minimumFrameInterval = CMTime(value: 1, timescale: 30)   // only what moves under the glass is this slow, the cursor is not
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = false
                config.queueDepth = 4
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue)
                try await stream.startCapture()
                if self.generation == mine { self.stream = stream } else { try? await stream.stopCapture() }
            } catch {
                if let self, self.generation == mine { self.displayID = 0 }   // the caller asks again on its next check
            }
        }
    }

    func stop() {
        generation += 1
        stream?.stopCapture { _ in }
        stream = nil
        displayID = 0
        queue.async { self.textures.removeAll() }
        lock.withLock {
            frame = nil
            fresh = false
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let status = info[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let buffer = sample.imageBuffer, let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return }
        let id = IOSurfaceGetID(surface), width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        var texture = textures[id]
        if texture?.width != width || texture?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0)
            if textures.count > 16 { textures.removeAll() }
            textures[id] = texture
        }
        guard let texture else { return }
        lock.withLock {
            frame = (buffer, texture)
            fresh = true
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { if self.stream === stream { self.stop() } }
    }
}
