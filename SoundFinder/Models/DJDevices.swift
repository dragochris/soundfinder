import Foundation

/// A DJ player or all-in-one that plays files from a USB stick, and what it reads, from its maker's documents:
/// Pioneer DJ / AlphaTheta user manuals (formats, sample rates, bit depths; gathered in
/// github.com/joeselway/Pioneer-DJ-File-Formats and checked against pioneerdj.com's CDJ-3000 and CDJ-2000NXS2
/// specifications) and rekordbox's USB export page (file systems: exFAT only on the CDJ-3000, OPUS-QUAD, XDJ-XZ and
/// XDJ-RX3 among these); Denon DJ's SC6000 / SC5000 Engine user guide (formats; exFAT and FAT32) and its support
/// article on HFS+ (SC6000 and SC6000M only). Firmware can change these: the newest firmware is assumed.
nonisolated struct DJDevice: Identifiable, Hashable, Sendable {
    enum Codec: String, CaseIterable, Sendable {
        case mp3, aac, wav, aiff, flac, alac

        var title: String {
            switch self {
            case .mp3: return "MP3"
            case .aac: return "AAC"
            case .wav: return "WAV"
            case .aiff: return "AIFF"
            case .flac: return "FLAC"
            case .alac: return String(localized: "Apple Lossless")
            }
        }

        var isLossless: Bool { [.wav, .aiff, .flac, .alac].contains(self) }
    }

    enum FileSystem: String, Sendable {
        case fat, exfat, hfs, apfs, ntfs

        /// From the volume's type name as macOS gives it ("msdos", "exfat", "hfs", "apfs", "ntfs").
        init?(volumeType: String) {
            switch volumeType.lowercased() {
            case "msdos": self = .fat
            case "exfat": self = .exfat
            case "hfs": self = .hfs
            case "apfs": self = .apfs
            case "ntfs": self = .ntfs
            default: return nil
            }
        }

        var title: String {
            switch self {
            case .fat: return "FAT32"
            case .exfat: return "exFAT"
            case .hfs: return String(localized: "Mac OS Extended (HFS+)")
            case .apfs: return "APFS"
            case .ntfs: return "NTFS"
            }
        }
    }

    let id: String
    let brand: String
    let name: String
    let codecs: Set<Codec>
    /// Sample rates (Hz) of WAV, AIFF, FLAC and Apple Lossless.
    let losslessRates: Set<Int>
    /// Bit depths of the same.
    let losslessBits: Set<Int>
    /// The highest sample rate of MP3 and AAC.
    let lossyMaxRate: Int
    let fileSystems: Set<FileSystem>

    private static let upTo48 = Set([44_100, 48_000]), upTo96 = Set([44_100, 48_000, 88_200, 96_000])
    private static let upTo192 = Set([44_100, 48_000, 88_200, 96_000, 176_400, 192_000])
    private static let classic: Set<Codec> = [.mp3, .aac, .wav, .aiff], everyCodec = Set(Codec.allCases)

    private static func pioneer(_ id: String, _ name: String, _ codecs: Set<Codec>, _ rates: Set<Int>, exFAT: Bool = false) -> DJDevice {
        DJDevice(id: id, brand: "Pioneer DJ", name: name, codecs: codecs, losslessRates: rates, losslessBits: [16, 24],
                 lossyMaxRate: 48_000, fileSystems: exFAT ? [.fat, .exfat, .hfs] : [.fat, .hfs])
    }

    /// In the order they are offered.
    static let all: [DJDevice] = [
        pioneer("cdj-3000", "CDJ-3000", everyCodec, upTo96, exFAT: true),
        pioneer("cdj-2000nxs2", "CDJ-2000NXS2", everyCodec, upTo96),
        pioneer("cdj-2000nxs", "CDJ-2000NXS", classic, upTo48),
        pioneer("cdj-900nxs", "CDJ-900NXS", classic, upTo48),
        pioneer("cdj-2000", "CDJ-2000", classic, upTo48),
        pioneer("cdj-900", "CDJ-900", classic, upTo48),
        pioneer("xdj-1000mk2", "XDJ-1000MK2", everyCodec, upTo48),
        pioneer("xdj-1000", "XDJ-1000", classic, upTo48),
        pioneer("xdj-700", "XDJ-700", classic, upTo48),
        pioneer("opus-quad", "OPUS-QUAD", everyCodec, upTo96, exFAT: true),
        pioneer("xdj-xz", "XDJ-XZ", classic.union([.flac]), upTo48, exFAT: true),
        pioneer("xdj-rx3", "XDJ-RX3", classic.union([.flac]), upTo48, exFAT: true),
        pioneer("xdj-rx2", "XDJ-RX2", classic, upTo48),
        pioneer("xdj-rr", "XDJ-RR", classic, upTo48),
        pioneer("xdj-rx", "XDJ-RX", classic, upTo48),
        DJDevice(id: "sc6000", brand: "Denon DJ", name: "SC6000 / SC6000M", codecs: everyCodec, losslessRates: upTo192,
                 losslessBits: [16, 24, 32], lossyMaxRate: 48_000, fileSystems: [.fat, .exfat, .hfs]),
        DJDevice(id: "engine", brand: "Denon DJ", name: "SC5000 / SC5000M, Prime 4, Prime 2, Prime Go", codecs: everyCodec,
                 losslessRates: upTo192, losslessBits: [16, 24, 32], lossyMaxRate: 48_000, fileSystems: [.fat, .exfat]),
    ]

    static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    /// The players kept as "id,id" (unknown ids left out), in the order they are offered.
    static func chosen(from text: String) -> [DJDevice] {
        let ids = Set(text.split(separator: ",").map(String.init))
        return all.filter { ids.contains($0.id) }
    }
}

