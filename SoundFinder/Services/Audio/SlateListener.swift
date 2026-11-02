import Foundation
import Speech

/// Listens to the first seconds of a recording for a spoken slate ("door, wood, take three") with Apple's speech
/// recognition, on the Mac only (nothing is sent anywhere). What it hears is a proposal for the sound's name.
nonisolated enum SlateListener {
    static let seconds = 10.0

    enum Failure: LocalizedError {
        case notAllowed, notAvailable
        var errorDescription: String? {
            switch self {
            case .notAllowed: return String(localized: "Speech recognition is not allowed: System Settings ▸ Privacy & Security ▸ Speech Recognition.")
            case .notAvailable: return String(localized: "Speech recognition on this Mac is not available for this language.")
            }
        }
    }

    static func authorize() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return true }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    /// What is said in the first `seconds` of the file ("" when nothing is heard). In the Mac's language.
    static func listen(to url: URL, locale: Locale = .current) async throws -> String {
        guard await authorize() else { throw Failure.notAllowed }
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { throw Failure.notAvailable }
        // only the start: a copy of the first seconds
        let start = try await SpatialRenderer.renderEdit(source: url, recipe: EditRecipe(end: seconds))
        let request = SFSpeechURLRecognitionRequest(url: start)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        return try await withCheckedThrowingContinuation { continuation in
            let once = ShareNetwork.Once()
            recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    once.run { continuation.resume(returning: result.bestTranscription.formattedString) }
                } else if let error {
                    // "no speech detected" is an answer, not a failure
                    once.run { if (error as NSError).code == 1110 { continuation.resume(returning: "") } else { continuation.resume(throwing: error) } }
                }
            }
        }
    }

    /// A file name from a slate: "door wood take 3" → "Door wood take 3" (no characters a file name cannot have).
    static func name(from slate: String) -> String {
        let cleaned = slate.components(separatedBy: CharacterSet(charactersIn: "/:\\\n\t")).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard let first = cleaned.first else { return "" }
        return String(first).uppercased() + cleaned.dropFirst()
    }
}
