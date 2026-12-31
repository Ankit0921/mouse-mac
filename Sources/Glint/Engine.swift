import AppKit
import Carbon.HIToolbox
import Combine
import Metal
import SwiftUI

/// Owns the overlay: hides the real pointer, and every display frame moves a small click-through
/// window to where the spring says the cursor is and redraws it there.
final class Engine: NSObject {
    static let shared = Engine()
    private static let shakeScale = 2.4
    private static let baseSize = 0.7   // 100% in the panel: the size of the stock macOS arrow, without its tail

    private let settings = Settings.shared
    private let catalog = CursorCatalog()
    private let badges = BadgeModel()
    private(set) var renderer: Renderer?
    private var capture: ScreenCapture?
    private var window: OverlayWindow?
    private var view: MetalView?
    private var link: CADisplayLink?
    private var subscription: AnyCancellable?
    private var active = false
    private var dirty = true

    // Settings, copied in apply(). Reading @Published values 120 times a second is surprisingly costly.
    private var material = Material.glass
    private var feel = Feel.smooth.spring
    private var scale = 1.0
    private var wantBadges = true, hideWhileTyping = true, showDot = false, shakeToFind = true

    // motion
    private var spring = Spring()
    private var lastTarget = CGPoint.zero
    private var lastTick = 0.0, lastMove = 0.0, lastTyping = -1.0, lastSlow = 0.0
    private var lastKey = 0.0, lastShortcut = 0.0
    private var slowCount = 0
    private var shake = ShakeDetector()
    private var boost = 1.0, boostUntil = 0.0

    // shape
    private var kind = CursorKind.arrow, fromKind = CursorKind.arrow
    private var morph = 1.0
    private var lastSeed = Int32.min
    private var lastPrint: UInt64?
    private var frames = 0
    private var imageInfo = SIMD4<Float>(1, 1, 0, 0)

    // effects
    private var wasDown = false
    private var press = 0.0, ripple = -1.0, opacity = 1.0
    private var idleChecked = false, idleFullScreen = false
    private var pasteCount = -1
    private var copiedUntil = 0.0, micFlashUntil = 0.0

