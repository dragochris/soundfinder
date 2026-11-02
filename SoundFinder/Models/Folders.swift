import Foundation

// The folders of the scanned roots as the sidebar shows them: a tree with counts, the kind of volume, and what
// the user gave a folder (a type, a name, an icon).

/// What the user set on a folder ('' is the scanned folder itself).
nonisolated struct FolderEntry: Hashable, Sendable {
    let rootID: Int64
    let path: String
    var kind: SoundKind?
    var displayName: String
    var icon: String
}

/// Visible sounds directly inside one folder.
nonisolated struct FolderCount: Hashable, Sendable {
    let rootID: Int64
    let path: String
    let count: Int
}

/// Where a scanned folder lives, for its icon.
nonisolated enum VolumeKind: String, Sendable {
    case local, external, network, cloud, unavailable

    var symbol: String {
        switch self {
        case .local: return "internaldrive"
        case .external: return "externaldrive"
        case .network: return "server.rack"
        case .cloud: return "icloud"
        case .unavailable: return "externaldrive.badge.xmark"
        }
    }

    var title: String {
        switch self {
        case .local: return String(localized: "On this Mac")
        case .external: return String(localized: "On an external disk")
        case .network: return String(localized: "On a network volume")
        case .cloud: return String(localized: "In a cloud drive")
        case .unavailable: return String(localized: "Not reachable")
        }
    }

    static func of(path: String) -> VolumeKind {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return .unavailable }
        if CloudFiles.provider(of: path) != nil { return .cloud }
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey])
        if values?.volumeIsLocal == false { return .network }
        if values?.volumeIsInternal == false { return .external }
        return .local
    }
}

/// A folder in the sidebar's tree. `count` covers it and everything inside.
nonisolated struct FolderNode: Identifiable, Hashable, Sendable {
    let rootID: Int64
    /// Relative to the root; '' is the root.
    let path: String
    let name: String
    var count: Int
    var children: [FolderNode]?

    var id: String { "\(rootID)|\(path)" }
    var filter: FolderFilter { FolderFilter(rootID: rootID, path: path) }
    /// First level under the root: what the app calls a library.
    var isLibrary: Bool { !path.isEmpty && !path.contains("/") }

    /// The tree of one root from the counts of the folders that hold sounds directly.
    static func tree(rootID: Int64, rootPath: String, counts: [FolderCount]) -> FolderNode {
        final class Box {
            let path: String
            var count = 0
            var children: [String: Box] = [:]
            init(_ path: String) { self.path = path }
        }
        let root = Box("")
        for entry in counts where entry.rootID == rootID {
            root.count += entry.count
            var node = root
            var path = ""
            for part in entry.path.split(separator: "/") {
                path = path.isEmpty ? String(part) : path + "/" + part
                if node.children[String(part)] == nil { node.children[String(part)] = Box(path) }
                node = node.children[String(part)]!
                node.count += entry.count
            }
        }
        func make(_ box: Box, name: String) -> FolderNode {
            let kids = box.children
                .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
                .map { make($0.value, name: $0.key) }
            return FolderNode(rootID: rootID, path: box.path, name: name, count: box.count, children: kids.isEmpty ? nil : kids)
        }
        return make(root, name: (rootPath as NSString).lastPathComponent)
    }
}
