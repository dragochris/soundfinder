import AVFoundation
import Foundation

// Phase 7: preview in time with a DAW (MIDI clock here; Ableton Link is built only into the app).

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

let syncTests: [TestCase] = [
    ("tempo rate", testTempoRate),
    ("MIDI clock", testMIDIClock),
]
