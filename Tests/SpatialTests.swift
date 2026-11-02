import AVFoundation
import Foundation

// Phase 7: a multichannel sound's mixdown (an instruction, rendered for listening and export) and binaural listening.

/// The standard mixdown is the fold-down the player always used; mute, solo, phase, mono and the LFE do what they say.
private func testMixdownMatrix(_ ctx: Context) async throws {
    let standard = Mixdown.standard(channels: 6)
    let old = AudioProcessor.downmixWeights(channels: 6)
    let new = standard.weights()
    check(zip(old, new).allSatisfy { abs($0.left - $1.left) < 1e-4 && abs($0.right - $1.right) < 1e-4 },
          "the standard 5.1 mixdown is the fold-down the player used: \(new)")
    equal((0..<6).map { Mixdown.label($0, of: 6) }, ["L", "R", "C", "LFE", "Ls", "Rs"], "5.1 channel names")

    var mixdown = standard
    mixdown.channels[2].muted = true
    check(mixdown.weights()[2] == (0, 0) as (Float, Float) || mixdown.weights()[2].left == 0, "a muted centre adds nothing")
    mixdown = standard
    mixdown.channels[4].solo = true
    check(mixdown.weights().enumerated().allSatisfy { $0.offset == 4 || ($0.element.left == 0 && $0.element.right == 0) }, "solo leaves only that channel")
    mixdown = standard
    mixdown.channels[0].inverted = true
    check(mixdown.weights()[0].left < 0, "phase inverted")
    mixdown = standard
    mixdown.includeLFE = true
    check(mixdown.weights()[3].left > 0, "the LFE can be included")
    mixdown = standard
    mixdown.target = .mono
    check(mixdown.weights().allSatisfy { $0.left == $0.right }, "mono puts the same on both sides")
    equal(Mixdown(json: standard.json), standard, "kept as JSON")
}

/// Rendering a mixdown, checking it, and the binaural render: a speaker hard left is louder on the left.
private func testSpatialRender(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("spatial")
    defer { try? FileManager.default.removeItem(at: dir) }
    // 5.1 with a 440 Hz tone in L only.
    let source = dir.appendingPathComponent("surround.wav")
    let rate = 48_000.0, frames = 48_000
    do {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 6,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
        ]
        let file = try AVAudioFile(forWriting: source, settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<6 {
            for index in 0..<frames {
                buffer.floatChannelData![channel][index] = channel == 0 ? Float(0.5 * sin(2 * .pi * 440 * Double(index) / rate)) : 0
            }
        }
        try file.write(from: buffer)
    }
    func sides(_ url: URL) throws -> (left: Float, right: Float, frames: Int) {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let count = Int(buffer.frameLength)
        func rms(_ channel: Int) -> Float {
            let data = buffer.floatChannelData![min(channel, Int(file.processingFormat.channelCount) - 1)]
            return (0..<count).reduce(Float(0)) { $0 + data[$1] * data[$1] }.squareRoot()
        }
        return (rms(0), rms(1), count)
    }

    var mixdown = Mixdown.standard(channels: 6)
    let rendered = try await SpatialRenderer.renderMixdown(source: source, mixdown: mixdown)
    let plain = try sides(rendered)
    check(plain.left > 0.1 && plain.right < 1e-4, "L goes to the left only: \(plain)")
    mixdown.channels[0].destination = .right
    let moved = try sides(try await SpatialRenderer.renderMixdown(source: source, mixdown: mixdown))
    check(moved.right > 0.1 && moved.left < 1e-4, "sent to the right, it is on the right: \(moved)")

    mixdown.channels[0].destination = .both
    let centred = try await SpatialRenderer.renderMixdown(source: source, mixdown: mixdown)
    guard let same = await SpatialRenderer.check(centred) else { throw TestFailure(description: "no check") }
    check(abs(same.correlation - 1) < 0.001 && abs(same.monoLoss) < 0.01, "the same on both sides: correlation 1, nothing lost in mono: \(same)")
    check(same.loudness != nil && same.peak < 0, "loudness and peak measured: \(same)")
    var opposite = Mixdown.standard(channels: 6)
    opposite.channels[0].destination = .both
    opposite.channels[1] = opposite.channels[0]
    opposite.channels[0].inverted = true
    opposite.channels[1].muted = true
    // L to both sides, but inverted: still the same on both sides (both inverted). Opposite sides need two copies:
    opposite.target = .stereo
    guard let inverted = await SpatialRenderer.check(try await SpatialRenderer.renderMixdown(source: source, mixdown: opposite)) else {
        throw TestFailure(description: "no check")
    }
    check(abs(inverted.correlation - 1) < 0.001, "inverting one channel sent to both sides inverts both: \(inverted.correlation)")

    var layout = BinauralLayout.standard(channels: 6)
    equal(layout.azimuths, [-30, 30, 0, 0, -110, 110], "standard speaker angles")
    layout.azimuths[0] = -90
    let binaural = try sides(try await SpatialRenderer.renderBinaural(source: source, layout: layout))
    check(binaural.left > binaural.right * 1.5, "a speaker hard left is louder in the left ear: \(binaural)")
    check(abs(binaural.frames - frames) < 9_000, "about as long as the source: \(binaural.frames)")
}

let spatialTests: [TestCase] = [
    ("mixdown matrix", testMixdownMatrix),
    ("mixdown and binaural render", testSpatialRender),
]
