import Foundation

/// The tempo from the SoundFinder Bridge plug-in on a track of the DAW: tempo, position, play and stop, with nothing
/// to set up. Between the plug-in's audio blocks the position is worked out from the tempo.
nonisolated final class BridgeClock: TempoSource, @unchecked Sendable {
    private var shared: UnsafeMutablePointer<sf_bridge_shared>?
    /// Mapped here (not a block a test passed).
    private var mapped = false

    /// For tests: a block of their own instead of the plug-ins'.
    init(shared: UnsafeMutablePointer<sf_bridge_shared>? = nil) {
        self.shared = shared
    }

    func start() {
        attach()
    }

    func stop() {
        guard mapped else { return }
        sf_bridge_close(shared)
        shared = nil
        mapped = false
    }

    private func attach() {
        guard shared == nil else { return }
        shared = sf_bridge_attach()
        mapped = shared != nil
    }

    func state(atHostTime hostTime: UInt64) -> TempoState? {
        attach()   // the plug-in makes the block: it may come later
        guard let shared else { return nil }
        var tempo = sf_bridge_tempo()
        guard sf_bridge_read(shared, hostTime, &tempo), tempo.bpm > 0 else { return nil }
        let isPlaying = tempo.playing != 0
        // a time asked for before the block was written counts backwards
        let seconds = (Double(hostTime) - Double(tempo.hostTime)) / Double(shared.pointee.ticksPerSecond)
        let beat = isPlaying ? tempo.beat + seconds * tempo.bpm / 60 : tempo.beat
        let beatsPerBar = tempo.numerator > 0 && tempo.denominator > 0 ? Double(tempo.numerator) * 4 / Double(tempo.denominator) : DAWSync.beatsPerBar
        return TempoState(bpm: tempo.bpm, isPlaying: isPlaying, beat: beat, beatsPerBar: beatsPerBar)
    }
}