    func start() {
        guard window == nil, let renderer = Renderer() else { return }
        self.renderer = renderer
        capture = ScreenCapture(device: renderer.device)

        let window = OverlayWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))   // above menus, the Dock and full screen apps
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let root = NSView(frame: window.contentLayoutRect)
        let view = MetalView(frame: root.bounds)
        view.wantsLayer = true
        view.metalLayer.device = renderer.device
        view.metalLayer.pixelFormat = .bgra8Unorm
        view.metalLayer.isOpaque = false
        let badgeHost = NSHostingView(rootView: BadgeView(model: badges))
        for sub in [view, badgeHost] as [NSView] {
            sub.frame = root.bounds
            sub.autoresizingMask = [.width, .height]
            root.addSubview(sub)
        }
        window.contentView = root
        self.window = window
        self.view = view

        let now = CACurrentMediaTime()
        lastTick = now
        lastMove = now
        link = view.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)

        HotKeys.register(kVK_ANSI_G) { [settings] in settings.enabled.toggle() }
        HotKeys.register(kVK_ANSI_Equal) { [settings] in settings.nudgeScale(0.25) }
        HotKeys.register(kVK_ANSI_Minus) { [settings] in settings.nudgeScale(-0.25) }
        HotKeys.register(kVK_ANSI_M) { [weak self] in
            Mic.toggleMute()
            self?.micFlashUntil = CACurrentMediaTime() + 1.6
        }

        // macOS brings the real pointer back whenever another app comes forward, and after waking or
        // unlocking: hide it again at once. slowChecks() repeats the hide for the cases nobody announces.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(rehide), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(rehide), name: .init("com.apple.screenIsUnlocked"), object: nil)

        subscription = settings.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.apply() }   // objectWillChange fires before the value lands
        }
        apply()
    }

    func stop() {
        SystemCursor.show()
        capture?.stop()
    }

    @objc private func rehide() {
        guard active else { return }
        SystemCursor.show()
        SystemCursor.hide()
        dirty = true
    }

    private func apply() {
        dirty = true
        material = settings.material
        feel = settings.feel.spring
        scale = settings.scale * Self.baseSize
        wantBadges = settings.badges
        hideWhileTyping = settings.hideWhileTyping
        showDot = settings.dot
        shakeToFind = settings.shake
        if badges.scale != scale { badges.scale = scale }
        if settings.enabled != active {
            active = settings.enabled
            if active {
                spring = Spring(pos: NSEvent.mouseLocation)
                SystemCursor.hide()
                window?.orderFrontRegardless()
            } else {
                SystemCursor.show()
                window?.orderOut(nil)
            }
            link?.isPaused = !active
        }
        updateCapture()
    }

    // MARK: - every frame

    @objc private func tick(_ link: CADisplayLink) {
        // When this frame will be on screen, not when the callback happened to run: the callback's own
        // timing wobbles by a couple of milliseconds, which would show as uneven steps.
        let now = link.targetTimestamp
        let dt = min(max(now - lastTick, 0.001), 1.0 / 30)
        lastTick = now

        let target = NSEvent.mouseLocation
        if target != lastTarget {
            if shakeToFind, shake.feed(dx: target.x - lastTarget.x, at: now) { boostUntil = now + 0.9 }
            lastTarget = target
            lastMove = now
        }
        let before = spring.pos
        spring.step(to: target, dt: dt, omega: feel.omega, zeta: feel.zeta)
        var animating = spring.pos != before

        updateKind()
        if morph < 1 {
            morph = min(1, morph + dt / 0.24)
            animating = true
        }
        let down = NSEvent.pressedMouseButtons != 0
        if down != wasDown {
            wasDown = down
            if !down { ripple = 0 }
        }
        if ripple >= 0 {
            ripple += dt / 0.45
            if ripple >= 1 { ripple = -1 }
            animating = true
        }
        slowChecks(now)
        let hidden = (hideWhileTyping && lastTyping > lastMove) || idleFullScreen
        if approach(&press, down ? 1 : 0, dt * 30) { animating = true }
        if approach(&boost, now < boostUntil ? Self.shakeScale : 1, dt * 12) { animating = true }
        if approach(&opacity, hidden ? 0 : 1, dt * 14) { animating = true }

        guard animating || dirty || (material == .glass && capture?.takeFresh() == true) else { return }
        dirty = false
        render(target: target, now: now)
    }

    /// Eases `value` towards `goal`. True while it is still on its way.
    private func approach(_ value: inout Double, _ goal: Double, _ step: Double) -> Bool {
        guard value != goal else { return false }
        value += (goal - value) * min(1, step)
        if abs(goal - value) < 0.002 { value = goal }
        return true
    }

    private func render(target: CGPoint, now: Double) {
        guard let renderer, let window, let layer = view?.metalLayer else { return }
        let pos = spring.pos
        let screen = NSScreen.screens.first { $0.frame.contains(pos) } ?? NSScreen.main ?? NSScreen.screens[0]
        let bs = screen.backingScaleFactor

        // A square window around the hotspot, snapped to whole pixels. The leftover fraction goes to
        // the shader, so slow movement stays smooth.
        let room = now < boostUntil + 0.6 ? Self.shakeScale : 1
        let side = (Shapes.canvas * scale * room * 1.3 + 40).rounded(.up)
        let ox = ((pos.x - side / 2) * bs).rounded(.down) / bs, oy = ((pos.y - side / 2) * bs).rounded(.down) / bs
        let frame = NSRect(x: ox, y: oy, width: side, height: side)
        if window.frame != frame { window.setFrame(frame, display: false) }
        let pixels = CGSize(width: side * bs, height: side * bs)
        if layer.drawableSize != pixels {
            layer.contentsScale = bs
            layer.drawableSize = pixels
        }
        guard let drawable = layer.nextDrawable() else { return }

        var u = Uniforms()
        u.view = SIMD4(Float(pixels.width), Float(pixels.height), Float((pos.x - ox) * bs), Float((side - (pos.y - oy)) * bs))
        let lag = CGVector(dx: target.x - pos.x, dy: target.y - pos.y), distance = hypot(lag.dx, lag.dy)
        let stretch = 1 + feel.stretch * (1 - exp(-distance / 60))
        u.motion = SIMD4(distance > 0.01 ? Float(lag.dx / distance) : 1, distance > 0.01 ? Float(-lag.dy / distance) : 0,
                         Float(stretch), Float(bs * scale * boost))
        u.anim = SIMD4(Float(morph * morph * (3 - 2 * morph)), Float(press), Float(ripple), Float(opacity))

        var screenTexture: MTLTexture?
        if material == .glass, let capture, capture.displayID == screen.displayID, let texture = capture.texture {
            let bounds = CGDisplayBounds(capture.displayID)                    // global points, y down
            let k = CGFloat(texture.width) / bounds.width                      // capture pixels per point
            let top = NSScreen.screens[0].frame.height - (oy + side)           // window top edge, y down
            u.screen = SIMD4(Float((ox - bounds.minX) * k), Float((top - bounds.minY) * k), Float(texture.width), Float(texture.height))
            u.misc.w = Float(k / bs)
            screenTexture = texture
        }
        u.misc.x = Float(material.rawValue)
        u.misc.y = screenTexture == nil ? 0 : 1
        u.misc.z = kind == .image ? 1 : 0
        if showDot, distance > 1.5 { u.dot = SIMD4(Float(lag.dx * bs), Float(-lag.dy * bs), 1, Float(bs)) }
        u.image = imageInfo
        renderer.draw(into: drawable.texture, from: fromKind, to: kind, screen: screenTexture, uniforms: u, present: drawable)
    }

    // MARK: - which cursor

    private func updateKind() {
        frames += 1
        if let seed = Private.cursorSeed?() {          // changes whenever any app sets a new cursor
            guard seed != lastSeed else { return }
            lastSeed = seed
        } else if frames % 8 != 0 {
            return
        }
        guard let cursor = NSCursor.currentSystem, let print = CursorCatalog.fingerprint(cursor), print != lastPrint else { return }
        lastPrint = print
        let next = catalog.kind(of: cursor, fingerprint: print)
        if next == .image {
            let size = cursor.image.size
            var rect = CGRect(x: 0, y: 0, width: size.width * 4, height: size.height * 4)
            guard let cg = cursor.image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return }
            renderer?.setImage(cg)
            imageInfo = SIMD4(Float(size.width), Float(size.height), Float(cursor.hotSpot.x), Float(cursor.hotSpot.y))
        }
        dirty = true
        guard next != kind else { return }
        fromKind = kind
        kind = next
        morph = fromKind == .image || next == .image ? 1 : 0   // shapes melt into each other, pictures just swap
    }

    // MARK: - ten times a second

    private func slowChecks(_ now: Double) {
        guard now - lastSlow > 0.1 else { return }
        lastSlow = now
        slowCount += 1

        // Like the real pointer in a text field, get out of the way while typing. This only asks how
        // long ago a key went down, never which key. The answer runs a few tenths of a second late, so
        // it is compared with itself: a key was pressed when it jumps. Shortcuts with ⌘ or ⌃ do not count.
        if !NSEvent.modifierFlags.isDisjoint(with: [.command, .control]) { lastShortcut = now }
        let key = now - CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        if key > lastKey + 0.05 {
            if lastKey > 0, now - lastShortcut > 0.5 { lastTyping = now }
            lastKey = key
        }
        // A resting pointer over a full screen video should fade, as the real one does.
        if now - lastMove > 3 {
            if !idleChecked {
                idleChecked = true
                idleFullScreen = frontmostAppIsFullScreen()
            }
        } else {
            idleChecked = false
            idleFullScreen = false
        }
        if slowCount % 3 == 0 {
            updateBadge(now)
            // Hiding an already hidden pointer shows nothing, so this is safe to repeat. Each call adds
            // to a count that showing has to undo, so every five minutes the pile is cleared.
            if active { slowCount % 3000 == 0 ? rehide() : SystemCursor.hide() }
        }
        if slowCount % 10 == 0 { updateCapture() }
    }

    private func updateBadge(_ now: Double) {
        let count = NSPasteboard.general.changeCount   // only the counter: what was copied is never read
        if count != pasteCount {
            if pasteCount != -1 { copiedUntil = now + 1.3 }
            pasteCount = count
        }
        var badge: Badge?
        if wantBadges {
            let muted = Mic.muted
            if muted, Mic.inUse || now < micFlashUntil { badge = .muted }
            else if now < micFlashUntil { badge = .live }
            else if NSEvent.modifierFlags.contains(.capsLock) { badge = .caps }
            else if now < copiedUntil { badge = .copied }
        }
        if badges.badge != badge { badges.badge = badge }
    }

    private func updateCapture() {
        guard let capture else { return }
        if active, material == .glass, ScreenCapture.permitted {
            let screen = NSScreen.screens.first { $0.frame.contains(spring.pos) } ?? NSScreen.screens[0]
            capture.start(displayID: screen.displayID)
        } else if capture.displayID != 0 {
            capture.stop()
        }
    }
}

