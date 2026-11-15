import AVFoundation
import Foundation

// Phase 7: preview in time with a DAW (MIDI clock, SoundFinder Bridge).

/// The speed that brings a sound to the project's tempo, in half or double time when that is closer.
private func testTempoRate(_ ctx: Context) async throws {
    check(abs(DAWSync.rate(soundBPM: 120, projectBPM: 126) - 1.05) < 1e-9, "120 → 126 BPM plays 5 % faster")
    check(abs(DAWSync.rate(soundBPM: 70, projectBPM: 140) - 1) < 1e-9, "a 70 BPM loop in a 140 BPM song plays as it is (double time)")
    check(abs(DAWSync.rate(soundBPM: 174, projectBPM: 87) - 1) < 1e-9, "and the other way (half time)")
    check(abs(DAWSync.rate(soundBPM: 100, projectBPM: 140) - 1.4) < 1e-9, "100 → 140 BPM")
    equal(DAWSync.rate(soundBPM: 0, projectBPM: 120), 1, "no tempo, no change")
}

/// MIDI clock: the tempo from the ticks, Start, Stop, Continue and Song Position, and silence when it stops coming.
private func testMIDIClock(_ ctx: Context) async throws {
    let clock = MIDIClockSource()
    let start = mach_absolute_time()
    let tick = AVAudioTime.hostTime(forSeconds: 60.0 / 120 / 24)   // 120 BPM
    var time = start
    clock.handle(status: 0xFA, time: time)   // Start
    for _ in 0..<48 {
        time += tick
        clock.handle(status: 0xF8, time: time)
    }
    guard let state = clock.state(atHostTime: time) else { throw TestFailure(description: "no clock state") }
    check(abs(state.bpm - 120) < 0.01, "120 BPM from the ticks: \(state.bpm)")
    check(state.isPlaying, "Start: playing")
    check(abs(state.beat - 2) < 0.01, "48 ticks are two beats: \(state.beat)")
    let later = clock.state(atHostTime: time + tick * 12)
    check(abs((later?.beat ?? 0) - 2.5) < 0.01, "half a beat later: \(later?.beat ?? 0)")

    clock.handle(status: 0xFC, time: time)   // Stop
    check(clock.state(atHostTime: time)?.isPlaying == false, "Stop")
    clock.handle(status: 0xF2, data: (16 << 8) | 0, time: time)   // Song Position: 16 sixteenths = bar 2
    check(abs((clock.state(atHostTime: time)?.beat ?? 0) - 4) < 0.01, "Song Position moves to beat 4")
    clock.handle(status: 0xFB, time: time)   // Continue
    check(clock.state(atHostTime: time)?.isPlaying == true, "Continue")
    check(clock.state(atHostTime: time + AVAudioTime.hostTime(forSeconds: 2)) == nil, "no clock for two seconds: no tempo")
}


/// A Bridge block of the test's own, in memory: the real one belongs to the DAW's plug-ins.
private func makeBridgeBlock() -> UnsafeMutablePointer<sf_bridge_shared> {
    let block = calloc(1, sf_bridge_size())!.assumingMemoryBound(to: sf_bridge_shared.self)
    sf_bridge_init(block)
    return block
}

nonisolated private func bridgeTempo(_ bpm: Double, beat: Double, at time: UInt64, playing: Bool = true, numerator: Int32 = 4,
                         denominator: Int32 = 4, sampleRate: Double = 48_000, frame: UInt64 = 0) -> sf_bridge_tempo {
    sf_bridge_tempo(bpm: bpm, beat: beat, hostTime: time, numerator: numerator, denominator: denominator, playing: playing ? 1 : 0,
                    reserved: 0, sampleRate: sampleRate, frame: frame)
}

