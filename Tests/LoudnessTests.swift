import AVFoundation
import Foundation

// Loudness against the EBU reference signals (Tech 3341 / 3342).

/// A WAV of a sine, in segments of (seconds, dBFS peak) on every channel.
func writeSine(
    _ url: URL, hertz: Double = 1_000, segments: [(Double, Double)], channels: Int = 2,
    sampleRate: Double = 48_000, phase: Double = 0
) throws {
    let frames = segments.reduce(0) { $0 + Int($1.0 * sampleRate) }
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
    ]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    var index = 0
    for (seconds, level) in segments {
        let amplitude = pow(10, level / 20)
        for _ in 0..<Int(seconds * sampleRate) {
            let value = Float(amplitude * sin(2 * Double.pi * hertz * Double(index) / sampleRate + phase))
            for channel in 0..<channels { buffer.floatChannelData![channel][index] = value }
            index += 1
        }
    }
    try file.write(from: buffer)
}

private func measure(_ url: URL) throws -> LoudnessResult {
    guard let result = LoudnessAnalyzer.measure(url: url) else { throw TestFailure(description: "not measured") }
    return result
}

private func testLoudnessReference(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("loudness")
    defer { try? FileManager.default.removeItem(at: dir) }

    // Tech 3341 case 1: stereo 1 kHz at -23 dBFS reads -23.0 LUFS.
    let stereo = dir.appendingPathComponent("stereo-23.wav")
    try writeSine(stereo, segments: [(20, -23)])
    let first = try measure(stereo)
    check(abs((first.integrated ?? 0) + 23) < 0.1, "stereo -23 dBFS: \(first.integrated ?? .nan) LUFS")
    check(abs(first.samplePeak + 23) < 0.05, "sample peak -23 dBFS: \(first.samplePeak)")
    check(abs(first.rms + 26.01) < 0.05, "RMS of a sine is 3 dB under its peak: \(first.rms)")
    check(abs(first.crest - 3.01) < 0.05, "crest factor of a sine: \(first.crest)")

    // Same at 44.1 kHz (filter coefficients computed for the rate).
    let cd = dir.appendingPathComponent("stereo-23-44k.wav")
    try writeSine(cd, segments: [(20, -23)], sampleRate: 44_100)
    let cdLoudness = try measure(cd).integrated ?? 0
    check(abs(cdLoudness + 23) < 0.1, "44.1 kHz: \(cdLoudness)")

    // One channel at -20 dBFS: -23.0 LUFS (a single channel carries half the power of two).
    let mono = dir.appendingPathComponent("mono-20.wav")
    try writeSine(mono, segments: [(10, -20)], channels: 1)
    let monoLoudness = try measure(mono).integrated ?? 0
    check(abs(monoLoudness + 23.01) < 0.1, "mono -20 dBFS: \(monoLoudness)")

    // Tech 3342 case 1: 20 s at -20 then 20 s at -30 dBFS: loudness range 10 LU.
    let steps = dir.appendingPathComponent("lra.wav")
    try writeSine(steps, segments: [(20, -20), (20, -30)])
    let lra = try measure(steps)
    check(abs((lra.range ?? 0) - 10) < 1, "loudness range: \(lra.range ?? .nan) LU")
    check(abs((lra.integrated ?? 0) + 22.6) < 0.2, "both halves pass the relative gate (-30 is within 10 LU of the mean): \(lra.integrated ?? .nan)")

    // The curve along the sound for the loudness window: 100 ms steps, each half at its own level.
    if let measured = await LoudnessAnalyzer.measureWithCurves(url: steps) {
        equal(measured.shortTerm.count, 400, "one short-term value every 100 ms")
        check(abs(measured.shortTerm[150] + 20) < 0.1 && abs(measured.shortTerm[399] + 30) < 0.1,
              "short-term follows the steps: \(measured.shortTerm[150]), \(measured.shortTerm[399])")
        check(abs(measured.momentary[203] + 30) < 0.1, "momentary turns after 400 ms: \(measured.momentary[203])")
    } else {
        check(false, "the curve is measured")
    }

    // True peak: a sine at a quarter of the sample rate, sampled 45° off its peaks, has
    // samples 3 dB under its real peak.
    let between = dir.appendingPathComponent("truepeak.wav")
    try writeSine(between, hertz: 12_000, segments: [(2, -6)], channels: 1, phase: Double.pi / 4)
    let peaks = try measure(between)
    check(abs(peaks.samplePeak + 9.01) < 0.1, "samples at -9 dBFS: \(peaks.samplePeak)")
    check(abs(peaks.truePeak + 6) < 0.3, "true peak at -6 dBTP: \(peaks.truePeak)")

    // Silence and very short sounds.
    let silent = dir.appendingPathComponent("silent.wav")
    try writeSine(silent, segments: [(2, -300)])
    check(try measure(silent).integrated == nil, "silence has no loudness")
    let short = dir.appendingPathComponent("short.wav")
    try writeSine(short, segments: [(0.2, -23)])
    let shortResult = try measure(short)
    check(abs((shortResult.integrated ?? 0) + 23) < 0.5, "a 200 ms sound is measured whole: \(shortResult.integrated ?? .nan)")
    check(shortResult.range == nil, "no range under 3 s")
}

