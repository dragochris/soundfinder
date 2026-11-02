import AppKit
import Foundation

extension LibraryViewModel {
    /// The catalogue's sharing choices; the server starts when sharing is on.
    func loadSharing() {
        guard let catalogueURL else { return }
        var settings = ShareSettings.load(catalogue: catalogueURL.path)
        if settings.name.isEmpty { settings.name = String(localized: "\(NSFullUserName())'s sounds") }
        shareServer.onEvent = { [weak self] text in
            Task { @MainActor [weak self] in self?.record("sharing", text) }
        }
        applySharing(settings)
    }

    /// Keeps the choices and starts, updates or stops the server to match.
    func applySharing(_ settings: ShareSettings) {
        guard let catalogueURL else { return }
        var settings = settings
        settings.catalogue = catalogueURL.path
        let restart = settings.isOn && (!shareServer.isRunning || settings.port != shareSettings.port)
        shareSettings = settings
        settings.save()
        shareProblem = nil
        if !settings.isOn {
            shareServer.stop()
        } else if restart {
            do {
                try shareServer.start(catalogue: catalogueURL, settings: settings)
            } catch {
                shareServer.stop()
                shareProblem = String(localized: "Sharing could not start on port \(settings.port): \(error.localizedDescription)")
            }
        } else {
            shareServer.settings = settings
        }
    }

    /// A new invitation: the code to send to the friend (also put on the clipboard).
    @discardableResult
    func newShareInvite(name: String, host: String) -> String {
        var settings = shareSettings
        let invite = ShareInvite(name: name.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "Friend") : name)
        settings.invites.append(invite)
        applySharing(settings)
        record("sharing", String(localized: "Invited \(invite.name) to the shared library"))
        let code = shareCode(for: invite, host: host)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        return code
    }

    func shareCode(for invite: ShareInvite, host: String) -> String {
        ShareCode(host: host, port: shareSettings.port, token: invite.token, name: shareSettings.name).text
    }

    func revokeShareInvite(_ invite: ShareInvite) {
        var settings = shareSettings
        settings.invites.removeAll { $0.id == invite.id }
        applySharing(settings)
        record("sharing", String(localized: "Revoked the invitation of \(invite.name)"))
    }

    /// Adds a friend's shared library under Online from their code.
    @discardableResult
    func connectSharedLibrary(code text: String) -> Bool {
        guard let code = ShareCode(text: text) else { return false }
        var online = OnlineLibrary(name: code.name, url: URL(string: "soundfinder-share://\(code.host)")!)
        online.share = code.text
        saveOnlineLibrary(online)
        return true
    }
}
