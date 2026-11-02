# Path-independent sound identity (schema v9): hand-over

Status: implemented in the working tree, nothing committed. `Tests/run.sh` passes (11 groups, 171 checks) and
`xcodebuild ... build` succeeds (only the existing MetadataReader deprecation warnings).

Project root: /Users/dragochristian/soundsearch/Untitled Project

## Changed / new files (sources under "Untitled Project/")
- schema.sql, Services/Database/DatabaseManager.swift: v9 columns volume_id, file_id, fingerprint, missing; migration 8 -> 9.
- Services/FileIdentity.swift (new): volume UUID + inode + "<size>:<sha256(first+last 64 KB)>".
- Services/LibraryScanner.swift: identity on new/changed files, backfill list for unchanged rows, `inspect(url:root:)`.
- Services/Database/SoundRepository.swift: `apply` returns IndexSummary; move matching (`matchMoves`), missing marking,
  `missingCount`, `removeMissing`, `relocate`, `rootContaining`, `missingOnly` filter, analysis skips missing.
- Services/LibraryIndexer.swift: `relocate(soundID:to:)`, IndexSummary now added/updated/moved/missing/unchanged
  (**`removed` is gone**), new IndexError cases.
- Models/Sound.swift, ViewModels/LibraryViewModel.swift, Services/AudioPlayer.swift, Views/{SoundTableView,SidebarView,
  ContentView,WaveformPaneView,MetadataEditorView}.swift, Localizable.xcstrings (EN keys + IT), README.md.
- Tests/IdentityTests.swift, Tests/run.sh, Tests/fixtures/schema_v8.sql (new, outside the app target).

## Things worth knowing
- A bug in the first FileIdentity draft (UInt64 underflow for files < 64 KB) was caught by the tests, fixed.
- Test temp folders live in ~/Library/Caches/SFXLibraryTests, not $TMPDIR: /var vs /private/var spelling differs between
  Foundation and FileManager.enumerator, which breaks library/folder derivation for roots under /var (pre-existing quirk,
  irrelevant for /Users and /Volumes roots).
- UI was compiled but not driven by hand (no GUI session): worth a quick manual look at the Missing badge, sidebar row,
  banner, Relocate panel and the confirmation alert.
- Known limits are in README ("Sound identity"): edited-and-moved between scans looks new; moves before the first
  post-upgrade rescan cannot be matched; first rescan reads ~128 KB per existing file.
