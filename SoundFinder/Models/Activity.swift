import Foundation

/// A long-running job (scanning, analysing, indexing, exporting) as the status bar shows it: what it is doing,
/// how far it got, how fast, how long is left, and when it is over how long it took.
nonisolated struct Activity: Equatable, Sendable, Identifiable {
    enum Kind: Sendable { case scan, analysis, embedding, export }

    let id = UUID()
    let kind: Kind
    /// "Analyzing audio", "Scanning".
    var title: String
    /// What it is working on: a folder name.
    var detail: String?
    /// What `done` and `total` count: "sounds", "files".
    var unit: String
    var done = 0
    /// nil while unknown (a first scan does not know how many files there are).
    var total: Int?
    let started: Date
    var finished: Date?
    /// What was done, once it is over: "Analyzed 8 412 sounds".
    var summary: String?

    init(kind: Kind, title: String, detail: String? = nil, unit: String, total: Int? = nil, started: Date = Date()) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.unit = unit
        self.total = total
        self.started = started
    }

    var isFinished: Bool { finished != nil }

    func elapsed(at now: Date = Date()) -> TimeInterval {
        max((finished ?? now).timeIntervalSince(started), 0)
    }

    /// 0...1, or nil while the total is unknown.
    var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(Double(done) / Double(total), 1)
    }

    /// Items per second, once there is enough to tell.
    func rate(at now: Date = Date()) -> Double? {
        let seconds = elapsed(at: now)
        guard seconds >= 2, done > 0 else { return nil }
        return Double(done) / seconds
    }

    /// Seconds left, once the total and the speed are known and it has run a while.
    func remaining(at now: Date = Date()) -> TimeInterval? {
        guard let total, let rate = rate(at: now), let fraction, fraction >= 0.02, elapsed(at: now) >= 3,
              total > done else { return nil }
        return Double(total - done) / rate
    }

    /// One line for the status bar.
    func statusText(at now: Date = Date()) -> String {
        if isFinished {
            return String(localized: "\(summary ?? title) in \(ListText.elapsed(elapsed(at: now)))")
        }
        var parts = [detail.map { String(localized: "\(title) \($0)") } ?? title]
        if let total {
            parts.append(String(localized: "\(ListText.count(done)) of \(ListText.count(total)) \(unit)"))
        } else if done > 0 {
            parts.append(String(localized: "\(ListText.count(done)) \(unit)"))
        }
        if let rate = rate(at: now) {
            parts.append(rate >= 10 ? String(localized: "\(Int(rate.rounded()))/s") : String(format: "%.1f/s", rate))
        }
        if let remaining = remaining(at: now) {
            parts.append(String(localized: "\(ListText.remaining(remaining)) left"))
        } else if total == nil, elapsed(at: now) >= 3 {
            parts.append(ListText.elapsed(elapsed(at: now)))
        }
        return parts.joined(separator: " · ")
    }
}
