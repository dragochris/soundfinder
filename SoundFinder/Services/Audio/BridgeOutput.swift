import AVFoundation
import Foundation

/// SoundFinder's sound played by the SoundFinder Bridge plug-ins in the DAW, instead of the Mac's output. The player's
/// engine renders on a thread of its own, at the DAW's sample rate and a little ahead of the DAW's clock (`lead`),
/// into the ring every Bridge plays from (`sf_bridge.h`): it is heard through the DAW's tracks, in time with them.
/// The DAW's clock paces it, so the two never drift apart.
///
/// With nothing to play for a few seconds the thread stops rendering and only looks at the clock now and then; the
/// next play wakes it.
nonisolated final class BridgeOutput: @unchecked Sendable {
    /// Frames rendered ahead of the DAW: about 43 ms at 48 kHz, what a sound takes to be heard after it starts.
    static let lead: UInt64 = 2_048
    private static let chunk: UInt64 = 256
    /// How far ahead of the DAW a play that wakes the thread starts.
    private static let wakeLead: UInt64 = 256
    /// How far behind the DAW it catches up rather than starting again.
    private static let catchUp = UInt64(SF_BRIDGE_FRAMES / 4)
    private static let idleSeconds = 3.0

    let sampleRate: Double
    private let shared: UnsafeMutablePointer<sf_bridge_shared>
    private let engine: AVAudioEngine
    private let buffer: AVAudioPCMBuffer
    /// Held while rendering; the player holds it while it changes the graph.
    private let lock = NSRecursiveLock()
    private var thread: Thread?
    private var running = false
    private let finished = DispatchSemaphore(value: 0)
    /// Frames rendered since the engine started: its sample time.
    private var rendered: Int64 = 0
    /// The ring frame of the engine's sample 0 (changes when writing starts again).
    private var offset: Int64 = 0
    private var idle = true
    private var holding = false
    private var letGoAt: UInt64 = 0

    /// `engine` renders by hand, in stereo at `sampleRate`, and is started.
    init(shared: UnsafeMutablePointer<sf_bridge_shared>, engine: AVAudioEngine, sampleRate: Double) {
        self.shared = shared
        self.engine = engine
        self.sampleRate = sampleRate
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Self.chunk))!
    }

    func start() {
        running = true
        let thread = Thread { [weak self] in
            while let self, self.running {
                let busy = self.fill(now: mach_absolute_time())
                usleep(busy ? 2_000 : 20_000)
            }
            self?.finished.signal()
        }
        thread.qualityOfService = .userInteractive
        thread.name = "SoundFinder Bridge"
        self.thread = thread
        thread.start()
    }

    /// Stops the thread and waits for it.
    func stop() {
        guard running else { return }
        running = false
        finished.wait()
        thread = nil
    }

    /// Runs `body` with no rendering going on (for changes to the graph).
    func paused<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// Something is about to play: rendering starts again if it had stopped.
    func wake(now: UInt64 = mach_absolute_time()) {
        lock.lock()
        defer { lock.unlock() }
        holding = true
        guard idle, let tempo = clock(now: now) else { return }
        idle = false
        restart(at: frame(at: now, tempo) + Self.wakeLead)
    }

    /// Nothing plays any more: rendering stops a few seconds later (fades and effect tails go on until then).
    func rest(now: UInt64 = mach_absolute_time()) {
        lock.lock()
        defer { lock.unlock() }
        holding = false
        letGoAt = now
    }

    /// The engine's sample time at which the DAW plays `hostTime`; nil when that is too close to make (play at once).
    func sampleTime(forHostTime hostTime: UInt64, now: UInt64 = mach_absolute_time()) -> AVAudioFramePosition? {
        lock.lock()
        defer { lock.unlock() }
        guard let tempo = clock(now: now) else { return nil }
        let sample = Int64(frame(at: hostTime, tempo)) - offset
        return sample > rendered ? sample : nil
    }

    /// The engine's sample time at which the DAW plays `beat`, from the DAW's own frame for its beat (exact, where a
    /// host time is only as steady as the DAW's audio thread); nil when the DAW gives no tempo, or it is too close.
    func sampleTime(forBeat beat: Double, now: UInt64 = mach_absolute_time()) -> AVAudioFramePosition? {
        lock.lock()
        defer { lock.unlock() }
        guard let tempo = clock(now: now), tempo.bpm > 0 else { return nil }
        let frame = Double(tempo.frame) + (beat - tempo.beat) * 60 / tempo.bpm * sampleRate
        let sample = Int64(frame.rounded()) - offset
        return sample > rendered ? sample : nil
    }

    /// One turn of the thread: renders what the DAW will need in the next `lead` frames. False when there is nothing
    /// to do (no clock, or idle).
    @discardableResult
    func fill(now: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !idle, let tempo = clock(now: now) else { return false }
        if !holding, Double(now &- letGoAt) / Double(shared.pointee.ticksPerSecond) > Self.idleSeconds {
            idle = true
            return false
        }
        let playhead = frame(at: now, tempo)
        var end = sf_bridge_end(shared)
        // the DAW's clock jumped: on from where the DAW is
        if end > playhead + 2 * Self.lead || playhead > end + Self.catchUp {
            restart(at: playhead + Self.wakeLead)
            end = sf_bridge_end(shared)
        }
        // A little behind, what was missed is rendered all the same (and not heard): what plays keeps its place on
        // the DAW's clock, instead of everything after it coming late.
        while end < playhead + Self.lead {
            let count = AVAudioFrameCount(min(Self.chunk, playhead + Self.lead - end))
            guard let status = try? engine.renderOffline(count, to: buffer), status == .success, buffer.frameLength > 0 else { break }
            let channels = buffer.floatChannelData!
            sf_bridge_write(shared, channels[0], buffer.format.channelCount > 1 ? channels[1] : nil, buffer.frameLength)
            rendered += Int64(buffer.frameLength)
            end += UInt64(buffer.frameLength)
        }
        return true
    }

    private func clock(now: UInt64) -> sf_bridge_tempo? {
        var tempo = sf_bridge_tempo()
        guard sf_bridge_read(shared, now, &tempo), tempo.sampleRate == sampleRate else { return nil }
        return tempo
    }

    /// The ring frame the DAW plays at `hostTime`.
    private func frame(at hostTime: UInt64, _ tempo: sf_bridge_tempo) -> UInt64 {
        let seconds = (Double(hostTime) - Double(tempo.hostTime)) / Double(shared.pointee.ticksPerSecond)
        return UInt64(max(Double(tempo.frame) + seconds * sampleRate, 0))
    }

    private func restart(at frame: UInt64) {
        sf_bridge_restart(shared, frame)
        offset = Int64(frame) - rendered
    }
}

/// Looks for a Bridge plug-in in a DAW: its sample rate while one plays, nil when there is none. Cheap: one look at
/// the shared block (the plug-in makes it; until then, a failed open).
nonisolated final class BridgeWatch: @unchecked Sendable {
    private(set) var shared: UnsafeMutablePointer<sf_bridge_shared>?

    /// For tests: a block of their own instead of the plug-ins'.
    init(shared: UnsafeMutablePointer<sf_bridge_shared>? = nil) {
        self.shared = shared
    }

    func sampleRate(now: UInt64 = mach_absolute_time()) -> Double? {
        if shared == nil { shared = sf_bridge_attach() }
        guard let shared else { return nil }
        var tempo = sf_bridge_tempo()
        guard sf_bridge_read(shared, now, &tempo), tempo.sampleRate > 0 else { return nil }
        return tempo.sampleRate
    }
}
