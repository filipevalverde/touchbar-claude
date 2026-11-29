import Cocoa
import ApplicationServices

/// Answers a Claude desktop choice card from the Touch Bar by pressing the matching button
/// in Claude's window, through macOS Accessibility (the same way assistive tools click buttons).
///
/// Safety: presses only when exactly one button in Claude's window matches the option's label.
/// No match or several matches → presses nothing and brings Claude forward instead.
/// Only used for choice-card pills; permission prompts are never answered from the Touch Bar.
enum Answerer {
    static let claudeBundleId = "com.anthropic.claudefordesktop"
    private static let queue = DispatchQueue(label: "touchbarclaude.answer")
    private static var busy = false
    private static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar/answer-log.txt")
    }

    /// `fallback` runs on the main thread when nothing was pressed.
    enum Mode {
        case cardSubmit   // choice card, one question, one answer: select it, then press Submit
        case cardSelect   // choice card with several questions or answers: select it, you finish in the app
        case button       // a plain button (the next-step box): pressing it is the answer
    }

    static func press(_ label: String, mode: Mode, fallback: @escaping () -> Void) {
        // Asks macOS to show its "allow Accessibility" dialog the first time; false until granted.
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(opts) else {
            log("not trusted for Accessibility yet: grant it in System Settings, then tap again")
            fallback(); return
        }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: claudeBundleId).first else {
            log("Claude desktop app isn't running"); fallback(); return
        }
        guard !busy else { return }
        busy = true
        queue.async {
            defer { DispatchQueue.main.async { busy = false } }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 1.0)
            // Electron/Chromium only builds its accessibility tree once an assistive client asks for it.
            AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            let roles: Set<String> = mode == .button ? ["AXButton"] : optionRoles
            var matches = find(label, in: root, roles: roles)
            if matches.isEmpty {                // the tree may still be building on the first request
                Thread.sleep(forTimeInterval: 0.4)
                matches = find(label, in: root, roles: roles)
            }
            // An exact label beats "starts with" (e.g. a question that begins with the button's words).
            let exact = matches.filter(\.exact)
            if !exact.isEmpty { matches = exact }
            if matches.count == 1, AXUIElementPerformAction(matches[0].element, kAXPressAction as CFString) == .success {
                if mode == .button { log("pressed \"\(label)\" (\(matches[0].desc))"); return }
                log("selected \"\(label)\" (\(matches[0].desc))")
                guard mode == .cardSubmit else {
                    log("several questions or multi-select: left Submit for you")
                    DispatchQueue.main.async(execute: fallback); return
                }
                Thread.sleep(forTimeInterval: 0.15)       // let the card register the selection
                let sub = find("Submit", in: root, roles: ["AXButton"])
                if sub.count == 1, AXUIElementPerformAction(sub[0].element, kAXPressAction as CFString) == .success {
                    log("pressed Submit (\(sub[0].desc))"); return
                }
                log("selected, but found \(sub.count) Submit buttons, so pressed none")
                if sub.isEmpty { log(diagnose("Submit", in: root)) }
                DispatchQueue.main.async(execute: fallback); return
            }
            if matches.isEmpty { log(diagnose(label, in: root)) }
            log(matches.isEmpty ? "no button labelled \"\(label)\" found"
                                : "\(matches.count) buttons match \"\(label)\", pressed none: " + matches.map(\.desc).joined(separator: " | "))
            DispatchQueue.main.async(execute: fallback)
        }
    }

    private struct Match { let element: AXUIElement; let desc: String; let exact: Bool }

    /// Breadth-first search of Claude's windows for pressable elements whose name is the label.
    private static let optionRoles: Set<String> = ["AXButton", "AXRadioButton", "AXCheckBox", "AXMenuItem", "AXCell", "AXRow", "AXGroup", "AXLink"]

    private static func find(_ label: String, in root: AXUIElement, roles: Set<String> = optionRoles) -> [Match] {
        let want = norm(label)
        var out: [Match] = []
        var queue: [AXUIElement] = (attr(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        var visited = 0
        while !queue.isEmpty, visited < 25_000 {
            let el = queue.removeFirst(); visited += 1
            let role = (attr(el, kAXRoleAttribute) as? String) ?? ""
            if roles.contains(role) {
                let names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
                    .compactMap { attr(el, $0) as? String }.map(norm).filter { !$0.isEmpty }
                // Chromium often names a button by all its text, e.g. "Label Description", so accept a prefix too.
                if names.contains(where: { $0 == want || $0.hasPrefix(want) }), canPress(el) {
                    out.append(Match(element: el, desc: "\(role) \"\(names.first.map { String($0.prefix(60)) } ?? "")\"",
                                     exact: names.contains(want)))
                    continue                    // don't also match its own children
                }
            }
            queue.append(contentsOf: (attr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? [])
        }
        return out
    }

    /// For a miss: what the window looks like, and every element whose text mentions the label's first word.
    private static func diagnose(_ label: String, in root: AXUIElement) -> String {
        let word = norm(label).split(separator: " ").first.map(String.init) ?? ""
        let windows = (attr(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        var lines = ["diagnose \"\(label)\": \(windows.count) window(s): " +
                     windows.map { "\"\((attr($0, kAXTitleAttribute) as? String) ?? "?")\" minimized=\((attr($0, kAXMinimizedAttribute) as? Bool) ?? false)" }.joined(separator: ", ")]
        var queue = windows, visited = 0, roles: [String: Int] = [:]
        while !queue.isEmpty, visited < 25_000 {
            let el = queue.removeFirst(); visited += 1
            let role = (attr(el, kAXRoleAttribute) as? String) ?? "?"
            roles[role, default: 0] += 1
            let names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, "AXRoleDescription"]
                .map { (attr(el, $0) as? String).map(norm) ?? "" }
            if !word.isEmpty, names.prefix(3).contains(where: { $0.contains(word) }), lines.count < 40 {
                var acts: CFArray?; AXUIElementCopyActionNames(el, &acts)
                let a = ((acts as? [String]) ?? []).joined(separator: ",")
                lines.append("   \(role) [\(a)] title=\"\(names[0].prefix(70))\" desc=\"\(names[1].prefix(70))\" value=\"\(names[2].prefix(70))\"")
            }
            queue.append(contentsOf: (attr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? [])
        }
        let top = roles.sorted { $0.value > $1.value }.prefix(12).map { "\($0.key)×\($0.value)" }.joined(separator: " ")
        lines.insert("   visited \(visited) elements; roles: \(top)", at: 1)
        return lines.joined(separator: "\n")
    }

    private static func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    private static func canPress(_ el: AXUIElement) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyActionNames(el, &names) == .success, let a = names as? [String] else { return false }
        return a.contains(kAXPressAction as String)
    }

    private static func norm(_ s: String) -> String {
        s.lowercased().components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Startup check, logged so a rebuild can be verified without tapping: does macOS still trust us?
    static func logTrust() { log("startup: Accessibility trusted = \(AXIsProcessTrusted())") }

    static func log(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let data = Data("\(stamp)  \(line)\n".utf8)
        if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { try? data.write(to: logURL) }
    }
}
