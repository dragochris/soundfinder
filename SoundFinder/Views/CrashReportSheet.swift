import AppKit
import SwiftUI

/// After a crash, at the next launch (or Help ▸ Report a Problem): what macOS recorded, to read and, if you want, to
/// send by Mail. It goes only if you send it.
struct CrashReportSheet: View {
    let report: URL
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("SoundFinder closed unexpectedly").font(.headline)
            Text("This is what macOS recorded. It says what the application was doing, and it can include your user name and file paths. Nothing is sent unless you choose to.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                Text(text).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 260)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([report]) }
                Spacer()
                Button("Don't Send") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Send by Mail…") {
                    send()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 640)
        .task {
            text = (try? String(contentsOf: report, encoding: .utf8)).map { String($0.prefix(20_000)) } ?? ""
        }
    }

    /// A new message in Mail with the report attached: the person sends it, or not.
    private func send() {
        guard let mail = NSSharingService(named: .composeEmail) else { return }
        if !CrashReports.address.isEmpty { mail.recipients = [CrashReports.address] }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        mail.subject = "SoundFinder \(version) crash report"
        mail.perform(withItems: [String(localized: "What were you doing when it happened?"), report])
    }
}
