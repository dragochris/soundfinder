import AppKit
import Foundation

/// The bench: recordings looked at one by one before they are kept, with what the check found, a spoken slate as a
/// proposal for the name, takes cut into regions, and keep or discard. Nothing touches the files until Print, and
/// Print only does what it is asked to.
extension LibraryViewModel {
    func loadBench() {
        guard let repository else { return }
        benchEntries = (try? repository.benchEntries()) ?? []
        benchCount = (try? repository.benchCount()) ?? 0
    }

    /// Puts sounds on the bench and shows it.
    func sendToBench(_ soundIDs: [Int64]) {
        guard let repository, !soundIDs.isEmpty else { return }
        perform { try repository.addToBench(soundIDs) }
        loadBench()
        onlineLibrary = nil
        isShowingBench = true
        record("bench", String(localized: "Put \(soundIDs.count) sounds on the bench"))
    }

    /// The sounds of the bench, as the list knows them (hidden ones included: discarded is hidden).
    func benchSounds() -> [Sound] {
        guard let repository, !benchEntries.isEmpty else { return [] }
        var filters = SearchFilters()
        filters.soundIDs = Set(benchEntries.map(\.soundID))
        let visible = (try? repository.search(SearchQuery(), filters: filters, limit: benchEntries.count + 1)) ?? []
        filters.hiddenOnly = true
        let hidden = (try? repository.search(SearchQuery(), filters: filters, limit: benchEntries.count + 1)) ?? []
        let byID = Dictionary((visible + hidden).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return benchEntries.compactMap { byID[$0.soundID] }
    }

    func decide(_ decision: BenchDecision, for sound: Sound) {
        guard let repository else { return }
        perform { try repository.setDecision(decision, for: sound.id) }
        if let index = benchEntries.firstIndex(where: { $0.soundID == sound.id }) { benchEntries[index].decision = decision }
        benchCount = (try? repository.benchCount()) ?? benchCount
        markCatalogChanged()
        refresh()
    }

    /// Looks at the file (once): level, clipping, DC, silence, takes. Not for files still in the cloud.
    func checkBenchSound(_ sound: Sound) async {
        guard benchChecks[sound.id] == nil, !sound.missing, !CloudFiles.isOnlineOnly(sound.path) else { return }
        let url = sound.url
        let found = await Task.detached(priority: PowerPolicy.priority(requested: true)) { BenchChecker.check(url: url) }.value
        if let found { benchChecks[sound.id] = found }
        if benchRegions[sound.id] == nil { benchRegions[sound.id] = (try? repository?.regions(of: sound.id)) ?? [] }
    }

    // MARK: - Regions

    func setRegions(_ regions: [SoundRegion], for sound: Sound) {
        guard let repository else { return }
        perform { try repository.setRegions(regions, for: sound.id) }
        benchRegions[sound.id] = (try? repository.regions(of: sound.id)) ?? regions
    }

    /// Cuts at `time`: the region it falls in becomes two (the whole sound, when there are no regions yet).
    func split(_ sound: Sound, at time: Double) {
        let duration = sound.duration ?? benchChecks[sound.id]?.duration ?? 0
        guard duration > 0, time > 0.01, time < duration - 0.01 else { return }
        var regions = benchRegions[sound.id] ?? []
        if regions.isEmpty { regions = [SoundRegion(id: 0, soundID: sound.id, start: 0, end: duration, name: "", keep: true)] }
        guard let index = regions.firstIndex(where: { $0.start < time && time < $0.end }) else { return }
        var second = regions[index]
        second.start = time
        regions[index].end = time
        regions.insert(second, at: index + 1)
        setRegions(regions, for: sound)
    }

    /// The takes the check found between silences, as regions.
    func useTakes(_ sound: Sound) {
        guard let takes = benchChecks[sound.id]?.takes, !takes.isEmpty else { return }
        let base = (sound.listName as NSString).deletingPathExtension
        setRegions(takes.enumerated().map { index, take in
            SoundRegion(id: 0, soundID: sound.id, start: take.lowerBound, end: take.upperBound, name: "\(base) \(index + 1)", keep: true)
        }, for: sound)
    }

    // MARK: - Slate

    /// Listens to the start of the recording for a spoken slate; what it hears waits as a proposal.
    func listenForSlate(_ sound: Sound) async {
        guard let repository, !sound.missing, !CloudFiles.isOnlineOnly(sound.path) else { return }
        do {
            let heard = try await SlateListener.listen(to: sound.url)
            perform { try repository.setSlate(heard, for: sound.id) }
            if let index = benchEntries.firstIndex(where: { $0.soundID == sound.id }) { benchEntries[index].slate = heard }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Gives the sound the slate as its title, in the catalogue (the file keeps its name).
    func useSlate(_ text: String, for sound: Sound) {
        let name = SlateListener.name(from: text)
        guard !name.isEmpty else { return }
        var metadata = EmbeddedMetadata()
        metadata.title = name
        metadata.description = sound.description.isEmpty ? text : sound.description
        metadata.designer = sound.designer
        metadata.keywords = sound.keywords
        metadata.info = sound.info
        saveMetadata(metadata, for: sound)
    }

    // MARK: - Print

    /// What Print does; each part only when ticked.
    struct PrintOptions: Sendable {
        /// The kept regions become files of their own, next to the recording (24-bit WAV).
        var writeRegions = true
        /// Trims, fades, gain and normalizing are written into the files themselves; the originals go to the Trash.
        var applyEdits = false
        /// Discarded recordings go to the Trash and leave the catalogue.
        var trashDiscarded = false
    }

    /// Does what Print was asked to for the sounds on the bench, then looks at their folders again. Never writes over
    /// a file: what it replaces or discards goes to the Trash, from where it can be put back.
    func printBench(_ options: PrintOptions) async {
        guard let repository else { return }
        let sounds = benchSounds()
        let entries = Dictionary(uniqueKeysWithValues: benchEntries.map { ($0.soundID, $0) })
        var written = 0, replaced = 0, trashed = 0, failed: [String] = []
        let activity = beginActivity(.export, title: String(localized: "Printing"), unit: String(localized: "sounds"), total: sounds.count)
        for (done, sound) in sounds.enumerated() {
            defer { advanceActivity(activity, done: done + 1) }
            guard !sound.missing, !CloudFiles.isOnlineOnly(sound.path) else { continue }
            let decision = entries[sound.id]?.decision ?? .undecided
            if decision == .discard {
                guard options.trashDiscarded else { continue }
                do {
                    try FileManager.default.trashItem(at: sound.url, resultingItemURL: nil)
                    perform { try repository.deleteSounds([sound.id]) }
                    trashed += 1
                } catch { failed.append(sound.fileName) }
                continue
            }
            if options.writeRegions, let regions = benchRegions[sound.id] ?? (try? repository.regions(of: sound.id)) {
                let outcome = await BenchPrinter.writeRegions(regions, of: sound.url, targetLoudness: Prefs.matchLoudnessTarget)
                written += outcome.written
                failed += outcome.failed
                if !regions.isEmpty { setRegions([], for: sound) }
            }
            if options.applyEdits, let recipe = AudioPlayer.shared.edits[sound.id] {
                do {
                    try await BenchPrinter.replaceWithEdit(sound.url, recipe: recipe, targetLoudness: Prefs.matchLoudnessTarget)
                    setEdit(nil, for: sound)
                    replaced += 1
                } catch { failed.append(sound.fileName) }
            }
        }
        finishActivity(activity, summary: String(localized: "Printed: \(written) new files, \(replaced) files changed, \(trashed) in the Trash"))
        record("bench", String(localized: "Printed the bench: \(written) new files, \(replaced) files changed, \(trashed) in the Trash"))
        for name in failed { record("error", String(localized: "Could not print “\(name)”")) }
        if !failed.isEmpty { errorMessage = String(localized: "\(failed.count) could not be printed. See the log for which ones.") }
        loadBench()
        await rescanAll()
    }

    /// Takes the decided sounds off the bench: kept ones stay in the library, discarded ones stay hidden.
    func finishBench() {
        guard let repository else { return }
        let decided = benchEntries.filter { $0.decision != .undecided }.map(\.soundID)
        perform { try repository.removeFromBench(decided) }
        for id in decided {
            benchChecks[id] = nil
            benchRegions[id] = nil
        }
        loadBench()
        record("bench", String(localized: "Finished \(decided.count) sounds on the bench"))
    }
}
