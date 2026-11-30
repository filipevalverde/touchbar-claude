import Cocoa

/// When you last touched the keyboard, trackpad or mouse for real.
///
/// macOS's idle clocks also count input that apps fake, like Mouse Jiggler gliding the pointer
/// every few seconds to keep Teams green, so Clawd would never sleep. A listen-only event tap
/// (allowed by the Accessibility permission) sees who sent each pointer event: hardware events
/// have no sending process; posted ones carry the poster's pid. Keyboard events aren't tapped
/// (that would need Input Monitoring); macOS's per-type clocks cover them, and jigglers don't type.
/// Without Accessibility it falls back to macOS's idle clock.
final class RealInput {
    static let shared = RealInput()
    private var tap: CFMachPort?
    private var lastPointer = CACurrentMediaTime() - CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    private var noted: Set<String> = []

    private static let pointerTypes: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown,
        .rightMouseDragged, .otherMouseDown, .otherMouseDragged, .scrollWheel,
        CGEventType(rawValue: 29)!, CGEventType(rawValue: 30)!]                // trackpad gestures
    private static let keyTypes: [CGEventType] = [.keyDown, .flagsChanged, CGEventType(rawValue: 14)!]   // + system keys

    func start() {
        guard tap == nil, AXIsProcessTrusted() else { return }
        let mask = Self.pointerTypes.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let cb: CGEventTapCallBack = { _, type, ev, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = RealInput.shared.tap { CGEvent.tapEnable(tap: t, enable: true) }
            } else {
                RealInput.shared.saw(ev)
            }
            return Unmanaged.passUnretained(ev)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                        eventsOfInterest: mask, callback: cb, userInfo: nil) else { return }
        tap = t
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    private func saw(_ ev: CGEvent) {
        let pid = pid_t(ev.getIntegerValueField(.eventSourceUnixProcessID))
        let real = pid == 0
        if real { lastPointer = CACurrentMediaTime() }
        // Note each new kind of sender once, so it's easy to check what's being ignored.
        let who = real ? "hardware" : (NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)")
        if noted.insert(who).inserted {
            StatusModel.sleepLog(real ? "pointer input from hardware: counts as you" : "pointer input from \(who): ignored")
        }
    }

    /// Seconds since real input. Falls back to macOS's idle clock until the tap is running.
    var idleSeconds: Double {
        guard tap != nil else {
            return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        }
        let keys = Self.keyTypes.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
        return min(keys, CACurrentMediaTime() - lastPointer)
    }
}
