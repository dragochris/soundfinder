import Foundation

/// How a multichannel file is folded down (to stereo or mono): for each channel a gain, mute, solo, phase invert
/// and where it goes, the LFE in or out, and an overall trim. Kept per sound in the catalogue as an instruction;
/// the file is never changed, a rendered copy is made for listening and export.
nonisolated struct Mixdown: Codable, Hashable, Sendable {
    enum Target: String, Codable, CaseIterable, Sendable { case stereo, mono }
    enum Destination: String, Codable, CaseIterable, Sendable {
        case left, right, both
        var title: String { self == .both ? "Both (−3 dB)" : rawValue.capitalized }
    }

    struct Channel: Codable, Hashable, Sendable {
        var gainDB = 0.0
        var muted = false
        var solo = false
        var inverted = false
        var destination: Destination = .both
    }

    var target: Target = .stereo
    var channels: [Channel]
    var includeLFE = false
    var lfeGainDB = 0.0
    /// Overall level, so the sum of many channels does not clip.
    var trimDB = 0.0

    /// The usual fold-down (ITU-R BS.775): left and right as they are, the centre to both at −3 dB, the surrounds to
    /// their side at −3 dB, the LFE left out; trimmed so the sum keeps about the level of the parts.
    static func standard(channels count: Int) -> Mixdown {
        var channels: [Channel] = []
        for index in 0..<count {
            var channel = Channel()
            switch label(index, of: count) {
            case "L", "Ls", "Lb", "Lss": channel.destination = .left
            case "R", "Rs", "Rb", "Rss": channel.destination = .right
            default: channel.destination = .both
            }
            if ["Ls", "Rs", "Lb", "Rb", "Lss", "Rss"].contains(label(index, of: count)) { channel.gainDB = -3.0103 }   // 1/√2
            channels.append(channel)
        }
        var mixdown = Mixdown(channels: channels)
        let total = mixdown.weights(trimmed: false).reduce(Float(0)) { $0 + max($1.left, $1.right) }
        mixdown.trimDB = 20 * log10(Double(1 / max(total, 1).squareRoot()))
        return mixdown
    }

    /// "L", "R", "C", "LFE", "Ls", "Rs", "Lb", "Rb" in the usual WAV order; "1", "2"… when the layout is unknown.
    static func label(_ index: Int, of count: Int) -> String {
        let layouts: [Int: [String]] = [
            1: ["M"], 2: ["L", "R"], 3: ["L", "R", "C"], 4: ["L", "R", "Ls", "Rs"], 5: ["L", "R", "C", "Ls", "Rs"],
            6: ["L", "R", "C", "LFE", "Ls", "Rs"], 7: ["L", "R", "C", "LFE", "Cs", "Ls", "Rs"],
            8: ["L", "R", "C", "LFE", "Lb", "Rb", "Lss", "Rss"],
        ]
        guard let names = layouts[count], index < names.count else { return String(index + 1) }
        return names[index]
    }

    /// What each channel adds to the left and right of the result (to both alike for mono).
    func weights(trimmed: Bool = true) -> [(left: Float, right: Float)] {
        let anySolo = channels.contains { $0.solo }
        let trim = trimmed ? pow(10, trimDB / 20) : 1
        return channels.indices.map { index in
            let channel = channels[index]
            let isLFE = Self.label(index, of: channels.count) == "LFE"
            guard !channel.muted, !anySolo || channel.solo, !isLFE || includeLFE else { return (0, 0) }
            var gain = pow(10, (channel.gainDB + (isLFE ? lfeGainDB : 0)) / 20) * trim * (channel.inverted ? -1 : 1)
            if target == .mono {
                gain *= channel.destination == .both ? 1 : 0.7071
                return (Float(gain), Float(gain))
            }
            switch channel.destination {
            case .left: return (Float(gain), 0)
            case .right: return (0, Float(gain))
            case .both: return (Float(gain * 0.7071), Float(gain * 0.7071))
            }
        }
    }

    var json: String { (try? String(data: JSONEncoder().encode(self), encoding: .utf8)) ?? "" }

    init(target: Target = .stereo, channels: [Channel], includeLFE: Bool = false, lfeGainDB: Double = 0, trimDB: Double = 0) {
        self.target = target
        self.channels = channels
        self.includeLFE = includeLFE
        self.lfeGainDB = lfeGainDB
        self.trimDB = trimDB
    }

    init?(json: String) {
        guard let decoded = try? JSONDecoder().decode(Mixdown.self, from: Data(json.utf8)) else { return nil }
        self = decoded
    }
}

/// Where each channel sits around the listener for binaural listening ("virtual speakers"), in degrees: 0 ahead,
/// negative to the left. One layout per channel count, kept for the whole app.
nonisolated struct BinauralLayout: Codable, Hashable, Sendable {
    var azimuths: [Double]
    var includeLFE = false

    /// ITU-R BS.775 speaker angles: ±30° front, 0° centre, ±110° surround, ±150° back, ±90° side.
    static func standard(channels count: Int) -> BinauralLayout {
        BinauralLayout(azimuths: (0..<count).map { index in
            switch Mixdown.label(index, of: count) {
            case "L": return -30
            case "R": return 30
            case "Ls": return -110
            case "Rs": return 110
            case "Lb": return -150
            case "Rb": return 150
            case "Lss": return -90
            case "Rss": return 90
            case "Cs": return 180
            default: return 0
            }
        })
    }
}
