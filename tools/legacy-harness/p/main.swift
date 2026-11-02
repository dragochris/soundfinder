import Foundation
import AVFoundation
func wav(_ n: String) -> URL {
    let u = URL(fileURLWithPath: "/private/tmp/claude-501/harness/p/\(n).wav")
    let f = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
    let file = try! AVAudioFile(forWriting: u, settings: f.settings)
    let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 44100 * 3)!; b.frameLength = b.frameCapacity
    try! file.write(from: b); return u
}
func snd(_ id: Int64, _ u: URL) -> Sound { Sound(id: id, path: u.path, fileName: u.lastPathComponent, format: "wav", duration: 3, addedAt: Date(), categoryID: nil) }
func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { exit(1) } }
let a = snd(1, wav("a")), b = snd(2, wav("b"))
let p = AudioPlayer()
p.toggle(a);  check(p.isPlaying(a) && p.currentID == 1, "play a")
p.toggle(a);  check(!p.isPlaying(a) && p.currentID == 1, "pause a")
p.toggle(a);  check(p.isPlaying(a), "resume a")
p.toggle(b);  check(p.isPlaying(b) && !p.isPlaying(a) && p.currentID == 2, "play b stops a")
p.stop();     check(p.currentID == nil && !p.isPlaying, "stop")
