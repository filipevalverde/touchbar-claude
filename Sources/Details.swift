import Cocoa

/// A tool call Claude has made that hasn't returned yet: what a permission prompt or choice card is about.
struct PendingTool {
    var id: String
    var tool: String
    var summary: String        // short "what it wants to do", for permission prompts
    var options: [String]      // choice-card answers (AskUserQuestion), first question only
    var questionCount = 0
    var multiSelect = false

    init(id: String, tool: String, input: [String: Any]) {
        self.id = id; self.tool = tool
        func base(_ k: String) -> String { ((input[k] as? String) ?? "").split(separator: "/").last.map(String.init) ?? "" }
        switch tool {
        case "AskUserQuestion":
            let qs = (input["questions"] as? [[String: Any]]) ?? []
            questionCount = qs.count
            let q = qs.first
            multiSelect = (q?["multiSelect"] as? Bool) ?? false
            options = ((q?["options"] as? [[String: Any]]) ?? []).compactMap { $0["label"] as? String }
            summary = (q?["question"] as? String) ?? "Has a question for you"
        case "Bash":
            options = []
            let d = (input["description"] as? String) ?? (input["command"] as? String) ?? ""
            summary = d.isEmpty ? "Wants to run a command" : "Wants to: " + d
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            options = []
            let f = base(tool == "NotebookEdit" ? "notebook_path" : "file_path")
            summary = f.isEmpty ? "Wants to edit a file" : "Wants to edit " + f
        case "WebFetch":
            options = []
            let host = (input["url"] as? String).flatMap { URL(string: $0)?.host } ?? ""
            summary = host.isEmpty ? "Wants to open a web page" : "Wants to open " + host
        default:
            options = []
            let name = tool.hasPrefix("mcp__") ? (tool.components(separatedBy: "__").last ?? tool) : tool
            summary = "Wants to use " + name
        }
    }
}

/// What we know about one Claude Code session, read from its transcript (.jsonl).
struct SessionDetails {
    var model = ""            // e.g. "claude-opus-5-5"
    var effort = ""           // e.g. "medium"
    var contextTokens = 0     // tokens in the context window on the latest request
    var outputTokens = 0      // total tokens Claude has written this session
    var prompts = 0           // messages you sent
    var startedAt: Date?
    var project = ""
    var branch = ""
    var pending: [PendingTool] = []   // tool calls with no result yet, oldest first
    var nextStep: [String] = []        // buttons in the app's "next step" box after a reply; cleared by your next message


    var modelName: String { Self.prettyModel(model) }

    /// Context window size: 1M models are marked "[1m]"; otherwise assume 200k unless usage proves bigger.
    var contextLimit: Int {
        if model.contains("[1m]") || contextTokens > 200_000 { return 1_000_000 }
        return 200_000
    }

    static func prettyModel(_ id: String) -> String {
        guard !id.isEmpty else { return "—" }
        var s = id.replacingOccurrences(of: "[1m]", with: "")
        if s.hasPrefix("claude-") { s.removeFirst(7) }
        let parts = s.split(separator: "-").map(String.init)
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().prefix { $0.allSatisfy(\.isNumber) && $0.count <= 2 }.joined(separator: ".")
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " " + version)
    }
}

