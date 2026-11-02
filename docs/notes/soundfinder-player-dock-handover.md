# SoundFinder: crash fix, columns, new player, dock mode (hand-over)

Written after the second round of work; the first round (path-independent identity, schema v9) is in
`path-independent-identity-*.md`. Nothing is committed.

## Done in this round
- **Project reorganised** into `/Users/dragochristian/soundsearch`: `SoundFinder.xcodeproj`, `SoundFinder/` (app),
  `Tests/`, `docs/` (references, notes), `tools/` (python prototype, old ad-hoc harness sources), `backups/` (DB copies,
  git-ignored). The git repository moved up from the old `Untitled Project/` folder. That folder is now empty except for a
  `.DS_Store`; delete it by hand (the sandbox refused to remove a working directory).
- **Renamed** to SoundFinder (target, product, scheme, app struct). Bundle id follows the product name
  (`devplaceholder.VQXMX0ST.SoundFinder`); preferences and the `SFXLibrary` data folder are carried over on first launch
  (`AppPaths`). `SOUNDFINDER_DATA_DIR=<dir>` runs the app on a throw-away library (used for all GUI testing here, on a copy
  of the real database).
- **Crash** ("No Observable object of type LibraryViewModel found"): reproduced once in the running app (EXC_BREAKPOINT in
  `EnvironmentValues` during an `NSHostingView` layout, report in `~/Library/Logs/DiagnosticReports`). Views now read the
  library/player/display through `@Entry` environment keys with shared defaults (`App/AppEnvironment.swift`), so a hosting
  view that does not inherit the environment can no longer trap. A long arrow-key / playback session afterwards produced no
  crash or report. The exact trigger was not isolated; the class of failure is gone.
- **Scrub bar not moving**: the old `TimelineView` + `Canvas` did not depend on the date, so SwiftUI never redrew the
  playhead. Replaced by the AppKit `WaveformSurface` driven by a display link.
- **Columns**: Channels, Sample Format (`96 kHz · 24 bit`) via schema v10 (`bit_depth`, `MetadataReader.version` 2 re-reads
  files once); Size, Modified, Folder (hidden by default); Match shows by itself when a ranking search runs.
- **Player**: see README "Player" and "How the player works". AVAudioEngine playback, live Normalize/Mono/volume/speed,
  seamless loop, selection with draggable edges, horizontal + vertical zoom, spectrogram, overview strip, channel chips.
- **Dock mode**: ⇧⌘D (⌥⌘D is macOS's own Dock shortcut and was pressed once by mistake during testing; it was pressed again
  immediately, so the system Dock is back to hidden). Persisted across launches.
- **Finder touches**: Favorites section, path bar with folder filter, window title/subtitle, tag dots, file icons.
- **Fixed on the way** (found by the new tests): mono files were 3 dB quieter (mixer pan law, +3 dB compensation); files with
  more than 2 channels played silence (now a cached stereo fold-down, `AudioProcessor.downmixToStereo`).

## Tests
`Tests/run.sh`: 285 checks (identity/migrations/formats + engine rendered offline, player logic, waveform, spectrogram,
surround fold-down). The GUI was driven by hand (computer-use) for: playback + moving playhead, selection, zoom, spectrogram,
dock mode in and out, path bar folder filter, arrow-key stress. Not covered by automated UI tests.

## Known limits / ideas
- Surround files play a fold-down made on first play (ITU-style weights, LFE dropped); the waveform shows all channels.
- Bit depth is empty for mp3/m4a; FLAC bit depth was not tested with a real file.
- The spectrogram is "rough" on purpose (one 2048-point FFT per pixel column, 128 rows, 80 dB).
- Not done: Finder-style back/forward history and a folder tree in the sidebar (the path bar + folder filter cover browsing by
  folder); Italian strings exist for the new UI but the UI is forced to English (`SoundFinderApp.init`).
- `IndexSummary.removed` no longer exists (replaced by `moved`/`missing` in round one).
