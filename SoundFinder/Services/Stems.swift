import Foundation

/// Stems (vocals, drums, bass, other) separated by Demucs, which the user installs on their own (it is Python
/// and PyTorch, run on this Mac). SoundFinder runs it on a sound and keeps the four files in its cache: the
/// original is never touched, and the stems can be listened to, shown in Finder or exported.
nonisolated enum Stems {
    static let names = ["vocals", "drums", "bass", "other"]

    static var directory: URL {
        if let custom = ProcessInfo.processInfo.environment["SOUNDFINDER_DATA_DIR"] {
            return URL(fileURLWithPath: custom).appendingPathComponent("Stems", isDirectory: true)
        }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SoundFinder/Stems", isDirectory: true)
    }

    /// Where a sound's stems are kept: by its content when known, so a moved file keeps them.
    static func folder(for sound: Sound) -> URL {
        let key = sound.fingerprint.isEmpty ? sound.path : sound.fingerprint
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return directory.appendingPathComponent(String(hash, radix: 16), isDirectory: true)
    }

    /// The four stems, when they have been made.
    static func existing(for sound: Sound) -> [URL]? {
        let files = names.map { folder(for: sound).appendingPathComponent($0 + ".wav") }
        return files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } ? files : nil
    }

    /// The `demucs` command: the one chosen in Settings, or where pip, pipx and Homebrew put it.
    static func findDemucs(chosen: String? = UserDefaults.standard.string(forKey: Prefs.demucsPath)) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [chosen].compactMap { $0 } + [
            "\(home)/.local/bin/demucs", "/opt/homebrew/bin/demucs", "/usr/local/bin/demucs",
        ] + ((try? FileManager.default.contentsOfDirectory(atPath: "\(home)/Library/Python")) ?? []).map { "\(home)/Library/Python/\($0)/bin/demucs" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Runs Demucs (the htdemucs model) on `source`; `progress` gets 0...1 as it reads Demucs's output.
    static func separate(_ source: URL, into folder: URL, demucs: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("SoundFinderStems-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let process = Process()
        process.executableURL = demucs
        process.arguments = ["-n", "htdemucs", "-o", work.path, source.path]
        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        environment["PATH"] = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", environment["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        process.environment = environment
        let output = Pipe()
        process.standardError = output
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { handle in
            // tqdm writes "  45%|████ …"
            let text = String(decoding: handle.availableData, as: UTF8.self)
            if let range = text.range(of: #"(\d{1,3})%\|"#, options: [.regularExpression, .backwards]),
               let percent = Double(text[range].dropLast(2)) {
                progress(min(percent / 100, 1))
            }
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { finished in
                    output.fileHandleForReading.readabilityHandler = nil
                    if finished.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: StemsError.failed(Int(finished.terminationStatus)))
                    }
                }
                do { try process.run() } catch { continuation.resume(throwing: error) }
            }
        } onCancel: {
            process.terminate()
        }

        // Demucs writes <out>/htdemucs/<track name>/<stem>.wav
        let made = work.appendingPathComponent("htdemucs").appendingPathComponent(source.deletingPathExtension().lastPathComponent)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var stems: [URL] = []
        for name in names {
            let file = made.appendingPathComponent(name + ".wav")
            guard FileManager.default.fileExists(atPath: file.path) else { throw StemsError.missing(name) }
            let destination = folder.appendingPathComponent(name + ".wav")
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: file, to: destination)
            stems.append(destination)
        }
        return stems
    }
}

nonisolated enum StemsError: LocalizedError {
    case failed(Int)
    case missing(String)

    var errorDescription: String? {
        switch self {
        case .failed(let status): return String(localized: "Demucs stopped with an error (\(status)).")
        case .missing(let name): return String(localized: "Demucs did not make the \(name) stem.")
        }
    }
}
