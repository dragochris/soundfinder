import AVFoundation
import Foundation

// Tests for the player's building blocks: the playback engine (rendered offline, no speakers),
// the waveform peaks and the spectrogram.

// MARK: - Fixtures

/// A WAV where every sample of a channel has the same value (so levels can be read off exactly).
func writeConstantWAV(_ url: URL, values: [Float], frames: Int = 44_100, sampleRate: Double = 44_100) throws {
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: values.count,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
    ]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for (channel, value) in values.enumerated() {
        for index in 0..<frames { buffer.floatChannelData![channel][index] = value }
    }
    try file.write(from: buffer)
}

/// A mono WAV of consecutive sine tones: `[(hertz, seconds)]`.
private func writeSines(_ url: URL, tones: [(Double, Double)], sampleRate: Double = 44_100, amplitude: Float = 0.5) throws {
    let frames = tones.reduce(0) { $0 + Int($1.1 * sampleRate) }
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
    ]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    var index = 0
    for (hertz, seconds) in tones {
        for local in 0..<Int(seconds * sampleRate) {
            buffer.floatChannelData![0][index] = amplitude * Float(sin(2 * Double.pi * hertz * Double(local) / sampleRate))
            index += 1
        }
    }
    try file.write(from: buffer)
}

func offlineEngine() -> PlaybackEngine {
    PlaybackEngine(offlineFormat: AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!)
}

/// Renders in small slices and lets the main queue run in between, as the output device would
/// (the engine queues the next loop pass from a main-queue callback).
func render(_ engine: PlaybackEngine, frames: Int, slice: Int = 1_024) async throws -> [[Float]] {
    var channels: [[Float]] = [[], []]
    var done = 0
    while done < frames {
        let part = try engine.renderOffline(frames: min(slice, frames - done))
        for channel in 0..<2 { channels[channel] += part[channel] }
        done += slice
        try await Task.sleep(for: .milliseconds(2))
    }
    return channels
}

func mean(_ values: ArraySlice<Float>) -> Float {
    values.isEmpty ? 0 : values.reduce(0, +) / Float(values.count)
}

// MARK: - Playback engine

/// Gain and the mono switch act on the running graph.
private func testPlaybackLevels(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("player-levels")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("levels.wav")
    try writeConstantWAV(url, values: [0.4, 0.2], frames: 88_200)

    let engine = offlineEngine()
    let info = try engine.load(url: url)
    equal(info.channels, 2, "two channels")
    equal(info.frames, 88_200, "frames")
    equal(info.duration, 2.0, "duration")

    try engine.play(from: 0)
    var out = try await render(engine, frames: 8_192)
    let left = mean(out[0][4_096...]), right = mean(out[1][4_096...])
    check(abs(left - 0.4) < 0.01 && abs(right - 0.2) < 0.01, "stereo passes through unchanged: \(left) \(right)")

    engine.isMono = true
    out = try await render(engine, frames: 8_192)
    let monoLeft = mean(out[0][4_096...]), monoRight = mean(out[1][4_096...])
    check(abs(monoLeft - monoRight) < 0.005, "mono puts the same signal on both sides: \(monoLeft) \(monoRight)")
    check(abs(monoLeft - 0.3) < 0.02, "mono is the average of left and right (0.3): \(monoLeft)")
    engine.isMono = false

    engine.gainDB = 6.0206
    out = try await render(engine, frames: 8_192)
    check(abs(mean(out[0][4_096...]) - 0.8) < 0.02, "+6 dB doubles the level: \(mean(out[0][4_096...]))")
    engine.gainDB = 0
    engine.stop()
}