// MARK: - overlay window

private final class OverlayWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // The cursor has to reach every edge, so the window may hang off the screen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class MetalView: NSView {
    override func makeBackingLayer() -> CALayer { CAMetalLayer() }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
}

// MARK: - badges

enum Badge: Equatable {
    case muted, live, caps, copied

    var symbol: String {
        switch self {
        case .muted: "mic.slash.fill"
        case .live: "mic.fill"
        case .caps: "capslock.fill"
        case .copied: "checkmark"
        }
    }

    var color: Color {
        switch self {
        case .muted: .red
        case .live: .green
        case .caps, .copied: Color(white: 0.14)
        }
    }
}

final class BadgeModel: ObservableObject {
    @Published var badge: Badge?
    @Published var scale = 1.0
}

/// A small round sign at the cursor's tail. It lives in the overlay window, so it glides along for free.
struct BadgeView: View {
    @ObservedObject var model: BadgeModel

    var body: some View {
        ZStack {
            if let badge = model.badge {
                Image(systemName: badge.symbol)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 21, height: 21)
                    .background(Circle().fill(badge.color).shadow(color: .black.opacity(0.3), radius: 2, y: 1))
                    .overlay(Circle().strokeBorder(.white.opacity(0.4), lineWidth: 0.75))
                    .scaleEffect(model.scale.squareRoot())
                    .offset(x: 21 * model.scale, y: 26 * model.scale)
                    .transition(.scale(scale: 0.2).combined(with: .opacity))
                    .id(badge)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: model.badge)
    }
}
