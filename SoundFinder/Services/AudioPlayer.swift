import AVFoundation
import Observation

/// Plays one sound at a time through `PlaybackEngine`. Starting another sound stops the current one.
///
/// Besides play and pause it keeps the section the user selected (played once or looped), the
/// listening options (mono, normalise: a gain computed from the file's peak, so every sound plays at the
/// same peak level, and speed) and the master output with its plug-in slot. Nothing here changes the
/// audio files.
@Observable
final class AudioPlayer {
    private(set) var currentID: Int64?
    private(set) var isPlaying = false {
        // the audio hardware is let go a while after the sound stops, and taken back on the next play
        didSet { if isPlaying { engine.cancelIdleStop() } else if oldValue { engine.scheduleIdleStop() } }
    }
    private(set) var errorMessage: String?
    /// A stereo fold-down of a surround file is being made before it can play.
    private(set) var isPreparing = false
    /// Length in seconds of the loaded sound.
    private(set) var duration = 0.0
    /// The section selected on the waveform (seconds). Playing and looping stay inside it.
    private(set) var selection: ClosedRange<Double>?
    /// Highest sample of the loaded sound, once the waveform has been read (used to normalise).
    private(set) var peak: Float?

    /// Listen to left and right mixed together.
    var isMono = false {
        didSet {
            engine.isMono = isMono
            defaults.set(isMono, forKey: Prefs.monoListening)
        }
    }

    /// Play every sound at the same peak level (-1 dBFS).
    var normalizes = false {
        didSet {
            if normalizes { matchesLoudness = false }
            applyGain()
            defaults.set(normalizes, forKey: Prefs.normalizeListening)
        }
    }

    /// Play every sound at the same loudness (`loudnessTarget` LUFS), with true peaks kept under -1 dBTP.
    /// Sounds not analysed yet are measured when they are loaded.
    var matchesLoudness = false {
        didSet {
            if matchesLoudness {
                normalizes = false
                if let sound = loadedSound { measureLoudnessIfNeeded(sound) }
            }
            applyGain()
            defaults.set(matchesLoudness, forKey: Prefs.matchLoudness)
        }
    }

    /// LUFS every sound is brought to while `matchesLoudness` is on.
    var loudnessTarget: Double = -20 {
        didSet {
            applyGain()
            defaults.set(loudnessTarget, forKey: Prefs.matchLoudnessLevel)
        }
    }

    // MARK: Master output

    /// dB after everything else (-60 ... +12).
    var masterGainDB: Double = 0 {
        didSet {
            engine.masterGainDB = Float(masterGainDB)
            defaults.set(masterGainDB, forKey: Prefs.masterGain)
        }
    }

    var isMuted = false {
        didSet {
            engine.isMuted = isMuted
            defaults.set(isMuted, forKey: Prefs.masterMuted)
        }
    }

    /// Safety limiter on the master output.
    var isLimiterOn = false {
        didSet {
            engine.isLimiterOn = isLimiterOn
            defaults.set(isLimiterOn, forKey: Prefs.masterLimiter)
        }
    }

    /// Nil: the Mac's default output.
    private(set) var outputDeviceUID: String?