// The Bridge plug-in's channel: what a plug-in writes, as SoundFinder reads it.
private func testBridgeChannel(_ ctx: Context) async throws {
    let shared = makeBridgeBlock()
    defer { free(shared) }
    let reader = BridgeClock(shared: shared)
    reader.start()
    defer { reader.stop() }
    let ticks = shared.pointee.ticksPerSecond
    check(ticks > 0, "ticks per second known: \(ticks)")
    let now = mach_absolute_time()

    check(sf_bridge_publish(shared, 1, bridgeTempo(120, beat: 8, at: now)), "the first plug-in writes")
    check(!sf_bridge_publish(shared, 2, bridgeTempo(90, beat: 0, at: now + ticks / 2)), "a second one waits while the first is alive")
    let half = reader.state(atHostTime: now + ticks / 2)
    equal(half?.bpm ?? 0, 120, "the tempo arrives")
    check(abs((half?.beat ?? 0) - 9) < 0.001, "half a second at 120 BPM is one beat on: \(half?.beat ?? 0)")
    equal(half?.isPlaying ?? false, true, "playing")
    equal(half?.beatsPerBar ?? 0, 4, "4/4")

    check(sf_bridge_publish(shared, 1, bridgeTempo(120, beat: 8, at: now, playing: false, numerator: 6, denominator: 8)), "stopped, in 6/8")
    let stopped = reader.state(atHostTime: now + ticks / 2)
    check(stopped?.isPlaying == false && stopped?.beat == 8, "stopped: the position stays")
    equal(stopped?.beatsPerBar ?? 0, 3, "6/8 is three quarter notes")
    check(reader.state(atHostTime: now + ticks * 2) == nil, "a plug-in quiet for a second is gone")
    check(sf_bridge_publish(shared, 1, bridgeTempo(0, beat: 0, at: now)) && reader.state(atHostTime: now) == nil,
          "a DAW that gives no tempo: none to follow")

    check(sf_bridge_publish(shared, 2, bridgeTempo(90, beat: 0, at: now + ticks * 2)), "the next one takes over")
    equal(reader.state(atHostTime: now + ticks * 2)?.bpm ?? 0, 90, "and is read")
    sf_bridge_release(shared, 2)
    check(sf_bridge_publish(shared, 3, bridgeTempo(100, beat: 0, at: now + ticks * 2)), "a plug-in going away leaves the place free at once")
    sf_bridge_release(shared, 3)
}

