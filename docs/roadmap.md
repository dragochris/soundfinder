# SoundFinder: roadmap from the vision document, and Phase 1 (Base) in detail

## Context

The user handed over the full product vision (sections 0–20): a non-destructive, Lightroom-style sound catalogue for
macOS, with free choice everywhere (every automation optional, the app suggests and the user confirms, originals never
touched, all offline). SoundFinder already covers part of it (catalogue, search, identity/relink, player, dock mode).
Decisions taken with the user: **library up to ~100k files**, start with **Phase 1 (Base)**, **personal use for now**
(GPL/LGPL libraries allowed but kept isolated), **Audio Units only** for plugins in the first version.

Repo: `/Users/dragochristian/soundsearch` (`SoundFinder/` app, `Tests/run.sh`, `docs/`). Nothing committed so far.

## Where we stand (vision → today)

| Area | Today | Missing for Phase 1 |
|---|---|---|
| Catalogue | SQLite + FTS5, schema v10 with migrations, identity + relink, missing files | separate catalogues, per-library settings, cached previews on disk |
| Import | Choose Folder, rescan, BWF/iXML/ID3 read | triage by type, "import without analysing", watched folders, resumable low-priority queue |
| Analysis | duration, format, rate, bit depth, channels, 21-dim feature vector | channel layout, LUFS, true peak, loudness range/dynamics |
| Search/organisation | operators, thesaurus, flat tags, star, categories, playlists, presets | hierarchical tags, colour labels, ratings, dynamic collections, faceted counts, triage mode, cart, licence/recording fields, UCS list |
| Preview / output | AVAudioEngine player, selection, loop, mono, peak normalise, volume, speed, dock | master strip (meter peak+LUFS, device, limiter, mute), LUFS-matched listening |
| Principles | no disk writes | suggestion inbox (pending + confidence + model/version), automation switches global and per library, operations/error log |

Phases 2–5 (plugins/mixdown/binaural/DAW sync; local AI; music + quality + duplicates; editing, export, log history, macOS
integration) stay as in section 20 and get their own plan when Phase 1 is done.

## Status (2026-10-26)

M0–M6 are built and pass `Tests/run.sh` (644 checks). The plan that follows is now `docs/recap-2026-10-18.md`
(phases 0–7), and `docs/stato-rispetto-al-recap.md` says, point by point, what is done. Its Phase 0 and Phase 1
(performance and list) are finished. Measured at 96 319 sounds, SwiftUI's `Table` was *not* fast enough (leaving a
folder blocked the app for ~3 s), so the list is now an AppKit `NSTableView` and the search runs in the background.

Not done from the old plan: Italian strings for the new UI (the recap puts the Italian translation last), a cart
separate from playlists (any playlist exports), spectrogram thumbnails in the preview cache, a gain-reduction display
for the limiter, a map picker for the recording place.

## Phase 1 — milestones (each one builds, passes `Tests/run.sh`, and is checked in the running app)

### M0. Scale baseline (100k)
- Synthetic 100k-row catalogue generator (test tool, not shipped) and timings: search, refresh, sidebar counts, table
  scroll, rescan of an unchanged library.
- Remove the 1 000-row result cap in `LibraryViewModel.refresh` / `SoundRepository.search` (Finder shows everything): page
  rows from SQLite on demand. If SwiftUI `Table` cannot scroll 100k rows smoothly, replace `SoundTableView` with an
  `NSTableView` wrapper (same columns, customisation, menus, drag) — decided by the measurement, not up front.
- Indexes for the new filters as they arrive.

### M1. Catalogue, libraries, settings, suggestions, log (the "freedom" infrastructure)
- **Separate catalogues**: File ▸ New Catalogue / Open Catalogue / recent catalogues; `AppPaths` keeps the current
  `.sqlite`; the existing `SOUNDFINDER_DATA_DIR` stays for tests.
- **Per-library settings** (schema v11): `library_roots` gains a JSON `settings` (analyse, suggest type, suggest tags,
  watch folder, …) with "use global default" for each; global defaults in Settings. Every automation reads
  `effectiveSetting(root, key)`.