/// A region plays once and stops; a start inside the file is honoured; position follows the audio.
private func testPlaybackRegionAndPosition(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("player-region")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("flat.wav")
    try writeConstantWAV(url, values: [0.4, 0.4], frames: 44_100)   // one second

    let engine = offlineEngine()
    try engine.load(url: url)

    // From the middle of the file: about a quarter second later the position is about 0.75 s.
    // (Rendering offline, the player node runs up to one render block ahead of what has been delivered.)
    try engine.play(from: 0.5)
    _ = try await render(engine, frames: 11_025)
    check(abs(engine.position - 0.75) < 0.12, "position follows playback: \(engine.position)")
    engine.stop()
    equal(engine.position, 0, "stopped position")

    // A region of 0.1 s: sound for 0.1 s, then silence, and the end is reported.
    var finished = false
    engine.onFinish = { finished = true }
    try engine.play(from: 0.1, region: 0.1...0.2)
    let out = try await render(engine, frames: 13_230)
    let loud = out[0].filter { abs($0) > 0.2 }.count
    check(abs(loud - 4_410) < 300, "the region lasts 0.1 s: \(loud) frames")
    check(mean(out[0][10_000...]) < 0.01, "silent after the region")
    try await Task.sleep(for: .milliseconds(100))
    check(engine.finishIfPlayedOut() || finished, "the end of a region is detected")
    check(finished, "the end of a region is reported")
    check(!engine.isPlaying, "stopped at the end")
    check(!engine.finishIfPlayedOut(), "and reported only once")
}

/// A loop repeats without a gap, and the position stays inside the region.
private func testPlaybackLoop(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("player-loop")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("flat.wav")
    try writeConstantWAV(url, values: [0.4, 0.4], frames: 44_100)

    let engine = offlineEngine()
    try engine.load(url: url)
    var finished = false
    engine.onFinish = { finished = true }
    try engine.play(from: 0, region: 0.0...0.05, loop: true)   // 2 205 frames, played many times
    let out = try await render(engine, frames: 22_050)
    let quiet = out[0][4_096...].filter { abs($0) < 0.2 }.count
    check(quiet < 50, "no gaps while looping a short region: \(quiet) quiet frames")
    let position = engine.position
    check(position >= 0 && position <= 0.05 + 0.001, "position stays inside the loop: \(position)")
    check(!finished, "a loop never finishes")
    engine.stop()

    // Whole-file loop with a start in the middle: goes to the end, then round from the beginning.
    try engine.play(from: 0.9, loop: true)
    _ = try await render(engine, frames: 8_820)   // 0.2 s: 0.1 s to the end, then 0.1 s of the next pass
    check(abs(engine.position - 0.1) < 0.12, "wraps around the end of the file: \(engine.position)")
    engine.stop()
}

/// Pause keeps the place; resume carries on.
private func testPlaybackPause(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("player-pause")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("flat.wav")
    try writeConstantWAV(url, values: [0.4, 0.4], frames: 44_100)

    let engine = offlineEngine()
    try engine.load(url: url)
    try engine.play(from: 0)
    _ = try await render(engine, frames: 8_820)
    engine.pause()
    let paused = engine.position
    check(abs(paused - 0.2) < 0.12, "paused near 0.2 s: \(paused)")
    check(engine.canResume, "can resume")
    _ = try await render(engine, frames: 4_410)
    equal(engine.position, paused, "position does not move while paused")
    check(try engine.resume(), "resume")
    _ = try await render(engine, frames: 4_410)
    check(engine.position > paused + 0.05, "moves again after resume: \(engine.position)")
    engine.stop()

    var threw = false
    do { try engine.load(url: dir.appendingPathComponent("missing.wav")) } catch PlaybackError.unreadable { threw = true }
    check(threw, "an unreadable file is reported")
}

