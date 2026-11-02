import Foundation
import AVFoundation
func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { exit(1) } }
let base = "/private/tmp/claude-501/harness/ap"
let sr = 44100.0

// stereo, 2 s: left = ramp 0..0.25 (so reverse is detectable), right = constant 0.1 in first half, 0 after
let src = URL(fileURLWithPath: "\(base)/src.wav")
do {
    let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
    let file = try AVAudioFile(forWriting: src, settings: fmt.settings)
    let n = 88200
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!
    buf.frameLength = AVAudioFrameCount(n)
    for i in 0..<n {
        buf.floatChannelData![0][i] = 0.25 * Float(i) / Float(n)
        buf.floatChannelData![1][i] = i < n / 2 ? 0.1 : 0
    }
    try file.write(from: buf)
}
func samples(_ url: URL) throws -> (channels: [[Float]], rate: Double) {
    let f = try AVAudioFile(forReading: url)
    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
    try f.read(into: b)
    let c = Int(f.processingFormat.channelCount), n = Int(b.frameLength)
    return ((0..<c).map { Array(UnsafeBufferPointer(start: b.floatChannelData![$0], count: n)) }, f.processingFormat.sampleRate)
}
func render(_ o: EditOptions, _ r: ClosedRange<Double>? = nil, _ name: String) async throws -> URL {
    let dest = URL(fileURLWithPath: "\(base)/\(name).wav")
    try await AudioProcessor.render(source: src, options: o, region: r, to: dest)
    return dest
}
let eps: Float = 0.002

// reverse
var o = EditOptions(); o.reversed = true
var out = try samples(try await render(o, nil, "rev"))
check(out.channels.count == 2 && out.channels[0].count == 88200, "reverse keeps 2 channels and length")
check(abs(out.channels[0][0] - 0.25) < 0.01 && out.channels[0][88199] < 0.01, "left channel reversed")
check(abs(out.channels[1][0]) < eps && abs(out.channels[1][88199] - 0.1) < eps && abs(out.channels[1][60000] - 0.1) < eps, "right channel reversed (silence first)")

// normalize
o = EditOptions(); o.normalized = true
out = try samples(try await render(o, nil, "norm"))
let peak = out.channels.flatMap { $0 }.map { abs($0) }.max()!
check(abs(peak - AudioProcessor.normalizeTarget) < 0.01, "normalized to -1 dBFS (peak \(peak))")

// mono
o = EditOptions(); o.mono = true
out = try samples(try await render(o, nil, "mono"))
check(out.channels.count == 1, "mono has 1 channel")
check(abs(out.channels[0][1000] - (0.25 * 1000 / 88200 + 0.1) / 2) < eps, "mono is the channel average")

// region of the processed signal (reverse + region 0.5...1.0 s)
o = EditOptions(); o.reversed = true
out = try samples(try await render(o, 0.5...1.0, "region"))
check(abs(Double(out.channels[0].count) - 0.5 * sr) < 2, "region length 0.5 s: \(out.channels[0].count)")
// processed[t] = source[2 - t]; at processed t = 0.5 s the left sample is source at 1.5 s = 0.25*1.5/2 = 0.1875
check(abs(out.channels[0][0] - 0.1875) < 0.005, "region starts at the right place: \(out.channels[0][0])")

// no edits + region = plain excerpt; output is 24-bit WAV
out = try samples(try await render(EditOptions(), 1.0...1.5, "cut"))
check(abs(out.channels[0][0] - 0.125) < 0.005, "excerpt without edits")
let asset = try AVAudioFile(forReading: URL(fileURLWithPath: "\(base)/cut.wav"))
check((asset.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int) == 24, "output is 24-bit")

// errors
do { _ = try await render(EditOptions(), 5...6, "bad"); check(false, "region beyond file should throw") }
catch { check(error is AudioProcessorError, "region outside the file refused: \(error)") }
do { try await AudioProcessor.render(source: URL(fileURLWithPath: "/nope.wav"), options: EditOptions(), region: nil, to: URL(fileURLWithPath: "\(base)/x.wav")); check(false, "missing source should throw") }
catch { check(true, "missing source throws") }

// ranged waveform peaks
let full = WaveformLoader.read(url: src, buckets: 100)!
check(full.rangeStart == 0 && abs(full.rangeLength - 2.0) < 0.001 && abs(full.duration - 2.0) < 0.001, "full range covers whole file")
let part = WaveformLoader.read(url: src, buckets: 50, range: 1.0...1.5)!
check(abs(part.rangeStart - 1.0) < 0.001 && abs(part.rangeLength - 0.5) < 0.001 && abs(part.duration - 2.0) < 0.001, "ranged peaks describe their range")
// left ramp at t in [1.0, 1.5] has max ~0.25*1.5/2 = 0.1875 and min ~0 (right channel is 0 there, so min = 0 and max from left)
check(abs(part.maximums.last! - 0.1875) < 0.01 && part.maximums.first! > 0.12 && part.maximums.first! < 0.14, "ranged peaks match the signal: \(part.maximums.first!)...\(part.maximums.last!)")

// destination naming is stable and distinguishes edits / regions
let d1 = ProcessedFiles.destination(source: src, options: o, region: nil)
let d2 = ProcessedFiles.destination(source: src, options: o, region: nil)
var rev = EditOptions(); rev.reversed = true
let d3 = ProcessedFiles.destination(source: src, options: rev, region: 0.5...1.0)
check(d1 == d2 && d1 != d3, "destination stable and distinct")
check(d3.lastPathComponent == "src (reversed, 0.50–1.00 s).wav", "readable name: \(d3.lastPathComponent)")

// player overrides
let sound = Sound(id: 7, path: src.path, fileName: "src.wav", format: "wav", duration: 2, addedAt: Date(), library: "x", folders: "", starred: false)
let player = AudioPlayer()
player.play(sound)
check(player.isPlaying(sound), "plays original")
player.setOverride(URL(fileURLWithPath: "\(base)/cut.wav"), for: 7)
check(player.currentID == nil, "changing the override stops that sound")
player.play(sound)
check(player.isPlaying(sound), "plays the processed copy")
RunLoop.main.run(until: Date().addingTimeInterval(0.2))
check(player.currentTime < 0.6, "processed copy is only 0.5 s long, position \(player.currentTime)")
player.stop()
