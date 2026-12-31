import AppKit
import Carbon.HIToolbox
import CoreAudio

/// macOS has no public way to hide the pointer from the background or to notice that it changed shape.
/// These WindowServer calls do both. They are looked up by name at launch, so if a future macOS drops
/// one, that feature switches itself off instead of the app failing to start.
enum Private {
    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: T.self) }   // -2 = RTLD_DEFAULT
    }
    static let connection = symbol("_CGSDefaultConnection", (@convention(c) () -> Int32).self)
    static let setProperty = symbol("CGSSetConnectionProperty", (@convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32).self)
    static let cursorSeed = symbol("CGSCurrentCursorSeed", (@convention(c) () -> Int32).self)
}

/// Hides the real pointer while ours is drawn. The WindowServer undoes this by itself when the
/// process ends, so a crash can never leave the Mac without a pointer.
enum SystemCursor {
    private static var hides = 0

    static func hide() {
        guard let connection = Private.connection?(), let set = Private.setProperty else { return }
        _ = set(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        if CGDisplayHideCursor(CGMainDisplayID()) == .success { hides += 1 }
    }

    static func show() {
        while hides > 0 {
            CGDisplayShowCursor(CGMainDisplayID())
            hides -= 1
        }
    }
}

/// Global ⌃⌥ shortcuts. Carbon hot keys need no Accessibility or Input Monitoring permission.
enum HotKeys {
    private static var actions: [UInt32: () -> Void] = [:]

    static func register(_ keyCode: Int, _ action: @escaping () -> Void) {
        if actions.isEmpty {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &id)
                HotKeys.actions[id.id]?()
                return noErr
            }, 1, &spec, nil, nil)
        }
        let id = UInt32(actions.count + 1)
        actions[id] = action
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(keyCode), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x474C_4E54, id: id),
                            GetApplicationEventTarget(), 0, &ref)
    }
}

/// The default microphone: is some app using it, is it muted, and a switch to mute it for every app at once.
/// Glint never opens the microphone, it only reads these flags.
enum Mic {
    private static var volumeBeforeMute: Float32 = 0.7

    private static var device: AudioObjectID? {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let ok = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr
        return ok && id != 0 ? id : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector, input: Bool) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: input ? kAudioDevicePropertyScopeInput : kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func get<T>(_ selector: AudioObjectPropertySelector, input: Bool, _ initial: T) -> T? {
        guard let device else { return nil }
        var a = address(selector, input: input), value = initial, size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(device, &a) else { return nil }
        let status = withUnsafeMutableBytes(of: &value) { AudioObjectGetPropertyData(device, &a, 0, nil, &size, $0.baseAddress!) }
        return status == noErr ? value : nil
    }

    private static func set<T>(_ selector: AudioObjectPropertySelector, _ value: T) -> Bool {
        guard let device else { return false }
        var a = address(selector, input: true), settable = DarwinBoolean(false)
        guard AudioObjectHasProperty(device, &a), AudioObjectIsPropertySettable(device, &a, &settable) == noErr, settable.boolValue else { return false }
        return withUnsafeBytes(of: value) { AudioObjectSetPropertyData(device, &a, 0, nil, UInt32($0.count), $0.baseAddress!) } == noErr
    }

    static var inUse: Bool {
        (get(kAudioDevicePropertyDeviceIsRunningSomewhere, input: false, UInt32(0)) ?? 0) != 0
    }

    static var muted: Bool {
        if let flag = get(kAudioDevicePropertyMute, input: true, UInt32(0)) { return flag != 0 }
        return get(kAudioDevicePropertyVolumeScalar, input: true, Float32(1)) == 0
    }

    static func toggleMute() {
        let mute = !muted
        if set(kAudioDevicePropertyMute, UInt32(mute ? 1 : 0)) { return }
        // Some microphones have no mute switch: turn the input volume down instead, and remember where it was.
        if mute {
            volumeBeforeMute = max(get(kAudioDevicePropertyVolumeScalar, input: true, Float32(1)) ?? 0.7, 0.05)
            _ = set(kAudioDevicePropertyVolumeScalar, Float32(0))
        } else {
            _ = set(kAudioDevicePropertyVolumeScalar, volumeBeforeMute)
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }
}

/// True when the frontmost app's top window covers a whole display: a video or a game in full screen.
func frontmostAppIsFullScreen() -> Bool {
    guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
          let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] else { return false }
    for window in windows where window[kCGWindowOwnerPID] as? pid_t == pid && window[kCGWindowLayer] as? Int == 0 {
        guard let dictionary = window[kCGWindowBounds] as? NSDictionary, let bounds = CGRect(dictionaryRepresentation: dictionary) else { continue }
        return NSScreen.screens.contains { CGDisplayBounds($0.displayID) == bounds }
    }
    return false
}
