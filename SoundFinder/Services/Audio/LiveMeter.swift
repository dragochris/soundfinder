import Accelerate
import AVFoundation
import Foundation
import os

/// What leaves the master output: peak per channel (falling back at 20 dB/s, with a 1.5 s hold) and
/// momentary (400 ms) and short-term (3 s) loudness, K-weighted as in BS.1770. Fed from an engine tap on
/// its own thread, read by the UI at frame rate.
nonisolated final class LiveMeter: @unchecked Sendable {
    struct Reading: Equatable, Sendable {
        /// dBFS per channel, falling.
        var peaks: [Double]
        /// Highest peak of the last 1.5 s, per channel.
        var holds: [Double]
        var momentary: Double?
        var shortTerm: Double?
        /// A sample reached full scale in the last 1.5 s.
        var clipped: Bool

        static let silent = Reading(peaks: [LoudnessMeter.silence, LoudnessMeter.silence],
                                    holds: [LoudnessMeter.silence, LoudnessMeter.silence],
                                    momentary: nil, shortTerm: nil, clipped: false)
    }

    private struct State {
        var sampleRate: Double
        var channels: Int
        var weights: [Float]
        var filters: [vDSP.Biquad<Float>?]
        var subBlockLength: Int
        var subBlockSums: [Double]
        var subBlockCount = 0
        /// Weighted mean square of the last 30 sub-blocks of 100 ms.
        var blocks: [Double] = []
        var peaks: [Double]
        var holds: [Double]
        var holdAges: [Double]
        var clipAge = Double.infinity
        /// When the last buffer came in, so peaks keep falling smoothly between buffers.
        var updated = Date.distantPast
    }

    private let state: OSAllocatedUnfairLock<State>
    private static let fallRate = 20.0      // dB per second
    private static let holdTime = 1.5

    init(sampleRate: Double = 48_000, channels: Int = 2) {
        state = OSAllocatedUnfairLock(initialState: Self.makeState(sampleRate: sampleRate, channels: channels))
    }

    private static func makeState(sampleRate: Double, channels: Int) -> State {
        let coefficients = LoudnessMeter.kWeighting(sampleRate: sampleRate, channels: 1)
        let silence = [Double](repeating: LoudnessMeter.silence, count: channels)
        return State(
            sampleRate: sampleRate, channels: channels, weights: LoudnessMeter.channelWeights(channels),
            filters: (0..<channels).map { _ in vDSP.Biquad(coefficients: coefficients, channelCount: 1, sectionCount: 2, ofType: Float.self) },
            subBlockLength: max(1, Int(sampleRate * 0.1)), subBlockSums: [Double](repeating: 0, count: channels),
            peaks: silence, holds: silence, holdAges: [Double](repeating: .infinity, count: channels))
    }

    /// Starts over (another sound, another output format).
    func reset(sampleRate: Double? = nil, channels: Int? = nil) {
        state.withLock { current in
            current = Self.makeState(sampleRate: sampleRate ?? current.sampleRate, channels: channels ?? current.channels)
        }
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        let channels = (0..<Int(buffer.format.channelCount)).map { Array(UnsafeBufferPointer(start: data[$0], count: frames)) }
        process(channels, sampleRate: buffer.format.sampleRate)
    }

    /// One array of samples per channel, all the same length.
    func process(_ samples: [[Float]], sampleRate: Double) {
        let channels = samples.count
        let frames = samples.first?.count ?? 0
        guard channels > 0, frames > 0 else { return }
        state.withLock { state in
            if channels != state.channels || sampleRate != state.sampleRate {
                state = Self.makeState(sampleRate: sampleRate, channels: channels)
            }
            let seconds = Double(frames) / state.sampleRate
            for channel in 0..<channels {
                let peak = Double(vDSP.maximumMagnitude(samples[channel]))
                let level = peak > 0 ? 20 * log10(peak) : LoudnessMeter.silence
                state.peaks[channel] = max(level, state.peaks[channel] - Self.fallRate * seconds)
                state.holdAges[channel] += seconds
                if level >= state.holds[channel] || state.holdAges[channel] > Self.holdTime {
                    state.holds[channel] = level
                    state.holdAges[channel] = 0
                }
                if peak >= 0.999 { state.clipAge = 0 }
            }
            state.clipAge += seconds
            state.updated = Date()

            // K-weighted power, closed in 100 ms blocks.
            var offset = 0
            while offset < frames {
                let take = min(frames - offset, state.subBlockLength - state.subBlockCount)
                for channel in 0..<channels where state.weights[channel] > 0 {
                    let input = Array(samples[channel][offset..<(offset + take)])
                    let weighted = state.filters[channel]?.apply(input: input) ?? input
                    state.subBlockSums[channel] += Double(vDSP.sumOfSquares(weighted))
                }
                state.subBlockCount += take
                offset += take
                if state.subBlockCount == state.subBlockLength {
                    var power = 0.0
                    for channel in 0..<channels {
                        power += Double(state.weights[channel]) * state.subBlockSums[channel] / Double(state.subBlockLength)
                        state.subBlockSums[channel] = 0
                    }
                    state.blocks.append(power)
                    if state.blocks.count > 30 { state.blocks.removeFirst(state.blocks.count - 30) }
                    state.subBlockCount = 0
                }
            }
        }
    }

    func reading() -> Reading {
        state.withLock { state in
            func loudness(_ count: Int) -> Double? {
                guard state.blocks.count >= count else { return nil }
                let mean = state.blocks.suffix(count).reduce(0, +) / Double(count)
                guard mean > 0 else { return nil }
                let value = -0.691 + 10 * log10(mean)
                return value < -70 ? nil : value
            }
            let fall = Self.fallRate * min(max(Date().timeIntervalSince(state.updated), 0), 1)
            return Reading(peaks: state.peaks.map { max($0 - fall, LoudnessMeter.silence) }, holds: state.holds, momentary: loudness(4), shortTerm: loudness(30),
                           clipped: state.clipAge < Self.holdTime)
        }
    }
}

