import Foundation
import IOKit.ps

/// How much of the Mac SoundFinder uses for its heavy work (analysis, scans, renders, stems): how many files at a
/// time and at which priority. Low priorities run on the efficiency cores of Apple silicon, high ones on the
/// performance cores. Chosen in Settings ▸ Performance; Automatic follows Low Power Mode, the battery and the heat.
/// Read from any thread.
nonisolated enum PowerMode: String, CaseIterable, Identifiable, Sendable {
    case automatic, efficient, balanced, maximum

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return String(localized: "Automatic")
        case .efficient: return String(localized: "Efficient")
        case .balanced: return String(localized: "Balanced")
        case .maximum: return String(localized: "Maximum")
        }
    }

    var detail: String {
        switch self {
        case .automatic: return String(localized: "Maximum on power, Balanced on battery, Efficient in Low Power Mode or when the Mac is hot.")
        case .efficient: return String(localized: "One file at a time, on the efficiency cores: slow, but the Mac stays cool and the battery lasts.")
        case .balanced: return String(localized: "Background work on the efficiency cores; what you ask for uses the performance cores.")
        case .maximum: return String(localized: "Every core, for everything: the fastest, and the most power.")
        }
    }
}

nonisolated enum PowerPolicy {
    /// What was chosen in Settings (Automatic unless changed).
    static var chosen: PowerMode {
        PowerMode(rawValue: UserDefaults.standard.string(forKey: Prefs.powerMode) ?? "") ?? .automatic
    }

    /// The mode in force now: the chosen one, or for Automatic, the one the Mac's state calls for.
    static var current: PowerMode {
        let mode = chosen
        guard mode == .automatic else { return mode }
        return automatic(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                         thermal: ProcessInfo.processInfo.thermalState, onBattery: isOnBattery)
    }

    static func automatic(lowPower: Bool, thermal: ProcessInfo.ThermalState, onBattery: Bool) -> PowerMode {
        if lowPower || thermal == .serious || thermal == .critical { return .efficient }
        if onBattery || thermal == .fair { return .balanced }
        return .maximum
    }

    /// Why Automatic chose what it chose ("on battery", "Low Power Mode"…), for Settings.
    static var reason: String {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return String(localized: "Low Power Mode is on") }
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical: return String(localized: "the Mac is hot")
        case .fair: return String(localized: "the Mac is warm")
        default: break
        }
        return isOnBattery ? String(localized: "on battery") : String(localized: "on power")
    }

    static var isOnBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPSBatteryPowerValue
    }

    /// Cores of each kind (Apple silicon has performance and efficiency cores).
    static let performanceCores = max(cores("hw.perflevel0.logicalcpu"), 1)
    static let efficiencyCores = max(cores("hw.perflevel1.logicalcpu"), 1)

    private static func cores(_ name: String) -> Int {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : 0
    }

    /// How many files to work on at once: for work running by itself in the background, or asked for by the user.
    static func workers(requested: Bool = false, mode: PowerMode = current) -> Int {
        switch mode {
        case .efficient: return 1
        case .balanced: return requested ? performanceCores : max(efficiencyCores / 2, 1)
        case .maximum, .automatic: return performanceCores + efficiencyCores
        }
    }

    /// The priority of that work. Background and utility run on the efficiency cores; user-initiated on the
    /// performance cores.
    static func priority(requested: Bool = false, mode: PowerMode = current) -> TaskPriority {
        switch mode {
        case .efficient: return .background
        case .balanced: return requested ? .userInitiated : .utility
        case .maximum, .automatic: return .userInitiated
        }
    }

    /// Hands memory already freed back to the system. After a peak (loading 100 000 sounds, a scan) the allocator
    /// keeps the empty pages for reuse; an app that sits in the background should not hold on to them.
    static func releaseUnusedMemory() {
        malloc_zone_pressure_relief(nil, 0)
    }

    /// Runs `body` for each index, at most `workers` at a time (a bounded `concurrentPerform`).
    static func forEach(_ count: Int, workers: Int, _ body: (Int) -> Void) {
        guard count > 0 else { return }
        let lanes = min(max(workers, 1), count)
        if lanes == 1 {
            for index in 0..<count { body(index) }
            return
        }
        let next = Counter()
        DispatchQueue.concurrentPerform(iterations: lanes) { _ in
            while let index = next.take(below: count) { body(index) }
        }
    }

    private final class Counter: @unchecked Sendable {
        private var value = 0
        private let lock = NSLock()
        func take(below limit: Int) -> Int? {
            lock.lock(); defer { lock.unlock() }
            guard value < limit else { return nil }
            value += 1
            return value - 1
        }
    }
}
