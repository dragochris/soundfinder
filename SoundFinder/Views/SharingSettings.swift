import AppKit
import SwiftUI

/// Settings ▸ Sharing: share libraries with friends while SoundFinder is open. They see and listen to the libraries
/// ticked here (with your tags, categories and the lists ticked), download where allowed, and change nothing.
struct SharingSettings: View {
    @Environment(\.library) private var library
    @State private var inviteName = ""
    @State private var lastCode: String?
    @State private var address = ""
    @State private var portText = ""

    private var addresses: (tailscale: [String], home: [String]) { ShareNetwork.localAddresses() }

    private func update(_ change: (inout ShareSettings) -> Void) {
        var settings = library.shareSettings
        change(&settings)
        library.applySharing(settings)
    }

    var body: some View {
        let settings = library.shareSettings
        Form {
            Section {
                Toggle("Share my library with friends", isOn: Binding(get: { settings.isOn }, set: { on in update { $0.isOn = on } }))
                TextField("Name they see", text: Binding(get: { settings.name }, set: { name in update { $0.name = name } }))
                if let problem = library.shareProblem {
                    Text(problem).font(.caption).foregroundStyle(.red)
                } else if settings.isOn {
                    Text("Sharing while SoundFinder is open, on port \(String(settings.port)).").font(.caption).foregroundStyle(.secondary)
                }
                Text("Only Tailscale and your home network can connect, never the open internet. Install Tailscale (tailscale.com, free) on both Macs to share outside home: it also encrypts what travels. Do not open the port on your router.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Libraries") {
                if library.libraries.isEmpty { Text("No libraries yet").foregroundStyle(.secondary) }
                ForEach(library.libraries) { info in
                    HStack {
                        Toggle(info.name, isOn: Binding(
                            get: { settings.libraries.contains(info.key) },
                            set: { on in update { if on { $0.libraries.insert(info.key) } else { $0.libraries.remove(info.key); $0.downloadable.remove(info.key) } } }))
                        Spacer()
                        Toggle("Downloads", isOn: Binding(
                            get: { settings.downloadable.contains(info.key) },
                            set: { on in update { if on { $0.downloadable.insert(info.key) } else { $0.downloadable.remove(info.key) } } }))
                            .disabled(!settings.libraries.contains(info.key))
                            .help(Text("Friends can also keep the files of this library, not only listen to them"))
                    }
                }
            }
            if !library.playlists.isEmpty {
                Section("Lists") {
                    ForEach(library.playlists) { list in
                        Toggle(list.name, isOn: Binding(
                            get: { settings.lists.contains(list.id) },
                            set: { on in update { if on { $0.lists.insert(list.id) } else { $0.lists.remove(list.id) } } }))
                    }
                    Text("A shared list shows only its sounds in shared libraries.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Invitations") {
                Picker("Address in the code", selection: $address) {
                    ForEach(addresses.tailscale, id: \.self) { Text("\($0) · Tailscale").tag($0) }
                    ForEach(addresses.home, id: \.self) { Text("\($0) · home network").tag($0) }
                    if addresses.tailscale.isEmpty && addresses.home.isEmpty { Text("127.0.0.1 · this Mac only").tag("127.0.0.1") }
                }
                if addresses.tailscale.isEmpty {
                    Text("Tailscale is not running on this Mac: the code will only work at home.").font(.caption).foregroundStyle(.orange)
                }
                ForEach(settings.invites) { invite in
                    HStack {
                        Text(invite.name)
                        Text(invite.created.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Copy Code") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(library.shareCode(for: invite, host: address), forType: .string)
                        }
                        Button("Revoke", role: .destructive) { library.revokeShareInvite(invite) }
                    }
                }
                HStack {
                    TextField("Friend's name", text: $inviteName)
                    Button("New Invitation") {
                        lastCode = library.newShareInvite(name: inviteName, host: address)
                        inviteName = ""
                    }
                    .disabled(!settings.isOn)
                }
                if let lastCode {
                    Text("Copied. Send it to your friend; in SoundFinder they choose Online ▸ Connect to a Shared Library… and paste it.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(lastCode).font(.caption.monospaced()).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                }
                HStack {
                    Text("Port")
                    TextField("", text: $portText).frame(width: 70)
                        .onSubmit { if let port = UInt16(portText), port > 1024 { update { $0.port = port } } }
                    Text("Change it only if another app uses \(String(ShareSettings.defaultPort)).").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minHeight: 480)
        .onAppear {
            address = addresses.tailscale.first ?? addresses.home.first ?? "127.0.0.1"
            portText = String(settings.port)
        }
    }
}
