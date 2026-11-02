-- SoundFinder schema, version 10.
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
    last_scan   REAL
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
    missing       INTEGER NOT NULL DEFAULT 0   -- 1 = the file is gone from its folder; the row is kept
);
CREATE INDEX IF NOT EXISTS idx_sounds_root ON sounds(root_id);
CREATE INDEX IF NOT EXISTS idx_sounds_fingerprint ON sounds(fingerprint) WHERE fingerprint != '';
CREATE INDEX IF NOT EXISTS idx_sounds_missing ON sounds(missing) WHERE missing = 1;

-- Free-form tags, many-to-many.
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
    content='sounds',
    content_rowid='id',
    tokenize='unicode61 remove_diacritics 2'
);

CREATE TRIGGER IF NOT EXISTS sounds_ai AFTER INSERT ON sounds BEGIN
    INSERT INTO sounds_fts(rowid, file_name, folders, library, title, description, designer, keywords)
    VALUES (new.id, new.file_name, new.folders, new.library, new.title, new.description, new.designer, new.keywords);
END;
CREATE TRIGGER IF NOT EXISTS sounds_ad AFTER DELETE ON sounds BEGIN
    INSERT INTO sounds_fts(sounds_fts, rowid, file_name, folders, library, title, description, designer, keywords)
    VALUES ('delete', old.id, old.file_name, old.folders, old.library, old.title, old.description, old.designer, old.keywords);
END;
CREATE TRIGGER IF NOT EXISTS sounds_au
AFTER UPDATE OF file_name, folders, library, title, description, designer, keywords ON sounds BEGIN
    INSERT INTO sounds_fts(sounds_fts, rowid, file_name, folders, library, title, description, designer, keywords)
    VALUES ('delete', old.id, old.file_name, old.folders, old.library, old.title, old.description, old.designer, old.keywords);
    INSERT INTO sounds_fts(rowid, file_name, folders, library, title, description, designer, keywords)
    VALUES (new.id, new.file_name, new.folders, new.library, new.title, new.description, new.designer, new.keywords);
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
CREATE TABLE IF NOT EXISTS playlists (
    id          INTEGER PRIMARY KEY,
    name        TEXT    NOT NULL UNIQUE COLLATE NOCASE,
    created_at  REAL    NOT NULL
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

-- Sentence embeddings of the words that describe each sound (natural-language search).
-- text_hash detects changed descriptions/tags; an empty BLOB means "model knows none of the words".
CREATE TABLE IF NOT EXISTS sound_text_embeddings (
    sound_id   INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
    version    INTEGER NOT NULL,
    text_hash  TEXT    NOT NULL,
    english    BLOB    NOT NULL,
    italian    BLOB    NOT NULL
);

PRAGMA user_version = 10;
