import Cocoa
import ApplicationServices

/// Notices regular chats in the Claude desktop app (they run no Claude Code hooks).
///
/// While Claude is writing a reply, the app shows a stop button; Clawd looks for it through
/// Accessibility (the same permission tap-to-answer uses). Reads only button labels, never the
/// conversation. Without Accessibility it does nothing.
final class ChatWatcher {
    static let shared = ChatWatcher()
    static let bundleID = "com.anthropic.claudefordesktop"

    /// What a chat looks like to StatusModel: replying now, or finished at `doneAt`.
    private(set) var replying = false
    private(set) var startedAt = 0.0
    private(set) var doneAt = 0.0

    private let queue = DispatchQueue(label: "chat-watcher", qos: .utility)
    private var busy = false
    private var lastCheck = 0.0
    private var primed = Set<pid_t>()

    /// Called from the main loop; checks at most once a second, off the main thread.
    func tick() {
        let now = CACurrentMediaTime()
        guard !busy, now - lastCheck >= 1.0, AXIsProcessTrusted() else { return }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first else {
            if replying { set(false) }
            return
        }
        lastCheck = now; busy = true
        let pid = app.processIdentifier
        queue.async {
            let on = self.stopButtonShowing(pid)
            DispatchQueue.main.async { self.busy = false; if on != self.replying { self.set(on) } }
        }
    }

    /// The chat as a session, so it drives his moods like a Claude Code session does.
    var session: StatusModel.Session? {
        let now = Date().timeIntervalSince1970
        if replying {
            return .init(id: "claude-app-chat", state: "working", since: startedAt, workStart: startedAt, updated: now, tool: "")
        }
        guard doneAt > 0, now - doneAt < StatusModel.doneHold else { return nil }
        return .init(id: "claude-app-chat", state: "done", since: doneAt, workStart: startedAt, updated: doneAt, tool: "")
    }

    private func set(_ on: Bool) {
        let now = Date().timeIntervalSince1970
        replying = on
        if on { startedAt = now } else { doneAt = now }
    }

    /// Labels Claude uses for the stop button while a reply is coming in.
    private static func isStop(_ label: String) -> Bool {
        let l = label.lowercased()
        return l == "stop" || l.hasPrefix("stop response") || l.hasPrefix("stop generating")
    }

    private func stopButtonShowing(_ pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        if !primed.contains(pid) {
            // Electron builds its web page's accessibility tree only once something asks for it.
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            primed.insert(pid)
        }
        // The Code tab has a Stop button too, but Claude Code's hooks already cover it.
        for web in webAreas(app) {
            let title = attr(web, kAXTitleAttribute) as? String ?? ""
            if title.hasSuffix("Claude Code") { continue }
            if search(web) { return true }
        }
        return false
    }

    private func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    private func children(_ e: AXUIElement) -> [AXUIElement] { attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    private func role(_ e: AXUIElement) -> String { attr(e, kAXRoleAttribute) as? String ?? "" }

    /// The web pages inside the app's windows (they sit a few levels down).
    private func webAreas(_ app: AXUIElement) -> [AXUIElement] {
        var out: [AXUIElement] = []
        var level = (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        for _ in 0..<16 where !level.isEmpty {
            var next: [AXUIElement] = []
            for e in level {
                if role(e) == "AXWebArea" { out.append(e) } else { next += children(e) }
            }
            level = next
        }
        return out
    }

    /// Asks the page for its buttons directly (fast, like VoiceOver's rotor), and checks their labels.
    private func search(_ web: AXUIElement) -> Bool {
        let pred: [String: Any] = ["AXSearchKey": "AXButtonSearchKey", "AXResultsLimit": 400,
                                   "AXDirection": "AXDirectionNext", "AXImmediateDescendantsOnly": false]
        var v: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(web, "AXUIElementsForSearchPredicate" as CFString,
                                                         pred as CFDictionary, &v) == .success,
              let buttons = v as? [AXUIElement] else { return false }
        for b in buttons {
            for key in [kAXDescriptionAttribute, kAXTitleAttribute] {
                if let s = attr(b, key) as? String, Self.isStop(s) { return true }
            }
        }
        return false
    }
}
