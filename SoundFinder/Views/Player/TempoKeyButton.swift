import SwiftUI

/// The sound's tempo and key in the player ("128 BPM · Am 8A"); click to correct them by hand (tap tempo, half or
/// double, the key from a list) or to shift the key while listening.
struct TempoKeyButton: View {
    let sound: Sound
    /// A button like the others in the control row (for music), rather than a plain label.
    var bordered = false
    @Environment(\.player) private var player
    @State private var isOpen = false

    private var label: String {
        var parts: [String] = []
        if let bpm = sound.music?.bpm { parts.append(String(format: String(localized: "%g BPM"), bpm)) }
        if let key = sound.music?.key {
            let shifted = player.keyShift == 0 ? key : MusicAnalyzer.transpose(key, by: player.keyShift)
            parts.append(shifted + (sound.music?.camelot.map { " \($0)" } ?? ""))
        }
        return parts.isEmpty ? String(localized: "Tempo & Key") : parts.joined(separator: " · ")
    }

    var body: some View {
        Group {
            if bordered {
                Button { isOpen.toggle() } label: { Label(label, systemImage: "metronome").monospacedDigit() }
                    .tint(player.keyShift != 0 ? .accentColor : nil)
            } else {
                Button(label) { isOpen.toggle() }
                    .buttonStyle(.borderless)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(player.keyShift != 0 ? Color.accentColor : Color.secondary)
            }
        }
        .controlSize(.small)
        .help(Text("Tempo and key: correct them, or shift the key while listening"))
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { TempoKeyEditor(sound: sound) }
    }
}

struct TempoKeyEditor: View {
    let sound: Sound
    @Environment(\.library) private var library
    @Environment(\.player) private var player
    @State private var bpmText: String
    @State private var key: String
    @State private var taps: [Date] = []

    init(sound: Sound) {
        self.sound = sound
        _bpmText = State(initialValue: sound.music?.bpm.map { String(format: "%g", $0) } ?? "")
        _key = State(initialValue: sound.music?.key ?? "")
    }

    static let keys = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"].flatMap { [$0, $0 + "m"] }

    var body: some View {
        @Bindable var player = player
        VStack(alignment: .leading, spacing: 12) {
            Text("Tempo and Key").font(.headline)
            HStack {
                Text("BPM").frame(width: 40, alignment: .leading)
                TextField("–", text: $bpmText).frame(width: 70).multilineTextAlignment(.trailing)
                Button("½") { scale(0.5) }
                Button("×2") { scale(2) }
                Button("Tap") { tap() }
                    .help(Text("Tap along with the beat: four taps or more"))
            }
            HStack {
                Text("Key").frame(width: 40, alignment: .leading)
                Picker("", selection: $key) {
                    Text("–").tag("")
                    ForEach(Self.keys, id: \.self) { name in
                        let info = MusicInfo(key: name)
                        Text("\(info.keyName ?? name) · \(info.camelot ?? "")").tag(name)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            Text(source).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Use the Analysis") {
                    library.setTempoAndKey(bpm: nil, key: nil, for: sound)
                }
                .disabled(!(sound.music?.bpmByHand ?? false) && !(sound.music?.keyByHand ?? false))
                Spacer()
                Button("Save") {
                    let bpm = CollectionRule.number(bpmText).flatMap { (20...400).contains($0) ? ($0 * 10).rounded() / 10 : nil }
                    library.setTempoAndKey(bpm: bpm, key: key.isEmpty ? nil : key, for: sound)
                }
                .keyboardShortcut(.defaultAction)
            }
            Divider()
            Stepper(value: $player.keyShift, in: -12...12) {
                Text(player.keyShift == 0 ? "Listen in the original key"
                     : "Listen \(player.keyShift > 0 ? "+" : "")\(player.keyShift) semitones\(key.isEmpty ? "" : " (\(MusicAnalyzer.transpose(key, by: player.keyShift)))")")
            }
            .help(Text("Only while listening, for every sound: the file and the tempo do not change"))
        }
        .padding(14)
        .frame(width: 330)
    }

    private var source: String {
        guard let music = sound.music else { return String(localized: "Not analysed yet.") }
        if music.bpmByHand || music.keyByHand { return String(localized: "Set by hand.") }
        if music.bpmFromName || music.keyFromName { return String(localized: "From the file name.") }
        return String(localized: "From the audio.")
    }

    private func scale(_ factor: Double) {
        guard let bpm = CollectionRule.number(bpmText) else { return }
        bpmText = String(format: "%g", (bpm * factor * 10).rounded() / 10)
    }

    /// The average of the last taps (a pause of two seconds starts again).
    private func tap() {
        let now = Date()
        if let last = taps.last, now.timeIntervalSince(last) > 2 { taps = [] }
        taps.append(now)
        taps = Array(taps.suffix(8))
        guard taps.count >= 4 else { return }
        let interval = taps.last!.timeIntervalSince(taps.first!) / Double(taps.count - 1)
        bpmText = String(format: "%g", (60 / interval * 10).rounded() / 10)
    }
}