/// A surround file is folded down to stereo (the player plays this copy).
private func testSurroundDownmix(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("player-downmix")
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("five-one.wav")
    // L R C LFE Ls Rs
    try writeConstantWAV(source, values: [0.2, 0.1, 0.3, 0.9, 0.0, 0.4], frames: 44_100)

    let weights = AudioProcessor.downmixWeights(channels: 6)
    equal(weights.count, 6, "one weight pair per channel")
    check(weights[0].right == 0 && weights[1].left == 0, "left stays left, right stays right")
    check(weights[3].left == 0 && weights[3].right == 0, "the LFE is left out")
    check(weights[2].left > 0 && weights[2].left == weights[2].right, "the centre goes to both sides")
    check(weights[4].left > 0 && weights[4].right == 0 && weights[5].right > 0 && weights[5].left == 0, "surrounds go to their own side")

    let proxy = dir.appendingPathComponent("proxy/five-one (stereo).wav")
    try AudioProcessor.downmixToStereo(source: source, destination: proxy)
    guard let data = WaveformLoader.read(url: proxy, buckets: 100) else { throw TestFailure(description: "no proxy") }
    equal(data.channelCount, 2, "the copy is stereo")
    equal(data.totalFrames, 44_100, "same length")
    let scale = weights[0].left
    let expectedLeft = 0.2 * weights[0].left + 0.3 * weights[2].left + 0.0 * weights[4].left
    let expectedRight = 0.1 * weights[1].right + 0.3 * weights[2].right + 0.4 * weights[5].right
    check(abs(data.maximums[0][50] - expectedLeft) < 1e-4, "left: \(data.maximums[0][50]) vs \(expectedLeft) (scale \(scale))")
    check(abs(data.maximums[1][50] - expectedRight) < 1e-4, "right: \(data.maximums[1][50]) vs \(expectedRight)")
    check(!FileManager.default.fileExists(atPath: proxy.path + ".part"), "no half-written copy is left behind")

    // The mono file plays as loud as the same material in stereo.
    let engine = offlineEngine()
    let mono = dir.appendingPathComponent("mono.wav")
    try writeConstantWAV(mono, values: [0.3], frames: 22_050)
    try engine.load(url: mono)
    try engine.play(from: 0)
    let out = try await render(engine, frames: 12_288)
    check(abs(mean(out[0][8_192...]) - 0.3) < 0.02, "a mono file is not 3 dB quieter: \(mean(out[0][8_192...]))")
}

/// Files with different sample rates and channel counts play one after the other through the same engine.
private func testPlaybackFormatSwitch(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("player-formats")
    defer { try? FileManager.default.removeItem(at: dir) }
    let mono = dir.appendingPathComponent("mono22.wav")
    try writeConstantWAV(mono, values: [0.3], frames: 22_050, sampleRate: 22_050)
    let stereo = dir.appendingPathComponent("stereo48.wav")
    try writeConstantWAV(stereo, values: [0.5, 0.2], frames: 48_000, sampleRate: 48_000)
    let cd = dir.appendingPathComponent("cd44.wav")
    try writeConstantWAV(cd, values: [0.1, 0.1], frames: 44_100, sampleRate: 44_100)

    let engine = offlineEngine()
    for _ in 0..<2 {   // twice round, to hit every switch both ways
        try engine.load(url: mono)
        try engine.play(from: 0)
        var out = try await render(engine, frames: 12_288)
        check(abs(mean(out[0][8_192...]) - 0.3) < 0.03 && abs(mean(out[1][8_192...]) - 0.3) < 0.03, "mono 22 kHz plays on both sides: \(mean(out[0][8_192...]))")

        try engine.load(url: stereo)
        try engine.play(from: 0)
        out = try await render(engine, frames: 12_288)
        check(abs(mean(out[0][8_192...]) - 0.5) < 0.03 && abs(mean(out[1][8_192...]) - 0.2) < 0.03, "stereo 48 kHz keeps its balance: \(mean(out[0][8_192...])) \(mean(out[1][8_192...]))")

        try engine.load(url: cd)
        try engine.play(from: 0)
        out = try await render(engine, frames: 12_288)
        check(abs(mean(out[0][8_192...]) - 0.1) < 0.02, "44.1 kHz stereo: \(mean(out[0][8_192...]))")
    }
    engine.stop()
}

