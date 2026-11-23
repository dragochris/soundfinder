import AppKit
import AVFoundation
import IOKit.ps
import SwiftUI

/// The master output: mute, the level of what leaves with the fader drawn inside it (as in Logic), the
/// readout in dB or LUFS, the safety limiter with its light, the plug-in slot and the output device.
struct MasterStrip: View {
    var compact = false
    @Environment(\.player) private var player
    @State private var devices: [OutputDevice] = []

    var body: some View {
        @Bindable var player = player
        HStack(spacing: compact ? 6 : 8) {
            Toggle(isOn: $player.isMuted) {
                Image(systemName: player.isMuted ? "speaker.slash.fill" : "speaker.fill")
            }
            .toggleStyle(.button)
            .tint(player.isMuted ? .red : nil)
            .help(Text(player.isMuted ? "Unmute the output" : "Mute the output"))
            .accessibilityLabel(Text(player.isMuted ? "Unmute the output" : "Mute the output"))

            VStack(spacing: 2) {
                MeterFader(width: compact ? 80 : 140)
                if player.isLimiterOn { LimiterBar(width: compact ? 80 : 140) }
            }

            if !compact {
                LevelReadout()

                HStack(spacing: 4) {
                    Toggle(isOn: $player.isLimiterOn) {
                        Text("Limiter")
                    }
                    .toggleStyle(.button)
                    .help(Text("Safety limiter: what leaves never goes over full scale"))
                    LimiterLight()
                }
                .fixedSize()

                PluginSlotMenu()

                Menu {
                    if player.isPlayingInDAW {
                        Text("Playing in the DAW, through SoundFinder Bridge")
                        Divider()
                    }
                    Toggle(isOn: Binding(get: { player.outputDeviceUID == nil }, set: { _ in player.setOutputDevice(nil) })) {
                        Label { Text("System Output") } icon: { DeviceIcon.image(systemDevice?.kind ?? .builtInSpeakers) }
                    }
                    Divider()
                    ForEach(devices) { device in
                        Toggle(isOn: Binding(get: { player.outputDeviceUID == device.uid }, set: { _ in player.setOutputDevice(device.uid) })) {
                            Label { Text(device.name) } icon: { DeviceIcon.image(device.kind) }
                        }
                    }
                } label: {
                    if player.isPlayingInDAW {
                        Image(systemName: "pianokeys")
                    } else {
                        DeviceIcon.image(currentDevice?.kind ?? .builtInSpeakers)
                    }
                }
                .menuStyle(.button)
                .fixedSize()
                .help(Text("Where SoundFinder plays: \(deviceName)"))
                .accessibilityLabel(Text("Where SoundFinder plays: \(deviceName)"))
                .onAppear { devices = OutputDevices.all() }
            }
        }
        .controlSize(.small)
    }

    private var systemDevice: OutputDevice? {
        OutputDevices.defaultOutputID().flatMap { id in devices.first { $0.id == id } }
    }

    private var currentDevice: OutputDevice? {
        guard let uid = player.outputDeviceUID else { return systemDevice }
        return devices.first { $0.uid == uid }
    }

    private var deviceName: String {
        if player.isPlayingInDAW { return String(localized: "the DAW, through SoundFinder Bridge") }
        guard let uid = player.outputDeviceUID else { return String(localized: "System Output") }
        return devices.first { $0.uid == uid }?.name ?? String(localized: "Output")
    }
}

/// The two peak bars of what leaves, with the master fader riding over them: drag anywhere on it to set the
/// gain, double-click for 0 dB.
struct MeterFader: View {
    var width: CGFloat = 140
    @Environment(\.player) private var player

    var body: some View {
        GeometryReader { geometry in
            let position = CGFloat(FaderLaw.position(player.masterGainDB))
            ZStack(alignment: .leading) {
                TimelineView(.animation(paused: !player.isPlaying)) { _ in
                    let reading = player.isPlaying ? player.meter.reading() : .silent
                    VStack(spacing: 2) {
                        ForEach(0..<2, id: \.self) { channel in
                            MeterBar(level: reading.peaks.indices.contains(channel) ? reading.peaks[channel] : LoudnessMeter.silence,
                                     hold: reading.holds.indices.contains(channel) ? reading.holds[channel] : LoudnessMeter.silence)
                        }
                    }
                }
                // 0 dB on the fader's travel
                Rectangle()
                    .fill(Color.secondary.opacity(0.5))
                    .frame(width: 1, height: 14)
                    .offset(x: geometry.size.width * 0.8)
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(nsColor: .controlColor))
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.secondary.opacity(0.7), lineWidth: 0.5))
                    .shadow(radius: 0.5)
                    .frame(width: 7, height: 16)
                    .offset(x: min(max(geometry.size.width * position - 3.5, 0), geometry.size.width - 7))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                player.masterGainDB = FaderLaw.decibels(atFader: Double(value.location.x / max(geometry.size.width, 1)))
            })
            .onTapGesture(count: 2) { player.masterGainDB = 0 }
        }
        .frame(width: width, height: 18)
        .help(Text("Master gain \(FaderLaw.gainText(player.masterGainDB)). Drag to change it, double-click for 0 dB."))
        .accessibilityElement()
        .accessibilityLabel(Text("Master gain"))
        .accessibilityValue(Text(FaderLaw.gainText(player.masterGainDB)))
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 1.0 : -1.0
            player.masterGainDB = min(max(player.masterGainDB + step, FaderLaw.minimumDB), FaderLaw.maximumDB)
        }
    }
}

