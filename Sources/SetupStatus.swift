import Cocoa
import ApplicationServices

/// Lets setup.sh follow along: writes ~/.claude/claudebar/setup-status.json whenever
/// Accessibility or plan-limits status changes. A Terminal script can't check another app's
/// permissions itself, so the app reports its own.
///
/// Launched with `--request-accessibility`, it also shows macOS's Accessibility dialog right away.
enum SetupStatus {
    private static var last = ""
    private static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar/setup-status.json")
    }

    static func start() {
        if CommandLine.arguments.contains("--request-accessibility") {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
        write()
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in write() }
    }

    private static func write() {
        let u = UsageFetcher.shared
        let limits = u.lastSuccess != nil ? "ok" : (u.lastError ?? "pending")
        let body: [String: Any] = ["accessibility": AXIsProcessTrusted(), "limits": limits]
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]),
              let s = String(data: data, encoding: .utf8), s != last else { return }   // only on change
        last = s
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
