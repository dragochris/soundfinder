import CoreMIDI
import Foundation
import os

/// The tempo of a DAW that sends MIDI clock (24 ticks a beat, Start, Stop, Continue, Song Position). SoundFinder
/// listens on every MIDI source and on a virtual input called "SoundFinder", which a DAW can send its clock to.
nonisolated final class MIDIClockSource: TempoSource, @unchecked Sendable {
    private struct State {
        /// Host times of the latest ticks, to measure the tempo.
        var ticks: [UInt64] = []
        /// Ticks since the song's start (Song Position and Start reset it).
        var position = 0
        var lastTick: UInt64 = 0
        var isPlaying = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private var client = MIDIClientRef()
    private var input = MIDIPortRef()
    private var destination = MIDIEndpointRef()

    func start() {
        guard client == 0 else { return }
        MIDIClientCreateWithBlock("SoundFinder" as CFString, &client) { [weak self] notification in
            // a source appeared: listen to it too
            if notification.pointee.messageID == .msgSetupChanged { self?.connectSources() }
        }
        let receive: MIDIReceiveBlock = { [weak self] list, _ in self?.receive(list) }
        MIDIInputPortCreateWithProtocol(client, "SoundFinder Clock" as CFString, ._1_0, &input, receive)
        MIDIDestinationCreateWithProtocol(client, "SoundFinder" as CFString, ._1_0, &destination, receive)
        connectSources()
    }

    func stop() {
        if destination != 0 { MIDIEndpointDispose(destination) }
        if input != 0 { MIDIPortDispose(input) }
        if client != 0 { MIDIClientDispose(client) }
        client = 0
        input = 0
        destination = 0
    }

    private func connectSources() {
        guard input != 0 else { return }
        for index in 0..<MIDIGetNumberOfSources() {
            MIDIPortConnectSource(input, MIDIGetSource(index), nil)
        }
    }

    var connections: Int {
        state.withLock { $0.lastTick != 0 && hostSeconds(mach_absolute_time() - $0.lastTick) < 1 ? 1 : 0 }
    }

    private func receive(_ list: UnsafePointer<MIDIEventList>) {
        for packet in list.unsafeSequence() {
            let words = packet.words()
            for word in words where word >> 28 == 0x1 {   // system messages
                let status = UInt8((word >> 16) & 0xFF)
                handle(status: status, data: word & 0xFFFF, time: packet.pointee.timeStamp == 0 ? mach_absolute_time() : packet.pointee.timeStamp)
            }
        }
    }

    /// Exposed for the tests.
    func handle(status: UInt8, data: UInt32 = 0, time: UInt64) {
        state.withLock { state in
            switch status {
            case 0xF8:   // clock tick
                state.ticks.append(time)
                if state.ticks.count > 48 { state.ticks.removeFirst(state.ticks.count - 48) }
                if state.isPlaying { state.position += 1 }
                state.lastTick = time
            case 0xFA:   // start
                state.position = 0
                state.isPlaying = true
            case 0xFB:   // continue
                state.isPlaying = true
            case 0xFC:   // stop
                state.isPlaying = false
            case 0xF2:   // song position, in sixteenths (6 ticks each)
                let sixteenths = Int((data >> 8) & 0x7F) | (Int(data & 0x7F) << 7)
                state.position = sixteenths * 6
            default:
                break
            }
        }
    }

    func state(atHostTime hostTime: UInt64) -> TempoState? {
        state.withLock { state in
            guard state.ticks.count >= 6, let first = state.ticks.first, let last = state.ticks.last, last > first else { return nil }
            // no clock for a second: the DAW stopped sending
            guard hostSeconds(hostTime > last ? hostTime - last : 0) < 1 else { return nil }
            let tick = hostSeconds(last - first) / Double(state.ticks.count - 1)
            let bpm = 60 / (tick * 24)
            let sinceLast = hostTime > last ? hostSeconds(hostTime - last) : 0
            let beat = (Double(state.position) + (state.isPlaying ? sinceLast / tick : 0)) / 24
            return TempoState(bpm: bpm, isPlaying: state.isPlaying, beat: beat)
        }
    }

    private func hostSeconds(_ ticks: UInt64) -> Double {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(ticks) * Double(info.numer) / Double(info.denom) / 1_000_000_000
    }
}
