import AppKit
import SwiftUI

/// Club: the DJ players you will play on. Each track then gets a tick in the Players column when they all play it,
/// and Check for Players looks at the whole list and at the USB sticks connected.
struct PlayersButton: View {
    @Environment(\.library) private var library
    @State private var isOpen = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            Label(title, systemImage: "opticaldiscdrive")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(library.djDevices.isEmpty ? Color.secondary : Color.accentColor)
        .help(Text("The DJ players you will play on: each track gets a tick when they all play it"))
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { PlayersPicker(close: { isOpen = false }) }
    }

    private var title: String {
        switch library.djDevices.count {
        case 0: return String(localized: "Players")
        case 1: return library.djDevices[0].name
        default: return String(localized: "\(library.djDevices.count) Players")
        }
    }
}

private struct PlayersPicker: View {
    @Environment(\.library) private var library
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your DJ players").font(.headline)
            ForEach(["Pioneer DJ", "Denon DJ"], id: \.self) { brand in
                Text(brand).font(.caption).foregroundStyle(.secondary)
                ForEach(DJDevice.all.filter { $0.brand == brand }) { device in
                    Toggle(device.name, isOn: Binding(
                        get: { library.djDevices.contains(device) },
                        set: { library.setDJDevice(device, chosen: $0) }))
                }
            }
            Text("From the makers' manuals, with the latest firmware. Rekordbox or Engine DJ still prepare the stick.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Check for Players…") {
                    close()
                    library.isCheckingPlayers = true
                }
                .disabled(library.djDevices.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}

/// Check for Players: for the tracks listed now, which of your players play them all and why not the others; and
/// whether they read the USB sticks connected (their file system).
struct PlayersCheckSheet: View {
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var sticks: [(name: String, fileSystem: DJDevice.FileSystem?)] = []

    private struct Failing: Identifiable {
        let sound: Sound
        let reasons: String
        var id: Int64 { sound.id }
    }

    var body: some View {
        let sounds = library.sounds
        let failing = sounds.compactMap { sound -> Failing? in
            let failures = DJCompatibility.failures(sound, on: library.djDevices)
            guard !failures.isEmpty else { return nil }
            return Failing(sound: sound, reasons: failures.map {
                "\($0.device.name): \($0.problems.map(DJCompatibility.describe).joined(separator: ", "))"
            }.joined(separator: " · "))
        }
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Check for Players").font(.headline)
                Text(sounds.count == 1 ? "The track listed now" : "The \(ListText.count(sounds.count)) tracks listed now")
                    .font(.callout).foregroundStyle(.secondary)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(library.djDevices) { device in
                        row(device, sounds: sounds)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("Connected disks") {
                VStack(alignment: .leading, spacing: 6) {
                    if sticks.isEmpty {
                        Text("Connect your stick to check that your players read it.").foregroundStyle(.secondary)
                    }
                    ForEach(sticks.indices, id: \.self) { index in
                        stickRow(sticks[index])
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !failing.isEmpty {
                Text(failing.count == 1 ? "1 track does not play everywhere" : "\(ListText.count(failing.count)) tracks do not play everywhere")
                    .font(.subheadline.weight(.semibold))
                List(failing.prefix(500)) { item in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.sound.listName).lineLimit(1)
                        Text(item.reasons).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .frame(minHeight: 160)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 620)
        .task { sticks = Self.connectedSticks() }
    }

    private func row(_ device: DJDevice, sounds: [Sound]) -> some View {
        var counts: [String: Int] = [:]
        var failing = 0
        for sound in sounds {
            let problems = DJCompatibility.problems(format: sound.format, sampleRate: sound.sampleRate, bitDepth: sound.bitDepth, on: device)
            if problems.isEmpty { continue }
            failing += 1
            for problem in problems { counts[DJCompatibility.describe(problem), default: 0] += 1 }
        }
        let reasons = counts.sorted { $0.value > $1.value }.map { "\($0.key) (\(ListText.count($0.value)))" }.joined(separator: ", ")
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: failing == 0 ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(failing == 0 ? .green : .red)
            Text(device.name).fontWeight(.medium)
            Text(failing == 0 ? String(localized: "plays them all")
                 : String(localized: "\(ListText.count(failing)) do not play: \(reasons)"))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private func stickRow(_ stick: (name: String, fileSystem: DJDevice.FileSystem?)) -> some View {
        let unread = library.djDevices.filter { device in stick.fileSystem.map { !device.fileSystems.contains($0) } ?? true }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: unread.isEmpty ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(unread.isEmpty ? .green : .red)
            Text(stick.name).fontWeight(.medium)
            Text(stick.fileSystem?.title ?? String(localized: "unknown file system")).foregroundStyle(.secondary)
            Text(unread.isEmpty ? String(localized: "every player reads it")
                 : String(localized: "not read by \(unread.map(\.name).joined(separator: ", ")). Erased in Disk Utility as MS-DOS (FAT) every player reads it (erasing deletes what is on it)."))
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
    }

    /// The removable or ejectable disks connected, with their file system.
    static func connectedSticks() -> [(name: String, fileSystem: DJDevice.FileSystem?)] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [])
            .filter(RemovableAudio.isRemovable)
            .map { volume in
                let name = (try? volume.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName ?? volume.lastPathComponent
                return (name, DJCompatibility.fileSystem(of: volume))
            }
    }
}
