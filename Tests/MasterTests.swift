import AVFoundation
import Foundation

// The master output (gain, mute, limiter, plug-in slot, meter), listening at matched loudness, and export.

/// Mean of the last part of each channel, where the graph has settled.
private func settled(_ channels: [[Float]]) -> [Float] {
    channels.map { mean($0.suffix(1_000)[...]) }
}

/// Master gain and mute act on the running graph; the limiter keeps what leaves under full scale and its
/// light sees it; an effect put in the plug-in slot is heard, and an emptied slot passes the sound through again.
private func testMasterChain(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("master")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("level.wav")
    try writeConstantWAV(url, values: [0.4, 0.4], frames: 441_000)

    let engine = offlineEngine()
    try engine.load(url: url)
    try engine.play(from: 0)
    var out = settled(try await render(engine, frames: 4_096))
    check(abs(out[0] - 0.4) < 0.005, "unity: \(out)")

    engine.masterGainDB = -6.0206
    out = settled(try await render(engine, frames: 4_096))
    check(abs(out[0] - 0.2) < 0.005 && abs(out[1] - 0.2) < 0.005, "−6 dB halves the level: \(out)")

    engine.isMuted = true
    out = settled(try await render(engine, frames: 4_096))
    check(abs(out[0]) < 1e-6, "muted: \(out)")
    engine.isMuted = false
    engine.masterGainDB = 0

    let eq = AVAudioUnitEQ(numberOfBands: 1)
    eq.bands[0].bypass = true
    eq.globalGain = -6.0206
    try engine.play(from: 1)
    try engine.setPlugin(eq)
    check(engine.isPlaying, "playing carries on when a plug-in is put in")
    out = settled(try await render(engine, frames: 8_192))
    check(abs(out[0] - 0.2) < 0.01, "the plug-in is heard: \(out)")
    check(engine.plugin === eq, "the slot holds it")
    try engine.setPlugin(nil)
    try engine.play(from: 1)
    out = settled(try await render(engine, frames: 8_192))
    check(abs(out[0] - 0.4) < 0.005, "an empty slot passes the sound through: \(out)")
    check(engine.plugin == nil, "empty slot")

    engine.masterGainDB = 12   // 0.4 × 4 = 1.6: over full scale
    engine.isLimiterOn = true
    try engine.play(from: 2)
    let limited = try await render(engine, frames: 44_100)
    let loudest = limited.map { $0.suffix(20_000).map(abs).max() ?? 0 }.max() ?? 0
    check(loudest <= 1.0 && loudest > 0.8, "the limiter holds it under full scale: \(loudest)")
    engine.isLimiterOn = false
    try engine.play(from: 3)
    let unlimited = try await render(engine, frames: 8_192)
    check((unlimited[0].suffix(1_000).max() ?? 0) > 1.5, "without the limiter it goes over")
    // read at the moment the audio came in: it falls back in real time, and a busy Mac takes a while to get here
    let reduction = engine.limiterMeter.reduction(at: engine.limiterMeter.lastUpdate)
    check(reduction > 3, "the limiter's light sees how far over it goes: \(reduction) dB")
    engine.stop()
}

/// The meter reads peaks and BS.1770 loudness from what is fed to it, in chunks as a tap delivers them.
private func testLiveMeter(_ ctx: Context) async throws {
    let meter = LiveMeter(sampleRate: 48_000, channels: 2)
    equal(meter.reading().momentary == nil, true, "nothing yet")
    let amplitude = Float(pow(10, -23.0 / 20))
    var phase = 0
    func feed(seconds: Double, amplitude: Float) {
        let total = Int(seconds * 48_000)
        var done = 0
        while done < total {
            let count = min(1_024, total - done)
            let samples = (0..<count).map { amplitude * Float(sin(2 * Double.pi * 1_000 * Double(phase + $0) / 48_000)) }
            meter.process([samples, samples], sampleRate: 48_000)
            phase += count
            done += count
        }
    }
    feed(seconds: 0.5, amplitude: amplitude)
    var reading = meter.reading()
    check(abs((reading.momentary ?? 0) + 23) < 0.2, "momentary: \(reading.momentary ?? .nan)")
    check(reading.shortTerm == nil, "short-term needs 3 s")
    check(abs(reading.peaks[0] + 23) < 0.1, "peak: \(reading.peaks[0])")
    feed(seconds: 3, amplitude: amplitude)
    reading = meter.reading()
    check(abs((reading.shortTerm ?? 0) + 23) < 0.2, "short-term: \(reading.shortTerm ?? .nan)")
    check(!reading.clipped, "no clip")

    feed(seconds: 0.5, amplitude: 1)
    check(meter.reading().clipped, "full scale shows a clip")
    feed(seconds: 1, amplitude: 0)
    reading = meter.reading()
    check(reading.peaks[0] < -15, "the peak falls back at 20 dB/s: \(reading.peaks[0])")
    check(reading.holds[0] > -1, "the hold stays up for a while: \(reading.holds[0])")
    feed(seconds: 3.5, amplitude: 0)
    check(meter.reading().shortTerm == nil, "silence has no loudness")
    meter.process([[0.5], [0.5, 0.5]].map { $0 }, sampleRate: 44_100)   // another format: starts over without trouble
    equal(meter.reading().peaks.count, 2, "still two channels")
}