private func testChannelWeights(_ ctx: Context) async throws {
    equal(LoudnessMeter.channelWeights(2), [1, 1], "stereo")
    equal(LoudnessMeter.channelWeights(6), [1, 1, 1, 0, 1.41, 1.41], "5.1: LFE out, surrounds louder")
    equal(LoudnessMeter.kWeighting(sampleRate: 48_000, channels: 2).count, 20, "two sections of five per channel")
    // The published 48 kHz shelf coefficients.
    let shelf = LoudnessMeter.kWeighting(sampleRate: 48_000, channels: 1)
    check(abs(shelf[0] - 1.53512485958697) < 1e-6 && abs(shelf[3] + 1.69065929318241) < 1e-6, "BS.1770 shelf at 48 kHz")
}

/// The waveform statistics of the loudness window, on signals whose figures are known: a half-scale sine with a
/// full-scale burst on the left, a constant (DC) on the right; a sine between its samples for the true peak; a sound
/// shorter than one RMS window; silence.
private func testWaveformStatistics(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("statistics")
    defer { try? FileManager.default.removeItem(at: dir) }
    func write(_ name: String, seconds: Double, channels: Int, _ sample: (Int, Int) -> Float) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000.0, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false])
        let frames = Int(seconds * 48_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<channels { for index in 0..<frames { buffer.floatChannelData![channel][index] = sample(channel, index) } }
        try file.write(from: buffer)
        return url
    }
    func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.05) -> Bool { abs(a - b) <= tolerance }

    let stereo = try write("stereo.wav", seconds: 2, channels: 2) { channel, index in
        guard channel == 0 else { return 0.1 }
        let burst = index >= 48_000 && index < 52_800   // 1.0 to 1.1 s at full scale
        return Float((burst ? 1.0 : 0.5) * sin(2 * Double.pi * 1_000 * Double(index) / 48_000))
    }
    guard let measured = await LoudnessAnalyzer.measureWithCurves(url: stereo), measured.channels.count == 2 else {
        check(false, "statistics measured for both channels")
        return
    }
    let left = measured.channels[0], right = measured.channels[1]
    check(near(left.samplePeak, 0, 0.01) && left.samplePeakTime >= 1 && left.samplePeakTime < 1.1,
          "left sample peak 0 dB, in the burst: \(left.samplePeak) at \(left.samplePeakTime) s")
    check(near(left.maxRMS, -3.01) && near(left.maxRMSTime, 1, 0.06), "loudest 50 ms: a full-scale sine, −3 dB, at 1 s: \(left.maxRMS) at \(left.maxRMSTime)")
    check(near(left.minRMS, -9.03), "quietest 50 ms: a half-scale sine, −9 dB: \(left.minRMS)")
    check(near(left.totalRMS, -8.42), "the whole left channel: \(left.totalRMS)")
    check(left.clipped >= 100 && (left.firstClipTime ?? 0) >= 1 && (left.firstClipTime ?? 9) < 1.01,
          "the burst's crests are possibly clipped: \(left.clipped), first at \(left.firstClipTime ?? -1) s")
    check(abs(left.dcOffset) < 0.01, "no DC on the left: \(left.dcOffset) %")
    check(near(right.dcOffset, 10, 0.001), "10 % DC on the right: \(right.dcOffset)")
    check(near(right.samplePeak, -20, 0.01) && near(right.totalRMS, -20, 0.01) && near(right.minRMS, right.maxRMS, 0.01),
          "a constant: peak, RMS, loudest and quietest all −20 dB")
    check(right.clipped == 0 && right.firstClipTime == nil, "nothing clipped on the right")

    // a sine at a quarter of the sample rate, 45° off its peaks: the samples sit 3 dB under the real peak
    let between = try write("between.wav", seconds: 1, channels: 1) { _, index in
        Float(0.5 * sin(Double.pi / 2 * Double(index) + Double.pi / 4))
    }
    if let tp = await LoudnessAnalyzer.measureWithCurves(url: between)?.channels.first {
        check(near(tp.samplePeak, -9.03, 0.02) && tp.truePeak - tp.samplePeak > 2.5, "true peak over the samples: \(tp.truePeak) vs \(tp.samplePeak)")
    } else {
        check(false, "true peak measured")
    }
    if let short = await LoudnessAnalyzer.measureWithCurves(url: try write("short.wav", seconds: 0.02, channels: 1) { _, _ in 0.25 })?.channels.first {
        check(near(short.maxRMS, -12.04, 0.01) && near(short.minRMS, -12.04, 0.01), "a sound shorter than 50 ms is one window: \(short.maxRMS)")
    } else {
        check(false, "a short sound measured")
    }
    if let silent = await LoudnessAnalyzer.measureWithCurves(url: try write("silent.wav", seconds: 0.5, channels: 1) { _, _ in 0 })?.channels.first {
        check(silent.samplePeak == LoudnessMeter.silence && silent.totalRMS == LoudnessMeter.silence && silent.clipped == 0,
              "silence: no peak, no RMS, nothing clipped")
    } else {
        check(false, "silence measured")
    }
}

let loudnessTests: [TestCase] = [
    ("waveform statistics", testWaveformStatistics),
    ("loudness reference signals", testLoudnessReference),
    ("loudness channel weights", testChannelWeights),
]
