import Foundation
import QuartzCore

/// Today's plant: a different species each day (from a shuffled week), starting as a sprout the
/// first time Clawd runs that day and growing with the time you're actively at your Mac while he's
/// running. It blooms at your usual day's worth of active time (4 hours until it has a few days to
/// go on). The day rolls over at 4am so late nights don't reset it.
final class PlantTracker {
    static let speciesCount = 9

    private struct State: Codable {
        var day: String
        var species: Int
        var active: Double          // active seconds today
        var history: [Double]       // active seconds on recent days (most recent last)
    }

    private var state: State
    private var lastTick = CACurrentMediaTime()
    private var lastSave: Double = 0
    private var lastDayCheck: Double = 0
    private(set) var stage = 0
    private(set) var stageChangedAt: Double = -100

    private static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar/plant.json")
    }

    init() {
        let today = Self.dayKey()
        if let d = try? Data(contentsOf: Self.url), let s = try? JSONDecoder().decode(State.self, from: d) {
            state = s
        } else {
            state = State(day: today, species: Self.species(for: today, avoiding: -1), active: 0, history: [])
        }
        if state.day != today { roll(to: today) }
        stage = Self.stage(for: growth)
    }

    var species: Int { state.species }
    var growth: Double { min(1, state.active / target) }

    /// Your usual day: the median of recent days, once there are a few (kept between 1.5 and 8 hours).
    private var target: Double {
        let recent = Array(state.history.suffix(7)).sorted()
        guard recent.count >= 3 else { return 4 * 3600 }
        return min(8 * 3600, max(1.5 * 3600, recent[recent.count / 2]))
    }

    /// Call often; `active` = you've used the keyboard or trackpad in the last minute.
    func tick(active: Bool) {
        let now = CACurrentMediaTime()
        let dt = min(5, now - lastTick)           // a long gap (sleep, quit) never counts
        lastTick = now
        if now - lastDayCheck > 60 {                // the date only needs checking once a minute
            lastDayCheck = now
            let today = Self.dayKey()
            if today != state.day { roll(to: today) }
        }
        if active { state.active += dt }
        let s = Self.stage(for: growth)
        if s != stage { stage = s; stageChangedAt = now }
        if now - lastSave > 30 { save(); lastSave = now }
    }

    func save() {
        guard let d = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: Self.url, options: .atomic)
    }

    private func roll(to day: String) {
        if state.active > 600 { state.history.append(state.active) }      // only real days count
        state.history = Array(state.history.suffix(14))
        state.species = Self.species(for: day, avoiding: state.species)
        state.day = day
        state.active = 0
        stage = 0
        save()
    }

    /// sprout, two leaves, small, taller, bud, bloom
    static func stage(for g: Double) -> Int {
        let at: [Double] = [0.08, 0.25, 0.45, 0.7, 1.0]
        return at.filter { g >= $0 }.count
    }

    // MARK: Which plant today

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static func dayKey(_ date: Date = Date()) -> String {
        dayFormat.timeZone = .current
        return dayFormat.string(from: date.addingTimeInterval(-4 * 3600))      // the day rolls over at 4am
    }

    private static func dayNumber(_ key: String) -> Int {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "UTC")
        return Int((f.date(from: key) ?? Date()).timeIntervalSince1970 / 86400)
    }

    /// A shuffled order per week, so a week doesn't repeat; never the same as yesterday.
    private static func species(for key: String, avoiding previous: Int) -> Int {
        let n = dayNumber(key)
        var order = Array(0..<speciesCount)
        var seed = UInt64(truncatingIfNeeded: (n / 7) &* 2654435761 &+ 97)
        func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed >> 33 }
        for i in stride(from: order.count - 1, to: 0, by: -1) { order.swapAt(i, Int(next() % UInt64(i + 1))) }
        let pick = order[n % 7]
        return pick == previous ? order[(n % 7 + 1) % order.count] : pick
    }
}
