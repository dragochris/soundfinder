import SwiftUI

/// The bench, in place of the list: the recordings waiting to be looked at on the left; on the right the one chosen
/// with what the check found, the spoken slate, its regions over the waveform, and keep or discard. Keys: K keep,
/// X discard, U undecided, S cut at the cursor, T takes from silence, R region from the selection, ↑ ↓ the list.
/// Nothing touches the files: Print does, only what it is asked to.
struct BenchView: View {
    @Environment(\.library) private var library
    @Environment(\.player) private var player
    @Environment(\.display) private var display
    @State private var sounds: [Sound] = []
    @State private var selectedID: Int64?
    @State private var isListening = false

    private var sound: Sound? { sounds.first { $0.id == selectedID } }

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                list
                    .frame(minWidth: 220, idealWidth: 280, maxWidth: 420)
                Group {
                    if let sound { detail(sound) } else { ContentUnavailableView("Nothing on the bench", systemImage: "tray",
                        description: Text("Import with “Import and Review”, or right-click sounds ▸ Put on the Bench.")) }
                }
                .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .onAppear(perform: reload)
        .onChange(of: library.benchEntries) { reload() }
        .onChange(of: library.listRevision) { reload() }
        .task(id: selectedID) {
            guard let sound else { return }
            await library.checkBenchSound(sound)
        }
    }

    private func reload() {
        sounds = library.benchSounds()
        if selectedID == nil || !sounds.contains(where: { $0.id == selectedID }) {
            selectedID = sounds.first { decision(of: $0) == .undecided }?.id ?? sounds.first?.id
        }
    }

    private func decision(of sound: Sound) -> BenchDecision {
        library.benchEntries.first { $0.soundID == sound.id }?.decision ?? .undecided
    }

    // MARK: - List

    private var list: some View {
        List(sounds, selection: $selectedID) { sound in
            HStack(spacing: 6) {
                switch decision(of: sound) {
                case .keep: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .discard: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                case .undecided: Image(systemName: "circle").foregroundStyle(.secondary)
                }
                Text(sound.listName).lineLimit(1).truncationMode(.middle)
                Spacer()
                if CloudFiles.isOnlineOnly(sound.path) {
                    Image(systemName: "icloud").foregroundStyle(.secondary)
                } else if let issues = library.benchChecks[sound.id]?.issues, !issues.isEmpty {
                    Text("\(issues.count)").font(.caption.monospacedDigit()).foregroundStyle(.orange)
                        .help(Text(issues.joined(separator: "\n")))
                }
                if let count = library.benchRegions[sound.id]?.count, count > 0 {
                    Image(systemName: "scissors").font(.caption).foregroundStyle(.secondary)
                }
            }
            .opacity(decision(of: sound) == .discard ? 0.5 : 1)
            .tag(sound.id)
        }
    }

    // MARK: - Detail

    private func detail(_ sound: Sound) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(sound.displayName).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(sound.folders).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            issues(sound)
            slate(sound)
            RegionStrip(sound: sound, regions: library.benchRegions[sound.id] ?? [], duration: sound.duration ?? library.benchChecks[sound.id]?.duration ?? 0)
                .frame(height: 22)
                .padding(.trailing, 23)   // in line with the waveform (the vertical zoom stands on its right)
            PlayerPane(sound: sound)
                .frame(minHeight: 220)
            regions(sound)
            actions(sound)
        }
        .padding(10)
    }

    @ViewBuilder private func issues(_ sound: Sound) -> some View {
        if CloudFiles.isOnlineOnly(sound.path) {
            Label("Online only: listen to it to bring it to the Mac, then it is checked.", systemImage: "icloud").font(.callout).foregroundStyle(.secondary)
        } else if let check = library.benchChecks[sound.id] {
            if check.issues.isEmpty {
                Label("Nothing to report", systemImage: "checkmark.seal").font(.callout).foregroundStyle(.green)
            } else {
                HStack(spacing: 6) {
                    ForEach(check.issues, id: \.self) { issue in
                        Text(issue).font(.caption).padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange.opacity(0.15))).foregroundStyle(.orange)
                    }
                }
            }
        } else {
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking…").font(.callout).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private func slate(_ sound: Sound) -> some View {
        let heard = library.benchEntries.first { $0.soundID == sound.id }?.slate
        HStack(spacing: 8) {
            Image(systemName: "waveform.and.mic").foregroundStyle(.secondary)
            if let heard, !heard.isEmpty {
                Text("Heard: “\(heard)”").font(.callout).lineLimit(1)
                Button("Use as Name") { library.useSlate(heard, for: sound) }
                    .help(Text("The title in the catalogue becomes what was said; the file keeps its name"))
            } else if heard != nil {
                Text("No slate heard in the first seconds.").font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Spoken slate").font(.callout).foregroundStyle(.secondary)
            }
            Button(heard == nil ? "Listen for a Slate" : "Listen Again") {
                isListening = true
                Task {
                    await library.listenForSlate(sound)
                    isListening = false
                }
            }
            .disabled(isListening || CloudFiles.isOnlineOnly(sound.path))
            if isListening { ProgressView().controlSize(.small) }
        }
        .controlSize(.small)
    }

    @ViewBuilder private func regions(_ sound: Sound) -> some View {
        let regions = library.benchRegions[sound.id] ?? []
        if !regions.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(regions.enumerated()), id: \.offset) { index, region in
                    HStack(spacing: 8) {
                        Button { player.playSelection(sound, region.start...region.end) } label: { Image(systemName: "play.fill") }
                            .buttonStyle(.borderless)
                        TextField("Name", text: Binding(
                            get: { region.name },
                            set: { name in var changed = regions; changed[index].name = name; library.benchRegions[sound.id] = changed }))
                            .onSubmit { library.setRegions(library.benchRegions[sound.id] ?? [], for: sound) }
                            .frame(maxWidth: 260)
                        Text("\(TimeText.clock(region.start)) – \(TimeText.clock(region.end))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Toggle("Keep", isOn: Binding(
                            get: { region.keep },
                            set: { keep in var changed = regions; changed[index].keep = keep; library.setRegions(changed, for: sound) }))
                            .toggleStyle(.checkbox)
                        Spacer()
                        Button { var changed = regions; changed.remove(at: index); library.setRegions(changed, for: sound) } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help(Text("Remove this region (the sound stays whole there)"))
                    }
                    .controlSize(.small)
                }
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)))
        }
    }

    private func actions(_ sound: Sound) -> some View {
        HStack(spacing: 10) {
            Button { decideAndMove(.keep, sound) } label: { Label("Keep", systemImage: "checkmark") }
                .keyboardShortcut("k", modifiers: [])
                .tint(.green)
            Button { decideAndMove(.discard, sound) } label: { Label("Discard", systemImage: "xmark") }
                .keyboardShortcut("x", modifiers: [])
                .tint(.red)
            Button("Undecided") { library.decide(.undecided, for: sound) }
                .keyboardShortcut("u", modifiers: [])
            Divider().frame(height: 16)
            Button { if player.currentID == sound.id { library.split(sound, at: player.currentTime) } } label: { Label("Cut at Cursor", systemImage: "scissors") }
                .keyboardShortcut("s", modifiers: [])
                .disabled(player.currentID != sound.id)
                .help(Text("S: the region under the cursor becomes two (the whole sound, the first time)"))
            Button { library.useTakes(sound) } label: { Label("Takes from Silence", systemImage: "rectangle.split.3x1") }
                .keyboardShortcut("t", modifiers: [])
                .disabled((library.benchChecks[sound.id]?.takes ?? []).isEmpty)
                .help(Text("T: one region for each take between silences of a second or more"))
            Button { regionFromSelection(sound) } label: { Label("Region from Selection", systemImage: "selection.pin.in.out") }
                .keyboardShortcut("r", modifiers: [])
                .disabled(player.currentID != sound.id || player.selection == nil)
            Spacer()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var footer: some View {
        let decided = library.benchEntries.filter { $0.decision != .undecided }.count
        return HStack {
            Text("\(library.benchEntries.count) on the bench · \(decided) decided").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Print…") { library.isPrintingBench = true }
                .help(Text("Write the kept regions as files, and, only if you ask, the edits into the originals and the discarded files to the Trash"))
            Button("Finish Decided") { library.finishBench() }
                .disabled(decided == 0)
                .help(Text("Take the decided sounds off the bench: kept ones stay in the library, discarded ones stay hidden"))
        }
        .padding(8)
    }

    // MARK: - Doing

    /// Decides, then goes on to the next sound still to decide.
    private func decideAndMove(_ decision: BenchDecision, _ sound: Sound) {
        library.decide(decision, for: sound)
        if let index = sounds.firstIndex(where: { $0.id == sound.id }) {
            let after = sounds[(index + 1)...] + sounds[..<index]
            if let next = after.first(where: { self.decision(of: $0) == .undecided }) { selectedID = next.id }
        }
    }

    private func regionFromSelection(_ sound: Sound) {
        guard player.currentID == sound.id, let selection = player.selection else { return }
        var regions = library.benchRegions[sound.id] ?? []
        regions.append(SoundRegion(id: 0, soundID: sound.id, start: selection.lowerBound, end: selection.upperBound,
                                   name: "\((sound.listName as NSString).deletingPathExtension) \(regions.count + 1)", keep: true))
        library.setRegions(regions, for: sound)
    }
}

/// The regions of a sound as a strip over its waveform, following its zoom: kept ones in colour, left-out ones
/// grey. Click one to hear it.
private struct RegionStrip: View {
    let sound: Sound
    let regions: [SoundRegion]
    let duration: Double
    @Environment(\.display) private var display
    @Environment(\.player) private var player

    var body: some View {
        GeometryReader { geometry in
            let start = display.duration > 0 ? display.viewStart : 0
            let length = display.duration > 0 ? display.viewLength : max(duration, 0.001)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.secondary.opacity(0.06))
                ForEach(Array(regions.enumerated()), id: \.offset) { index, region in
                    let left = CGFloat((region.start - start) / length) * geometry.size.width
                    let right = CGFloat((region.end - start) / length) * geometry.size.width
                    if right > 0, left < geometry.size.width {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(region.keep ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.25))
                            .overlay(alignment: .leading) {
                                Text(region.name.isEmpty ? "\(index + 1)" : region.name)
                                    .font(.caption2).lineLimit(1).padding(.horizontal, 4)
                            }
                            .frame(width: max(right - max(left, 0) - 1, 2), height: geometry.size.height - 2)
                            .offset(x: max(left, 0), y: 1)
                            .onTapGesture { player.playSelection(sound, region.start...region.end) }
                            .help(Text("\(TimeText.clock(region.start)) – \(TimeText.clock(region.end))"))
                    }
                }
            }
        }
    }
}

