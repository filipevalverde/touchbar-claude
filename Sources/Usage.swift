import Foundation
import Security

/// Fetches account-wide plan limits (5-hour + weekly) the same way Claude Code's /usage does,
/// using the login Claude Code keeps in the Keychain (read-only). Works with no terminal session open.
///
/// Results are written to ~/.claude/claudebar/status/oauth-usage.json in the same shape Claude Code
/// passes to status lines, so Limits.read() picks them up like any other status file.
/// Tokens never touch disk or the log: only percentages and reset times are saved.
final class UsageFetcher {
    static let shared = UsageFetcher()

    private let service = "Claude Code-credentials"                    // Keychain item the CLI writes
    private let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    private let interval: TimeInterval = 5 * 60

    private var timer: Timer?
    private var busy = false
    private(set) var lastError: String?
    private(set) var lastSuccess: Date?

    private var outURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/claudebar/status/oauth-usage.json")
    }

    func start() {
        fetch()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in self?.fetch() }
    }

    /// "Refresh limits" in the menu.
    func retry() { fetch() }

    func fetch() {
        guard !busy else { return }
        busy = true
        // Keychain reads can block on macOS's "allow access?" prompt, so keep them off the main thread.
        DispatchQueue.global(qos: .utility).async {
            self.withAccessToken { [weak self] token in
                guard let self else { return }
                guard let token else { self.finish(); return }
                self.getUsage(token: token)
            }
        }
    }

    private func finish(error: String? = nil) {
        DispatchQueue.main.async {
            self.busy = false
            if let error { self.lastError = error; NSLog("TouchbarClaude usage: %@", error) }
        }
    }

    // MARK: Usage request

    private func getUsage(token: String) {
        var req = URLRequest(url: usageURL, timeoutInterval: 20)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("touchbar-claude/1.0", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self else { return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 { self.finish(error: Self.waiting); self.askClaudeCodeToRenew(); return }
            guard err == nil, code == 200, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                self.finish(error: err.map { "network: \($0.localizedDescription)" } ?? "usage HTTP \(code)")
                return
            }
            self.save(json)
            DispatchQueue.main.async { self.lastSuccess = Date(); self.lastError = nil }
            self.finish()
        }.resume()
    }

    /// Converts the /usage response into the status-line shape Limits.read() already understands.
    private func save(_ json: [String: Any]) {
        func window(_ key: String) -> [String: Any]? {
            guard let w = json[key] as? [String: Any],
                  let pct = (w["utilization"] as? NSNumber)?.doubleValue else { return nil }
            var out: [String: Any] = ["used_percentage": pct]
            if let r = w["resets_at"] as? String, let d = Self.parseDate(r) { out["resets_at"] = d.timeIntervalSince1970 }
            return out
        }
        var limits: [String: Any] = [:]
        if let f = window("five_hour") { limits["five_hour"] = f }
        if let s = window("seven_day") { limits["seven_day"] = s }
        guard !limits.isEmpty else { finish(error: "usage response had no limits"); return }
        let doc: [String: Any] = ["rate_limits": limits, "source": "oauth-usage",
                                  "fetched_at": Date().timeIntervalSince1970]
        guard let data = try? JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted]) else { return }
        try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: outURL, options: .atomic)
    }

    private static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    // MARK: Credentials (Keychain item written by Claude Code)

    /// Reads Claude Code's access token. Read-only on purpose: Claude Code renews its own login.
    /// Renewing it from here meant writing the Keychain item, which reset who may read it, so
    /// Claude Code's own `security` tool started asking for your password. And the renewal code
    /// is single-use, so two apps renewing at once could log one of them out.
    private func withAccessToken(_ done: @escaping (String?) -> Void) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var r: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &r)
        guard st == errSecSuccess, let data = r as? Data,
              let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let o = all["claudeAiOauth"] as? [String: Any], let token = o["accessToken"] as? String else {
            finish(error: st == errSecItemNotFound ? "no Claude Code login in Keychain (run claude, then /login)"
                                                   : "Keychain read failed (\(st))")
            done(nil); return
        }
        let expiresMs = (o["expiresAt"] as? NSNumber)?.doubleValue ?? 0
        guard expiresMs == 0 || expiresMs / 1000 > Date().timeIntervalSince1970 else {
            finish(error: Self.waiting)                 // keep the last numbers meanwhile
            askClaudeCodeToRenew()
            done(nil); return
        }
        done(token)
    }

    static let waiting = "waiting for Claude Code to renew its login"

    // MARK: Renewal (done by Claude Code itself)

    private var lastRenew = 0.0

    /// The login only gets renewed when the `claude` command runs, so someone who works in the
    /// desktop app all day ends up with an expired one and frozen numbers. `claude -p /cost` is a
    /// local command (no prompt is sent, nothing counts against your limits), but it starts Claude
    /// Code, which renews its own login. Then we fetch again. At most every 20 minutes.
    private func askClaudeCodeToRenew() {
        guard Thread.isMainThread else { DispatchQueue.main.async { self.askClaudeCodeToRenew() }; return }
        let now = Date().timeIntervalSince1970
        guard now - lastRenew > 20 * 60, let claude = Self.claudePath else { return }
        lastRenew = now
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: claude)
            p.arguments = ["-p", "/cost", "--no-session-persistence"]
            p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar")
            var env = ProcessInfo.processInfo.environment
            env["CLAUDEBAR_SKIP"] = "1"                  // our hook ignores this run: it's not a session
            p.environment = env
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            let deadline = Date().addingTimeInterval(90)
            while p.isRunning && Date() < deadline { usleep(200_000) }
            if p.isRunning { p.terminate(); return }
            DispatchQueue.main.async { self.fetch() }
        }
    }

    private static var claudePath: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
