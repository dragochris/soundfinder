import SwiftUI
import WebKit

/// An online library in place of the sound list: Freesound's own search, or the website inside SoundFinder.
struct OnlineLibraryView: View {
    let online: OnlineLibrary

    var body: some View {
        if online.isFreesound {
            FreesoundView()
        } else if let code = online.shareCode {
            RemoteLibraryView(online: online, code: code)
                .id(online.id)
        } else {
            WebLibraryView(online: online)
                .id(online.id)
        }
    }
}

/// A website as a library: browse it as in a browser; whatever it downloads goes to its folder and into the
/// catalogue, with the site kept as the source.
struct WebLibraryView: View {
    let online: OnlineLibrary
    @Environment(\.library) private var library
    @State private var page = WebPage()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { _ = page.view.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!page.canGoBack)
                    .help(Text("Back"))
                Button { _ = page.view.goForward() } label: { Image(systemName: "chevron.right") }
                    .disabled(!page.canGoForward)
                    .help(Text("Forward"))
                Button { if page.isLoading { page.view.stopLoading() } else { page.view.reload() } } label: {
                    Image(systemName: page.isLoading ? "xmark" : "arrow.clockwise")
                }
                .help(Text(page.isLoading ? "Stop" : "Reload"))
                Button { _ = page.view.load(URLRequest(url: online.url)) } label: { Image(systemName: "house") }
                    .help(Text("Back to the library's first page"))
                Text(page.address?.absoluteString ?? online.url.absoluteString)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let status = page.downloadStatus {
                    Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Button {
                    NSWorkspace.shared.open(page.address ?? online.url)
                } label: { Image(systemName: "safari") }
                    .help(Text("Open this page in the browser"))
                Button {
                    let folder = OnlineLibraries.folder(for: online)
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(folder)
                } label: { Image(systemName: "folder") }
                    .help(Text("Downloads go to \(OnlineLibraries.folder(for: online).path)"))
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()
            WebViewHost(view: page.view)
        }
        .onAppear {
            page.folder = OnlineLibraries.folder(for: online)
            page.onDownload = { file in Task { await library.importOnlineDownload(file, from: online) } }
            if page.view.url == nil { _ = page.view.load(URLRequest(url: online.url)) }
        }
    }
}

/// The web view of one online library, and what it is doing.
@Observable
final class WebPage: NSObject, WKNavigationDelegate, WKDownloadDelegate, WKUIDelegate {
    @ObservationIgnored let view: WKWebView
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false
    private(set) var address: URL?
    private(set) var downloadStatus: String?
    @ObservationIgnored var folder: URL?
    @ObservationIgnored var onDownload: ((URL) -> Void)?
    @ObservationIgnored private var destinations: [ObjectIdentifier: URL] = [:]

    override init() {
        view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
    }

    private func update() {
        canGoBack = view.canGoBack
        canGoForward = view.canGoForward
        isLoading = view.isLoading
        address = view.url
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { update() }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { update() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { update() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { update() }

    /// Links that open a new window open here.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.shouldPerformDownload ? .download : .allow
    }

    /// What the page cannot show (an audio file, an archive) or sends as an attachment is downloaded.
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let attachment = (navigationResponse.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased().contains("attachment") == true
        return attachment || !navigationResponse.canShowMIMEType ? .download : .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard let folder else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var destination = folder.appendingPathComponent(suggestedFilename)
        // never over a file already there
        var number = 2
        let stem = destination.deletingPathExtension().lastPathComponent, ext = destination.pathExtension
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)")
            number += 1
        }
        destinations[ObjectIdentifier(download)] = destination
        downloadStatus = String(localized: "Downloading \(destination.lastPathComponent)…")
        return destination
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = destinations.removeValue(forKey: ObjectIdentifier(download)) else { return }
        downloadStatus = String(localized: "Downloaded \(file.lastPathComponent)")
        onDownload?(file)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        destinations.removeValue(forKey: ObjectIdentifier(download))
        downloadStatus = error.localizedDescription
    }
}

/// Shows a web view that lives in a model (so going to another library and back keeps the page).
struct WebViewHost: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

