import AVFoundation
import SoundAnalysis

/// Listens to a sound with Apple's built-in sound classifier (it runs on this Mac; nothing leaves it) and says how
/// sure it is that the sound is music, 0...1. Only a few seconds are heard: the start, the middle and near the end.
nonisolated enum MusicDetector {
    /// Stored with each score, so a better way of listening can tell which ones to redo.
    static let version = 1
    /// Proposals are made from this score up.
    static let proposalThreshold = 0.5
    private static let stretchSeconds = 5.0

    /// Nil when the file cannot be read or the classifier is not available.
    static func score(url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return nil }
        let format = file.processingFormat
        let stretch = AVAudioFramePosition(stretchSeconds * format.sampleRate)
        let total = file.length
        let starts: [AVAudioFramePosition] = total <= 3 * stretch
            ? [0] : [0, total / 2 - stretch / 2, max(total - stretch - stretch / 5, 0)]
        let length = min(total, total <= 3 * stretch ? total : stretch)

        let analyzer = SNAudioStreamAnalyzer(format: format)
        let observer = MusicObserver()
        guard (try? analyzer.add(request, withObserver: observer)) != nil,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_192) else { return nil }
        var position: AVAudioFramePosition = 0
        for start in starts {
            file.framePosition = start
            var left = length
            while left > 0 {
                if Task.isCancelled { return nil }
                guard (try? file.read(into: buffer, frameCount: AVAudioFrameCount(min(left, 8_192)))) != nil,
                      buffer.frameLength > 0 else { break }
                analyzer.analyze(buffer, atAudioFramePosition: position)
                position += AVAudioFramePosition(buffer.frameLength)
                left -= AVAudioFramePosition(buffer.frameLength)
            }
        }
        analyzer.completeAnalysis()
        return observer.score
    }
}

/// Collects the classifier's confidence in "music" for each window it heard.
private nonisolated final class MusicObserver: NSObject, SNResultsObserving, @unchecked Sendable {
    private var scores: [Double] = []
    private let lock = NSLock()

    /// The average over the windows (nil when nothing was heard).
    var score: Double? {
        lock.lock(); defer { lock.unlock() }
        return scores.isEmpty ? nil : scores.reduce(0, +) / Double(scores.count)
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        let confidence = result.classification(forIdentifier: "music")?.confidence ?? 0
        lock.lock(); scores.append(confidence); lock.unlock()
    }
}
