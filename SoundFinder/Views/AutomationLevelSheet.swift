import SwiftUI

/// First launch: how much SoundFinder should do by itself. Asked once; Settings ▸ Automation changes it later,
/// for the whole app or one scanned folder at a time.
struct AutomationLevelSheet: View {
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var level = Prefs.currentLevel ?? .basic

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("How much should SoundFinder do by itself?").font(.title3.weight(.semibold))
            Text("Nothing is ever applied without you: what SoundFinder works out waits in Review. Your audio files are never changed.")
                .font(.callout)
                .foregroundStyle(.secondary)
            ForEach(AutomationLevel.allCases) { choice in
                Button {
                    level = choice
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: level == choice ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(level == choice ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(choice.title).font(.headline)
                            Text(choice.detail).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(level == choice ? Color.accentColor.opacity(0.1) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            HStack {
                Text("You can change it any time in Settings ▸ Automation, also folder by folder.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Continue") {
                    Prefs.apply(level)
                    dismiss()
                    Task { await library.analyzePending() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 520)
        .interactiveDismissDisabled()
    }
}
