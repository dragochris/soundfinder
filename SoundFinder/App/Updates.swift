import Foundation
import Sparkle

/// New versions, through Sparkle: it looks at the feed, says what is new, downloads, checks the signature and
/// installs. Asks first whether to look by itself. Does nothing until the feed and the key are in the Info.plist.
final class Updates {
    static let shared = Updates()

    private let controller: SPUStandardUpdaterController?

    var isConfigured: Bool { controller != nil }

    private init() {
        let info = Bundle.main.infoDictionary
        let feed = info?["SUFeedURL"] as? String ?? "", key = info?["SUPublicEDKey"] as? String ?? ""
        controller = feed.isEmpty || key.isEmpty ? nil
            : SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    func check() {
        controller?.checkForUpdates(nil)
    }
}
