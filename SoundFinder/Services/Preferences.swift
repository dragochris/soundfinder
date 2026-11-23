import Foundation

/// UserDefaults keys shared by the settings window, the toolbar and the search code.
nonisolated enum Prefs {
    static let useThesaurus = "useThesaurus"
    static let autoPlay = "autoPlay"
    static let loopPlayback = "loopPlayback"
    static let disabledLibraries = "disabledLibraries"
    static let recentSearches = "recentSearches"
    static let analyzeAudio = "analyzeAudio"
    static let naturalLanguage = "naturalLanguage"
    static let monoListening = "monoListening"
    static let normalizeListening = "normalizeListening"
    static let playbackRate = "playbackRate"
    static let keepPitch = "keepPitch"
    /// Before the mix slider: "waveform", "spectrogram" or "both" (read once, to start the slider there).
    static let waveformMode = "waveformMode"
    static let waveformMix = "waveformMix"
    static let spectrogramLogarithmic = "spectrogramLogarithmic"
    static let spectrogramPalette = "spectrogramPalette"
    static let spectrogramFFTSize = "spectrogramFFTSize"
    /// Left by the old dock mode (a strip along the bottom of the screen): read once to give the window its
    /// normal size back, then removed.
    static let dockMode = "dockMode"
    static let windowFrameBeforeDock = "windowFrameBeforeDock"
    /// Finder's View Options for the list: text size in points (10–16), large icons.
    static let listTextSize = "listTextSize"
    static let listLargeIcons = "listLargeIcons"
    /// Sidebar icon size: 1 small, 2 medium, 3 large.
    static let sidebarIconSize = "sidebarIconSize"
    /// The room the window was last in, the rooms hidden from the bar, and whether the first-launch question
    /// about them was answered.
    static let room = "room"
    static let hiddenRooms = "hiddenRooms"
    static let roomsChosen = "roomsChosen"
    /// The column browser of Club and Studio is shown (the key is from when only Club had one).
    static let showClubBrowser = "showClubBrowser"
    /// Studio: the key samples are heard in ("" = their own).
    static let projectKey = "projectKey"

    /// Keys carried over from the app's old bundle identifier (see `AppPaths.migrateLegacyDefaults`).
    static let migratedKeys = [
        useThesaurus, autoPlay, loopPlayback, disabledLibraries, recentSearches, analyzeAudio, naturalLanguage,
    ]

    static let keepHistory = "keepHistory"
    /// Listening at the same loudness: on/off and the reference level (LUFS).
    static let matchLoudness = "matchLoudness"
    static let matchLoudnessLevel = "matchLoudnessLevel"
    static let showFilterBar = "showFilterBar"
    /// Master output.
    static let masterGain = "masterGain"
    static let masterMuted = "masterMuted"
    static let masterLimiter = "masterLimiter"
    static let outputDeviceUID = "outputDeviceUID"
    static let pluginComponent = "pluginComponent"
    static let pluginName = "pluginName"
    static let pluginState = "pluginState"
    static let pluginBypassed = "pluginBypassed"
    /// The master's readout shows LUFS instead of the peak in dB.
    static let meterShowsLoudness = "meterShowsLoudness"
    static let playerHeight = "playerHeight"
    /// Listen in binaural; the speaker layout per channel count ("binauralLayout6").
    static let binauralListening = "binauralListening"
    /// Where the DAW's tempo comes from (off or MIDI clock), and whether previews follow it.
    static let tempoSource = "tempoSource"
    /// Freesound: switched on (off by default), where downloads go, and the credits waiting for their files.
    static let freesoundEnabled = "freesoundEnabled"
    static let freesoundFolder = "freesoundFolder"
    static let freesoundCredits = "freesoundCredits"
    /// The online libraries added under Online in the sidebar (websites), and where their downloads go.
    static let onlineLibraries = "onlineLibraries"
    /// The music services and stock libraries were put under Online (once).
    static let onlineServicesAdded = "onlineServicesAdded"
    static let onlineFolder = "onlineFolder"
    /// How much of the Mac heavy work may use (`PowerMode`): automatic, efficient, balanced or maximum.
    static let powerMode = "powerMode"
    /// What is shared with friends (`ShareSettings`, JSON).
    static let sharing = "sharing"
    /// The keyboard shortcuts: the preset chosen and the changes made to it (`Shortcuts`, JSON).
    static let shortcuts = "shortcuts"
    /// Until when crash reports were already looked at.
    static let lastCrashSeen = "lastCrashSeen"
    /// The `demucs` command for stems, when it is not where pip, pipx or Homebrew put it.
    static let demucsPath = "demucsPath"
    static let syncTempo = "syncTempo"
    static let binauralLayout = "binauralLayout"
    /// The automation level chosen at first launch (or later in Settings); missing until the user chose.
    static let automationLevel = "automationLevel"
    /// Library Health counts new and changed sounds from this moment (when they were last marked as seen).
    static let healthSeenAt = "healthSeenAt"
    /// Review: proposals at least this sure are confirmed in one go.
    static let reviewThreshold = "reviewThreshold"
    static let currentCatalogue = "currentCatalogue"
    /// CLAP (Clap.swift) listens to the sounds; it only does with its models downloaded.
    static let clapEnabled = "clapEnabled"
    /// Club tracks that lack a genre, year, album or cover are looked up online (TrackInfo.swift). Off at first: it
    /// sends artists and album or track names to Apple and Discogs.
    static let trackInfoEnabled = "trackInfoEnabled"
    /// Club: the DJ players the tracks are checked against (`DJDevice` ids, comma separated).
    static let djDevices = "djDevices"
    /// The player closes by itself 30 seconds after it was last used, as the Dock can hide itself. Off at first.
    static let playerAutoHide = "playerAutoHide"
    static let recentCatalogues = "recentCatalogues"

    /// The app-wide switch of an automation (a scanned folder can still decide otherwise).
    /// Audio analysis keeps its older key so the existing setting is not lost.
    static func key(for automation: Automation) -> String {
        automation == .analysis ? analyzeAudio : "automation." + automation.rawValue
    }

    static func isEnabled(_ automation: Automation) -> Bool {
        UserDefaults.standard.object(forKey: key(for: automation)) as? Bool ?? automation.builtInDefault
    }

    /// Sets the app-wide switches to a level and remembers that it was chosen.
    static func apply(_ level: AutomationLevel) {
        for automation in Automation.allCases {
            if let value = level.setting(for: automation) { UserDefaults.standard.set(value, forKey: key(for: automation)) }
        }
        UserDefaults.standard.set(level.rawValue, forKey: automationLevel)
    }

    /// Since when Library Health counts new and changed sounds. The first time, from now: a library that was
    /// already there is not all "new".
    static var healthSeenSince: Date {
        let defaults = UserDefaults.standard
        if let stored = defaults.object(forKey: healthSeenAt) as? Double { return Date(timeIntervalSince1970: stored) }
        let now = Date()
        defaults.set(now.timeIntervalSince1970, forKey: healthSeenAt)
        return now
    }

    /// The rooms the bar does not show (Import is always there).
    static var roomsHidden: Set<Room> {
        get { Set((UserDefaults.standard.stringArray(forKey: hiddenRooms) ?? []).compactMap(Room.init).filter { $0 != .importing }) }
        set { UserDefaults.standard.set(newValue.filter { $0 != .importing }.map(\.rawValue).sorted(), forKey: hiddenRooms) }
    }

    /// The room to open in: the last one, unless it is hidden now; Cinema (the app as it was) the first time.
    static var startRoom: Room {
        let last = UserDefaults.standard.string(forKey: room).flatMap(Room.init) ?? .cinema
        let hidden = roomsHidden
        return hidden.contains(last) ? (Room.allCases.first { !hidden.contains($0) && $0 != .importing } ?? .importing) : last
    }

    /// Nil before the first-launch question is answered.
    static var chosenLevel: AutomationLevel? {
        UserDefaults.standard.string(forKey: automationLevel).flatMap(AutomationLevel.init)
    }

    /// The level the app-wide switches amount to now (nil: a mix set by hand).
    static var currentLevel: AutomationLevel? { AutomationLevel.matching(isEnabled) }

    /// The operations log is kept unless the user turned it off.
    static var keepsHistory: Bool {
        UserDefaults.standard.object(forKey: keepHistory) as? Bool ?? true
    }

    /// Thesaurus is on unless the user turned it off (matches Soundly's default).
    static var thesaurusEnabled: Bool {
        UserDefaults.standard.object(forKey: useThesaurus) as? Bool ?? true
    }

    /// Find Similar needs audio analysis, which is on unless the user turned it off.
    static var analysisEnabled: Bool {
        UserDefaults.standard.object(forKey: analyzeAudio) as? Bool ?? true
    }

    /// -20 LUFS unless the user chose another level: loud enough to hear detail, with headroom for peaks.
    static var matchLoudnessTarget: Double {
        UserDefaults.standard.object(forKey: matchLoudnessLevel) as? Double ?? -20
    }

    static var naturalLanguageEnabled: Bool {
        UserDefaults.standard.bool(forKey: naturalLanguage)
    }

    /// CLAP is switched on and its models are on this Mac.
    static var clapActive: Bool {
        UserDefaults.standard.bool(forKey: clapEnabled) && Clap.isInstalled()
    }
}
