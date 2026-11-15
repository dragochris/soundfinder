import AVFoundation
import Foundation

nonisolated enum PlaybackError: LocalizedError {
    case unreadable
    case engine(String)

    var errorDescription: String? {
        switch self {
        case .unreadable: return String(localized: "The audio file could not be opened.")
        case .engine(let message): return String(localized: "Audio output failed: \(message)")
        }
    }
}

/// Plays one file through a small AVAudioEngine graph, streaming from disk, so long files cost
/// no memory:
///
///     player A → fader A ┬ input mixer → time/pitch → ┬ stereo mixer ┐
///     player B → fader B ┘                            └ mono mixer ──┴ sum mixer → EQ (gain) ─┐
///     ┌────────────────────────────────────────────────────────────────────────────────────────┘
///     └ plug-in slot → master gain → limiter → mute → main mixer → output
///
/// The mono switch and the gain (for normalising) act on the running graph, so they can be changed while
/// a sound plays. A region (the selection) can be played once or looped without a gap. The master section
/// (gain in dB, mute, an optional safety limiter, a meter on what leaves) follows the listening options; the
/// plug-in slot passes the sound through until an Audio Unit is put there.
///
/// While a SoundFinder Bridge plug-in is in the DAW, the same graph renders for it instead of the Mac's output
/// (`setBridge`, `BridgeOutput`): at the DAW's sample rate, paced by its clock, heard on its tracks.
///
/// No clicks: a play that starts inside the file fades in over a few milliseconds, one that ends inside it
/// fades out, and a loop crosses over from its end to its start. What was playing when something else
/// starts, or when it pauses or stops, fades out through its fader (a mixer smooths a volume change over
/// about 20 ms) while the new play uses the other player node, instead of being cut.
/// Used from the main thread only.
final class PlaybackEngine {
    struct FileInfo: Equatable {
        let sampleRate: Double
        let frames: Int
        let channels: Int
        var duration: Double { sampleRate > 0 ? Double(frames) / sampleRate : 0 }
    }

    /// Where a play started and what it will do at the end of the region, to turn the player node's
    /// frame count into a position in the file.
    private struct Plan {
        var firstStart: Int64
        var firstLength: Int64
        /// Where each later pass of a loop starts and how long it lasts (after the crossover, a few
        /// milliseconds in, when the loop crosses over).
        var loopStart: Int64
        var loopLength: Int64
        var loops: Bool
    }

    private let engine = AVAudioEngine()
    /// Two player nodes: a new play starts on the free one while the other fades out.
    private let players = [AVAudioPlayerNode(), AVAudioPlayerNode()]
    private var active = 0
    private var player: AVAudioPlayerNode { players[active] }
    /// One mixer per player node, for its fades.
    private let faders = [AVAudioMixerNode(), AVAudioMixerNode()]
    /// The formats the player nodes are connected with.
    private var connectedFormats: [AVAudioFormat?] = [nil, nil]
    private let inputMixer = AVAudioMixerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let stereoMixer = AVAudioMixerNode()
    private let monoMixer = AVAudioMixerNode()
    private let sumMixer = AVAudioMixerNode()
    private let gainUnit = AVAudioUnitEQ(numberOfBands: 1)
    /// The plug-in slot: a pass-through mixer while it is empty.
    private var slot: AVAudioNode = AVAudioMixerNode()
    private let masterGainUnit = AVAudioUnitEQ(numberOfBands: 1)
    private let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    private let muteMixer = AVAudioMixerNode()
    /// What leaves the master output.
    let meter = LiveMeter()
    /// What reaches the limiter, to show when it works.
    let limiterMeter = LimiterMeter()
    private var stereoFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!

    private var file: AVAudioFile?
    /// A second handle on the same file, to read the few milliseconds that are faded (the player node
    /// reads `file` on its own thread).
    private var reader: AVAudioFile?
    private(set) var info: FileInfo?
    private var plan: Plan?
    private var generation = 0
    private var isPaused = false
    private var lastPosition = 0.0
    private var configurationObserver: NSObjectProtocol?
    /// Set when the graph could not be built; every play then reports it.
    private var setupError: String?

    /// Called when a play that was not looping reached its end.
    var onFinish: (() -> Void)?

