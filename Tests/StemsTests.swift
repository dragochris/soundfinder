import Foundation

// Phase 7: stems with Demucs (installed apart). A stand-in script behaves like `demucs -n htdemucs -o OUT FILE`.

private func testStems(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("stems")
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("song.wav")
    try writeConstantWAV(source, values: [0.2, 0.2], frames: 4_410)
    let fake = dir.appendingPathComponent("demucs")
    try """
    #!/bin/sh
    # stand-in for demucs: -n MODEL -o OUT FILE
    out="$4"; file="$5"; name=$(basename "$file"); name="${name%.*}"
    mkdir -p "$out/htdemucs/$name"
    echo "  50%|█████     | 1/2" 1>&2
    for stem in vocals drums bass other; do cp "$file" "$out/htdemucs/$name/$stem.wav"; done
    echo " 100%|██████████| 2/2" 1>&2
    """.write(to: fake, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

    equal(Stems.findDemucs(chosen: fake.path)?.path ?? "", fake.path, "the chosen demucs command is used")
    let folder = dir.appendingPathComponent("cache")
    let seen = Seen()
    let stems = try await Stems.separate(source, into: folder, demucs: fake) { seen.add($0) }
    equal(stems.map(\.lastPathComponent), ["vocals.wav", "drums.wav", "bass.wav", "other.wav"], "four stems")
    check(stems.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "kept in the cache folder")
    check(FileManager.default.fileExists(atPath: source.path), "the sound itself is untouched")
    try await Task.sleep(for: .milliseconds(100))
    check(seen.values.contains(0.5) || seen.values.contains(1), "progress is read from Demucs: \(seen.values)")

    let failing = dir.appendingPathComponent("broken")
    try "#!/bin/sh\nexit 3\n".write(to: failing, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failing.path)
    var failed = false
    do { _ = try await Stems.separate(source, into: folder, demucs: failing) { _ in } } catch StemsError.failed(3) { failed = true }
    check(failed, "a Demucs that fails is reported with its status")
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Double] = []
    func add(_ value: Double) { lock.lock(); list.append(value); lock.unlock() }
    var values: [Double] { lock.lock(); defer { lock.unlock() }; return list }
}

let stemsTests: [TestCase] = [
    ("stems", testStems),
]
