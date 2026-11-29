import Foundation
import Security

/// Fetches account-wide plan limits (5-hour + weekly) the same way Claude Code's /usage does,
/// using the login the terminal `claude` keeps in the Keychain. Works with no terminal session open.
///
/// Results are written to ~/.claude/claudebar/status/oauth-usage.json in the same shape Claude Code
/// passes to status lines, so Limits.read() picks them up like any other status file.
/// Tokens never touch disk or the log: only percentages and reset times are saved.
final class UsageFetcher {
    static let shared = UsageFetcher()

    private let service = "Claude Code-credentials"                    // Keychain item the CLI writes
    private let clientId = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"       // Claude Code's public OAuth client
    private let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    private let tokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    private let interval: TimeInterval = 5 * 60

    private var timer: Timer?
    private var busy = false
    private var stopped = false            // set when the login needs a fresh /login; avoids hammering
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

    /// Call after the user signs in again (e.g. from the menu) to resume after a login failure.
    func retry() { stopped = false; fetch() }

    func fetch() {
        guard !busy, !stopped else { return }
        busy = true
        // Keychain reads can block on macOS's "allow access?" prompt, so keep them off the main thread.
        DispatchQueue.global(qos: .utility).async {
            self.withAccessToken { [weak self] token in
                guard let self else { return }
                guard let token else { self.finish(); return }
                self.getUsage(token: token, allowRefresh: true)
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

    private func getUsage(token: String, allowRefresh: Bool) {
        var req = URLRequest(url: usageURL, timeoutInterval: 20)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("touchbar-claude/1.0", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self else { return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401, allowRefresh {
                // Access token rejected before its expiry: renew once and retry.
                self.refresh(force: true) { token in
                    if let token { self.getUsage(token: token, allowRefresh: false) } else { self.finish() }
                }
                return
            }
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

    // MARK: Credentials (Keychain item written by the terminal `claude`)

    private struct Creds { var all: [String: Any]; var account: String }

    private func readCreds() -> Creds? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecReturnData as String: true,
                                kSecReturnAttributes as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var r: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &r)
        guard st == errSecSuccess, let item = r as? [String: Any],
              let data = item[kSecValueData as String] as? Data,
              let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              all["claudeAiOauth"] is [String: Any] else {
            finish(error: st == errSecItemNotFound ? "no Claude Code login in Keychain (run claude, then /login)"
                                                   : "Keychain read failed (\(st))")
            return nil
        }
        return Creds(all: all, account: item[kSecAttrAccount as String] as? String ?? "")
    }

    private func writeCreds(_ c: Creds) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: c.all) else { return false }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: c.account]
        return SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess
    }

    /// Hands back a valid access token, renewing it first if it has expired (or is about to).
    private func withAccessToken(_ done: @escaping (String?) -> Void) {
        guard let c = readCreds(), let o = c.all["claudeAiOauth"] as? [String: Any],
              let token = o["accessToken"] as? String else { done(nil); return }
        let expiresMs = (o["expiresAt"] as? NSNumber)?.doubleValue ?? 0
        if expiresMs / 1000 - Date().timeIntervalSince1970 > 120 { done(token); return }
        refresh(force: false, done)
    }

    /// Renews the login. The refresh token is single-use: the new pair is saved back to the Keychain
    /// immediately so the terminal `claude` keeps working with it.
    private func refresh(force: Bool, _ done: @escaping (String?) -> Void) {
        // Re-read right before renewing: the terminal claude may have just renewed it itself.
        guard var c = readCreds(), var o = c.all["claudeAiOauth"] as? [String: Any],
              let refreshToken = o["refreshToken"] as? String else { done(nil); return }
        let expiresMs = (o["expiresAt"] as? NSNumber)?.doubleValue ?? 0
        if !force, expiresMs / 1000 - Date().timeIntervalSince1970 > 120, let t = o["accessToken"] as? String {
            done(t); return
        }
        var req = URLRequest(url: tokenURL, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("touchbar-claude/1.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "grant_type": "refresh_token", "refresh_token": refreshToken, "client_id": clientId])
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self else { return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard err == nil, code == 200, let data,
                  let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let access = j["access_token"] as? String else {
                let body = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                // Expired / reused / revoked refresh token: only a fresh /login fixes it, so stop trying.
                if (400...403).contains(code) || body.contains("invalid_grant") || body.contains("refresh_token_") {
                    DispatchQueue.main.async { self.stopped = true }
                    self.finish(error: "login expired: run claude in Terminal and /login, then Retry limits")
                } else {
                    self.finish(error: err.map { "refresh network: \($0.localizedDescription)" } ?? "refresh HTTP \(code)")
                }
                done(nil); return
            }
            o["accessToken"] = access
            if let r = j["refresh_token"] as? String { o["refreshToken"] = r }
            if let e = (j["expires_in"] as? NSNumber)?.doubleValue { o["expiresAt"] = (Date().timeIntervalSince1970 + e) * 1000 }
            c.all["claudeAiOauth"] = o
            if !self.writeCreds(c) {
                // The new refresh token is now the only valid one; failing to save it would log the CLI out.
                DispatchQueue.main.async { self.stopped = true }
                self.finish(error: "renewed login but could not save it to Keychain; run /login in claude")
                done(nil); return
            }
            done(access)
        }.resume()
    }
}