/// No clicks: a start inside the file fades in, a start at the beginning does not (attacks stay as they are),
/// an end inside the file fades out, a loop crosses over from its end to its start, and the sound that was
/// playing when another starts is faded out, not cut.
private func testPlaybackFades(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("player-fades")
    defer { try? FileManager.default.removeItem(at: dir) }
    let flat = dir.appendingPathComponent("flat.wav")
    try writeConstantWAV(flat, values: [0.5, 0.5], frames: 44_100)
    let fade = Int(44_100 * 0.005)

    let engine = offlineEngine()
    try engine.load(url: flat)
    try engine.play(from: 0)
    var out = try await render(engine, frames: 2_048)
    check(abs(out[0][0] - 0.5) < 0.01, "from the beginning the first sample is not faded: \(out[0][0])")
    engine.stop()

    try engine.play(from: 0.5)
    out = try await render(engine, frames: 2_048)
    let onset = out[0].firstIndex { abs($0) > 1e-4 } ?? 0
    check(abs(out[0][onset]) < 0.05, "from inside the file it fades in: \(out[0][onset])")
    check(abs(out[0][onset + fade + 10] - 0.5) < 0.01, "and is at full level after 5 ms: \(out[0][onset + fade + 10])")
    engine.stop()

    try engine.play(from: 0.1, region: 0.1...0.2)
    out = try await render(engine, frames: 8_192)
    let last = out[0].lastIndex { abs($0) > 1e-4 } ?? 0
    check(abs(out[0][last]) < 0.05, "an end inside the file fades out: \(out[0][last])")
    engine.stop()

    // A ramp makes the jump from the end of the loop back to its start as large as it can be.
    let ramp = dir.appendingPathComponent("ramp.wav")
    do {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
        ]
        let file = try AVAudioFile(forWriting: ramp, settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44_100)!
        buffer.frameLength = 44_100
        for index in 0..<44_100 { buffer.floatChannelData![0][index] = Float(index) / 44_100 - 0.5 }
        try file.write(from: buffer)
    }
    try engine.load(url: ramp)
    try engine.play(from: 0, region: 0...0.25, loop: true)   // goes from -0.5 to -0.25, then back
    out = try await render(engine, frames: 44_100)
    var biggestJump: Float = 0
    for index in 2_048..<out[0].count - 1 { biggestJump = max(biggestJump, abs(out[0][index + 1] - out[0][index])) }
    check(biggestJump < 0.01, "the loop crosses over without a jump: \(biggestJump)")
    let position = engine.position
    check(position >= 0 && position <= 0.25 + 0.001, "position stays inside the loop: \(position)")
    engine.stop()

    // Another sound while one plays: the first fades out on its own node.
    let quiet = dir.appendingPathComponent("quiet.wav")
    try writeConstantWAV(quiet, values: [0.1, 0.1], frames: 44_100)
    try engine.load(url: flat)
    try engine.play(from: 0)
    _ = try await render(engine, frames: 4_096)
    try engine.load(url: quiet)
    try engine.play(from: 0)
    out = try await render(engine, frames: 4_096)
    check(abs(mean(out[0][3_000...]) - 0.1) < 0.01, "the new sound plays at its own level: \(mean(out[0][3_000...]))")
    engine.stop()
}

// MARK: - Player logic

func sound(id: Int64, url: URL, missing: Bool = false) -> Sound {
    Sound(
        id: id, path: url.path, fileName: url.lastPathComponent, format: "wav", duration: 1,
        addedAt: Date(), library: "test", folders: "", starred: false, missing: missing)
}

