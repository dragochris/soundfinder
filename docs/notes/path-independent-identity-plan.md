# Path-independent sound identity (schema v9)

## Context

`sounds.path` is UNIQUE and is the only identity. When a file or folder is moved or renamed,
`SoundRepository.apply` deletes the old row (cascading tags, categories, playlist entries, features,
embeddings) and inserts a new one, so every user-made relation is lost. Goal: a row survives moves and
renames, vanished files become non-destructive `missing` rows, and the user can relocate or purge them.

Project root: `/Users/dragochristian/soundsearch/Untitled Project` (sources in `Untitled Project/Untitled Project/`,
a file-system-synchronized Xcode group, so anything added there is compiled into the app). Nothing is committed.

## Decisions made (not asked)

- **Identity = volume UUID + inode, fingerprint = size + SHA-256(first 64 KiB + last 64 KiB).**
  `fileResourceIdentifier` was checked: it is an opaque blob (inode + a volume-specific value), not documented as
  persistent, so the stored identity is `volumeUUIDStringKey` + `st_ino`. FAT/exFAT inodes are reused after a
  delete, so identity alone is never enough to merge; the fingerprint must always match and identity is only the
  tie-breaker.
- **Backfill happens at scan time**, not in the migration (migration would have to read every file at launch).
  Rows with `fingerprint = ''` whose file still exists get identity filled in on the next rescan, without re-reading
  metadata.
- **Tests**: a command-line runner `Tests/run.sh` + `Tests/IdentityTests.swift`, outside the synchronized group
  (no pbxproj surgery). Verified that the non-UI sources typecheck standalone with
  `swiftc -swift-version 5 -default-isolation MainActor -parse-as-library`.
- **Relocate target must be inside a scanned root** (rows are owned by a root and a rescan marks anything outside
  it missing again). Otherwise an error tells the user to add the folder first.
- `IndexSummary.removed` is replaced by `moved` and `missing` (only `LibraryViewModel` calls `index`, result ignored).
- New UI strings get Italian entries in `Localizable.xcstrings` (the UI is forced to English, translations are kept).

## 1. Schema v9

`Untitled Project/schema.sql`, `Services/Database/DatabaseManager.swift`:

- `sounds` gains `volume_id TEXT NOT NULL DEFAULT ''`, `file_id INTEGER NOT NULL DEFAULT 0`,
  `fingerprint TEXT NOT NULL DEFAULT ''` (`"<size>:<sha256 hex>"`, empty = not computed / unreadable / empty file),
  `missing INTEGER NOT NULL DEFAULT 0`.
- Indexes: `idx_sounds_fingerprint` (partial, `fingerprint != ''`), `idx_sounds_missing` (partial, `missing = 1`).
- `schema.sql`: header and `PRAGMA user_version = 9`; `currentVersion = 9`; migration closure `8:` with the four
  `ALTER TABLE ... ADD COLUMN` + two `CREATE INDEX IF NOT EXISTS`. FTS triggers are untouched (they fire on
  file_name/folders/library/title/... only, which a move updates, so search follows the move).
- Copy the current v8 `schema.sql` to `Tests/fixtures/schema_v8.sql` before editing, for the migration test.

## 2. Scanner (`Services/LibraryScanner.swift`, new `Services/FileIdentity.swift`)

- `nonisolated struct FileIdentity { volumeID, fileID, fingerprint }` with `static func read(url:size:)`
  (CryptoKit `SHA256`, FileHandle; head = `[0, min(64K,size))`, tail = `[max(size-64K, head end), size)` so small
  files are hashed once; size 0 gives an empty fingerprint so empty files are never matched).
- `ScannedSound` gains `volumeID`, `fileID`, `fingerprint`. `KnownFile` gains `hasIdentity` and `missing`.
  `ScanResult` gains `identityUpdates: [(path, FileIdentity)]` for unchanged rows without identity (backfill).
- Skip rule: unchanged only if mtime, size, metaVersion match **and** `!old.missing`; a reappeared missing file is
  re-read and upserted (clears `missing`). Unchanged + no identity -> compute identity only.
- New `LibraryScanner.inspect(url:root:) -> ScannedSound?` (single file, same code path as the walk) for Relocate.

## 3. Apply (`Services/Database/SoundRepository.swift`)

`knownFiles` selects the new columns. `apply(_:rootID:)` returns `ApplyOutcome { inserted, updated, moved, missing }`
and runs in one transaction:

1. Backfill `identityUpdates` by path.
2. For each changed file: path already in `sounds` -> existing upsert (+ identity columns, `missing = 0`);
   otherwise it is a *new path* and goes to move detection.