/// Whether a track plays on a player: its format, sample rate and bit depth against the player's manual.
nonisolated enum DJCompatibility {
    enum Problem: Hashable, Sendable {
        case format(DJDevice.Codec)
        case unknownFormat(String)
        case sampleRate(Int)
        case bitDepth(Int)
    }

    /// An m4a with a bit depth is Apple Lossless, without one AAC.
    static func codec(format: String, bitDepth: Int?) -> DJDevice.Codec? {
        switch format.lowercased() {
        case "mp3": return .mp3
        case "m4a", "mp4", "aac": return bitDepth == nil ? .aac : .alac
        case "wav", "wave": return .wav
        case "aif", "aiff": return .aiff
        case "flac": return .flac
        default: return nil
        }
    }

    /// What keeps it from playing; empty when it plays, or when what is not known (a rate not read yet) is all.
    static func problems(format: String, sampleRate: Double?, bitDepth: Int?, on device: DJDevice) -> [Problem] {
        guard let codec = codec(format: format, bitDepth: bitDepth) else { return [.unknownFormat(format.uppercased())] }
        guard device.codecs.contains(codec) else { return [.format(codec)] }
        var problems: [Problem] = []
        let rate = sampleRate.map { Int($0.rounded()) }
        if codec.isLossless {
            if let rate, !device.losslessRates.contains(rate) { problems.append(.sampleRate(rate)) }
            if let bitDepth, !device.losslessBits.contains(bitDepth) { problems.append(.bitDepth(bitDepth)) }
        } else if let rate, rate > device.lossyMaxRate {
            problems.append(.sampleRate(rate))
        }
        return problems
    }

    /// The players among `devices` that cannot play the sound, and why.
    static func failures(_ sound: Sound, on devices: [DJDevice]) -> [(device: DJDevice, problems: [Problem])] {
        devices.compactMap { device in
            let problems = problems(format: sound.format, sampleRate: sound.sampleRate, bitDepth: sound.bitDepth, on: device)
            return problems.isEmpty ? nil : (device, problems)
        }
    }

    /// The file system of a connected disk (nil when it is not one a stick can have, a network share say).
    static func fileSystem(of volume: URL) -> DJDevice.FileSystem? {
        (try? volume.resourceValues(forKeys: [.volumeTypeNameKey]))?.volumeTypeName.flatMap(DJDevice.FileSystem.init(volumeType:))
    }

    static func describe(_ problem: Problem) -> String {
        switch problem {
        case .format(let codec): return String(localized: "no \(codec.title)")
        case .unknownFormat(let name): return String(localized: "no \(name)")
        case .sampleRate(let rate): return String(localized: "not at \(AudioFormatText.kilohertz(Double(rate))) kHz")
        case .bitDepth(let bits): return String(localized: "not at \(bits)-bit")
        }
    }
}