/// Selection, pause and resume, seeking, missing files and normalising, through the real player on an offline engine.
private func testAudioPlayer(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("player-logic")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("quiet.wav")
    try writeConstantWAV(url, values: [0.4, 0.4], frames: 44_100)
    let other = dir.appendingPathComponent("other.wav")
    try writeConstantWAV(other, values: [0.1, 0.1], frames: 22_050)

    let engine = offlineEngine()
    let player = AudioPlayer(engine: engine)
    player.isLooping = false
    player.normalizes = false
    let first = sound(id: 1, url: url)

    // Gain that brings a peak of 0.4 to -1 dBFS (0.891).
    check(abs(AudioPlayer.normalizationGain(peak: 0.4) - 6.96) < 0.05, "normalisation gain: \(AudioPlayer.normalizationGain(peak: 0.4))")
    equal(AudioPlayer.normalizationGain(peak: nil), 0, "no gain without a peak")
    equal(AudioPlayer.normalizationGain(peak: 0), 0, "no gain for silence")
    check(AudioPlayer.normalizationGain(peak: 0.0001) == 24, "gain is capped at +24 dB")
    check(AudioPlayer.normalizationGain(peak: 1) < 0, "a full-scale sound is turned down")

    player.toggle(first)
    check(player.isPlaying(first), "toggle starts the sound")
    equal(player.currentID ?? 0, 1, "current sound")
    check(abs(player.duration - 1.0) < 1e-6, "duration")
    _ = try await render(engine, frames: 4_410)
    player.pause()
    check(!player.isPlaying, "pause")
    let paused = player.currentTime
    check(paused > 0.05 && paused < 0.3, "paused position is kept: \(paused)")
    player.toggle(first)
    check(player.isPlaying, "toggle resumes")

    // A section: playing it selects it; clearing it plays on.
    player.playSelection(first, 0.2...0.4)
    equal(player.selection, 0.2...0.4, "selection")
    check(player.isPlaying, "the section plays")
    player.clearSelection()
    check(player.selection == nil, "selection cleared")
    player.seek(first, to: 0.5)
    check(player.selection == nil && player.isPlaying, "seeking plays from the point, with no selection")
    player.cue(first, at: 0.3)
    check(player.isPlaying && player.currentTime >= 0.29, "a click while it plays carries on from there")
    player.stop()
    check(!player.isPlaying, "stop")
    player.cue(first, at: 0.6)
    check(!player.isPlaying && abs(player.currentTime - 0.6) < 1e-6, "a click while stopped only moves the cursor")
    player.toggle(first)
    check(player.isPlaying && player.currentTime >= 0.59, "and play starts from there")
    player.stop()
    let second = sound(id: 5, url: other)
    player.cue(second, at: 0.2)
    check(!player.isPlaying && player.currentID == 5 && abs(player.currentTime - 0.2) < 1e-6,
          "a click on a sound that is not loaded loads it without playing")

    // Normalising is applied to what is heard.
    player.setPeak(0.4, for: 1)
    player.normalizes = true
    player.toggle(first)
    let out = try await render(engine, frames: 8_192)
    let level = mean(out[0][4_096...])
    check(abs(level - 0.891) < 0.02, "normalised to -1 dBFS: \(level)")
    player.normalizes = false
    let plain = try await render(engine, frames: 8_192)
    check(abs(mean(plain[0][4_096...]) - 0.4) < 0.02, "and back to the original level")
    player.stop()

    // Another sound replaces the current one and drops its selection.
    player.playSelection(first, 0.1...0.2)
    player.play(sound(id: 2, url: other))
    equal(player.currentID ?? 0, 2, "another sound")
    check(player.selection == nil, "its selection is dropped")
    check(abs(player.duration - 0.5) < 1e-6, "duration of the other sound")

    // A missing sound is not an error: nothing plays.
    player.stop()
    player.play(sound(id: 3, url: dir.appendingPathComponent("gone.wav"), missing: true))
    check(!player.isPlaying && player.errorMessage == nil, "a missing sound is silently skipped")
    // An unreadable file is reported.
    player.play(sound(id: 4, url: dir.appendingPathComponent("gone.wav")))
    check(!player.isPlaying && player.errorMessage != nil, "an unreadable file is reported")
    player.stop()
}

// MARK: - Waveform

private func testWaveformData(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("player-waveform")
    defer { try? FileManager.default.removeItem(at: dir) }
    // Left: loud first half (0.5), quiet second half (0.1). Right: silent.
    let url = dir.appendingPathComponent("two.wav")
    let frames = 88_200
    do {   // the writer must be released before the file is read back
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for index in 0..<frames {
            let amplitude: Float = index < frames / 2 ? 0.5 : 0.1
            buffer.floatChannelData![0][index] = index % 2 == 0 ? amplitude : -amplitude
            buffer.floatChannelData![1][index] = 0
        }
        try file.write(from: buffer)
    }

    guard let data = WaveformLoader.read(url: url, buckets: 1_000) else { throw TestFailure(description: "no waveform") }
    equal(data.channelCount, 2, "channels")
    equal(data.totalFrames, frames, "total frames")
    equal(data.bucketCount, 1_000, "buckets")
    check(abs(data.peak - 0.5) < 1e-6, "peak: \(data.peak)")
    check(abs(data.duration - 2.0) < 1e-9, "duration")

    let left = data.columns(start: 0, end: 2, count: 4, channel: 0)
    check(left.maximums[0] > 0.49 && left.minimums[0] < -0.49, "loud first half: \(left.maximums[0])")
    check(left.maximums[3] < 0.11 && left.maximums[3] > 0.09, "quiet second half: \(left.maximums[3])")
    let right = data.columns(start: 0, end: 2, count: 4, channel: 1)
    check(right.maximums.allSatisfy { abs($0) < 1e-6 }, "silent right channel")
    let both = data.columns(start: 0, end: 2, count: 4, channel: nil)
    check(both.maximums[0] > 0.49, "all channels combined takes the loudest")
    let outside = data.columns(start: 2, end: 3, count: 3, channel: 0)
    check(outside.maximums.allSatisfy { $0.isNaN }, "columns past the end of the file are empty")

    // A zoomed-in slice read from the file itself is finer than the overview.
    guard let detail = WaveformLoader.read(url: url, buckets: 2_000, range: 0.5...1.5) else {
        throw TestFailure(description: "no detail")
    }
    equal(detail.firstFrame, 22_050, "detail starts at 0.5 s")
    equal(detail.coveredFrames, 44_100, "detail covers one second")
    check(detail.serves(start: 0.6, end: 0.7, pixels: 100), "detail serves a zoomed view")
    check(!detail.serves(start: 0.0, end: 0.7, pixels: 100), "but not one outside what it covers")
    check(!data.serves(start: 0.6, end: 0.601, pixels: 400), "the overview is too coarse for a very deep zoom")
}

