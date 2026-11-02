import AVFoundation
import Foundation
import Observation

/// What a DAW says about its tempo right now.
nonisolated struct TempoState: Equatable, Sendable {
    var bpm: Double
    var isPlaying: Bool
    /// Beats since the start of the song (or of the Link timeline), at the moment asked for.
    var beat: Double
}

/// Where the DAW's tempo comes from: MIDI clock or Ableton Link.
nonisolated protocol TempoSource: AnyObject, Sendable {
    func start()
    func stop()
    /// The state at `hostTime` (mach absolute time), nil while nothing has been heard.
    func state(atHostTime hostTime: UInt64) -> TempoState?
    /// How many others are there (Link peers, or 1 when a clock is coming in).
    var connections: Int { get }
}

/// Preview in time with the DAW: the tempo comes from MIDI clock or Ableton Link; a sound with a known tempo is
/// stretched to the project's (without changing its pitch) and, while the DAW plays, starts on its next bar.
@Observable
final class DAWSync {
    static let shared = DAWSync()

    enum Source: String, CaseIterable, Identifiable, Sendable {
        case off, midiClock, link
        var id: String { rawValue }
        var title: String {
            switch self {
            case .off: return String(localized: "Off")
            case .midiClock: return String(localized: "MIDI Clock")
            case .link: return String(localized: "Ableton Link")
            }
        }
    }

    /// Ableton Link is built separately (C++); the app gives the factory when it has it.
    @ObservationIgnored var makeLinkSource: (() -> TempoSource)?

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
    private(set) var connections = 0

    /// Beats in a bar: a preview started while the DAW plays waits for the next bar.
    static let beatsPerBar = 4.0

    @ObservationIgnored private var active: TempoSource?
    @ObservationIgnored private var timer: Timer?

    init() {
        source = Source(rawValue: UserDefaults.standard.string(forKey: Prefs.tempoSource) ?? "") ?? .off
        connect()
    }

    var isAvailable: Bool { makeLinkSource != nil }

    private func connect() {
        active?.stop()
        active = nil
        timer?.invalidate()
        timer = nil
        bpm = nil
        isPlaying = false
        connections = 0
        switch source {
        case .off: return
        case .midiClock: active = MIDIClockSource()
        case .link: active = makeLinkSource?()
        }
        active?.start()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    /// Called again once the app has set `makeLinkSource` (Link was chosen before it existed).
    func reconnect() { connect() }

    private func poll() {
        let state = active?.state(atHostTime: mach_absolute_time())
        let rounded = state.map { ($0.bpm * 10).rounded() / 10 }
        if bpm != rounded { bpm = rounded }
        if isPlaying != (state?.isPlaying ?? false) { isPlaying = state?.isPlaying ?? false }
        let peers = active?.connections ?? 0
        if connections != peers { connections = peers }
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
        guard let state = state(atHostTime: hostTime), state.isPlaying, state.bpm > 0 else { return nil }
        let bar = Self.beatsPerBar
        var beatsToGo = (state.beat / bar).rounded(.up) * bar - state.beat
        if beatsToGo < 0.05 { beatsToGo += bar }   // too close to make it: the one after
        let seconds = beatsToGo * 60 / state.bpm
        return hostTime + AVAudioTime.hostTime(forSeconds: seconds)
    }
}
