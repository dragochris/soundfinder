# Performance with 100 000 sounds (M0, 17 Oct 2026)

`tools/bench/run.sh 100000` builds a synthetic catalogue (40 libraries, 200 tags, 3 tags per sound, 60 categories,
20 playlists) and times the repository queries, optimised build (-O), Apple Silicon.

| Query | Before | After |
|---|---|---|
| search, everything (100k rows) | 167 ms | same (now used without a row cap) |
| search, first 1 000 | 15 ms | — |
| search "door" | 61 ms | — |
| search "door slam -metal" | 22 ms | — |
| tags() with counts | 457 ms | 368 ms (count subquery); only run after an edit or a scan now |
| tagsBySound() | 143 ms | only after an edit or a scan |
| categories() | 55 ms | 46 ms |
| libraries(), counts, knownFiles, pendingAnalysis | 15–36 ms each | — |

Changes:
- `LibraryViewModel.refresh` re-reads tags, categories, libraries and per-sound tags only when something changed
  (`markCatalogChanged`), not on every search keystroke. Before, each keystroke cost ~0.9 s of queries at 100k.
- The 1 000-row cap on results is gone: the list shows everything, like Finder. SwiftUI `Table` (NSTableView inside)
  displayed and scrolled the 100k rows in the running app; it stays until a measurement says otherwise.
- Searching waits for a 140 ms pause in typing.
- Analysis skips sounds whose scanned folder is not reachable (the synthetic catalogue points at an unmounted drive and
  the app was trying, and failing, to analyse all 100k files at launch).

Still to do at this scale: a partial index on hidden sounds for the tag counts (schema v11), and a persistent on-disk
preview cache (M3).
