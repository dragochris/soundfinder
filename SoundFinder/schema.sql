-- SoundFinder schema, version 13.
-- Applied by DatabaseManager on a fresh database; older databases are upgraded by the
-- migrations in DatabaseManager.swift (keep the two in sync).
-- Connection setup (done in code, not here):
--   PRAGMA foreign_keys = ON;
--   PRAGMA journal_mode = WAL;

-- Folders the user chose to scan. A sound belongs to one root, so a
-- removed root can drop its sounds in one DELETE (ON DELETE CASCADE).
CREATE TABLE IF NOT EXISTS library_roots (
    id          INTEGER PRIMARY KEY,
    path        TEXT    NOT NULL UNIQUE,
    added_at    REAL    NOT NULL,            -- Unix timestamp
    last_scan   REAL,
    settings    TEXT    NOT NULL DEFAULT '{}' -- JSON: automations switched on/off for this folder (absent = global default)
);

-- UCS-style categories: short code + label (+ optional parent label, e.g. "WATER").
CREATE TABLE IF NOT EXISTS categories (
    id          INTEGER PRIMARY KEY,
    code        TEXT    NOT NULL UNIQUE,     -- e.g. "WATRSpl"
    label       TEXT    NOT NULL,            -- e.g. "Water Splash"
    parent      TEXT                         -- optional grouping, e.g. "Water"
);

