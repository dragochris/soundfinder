import Foundation

/// A list written for DJ software, pointing at the original files where they are (nothing is copied): an M3U playlist
/// (Serato, Traktor, Engine DJ, VLC… read it) or a Rekordbox collection XML (File ▸ Import ▸ rekordbox xml, in the
/// "rekordbox xml" tree of its sidebar), with each track's artist, album, genre, year, tempo, key and rating.
nonisolated enum PlaylistFiles {
    enum Format: String, CaseIterable, Identifiable, Sendable {
        case m3u
        case rekordbox

        var id: String { rawValue }

        var title: String {
            switch self {
            case .m3u: return String(localized: "M3U Playlist")
            case .rekordbox: return String(localized: "Rekordbox XML")
            }
        }

        var fileExtension: String { self == .m3u ? "m3u8" : "xml" }
    }

    static func text(_ format: Format, name: String, tracks: [Sound]) -> String {
        format == .m3u ? m3u(name: name, tracks: tracks) : rekordboxXML(name: name, tracks: tracks)
    }

    /// Extended M3U in UTF-8, with full paths: "#EXTINF:<seconds>,<artist> - <title>" before each file.
    static func m3u(name: String, tracks: [Sound]) -> String {
        var lines = ["#EXTM3U", "#PLAYLIST:\(oneLine(name))"]
        for track in tracks {
            let seconds = track.duration.map { Int($0.rounded()) } ?? -1
            let title = oneLine(track.displayName)
            lines.append("#EXTINF:\(seconds),\(track.artist.isEmpty ? title : oneLine(track.artist) + " - " + title)")
            lines.append(track.path)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Rekordbox's own exchange format: the tracks in COLLECTION, the list as a playlist under PLAYLISTS.
    static func rekordboxXML(name: String, tracks: [Sound]) -> String {
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DJ_PLAYLISTS Version="1.0.0">
          <PRODUCT Name="SoundFinder" Version="\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")" Company="Christian Drago"/>
          <COLLECTION Entries="\(tracks.count)">

        """
        for (index, track) in tracks.enumerated() {
            var attributes: [(String, String)] = [
                ("TrackID", String(index + 1)),
                ("Name", track.displayName),
                ("Artist", track.artist),
                ("Album", track.album),
                ("Genre", track.genre),
                ("Kind", kind(of: track.format)),
                ("Size", String(track.fileSize)),
                ("TotalTime", String(Int((track.duration ?? 0).rounded()))),
                ("Rating", String(min(max(track.rating, 0), 5) * 51)),
                ("Location", location(of: track.path)),
            ]
            if let year = track.year { attributes.append(("Year", String(year))) }
            if let rate = track.sampleRate { attributes.append(("SampleRate", String(Int(rate)))) }
            if let bpm = track.music?.bpm { attributes.append(("AverageBpm", String(format: "%.2f", bpm))) }
            if let key = track.music?.key { attributes.append(("Tonality", key)) }
            if !track.description.isEmpty { attributes.append(("Comments", track.description)) }
            xml += "    <TRACK " + attributes.map { "\($0.0)=\"\(escape($0.1))\"" }.joined(separator: " ") + "/>\n"
        }
        xml += """
          </COLLECTION>
          <PLAYLISTS>
            <NODE Type="0" Name="ROOT" Count="1">
              <NODE Name="\(escape(name))" Type="1" KeyType="0" Entries="\(tracks.count)">

        """
        for index in tracks.indices { xml += "        <TRACK Key=\"\(index + 1)\"/>\n" }
        xml += """
              </NODE>
            </NODE>
          </PLAYLISTS>
        </DJ_PLAYLISTS>

        """
        return xml
    }

    /// "file://localhost/Users/me/Music/A%20B.mp3", as Rekordbox writes it.
    static func location(of path: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "&;?#%")
        return "file://localhost" + (path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path)
    }

    private static func kind(of format: String) -> String {
        switch format.lowercased() {
        case "mp3": return "MP3 File"
        case "m4a": return "M4A File"
        case "wav": return "WAV File"
        case "aif", "aiff": return "AIFF File"
        case "flac": return "FLAC File"
        default: return format.uppercased() + " File"
        }
    }

    private static func escape(_ text: String) -> String {
        var result = ""
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "\n", "\r", "\t": result += " "
            default: result.append(character)
            }
        }
        return result
    }

    private static func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }
}
