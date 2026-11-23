import Accelerate
import AVFoundation
import CoreML
import CryptoKit
import Foundation

/// CLAP (LAION's contrastive language–audio model): one model hears a sound, the other reads a description, and both
/// answer with a point in the same space, so a sound can be found by what it sounds like, from words or from another
/// sound. The two models (about 158 MB) are downloaded only when the person asks for them; everything runs on this
/// Mac. Credits: LAION CLAP (laion/clap-htsat-unfused, Apache 2.0), Core ML conversion by FinDIT-Studio
/// (clapkit-coreml, CC BY 4.0).
nonisolated enum Clap {
    /// Stored with each sound's point; bump when the windows or the model change, so the points are made again.
    static let version = 1
    static let dimension = 512

    // MARK: - Model files

    struct ModelFile: Sendable {
        /// Where it goes inside the model folder.
        let path: String
        let size: Int64
        let sha256: String
        let source: URL
    }

    private static let conversion = "https://huggingface.co/FinDIT-Studio/clapkit-coreml/resolve/02a99c6a8be21da1e9a947499ea503a10c80c4f1/"
    private static let original = "https://huggingface.co/laion/clap-htsat-unfused/resolve/8fa0f1c6d0433df6e97c127f64b2a1d6c0dcda8a/"

    /// The exact files, from fixed versions of the two repositories, checked one by one after the download.
    static let files: [ModelFile] = [
        ("clap_audio_int8.mlmodelc/analytics/coremldata.bin", 243, "4455479a6d65004fe95d582246675cc9167c0b8fb6e0e673ad9db4009c0443de"),
        ("clap_audio_int8.mlmodelc/coremldata.bin", 613, "4bee9628bdf8821a391b32a7d23967c3c6712ae72088a318266583f35743ac33"),
        ("clap_audio_int8.mlmodelc/metadata.json", 2_413, "c5c466395cfb5a58ae9ed6f44e208492c59c6a1a245919928d08d87a8ffcf964"),
        ("clap_audio_int8.mlmodelc/model.mil", 283_003, "1cdbbcc0911e9a9d427119e182dc3efa93d90b7159a614d372d397aff7861bb1"),
        ("clap_audio_int8.mlmodelc/weights/weight.bin", 30_409_920, "b3a37ec5550dcdd6932b314b830275ebcba013748421e1a517760b9afeabafb8"),
        ("clap_text_int8.mlmodelc/analytics/coremldata.bin", 243, "b914a93d50ae8336aad0977e28c4c1f84dccc39f7845fcd1660c43d565ca6fb7"),
        ("clap_text_int8.mlmodelc/coremldata.bin", 617, "95bc733c2b0d3d2fa64edf548f77a50f344c020cce382a0b96c46477ad4a0b84"),
        ("clap_text_int8.mlmodelc/metadata.json", 2_777, "0ed552101f045f5864c9d7212bffe09b478a2c1e8c39ec1d2732f95d206ee1df"),
        ("clap_text_int8.mlmodelc/model.mil", 199_960, "0cc3ccdcf48e622a4701fa44e4c2096f0bead887461cb400e2b4af4e5641c2ee"),
        ("clap_text_int8.mlmodelc/weights/weight.bin", 125_746_688, "f181a595cefce402335499c32ea2f9727ef334afea9c592a2eabebb4172350a0"),
    ].map { ModelFile(path: $0.0, size: $0.1, sha256: $0.2, source: URL(string: conversion + $0.0)!) } + [
        ("vocab.json", 798_293, "ed19656ea1707df69134c4af35c8ceda2cc9860bf2c3495026153a133670ab5e"),
        ("merges.txt", 456_356, "fe36cab26d4f4421ed725e10a2e9ddb7f799449c603a96e7f29b5a3c82a95862"),
    ].map { ModelFile(path: "tokenizer/" + $0.0, size: $0.1, sha256: $0.2, source: URL(string: original + $0.0)!) }

    static var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }

    /// Next to the default catalogue: `~/Library/Application Support/SoundFinder/Models/CLAP`.
    static var folder: URL {
        let base = (try? AppPaths.databaseURL().deletingLastPathComponent())
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Models/CLAP", isDirectory: true)
    }

    /// Every file is there with its size (the checksums were checked when they were put there).
    static func isInstalled(in folder: URL = folder, files: [ModelFile] = files) -> Bool {
        files.allSatisfy {
            let size = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent($0.path).path))?[.size] as? Int64
            return size == $0.size
        }
    }

    enum InstallError: LocalizedError {
        case checksum(String)
        var errorDescription: String? {
            switch self {
            case .checksum(let name): return String(localized: "The downloaded file “\(name)” is not the expected one, so it was thrown away.")
            }
        }
    }

    /// Downloads the files into a folder beside `folder`, checks each one, then puts the folder in place, so a
    /// download that stops halfway never leaves a broken model. `progress` gets 0...1. Files already downloaded and
    /// checked by an earlier attempt are kept.
    static func install(files: [ModelFile] = files, into folder: URL = folder,
                        progress: @escaping @Sendable (Double) -> Void) async throws {
        let manager = FileManager.default
        let staging = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + ".partial", isDirectory: true)
        let total = Double(max(files.reduce(0) { $0 + $1.size }, 1))
        var done: Int64 = 0
        for file in files {
            try Task.checkCancellation()
            let destination = staging.appendingPathComponent(file.path)
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? sha256(of: destination)) != file.sha256 {
                try? manager.removeItem(at: destination)
                let before = done
                try await Fetcher.fetch(file.source, to: destination) { written in
                    progress(Double(before + min(written, file.size)) / total)
                }
                guard try sha256(of: destination) == file.sha256 else {
                    try? manager.removeItem(at: destination)
                    throw InstallError.checksum((file.path as NSString).lastPathComponent)
                }
            }
            done += file.size
            progress(Double(done) / total)
        }
        try? manager.removeItem(at: folder)
        try manager.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.moveItem(at: staging, to: folder)
    }

    static func remove(folder: URL = folder) {
        try? FileManager.default.removeItem(at: folder)
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Reading a sound

    /// What the audio model hears of a file, at 48 kHz mono: the first 10 s past any silence at the start, plus the
    /// last 10 s for a sound over 15 s, plus the middle 10 s for one over 30 s. Nil when the file cannot be read.
    static func windows(url: URL) -> [[Float]]? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let rate = file.processingFormat.sampleRate
        guard rate > 0 else { return nil }
        let total = Int(file.length), window = Int(10 * rate)
        let opening = MusicAnalyzer.readMono(file, from: 0, count: min(total, 2 * window))
        guard !opening.isEmpty else { return nil }
        let start = opening.firstIndex { abs($0) > 0.001 } ?? 0
        var parts = [Array(opening[start...].prefix(window))]
        if total > 3 * window { parts.append(MusicAnalyzer.readMono(file, from: (total - window) / 2, count: window)) }
        if total > window * 3 / 2 { parts.append(MusicAnalyzer.readMono(file, from: total - window, count: window)) }
        return parts.filter { !$0.isEmpty }.map { resample($0, from: rate) }
    }

    /// Mono samples at another rate, to 48 kHz.
    static func resample(_ samples: [Float], from rate: Double) -> [Float] {
        guard rate != ClapMel.sampleRate, !samples.isEmpty,
              let source = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let target = AVAudioFormat(standardFormatWithSampleRate: ClapMel.sampleRate, channels: 1),
              let converter = AVAudioConverter(from: source, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)),
              let output = AVAudioPCMBuffer(
                pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(samples.count) * ClapMel.sampleRate / rate) + 4_096)
        else { return samples }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        var given = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if given {
                status.pointee = .endOfStream
                return nil
            }
            given = true
            status.pointee = .haveData
            return input
        }
        guard error == nil else { return [] }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }

    // MARK: - Points

    static func normalized(_ values: [Float]) -> [Float]? {
        let length = values.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard length > 0, length.isFinite else { return nil }
        return values.map { $0 / length }
    }

    /// A point in 516 bytes: its largest value's size, then the 512 values as 8-bit steps of it.
    static func data(from vector: [Float]) -> Data {
        let scale = max(vector.map(abs).max() ?? 0, 1e-12) / 127
        var data = withUnsafeBytes(of: scale) { Data($0) }
        data.append(contentsOf: vector.map { UInt8(bitPattern: Int8(max(min(($0 / scale).rounded(), 127), -127))) })
        return data
    }

    static func vector(from data: Data) -> [Float]? {
        guard data.count == 4 + dimension else { return nil }
        let scale = data.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
        return data.dropFirst(4).map { Float(Int8(bitPattern: $0)) * scale }
    }
}

