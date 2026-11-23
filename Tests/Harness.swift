import AVFoundation
import Foundation

// Shared by every test file: counting checks, WAV fixtures, temporary folders.

// MARK: - Harness

var checks = 0
var failures = 0

func check(_ condition: Bool, _ message: @autoclosure () -> String, line: Int = #line) {
    checks += 1
    if !condition {
        failures += 1
        print("    line \(line): \(message())")
    }
}

func equal<T: Equatable>(_ actual: T, _ expected: T, _ what: String, line: Int = #line) {
    check(actual == expected, "\(what): expected \(expected), got \(actual)", line: line)
}

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

// MARK: - Fixtures

/// Writes a WAV of pseudo-random noise (mono 16-bit 22.05 kHz unless told otherwise);
/// different seeds give different content.
func writeWAV(
    _ url: URL, seed: Int, frames: Int = 22_050,
    sampleRate: Double = 22_050, channels: Int = 1, bitDepth: Int = 16, float: Bool = false
) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: bitDepth,
        AVLinearPCMIsFloatKey: float, AVLinearPCMIsBigEndianKey: false,
    ]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    var state = UInt32(truncatingIfNeeded: seed) &* 2_654_435_761 &+ 12_345
    for channel in 0..<channels {
        let samples = buffer.floatChannelData![channel]
        for index in 0..<frames {
            state = state &* 1_664_525 &+ 1_013_904_223
            samples[index] = (Float(state >> 16) / 32_768 - 1) / 4
        }
    }
    try file.write(from: buffer)
}

func setModified(_ url: URL, secondsFromNow: Double) throws {
    try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSinceNow: secondsFromNow)], ofItemAtPath: url.path)
}

/// A new empty folder. It is made under ~/Library/Caches, not in $TMPDIR: /var is a symlink that
/// Foundation and FileManager.enumerator spell differently (/var vs /private/var), which would
/// make the paths the scanner stores differ from the ones built here.
func makeTempDirectory(_ prefix: String) throws -> URL {
    let base = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Caches/SoundFinderTests", isDirectory: true)
    let url = base.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath()
}


struct Context {
    let schema: URL
    let schemaV8: URL
    let schemaV9: URL
    let schemaV10: URL
    let schemaV11: URL
    let schemaV12: URL
    let schemaV13: URL
    let schemaV14: URL
    let schemaV15: URL
    let schemaV16: URL
    let schemaV17: URL
    let schemaV18: URL
    let schemaV19: URL
    let schemaV20: URL
    let schemaV21: URL
    let schemaV22: URL
    let schemaV23: URL
    let schemaV24: URL
    let schemaV25: URL
}

typealias TestCase = (String, (Context) async throws -> Void)