    /// - Parameter offlineFormat: render into memory instead of the speakers (for tests).
    init(offlineFormat: AVAudioFormat? = nil) {
        for node in players as [AVAudioNode] + faders + [inputMixer, timePitch, stereoMixer, monoMixer, sumMixer, gainUnit,
                                                  slot, masterGainUnit, limiter, muteMixer] {
            engine.attach(node)
        }
        gainUnit.bands[0].bypass = true
        masterGainUnit.bands[0].bypass = true
        limiter.bypass = true
        if let offlineFormat {
            try? engine.enableManualRenderingMode(.offline, format: offlineFormat, maximumFrameCount: 4_096)
        }
        let output = engine.outputNode.outputFormat(forBus: 0)
        let rate = output.sampleRate > 0 ? output.sampleRate : 48_000
        let stereo = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        stereoFormat = stereo
        do {
            try connect(inputMixer, to: timePitch, format: stereo)
            let points = [AVAudioConnectionPoint(node: stereoMixer, bus: 0), AVAudioConnectionPoint(node: monoMixer, bus: 0)]
            if #available(macOS 27, *) {
                try engine.connectNode(timePitch, to: points, fromBus: 0, format: stereo)
            } else {
                engine.connect(timePitch, to: points, fromBus: 0, format: stereo)
            }
            try connect(stereoMixer, to: sumMixer, fromBus: 0, toBus: 0, format: stereo)
            try connect(monoMixer, to: sumMixer, fromBus: 0, toBus: 1, format: mono)
            try connect(sumMixer, to: gainUnit, format: stereo)
            try connectMasterChain()
        } catch {
            setupError = error.localizedDescription
        }
        installMeterTap()
        installLimiterTap()
        monoMixer.outputVolume = 0
        updateTimePitch()   // speed 1: the time/pitch unit is bypassed (no latency, no tail)