/// Downloads one file to a place, telling how many bytes have arrived.
private nonisolated final class Fetcher: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let written: @Sendable (Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var moveError: Error?

    private init(destination: URL, written: @escaping @Sendable (Int64) -> Void) {
        self.destination = destination
        self.written = written
    }

    static func fetch(_ source: URL, to destination: URL, written: @escaping @Sendable (Int64) -> Void) async throws {
        let fetcher = Fetcher(destination: destination, written: written)
        let session = URLSession(configuration: .ephemeral, delegate: fetcher, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: source)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                fetcher.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        written(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // the file is gone when this returns: move it now
        if let status = (downloadTask.response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
            moveError = URLError(.badServerResponse)
            return
        }
        do { try FileManager.default.moveItem(at: location, to: destination) } catch { moveError = error }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        continuation?.resume(with: (error ?? moveError).map { .failure($0) } ?? .success(()))
        continuation = nil
    }
}

/// The two models, loaded when first needed (a few seconds each) and then kept until released. One prediction at a
/// time per model; reading and preparing files can run on several threads.
nonisolated final class ClapEngine: @unchecked Sendable {
    private let folder: URL
    private let audioLock = NSLock(), textLock = NSLock()
    private var audioModel: MLModel?
    private var textModel: MLModel?
    private var tokenizer: ClapTokenizer?

    init(folder: URL = Clap.folder) {
        self.folder = folder
    }

    /// Loads the audio model now, so that a broken installation is found once instead of on every sound.
    func prepareAudio() throws {
        audioLock.lock(); defer { audioLock.unlock() }
        if audioModel == nil { audioModel = try MLModel(contentsOf: folder.appendingPathComponent("clap_audio_int8.mlmodelc")) }
    }

    /// The point for what a sound file sounds like: the average of its windows' points. Nil when it cannot be read.
    func vector(forSoundAt url: URL) -> [Float]? {
        guard let windows = Clap.windows(url: url), !windows.isEmpty else { return nil }
        var sum = [Float](repeating: 0, count: Clap.dimension)
        for window in windows {
            guard let point = try? vector(forPicture: ClapMel.picture(window)) else { return nil }
            for index in sum.indices { sum[index] += point[index] }
        }
        return Clap.normalized(sum)
    }

    func vector(forPicture picture: [Float]) throws -> [Float]? {
        try prepareAudio()
        let array = try MLMultiArray(shape: [1, 1, NSNumber(value: ClapMel.frames), NSNumber(value: ClapMel.bands)], dataType: .float32)
        picture.withUnsafeBufferPointer {
            array.dataPointer.bindMemory(to: Float.self, capacity: picture.count).update(from: $0.baseAddress!, count: picture.count)
        }
        audioLock.lock(); defer { audioLock.unlock() }
        let output = try audioModel!.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input_features": array]))
        return output.featureValue(for: "audio_embeds")?.multiArrayValue.flatMap(Self.values).flatMap(Clap.normalized)
    }

    /// The point for a description, in English ("rain on a tin roof").
    func vector(forText text: String) throws -> [Float]? {
        textLock.lock(); defer { textLock.unlock() }
        if textModel == nil {
            textModel = try MLModel(contentsOf: folder.appendingPathComponent("clap_text_int8.mlmodelc"))
            tokenizer = try ClapTokenizer(vocabulary: folder.appendingPathComponent("tokenizer/vocab.json"),
                                          merges: folder.appendingPathComponent("tokenizer/merges.txt"))
        }
        let (ids, mask) = tokenizer!.encode("This is a sound of \(text).")
        let idArray = try MLMultiArray(shape: [1, NSNumber(value: ClapTokenizer.length)], dataType: .int32)
        let maskArray = try MLMultiArray(shape: [1, NSNumber(value: ClapTokenizer.length)], dataType: .int32)
        for index in 0..<ClapTokenizer.length {
            idArray[index] = NSNumber(value: ids[index])
            maskArray[index] = NSNumber(value: mask[index])
        }
        let output = try textModel!.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input_ids": idArray, "attention_mask": maskArray]))
        return output.featureValue(for: "text_embeds")?.multiArrayValue.flatMap(Self.values).flatMap(Clap.normalized)
    }

    private static func values(_ array: MLMultiArray) -> [Float]? {
        guard array.count == Clap.dimension else { return nil }
        return (0..<array.count).map { array[$0].floatValue }
    }
}

/// Every analysed sound's point, compact (516 bytes each: about 50 MB for 100 000 sounds), for comparing one point
/// with all of them at once.
nonisolated struct ClapIndex: Sendable {
    private let ids: [Int64]
    private let codes: [Int8]
    private let scales: [Float]

    var count: Int { ids.count }

    init(entries: [(id: Int64, data: Data)]) {
        var ids: [Int64] = [], codes: [Int8] = [], scales: [Float] = []
        ids.reserveCapacity(entries.count)
        codes.reserveCapacity(entries.count * Clap.dimension)
        for entry in entries where entry.data.count == 4 + Clap.dimension {
            ids.append(entry.id)
            scales.append(entry.data.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: Float.self) })
            codes.append(contentsOf: entry.data.dropFirst(4).map { Int8(bitPattern: $0) })
        }
        self.ids = ids
        self.codes = codes
        self.scales = scales
    }

    /// How close each sound is to `point` (cosine, −1...1).
    func scores(_ point: [Float]) -> [Int64: Float] {
        guard point.count == Clap.dimension, !ids.isEmpty else { return [:] }
        var result = [Int64: Float](minimumCapacity: ids.count)
        let chunk = 2_048
        var floats = [Float](repeating: 0, count: chunk * Clap.dimension)
        var products = [Float](repeating: 0, count: chunk)
        for first in stride(from: 0, to: ids.count, by: chunk) {
            let rows = min(chunk, ids.count - first)
            let slice = codes[(first * Clap.dimension)..<((first + rows) * Clap.dimension)]
            floats.withUnsafeMutableBufferPointer { buffer in
                var part = UnsafeMutableBufferPointer(rebasing: buffer[0..<(rows * Clap.dimension)])
                vDSP.convertElements(of: slice, to: &part)
            }
            vDSP_mmul(floats, 1, point, 1, &products, 1, vDSP_Length(rows), 1, vDSP_Length(Clap.dimension))
            for row in 0..<rows { result[ids[first + row]] = products[row] * scales[first + row] }
        }
        return result
    }
}