/// Print: what to write, change or put in the Trash. Each part only when ticked; what is replaced or discarded goes
/// to the Trash, from where it can be put back.
struct BenchPrintSheet: View {
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var options = LibraryViewModel.PrintOptions()

    private var regionCount: Int { library.benchRegions.values.reduce(0) { $0 + $1.filter(\.keep).count } }
    private var editCount: Int { library.benchEntries.filter { AudioPlayer.shared.edits[$0.soundID] != nil && $0.decision != .discard }.count }
    private var discardCount: Int { library.benchEntries.filter { $0.decision == .discard }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Print the Bench").font(.headline)
            Text("Until now nothing has touched your files. Choose what to do with them now.").font(.callout).foregroundStyle(.secondary)
            Toggle("Write the \(regionCount) kept regions as new files, next to their recordings (24-bit WAV)", isOn: $options.writeRegions)
            Toggle("Write the edits (trim, fades, gain, normalize) of \(editCount) recordings into the files themselves", isOn: $options.applyEdits)
            Text("The originals go to the Trash; an MP3 or FLAC becomes a WAV.").font(.caption).foregroundStyle(.secondary).padding(.leading, 20)
            Toggle("Put the \(discardCount) discarded recordings in the Trash", isOn: $options.trashDiscarded)
            Text("They also leave the catalogue. The Trash keeps them until you empty it.").font(.caption).foregroundStyle(.secondary).padding(.leading, 20)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Print") {
                    let chosen = options
                    Task { await library.printBench(chosen) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!options.writeRegions && !options.applyEdits && !options.trashDiscarded)
            }
        }
        .padding()
        .frame(width: 560)
    }
}
