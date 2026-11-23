import SwiftUI

/// Review: what SoundFinder proposes and you have not decided yet. Proposals at least as sure as the threshold
/// are confirmed in one go; the others come in blocks (the same proposal for one folder or one name prefix) to
/// accept, reject, change or apply to the similar sounds. Decisions are remembered for that folder or prefix, so
/// later proposals follow them. Closing keeps everything for next time; every block can be undone.
struct ReviewView: View {
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    /// Shown as a page of Import, filling it, with no Close button.
    var embedded = false
    @AppStorage(Prefs.reviewThreshold) private var threshold = 0.85
    @State private var blocks: [ReviewBlock] = []
    @State private var confident = 0
    @State private var decidedThisSession = 0

    private var remaining: Int { blocks.reduce(0) { $0 + $1.count } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Review").font(.headline)
                    Text("SoundFinder proposes; you decide. Nothing changes until you do, and every block can be undone.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(remaining == 1 ? "1 case left" : "\(ListText.count(remaining)) cases left")
                        .font(.title3.monospacedDigit())
                    if decidedThisSession > 0 {
                        Text("\(ListText.count(decidedThisSession)) decided now").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 10) {
                Text("Sure enough from")
                ResettableSlider(value: $threshold, in: 0.5...1, step: 0.05, reset: 0.85).frame(width: 160)
                Text("\(Int(threshold * 100))%").monospacedDigit().frame(width: 40, alignment: .leading)
                Spacer()
                Button(confident == 1 ? "Confirm 1 Proposal" : "Confirm \(ListText.count(confident)) Proposals") {
                    decidedThisSession += confident
                    library.confirmConfident(atLeast: threshold)
                    reload()
                }
                .disabled(confident == 0)
                .help(Text("Accepts every proposal at least \(Int(threshold * 100))% sure, in one step"))
            }
            .font(.callout)

            if blocks.isEmpty {
                ContentUnavailableView(
                    "Nothing left to review", systemImage: "checkmark.circle",
                    description: Text("Proposals come from names, folders and, with Full analysis, from listening. Settings ▸ Automation decides which ones are made."))
                    .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                List(blocks) { block in
                    BlockRow(block: block) { action in
                        decidedThisSession += block.count
                        switch action {
                        case .accept: library.decide(block, accept: true)
                        case .reject: library.decide(block, accept: false)
                        case .similar: library.applyToSimilar(block)
                        case .change(let kind): library.change(block, to: kind)
                        case .show:
                            decidedThisSession -= block.count
                            library.showReviewBlock(block)
                            return
                        }
                        reload()
                    }
                }
                .frame(minHeight: 300)
            }

            HStack {
                Button("Undo Last Block") {
                    library.undoLast()
                    reload()
                }
                .disabled(library.undoableSummary == nil)
                .help(Text(library.undoableSummary.map { String(localized: "Undo “\($0)”") } ?? String(localized: "Nothing to undo")))
                Button("Look Again in All Folders") {
                    Task {
                        await library.suggestEverywhere()
                        reload()
                    }
                }
                .help(Text("Makes the proposals that are switched on for every sound; ones you already decided are not asked again"))
                Spacer()
                if !embedded {
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding()
        .frame(width: embedded ? nil : 760)
        .frame(maxWidth: embedded ? .infinity : nil, maxHeight: embedded ? .infinity : nil, alignment: .topLeading)
        .onAppear {
            library.prepareReview()
            reload()
        }
        .onChange(of: threshold) { reload() }
    }

    private func reload() {
        blocks = library.reviewBlocks(below: threshold)
        confident = library.confidentCount(atLeast: threshold)
    }
}

private enum BlockAction {
    case accept, reject, similar, show
    case change(SoundKind)
}

/// One block: what is proposed, where, how many sounds and how sure, and what to do with it.
private struct BlockRow: View {
    let block: ReviewBlock
    let act: (BlockAction) -> Void
    @Environment(\.library) private var library

    private var place: String {
        switch block.scope {
        case .folder(_, let path): return path.isEmpty ? "Scanned folder" : path
        case .prefix(let code): return "Names starting \(code)_"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(block.field.title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.accentColor.opacity(0.15)))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if block.field == .kind, let kind = SoundKind(rawValue: block.value) {
                        Image(systemName: kind.symbol).foregroundStyle(kind.color)
                    }
                    if block.field == .role, let role = MusicRole(rawValue: block.value) {
                        Image(systemName: role == .track ? Room.club.symbol : Room.studio.symbol).foregroundStyle(.secondary)
                    }
                    if block.field == .cover, let url = library.coverURL(block.value), let picture = NSImage(contentsOf: url) {
                        Image(nsImage: picture)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 28, height: 28)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    Text(value).lineLimit(1)
                }
                Label(place, systemImage: block.scope.rule.scope == "prefix" ? "textformat" : "folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer()
            Text("\(ListText.count(block.count)) sounds").monospacedDigit().foregroundStyle(.secondary)
            Text("\(Int(block.averageConfidence * 100))%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
                .help(Text("Average confidence. Proposed by: \(block.sources.joined(separator: ", "))"))
            Button("Show") { act(.show) }
            if block.field == .role, let role = MusicRole(rawValue: block.value) {
                // one or the other: saying no is choosing the other
                Button("\(role.other.title) Instead") { act(.reject) }
                    .help(Text("These sounds go to \(role.other == .track ? Room.club.title : Room.studio.title) instead"))
            } else {
                Button("Reject") { act(.reject) }
            }
            if block.field == .kind {
                Menu("Change") {
                    ForEach(SoundKind.allCases.filter { $0.rawValue != block.value }) { kind in
                        Button(kind.title) { act(.change(kind)) }
                    }
                }
                .fixedSize()
                .help(Text("Give these sounds another type"))
            }
            Button("Accept") { act(.accept) }
                .buttonStyle(.borderedProminent)
            Button("+ Similar") { act(.similar) }
                .help(Text("Accept, and give the same \(block.field.title.lowercased()) to the other sounds \(block.scope.rule.scope == "prefix" ? "whose names start the same" : "in this folder and the folders inside it")"))
        }
        .controlSize(.small)
    }

    private var value: String {
        if block.sources == ["earlier type"], let kind = SoundKind(rawValue: block.value) {
            return "Keep \(kind.title)? (was Effects)"
        }
        return LibraryViewModel.displayValue(block.field, block.value)
    }
}
