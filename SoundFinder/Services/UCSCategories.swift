import Foundation

/// The Universal Category System list (CatID, category, subcategory), when the user has imported it.
/// Nothing is bundled: the list is published by its authors and the user chooses to add it
/// (Settings ▸ Categories ▸ Import UCS list…). Without it, no UCS proposal is ever made.
nonisolated enum UCSCategories {
    nonisolated struct Entry: Hashable, Sendable {
        let catID: String
        let category: String
        let subcategory: String
        var label: String { subcategory.isEmpty ? category : "\(category) – \(subcategory)" }
    }

    /// Where the imported list is kept.
    static var fileURL: URL {
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("SoundFinder/UCS.csv")
    }

    nonisolated(unsafe) private static var cache: [String: Entry]?

    static var entries: [String: Entry] {
        if let cache { return cache }
        let loaded = (try? String(contentsOf: fileURL, encoding: .utf8)).map(parse) ?? [:]
        cache = loaded
        return loaded
    }

    static func reload() { cache = nil }

    static func label(for catID: String) -> String? {
        entries[catID.uppercased()]?.label
    }

    /// Reads a UCS spreadsheet saved as CSV: any row with a CatID column, a Category and a
    /// SubCategory column (header names as in the official file; order does not matter).
    static func parse(_ text: String) -> [String: Entry] {
        let rows = text.split(whereSeparator: \.isNewline).map { splitCSV(String($0)) }
        guard let header = rows.first?.map({ $0.lowercased().trimmingCharacters(in: .whitespaces) }),
              let idColumn = header.firstIndex(where: { $0 == "catid" || $0 == "cat id" }) else { return [:] }
        let categoryColumn = header.firstIndex { $0 == "category" }
        let subColumn = header.firstIndex { $0 == "subcategory" || $0 == "sub category" }
        var result: [String: Entry] = [:]
        for row in rows.dropFirst() where row.count > idColumn {
            let id = row[idColumn].trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty else { continue }
            let category = categoryColumn.flatMap { $0 < row.count ? row[$0] : nil } ?? ""
            let sub = subColumn.flatMap { $0 < row.count ? row[$0] : nil } ?? ""
            result[id.uppercased()] = Entry(
                catID: id, category: category.trimmingCharacters(in: .whitespaces),
                subcategory: sub.trimmingCharacters(in: .whitespaces))
        }
        return result
    }

    /// The CatID a UCS-style file name starts with ("DOORWood_Heavy slam_…"), if it is in the list.
    static func catID(inFileName name: String, entries: [String: Entry] = entries) -> String? {
        let stem = (name as NSString).deletingPathExtension
        guard let first = stem.split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == " " }).first else { return nil }
        let candidate = String(first).uppercased()
        return entries[candidate].map(\.catID)
    }

    private static func splitCSV(_ line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var quoted = false
        for character in line {
            if character == "\"" {
                quoted.toggle()
            } else if (character == "," || character == ";") && !quoted {
                fields.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        fields.append(current)
        return fields
    }
}
