import AVFoundation
import SoundAnalysis

/// Listens to a sample with Apple's built-in sound classifier (on this Mac; nothing leaves it) and says which
/// instrument it hears most surely, with how sure it is. Up to the first 10 seconds are heard: samples are short.
nonisolated enum InstrumentDetector {
    /// Stored on each sound it listened to, so a better way of listening can tell which ones to redo.
    static let version = 2
    /// Below this the classifier is not sure enough to propose anything.
    static let threshold = 0.3
    private static let seconds = 10.0

    /// Nil when the file cannot be read; `instrument` nil when nothing it knows is heard.
    static func listen(url: URL) -> (instrument: Instrument?, confidence: Double)? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return nil }
        let format = file.processingFormat
        let analyzer = SNAudioStreamAnalyzer(format: format)
        let observer = InstrumentObserver()
        guard (try? analyzer.add(request, withObserver: observer)) != nil,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_192) else { return nil }
        var left = min(file.length, AVAudioFramePosition(seconds * format.sampleRate))
        var position: AVAudioFramePosition = 0
        while left > 0 {
            if Task.isCancelled { return nil }
            guard (try? file.read(into: buffer, frameCount: AVAudioFrameCount(min(left, 8_192)))) != nil, buffer.frameLength > 0 else { break }
            analyzer.analyze(buffer, atAudioFramePosition: position)
            position += AVAudioFramePosition(buffer.frameLength)
            left -= AVAudioFramePosition(buffer.frameLength)
        }
        analyzer.completeAnalysis()
        return observer.best(threshold: threshold)
    }
}

/// Adds up the classifier's confidence in each instrument over the windows it heard.
private nonisolated final class InstrumentObserver: NSObject, SNResultsObserving, @unchecked Sendable {
    private var totals: [Instrument: Double] = [:]
    private var windows = 0
    private let lock = NSLock()

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        var best: [Instrument: Double] = [:]
        for classification in result.classifications {
            guard let instrument = Instrument.classifierLabels[classification.identifier] else { continue }
            best[instrument] = max(best[instrument] ?? 0, classification.confidence)
        }
        lock.lock()
        windows += 1
        for (instrument, confidence) in best { totals[instrument, default: 0] += confidence }
        lock.unlock()
    }

    /// The instrument heard most surely on average, when it reaches `threshold`.
    func best(threshold: Double) -> (instrument: Instrument?, confidence: Double) {
        lock.lock(); defer { lock.unlock() }
        guard windows > 0, let top = totals.max(by: { $0.value < $1.value }) else { return (nil, 0) }
        let average = top.value / Double(windows)
        return average >= threshold ? (top.key, average) : (nil, average)
    }
}
