import SwiftUI

/// The bar under the list: how many sounds are shown, or what is running (with progress, speed and time left),
/// or how long the job that just ended took.
struct StatusBar: View {
    @Environment(\.library) private var library
    @AppStorage(Prefs.playerAutoHide) private var autoHidePlayer = false

    var body: some View {
        HStack(spacing: 8) {
            content
            Spacer()
            Toggle(isOn: $autoHidePlayer) {
                Image(systemName: autoHidePlayer ? "rectangle.bottomthird.inset.filled" : "rectangle.split.1x2")
            }
            .toggleStyle(.button)
            .buttonStyle(.borderless)
            .help(autoHidePlayer ? Text("The player hides itself 30 seconds after you last used it. Click to keep it open.")
                                 : Text("The player stays open. Click to hide it automatically, as the Dock can."))
            .accessibilityLabel(Text("Hide the player automatically"))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    @ViewBuilder private var content: some View {
        if library.isPreparingImport {
            ProgressView().controlSize(.small)
            Text("Looking at the folder…")
        } else if let activity = library.activities.last {
            RunningActivity(activity: activity, others: library.activities.count - 1)
        } else if library.isAnalysisPaused {
            Text("Analysis paused")
            Button("Resume") { library.resumeAnalysis() }.buttonStyle(.link)
        } else if let last = library.lastActivity {
            Image(systemName: "checkmark.circle").foregroundStyle(.green)
            Text(last.statusText())
        } else {
            Text("\(library.sounds.count) of \(library.totalCount) sounds")
        }
        if library.activities.isEmpty, library.healthIssueCount > 0 {
            Button {
                library.isShowingHealth = true
            } label: {
                Label("\(ListText.count(library.healthIssueCount)) to look at in Library Health", systemImage: "heart.text.square.fill")
            }
            .buttonStyle(.link)
            .foregroundStyle(.orange)
        }
    }
}

private struct RunningActivity: View {
    let activity: Activity
    let others: Int
    @Environment(\.library) private var library

    var body: some View {
        // The speed and the time left change with the clock, not only with the count.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 8) {
                if let fraction = activity.fraction {
                    ProgressView(value: fraction).frame(width: 150)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(activity.statusText(at: context.date))
                if others > 0 { Text("(+\(others) more)") }
                if activity.kind == .analysis {
                    Button(library.isAnalysisPaused ? "Resume" : "Pause") {
                        library.isAnalysisPaused ? library.resumeAnalysis() : library.pauseAnalysis()
                    }
                    .buttonStyle(.link)
                }
            }
        }
    }
}