/// The highest recent peak in dB, or the short-term loudness in LUFS: click to switch.
struct LevelReadout: View {
    @Environment(\.player) private var player
    @AppStorage(Prefs.meterShowsLoudness) private var showsLoudness = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 10.0, paused: !player.isPlaying)) { _ in
            let reading = player.isPlaying ? player.meter.reading() : .silent
            Button {
                showsLoudness.toggle()
            } label: {
                Text(text(reading))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(reading.clipped && !showsLoudness ? Color.red : Color.secondary)
                    .frame(width: 66, alignment: .leading)
            }
            .buttonStyle(.plain)
            .help(Text(showsLoudness ? "Short-term loudness (3 s) of what leaves. Click for the peak in dB."
                       : "Highest peak of what leaves (last 1.5 s). Click for the loudness in LUFS."))
        }
    }

    private func text(_ reading: LiveMeter.Reading) -> String {
        if showsLoudness { return reading.shortTerm.map { String(format: String(localized: "%.1f LUFS"), $0) } ?? String(localized: "– LUFS") }
        let peak = reading.holds.max() ?? LoudnessMeter.silence
        return peak > -60 ? String(format: String(localized: "%.1f dB"), peak).replacingOccurrences(of: "-", with: "−") : String(localized: "– dB")
    }
}

/// How much the limiter takes off, live: a bar growing from the right towards the left (0 to 12 dB), under the fader.
private struct LimiterBar: View {
    var width: CGFloat
    @Environment(\.player) private var player

    var body: some View {
        TimelineView(.animation(paused: !player.isPlaying)) { _ in
            let reduction = player.isPlaying ? player.limiterMeter.reduction() : 0
            ZStack(alignment: .trailing) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Capsule()
                    .fill(Color.orange)
                    .frame(width: width * CGFloat(min(reduction / 12, 1)))
            }
            .frame(width: width, height: 3)
            .help(Text(reduction > 0.05 ? String(format: String(localized: "The limiter is taking off about %.1f dB"), reduction)
                       : String(localized: "The limiter is on and not working")))
        }
    }
}

/// Lights while the limiter is holding the sound down.
private struct LimiterLight: View {
    @Environment(\.player) private var player

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15.0, paused: !player.isPlaying || !player.isLimiterOn)) { _ in
            let reduction = player.isLimiterOn && player.isPlaying ? player.limiterMeter.reduction() : 0
            Circle()
                .fill(reduction > 0.05 ? Color.orange : Color.secondary.opacity(0.25))
                .frame(width: 7, height: 7)
                .help(Text(reduction > 0.05 ? String(format: String(localized: "The limiter is taking off about %.1f dB"), reduction)
                           : player.isLimiterOn ? "The limiter is on and not working" : "The limiter is off"))
        }
    }
}

private struct MeterBar: View {
    let level: Double
    let hold: Double

    /// -60 dBFS ... 0 dBFS across the bar.
    private func fraction(_ decibels: Double) -> CGFloat { CGFloat(min(max((decibels + 60) / 60, 0), 1)) }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Rectangle()
                    .fill(LinearGradient(colors: [.green, .green, .yellow, .red], startPoint: .leading, endPoint: .trailing))
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: geometry.size.width * fraction(level))
                    }
                Rectangle()
                    .fill(hold > -0.1 ? Color.red : Color.primary.opacity(0.7))
                    .frame(width: 1.5)
                    .offset(x: max(geometry.size.width * fraction(hold) - 1.5, 0))
                    .opacity(hold > -60 ? 1 : 0)
            }
            .clipShape(Capsule())
        }
        .frame(height: 5)
    }
}

/// The one plug-in slot of the master (Audio Units only): choose an effect by kind (EQ, dynamics, meters…) or by
/// maker, open its window, bypass or remove it. A plug-in just chosen opens its window.
private struct PluginSlotMenu: View {
    @Environment(\.player) private var player
    @State private var components: [AVAudioUnitComponent] = []