/// Adding an online library, from the suggestions or any address, or changing one's name and address.
struct OnlineLibrarySheet: View {
    let original: OnlineLibrary
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var address: String
    /// The rooms of a suggestion picked; a typed address shows in every room.
    @State private var rooms: [String]?

    init(online: OnlineLibrary) {
        original = online
        _name = State(initialValue: online.name)
        _address = State(initialValue: online.url.absoluteString == "about:blank" ? "" : online.url.absoluteString)
    }

    private var isNew: Bool { !library.onlineLibraries.contains { $0.id == original.id } }
    private var url: URL? { OnlineLibrary.address(address) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "Add Online Library" : "Online Library").font(.headline)
            Form {
                TextField("Name", text: $name)
                TextField("Address", text: $address, prompt: Text("https://…"))
            }
            if isNew {
                Text("Suggestions").font(.subheadline).foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(OnlineLibrary.suggestions) { suggestion in
                            let added = library.onlineLibraries.contains { $0.url == suggestion.url }
                            Button {
                                name = suggestion.name
                                address = suggestion.url.absoluteString
                                rooms = suggestion.rooms
                            } label: {
                                HStack {
                                    Image(systemName: "globe").foregroundStyle(.secondary)
                                    Text(suggestion.name)
                                    Text(suggestion.url.host ?? "").foregroundStyle(.secondary).lineLimit(1)
                                    Spacer()
                                    if added { Text("Added").font(.caption).foregroundStyle(.secondary) }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(added)
                            .padding(.vertical, 3)
                        }
                    }
                }
                .frame(height: 220)
            }
            Text("The site opens inside SoundFinder. What you download from it goes to its own folder and into the library, with the site as the source; check each site's licence before using its sounds.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") {
                    guard let url else { return }
                    var online = original
                    online.url = url
                    online.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? (url.host ?? url.absoluteString) : name
                    if isNew { online.rooms = rooms }
                    library.saveOnlineLibrary(online)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(url == nil)
            }
        }
        .padding()
        .frame(width: 480)
    }
}

/// Signing in to Freesound inside SoundFinder: its page asks for your account and permission; the code it gives
/// back is caught on the way (or can be pasted by hand) and exchanged for the sign-in.
struct FreesoundSignInSheet: View {
    var onSignedIn: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var catcher = CodeCatcher()
    @State private var code = ""
    @State private var status: String?
    @State private var isWorking = false
    @State private var state = UUID().uuidString

    var body: some View {
        VStack(spacing: 0) {
            WebViewHost(view: catcher.view)
                .frame(minWidth: 640, minHeight: 520)
            Divider()
            HStack {
                TextField("Code", text: $code, prompt: Text("The code Freesound shows, if it is not caught by itself"))
                    .onSubmit { exchange(code) }
                Button("Sign In") { exchange(code) }
                    .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
                if isWorking { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(10)
            if let status {
                Text(status).font(.caption).foregroundStyle(.orange).padding(.bottom, 8)
            }
        }
        .onAppear {
            guard let clientID = Freesound.clientID else {
                status = String(localized: "Save the Client ID and the Client secret first.")
                return
            }
            catcher.expectedState = state
            catcher.onCode = { exchange($0) }
            _ = catcher.view.load(URLRequest(url: Freesound.authorizeURL(clientID: clientID, state: state)))
        }
    }

    private func exchange(_ text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !isWorking else { return }
        code = value
        isWorking = true
        status = nil
        Task {
            defer { isWorking = false }
            do {
                try await Freesound.exchange(code: value)
                onSignedIn()
                dismiss()
            } catch {
                status = error.localizedDescription
            }
        }
    }
}

/// Watches the sign-in pages for the address Freesound sends the code to, and stops there.
@Observable
final class CodeCatcher: NSObject, WKNavigationDelegate {
    @ObservationIgnored let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    @ObservationIgnored var expectedState: String?
    @ObservationIgnored var onCode: ((String) -> Void)?

    override init() {
        super.init()
        view.navigationDelegate = self
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url, let code = Freesound.code(fromCallback: url, state: expectedState) else { return .allow }
        onCode?(code)
        return .cancel
    }
}