/// A DAW with a Bridge, as the plug-in would be: its clock counts frames from `frame` at 48 kHz, at 120 BPM from beat
/// 0, written every few milliseconds as its audio thread would. With `jitter`, the moment it says it wrote is off by
/// up to that many seconds either way, as a DAW's audio thread is (its frame and beat stay exact).
nonisolated private final class FakeDAW: @unchecked Sendable {
    let shared: UnsafeMutablePointer<sf_bridge_shared>
    let origin = mach_absolute_time()
    let firstFrame: UInt64 = 100_000
    private let jitter: Double
    private var task: Task<Void, Never>?

    init(_ shared: UnsafeMutablePointer<sf_bridge_shared>, jitter: Double = 0) {
        self.shared = shared
        self.jitter = jitter
        publish(at: origin)
        task = Task.detached { [weak self] in
            while !Task.isCancelled, let self {
                self.publish(at: mach_absolute_time())
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    func frame(at time: UInt64) -> UInt64 {
        firstFrame + UInt64(Double(time - origin) / Double(shared.pointee.ticksPerSecond) * 48_000)
    }

    /// The frame the DAW plays `beat` on.
    func frame(ofBeat beat: Double) -> UInt64 {
        firstFrame + UInt64((beat / 2 * 48_000).rounded())
    }

    func publish(at time: UInt64) {
        let frame = frame(at: time)
        let beat = Double(frame - firstFrame) / 48_000 * 2
        let ticks = Double(shared.pointee.ticksPerSecond)
        let said = Int64(time) + Int64(Double.random(in: -jitter...jitter) * ticks)
        sf_bridge_publish(shared, 7, bridgeTempo(120, beat: beat, at: UInt64(said), frame: frame))
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// What a Bridge plays for these frames.
    func play(from frame: UInt64, count: Int) -> [Float] {
        var left = [Float](repeating: 0, count: count), right = left
        sf_bridge_play(shared, frame, UInt32(count), &left, &right)
        return left
    }
}

/// The player renders into the ring at the DAW's rate, a little ahead of its clock, and a play asked for at a
/// moment of the DAW's starts on that frame.
private func testBridgeAudio(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("bridge-audio")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("tone.wav")
    try writeSine(url, segments: [(1, -12)], channels: 2)
    let shared = makeBridgeBlock()
    defer { free(shared) }
    let daw = FakeDAW(shared)
    defer { daw.stop() }

    let engine = PlaybackEngine()
    try engine.setBridge(shared, sampleRate: 48_000)
    check(engine.bridge != nil && !engine.isLive, "playing through the Bridge")
    try engine.load(url: url)
    try engine.play(from: 0)
    try await Task.sleep(for: .milliseconds(80))
    let now = mach_absolute_time()
    let playhead = daw.frame(at: now)
    let end = sf_bridge_end(shared)
    check(end > playhead && end <= playhead + 2 * BridgeOutput.lead, "a little ahead of the DAW: \(Int64(end) - Int64(playhead)) frames")
    let heard = daw.play(from: playhead, count: 512)
    check(heard.contains { abs($0) > 0.1 }, "the tone is in the ring")

    // in on a moment of the DAW's, 150 ms from now
    engine.stop()
    try await Task.sleep(for: .milliseconds(100))
    let moment = mach_absolute_time() + shared.pointee.ticksPerSecond * 15 / 100
    let target = daw.frame(at: moment)
    try engine.play(from: 0, at: moment)
    while mach_absolute_time() < moment + shared.pointee.ticksPerSecond / 20 { try await Task.sleep(for: .milliseconds(5)) }
    let around = daw.play(from: target - 256, count: 512)
    let first = around.firstIndex { abs($0) > 0.001 } ?? -1
    check(abs(first - 256 - 1) <= 2, "starts on the DAW's frame: \(first - 256) frames off")
    check(around[..<250].allSatisfy { $0 == 0 }, "nothing before it")

    try engine.setBridge(nil)
    check(engine.bridge == nil && engine.isLive, "back to the Mac's output")
    daw.stop()
    let output = BridgeOutput(shared: shared, engine: AVAudioEngine(), sampleRate: 44_100)
    check(!output.fill(now: mach_absolute_time()), "another sample rate, or no DAW: nothing to render")
}

/// Played on a beat of the DAW's, a sound starts on that beat's frame: with a DAW whose audio thread is not steady, and
/// when SoundFinder is held up for longer than it renders ahead before the sound starts.
private func testBridgeBeat(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("bridge-beat")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("tone.wav")
    try writeSine(url, segments: [(1, -12)], channels: 2)
    let shared = makeBridgeBlock()
    defer { free(shared) }
    let daw = FakeDAW(shared, jitter: 0.004)
    defer { daw.stop() }

    let engine = PlaybackEngine()
    try engine.setBridge(shared, sampleRate: 48_000)
    try engine.load(url: url)
    let ticks = Double(shared.pointee.ticksPerSecond)
    for heldUp in [false, true] {
        try await Task.sleep(for: .milliseconds(50))
        let now = mach_absolute_time()
        let beatNow = Double(daw.frame(at: now) - daw.firstFrame) / 48_000 * 2
        let beat = (beatNow + 0.6).rounded(.up)   // at least 300 ms on
        let target = daw.frame(ofBeat: beat)
        try engine.play(from: 0, at: now + UInt64((beat - beatNow) / 2 * ticks), beat: beat)
        if heldUp {
            try await Task.sleep(for: .milliseconds(30))
            engine.bridge?.paused { usleep(80_000) }
        }
        while daw.frame(at: mach_absolute_time()) < target + 2_400 { try await Task.sleep(for: .milliseconds(5)) }
        let around = daw.play(from: target - 256, count: 512)
        let first = around.firstIndex { abs($0) > 0.001 } ?? -1
        check(abs(first - 256 - 1) <= 1, heldUp
              ? "held up for 80 ms before it starts: still on the beat's frame (\(first - 256) off)"
              : "on the beat's frame, with a DAW that jitters by 4 ms (\(first - 256) off)")
        engine.stop()
    }
    try engine.setBridge(nil)
}

/// A jump while it plays in the DAW goes on from where it was asked, at once, and the position follows.
private func testBridgeSeek(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("bridge-seek")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("steps.wav")
    // a second each, louder and louder, at another rate than the DAW's
    try writeSine(url, segments: [(1, -90), (1, -30), (1, -20), (1, -6)], channels: 2, sampleRate: 44_100)
    let shared = makeBridgeBlock()
    defer { free(shared) }
    let daw = FakeDAW(shared)
    defer { daw.stop() }

    let engine = PlaybackEngine()
    try engine.setBridge(shared, sampleRate: 48_000)
    try engine.load(url: url)
    try engine.play(from: 0)
    try await Task.sleep(for: .milliseconds(300))
    try engine.play(from: 3)
    try await Task.sleep(for: .milliseconds(200))
    let position = engine.position
    check(position > 3.1 && position < 3.35, "the position goes on from the jump: \(position)")
    let heard = daw.play(from: daw.frame(at: mach_absolute_time()), count: 2_048)
    let peak = heard.map { abs($0) }.max() ?? 0
    check(peak > 0.4 && peak < 0.6, "the ring plays the second that was asked for: peak \(peak)")
    try engine.setBridge(nil)

    // as in the app: it played through the Mac (too soft to hear), then a Bridge comes as a sound starts
    let live = PlaybackEngine()
    try live.load(url: url)
    try live.play(from: 0)
    try await Task.sleep(for: .milliseconds(200))
    live.stop()
    try live.setBridge(shared, sampleRate: 48_000)
    try live.play(from: 3)
    try await Task.sleep(for: .milliseconds(200))
    try live.play(from: 2)
    try await Task.sleep(for: .milliseconds(200))
    let after = live.position
    check(after > 2.1 && after < 2.35, "after coming from the Mac's output, a jump goes there too: \(after)")
    let peakAfter = daw.play(from: daw.frame(at: mach_absolute_time()), count: 2_048).map { abs($0) }.max() ?? 0
    check(peakAfter > 0.07 && peakAfter < 0.13, "and plays that second: peak \(peakAfter)")
    try live.setBridge(nil)
}

/// The player goes to the DAW while a Bridge is there and comes back when it has gone.
private func testFollowBridge(_ ctx: Context) async throws {
    let shared = makeBridgeBlock()
    defer { free(shared) }
    let player = AudioPlayer(engine: PlaybackEngine(), bridge: BridgeWatch(shared: shared))
    player.followBridge()
    check(!player.isPlayingInDAW, "no Bridge: the Mac's output")
    let now = mach_absolute_time()
    sf_bridge_publish(shared, 7, bridgeTempo(120, beat: 0, at: now, sampleRate: 44_100, frame: 1_000))
    player.followBridge()
    check(player.isPlayingInDAW, "a Bridge: the DAW")
    sf_bridge_publish(shared, 7, bridgeTempo(120, beat: 0, at: now - 2 * shared.pointee.ticksPerSecond, sampleRate: 44_100))
    player.followBridge()
    check(player.isPlayingInDAW, "one look without it is not enough")
    player.followBridge()
    player.followBridge()
    check(!player.isPlayingInDAW, "gone for three looks: back to the Mac's output")

    // a plug-in announces itself; the DAW's audio comes a moment later, and the player goes there by itself
    sf_bridge_announce()
    try await Task.sleep(for: .milliseconds(200))
    sf_bridge_publish(shared, 7, bridgeTempo(120, beat: 0, at: mach_absolute_time(), sampleRate: 44_100, frame: 2_000))
    var waited = 0
    while !player.isPlayingInDAW, waited < 30 {
        sf_bridge_publish(shared, 7, bridgeTempo(120, beat: 0, at: mach_absolute_time(), sampleRate: 44_100, frame: 2_000))
        try await Task.sleep(for: .milliseconds(100))
        waited += 1
    }
    check(player.isPlayingInDAW, "announced: in the DAW without a sound being played (\(waited * 100) ms)")
    // back to the Mac's output before the block goes
    sf_bridge_publish(shared, 7, bridgeTempo(120, beat: 0, at: mach_absolute_time() - 2 * shared.pointee.ticksPerSecond, sampleRate: 44_100))
    for _ in 0..<3 { player.followBridge() }
    check(!player.isPlayingInDAW, "and back")
}

let syncTests: [TestCase] = [
    ("tempo rate", testTempoRate),
    ("MIDI clock", testMIDIClock),
    ("bridge channel", testBridgeChannel),
    ("bridge audio", testBridgeAudio),
    ("bridge seek", testBridgeSeek),
    ("bridge beat", testBridgeBeat),
    ("follow the bridge", testFollowBridge),
]