    private var makers: [String] { Array(Set(components.map(\.manufacturerName))).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    private func category(_ component: AVAudioUnitComponent) -> PluginCategory {
        PluginCategory.of(name: component.name, tags: component.allTagNames)
    }

    private func choose(_ component: AVAudioUnitComponent) {
        PluginWindow.shared.close()
        Task {
            if await player.addPlugin(component.audioComponentDescription, name: component.name) { PluginWindow.shared.show(player) }
        }
    }

    var body: some View {
        @Bindable var player = player
        Menu {
            if components.isEmpty {
                Text("No Audio Unit effects found")
            }
            ForEach(PluginCategory.allCases.filter { kind in components.contains { category($0) == kind } }) { kind in
                Menu {
                    ForEach(components.filter { category($0) == kind }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                            id: \.self) { component in
                        Button("\(component.name) — \(component.manufacturerName)") { choose(component) }
                    }
                } label: {
                    Label(kind.title, systemImage: kind.symbol)
                }
            }
            if !components.isEmpty {
                Divider()
                Menu("By Maker") {
                    ForEach(makers, id: \.self) { maker in
                        Menu(maker) {
                            ForEach(components.filter { $0.manufacturerName == maker }, id: \.self) { component in
                                Button(component.name) { choose(component) }
                            }
                        }
                    }
                }
            }
            if player.pluginName != nil {
                Divider()
                Button("Show Plug-in Window") { PluginWindow.shared.show(player) }
                Toggle("Bypass", isOn: $player.isPluginBypassed)
                Button("Remove Plug-in") {
                    PluginWindow.shared.close()
                    player.removePlugin()
                }
            }
        } label: {
            HStack(spacing: 4) {
                if player.isLoadingPlugin { ProgressView().controlSize(.mini) }
                Label(player.pluginName ?? String(localized: "Plug-in"), systemImage: "puzzlepiece.extension")
                    .opacity(player.isPluginBypassed ? 0.5 : 1)
            }
        }
        .menuStyle(.button)
        .fixedSize()
        .help(Text(player.pluginName.map { String(localized: "Plug-in on the master: \($0)") + (player.isPluginBypassed ? String(localized: " (bypassed)") : "") }
                   ?? String(localized: "Put an Audio Unit effect on the master")))
        .onAppear { components = AudioPlayer.availablePlugins() }
    }
}

/// The icon of an output: the Mac, headphones, the USB trident for an audio interface, and so on.
enum DeviceIcon {
    static func image(_ kind: OutputDevice.Kind) -> Image {
        switch kind {
        case .builtInSpeakers: return Image(systemName: isLaptop ? "laptopcomputer" : "desktopcomputer")
        case .headphones: return Image(systemName: "headphones")
        case .usb: return Image(nsImage: usbTrident)
        case .bluetooth: return Image(systemName: "hifispeaker.and.homepod")
        case .airPlay: return Image(systemName: "airplayaudio")
        case .display: return Image(systemName: "tv")
        case .thunderbolt: return Image(systemName: "bolt.horizontal")
        case .virtual: return Image(systemName: "app.connected.to.app.below.fill")
        case .aggregate: return Image(systemName: "square.stack.3d.up")
        case .other: return Image(systemName: "hifispeaker")
        }
    }

    /// A Mac with a battery is a laptop (the model names of Apple silicon Macs do not say).
    private static let isLaptop: Bool = {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        return sources.contains { source in
            let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            return description?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }()

    /// The USB mark (three branches from one stem, arrow on top), drawn as a template image.
    private static let usbTrident: NSImage = {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            NSColor.black.set()
            let stem = NSBezierPath()
            stem.lineWidth = 1.4
            stem.lineCapStyle = .round
            stem.move(to: NSPoint(x: 8, y: 2.5)); stem.line(to: NSPoint(x: 8, y: 12))
            // left branch to a circle, right branch to a square
            stem.move(to: NSPoint(x: 8, y: 5)); stem.line(to: NSPoint(x: 4, y: 7.5)); stem.line(to: NSPoint(x: 4, y: 9))
            stem.move(to: NSPoint(x: 8, y: 6.5)); stem.line(to: NSPoint(x: 12, y: 9)); stem.line(to: NSPoint(x: 12, y: 10))
            stem.stroke()
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 8, y: 15)); arrow.line(to: NSPoint(x: 5.8, y: 11.5)); arrow.line(to: NSPoint(x: 10.2, y: 11.5)); arrow.close()
            arrow.fill()
            NSBezierPath(ovalIn: NSRect(x: 2.6, y: 8.6, width: 2.8, height: 2.8)).fill()
            NSBezierPath(rect: NSRect(x: 10.7, y: 9.7, width: 2.6, height: 2.6)).fill()
            NSBezierPath(ovalIn: NSRect(x: 6.6, y: 0.8, width: 2.8, height: 2.8)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
