import Foundation

// The power setting: what Automatic picks, how many files at a time, and the bounded parallel loop.

private func testPowerPolicy(_ ctx: Context) async throws {
    equal(PowerPolicy.automatic(lowPower: false, thermal: .nominal, onBattery: false), .maximum, "on power: maximum")
    equal(PowerPolicy.automatic(lowPower: false, thermal: .nominal, onBattery: true), .balanced, "on battery: balanced")
    equal(PowerPolicy.automatic(lowPower: true, thermal: .nominal, onBattery: false), .efficient, "Low Power Mode: efficient")
    equal(PowerPolicy.automatic(lowPower: false, thermal: .serious, onBattery: false), .efficient, "hot: efficient")
    equal(PowerPolicy.automatic(lowPower: false, thermal: .fair, onBattery: false), .balanced, "warm: balanced")

    equal(PowerPolicy.workers(mode: .efficient), 1, "efficient: one file at a time")
    equal(PowerPolicy.workers(requested: true, mode: .efficient), 1, "even when asked")
    check(PowerPolicy.workers(requested: true, mode: .balanced) > PowerPolicy.workers(mode: .balanced) || PowerPolicy.performanceCores == 1,
          "balanced: more when asked than by itself")
    equal(PowerPolicy.workers(mode: .maximum), PowerPolicy.performanceCores + PowerPolicy.efficiencyCores, "maximum: every core")
    check(PowerPolicy.priority(mode: .efficient) == .background && PowerPolicy.priority(mode: .balanced) == .utility
          && PowerPolicy.priority(requested: true, mode: .balanced) == .userInitiated, "priorities: efficiency cores unless asked")

    // every index once, never more lanes at a time than allowed
    final class Tally: @unchecked Sendable {
        let lock = NSLock()
        var seen: [Int] = []
        var running = 0, most = 0
    }
    let tally = Tally()
    PowerPolicy.forEach(50, workers: 3) { index in
        tally.lock.lock(); tally.running += 1; tally.most = max(tally.most, tally.running); tally.seen.append(index); tally.lock.unlock()
        usleep(1_000)
        tally.lock.lock(); tally.running -= 1; tally.lock.unlock()
    }
    equal(tally.seen.sorted(), Array(0..<50), "every file once")
    check(tally.most <= 3, "at most 3 at a time: \(tally.most)")
}

let powerTests: [TestCase] = [
    ("power setting", testPowerPolicy),
]