/// Reads transcripts incrementally (only the bytes appended since the last read).
final class TranscriptReader {
    private struct Cache { var offset: UInt64; var details: SessionDetails; var tail: Data }
    private var cache: [String: Cache] = [:]
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    func details(transcript path: String, cwd: String) -> SessionDetails? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        var c = cache[path] ?? Cache(offset: 0, details: SessionDetails(), tail: Data())
        let size = (try? fh.seekToEnd()) ?? 0
        if size < c.offset { c = Cache(offset: 0, details: SessionDetails(), tail: Data()) } // file was rewritten
        if size > c.offset {
            try? fh.seek(toOffset: c.offset)
            let chunk = c.tail + (fh.readDataToEndOfFile())
            c.offset = size
            var lines = chunk.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            c.tail = Data(lines.removeLast())   // keep any half-written last line for next time
            for line in lines where !line.isEmpty { apply(Data(line), to: &c.details) }
        }
        if !cwd.isEmpty { c.details.project = (cwd as NSString).lastPathComponent }
        cache[path] = c
        return c.details
    }

    private func apply(_ line: Data, to d: inout SessionDetails) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        let type = obj["type"] as? String
        if d.startedAt == nil, let ts = obj["timestamp"] as? String { d.startedAt = iso.date(from: ts) }
        if let b = obj["gitBranch"] as? String, !b.isEmpty, b != "HEAD" { d.branch = b }
        if (obj["isSidechain"] as? Bool) == true { return }   // subagent traffic: not the main context
        if type == "user", let msg = obj["message"] as? [String: Any] {
            // Count real prompts, not tool results (those are also "user" messages).
            if msg["content"] is String { d.prompts += 1; d.pending.removeAll(); d.nextStep = [] }
            else if let arr = msg["content"] as? [[String: Any]] {
                if arr.contains(where: { $0["type"] as? String == "text" }) { d.prompts += 1; d.nextStep = [] }
                let done = Set(arr.compactMap { $0["type"] as? String == "tool_result" ? $0["tool_use_id"] as? String : nil })
                if !done.isEmpty { d.pending.removeAll { done.contains($0.id) } }
            }
        }
        guard type == "assistant", let msg = obj["message"] as? [String: Any] else { return }
        if let m = msg["model"] as? String, m.hasPrefix("claude") { d.model = m }
        for b in (msg["content"] as? [[String: Any]]) ?? [] where b["type"] as? String == "tool_use" {
            if let id = b["id"] as? String, let name = b["name"] as? String {
                let input = (b["input"] as? [String: Any]) ?? [:]
                if name.hasSuffix("ccd_turn__wrap_up") {
                    // Reply buttons only: built-in app actions draw their own text, which we can't know.
                    d.nextStep = ((input["actions"] as? [[String: Any]]) ?? [])
                        .filter { $0["action"] == nil }.compactMap { $0["label"] as? String }
                }
                d.pending.append(PendingTool(id: id, tool: name, input: input))
                if d.pending.count > 20 { d.pending.removeFirst() }
            }
        }
        if let e = obj["effort"] as? String { d.effort = e }
        if let u = msg["usage"] as? [String: Any] {
            let n = { (k: String) in (u[k] as? Int) ?? 0 }
            let ctx = n("input_tokens") + n("cache_read_input_tokens") + n("cache_creation_input_tokens")
            if ctx > 0 { d.contextTokens = ctx }
            d.outputTokens += n("output_tokens")
        }
    }
}

func compactTokens(_ n: Int) -> String {
    if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
    if n >= 1000 { return "\(Int((Double(n) / 1000).rounded()))k" }
    return "\(n)"
}

/// Account-wide plan usage + per-session cost, captured by the Touchbar Claude status line.
struct Limits {
    var fiveHour: Double?, fiveReset: Double?
    var week: Double?, weekReset: Double?
    var cost: Double?

    static func read(sessionId: String?) -> Limits? {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar/status")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let jsons = files.filter { $0.pathExtension == "json" }
        func load(_ u: URL) -> [String: Any]? {
            guard let d = try? Data(contentsOf: u) else { return nil }
            return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        }
        func mtime(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        var l = Limits()
        // Plan limits are per account, so the newest file wins.
        // Newest file that actually carries limits (a status-line file from a failed request may not).
        let withLimits = jsons.sorted { mtime($0) > mtime($1) }.lazy.compactMap { load($0)?["rate_limits"] as? [String: Any] }
        if let rl = withLimits.first {
            let five = rl["five_hour"] as? [String: Any], week = rl["seven_day"] as? [String: Any]
            l.fiveHour = (five?["used_percentage"] as? NSNumber)?.doubleValue
            l.fiveReset = (five?["resets_at"] as? NSNumber)?.doubleValue
            l.week = (week?["used_percentage"] as? NSNumber)?.doubleValue
            l.weekReset = (week?["resets_at"] as? NSNumber)?.doubleValue
        }
        if let sid = sessionId, let o = load(dir.appendingPathComponent("\(sid).json")),
           let cost = o["cost"] as? [String: Any] {
            l.cost = (cost["total_cost_usd"] as? NSNumber)?.doubleValue
        }
        return l
    }
}

/// Colors a limit bar by pace, not just by how full it is.
/// Projects where usage ends up at reset if you keep going at the current rate,
/// and takes whichever is worse: that projection or the raw percentage.
enum Pace {
    enum Level: Int { case ok = 0, warn, bad }
    static let fiveHourWindow: Double = 5 * 3600
    static let weekWindow: Double = 7 * 86400

    static func level(pct: Double, reset: Double?, window: Double,
                      now: Double = Date().timeIntervalSince1970) -> Level {
        let used = pct / 100
        var lvl: Level = used >= 0.90 ? .bad : used >= 0.75 ? .warn : .ok
        if let r = reset, r > now, used > 0 {
            // Treat at least 5% of the window as elapsed so a fresh window doesn't overreact.
            let elapsed = min(1, max(0.05, 1 - (r - now) / window))
            let projected = used / elapsed
            let paced: Level = projected >= 1.4 ? .bad : projected >= 0.9 ? .warn : .ok
            if paced.rawValue > lvl.rawValue { lvl = paced }
        }
        return lvl
    }
}

enum DetailsRenderer {
    private static let labelFont = NSFont.systemFont(ofSize: 9, weight: .semibold)
    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)