// MARK: - Spectrogram

private func testSpectrogram(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("player-spectrogram")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("tones.wav")
    try writeSines(url, tones: [(1_000, 1.0), (8_000, 1.0)])

    guard let data = SpectrogramAnalyzer.analyze(url: url, range: nil, columns: 40, rows: 120, channels: nil) else {
        throw TestFailure(description: "no spectrogram")
    }
    equal(data.width, 40, "columns")
    equal(data.height, 120, "rows")
    check(abs(data.endTime - 2.0) < 0.01, "covers the file")

    func brightestFrequency(column: Int) -> Double {
        var bestRow = 0
        for row in 0..<data.height where data.levels[column * data.height + row] > data.levels[column * data.height + bestRow] {
            bestRow = row
        }
        return data.frequency(row: bestRow)
    }
    let early = brightestFrequency(column: 5)
    let late = brightestFrequency(column: 34)
    check(early > 700 && early < 1_400, "first half peaks near 1 kHz: \(early)")
    check(late > 6_000 && late < 11_000, "second half peaks near 8 kHz: \(late)")
    check(data.levels.max() == 255, "the loudest cell is full scale")
    check(data.position(of: 1_000) < data.position(of: 8_000), "frequency axis rises")
    check(SpectrogramAnalyzer.image(from: data) != nil, "an image can be made")

    // Only part of the file, and only some channels.
    guard let part = SpectrogramAnalyzer.analyze(url: url, range: 1.2...1.8, columns: 20, rows: 60, channels: [0]) else {
        throw TestFailure(description: "no partial spectrogram")
    }
    check(abs(part.startTime - 1.2) < 0.001 && abs(part.endTime - 1.8) < 0.001, "range respected")

    // A linear axis, a finer analysis and another palette.
    let settings = SpectrogramSettings(logarithmic: false, palette: .ice, fftSize: 8192)
    guard let linear = SpectrogramAnalyzer.analyze(url: url, range: nil, columns: 40, rows: 120, channels: nil, settings: settings) else {
        throw TestFailure(description: "no linear spectrogram")
    }
    check(!linear.logarithmic && linear.lowestHz == 0, "linear from 0 Hz")
    check(abs(linear.position(of: linear.highestHz / 2) - 0.5) < 1e-9, "half the range sits half way up")
    var bestRow = 0
    for row in 0..<linear.height where linear.levels[34 * linear.height + row] > linear.levels[34 * linear.height + bestRow] { bestRow = row }
    let peak = linear.frequency(row: bestRow)
    check(abs(peak - 8_000) < 300, "8 kHz found on the linear axis: \(peak)")
    check(SpectrogramAnalyzer.image(from: linear, palette: .ice) != nil && SpectrogramAnalyzer.image(from: linear, palette: .gray) != nil,
          "every palette makes an image")
}

// MARK: - List

let playerTests: [TestCase] = [
    ("playback levels (volume, gain, mono)", testPlaybackLevels),
    ("playback region and position", testPlaybackRegionAndPosition),
    ("playback loop", testPlaybackLoop),
    ("playback pause", testPlaybackPause),
    ("surround downmix and mono level", testSurroundDownmix),
    ("playback format switching", testPlaybackFormatSwitch),
    ("playback fades", testPlaybackFades),
    ("audio player", testAudioPlayer),
    ("waveform data", testWaveformData),
    ("spectrogram", testSpectrogram),
]
