import AVFoundation
import Foundation
import Observation

/// What a DAW says about its tempo right now.
nonisolated struct TempoState: Equatable, Sendable {
    var bpm: Double
    var isPlaying: Bool
    /// Beats since the start of the song, at the moment asked for.
    var beat: Double
    /// Quarter notes in a bar: a preview started while the DAW plays waits for the next bar.
    var beatsPerBar = DAWSync.beatsPerBar
}

/// Where the DAW's tempo comes from.
nonisolated protocol TempoSource: AnyObject, Sendable {
    func start()
    func stop()
    /// The state at `hostTime` (mach absolute time), nil while nothing has been heard.
    func state(atHostTime hostTime: UInt64) -> TempoState?
}

/// Preview in time with the DAW: the tempo comes from the Bridge plug-in or MIDI clock; a sound with a known tempo is
/// stretched to the project's (without changing its pitch) and, while the DAW plays, starts on its next bar.
@Observable
final class DAWSync {
    static let shared = DAWSync()

    enum Source: String, CaseIterable, Identifiable, Sendable {
        case off, bridge, midiClock
        var id: String { rawValue }
        var title: String {
            switch self {
            case .off: return String(localized: "Off")
            case .bridge: return String(localized: "SoundFinder Bridge")
            case .midiClock: return String(localized: "MIDI Clock")
            }
        }
    }

    var source: Source = .off {
        didSet {
            guard source != oldValue else { return }
            UserDefaults.standard.set(source.rawValue, forKey: Prefs.tempoSource)
            connect()
        }
    }

    /// Updated a few times a second for the interface; the player reads `state(at:)` directly.
    private(set) var bpm: Double?
    private(set) var isPlaying = false

    /// Quarter notes in a bar when the source does not say.
    nonisolated static let beatsPerBar = 4.0

    @ObservationIgnored private var active: TempoSource?
    @ObservationIgnored private var timer: Timer?

    init() {
        source = Source(rawValue: UserDefaults.standard.string(forKey: Prefs.tempoSource) ?? "") ?? .off
        connect()
    }

    private func connect() {
        active?.stop()
        active = nil
        timer?.invalidate()
        timer = nil
        bpm = nil
        isPlaying = false
        switch source {
        case .off: return
        case .bridge: active = BridgeClock()
        case .midiClock: active = MIDIClockSource()
        }
        active?.start()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    private func poll() {
        let state = active?.state(atHostTime: mach_absolute_time())
        let rounded = state.map { ($0.bpm * 10).rounded() / 10 }
        if bpm != rounded { bpm = rounded }
        if isPlaying != (state?.isPlaying ?? false) { isPlaying = state?.isPlaying ?? false }
    }

    func state(atHostTime hostTime: UInt64 = mach_absolute_time()) -> TempoState? {
        active?.state(atHostTime: hostTime)
    }

    /// The speed that brings a sound of `soundBPM` to the project's tempo: half or double time when that is closer
    /// (a 70 BPM loop in a 140 BPM song plays at 1×), kept within 0.5×…2×.
    static func rate(soundBPM: Double, projectBPM: Double) -> Double {
        guard soundBPM > 0, projectBPM > 0 else { return 1 }
        var ratio = projectBPM / soundBPM
        while ratio > 1.5 { ratio /= 2 }
        while ratio < 0.75 { ratio *= 2 }
        return min(max(ratio, 0.5), 2)
    }

    /// When the next bar starts (host time), while the DAW plays.
    func nextBar(after hostTime: UInt64 = mach_absolute_time()) -> UInt64? {
        nextBarMoment(after: hostTime)?.hostTime
    }

    /// The next bar, as a host time and as the DAW's beat. The beat comes from the Bridge, with the DAW's own frame
    /// for it: playing through the Bridge, a sound is placed by the beat, to the frame (host times jitter with the
    /// DAW's audio thread).
    func nextBarMoment(after hostTime: UInt64 = mach_absolute_time()) -> (hostTime: UInt64, beat: Double?)? {
        guard let state = state(atHostTime: hostTime), state.isPlaying, state.bpm > 0 else { return nil }
        let bar = state.beatsPerBar
        var beatsToGo = (state.beat / bar).rounded(.up) * bar - state.beat
        if beatsToGo < 0.05 { beatsToGo += bar }   // too close to make it: the one after
        let seconds = beatsToGo * 60 / state.bpm
        return (hostTime + AVAudioTime.hostTime(forSeconds: seconds), source == .bridge ? state.beat + beatsToGo : nil)
    }
}