-- One row per audio file.
CREATE TABLE IF NOT EXISTS sounds (
    id            INTEGER PRIMARY KEY,
    root_id       INTEGER NOT NULL REFERENCES library_roots(id) ON DELETE CASCADE,
    path          TEXT    NOT NULL UNIQUE,   -- absolute path
    file_name     TEXT    NOT NULL,          -- with extension
    format        TEXT    NOT NULL,          -- lowercase extension: wav, aiff, mp3, m4a, flac
    duration      REAL,                      -- seconds; NULL if unreadable
    sample_rate   REAL,
    channels      INTEGER,
    bit_depth     INTEGER,                   -- bits per sample of PCM files (16, 24, 32…); NULL for lossy or unknown
    file_size     INTEGER NOT NULL,
    file_mtime    REAL    NOT NULL,          -- used to skip unchanged files on rescan
    added_at      REAL    NOT NULL,
    changed_at    REAL    NOT NULL DEFAULT 0,  -- when a scan last found the file changed or moved (Library Health)
    library       TEXT    NOT NULL DEFAULT '',  -- first folder under the root (root's own name for loose files)
    folders       TEXT    NOT NULL DEFAULT '',  -- folder path relative to the root, e.g. "ANNO 1/Foley"
    starred       INTEGER NOT NULL DEFAULT 0,
    hidden        INTEGER NOT NULL DEFAULT 0,  -- "Remove": hidden from the library, file untouched
    -- Descriptive metadata. Seeded from the file when scanned; once the user edits it
    -- (metadata_edited = 1) rescans leave it alone. The audio file itself is never modified.
    title         TEXT    NOT NULL DEFAULT '',
    description   TEXT    NOT NULL DEFAULT '',
    designer      TEXT    NOT NULL DEFAULT '',
    keywords      TEXT    NOT NULL DEFAULT '',
    metadata_edited INTEGER NOT NULL DEFAULT 0,
    meta_version  INTEGER NOT NULL DEFAULT 0,  -- MetadataReader.version used to read the file
    -- File identity, so a moved or renamed file keeps its row (and every relation to it).
    -- The path is only where the file was last seen. See LibraryIndexer / SoundRepository.apply.
    volume_id     TEXT    NOT NULL DEFAULT '', -- volume UUID; '' when unknown
    file_id       INTEGER NOT NULL DEFAULT 0,  -- inode on that volume; 0 when unknown
    fingerprint   TEXT    NOT NULL DEFAULT '', -- "<size>:<SHA-256 of first and last 64 KB>"; '' = not computed yet
    missing       INTEGER NOT NULL DEFAULT 0,  -- 1 = the file is gone from its folder; the row is kept
    kind          TEXT    NOT NULL DEFAULT '', -- 'foley', 'design', 'processed', 'music' or '' (not classified)
    kind_inherited INTEGER NOT NULL DEFAULT 0, -- 1 = the type comes from a folder's type (folders.kind), 0 = the sound's own
    kind_review   INTEGER NOT NULL DEFAULT 0,  -- 1 = to look at again (the old "Effects" became Sound design in v13)
    rating        INTEGER NOT NULL DEFAULT 0,  -- 0 (none) ... 5; the star stays a separate "favourite"
    label         INTEGER NOT NULL DEFAULT 0,  -- Finder colour label: 0 none, 1 red ... 7 gray (see ColorLabel)
    -- Where the sound comes from and how it was recorded. Read from iXML/BWF when the file has it,
    -- editable (metadata_edited protects them like the fields above), searchable.
    source        TEXT    NOT NULL DEFAULT '', -- library, vendor or person it came from
    licence       TEXT    NOT NULL DEFAULT '',
    licence_expires REAL,                      -- Unix timestamp; NULL = no expiry
    microphone    TEXT    NOT NULL DEFAULT '',
    location      TEXT    NOT NULL DEFAULT '', -- place name
    latitude      REAL,
    longitude     REAL,
    recorded_at   REAL,                        -- Unix timestamp of the recording (BWF origination date)
    gear          TEXT    NOT NULL DEFAULT '', -- recorder, preamp…
    -- Music, read from the file's tags (RIFF INFO, ID3, MP4, FLAC), and whether the file says it is a loop or a
    -- one-shot: 0 nothing, 1 a loop (ACID loop, sampler loop points, Apple Loop), 2 a one-shot (ACID).
    artist        TEXT    NOT NULL DEFAULT '',
    album         TEXT    NOT NULL DEFAULT '',
    genre         TEXT    NOT NULL DEFAULT '',
    loop_hint     INTEGER NOT NULL DEFAULT 0,
    year          INTEGER,                     -- release year from the tags; NULL = not known
    -- Studio: what plays in a sample (`Instrument`). instrument is the user's decision ('' = not decided);
    -- instrument_guess the proposal that places it until then; instrument_heard the version of Apple's classifier
    -- that listened to it (0 = not listened to).
    instrument    TEXT    NOT NULL DEFAULT '',
    instrument_guess TEXT NOT NULL DEFAULT '',
    instrument_heard INTEGER NOT NULL DEFAULT 0,
    -- Cinema: scene and take of a recording from the set (iXML, BWF description).
    scene         TEXT    NOT NULL DEFAULT '',
    take          TEXT    NOT NULL DEFAULT '',
    -- Music: 'track' (the Club room) or 'sample' (the Studio room). music_role is the user's decision ('' = not
    -- decided); music_role_guess is the app's proposal from the metadata, which places the sound until then
    -- ('' = not worked out yet).
    music_role    TEXT    NOT NULL DEFAULT '',
    music_role_guess TEXT NOT NULL DEFAULT '',
    -- A cover kept by SoundFinder (found online or chosen in Get Info): a file name in the Covers folder beside the
    -- catalogue, shown instead of the one in the audio file. '' = none.
    cover         TEXT    NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_sounds_root ON sounds(root_id);
CREATE INDEX IF NOT EXISTS idx_sounds_fingerprint ON sounds(fingerprint) WHERE fingerprint != '';
CREATE INDEX IF NOT EXISTS idx_sounds_missing ON sounds(missing) WHERE missing = 1;
CREATE INDEX IF NOT EXISTS idx_sounds_hidden ON sounds(hidden) WHERE hidden = 1;
CREATE INDEX IF NOT EXISTS idx_sounds_kind ON sounds(kind) WHERE kind != '';
CREATE INDEX IF NOT EXISTS idx_sounds_rating ON sounds(rating) WHERE rating > 0;
CREATE INDEX IF NOT EXISTS idx_sounds_label ON sounds(label) WHERE label > 0;

-- Free-form tags, many-to-many. A "/" in the name makes a hierarchy: "Ambience/Rain" is a child of
-- "Ambience", and filtering on a tag includes its children.
CREATE TABLE IF NOT EXISTS tags (
    id    INTEGER PRIMARY KEY,
    name  TEXT NOT NULL UNIQUE COLLATE NOCASE
);
CREATE TABLE IF NOT EXISTS sound_tags (
    sound_id  INTEGER NOT NULL REFERENCES sounds(id) ON DELETE CASCADE,
    tag_id    INTEGER NOT NULL REFERENCES tags(id)   ON DELETE CASCADE,
    PRIMARY KEY (sound_id, tag_id)
);
CREATE INDEX IF NOT EXISTS idx_sound_tags_tag ON sound_tags(tag_id);

-- Categories assigned to a sound: zero, one or many.
CREATE TABLE IF NOT EXISTS sound_categories (
    sound_id     INTEGER NOT NULL REFERENCES sounds(id)     ON DELETE CASCADE,
    category_id  INTEGER NOT NULL REFERENCES categories(id) ON DELETE CASCADE,
    PRIMARY KEY (sound_id, category_id)
);
CREATE INDEX IF NOT EXISTS idx_sound_categories_category ON sound_categories(category_id);

-- Full-text index over file name, folder path, library and descriptive metadata
-- (external-content table: no duplicated text). Words are split on punctuation, so
-- "Door_Slam-01.wav" matches "door" and "slam", and a file in "ANNO 1/Foley" matches "foley".
CREATE VIRTUAL TABLE IF NOT EXISTS sounds_fts USING fts5(
    file_name,
    folders,
    library,
    title,
    description,
    designer,
    keywords,
    source,
    licence,
    microphone,
    location,
    gear,
    artist,
    album,
    genre,
    scene,
    take,
    content='sounds',
    content_rowid='id',
    tokenize='unicode61 remove_diacritics 2'
);

CREATE TRIGGER IF NOT EXISTS sounds_ai AFTER INSERT ON sounds BEGIN
    INSERT INTO sounds_fts(rowid, file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear, artist, album, genre, scene, take)
    VALUES (new.id, new.file_name, new.folders, new.library, new.title, new.description, new.designer, new.keywords, new.source, new.licence, new.microphone, new.location, new.gear, new.artist, new.album, new.genre, new.scene, new.take);
END;
CREATE TRIGGER IF NOT EXISTS sounds_ad AFTER DELETE ON sounds BEGIN
    INSERT INTO sounds_fts(sounds_fts, rowid, file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear, artist, album, genre, scene, take)
    VALUES ('delete', old.id, old.file_name, old.folders, old.library, old.title, old.description, old.designer, old.keywords, old.source, old.licence, old.microphone, old.location, old.gear, old.artist, old.album, old.genre, old.scene, old.take);
END;
CREATE TRIGGER IF NOT EXISTS sounds_au
AFTER UPDATE OF file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear, artist, album, genre, scene, take ON sounds BEGIN
    INSERT INTO sounds_fts(sounds_fts, rowid, file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear, artist, album, genre, scene, take)
    VALUES ('delete', old.id, old.file_name, old.folders, old.library, old.title, old.description, old.designer, old.keywords, old.source, old.licence, old.microphone, old.location, old.gear, old.artist, old.album, old.genre, old.scene, old.take);
    INSERT INTO sounds_fts(rowid, file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear, artist, album, genre, scene, take)
    VALUES (new.id, new.file_name, new.folders, new.library, new.title, new.description, new.designer, new.keywords, new.source, new.licence, new.microphone, new.location, new.gear, new.artist, new.album, new.genre, new.scene, new.take);
END;

-- Every indexed word with its document count; used for "Did you mean" suggestions.
CREATE VIRTUAL TABLE IF NOT EXISTS sounds_vocab USING fts5vocab(sounds_fts, 'row');

-- Saved filter presets: a name plus the library/tag/category/starred selection as JSON
-- (tags and categories are stored by name and code, so presets survive re-creating them).
CREATE TABLE IF NOT EXISTS filter_presets (
    id          INTEGER PRIMARY KEY,
    name        TEXT    NOT NULL UNIQUE COLLATE NOCASE,
    filters     TEXT    NOT NULL,
    created_at  REAL    NOT NULL
);

-- Playlists (collections): named lists of sounds, in the order they were added.
-- Lists: the sounds put in by hand (playlist_sounds), plus, when `smart` is on, every sound that passes `rules`
-- (CollectionRules as JSON).
CREATE TABLE IF NOT EXISTS playlists (
    id          INTEGER PRIMARY KEY,
    name        TEXT    NOT NULL UNIQUE COLLATE NOCASE,
    created_at  REAL    NOT NULL,
    smart       INTEGER NOT NULL DEFAULT 0,
    rules       TEXT    NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS playlist_sounds (
    playlist_id  INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
    sound_id     INTEGER NOT NULL REFERENCES sounds(id)    ON DELETE CASCADE,
    position     INTEGER NOT NULL,
    added_at     REAL    NOT NULL,
    PRIMARY KEY (playlist_id, sound_id)
);
CREATE INDEX IF NOT EXISTS idx_playlist_sounds_sound ON playlist_sounds(sound_id);

-- Audio feature vectors (Float32 array, see AudioFeatures.swift) used by Find Similar.
-- An empty vector means "analysis failed", so the file is not retried until it changes.
CREATE TABLE IF NOT EXISTS sound_features (
    sound_id    INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
    version     INTEGER NOT NULL,        -- AudioFeatures.version when computed
    file_mtime  REAL    NOT NULL,        -- sounds.file_mtime when computed; differs => stale
    vector      BLOB    NOT NULL
);

-- CLAP's point for each sound (Clap.swift): what it sounds like, comparable with a description's point. 512 values as
-- 8-bit steps after a 4-byte scale; NULL when the file could not be read (not retried until it changes). A row older
-- than Clap.version or the file is made again.
CREATE TABLE IF NOT EXISTS clap_vectors (
    sound_id    INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
    version     INTEGER NOT NULL,
    file_mtime  REAL    NOT NULL,
    vector      BLOB
);

-- Club tracks already looked up online for their genre, year, album and cover (TrackInfo.swift), so each is asked
-- about once; what was found waits in suggestions.
CREATE TABLE IF NOT EXISTS track_lookups (
    sound_id    INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
    looked_at   REAL    NOT NULL
);

-- Loudness and level of the whole file (LoudnessMeter.swift) and its spectral centroid. NULL loudness
-- means silence (nothing above the -70 LUFS gate); `failed` = the file could not be read, not retried
-- until it changes. A row older than LoudnessAnalyzer.version or the file is recomputed.
CREATE TABLE IF NOT EXISTS sound_analysis (
    sound_id        INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
    version         INTEGER NOT NULL,
    file_mtime      REAL    NOT NULL,
    failed          INTEGER NOT NULL DEFAULT 0,
    loudness        REAL,                    -- integrated, LUFS
    loudness_range  REAL,                    -- LU; NULL under 3 s
    sample_peak     REAL,                    -- dBFS
    true_peak       REAL,                    -- dBTP
    rms             REAL,                    -- dBFS
    centroid        REAL,                    -- Hz, first minute
    layout          TEXT    NOT NULL DEFAULT ''  -- "Stereo", "5.1", "Ambisonics B-format"…
);
CREATE INDEX IF NOT EXISTS idx_sound_analysis_loudness ON sound_analysis(loudness);

-- Folders of a scanned root ('' is the root itself) the user gave something: a type the sounds inside inherit
-- (unless they have their own), a name shown instead of the folder's, an icon.
CREATE TABLE IF NOT EXISTS folders (
    root_id       INTEGER NOT NULL REFERENCES library_roots(id) ON DELETE CASCADE,
    path          TEXT    NOT NULL,
    kind          TEXT    NOT NULL DEFAULT '',
    display_name  TEXT    NOT NULL DEFAULT '',
    icon          TEXT    NOT NULL DEFAULT '',
    PRIMARY KEY (root_id, path)
);

-- Sentence embeddings of the words that describe each sound (natural-language search).
-- text_hash detects changed descriptions/tags; an empty BLOB means "model knows none of the words".
CREATE TABLE IF NOT EXISTS sound_text_embeddings (
    sound_id   INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
    version    INTEGER NOT NULL,
    text_hash  TEXT    NOT NULL,
    english    BLOB    NOT NULL,
    italian    BLOB    NOT NULL
);

-- What the app proposes and the user has not decided yet (or decided: accepted/rejected are kept so a
-- rejected proposal is not made again). Nothing here changes a sound until it is accepted.
CREATE TABLE IF NOT EXISTS suggestions (
    id              INTEGER PRIMARY KEY,
    sound_id        INTEGER NOT NULL REFERENCES sounds(id) ON DELETE CASCADE,
    field           TEXT    NOT NULL,        -- 'kind', 'tag', 'category', 'role' (Music: track or sample), 'instrument',
                                             -- 'genre', 'year', 'album', 'cover' (a file in Covers) found online
    value           TEXT    NOT NULL,
    confidence      REAL    NOT NULL,        -- 0...1
    source          TEXT    NOT NULL,        -- what proposed it: 'folder-names', 'ucs-filename', a model name…
    source_version  INTEGER NOT NULL,
    status          INTEGER NOT NULL DEFAULT 0,  -- 0 pending, 1 accepted, 2 rejected
    created_at      REAL    NOT NULL,
    UNIQUE(sound_id, field, value)
);
CREATE INDEX IF NOT EXISTS idx_suggestions_pending ON suggestions(field, value) WHERE status = 0;

-- Operations log: what was done, when, with what result; `undo` (JSON) when it can be reversed.
CREATE TABLE IF NOT EXISTS operations (
    id        INTEGER PRIMARY KEY,
    date      REAL    NOT NULL,
    kind      TEXT    NOT NULL,              -- 'scan', 'tag', 'suggestion', 'error'…
    summary   TEXT    NOT NULL,
    is_error  INTEGER NOT NULL DEFAULT 0,
    undo      TEXT,
    undone    INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_operations_date ON operations(date);

-- What listening says about a sound: how sure Apple's sound classifier is that it is music (0...1), for the
-- Music proposal. Kept apart from sound_analysis, which is replaced whenever the levels are measured again.
CREATE TABLE IF NOT EXISTS sound_music (
    sound_id   INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
    version    INTEGER NOT NULL,
    file_mtime REAL    NOT NULL,
    score      REAL                     -- NULL when the file could not be listened to
);

-- What the user decided in Review, remembered for a folder or a name prefix so later proposals follow it:
-- accepted 1 proposes that value with high confidence, 0 never proposes it there again.
CREATE TABLE IF NOT EXISTS review_rules (
    field     TEXT    NOT NULL,        -- 'kind', 'tag', 'category'
    scope     TEXT    NOT NULL,        -- 'folder' (key "root_id|folders") or 'prefix' (key "ESM")
    key       TEXT    NOT NULL,
    value     TEXT    NOT NULL,
    accepted  INTEGER NOT NULL,
    PRIMARY KEY (field, scope, key, value)
);

-- Music analysis (sounds of type Music): tempo and key (from the audio, or read from the file name), where the
-- content stops in a cliff (a lossless file made from a lossy one), faults, and a coarse picture of the audio to
-- find the same track in other files.
CREATE TABLE IF NOT EXISTS music_analysis (
    sound_id        INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
    version         INTEGER NOT NULL,
    file_mtime      REAL    NOT NULL,
    failed          INTEGER NOT NULL DEFAULT 0,
    bpm             REAL,
    bpm_confidence  REAL    NOT NULL DEFAULT 0,
    bpm_from_name   INTEGER NOT NULL DEFAULT 0,
    musical_key     TEXT,                    -- "C", "F#", "Am"…
    key_confidence  REAL    NOT NULL DEFAULT 0,
    key_from_name   INTEGER NOT NULL DEFAULT 0,
    cutoff          REAL,                    -- Hz; NULL when the content goes up to the top
    clipping        INTEGER NOT NULL DEFAULT 0,
    dc_offset       REAL    NOT NULL DEFAULT 0,
    lead_silence    REAL    NOT NULL DEFAULT 0,
    tail_silence    REAL    NOT NULL DEFAULT 0,
    picture         BLOB                     -- 128 × 8 band levels for duplicates
);

-- A multichannel sound's own mixdown (JSON: target, per-channel gain/mute/solo/invert/destination, LFE, trim):
-- an instruction; the file is never changed.
CREATE TABLE IF NOT EXISTS mixdowns (
    sound_id  INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
    settings  TEXT    NOT NULL
);

-- Tempo and key set by hand (they win over the music analysis, which never overwrites them); NULL = not set.
CREATE TABLE IF NOT EXISTS music_overrides (
    sound_id     INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
    bpm          REAL,
    musical_key  TEXT
);

-- A sound's edit (JSON: trim, fades, gain, normalize), rendered for listening and export; the file is never
-- changed. history keeps the earlier edits (JSON list of {date, recipe}), to go back to one.
CREATE TABLE IF NOT EXISTS edits (
    sound_id  INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
    recipe    TEXT    NOT NULL DEFAULT '',
    history   TEXT    NOT NULL DEFAULT '[]'
);

-- How many times a sound was used: handed to another application (Open in, dragged out) or exported, and when last.
CREATE TABLE IF NOT EXISTS sound_uses (
    sound_id   INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
    count      INTEGER NOT NULL DEFAULT 0,
    last_used  REAL
);

-- The bench: sounds waiting to be looked at before they are kept in the library. decision: 0 to decide, 1 keep,
-- 2 discard (a discarded sound is hidden; its file is only touched by Print, when asked). slate: what was said at
-- the start of the recording, as heard by speech recognition (a proposal for its name).
CREATE TABLE IF NOT EXISTS bench (
    sound_id  INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
    added_at  REAL    NOT NULL,
    decision  INTEGER NOT NULL DEFAULT 0,
    slate     TEXT
);

-- Parts of a sound to become sounds of their own (seconds into the file), named, kept or left out. Nothing is cut
-- until Print writes the kept ones as new files.
CREATE TABLE IF NOT EXISTS regions (
    id        INTEGER PRIMARY KEY,
    sound_id  INTEGER NOT NULL REFERENCES sounds(id) ON DELETE CASCADE,
    start     REAL    NOT NULL,
    end       REAL    NOT NULL,
    name      TEXT    NOT NULL DEFAULT '',
    keep      INTEGER NOT NULL DEFAULT 1
);
CREATE INDEX IF NOT EXISTS regions_sound ON regions(sound_id);

-- What was imported (Import's history): when, its name (the folder's, or "12 files"), where it came from, and which
-- sounds came in. Where they went is worked out from the sounds as they are now.
CREATE TABLE IF NOT EXISTS imports (
    id          INTEGER PRIMARY KEY,
    date        REAL    NOT NULL,
    title       TEXT    NOT NULL,
    source      TEXT    NOT NULL
);
CREATE TABLE IF NOT EXISTS import_sounds (
    import_id   INTEGER NOT NULL REFERENCES imports(id) ON DELETE CASCADE,
    sound_id    INTEGER NOT NULL REFERENCES sounds(id) ON DELETE CASCADE,
    PRIMARY KEY (import_id, sound_id)
);
CREATE INDEX IF NOT EXISTS import_sounds_sound ON import_sounds(sound_id);

PRAGMA user_version = 26;