- **Suggestion inbox**: table `suggestions(sound_id, field, value, confidence, source, model_version, status, created)`.
  Nothing is applied until accepted. Review sheet built for 100k files: grouped by field and value ("Type = Musical,
  2 340 sounds, ≥ 80 %"), accept/reject a whole group or "all above N %", per folder; never one dialog per file. A sound
  shows its pending suggestions as faint chips.
- **Operations log**: table `operations(id, date, kind, summary, result, undo_payload)` + error entries; a Log window
  (filter, export to text), undo for the last reversible ones (tag/label/rating/collection changes, accepted
  suggestions). Settings switch to turn history off and to clear it.

### M2. Import
- **Import sheet** before a folder is added: subfolders listed with a proposed type (Cinema / Effects / Musical / none),
  from cheap clues (folder and file names, `loop`/`bpm`/key in names, durations, stems); the user can change, confirm in
  bulk, or skip. The type is stored on the root or folder; proposals go to the suggestion inbox, never applied silently.
  The analysis pipeline reads the type (musical-only steps arrive in Phase 4).
- **Import without analysing** (checkbox) and **Analyse…** later on a selection, a folder or a library.
- **Background queue**: one low-priority queue for analysis/previews (`.utility`), pausable, resumes at launch from what
  is missing in the DB (as `pendingAnalysis` already does), progress per library in the status bar.
- **Watched folders** (FSEvents, opt-in per library): new/changed files are scanned automatically via the existing
  `LibraryIndexer`.

### M3. Basic analysis + preview cache
- New `sound_analysis` table (schema v12): integrated LUFS (ITU-R BS.1770-4, K-weighting + gating), sample and true peak
  (4× oversampled), loudness range, crest/dynamic range, channel layout name; `analyzer_version` per row so a change
  recomputes only what is stale. Written by the queue; shown as columns and usable in filters.
- **Preview cache on disk**: overview peaks (and later spectrogram thumbnails) stored by content fingerprint in
  `~/Library/Caches/SoundFinder/` while analysing, so the player and a future mini-waveform column open instantly.
- Player: "Match loudness" listening option (LUFS reference set by the user) next to the existing peak Normalize.

### M4. Organisation
- Hierarchical tags (`tags.parent_id`, typed as `Ambience/Rain`), sidebar tree, filter on a parent includes children.
- Finder colour labels (7) and ratings 0–5 (the star stays as "favourite").
- **Dynamic collections**: saved rules (duration, loudness, centroid, format, rate, bit depth, channels, type, tags,
  label, rating, folder, missing…) with AND/OR, live counts; manual collections = today's playlists.
- **Faceted filters with counts** (format, rate, bit depth, channels, type, label, rating, tag) in a filter bar.
- **Cart / project list**: one per project, export all (copy originals, or render with the listening options) to a folder.
- **Fields**: source, author, licence, expiry; microphone, location (lat/long + place name, map in the editor), recording
  date, gear — read from iXML/BWF where present, editable, searchable.
- **UCS**: optional import of the official UCS category list (CatID, category, subcategory), CatID recognised in UCS-style
  file names as a suggestion.

### M5. Triage mode
Keyboard-only pass over a list: auto-plays each sound; 0–5 rating, 1–7 label, T quick tag with recent tags, H hide,
Space/←/→, accept/reject pending suggestions for that sound. Every change goes to the log and can be undone.

### M6. Master output
Master strip in the player and in dock mode: fader in dB + mute, output device picker, peak and short-term LUFS meter
(tap on the main mixer), optional safety limiter (Apple peak limiter AU). Export asks whether to apply the master. The
`PlaybackEngine` graph gets the two (empty, bypassed) insert points that Phase 2's AU slots will use.

## Answers to section 19 (proposed)

- Size: designed and measured for 100k (M0).
- Embeddings: CLAP converted to Core ML, downloaded on first use; behind a model protocol so it can be swapped (Phase 3).
- DAW sync: standalone app first, Ableton Link for tempo (Phase 2); a plugin only if Link is not enough.
- Requirements: macOS 27, Apple Silicon (as the project already targets).
- Plugins: AU only, hosted out of process via `AVAudioUnit` with the out-of-process option; VST3 later if needed.
- Binaural: Apple's HRTF (`AVAudioEnvironmentNode`/PHASE) first; SOFA profiles later.
- Formats first: mono, stereo, multi-mono, 5.1, 7.1; 7.1.4 and ambisonics with the binaural work.
- Licences: personal use; GPL/LGPL components (Rubber Band, Chromaprint) kept behind interfaces to swap later.
- Models: downloaded on demand, never bundled.

## Verification

- Every milestone: `Tests/run.sh` extended (new cases: catalogue switching, settings resolution, suggestion
  accept/reject/undo, log, import triage proposals, queue resume, LUFS against reference signals — e.g. stereo 1 kHz sine at
  −23 dBFS per channel reads −23.0 LUFS ±0.1 —, true peak, tag hierarchy filters, dynamic collection rules, migrations
  v10→v11→v12 from fixtures).
- `xcodebuild -project SoundFinder.xcodeproj -scheme SoundFinder -destination 'platform=macOS' build` without new warnings.
- M0 timings recorded in `docs/notes/` before and after.
- GUI checked in the running app on `SOUNDFINDER_DATA_DIR` copies (never the real library), with screenshots.
- The vision document is saved as `docs/vision.md`; README updated per milestone. Nothing is committed unless asked.