/// What reaches the safety limiter: how far over full scale it goes, which is about what the limiter takes off.
/// It rises at once and falls back at 20 dB/s (also between buffers), like a console's gain-reduction meter.
/// Fed from an engine tap, read by the UI at frame rate.
nonisolated final class LimiterMeter: @unchecked Sendable {
    private struct State {
        var reduction = 0.0
        var updated = Date.distantPast
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private static let releaseRate = 20.0   // dB per second

    func process(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData, buffer.format.sampleRate > 0 else { return }
        let frames = Int(buffer.frameLength)
        var peak: Float = 0
        for channel in 0..<Int(buffer.format.channelCount) {
            peak = max(peak, vDSP.maximumMagnitude(UnsafeBufferPointer(start: data[channel], count: frames)))
        }
        let level = peak > 1 ? 20 * log10(Double(peak)) : 0
        let now = Date()
        state.withLock { state in
            let fallen = state.reduction - Self.releaseRate * now.timeIntervalSince(state.updated)
            state.reduction = max(level, fallen, 0)
            state.updated = now
        }
    }

    /// dB the limiter is taking off at `date` (0 when under full scale).
    func reduction(at date: Date = Date()) -> Double {
        state.withLock { state in
            max(state.reduction - Self.releaseRate * min(max(date.timeIntervalSince(state.updated), 0), 1), 0)
        }
    }

    /// When the last audio came in: what was measured then has been falling since.
    var lastUpdate: Date { state.withLock(\.updated) }

    func reset() {
        state.withLock { $0 = State() }
    }
}

/// The master fader is laid out in dB the way a console is: most of its travel near 0 dB.
nonisolated enum FaderLaw {
    static let minimumDB = -60.0
    static let maximumDB = 12.0

    static func position(_ decibels: Double) -> Double {
        let clamped = min(max(decibels, minimumDB), maximumDB)
        // 0 dB sits at 80 % of the travel
        if clamped >= 0 { return 0.8 + 0.2 * clamped / maximumDB }
        return 0.8 * pow((clamped - minimumDB) / -minimumDB, 2)
    }

    static func decibels(atFader position: Double) -> Double {
        let position = min(max(position, 0), 1)
        let value = position >= 0.8 ? (position - 0.8) / 0.2 * maximumDB : minimumDB * (1 - (position / 0.8).squareRoot())
        return (value * 2).rounded() / 2   // half-dB steps
    }

    static func gainText(_ decibels: Double) -> String {
        decibels <= minimumDB ? "−∞ dB" : String(format: "%+.1f dB", decibels).replacingOccurrences(of: "-", with: "−")
    }
}
