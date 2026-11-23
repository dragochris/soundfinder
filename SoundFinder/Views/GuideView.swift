import SwiftUI

/// Help ▸ SoundFinder Guide: what the application does and how to start, one short page per subject.
struct GuideView: View {
    @State private var selection = Page.start

    enum Page: String, CaseIterable, Identifiable {
        case start, importing, bench, search, list, player, music, cloud, online, sharing, shortcuts, performance

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .start: return "Getting Started"
            case .importing: return "Importing"
            case .bench: return "The Bench"
            case .search: return "Searching"
            case .list: return "The List"
            case .player: return "The Player"
            case .music: return "Music"
            case .cloud: return "Cloud Drives"
            case .online: return "Online Libraries"
            case .sharing: return "Sharing"
            case .shortcuts: return "Shortcuts"
            case .performance: return "Performance"
            }
        }

        var symbol: String {
            switch self {
            case .start: return "sparkles"
            case .importing: return "square.and.arrow.down"
            case .bench: return "tray.and.arrow.down"
            case .search: return "magnifyingglass"
            case .list: return "list.bullet"
            case .player: return "waveform"
            case .music: return "music.note"
            case .cloud: return "icloud"
            case .online: return "globe"
            case .sharing: return "person.2"
            case .shortcuts: return "keyboard"
            case .performance: return "gauge.with.dots.needle.67percent"
            }
        }

        var paragraphs: [LocalizedStringKey] {
            switch self {
            case .start:
                return ["SoundFinder is a Finder for sounds: it catalogues your audio files, finds them, and lets you hear them at once. Your files are never changed: what you do is kept in the catalogue.",
                        "Press Import in the toolbar and choose a folder, or drop a folder on the sidebar. The sounds are listed straight away; analysis carries on in the background.",
                        "Click a sound to open the player, press Space to hear it, and type in the search field to find what you need."]
            case .importing:
                return ["Before anything happens, the import sheet shows how many files there are, which are already in the library and which look wrong.",
                        "Choose whether they stay where they are or are copied or moved into a library folder, give each part a type, and add tags, source, licence, microphone and location for all of them.",
                        "Import and Review sends them to the bench, to look at them before they join the library."]
            case .bench:
                return ["The bench is for new recordings. SoundFinder checks each file for clipping, low level, DC offset and silence, and finds takes separated by silence.",
                        "K keeps, X discards, S cuts at the cursor, T makes a region for each take, R makes one from the selection. Listen for a Slate hears a name spoken at the start of the recording.",
                        "Nothing touches your files until Print, and Print does only what you tick: kept regions become new files, and edits and discarded recordings go to the files or the Trash only if you ask."]
            case .search:
                return ["Type words to search names, folders, tags and metadata. A minus excludes a word: rain -thunder. library: limits the search to one library.",
                        "Find Similar looks for sounds that sound alike; drop an audio file on the list to search with it. Natural-language search, in the search field, finds sounds by meaning. With CLAP (Settings ▸ Automation) both also go by what the sounds sound like.",
                        "Lists hold sounds you put in by hand; a smart list adds every sound that passes its rules."]
            case .list:
                return ["Click a column's title to sort by it, and right-click the titles to choose the columns. Music keeps its own columns.",
                        "0 to 5 rate the selected sounds, ⌥0 to ⌥7 give a colour label, ⌘S stars, ⌘T adds a tag. Right-click a sound for everything else.",
                        "The Uses column counts how many times a sound was opened in another application, dragged out or exported."]
            case .player:
                return ["Drag on the waveform to select a section and hear it; click to move the cursor. The slider next to the waveform mixes it with the spectrogram.",
                        "The horizontal zoom is under the waveform, the vertical one on its right. Zoomed in vertically, each channel gets its own lane.",
                        "The master on the right has the fader, the meters, the limiter, one plug-in and the output. Open in sends the sound to your DAW; Edit keeps trims and fades without changing the file."]
            case .music:
                return ["Sounds of type Music get tempo, key and quality checks, from the file name or from the audio, and tools of their own in the player: Stems, Tempo & Key, Trim and Loudness.",
                        "Put the SoundFinder Bridge instrument on a track of your DAW: what SoundFinder plays is heard on that track, in time, instead of through the Mac's output, and the metronome menu can follow the DAW's tempo through it (or over MIDI clock).",
                        "Stems need Demucs, installed apart; SoundFinder tells you how."]
            case .cloud:
                return ["Choose a folder of iCloud Drive, Google Drive, OneDrive or Dropbox like any other: pick the folder you want, not the whole drive.",
                        "Files that are online only are listed and searched without being downloaded, with a small cloud next to them. They are analysed once they are on the Mac."]
            case .online:
                return ["Under Libraries ▸ Online, Freesound can be searched inside SoundFinder: right-click it for its settings. You need your own free API credentials.",
                        "Add Online Library opens any website inside SoundFinder; what you download from it goes to its own folder and into the library. Check each site's licence."]
            case .sharing:
                return ["Settings ▸ Sharing lets friends see and listen to the libraries you choose, while SoundFinder is open. They change nothing, and download only where you allow it.",
                        "Make an invitation and send them the code; they paste it in Online ▸ Connect to a Shared Library. To share outside your home network, install Tailscale on both Macs.",
                        "Share only what you may share: many commercial libraries are licensed to one person."]
            case .shortcuts:
                return ["Settings ▸ Shortcuts lists every command and its key. Click a key to change it, or the cross to take it away.",
                        "The menu at the top puts in the keys of Ableton Live or DaVinci Resolve for the commands SoundFinder shares with them."]
            case .performance:
                return ["Settings ▸ Performance sets how much of the Mac the heavy work may use. Automatic gives everything on power, less on battery, and little in Low Power Mode or when the Mac is hot.",
                        "Playback, the list and search are never held back."]
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: $selection) { page in
                Label(page.title, systemImage: page.symbol).tag(page)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(selection.title).font(.largeTitle.weight(.semibold))
                    ForEach(selection.paragraphs.indices, id: \.self) { index in
                        Text(selection.paragraphs[index]).font(.body).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(24)
                .textSelection(.enabled)
            }
        }
        .frame(minWidth: 720, minHeight: 460)
    }
}