    func setOutputDevice(_ uid: String?) {
        do {
            if isPlaying { pause() }
            try engine.setOutputDevice(uid: uid)
            outputDeviceUID = uid
            defaults.set(uid, forKey: Prefs.outputDeviceUID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// A SoundFinder Bridge plug-in is in the DAW: the sound plays there, on its track, instead of through the Mac's
    /// output. Looked for at launch, when a plug-in announces itself, when a sound starts, and every second while it
    /// is so (no checking now and then while there is none).
    private(set) var isPlayingInDAW = false
    @ObservationIgnored private let bridgeWatch: BridgeWatch
    @ObservationIgnored private var bridgeTimer: Timer?
    /// Looks in a row the Bridge was not there.
    @ObservationIgnored private var bridgeMisses = 0
    @ObservationIgnored private var bridgeNotice: Int32 = NOTIFY_TOKEN_INVALID

    /// A plug-in announces itself when the DAW starts or stops it; the DAW's audio may follow a moment later, so it
    /// is looked for a few times.
    private func watchForBridge() {
        notify_register_dispatch(sf_bridge_notification(), &bridgeNotice, .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookForBridge(times: 10) }
        }
        followBridge(restart: false)   // a DAW already open
    }

    private func lookForBridge(times: Int) {
        followBridge()
        guard !isPlayingInDAW, times > 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.lookForBridge(times: times - 1) }
    }

    /// Goes to the Bridge when one has come, back to the Mac's output when it has gone for a few seconds. What was
    /// playing goes on from where it was when `restart` is on.
    func followBridge(restart: Bool = true) {
        guard engine.isLive || engine.bridge != nil else { return }
        let rate = bridgeWatch.sampleRate()
        if let rate {
            bridgeMisses = 0
            if engine.bridge?.sampleRate != rate { route(to: rate, restart: restart) }
        } else if engine.bridge != nil {
            bridgeMisses += 1
            if bridgeMisses >= 3 { route(to: nil, restart: restart) }
        }
    }

    private func route(to sampleRate: Double?, restart: Bool) {
        let wasPlaying = isPlaying, position = currentTime, sound = loadedSound
        engine.stop()
        isPlaying = false
        stopTimer()
        do {
            try engine.setBridge(sampleRate == nil ? nil : bridgeWatch.shared, sampleRate: sampleRate ?? 0)
        } catch {
            errorMessage = error.localizedDescription
            try? engine.setBridge(nil)
        }
        isPlayingInDAW = engine.bridge != nil
        bridgeMisses = 0
        bridgeTimer?.invalidate()
        bridgeTimer = nil
        if isPlayingInDAW {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.followBridge() }
            }
            timer.tolerance = 0.3
            RunLoop.main.add(timer, forMode: .common)
            bridgeTimer = timer
        }
        if restart, wasPlaying, let sound { start(sound, from: position, keepSelection: true) }
    }

    /// What leaves the master output, for the meter (read it at frame rate; it is not observed).
    var meter: LiveMeter { engine.meter }
    /// What reaches the limiter, for its light (read it at frame rate).
    var limiterMeter: LimiterMeter { engine.limiterMeter }

    /// The gain (dB) applied right now by Normalize or Match Loudness; nil while it is still being measured.
    private(set) var listeningGain: Double? = 0

    /// 0.25 ... 4; 1 is normal speed.
    var rate: Double = 1 {
        didSet {
            applyRate()
            defaults.set(rate, forKey: Prefs.playbackRate)
        }
    }

    /// Speed changes keep the pitch (on), or change it like a tape (off).
    var keepsPitch = true {
        didSet {
            applyRate()
            defaults.set(keepsPitch, forKey: Prefs.keepPitch)
        }
    }

    /// Listen in binaural (Apple's HRTF, for headphones): every sound is played from a binaural render of it, its
    /// channels as virtual speakers around the listener (`BinauralLayout`).
    var isBinaural = false {
        didSet {
            defaults.set(isBinaural, forKey: Prefs.binauralListening)
            if isBinaural != oldValue, let sound = loadedSound {
                let wasPlaying = isPlaying
                let position = currentTime
                engine.stop()
                isPlaying = false
                loadedURL = nil
                if wasPlaying { start(sound, from: position, keepSelection: true) }
            }
        }
    }

    /// Follow the DAW's tempo (`DAWSync`): a sound with a known tempo is stretched to the project's, keeping its
    /// pitch, and while the DAW plays it starts on the next bar.
    var syncsTempo = false {
        didSet {
            defaults.set(syncsTempo, forKey: Prefs.syncTempo)
            applyRate()
        }
    }

    /// The speed playing uses: the project's tempo over the sound's while following the DAW, else the chosen speed.
    var effectiveRate: Double {
        guard syncsTempo, let soundBPM = loadedSound?.music?.bpm, let project = DAWSync.shared.state()?.bpm else { return rate }
        return DAWSync.rate(soundBPM: soundBPM, projectBPM: project)
    }

    private func applyRate() {
        let target = effectiveRate
        let syncing = target != rate || (syncsTempo && loadedSound?.music?.bpm != nil)
        if abs(Double(engine.rate) - target) > 0.0005 { engine.rate = Float(target) }
        engine.keepsPitch = syncing ? true : keepsPitch
    }

    /// Mixdowns of the user's own, by sound (multichannel sounds are played through theirs).
    @ObservationIgnored var mixdowns: [Int64: Mixdown] = [:]
    /// Edits (trim, fades, gain, normalize), by sound: an edited sound plays its edited copy.
    @ObservationIgnored var edits: [Int64: EditRecipe] = [:]

    func setEdit(_ recipe: EditRecipe?, for soundID: Int64) {
        edits[soundID] = recipe
        if currentID == soundID {
            stop()
            loadedURL = nil
        }
    }

    /// Shifts the pitch while listening, in semitones (−12…12), without changing the speed or the file.
    var keyShift = 0 {
        didSet { engine.pitchShift = Float(keyShift * 100) }
    }

    /// Studio: the key of the project; each Music sound with a known key is heard moved into it (nil: as it is).
    var projectKey: String? = UserDefaults.standard.string(forKey: Prefs.projectKey).flatMap { $0.isEmpty ? nil : $0 } {
        didSet {
            UserDefaults.standard.set(projectKey ?? "", forKey: Prefs.projectKey)
            if projectKey == nil, followsProjectKey { keyShift = 0 }
        }
    }

    /// The project key applies (in the Studio room).
    var followsProjectKey = false {
        didSet { if !followsProjectKey && oldValue && projectKey != nil { keyShift = 0 } }
    }

    /// The shift the project key asks for this sound: into the key, or none when the sound's key is not known.
    private func applyProjectKey(to sound: Sound) {
        guard followsProjectKey, let projectKey else { return }
        let shift = sound.kind == .music ? sound.music?.key.flatMap { ProjectKey.shift(from: $0, to: projectKey) } : nil
        if keyShift != shift ?? 0 { keyShift = shift ?? 0 }
    }

    /// The binaural speaker layout for a file of `channels` channels (the user's, or the standard one).
    static func binauralLayout(channels: Int) -> BinauralLayout {
        UserDefaults.standard.string(forKey: Prefs.binauralLayout + String(channels))
            .flatMap { try? JSONDecoder().decode(BinauralLayout.self, from: Data($0.utf8)) }
            .flatMap { $0.azimuths.count == channels ? $0 : nil } ?? .standard(channels: channels)
    }

    static func setBinauralLayout(_ layout: BinauralLayout) {
        guard let json = try? String(data: JSONEncoder().encode(layout), encoding: .utf8) else { return }
        UserDefaults.standard.set(json, forKey: Prefs.binauralLayout + String(layout.azimuths.count))
    }

    var isLooping = false {
        didSet {
            defaults.set(isLooping, forKey: Prefs.loopPlayback)
            // The plan of a running play includes whether it loops: start it again from where it is.
            if isLooping != oldValue, isPlaying, let sound = loadedSound { start(sound, from: currentTime, keepSelection: true) }
        }
    }

    @ObservationIgnored private let engine: PlaybackEngine
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var loadedSound: Sound?
    @ObservationIgnored private var loadedURL: URL?
    /// Where the cursor sits while nothing plays.
    @ObservationIgnored private var parked = 0.0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var peaks: [Int64: Float] = [:]
    /// Loudness and true peak per sound: from the analysis, or measured by the player.
    @ObservationIgnored private var loudness: [Int64: (integrated: Double?, truePeak: Double)] = [:]
    @ObservationIgnored private var measuring: Set<Int64> = []
    /// Processed copies (reversed…) to play instead of the original file.
    @ObservationIgnored private var overrides: [Int64: URL] = [:]
    @ObservationIgnored private var requestToken = 0

    /// - Parameters:
    ///   - engine: tests pass one that renders into memory.
    ///   - bridge: tests pass a Bridge block of their own.
    init(engine: PlaybackEngine = PlaybackEngine(), bridge: BridgeWatch = BridgeWatch()) {
        self.engine = engine
        bridgeWatch = bridge
        isMono = defaults.bool(forKey: Prefs.monoListening)
        normalizes = defaults.bool(forKey: Prefs.normalizeListening)
        matchesLoudness = defaults.bool(forKey: Prefs.matchLoudness)
        loudnessTarget = Prefs.matchLoudnessTarget
        rate = defaults.object(forKey: Prefs.playbackRate) as? Double ?? 1
        keepsPitch = defaults.object(forKey: Prefs.keepPitch) as? Bool ?? true
        isLooping = defaults.bool(forKey: Prefs.loopPlayback)
        isBinaural = defaults.bool(forKey: Prefs.binauralListening)
        syncsTempo = defaults.bool(forKey: Prefs.syncTempo)
        masterGainDB = defaults.object(forKey: Prefs.masterGain) as? Double ?? 0
        isMuted = defaults.bool(forKey: Prefs.masterMuted)
        isLimiterOn = defaults.bool(forKey: Prefs.masterLimiter)
        outputDeviceUID = defaults.string(forKey: Prefs.outputDeviceUID)
        engine.isMono = isMono
        engine.rate = Float(rate)
        engine.keepsPitch = keepsPitch
        engine.onFinish = { [weak self] in self?.handleFinished() }
        if engine.isLive {
            restorePlugin()
            watchForBridge()
            // The plug-in's settings are kept when the app quits, as when its window closes.
            NotificationCenter.default.addObserver(
                forName: Notification.Name("NSApplicationWillTerminateNotification"), object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.savePluginState() }
            }
        }
    }

    // MARK: - Reading state

    /// True while this sound is the one loaded and actually playing.
    func isPlaying(_ sound: Sound) -> Bool { currentID == sound.id && isPlaying }

    /// Playhead in seconds: moving while it plays, parked where it paused or stopped. Not observed:
    /// read it from a frame-driven view.
    var currentTime: Double { isPlaying ? engine.position : parked }

    // MARK: - Transport

    /// Play/pause. A different sound replaces the current one and starts from the beginning.
    func toggle(_ sound: Sound) {
        guard currentID == sound.id, loadedSound != nil else {
            start(sound)
            return
        }
        if isPlaying {
            pause()
        } else if engine.canResume {
            resume()
        } else if let selection {
            start(sound, from: selection.lowerBound, keepSelection: true)
        } else {
            start(sound, from: parked >= duration - 0.001 ? 0 : parked, keepSelection: true)
        }
    }

    /// Always starts the sound from the beginning (used by Auto Play). A new sound drops the old selection.
    func play(_ sound: Sound) {
        start(sound)
    }

    /// Plays `sound` from `time` to the end. The selection is dropped.
    func seek(_ sound: Sound, to time: Double) {
        if currentID == sound.id { selection = nil }
        start(sound, from: time, keepSelection: currentID == sound.id)
    }

    /// A click on the waveform: while the sound plays it carries on from there; otherwise only the cursor
    /// moves (play starts it from there). The selection is dropped.
    func cue(_ sound: Sound, at time: Double) {
        if isPlaying(sound) {
            seek(sound, to: time)
            return
        }
        guard !sound.missing, (try? load(sound, keepSelection: false)) == true else { return }
        selection = nil
        engine.stop()
        parked = min(max(time, 0), duration)
    }

    /// Moves the playhead without changing whether it plays (scrubbing). A sound that is not
    /// loaded yet just gets its cursor parked.
    func scrub(_ sound: Sound, to time: Double) {
        guard currentID == sound.id else { return }
        if isPlaying {
            start(sound, from: time, keepSelection: true)
        } else {
            parked = min(max(time, 0), duration)
        }
    }

    /// Selects a section and plays it, once or looped when Loop is on.
    func playSelection(_ sound: Sound, _ range: ClosedRange<Double>) {
        if currentID != sound.id { selection = nil }
        selection = range
        start(sound, from: range.lowerBound, keepSelection: true)
    }

    /// Selects a section without playing it.
    func select(_ range: ClosedRange<Double>?) {
        selection = range
        if isPlaying, let sound = loadedSound { start(sound, from: currentTime, keepSelection: true) }
    }

    func clearSelection() {
        select(nil)
    }

    /// Back to the start of the selection, or of the sound (the "skip to start" button).
    func rewind() {
        guard let sound = loadedSound else { return }
        let target = selection?.lowerBound ?? 0
        if isPlaying {
            start(sound, from: target, keepSelection: true)
        } else {
            parked = target
        }
    }

    func pause() {
        guard isPlaying else { return }
        engine.pause()
        parked = engine.position
        isPlaying = false
        stopTimer()
    }

    private func resume() {
        do {
            if try engine.resume() {
                isPlaying = true
                startTimer()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stop() {
        engine.stop()
        parked = selection?.lowerBound ?? 0
        isPlaying = false
        stopTimer()
    }

    // MARK: - Settings

    /// Plays `url` instead of the sound's own file (a rendered copy with edits applied), or the
    /// original again when nil. A change stops that sound if it is the one playing.
    func setOverride(_ url: URL?, for soundID: Int64) {
        guard overrides[soundID] != url else { return }
        overrides[soundID] = url
        if currentID == soundID {
            stop()
            loadedURL = nil
        }
    }

    func clearOverrides() {
        overrides.removeAll()
    }

    /// The waveform of a sound has been read: its peak is known, which normalising needs.
    func setPeak(_ value: Float, for soundID: Int64) {
        peaks[soundID] = value
        if currentID == soundID {
            peak = value
            applyGain()
        }
    }

    /// The gain (dB) that brings `peak` to -1 dBFS, within what the output stage can apply.
    static func normalizationGain(peak: Float?) -> Float {
        guard let peak, peak > 1e-6 else { return 0 }
        return min(max(20 * log10(0.891 / peak), -24), 24)
    }

    /// The gain (dB) that brings a sound from `integrated` to `target` LUFS, held back so the true peak
    /// stays under -1 dBTP. Silence (nil) is left alone.
    static func loudnessGain(integrated: Double?, truePeak: Double, target: Double) -> Float {
        guard let integrated else { return 0 }
        var gain = target - integrated
        if truePeak > LoudnessMeter.silence { gain = min(gain, -1 - truePeak) }
        return Float(min(max(gain, -24), 24))
    }

    /// Music plays as it is: Normalize, Match and Binaural are for effects and are not offered for it.
    static func takesEffectOptions(_ sound: Sound?) -> Bool { sound?.kind != .music }

    private func applyGain() {
        if !Self.takesEffectOptions(loadedSound) {
            engine.gainDB = 0
            listeningGain = 0
        } else if matchesLoudness {
            if let id = currentID, let known = loudness[id] {
                let gain = Self.loudnessGain(integrated: known.integrated, truePeak: known.truePeak, target: loudnessTarget)
                engine.gainDB = gain
                listeningGain = Double(gain)
            } else {
                // not known yet: play at unity rather than guess, and say so
                engine.gainDB = 0
                listeningGain = currentID == nil ? 0 : nil
            }
        } else if normalizes {
            engine.gainDB = Self.normalizationGain(peak: peak)
            listeningGain = peak == nil ? nil : Double(engine.gainDB)
        } else {
            engine.gainDB = 0
            listeningGain = 0
        }
    }

    /// The analysis already knows; otherwise the file is measured in the background (once per sound).
    private func measureLoudnessIfNeeded(_ sound: Sound) {
        if loudness[sound.id] == nil, let levels = sound.analysis, let truePeak = levels.truePeak {
            loudness[sound.id] = (levels.loudness, truePeak)
        }
        guard matchesLoudness, loudness[sound.id] == nil, !measuring.contains(sound.id), !sound.missing else { return }
        measuring.insert(sound.id)
        let url = sound.url, id = sound.id
        Task {
            let result = await LoudnessAnalyzer.measureAsync(url: url)
            measuring.remove(id)
            guard let result else { return }
            loudness[id] = (result.integrated, result.truePeak)
            if currentID == id { applyGain() }
        }
    }

    // MARK: - Starting

    private func start(_ sound: Sound, from time: Double = 0, keepSelection: Bool = false) {
        errorMessage = nil
        // A missing sound has no file to open; the list already marks it, so this is not an error.
        guard !sound.missing else {
            engine.stop()
            isPlaying = false
            stopTimer()
            return
        }
        requestToken += 1
        isPreparing = false
        applyProjectKey(to: sound)
        followBridge(restart: false)
        do {
            guard try load(sound, keepSelection: keepSelection) else {
                prepareCopy(for: sound, from: time, keepSelection: keepSelection)
                return
            }
            let start = min(max(time, 0), max(duration - 0.001, 0))
            applyRate()
            // following a DAW that plays: in on its next bar
            let bar = syncsTempo && sound.music?.bpm != nil ? DAWSync.shared.nextBarMoment() : nil
            try engine.play(
                from: selection.map { max(start, $0.lowerBound) } ?? start, region: selection, loop: isLooping,
                at: bar?.hostTime, beat: bar?.beat)
            isPlaying = true
            startTimer()
        } catch {
            engine.stop()
            isPlaying = false
            stopTimer()
            errorMessage = error.localizedDescription
        }
    }

    /// Makes `sound` the loaded one (its file opened, its gain applied). False when it first needs a stereo
    /// fold-down that is not made yet.
    private func load(_ sound: Sound, keepSelection: Bool) throws -> Bool {
        var url = overrides[sound.id] ?? sound.url
        // Binaural, a mixdown of the user's own, or (more than two channels) the standard stereo fold-down: a
        // rendered copy, made once and cached.
        if overrides[sound.id] == nil, let copy = renderedCopy(for: sound) {
            guard FileManager.default.fileExists(atPath: copy.path) else { return false }
            url = copy
        }
        if currentID != sound.id || loadedURL != url {
            let info = try engine.load(url: url)
            duration = info.duration
            currentID = sound.id
            loadedURL = url
            peak = peaks[sound.id]
            parked = 0
            if !keepSelection { selection = nil }
            loadedSound = sound
            measureLoudnessIfNeeded(sound)
            applyGain()
        } else if !keepSelection {
            selection = nil
        }
        loadedSound = sound
        return true
    }

    /// What the sound is before listening options: its edited copy when it has an edit, else its file.
    func baseURL(for sound: Sound) -> URL {
        edits[sound.id].map { SpatialRenderer.editURL(source: sound.url, recipe: $0) } ?? sound.url
    }

    /// The rendered copy this sound plays from, nil when it plays its own file.
    private func renderedCopy(for sound: Sound) -> URL? {
        let channels = sound.channels ?? 0
        let base = baseURL(for: sound)
        if isBinaural, channels > 0, Self.takesEffectOptions(sound) {
            return SpatialRenderer.binauralURL(source: base, layout: Self.binauralLayout(channels: channels))
        }
        if let mixdown = mixdowns[sound.id], mixdown.channels.count == channels {
            return SpatialRenderer.mixdownURL(source: base, mixdown: mixdown)
        }
        if channels > 2 { return ProcessedFiles.downmixDestination(source: base) }
        return base == sound.url ? nil : base
    }

    /// Makes the rendered copy in the background, then plays from where it was asked to.
    private func prepareCopy(for sound: Sound, from time: Double, keepSelection: Bool) {
        let channels = sound.channels ?? 0
        let binaural = isBinaural && channels > 0 && Self.takesEffectOptions(sound)
        let layout = Self.binauralLayout(channels: channels)
        let mixdown = mixdowns[sound.id].flatMap { $0.channels.count == channels ? $0 : nil }
        isPreparing = true
        engine.stop()
        isPlaying = false
        stopTimer()
        let token = requestToken
        let recipe = edits[sound.id]
        let original = sound.url
        Task {
            do {
                let source = recipe == nil ? original : try await SpatialRenderer.renderEdit(source: original, recipe: recipe!)
                if binaural {
                    _ = try await SpatialRenderer.renderBinaural(source: source, layout: layout)
                } else if let mixdown {
                    _ = try await SpatialRenderer.renderMixdown(source: source, mixdown: mixdown)
                } else if channels > 2 {
                    try await AudioProcessor.downmix(source: source, to: ProcessedFiles.downmixDestination(source: source))
                }
            } catch {
                if token == requestToken {
                    isPreparing = false
                    errorMessage = error.localizedDescription
                }
                return
            }
            guard token == requestToken else { return }
            start(sound, from: time, keepSelection: keepSelection)
        }
    }

    private func handleFinished() {
        parked = selection?.lowerBound ?? 0
        isPlaying = false
        stopTimer()
    }

    // MARK: - Plug-in slot

    /// Name of the Audio Unit in the master's slot, nil while it is empty.
    private(set) var pluginName: String?
    /// The plug-in is loading (out of process, it can take a moment).
    private(set) var isLoadingPlugin = false

    /// The plug-in stays in the slot but the sound passes it by.
    var isPluginBypassed = false {
        didSet {
            engine.plugin?.auAudioUnit.shouldBypassEffect = isPluginBypassed
            defaults.set(isPluginBypassed, forKey: Prefs.pluginBypassed)
        }
    }

    /// The loaded plug-in, for its window.
    var pluginUnit: AUAudioUnit? { engine.plugin?.auAudioUnit }

    /// Effects installed on this Mac (Audio Units only), by maker and name. Looked up once per launch: asking
    /// the system takes tens of milliseconds.
    static func availablePlugins() -> [AVAudioUnitComponent] {
        if let installedPlugins { return installedPlugins }
        let found = lookUpPlugins()
        installedPlugins = found
        return found
    }

    @ObservationIgnored private static var installedPlugins: [AVAudioUnitComponent]?

    private static func lookUpPlugins() -> [AVAudioUnitComponent] {
        [kAudioUnitType_Effect, kAudioUnitType_MusicEffect].flatMap { type in
            AVAudioUnitComponentManager.shared().components(matching: AudioComponentDescription(
                componentType: type, componentSubType: 0, componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0))
        }
        .sorted { "\($0.manufacturerName) \($0.name)".localizedStandardCompare("\($1.manufacturerName) \($1.name)") == .orderedAscending }
    }

    /// Puts an effect in the slot (out of process, so a faulty plug-in cannot take SoundFinder down).
    func loadPlugin(_ description: AudioComponentDescription, name: String, state: [String: Any]? = nil) {
        Task { await addPlugin(description, name: name, state: state) }
    }

    /// Same, waiting for it: true when the effect is in the slot.
    @discardableResult
    func addPlugin(_ description: AudioComponentDescription, name: String, state: [String: Any]? = nil) async -> Bool {
        isLoadingPlugin = true
        defer { isLoadingPlugin = false }
        do {
            let unit = try await AVAudioUnit.instantiate(with: description, options: .loadOutOfProcess)
            if let state { unit.auAudioUnit.fullState = state }
            unit.auAudioUnit.shouldBypassEffect = isPluginBypassed
            try engine.setPlugin(unit)
            pluginName = name
            defaults.set([description.componentType, description.componentSubType, description.componentManufacturer].map(Int.init),
                         forKey: Prefs.pluginComponent)
            defaults.set(name, forKey: Prefs.pluginName)
            savePluginState()
            return true
        } catch {
            errorMessage = "Could not load “\(name)”: \(error.localizedDescription)"
            return false
        }
    }

    func removePlugin() {
        try? engine.setPlugin(nil)
        pluginName = nil
        isPluginBypassed = false
        for key in [Prefs.pluginComponent, Prefs.pluginName, Prefs.pluginState] { defaults.removeObject(forKey: key) }
    }

    /// Keeps the plug-in's settings for the next launch (called when its window closes and when the app quits).
    func savePluginState() {
        guard let state = engine.plugin?.auAudioUnit.fullState,
              let data = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0) else { return }
        defaults.set(data, forKey: Prefs.pluginState)
    }

    private func restorePlugin() {
        guard let parts = defaults.array(forKey: Prefs.pluginComponent) as? [Int], parts.count == 3,
              let name = defaults.string(forKey: Prefs.pluginName) else { return }
        isPluginBypassed = defaults.bool(forKey: Prefs.pluginBypassed)
        let state = defaults.data(forKey: Prefs.pluginState).flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
        }
        let description = AudioComponentDescription(
            componentType: OSType(parts[0]), componentSubType: OSType(parts[1]), componentManufacturer: OSType(parts[2]),
            componentFlags: 0, componentFlagsMask: 0)
        loadPlugin(description, name: name, state: state)
    }

    // MARK: - End detection

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                _ = self.engine.finishIfPlayedOut()
                if self.syncsTempo { self.applyRate() }   // the project's tempo can change while it plays
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