        if !engine.isInManualRenderingMode, let uid = UserDefaults.standard.string(forKey: Prefs.outputDeviceUID) {
            try? setOutputDevice(uid: uid)
        }

        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            // The output device changed: whatever was playing is cut off; the next play restarts the engine.
            self?.handleConfigurationChange()
        }
    }

    deinit {
        bridge?.stop()
        muteRamp?.invalidate()
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        engine.stop()
    }

    // MARK: - Settings (live)

    /// Plays left and right mixed into one signal on both sides.
    var isMono = false {
        didSet {
            stereoMixer.outputVolume = isMono ? 0 : 1
            monoMixer.outputVolume = isMono ? 1 : 0
        }
    }

    /// Gain in decibels applied to everything (normalising).
    var gainDB: Float = 0 {
        didSet { applyGain() }
    }

    /// A mono file is centred by the first mixer at -3 dB (equal-power pan law); this puts it back,
    /// so a mono recording is as loud as the same material in stereo.
    private var sourceBoostDB: Float = 0 {
        didSet { applyGain() }
    }

    private func applyGain() {
        gainUnit.globalGain = min(max(gainDB + sourceBoostDB, -24), 24)
    }

    var rate: Float = 1 {
        didSet { updateTimePitch() }
    }

    /// With this off, speed changes pitch as well (like a tape or a sampler).
    var keepsPitch = true {
        didSet { updateTimePitch() }
    }

    /// Pitch shift while listening, in cents (the key shift), on top of the speed.
    var pitchShift: Float = 0 {
        didSet { updateTimePitch() }
    }

    private func updateTimePitch() {
        let clamped = min(max(rate, 0.25), 4)
        timePitch.rate = clamped
        timePitch.pitch = (keepsPitch ? 0 : 1200 * log2(clamped)) + pitchShift
        timePitch.bypass = clamped == 1 && keepsPitch && pitchShift == 0
    }

    // MARK: - Master

    /// Master gain in dB (-60 ... +12), after the listening options.
    var masterGainDB: Float = 0 {
        didSet { masterGainUnit.globalGain = min(max(masterGainDB, -96), 24) }
    }

    var isMuted = false {
        didSet { if isMuted != oldValue { rampMute(to: isMuted ? 0 : 1) } }
    }

    private var muteRamp: Timer?

    /// Mute and unmute glide over 60 ms (raised cosine, in small steps the mixer smooths further) instead of cutting.
    private func rampMute(to target: Float) {
        muteRamp?.invalidate()
        guard !rendersForTests else {
            muteMixer.outputVolume = target
            return
        }
        let start = muteMixer.outputVolume
        let began = Date()
        let length = 0.06
        let timer = Timer(timeInterval: 0.005, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                let progress = min(Date().timeIntervalSince(began) / length, 1)
                let shape = Float(0.5 - 0.5 * cos(Double.pi * progress))
                self.muteMixer.outputVolume = start + (target - start) * shape
                if progress >= 1 { timer.invalidate() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        muteRamp = timer
    }

    /// Apple's peak limiter keeps what leaves under full scale.
    var isLimiterOn = false {
        didSet { limiter.bypass = !isLimiterOn }
    }

    /// The plug-in in the slot, or nil while it is empty.
    var plugin: AVAudioUnit? { slot as? AVAudioUnit }

    /// Puts an effect in the plug-in slot, or empties it (nil). What is playing carries on from where it was.
    func setPlugin(_ unit: AVAudioUnit?) throws {
        let wasPlaying = isPlaying
        let position = self.position
        if wasPlaying { stopNow() }
        try graph {
            engine.detach(slot)
            let replacement: AVAudioNode = unit ?? AVAudioMixerNode()
            engine.attach(replacement)
            slot = replacement
            try connectMasterChain()
        }
        if wasPlaying, let last = lastRequest { try play(from: position, region: last.region, loop: last.loop) }
    }

    /// gain → plug-in slot → master gain → limiter → mute → main mixer.
    private func connectMasterChain() throws {
        let chain: [AVAudioNode] = [gainUnit, slot, masterGainUnit, limiter, muteMixer]
        try graph {
            for node in chain { engine.disconnectNodeOutput(node) }
            for (from, to) in zip(chain, chain.dropFirst()) {
                try connect(from, to: to, format: stereoFormat)
            }
            try connect(muteMixer, to: engine.mainMixerNode, format: stereoFormat)
        }
    }

    private func installMeterTap() {
        let mixer = engine.mainMixerNode
        mixer.removeTap(onBus: 0)
        let meter = self.meter
        // the older tap: it is there on macOS 26 too
        mixer.installTap(onBus: 0, bufferSize: 1_024, format: nil) { buffer, _ in
            meter.process(buffer)
        }
    }

    /// Peak of what reaches the limiter (after the master gain).
    private func installLimiterTap() {
        masterGainUnit.removeTap(onBus: 0)
        let meter = limiterMeter
        masterGainUnit.installTap(onBus: 0, bufferSize: 1_024, format: nil) { buffer, _ in
            meter.process(buffer)
        }
    }

    /// Sends the sound to another output (nil: the Mac's default output). Stops what is playing.
    func setOutputDevice(uid: String?) throws {
        guard !engine.isInManualRenderingMode else { return }
        let target = uid.flatMap { OutputDevices.device(uid: $0)?.id } ?? OutputDevices.defaultOutputID()
        guard var device = target else { return }
        if engine.isRunning { stopNow(); engine.stop() }
        let status: OSStatus
        if let unit = engine.outputNode.audioUnit {
            status = AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device,
                UInt32(MemoryLayout<AudioDeviceID>.size))
        } else {
            status = kAudioUnitErr_Uninitialized
        }
        guard status == noErr else { throw PlaybackError.engine("could not use that output (\(status))") }
        meter.reset()
    }

    // MARK: - File

    @discardableResult
    func load(url: URL) throws -> FileInfo {
        stop()
        guard let opened = try? AVAudioFile(forReading: url), opened.length > 0 else {
            file = nil
            reader = nil
            info = nil
            throw PlaybackError.unreadable
        }
        file = opened
        reader = try? AVAudioFile(forReading: url)
        sourceBoostDB = opened.processingFormat.channelCount == 1 ? 3.0103 : 0
        let loaded = FileInfo(
            sampleRate: opened.processingFormat.sampleRate, frames: Int(opened.length),
            channels: Int(opened.processingFormat.channelCount))
        info = loaded
        return loaded
    }

    func unload() {
        stop()
        file = nil
        reader = nil
        info = nil
    }

    // MARK: - Transport

    /// What the last play asked for, to start it again (after a plug-in change).
    private var lastRequest: (region: ClosedRange<Double>?, loop: Bool)?

    var isPlaying: Bool { player.isPlaying && !isPaused }

    /// Length of the fades and of a loop's crossover: 5 ms.
    private func fadeFrames(rate: Double) -> Int64 { max(Int64(rate * 0.005), 16) }

    /// Plays from `time`. With a `region` it stays inside it and stops at its end, or goes round and
    /// round when `loop` is on (a whole-file loop when there is no region). With `hostTime` it starts then
    /// (in time with a DAW) instead of at once; through the Bridge, on the DAW's `beat` when it is given.
    func play(from time: Double, region: ClosedRange<Double>? = nil, loop: Bool = false, at hostTime: UInt64? = nil,
              beat: Double? = nil) throws {
        guard let file, let info else { throw PlaybackError.unreadable }
        try startEngine()
        let wasAudible = isAudible
        retire()
        generation += 1
        let token = generation
        isPaused = false
        pendingPause?.cancel()
        try useFreePlayer(format: file.processingFormat)
        // Effects keep the tail of what played before; let it fade out with it, unless all was quiet.
        if !wasAudible { resetEffects() }
        lastRequest = (region, loop)

        let rate = info.sampleRate
        let total = Int64(info.frames)
        let regionStart = region.map { min(max(Int64(($0.lowerBound * rate).rounded()), 0), total - 1) } ?? 0
        let regionEnd = region.map { min(max(Int64(($0.upperBound * rate).rounded()), regionStart + 1), total) } ?? total
        var start = min(max(Int64((time * rate).rounded()), regionStart), regionEnd - 1)
        let fade = fadeFrames(rate: rate)
        // Too short to fade (a few tens of milliseconds): played as it is.
        let fades = regionEnd - regionStart >= 4 * fade
        if fades { start = min(start, regionEnd - 2 * fade) }

        let crosses = loop && fades
        let plan = Plan(
            firstStart: start, firstLength: regionEnd - start,
            loopStart: crosses ? regionStart + fade : regionStart,
            loopLength: crosses ? regionEnd - regionStart - fade : regionEnd - regionStart, loops: loop)
        self.plan = plan
        lastPosition = Double(start) / rate

        // The first stretch: faded in when it starts inside the file.
        var from = start
        if fades && start > 0, let buffer = read(start, fade, shape: .fadeIn) {
            player.scheduleBuffer(buffer, completionHandler: nil)
            from += fade
        }
        if loop {
            let end = crosses ? regionEnd - fade : regionEnd
            if end > from {
                player.scheduleSegment(file, startingFrame: from, frameCount: AVAudioFrameCount(end - from), at: nil, completionHandler: nil)
            }
            let seam = crosses ? crossover(tail: regionEnd - fade, head: regionStart, length: fade) : nil
            if let seam { player.scheduleBuffer(seam, completionHandler: nil) }
            scheduleLoop(plan, seam: seam, token: token)
            scheduleLoop(plan, seam: seam, token: token)
        } else {
            // The last stretch: faded out when it ends inside the file.
            let fadesOut = fades && regionEnd < total
            let end = fadesOut ? regionEnd - fade : regionEnd
            let finished: AVAudioPlayerNodeCompletionHandler = { [weak self] _ in
                DispatchQueue.main.async { self?.playFinished(token: token) }
            }
            if fadesOut, let tail = read(end, fade, shape: .fadeOut) {
                if end > from {
                    player.scheduleSegment(file, startingFrame: from, frameCount: AVAudioFrameCount(end - from), at: nil, completionHandler: nil)
                }
                player.scheduleBuffer(tail, at: nil, completionCallbackType: .dataPlayedBack, completionHandler: finished)
            } else {
                player.scheduleSegment(
                    file, startingFrame: from, frameCount: AVAudioFrameCount(regionEnd - from), at: nil,
                    completionCallbackType: .dataPlayedBack, completionHandler: finished)
            }
        }
        if let hostTime, let bridge {
            // the DAW's moment, on the engine's timeline (too close to make: at once)
            if let sample = beat.flatMap({ bridge.sampleTime(forBeat: $0) }) ?? bridge.sampleTime(forHostTime: hostTime) {
                player.play(at: AVAudioTime(sampleTime: sample, atRate: bridge.sampleRate))
                return
            }
        } else if let hostTime {
            player.play(at: AVAudioTime(hostTime: hostTime))
            return
        }
        do { try startNode(player) } catch { throw PlaybackError.engine(error.localizedDescription) }
    }

    /// Queues one more pass of the loop whenever the previous one has been handed to the output,
    /// so two are always waiting and the repeat has no gap. With a crossover, a pass starts just after the
    /// crossover's head and ends with the next crossover.
    private func scheduleLoop(_ plan: Plan, seam: AVAudioPCMBuffer?, token: Int) {
        guard let file else { return }
        let node = player
        let next: AVAudioPlayerNodeCompletionHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == token, self.plan?.loops == true else { return }
                self.scheduleLoop(plan, seam: seam, token: token)
            }
        }
        let body = plan.loopLength - Int64(seam?.frameLength ?? 0)
        if let seam {
            if body > 0 {
                node.scheduleSegment(file, startingFrame: plan.loopStart, frameCount: AVAudioFrameCount(body), at: nil, completionHandler: nil)
            }
            node.scheduleBuffer(seam, at: nil, completionCallbackType: .dataConsumed, completionHandler: next)
        } else {
            node.scheduleSegment(
                file, startingFrame: plan.loopStart, frameCount: AVAudioFrameCount(plan.loopLength), at: nil,
                completionCallbackType: .dataConsumed, completionHandler: next)
        }
    }

    private enum FadeShape { case fadeIn, fadeOut }

    /// `length` frames from `start`, faded in or out (a raised-cosine curve).
    private func read(_ start: Int64, _ length: Int64, shape: FadeShape) -> AVAudioPCMBuffer? {
        guard let buffer = readFrames(start, length) else { return nil }
        let frames = Int(buffer.frameLength)
        for channel in 0..<Int(buffer.format.channelCount) {
            let samples = buffer.floatChannelData![channel]
            for index in 0..<frames {
                let gain = Self.fadeGain(index, of: frames)
                samples[index] *= shape == .fadeIn ? gain : 1 - gain
            }
        }
        return buffer
    }

    /// The end of a loop fading out over its start fading in, so the repeat has no click.
    private func crossover(tail: Int64, head: Int64, length: Int64) -> AVAudioPCMBuffer? {
        guard let out = readFrames(tail, length), let into = readFrames(head, length),
              out.frameLength == into.frameLength else { return nil }
        let frames = Int(out.frameLength)
        for channel in 0..<Int(out.format.channelCount) {
            let a = out.floatChannelData![channel], b = into.floatChannelData![channel]
            for index in 0..<frames {
                let gain = Self.fadeGain(index, of: frames)
                a[index] = a[index] * (1 - gain) + b[index] * gain
            }
        }
        return out
    }

    /// 0 → 1 across `count` samples.
    private static func fadeGain(_ index: Int, of count: Int) -> Float {
        Float(0.5 - 0.5 * cos(Double.pi * (Double(index) + 0.5) / Double(count)))
    }

    private func readFrames(_ start: Int64, _ length: Int64) -> AVAudioPCMBuffer? {
        guard let reader, length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: AVAudioFrameCount(length)) else { return nil }
        reader.framePosition = start
        guard (try? reader.read(into: buffer, frameCount: AVAudioFrameCount(length))) != nil,
              buffer.frameLength == AVAudioFrameCount(length) else { return nil }
        return buffer
    }

    private func playFinished(token: Int) {
        guard generation == token else { return }
        bridge?.rest()
        player.stop()
        plan = nil
        isPaused = false
        lastPosition = 0
        onFinish?()
    }

    /// Pause fades out first; the player node stops once it is quiet.
    private var pendingPause: DispatchWorkItem?

    func pause() {
        guard isPlaying else { return }
        lastPosition = position
        isPaused = true
        bridge?.rest()
        let node = player
        faders[active].outputVolume = 0
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isPaused, self.player === node else { return }
            node.pause()
        }
        pendingPause = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeTime, execute: work)
    }

    /// Continues after `pause()`, fading back in. False when there is nothing paused to continue.
    @discardableResult
    func resume() throws -> Bool {
        guard isPaused, plan != nil else { return false }
        try startEngine()
        pendingPause?.cancel()
        isPaused = false
        if !player.isPlaying {
            do { try startNode(player) } catch { throw PlaybackError.engine(error.localizedDescription) }
        }
        faders[active].outputVolume = 1   // smoothed: fades back in
        return true
    }

    var canResume: Bool { isPaused && plan != nil }

    func stop() {
        generation += 1
        pendingPause?.cancel()
        bridge?.rest()
        retire()
        plan = nil
        isPaused = false
        lastPosition = 0
    }

    /// Stops at once, without the fade (the graph is about to change).
    private func stopNow() {
        generation += 1
        pendingPause?.cancel()
        bridge?.rest()
        for node in players { node.stop() }
        resetEffects()
        plan = nil
        isPaused = false
        lastPosition = 0
    }

    /// How long a fade-out is given before its node stops: the mixer's smoothing takes about 20 ms.
    private static let fadeTime = 0.06

    /// Something can be heard from the player nodes (playing, or still fading out).
    private var isAudible: Bool { players.contains { $0.isPlaying } }

    /// Fades the active node out and stops it once it is quiet; the next play uses the other node.
    private func retire() {
        let node = player
        guard node.isPlaying else {
            node.stop()
            return
        }
        faders[active].outputVolume = 0
        if rendersForTests {
            node.stop()   // offline (tests) there is no time passing to wait for
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeTime) { [weak self] in
                guard let self, self.player !== node || !self.isPlayingOrPaused else { return }
                node.stop()
            }
        }
        active = 1 - active
    }

    private var isPlayingOrPaused: Bool { plan != nil }

    /// Makes the active node ready for a file of `format`: stopped, connected with that format, and its fader
    /// at full volume at once (a reset skips the mixer's smoothing, so the start of the file is not softened).
    private func useFreePlayer(format: AVAudioFormat) throws {
        let node = player, fader = faders[active]
        node.stop()
        try graph {
            node.reset()
            if connectedFormats[active] != format {
                engine.disconnectNodeOutput(node)
                engine.disconnectNodeOutput(fader)
                do {
                    try connect(node, to: fader, format: format)
                    try connect(fader, to: inputMixer, fromBus: 0, toBus: active, format: format)
                } catch {
                    throw PlaybackError.engine(error.localizedDescription)
                }
                connectedFormats[active] = format
            }
            fader.outputVolume = 1
            fader.reset()
        }
    }

    /// Flushes what the mixers and effects still hold, so the next sound does not start with the tail of
    /// the previous one.
    private func resetEffects() {
        graph {
            for node in [inputMixer, timePitch, stereoMixer, monoMixer, sumMixer, gainUnit, slot, masterGainUnit, limiter, muteMixer] {
                node.reset()
            }
        }
    }

    /// Seconds into the file. While paused or stopped, where it paused or last played from.
    var position: Double {
        guard let plan, let info, info.sampleRate > 0, !isPaused else { return lastPosition }
        guard player.isPlaying, let renderTime = player.lastRenderTime, renderTime.isSampleTimeValid || renderTime.isHostTimeValid,
              let playerTime = player.playerTime(forNodeTime: renderTime), playerTime.sampleTime >= 0 else {
            return lastPosition
        }
        let elapsed = Int64(playerTime.sampleTime)
        let frame: Int64
        if elapsed < plan.firstLength {
            frame = plan.firstStart + elapsed
        } else if plan.loops {
            frame = plan.loopStart + (elapsed - plan.firstLength) % max(plan.loopLength, 1)
        } else {
            frame = plan.firstStart + plan.firstLength
        }
        lastPosition = Double(frame) / info.sampleRate
        return lastPosition
    }

    /// True once a play that does not loop has delivered everything up to the end of its region.
    /// Cheap enough to poll every frame; calls `onFinish` once when it becomes true. This does not
    /// rely on the player node's completion callbacks, which only come with a real output device.
    @discardableResult
    func finishIfPlayedOut() -> Bool {
        guard let plan, !plan.loops, isPlaying, let info, info.sampleRate > 0 else { return false }
        guard let renderTime = player.lastRenderTime, renderTime.isSampleTimeValid || renderTime.isHostTimeValid,
              let playerTime = player.playerTime(forNodeTime: renderTime),
              playerTime.sampleTime >= plan.firstLength else { return false }
        playFinished(token: generation)
        return true
    }

    // MARK: - Engine

    /// Plays to an output device (false for the offline engine of the tests, and while playing through the Bridge).
    var isLive: Bool { !engine.isInManualRenderingMode }

    /// The offline engine of the tests: no time passes between renders.
    private var rendersForTests: Bool { engine.isInManualRenderingMode && bridge == nil }

    // MARK: - SoundFinder Bridge

    /// Set while the sound goes to the Bridge plug-ins in the DAW.
    private(set) var bridge: BridgeOutput?

    /// Sends the sound to the Bridge plug-ins through `shared`, at the DAW's `sampleRate`, or back to the Mac's
    /// output (nil). Stops what is playing; the file stays loaded.
    func setBridge(_ shared: UnsafeMutablePointer<sf_bridge_shared>?, sampleRate: Double = 0) throws {
        guard !rendersForTests else { return }
        stopNow()
        bridge?.stop()
        bridge = nil
        cancelIdleStop()
        engine.stop()
        if engine.isInManualRenderingMode { engine.disableManualRenderingMode() }
        defer {
            installMeterTap()
            installLimiterTap()
            meter.reset()
        }
        guard let shared, sampleRate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            if let uid = UserDefaults.standard.string(forKey: Prefs.outputDeviceUID) { try? setOutputDevice(uid: uid) }
            return
        }
        do {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
            engine.prepare()
            try engine.start()
        } catch {
            if engine.isInManualRenderingMode { engine.disableManualRenderingMode() }
            throw PlaybackError.engine(error.localizedDescription)
        }
        let output = BridgeOutput(shared: shared, engine: engine, sampleRate: sampleRate)
        bridge = output
        output.start()
    }

    /// Changes to the graph wait while the Bridge renders (with a device, the engine sees to that itself).
    private func graph<T>(_ body: () throws -> T) rethrows -> T {
        guard let bridge else { return try body() }
        return try bridge.paused(body)
    }

    // MARK: - macOS 26 and 27

    /// macOS 27 connects and starts nodes with calls that throw instead of raising an exception; macOS 26 has only
    /// the older ones.
    private func connect(_ source: AVAudioNode, to destination: AVAudioNode, fromBus: Int = 0, toBus: Int = 0,
                         format: AVAudioFormat?) throws {
        if #available(macOS 27, *) {
            try engine.connectNode(source, to: destination, fromBus: fromBus, toBus: toBus, format: format)
        } else {
            engine.connect(source, to: destination, fromBus: fromBus, toBus: toBus, format: format)
        }
    }

    private func startNode(_ node: AVAudioPlayerNode) throws {
        if #available(macOS 27, *) {
            try node.playAudio()
        } else {
            node.play()
        }
    }

    private var idleStop: DispatchWorkItem?

    /// Nothing heard for a while: the engine pauses, which stops the audio hardware and the meters (no work and
    /// no wake-ups while SoundFinder sits idle). Its nodes keep their state, and the next play or resume starts
    /// it again.
    func scheduleIdleStop(after seconds: Double = 15) {
        idleStop?.cancel()
        guard isLive else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.engine.isRunning, !self.isAudible else { return }
            self.engine.pause()
        }
        idleStop = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func cancelIdleStop() {
        idleStop?.cancel()
        idleStop = nil
    }

    private func startEngine() throws {
        cancelIdleStop()
        if let setupError { throw PlaybackError.engine(setupError) }
        bridge?.wake()
        guard !engine.isRunning else { return }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            throw PlaybackError.engine(error.localizedDescription)
        }
    }

    private func handleConfigurationChange() {
        installMeterTap()
        installLimiterTap()
        let wasPlaying = isPlaying
        if wasPlaying {
            let position = self.position
            for node in players { node.stop() }
            plan = nil
            isPaused = false
            lastPosition = position
            onFinish?()
        }
    }

    // MARK: - Offline rendering (tests)

    /// Pulls `frames` frames out of an engine created with an `offlineFormat`: one array per channel.
    func renderOffline(frames: Int) throws -> [[Float]] {
        guard rendersForTests else { throw PlaybackError.engine("not an offline engine") }
        let format = engine.manualRenderingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096) else { throw PlaybackError.unreadable }
        var channels = [[Float]](repeating: [], count: Int(format.channelCount))
        var remaining = frames
        while remaining > 0 {
            let status = try engine.renderOffline(AVAudioFrameCount(min(remaining, 4_096)), to: buffer)
            guard status == .success || status == .insufficientDataFromInputNode else { break }
            let produced = Int(buffer.frameLength)
            for channel in 0..<channels.count {
                channels[channel].append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![channel], count: produced))
            }
            remaining -= max(produced, 1)
        }
        return channels
    }
}