/// Match Loudness: the gain reaches the target and keeps true peaks under -1 dBTP; the player applies it.
private func testMatchLoudness(_ ctx: Context) async throws {
    equal(AudioPlayer.loudnessGain(integrated: -30, truePeak: -12, target: -20), 10, "up to the target")
    equal(AudioPlayer.loudnessGain(integrated: -30, truePeak: -5, target: -20), 4, "held back by the true peak")
    equal(AudioPlayer.loudnessGain(integrated: nil, truePeak: -200, target: -20), 0, "silence is left alone")
    equal(AudioPlayer.loudnessGain(integrated: -80, truePeak: -60, target: -20), 24, "within what the output stage can apply")

    let dir = try makeTempDirectory("match")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("quiet.wav")
    try writeConstantWAV(url, values: [0.1, 0.1], frames: 88_200)
    let defaults = UserDefaults.standard
    let saved = [Prefs.matchLoudness, Prefs.matchLoudnessLevel, Prefs.normalizeListening].map { ($0, defaults.object(forKey: $0)) }
    defer { for (key, value) in saved { defaults.set(value, forKey: key) } }

    let engine = offlineEngine()
    let player = AudioPlayer(engine: engine)
    player.isLooping = false
    player.loudnessTarget = -20
    player.matchesLoudness = true
    check(!player.normalizes, "Match turns Normalize off")
    var known = sound(id: 1, url: url)
    known.analysis = SoundLevels(loudness: -26, loudnessRange: 0, samplePeak: -20, truePeak: -20, rms: -20, centroid: 0, layout: "")
    player.play(known)
    equal(player.listeningGain ?? -99, 6, "gain from the stored analysis")
    let out = settled(try await render(engine, frames: 4_096))
    check(abs(out[0] - 0.1995) < 0.003, "played 6 dB louder: \(out)")
    player.normalizes = true
    check(!player.matchesLoudness, "Normalize turns Match off")
    player.stop()

    // A sound that was never analysed is measured when it is played.
    player.matchesLoudness = true
    let tone = dir.appendingPathComponent("tone.wav")
    try writeSine(tone, segments: [(1, -30)])
    player.play(sound(id: 2, url: tone))
    check(player.listeningGain == nil, "measuring")
    for _ in 0..<100 where player.listeningGain == nil { try await Task.sleep(for: .milliseconds(20)) }
    check(abs((player.listeningGain ?? 0) - 10) < 0.3, "measured and applied: \(player.listeningGain ?? .nan)")
    player.stop()
}

