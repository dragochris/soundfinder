import AVFoundation
import AudioToolbox
import Foundation

/// Descriptive text found inside an audio file.
nonisolated struct EmbeddedMetadata: Equatable, Sendable {
    var title = ""
    var description = ""
    var designer = ""
    var keywords = ""
    /// Source, recording place and gear, from iXML / BWF when the file has them.
    var info = RecordingInfo()
    /// Music tags (RIFF INFO, ID3, MP4, FLAC).
    var artist = ""
    var album = ""
    var genre = ""
    /// Release year (from a date or a year tag).
    var year: Int?
    /// Scene and take of a recording from the set (iXML, or the BWF description's sSCENE= and sTAKE=).
    var scene = ""
    var take = ""
    /// Whether the file says it is a loop or a one-shot (ACID chunk, sampler loop, Apple Loop).
    var loopHint = MusicRole.LoopHint.none
}

/// Reads descriptive metadata from the file itself, without decoding audio:
/// WAV (BWF `bext`, RIFF INFO, iXML), AIFF text chunks, ID3/iTunes-style tags through AVFoundation, and the
/// music tags of mp3, m4a and flac through Core Audio.
nonisolated enum MetadataReader {
    /// Bump when the reader learns something new, so existing sounds are re-read on the next scan.
    static let version = 8   // 8: the bit depth of Apple Lossless and FLAC (DJ players)

    private static let maxTextLength = 2_000

    static func read(url: URL) -> EmbeddedMetadata {
        var result = EmbeddedMetadata()
        switch url.pathExtension.lowercased() {
        case "wav":
            result = readRIFF(url: url)
        case "aif", "aiff":
            result = readAIFF(url: url)
        default:
            result = readWithAVFoundation(url: url)
        }
        result.title = clean(result.title)
        result.description = clean(result.description)
        result.designer = clean(result.designer)
        result.keywords = clean(result.keywords)
        result.info.source = clean(result.info.source)
        result.info.microphone = clean(result.info.microphone)
        result.info.location = clean(result.info.location)
        result.info.gear = clean(result.info.gear)
        result.artist = clean(result.artist)
        result.album = clean(result.album)
        result.genre = clean(result.genre)
        return result
    }

    // MARK: - WAV

    private static func readRIFF(url: URL) -> EmbeddedMetadata {
        var result = EmbeddedMetadata()
        guard let handle = try? FileHandle(forReadingFrom: url) else { return result }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 12 else { return result }
        try? handle.seek(toOffset: 0)
        guard let header = try? handle.read(upToCount: 12), header.count == 12,
              ["RIFF", "RF64"].contains(string(header, 0, 4)), string(header, 8, 4) == "WAVE" else { return result }

        var offset: UInt64 = 12
        var bextDescription = "", bextOriginator = "", bextDate = "", bextTime = ""
        var infoDescription = ""
        var iXML = ""

        var chunks = 0
        while offset + 8 <= size, chunks < 500 {
            chunks += 1
            try? handle.seek(toOffset: offset)
            guard let head = try? handle.read(upToCount: 8), head.count == 8 else { break }
            let id = string(head, 0, 4)
            let length = UInt64(littleEndian32(head, 4))
            let body = offset + 8

            switch id {
            case "bext":
                if let data = read(handle, at: body, count: min(length, 4_096)), data.count >= 288 {
                    bextDescription = text(data, 0, 256)
                    bextOriginator = text(data, 256, 32)
                    if data.count >= 338 {
                        bextDate = text(data, 320, 10)
                        bextTime = text(data, 330, 8)
                    }
                }
            case "LIST":
                if let data = read(handle, at: body, count: min(length, 65_536)), data.count > 4,
                   string(data, 0, 4) == "INFO" {
                    parseInfo(data, from: 4, into: &result, description: &infoDescription)
                }
            case "iXML":
                if let data = read(handle, at: body, count: min(length, 262_144)) {
                    iXML = String(decoding: data, as: UTF8.self)
                }
            case "acid":
                // ACID: flags first; bit 0 set = a one-shot, clear = a loop
                if let data = read(handle, at: body, count: 4), data.count == 4 {
                    result.loopHint = littleEndian32(data, 0) & 1 != 0 ? .oneShot : .loop
                }
            case "smpl":
                // sampler chunk: the number of loops is the eighth field
                if result.loopHint == .none, let data = read(handle, at: body, count: 32), data.count == 32,
                   littleEndian32(data, 28) > 0 {
                    result.loopHint = .loop
                }
            default:
                break
            }
            if id == "data" && length == 0xFFFF_FFFF { break }   // unknown size (RF64): stop
            offset = body + length + (length & 1)
        }

        if !iXML.isEmpty {
            if result.title.isEmpty { result.title = xmlValue("USER_TITLE", in: iXML) }
            if result.designer.isEmpty { result.designer = xmlValue("USER_DESIGNER", in: iXML) }
            if result.keywords.isEmpty { result.keywords = xmlValue("USER_KEYWORDS", in: iXML) }
            var description = xmlValue("USER_DESCRIPTION", in: iXML)
            if description.isEmpty { description = xmlValue("NOTE", in: iXML) }
            if !description.isEmpty { infoDescription = infoDescription.isEmpty ? description : infoDescription }
            result.info = recordingInfo(iXML: iXML)
        }
        if result.info.recordedAt == nil { result.info.recordedAt = originationDate(bextDate, bextTime) }
        let slate = sceneAndTake(iXML: iXML, bextDescription: bextDescription)
        result.scene = slate.scene
        result.take = slate.take
        result.description = [bextDescription, infoDescription].first { !clean($0).isEmpty } ?? ""
        if result.designer.isEmpty { result.designer = bextOriginator }
        return result
    }

    /// RIFF INFO sub-chunks: INAM title, IART artist, ICMT comment, ISBJ subject, IKEY keywords, IPRD album,
    /// IGNR genre.
    private static func parseInfo(
        _ data: Data, from start: Int, into result: inout EmbeddedMetadata, description: inout String
    ) {
        var position = start
        while position + 8 <= data.count {
            let id = string(data, position, 4)
            let length = Int(littleEndian32(data, position + 4))
            let bodyStart = position + 8
            guard length >= 0, bodyStart + length <= data.count else { break }
            let value = text(data, bodyStart, length)
            switch id {
            case "INAM": result.title = value
            case "IART": result.designer = value; result.artist = value
            case "IPRD": result.album = value
            case "IGNR": result.genre = value
            case "ICRD": result.year = year(in: value)
            case "IKEY": result.keywords = value
            case "ICMT": description = value
            case "ISBJ": if description.isEmpty { description = value }
            default: break
            }
            position = bodyStart + length + (length & 1)
        }
    }

    /// Recording facts in iXML: the standard LOCATION block and the USER fields Soundminer and others write.
    static func recordingInfo(iXML xml: String) -> RecordingInfo {
        func first(_ tags: [String]) -> String {
            tags.lazy.map { clean(xmlValue($0, in: xml)) }.first { !$0.isEmpty } ?? ""
        }
        var info = RecordingInfo()
        info.source = first(["USER_LIBRARY", "LIBRARY", "USER_MANUFACTURER", "MANUFACTURER"])
        info.microphone = first(["USER_MICROPHONE", "MICROPHONE"])
        info.location = first(["LOCATION_NAME", "USER_LOCATION"])   // <LOCATION> itself is the block around them
        info.gear = first(["USER_RECMEDIUM", "RECMEDIUM", "USER_RECORDER", "RECORDER"])
        let gps = first(["LOCATION_GPS"])
        let numbers = gps.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" }).compactMap { Double($0) }
        if numbers.count >= 2, abs(numbers[0]) <= 90, abs(numbers[1]) <= 180 {
            info.latitude = numbers[0]
            info.longitude = numbers[1]
        }
        return info
    }

    /// BWF origination date ("2024-05-17" or "2024:05:17") and time ("14:03:22"), read as local time.
    static func originationDate(_ date: String, _ time: String) -> Date? {
        let digits = date.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard digits.count == 3, (1900...2200).contains(digits[0]), (1...12).contains(digits[1]), (1...31).contains(digits[2]) else { return nil }
        let clock = time.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        var components = DateComponents(year: digits[0], month: digits[1], day: digits[2])
        if clock.count == 3, clock[0] < 24, clock[1] < 60, clock[2] < 60 {
            components.hour = clock[0]; components.minute = clock[1]; components.second = clock[2]
        }
        return Calendar(identifier: .gregorian).date(from: components)
    }

    // MARK: - AIFF

    private static func readAIFF(url: URL) -> EmbeddedMetadata {
        var result = EmbeddedMetadata()
        guard let handle = try? FileHandle(forReadingFrom: url),
              let size = try? handle.seekToEnd(), size > 12 else { return result }
        defer { try? handle.close() }
        try? handle.seek(toOffset: 0)
        guard let header = try? handle.read(upToCount: 12), header.count == 12,
              string(header, 0, 4) == "FORM", ["AIFF", "AIFC"].contains(string(header, 8, 4)) else { return result }

        var offset: UInt64 = 12
        var chunks = 0
        while offset + 8 <= size, chunks < 200 {
            chunks += 1
            try? handle.seek(toOffset: offset)
            guard let head = try? handle.read(upToCount: 8), head.count == 8 else { break }
            let id = string(head, 0, 4)
            let length = UInt64(bigEndian32(head, 4))
            let body = offset + 8
            if id == "basc" {
                result.loopHint = .loop   // an Apple Loop
            } else if id == "INST", result.loopHint == .none,
                      let data = read(handle, at: body, count: 10), data.count == 10,
                      UInt16(data[data.startIndex + 8]) << 8 | UInt16(data[data.startIndex + 9]) != 0 {
                result.loopHint = .loop   // the sustain loop plays
            }
            if ["NAME", "AUTH", "ANNO"].contains(id),
               let data = read(handle, at: body, count: min(length, 4_096)) {
                let value = text(data, 0, data.count)
                switch id {
                case "NAME": result.title = value
                case "AUTH": result.designer = value
                default: result.description = value
                }
            }
            offset = body + length + (length & 1)
        }
        return result
    }

    // MARK: - mp3, m4a, flac…

    private static func readWithAVFoundation(url: URL) -> EmbeddedMetadata {
        var result = EmbeddedMetadata()
        let asset = AVURLAsset(url: url)
        for item in asset.commonMetadata {
            guard let identifier = item.identifier, let value = item.stringValue else { continue }
            switch identifier {
            case .commonIdentifierTitle: result.title = value
            case .commonIdentifierArtist, .commonIdentifierCreator: if result.designer.isEmpty { result.designer = value }
            case .commonIdentifierDescription: result.description = value
            default: break
            }
        }
        readMusicTags(url: url, into: &result)
        return result
    }

    /// The tags of an mp3, m4a or flac through Core Audio's info dictionary: artist, album and genre, and the title,
    /// comment and artist (as designer) where AVFoundation found none (its synchronous `commonMetadata` comes back
    /// empty on current macOS).
    private static func readMusicTags(url: URL, into result: inout EmbeddedMetadata) {
        var file: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &file) == noErr, let file else { return }
        defer { AudioFileClose(file) }
        var size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        var info: Unmanaged<CFDictionary>?
        guard AudioFileGetProperty(file, kAudioFilePropertyInfoDictionary, &size, &info) == noErr,
              let tags = info?.takeRetainedValue() as? [String: Any] else { return }
        func tag(_ key: String) -> String { tags[key] as? String ?? "" }
        result.artist = tag(kAFInfoDictionary_Artist)
        result.album = tag(kAFInfoDictionary_Album)
        result.genre = tag(kAFInfoDictionary_Genre)
        result.year = year(in: tag(kAFInfoDictionary_Year)) ?? year(in: tag(kAFInfoDictionary_RecordedDate))
        if result.title.isEmpty { result.title = tag(kAFInfoDictionary_Title) }
        if result.description.isEmpty { result.description = tag(kAFInfoDictionary_Comments) }
        if result.designer.isEmpty { result.designer = result.artist }
    }

    // MARK: - Helpers

    private static func read(_ handle: FileHandle, at offset: UInt64, count: UInt64) -> Data? {
        try? handle.seek(toOffset: offset)
        return try? handle.read(upToCount: Int(count))
    }

    private static func string(_ data: Data, _ start: Int, _ count: Int) -> String {
        let begin = data.startIndex + start
        guard begin + count <= data.endIndex else { return "" }
        return String(decoding: data[begin..<(begin + count)], as: UTF8.self)
    }

    /// Zero-terminated text (UTF-8, falling back to Latin-1 for old files).
    private static func text(_ data: Data, _ start: Int, _ count: Int) -> String {
        let begin = data.startIndex + start
        guard begin + count <= data.endIndex else { return "" }
        let bytes = data[begin..<(begin + count)].prefix { $0 != 0 }
        return String(data: Data(bytes), encoding: .utf8) ?? String(data: Data(bytes), encoding: .isoLatin1) ?? ""
    }

    private static func littleEndian32(_ data: Data, _ start: Int) -> UInt32 {
        let b = data.startIndex + start
        return UInt32(data[b]) | UInt32(data[b + 1]) << 8 | UInt32(data[b + 2]) << 16 | UInt32(data[b + 3]) << 24
    }

    private static func bigEndian32(_ data: Data, _ start: Int) -> UInt32 {
        let b = data.startIndex + start
        return UInt32(data[b]) << 24 | UInt32(data[b + 1]) << 16 | UInt32(data[b + 2]) << 8 | UInt32(data[b + 3])
    }

    /// The picture of a FLAC file (its first PICTURE metadata block, the front cover when there are several), which
    /// AVFoundation does not hand out. Only the header blocks are read.
    static func flacPicture(url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 4), magic == Data("fLaC".utf8) else { return nil }
        var offset: UInt64 = 4
        var found: Data?
        for _ in 0..<64 {
            guard let head = read(handle, at: offset, count: 4), head.count == 4 else { return found }
            let b = head.startIndex
            let isLast = head[b] & 0x80 != 0, type = head[b] & 0x7F
            let length = UInt64(head[b + 1]) << 16 | UInt64(head[b + 2]) << 8 | UInt64(head[b + 3])
            if type == 6, length < 32_000_000, let block = read(handle, at: offset + 4, count: length),
               let picture = Self.picture(inFLACBlock: block) {
                if picture.type == 3 { return picture.data }   // the front cover
                if found == nil { found = picture.data }
            }
            if isLast { break }
            offset += 4 + length
        }
        return found
    }

    /// A METADATA_BLOCK_PICTURE: type, MIME type, description, size and colours, then the image.
    private static func picture(inFLACBlock block: Data) -> (type: UInt32, data: Data)? {
        var position = block.startIndex
        func number() -> UInt32? {
            guard position + 4 <= block.endIndex else { return nil }
            defer { position += 4 }
            return block[position..<(position + 4)].reduce(0) { $0 << 8 | UInt32($1) }
        }
        guard let type = number(), let mimeLength = number() else { return nil }
        position += Int(mimeLength)
        guard let descriptionLength = number() else { return nil }
        position += Int(descriptionLength) + 16   // width, height, depth, colours
        guard let length = number(), position + Int(length) <= block.endIndex else { return nil }
        return (type, block[position..<(position + Int(length))])
    }

    /// Scene and take as production recorders write them: iXML's SCENE and TAKE, else "sSCENE=12A" and "sTAKE=3"
    /// lines in the BWF description.
    static func sceneAndTake(iXML: String, bextDescription: String) -> (scene: String, take: String) {
        var scene = iXML.isEmpty ? "" : clean(xmlValue("SCENE", in: iXML))
        var take = iXML.isEmpty ? "" : clean(xmlValue("TAKE", in: iXML))
        for line in bextDescription.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0].uppercased() {
            case "SSCENE", "SCENE": if scene.isEmpty { scene = parts[1] }
            case "STAKE", "TAKE": if take.isEmpty { take = parts[1] }
            default: break
            }
        }
        return (scene, take)
    }

    /// The first plausible year in a tag: "2014", "2014-06-02", "(P) 1998".
    static func year(in text: String) -> Int? {
        text.split(whereSeparator: { !$0.isNumber }).lazy.compactMap { Int($0) }.first { (1900...2100).contains($0) }
    }

    /// Content of the first `<TAG>…</TAG>` in an iXML document.
    static func xmlValue(_ tag: String, in xml: String) -> String {
        guard let open = xml.range(of: "<\(tag)>"),
              let close = xml.range(of: "</\(tag)>", range: open.upperBound..<xml.endIndex) else { return "" }
        return String(xml[open.upperBound..<close.lowerBound])
    }

    static func clean(_ value: String) -> String {
        let trimmed = value
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return String(trimmed.prefix(maxTextLength))
    }
}
