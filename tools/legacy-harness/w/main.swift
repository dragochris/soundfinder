import Foundation
import AVFoundation
func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { exit(1) } }

// 2 s mono wav: first second silence, second second a 0.5-amplitude square wave
let url = URL(fileURLWithPath: "/private/tmp/claude-501/harness/w/t.wav")
let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
do {
let file = try AVAudioFile(forWriting: url, settings: fmt.settings)
let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 88200)!
buf.frameLength = 88200
for i in 0..<88200 { buf.floatChannelData![0][i] = i < 44100 ? 0 : (i % 100 < 50 ? 0.5 : -0.5) }
try file.write(from: buf)
}

let peaks = WaveformLoader.read(url: url, buckets: 100)!
check(peaks.minimums.count == 100 && abs(peaks.duration - 2.0) < 0.001, "100 buckets, 2 s")
check(peaks.maximums[10] == 0 && peaks.minimums[10] == 0, "first half silent")
check(abs(peaks.maximums[75] - 0.5) < 0.001 && abs(peaks.minimums[75] + 0.5) < 0.001, "second half ±0.5")
check(WaveformLoader.read(url: URL(fileURLWithPath: "/nonexistent.wav"), buckets: 10) == nil, "unreadable -> nil")

// Region playback
let sound = Sound(id: 1, path: url.path, fileName: "t.wav", format: "wav", duration: 2, addedAt: Date(), library: "x", folders: "", starred: false)
let player = AudioPlayer()
func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

player.playRegion(sound, 0.5...0.8)
check(player.isPlaying(sound) && player.region == 0.5...0.8, "region started")
spin(0.25)
check(player.isPlaying(sound) && player.currentTime >= 0.5 && player.currentTime <= 0.8, "inside region: \(player.currentTime)")
spin(0.5)
check(!player.isPlaying && player.currentID == 1 && abs(player.currentTime - 0.5) < 0.05, "stopped at region end, rewound: \(player.currentTime)")

player.toggle(sound)
check(player.isPlaying(sound), "resume replays region")
spin(0.5)
check(!player.isPlaying, "stops again at region end")

player.setLooping(true)
player.playRegion(sound, 0.2...0.4)
spin(0.7)
check(player.isPlaying(sound) && player.currentTime >= 0.2 && player.currentTime <= 0.4, "loop repeats region: \(player.currentTime)")
player.clearRegion()
check(player.region == nil, "region cleared")
player.setLooping(false)

player.seek(sound, to: 1.5)
check(player.isPlaying(sound) && player.currentTime >= 1.5 && player.region == nil, "seek plays from point: \(player.currentTime)")
player.stop()
check(player.currentID == nil, "stop")