/// Export copies originals untouched, or renders new files at the matched loudness; nothing is overwritten.
private func testExport(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("export")
    defer { try? FileManager.default.removeItem(at: dir) }
    let a = dir.appendingPathComponent("src/one/hit.wav")
    let b = dir.appendingPathComponent("src/two/hit.wav")
    try FileManager.default.createDirectory(at: a.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: b.deletingLastPathComponent(), withIntermediateDirectories: true)
    try writeSine(a, segments: [(2, -30)])
    try writeSine(b, segments: [(2, -12)])
    let items = [a, b].map { Exporter.Item(url: $0, loudness: nil, truePeak: nil, samplePeak: nil) }

    let copies = dir.appendingPathComponent("copies")
    try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
    var summary = await Exporter.export(items, to: copies, mode: .originals, targetLoudness: -20, mono: false)
    equal(summary.written, 2, "copied")
    equal(try FileManager.default.contentsOfDirectory(atPath: copies.path).sorted(), ["hit 2.wav", "hit.wav"], "same names do not overwrite")
    check(try Data(contentsOf: copies.appendingPathComponent("hit.wav")) == Data(contentsOf: a), "a copy is byte for byte")

    let rendered = dir.appendingPathComponent("rendered")
    try FileManager.default.createDirectory(at: rendered, withIntermediateDirectories: true)
    summary = await Exporter.export(items, to: rendered, mode: .matchLoudness, targetLoudness: -20, mono: false)
    equal(summary.written, 2, "rendered")
    let quiet = LoudnessAnalyzer.measure(url: rendered.appendingPathComponent("hit.wav"))
    let loud = LoudnessAnalyzer.measure(url: rendered.appendingPathComponent("hit 2.wav"))
    check(abs((quiet?.integrated ?? 0) + 20) < 0.2, "the quiet one brought up to -20: \(quiet?.integrated ?? .nan)")
    check(abs((loud?.integrated ?? 0) + 20) < 0.2, "the loud one brought down to -20: \(loud?.integrated ?? .nan)")
    check(try Data(contentsOf: a) == Data(contentsOf: copies.appendingPathComponent("hit.wav")), "the original is unchanged")

    // Held back so the true peak stays under -1 dBTP.
    let peaky = Exporter.Item(url: b, loudness: -12, truePeak: -2, samplePeak: -2)
    equal(Exporter.gainDecibels(for: peaky, mode: .matchLoudness, target: 0), 1, "true-peak ceiling")
    equal(Exporter.gainDecibels(for: peaky, mode: .normalize, target: 0), 1, "normalize to -1 dBFS")

    let mono = dir.appendingPathComponent("mono")
    try FileManager.default.createDirectory(at: mono, withIntermediateDirectories: true)
    summary = await Exporter.export([items[0]], to: mono, mode: .normalize, targetLoudness: -20, mono: true)
    let file = try AVAudioFile(forReading: mono.appendingPathComponent("hit.wav"))
    equal(file.fileFormat.channelCount, 1, "mixed to mono")
    equal(file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int ?? 0, 24, "24-bit")
    let measured = LoudnessAnalyzer.measure(url: mono.appendingPathComponent("hit.wav"))
    check(abs((measured?.samplePeak ?? 0) + 1) < 0.1, "peak at -1 dBFS: \(measured?.samplePeak ?? .nan)")

    let broken = dir.appendingPathComponent("broken.wav")
    try Data("x".utf8).write(to: broken)
    summary = await Exporter.export([Exporter.Item(url: broken, loudness: nil, truePeak: nil, samplePeak: nil)],
                                    to: rendered, mode: .matchLoudness, targetLoudness: -20, mono: false)
    equal(summary.failed, ["broken.wav"], "a failure is reported, not hidden")
    check(!FileManager.default.fileExists(atPath: rendered.appendingPathComponent("broken.wav").path), "no half-written file")
}

/// The fader has most of its travel near 0 dB and lands on half-dB steps.
private func testFaderLaw(_ ctx: Context) async throws {
    equal(FaderLaw.position(0), 0.8, "0 dB at 80 %")
    equal(FaderLaw.decibels(atFader: 0.8), 0, "and back")
    equal(FaderLaw.decibels(atFader: 1), 12, "top")
    equal(FaderLaw.decibels(atFader: 0), -60, "bottom")
    var last = -100.0
    var monotonic = true
    for step in 0...100 {
        let value = FaderLaw.decibels(atFader: Double(step) / 100)
        if value < last { monotonic = false }
        last = value
    }
    check(monotonic, "rises along the travel")
    check(abs(FaderLaw.decibels(atFader: FaderLaw.position(-6)) + 6) < 0.5, "round trip")
    equal(FaderLaw.gainText(-60), "−∞ dB", "bottom is silence")
    equal(FaderLaw.gainText(-3), "−3.0 dB", "a real minus sign")
}

/// Plug-ins sorted by kind: the category they declare first, their name otherwise.
private func testPluginCategories(_ ctx: Context) async throws {
    let cases: [(String, [String], PluginCategory)] = [
        ("AUNBandEQ", ["Equalizer"], .eq), ("Pro-Q 4", [], .eq), ("Neutron 5 Equalizer", [], .eq),
        ("MiniMeters - Loudness", [], .meter), ("Insight 2", [], .meter), ("RX 11 De-click", [], .restoration),
        ("ValhallaRoom", [], .reverb), ("Exoverb", [], .reverb), ("ValhallaFreqEcho", [], .delay),
        ("Ozone 11 Maximizer", [], .dynamics), ("AUDynamicsProcessor", ["Dynamics Processor"], .dynamics),
        ("dearVR PRO 2", [], .spatial), ("Movement", [], .modulation), ("Decapitator", [], .other),
        ("Saturn 2", [], .other), ("Dumpster Fire", [], .distortion), ("AUPitch", ["Pitch"], .pitch),
    ]
    for (name, tags, expected) in cases {
        equal(PluginCategory.of(name: name, tags: tags), expected, "\(name) is \(expected.title)")
    }
}

let masterTests: [TestCase] = [
    ("plug-in categories", testPluginCategories),
    ("master chain", testMasterChain),
    ("live meter", testLiveMeter),
    ("match loudness", testMatchLoudness),
    ("export", testExport),
    ("fader law", testFaderLaw),
]