3. Move detection for new paths with a non-empty fingerprint. Candidates = rows with the same fingerprint
   (`idx_sounds_fingerprint`) that are **gone**: `missing = 1`, or same root and `path` not in `seenPaths`, or other
   root that exists as a directory and `!fileExists(path)`. A candidate on an unmounted root is never eligible, and a
   live file never is (so two live files with equal content are never merged). Three greedy passes, each row claimed
   once, files and candidates in id/path order: (a) same volume+inode, (b) same file name, (c) any.
   Match -> `UPDATE` that row's `root_id, path, file_name, format, duration, sample_rate, channels, file_size,
   file_mtime, library, folders, identity, missing = 0` (edited title/description/designer/keywords kept via the
   existing `metadata_edited` CASE) and carry the analysis forward (`sound_features.file_mtime = new` since the
   fingerprint matches). No match -> `INSERT`.
4. Re-read this root's rows; those whose path is not in `seenPaths` and `missing = 0` get `missing = 1`
   (replaces the `DELETE`). Update `library_roots.last_scan`.

Other repository additions: `missingCount()`, `removeMissing() -> Int` (`DELETE FROM sounds WHERE missing = 1`,
cascade), `rootContaining(path:)` (longest root prefix), `relocate(soundID:to: ScannedSound, rootID:)`
(updates the row like a move; if the target path already belongs to another row, fold that row's tags, categories,
playlist entries and star into the missing one and delete it), `pendingAnalysis` gets `AND s.missing = 0`,
`search` gets `SearchFilters.missingOnly` (`s.missing = 1`, ignores hidden) and selects `s.missing`.

## 4. Indexer (`Services/LibraryIndexer.swift`)

- Keep the unmounted-root guard (`folderNotFound` before anything is touched). Because missing is non-destructive,
  a vanished folder can never lose data either way.
- Summary from `ApplyOutcome`; doc comment rewritten.
- `relocate(soundID:to:) async throws`: resolve the parent dir symlinks like `index(folder:)`, check supported
  extension, find the containing root (`IndexError.notInLibrary`), `inspect` off-main, `repository.relocate`.

## 5. App behaviour / UI

- `Models/Sound.swift`: `var missing = false`; `SearchFilters.missingOnly`.
- `ViewModels/LibraryViewModel.swift`: `missingCount`, `showMissing` (mutually exclusive with `showHidden`, counted in
  `hasActiveFilters`, reset in `clearFilters`), `toggleShowMissing()`, `removeMissingFiles()`,
  `relocate(_ sound:)` (NSOpenPanel starting at the nearest existing ancestor, then `indexer.relocate`, refresh,
  `analyzePending`), `reveal` skips missing sounds, `findSimilar` on a missing sound without a stored vector reports
  that it is missing instead of trying to analyse, "Send to" drops missing files.
- `Views/SoundTableView.swift`: missing rows dimmed (shared `.dimmed(sound)` modifier on every cell) with a small
  "Missing" capsule next to the name; Play and Show in Finder disabled; drag provider returns nil; menu items
  "Relocate…" (single missing sound) and "Remove Missing Files…".
- `Views/SidebarView.swift`: "Missing Files" row with count (shown when count > 0 or active), context menu
  "Remove Missing Files…". `Views/ContentView.swift`: banner while the filter is active + one confirmation alert
  (tags/stars/playlists/edits are lost; files on disk are untouched).
- `Services/AudioPlayer.swift`: `start` returns without setting `errorMessage` for a missing sound.
- `Views/WaveformPaneView.swift`: missing sound shows "File missing" + "Relocate…" instead of loading
  (`missing` added to `LoadKey` so it reloads after relocation); `MetadataEditorView`: Revert disabled when missing.
- `Localizable.xcstrings`: English keys + Italian for: Missing, Missing Files, Relocate…, Remove Missing Files…,
  File missing, the confirmation text, the panel title and the new error messages.

## 6. Tests (`Tests/IdentityTests.swift`, `Tests/run.sh`)

`run.sh` compiles `Models/*.swift`, `Services/**/*.swift` + the test file with
`swiftc -swift-version 5 -default-isolation MainActor -parse-as-library` into a temp dir, runs it, exits non-zero
on failure. Each case uses a temporary folder, real WAVs written with `AVAudioFile` (distinct sine per seed),
a throw-away SQLite file and the repository/indexer APIs; relations are created through repository methods.

- migration: v8 database (from `fixtures/schema_v8.sql`, rows + tag/star/playlist) -> opens at v9, columns present,
  rows intact; next scan backfills fingerprints with unchanged ids; a later move keeps relations.
- move file (also across subfolders + rename): same id, new path/folders/library, tags/stars/category/playlist/
  edited metadata/features kept, no extra row, not marked pending for analysis.
- rename folder: N rows keep ids, library/folders updated, search by the new folder name finds them.
- duplicate with same content: two live rows stay two (relations not shared); deleting one leaves the other
  untouched and the deleted one `missing`; moving one of a pair moves only the gone row.
- delete file: row `missing`, still searchable, relations kept, excluded from `pendingAnalysis`; file restored ->
  `missing` cleared; `removeMissing` deletes row and cascades.
- edit in place: same id, fingerprint/size/mtime updated, relations kept, analysis becomes pending.
- extra: unmounted root (folder renamed away) throws and changes nothing; move between two roots in both scan
  orders; Relocate (inside root, outside root error, target already indexed -> merge).

## Docs (`README.md`)

Use section (rescans, Missing marker, Relocate…, Remove Missing Files…), Layout (`FileIdentity.swift`, `Tests/`),
Data section (identity model, matching rules, backfill, limits), "Current version: 9", how to run
`Tests/run.sh`.

## Verification

1. `bash "Tests/run.sh"` -> all cases pass.
2. `xcodebuild -project "Untitled Project.xcodeproj" -scheme "Untitled Project" -destination 'platform=macOS' build`
   -> BUILD SUCCEEDED, no new warnings.
3. Final report lists changed files, the `IndexSummary` API change, and the known limits: a file edited **and** moved
   between two scans looks like a new file; moves made before the first post-upgrade scan cannot be matched; the
   first rescan after upgrade reads ~128 KB per existing file.
