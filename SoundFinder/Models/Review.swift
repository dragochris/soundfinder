import Foundation

/// Review: the proposals still to decide, in blocks of the same proposal for one folder or one name prefix
/// ("Type = Music · Drums/Loops · 120 sounds"), so a library is gone through a block at a time.
nonisolated struct ReviewBlock: Identifiable, Hashable, Sendable {
    enum Scope: Hashable, Sendable {
        /// A folder of a scanned folder ('' is the scanned folder itself), its subfolders included.
        case folder(rootID: Int64, path: String)
        /// File names starting with this code and "_" ("ESM_").
        case prefix(String)

        /// How the rules remember it.
        var rule: (scope: String, key: String) {
            switch self {
            case .folder(let rootID, let path): return ("folder", "\(rootID)|\(path)")
            case .prefix(let code): return ("prefix", code)
            }
        }
    }

    let field: SuggestionField
    let value: String
    let scope: Scope
    let suggestionIDs: [Int64]
    let soundIDs: [Int64]
    let averageConfidence: Double
    /// What made the proposals: "folder-names", "listening", "earlier type"…
    let sources: [String]

    var id: String { "\(field.rawValue)|\(value)|\(scope.rule.scope)|\(scope.rule.key)" }
    var count: Int { suggestionIDs.count }
}

/// A decision Review remembers for a folder or a prefix: later proposals there follow it.
nonisolated struct ReviewRule: Hashable, Sendable {
    let field: SuggestionField
    let scope: String
    let key: String
    let value: String
    let accepted: Bool

    /// Whether the rule covers a sound in `folders` of `rootID` named `fileName`.
    func covers(rootID: Int64, folders: String, fileName: String) -> Bool {
        switch scope {
        case "folder":
            let parts = key.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, Int64(parts[0]) == rootID else { return false }
            let path = String(parts[1])
            return path.isEmpty || folders == path || folders.hasPrefix(path + "/")
        case "prefix":
            return SuggestionEngine.prefixCode(inFileName: fileName) == key
        default:
            return false
        }
    }
}