    static func draw(_ c: CGContext, bounds: CGRect, details d: SessionDetails?, limits l: Limits?) {
        var x = bounds.minX + 54
        guard let d else {
            text("No Claude Code session yet", NSFont.systemFont(ofSize: 12), .init(white: 1, alpha: 0.6),
                 at: NSPoint(x: x, y: bounds.midY - 8))
            return
        }
        func chip(_ label: String, width: CGFloat, divider: Bool = true, value: (CGFloat) -> Void) {
            text(label, labelFont, NSColor(white: 1, alpha: 0.45), at: NSPoint(x: x, y: bounds.minY + 1))
            value(x)
            if divider {
                c.setFillColor(CGColor(gray: 1, alpha: 0.15))
                c.fill(CGRect(x: x + width - 8, y: bounds.minY + 5, width: 1, height: bounds.height - 10))
            }
            x += width
        }
        let vy = bounds.minY + 13

        chip(d.effort.isEmpty ? "MODEL" : "MODEL · \(d.effort.uppercased())", width: 108) { x in
            text(d.modelName, valueFont, .white, at: NSPoint(x: x, y: vy))
        }

        // Two plan-limit gauges in place of context + tokens written.
        // Countdown sits in the grey label ("5H LIMIT · 2h"); the value is just the bar and a percentage.
        func limitChip(_ name: String, _ pct: Double?, _ reset: Double?, window: Double, width: CGFloat, divider: Bool = true) {
            let past = reset.map { $0 <= Date().timeIntervalSince1970 } ?? false
            var label = name
            if let r = reset, !past, pct != nil { label += " · " + resetIn(r) }
            chip(label, width: width, divider: divider) { x in
                guard let pct else {
                    text("no data", valueFont, NSColor(white: 1, alpha: 0.45), at: NSPoint(x: x, y: vy)); return
                }
                gauge(c, x: x, y: vy + 5, pct: past ? 0 : pct / 100,
                      level: past ? .ok : Pace.level(pct: pct, reset: reset, window: window))
                text(past ? "reset" : "\(Int(pct.rounded()))%", valueFont, .white, at: NSPoint(x: x + 38, y: vy))
            }
        }
        limitChip("5H LIMIT", l?.fiveHour, l?.fiveReset, window: Pace.fiveHourWindow, width: 98)
        limitChip("WEEKLY LIMIT", l?.week, l?.weekReset, window: Pace.weekWindow, width: 112, divider: false)

    }

    private static func resetIn(_ epoch: Double) -> String {
        let s = max(0, epoch - Date().timeIntervalSince1970)
        if s >= 86400 { return "\(Int(s / 86400))d" }
        if s >= 3600 { return "\(Int(s / 3600))h" }
        return "\(max(1, Int(s / 60)))m"
    }

    static func gauge(_ c: CGContext, x: CGFloat, y: CGFloat, pct: Double, width w: CGFloat = 32, level: Pace.Level? = nil) {
        let h: CGFloat = 6
        c.setFillColor(CGColor(gray: 1, alpha: 0.18))
        c.fill(CGRect(x: x, y: y, width: w, height: h))
        let p = min(1, max(0, pct))
        let lvl = level ?? (p < 0.6 ? .ok : p < 0.85 ? .warn : .bad)
        let color: CGColor = lvl == .ok ? CGColor(srgbRed: 0.55, green: 0.82, blue: 0.49, alpha: 1)
            : lvl == .warn ? CGColor(srgbRed: 0.95, green: 0.76, blue: 0.31, alpha: 1)
            : CGColor(srgbRed: 0.91, green: 0.40, blue: 0.36, alpha: 1)
        c.setFillColor(color)
        c.fill(CGRect(x: x, y: y, width: max(1, w * CGFloat(p)), height: h))
    }

    private static func text(_ s: String, _ f: NSFont, _ col: NSColor, at p: NSPoint, maxWidth: CGFloat = .greatestFiniteMagnitude) {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let a = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: col, .paragraphStyle: para])
        if maxWidth < .greatestFiniteMagnitude {
            a.draw(with: NSRect(x: p.x, y: p.y, width: maxWidth, height: f.pointSize + 5), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        } else {
            a.draw(at: p)
        }
    }
}
