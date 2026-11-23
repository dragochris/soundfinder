import Foundation
import SQLite3

nonisolated enum DatabaseError: LocalizedError {
    case open(String)
    case sql(String)

    var errorDescription: String? {
        switch self {
        case .open(let message), .sql(let message): return message
        }
    }
}

nonisolated enum SQLValue {
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)
    case null
}

/// Read access to the current row of a statement.
nonisolated struct Row {
    fileprivate let statement: OpaquePointer

    func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func data(_ column: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }
    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
    func text(_ column: Int32) -> String {
        guard let cString = sqlite3_column_text(statement, column) else { return "" }
        return String(cString: cString)
    }
}

/// Thin wrapper over the system SQLite3 C API. One connection is used by one thread at a time: the main
/// connection on the main thread, the list reader's own connection on its queue (SQLite's WAL mode lets
/// the two run together).
nonisolated final class DatabaseManager: @unchecked Sendable {
    private var handle: OpaquePointer?

    /// - Parameter schemaURL: overrides the bundled schema.sql (used by tests and tools).
    init(url: URL, schemaURL: URL? = nil) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &handle) == SQLITE_OK else {
            throw DatabaseError.open(lastErrorMessage)
        }
        try execute("PRAGMA foreign_keys = ON; PRAGMA journal_mode = WAL; PRAGMA busy_timeout = 3000;")
        try migrate(schemaURL: schemaURL)
    }

    deinit { sqlite3_close(handle) }

    // MARK: - Schema

    /// Version that schema.sql creates. Bump it together with a new entry in `migrations`.
    static let currentVersion = 26

    /// `migrations[n]` upgrades a database from version n to n + 1.
    private static let migrations: [Int: (DatabaseManager) throws -> Void] = [
        // v1 -> v2: a sound can have several categories. The old sounds.category_id column
        // stays in place but unused (SQLite cannot drop a column that has a foreign key).
        1: { db in
            try db.execute("""
            CREATE TABLE IF NOT EXISTS sound_categories (
                sound_id     INTEGER NOT NULL REFERENCES sounds(id)     ON DELETE CASCADE,
                category_id  INTEGER NOT NULL REFERENCES categories(id) ON DELETE CASCADE,
                PRIMARY KEY (sound_id, category_id)
            );
            CREATE INDEX IF NOT EXISTS idx_sound_categories_category ON sound_categories(category_id);
            INSERT OR IGNORE INTO sound_categories(sound_id, category_id)
                SELECT id, category_id FROM sounds WHERE category_id IS NOT NULL;
            """)
        },
        // v2 -> v3: library + folder path (searchable), starred flag, "did you mean" vocabulary.
        2: { db in
            // Order matters: fill the new columns while no triggers or FTS table exist,
            // then recreate the FTS table and rebuild it from `sounds`.
            try db.execute("""
            ALTER TABLE sounds ADD COLUMN library TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN folders TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN starred INTEGER NOT NULL DEFAULT 0;
            DROP TRIGGER IF EXISTS sounds_ai;
            DROP TRIGGER IF EXISTS sounds_ad;
            DROP TRIGGER IF EXISTS sounds_au;
            DROP TABLE IF EXISTS sounds_fts;
            """)
            let rows = try db.query(
                "SELECT s.id, s.path, r.path FROM sounds s JOIN library_roots r ON r.id = s.root_id"
            ) { (id: $0.int(0), path: $0.text(1), root: $0.text(2)) }
            for row in rows {
                let parts = LibraryPath.parts(root: row.root, path: row.path)
                try db.run(
                    "UPDATE sounds SET library = ?, folders = ? WHERE id = ?",
                    [.text(parts.library), .text(parts.folders), .int(row.id)])
            }
            try db.execute("""
            CREATE VIRTUAL TABLE sounds_fts USING fts5(
                file_name, folders, library,
                content='sounds', content_rowid='id',
                tokenize='unicode61 remove_diacritics 2'
            );
            CREATE TRIGGER sounds_ai AFTER INSERT ON sounds BEGIN
                INSERT INTO sounds_fts(rowid, file_name, folders, library)
                VALUES (new.id, new.file_name, new.folders, new.library);
            END;
            CREATE TRIGGER sounds_ad AFTER DELETE ON sounds BEGIN
                INSERT INTO sounds_fts(sounds_fts, rowid, file_name, folders, library)
                VALUES ('delete', old.id, old.file_name, old.folders, old.library);
            END;
            CREATE TRIGGER sounds_au AFTER UPDATE OF file_name, folders, library ON sounds BEGIN
                INSERT INTO sounds_fts(sounds_fts, rowid, file_name, folders, library)
                VALUES ('delete', old.id, old.file_name, old.folders, old.library);
                INSERT INTO sounds_fts(rowid, file_name, folders, library)
                VALUES (new.id, new.file_name, new.folders, new.library);
            END;
            CREATE VIRTUAL TABLE IF NOT EXISTS sounds_vocab USING fts5vocab(sounds_fts, 'row');
            INSERT INTO sounds_fts(sounds_fts) VALUES('rebuild');
            """)
        },
        // v3 -> v4: saved filter presets.
        3: { db in
            try db.execute("""
            CREATE TABLE IF NOT EXISTS filter_presets (
                id          INTEGER PRIMARY KEY,
                name        TEXT    NOT NULL UNIQUE COLLATE NOCASE,
                filters     TEXT    NOT NULL,
                created_at  REAL    NOT NULL
            );
            """)
        },
        // v4 -> v5: hidden clips and playlists.
        4: { db in
            try db.execute("""
            ALTER TABLE sounds ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0;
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
            """)
        },
        // v5 -> v6: audio feature vectors for Find Similar.
        5: { db in
            try db.execute("""
            CREATE TABLE IF NOT EXISTS sound_features (
                sound_id    INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
                version     INTEGER NOT NULL,
                file_mtime  REAL    NOT NULL,
                vector      BLOB    NOT NULL
            );
            """)
        },
        // v6 -> v7: editable descriptive metadata, searchable. The FTS table gains four columns,
        // so it is dropped and rebuilt (the vocabulary view depends on it).
        6: { db in
            try db.execute("""
            ALTER TABLE sounds ADD COLUMN title TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN description TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN designer TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN keywords TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN metadata_edited INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE sounds ADD COLUMN meta_version INTEGER NOT NULL DEFAULT 0;
            DROP TRIGGER IF EXISTS sounds_ai;
            DROP TRIGGER IF EXISTS sounds_ad;
            DROP TRIGGER IF EXISTS sounds_au;
            DROP TABLE IF EXISTS sounds_vocab;
            DROP TABLE IF EXISTS sounds_fts;
            CREATE VIRTUAL TABLE sounds_fts USING fts5(
                file_name, folders, library, title, description, designer, keywords,
                content='sounds', content_rowid='id',
                tokenize='unicode61 remove_diacritics 2'
            );
            CREATE TRIGGER sounds_ai AFTER INSERT ON sounds BEGIN
                INSERT INTO sounds_fts(rowid, file_name, folders, library, title, description, designer, keywords)
                VALUES (new.id, new.file_name, new.folders, new.library, new.title, new.description, new.designer, new.keywords);
            END;
            CREATE TRIGGER sounds_ad AFTER DELETE ON sounds BEGIN
                INSERT INTO sounds_fts(sounds_fts, rowid, file_name, folders, library, title, description, designer, keywords)
                VALUES ('delete', old.id, old.file_name, old.folders, old.library, old.title, old.description, old.designer, old.keywords);
            END;
            CREATE TRIGGER sounds_au
            AFTER UPDATE OF file_name, folders, library, title, description, designer, keywords ON sounds BEGIN
                INSERT INTO sounds_fts(sounds_fts, rowid, file_name, folders, library, title, description, designer, keywords)
                VALUES ('delete', old.id, old.file_name, old.folders, old.library, old.title, old.description, old.designer, old.keywords);
                INSERT INTO sounds_fts(rowid, file_name, folders, library, title, description, designer, keywords)
                VALUES (new.id, new.file_name, new.folders, new.library, new.title, new.description, new.designer, new.keywords);
            END;
            CREATE VIRTUAL TABLE sounds_vocab USING fts5vocab(sounds_fts, 'row');
            INSERT INTO sounds_fts(sounds_fts) VALUES('rebuild');
            """)
        },
        // v7 -> v8: text embeddings for natural-language search.
        7: { db in
            try db.execute("""
            CREATE TABLE IF NOT EXISTS sound_text_embeddings (
                sound_id   INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
                version    INTEGER NOT NULL,
                text_hash  TEXT    NOT NULL,
                english    BLOB    NOT NULL,
                italian    BLOB    NOT NULL
            );
            """)
        },
        // v8 -> v9: a sound's identity no longer is its path. Volume + inode and a content
        // fingerprint let a moved or renamed file keep its row; `missing` replaces deleting rows
        // whose file vanished. Existing rows get their identity filled in by the next scan.
        8: { db in
            try db.execute("""
            ALTER TABLE sounds ADD COLUMN volume_id TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN file_id INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE sounds ADD COLUMN fingerprint TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN missing INTEGER NOT NULL DEFAULT 0;
            CREATE INDEX IF NOT EXISTS idx_sounds_fingerprint ON sounds(fingerprint) WHERE fingerprint != '';
            CREATE INDEX IF NOT EXISTS idx_sounds_missing ON sounds(missing) WHERE missing = 1;
            """)
        },
        // v9 -> v10: bit depth, shown with the sample rate ("96 kHz · 24 bit"). It is read from the
        // file, so MetadataReader.version went up and the next scan fills it in for existing sounds.
        9: { db in
            try db.execute("ALTER TABLE sounds ADD COLUMN bit_depth INTEGER;")
        },
        // v10 -> v11: the user's freedom. Per-folder automation settings, the sound's type (set only by the
        // user), proposals waiting for a decision, and the operations log.
        10: { db in
            try db.execute("""
            ALTER TABLE library_roots ADD COLUMN settings TEXT NOT NULL DEFAULT '{}';
            ALTER TABLE sounds ADD COLUMN kind TEXT NOT NULL DEFAULT '';
            CREATE INDEX IF NOT EXISTS idx_sounds_hidden ON sounds(hidden) WHERE hidden = 1;
            CREATE INDEX IF NOT EXISTS idx_sounds_kind ON sounds(kind) WHERE kind != '';
            CREATE TABLE IF NOT EXISTS suggestions (
                id              INTEGER PRIMARY KEY,
                sound_id        INTEGER NOT NULL REFERENCES sounds(id) ON DELETE CASCADE,
                field           TEXT    NOT NULL,
                value           TEXT    NOT NULL,
                confidence      REAL    NOT NULL,
                source          TEXT    NOT NULL,
                source_version  INTEGER NOT NULL,
                status          INTEGER NOT NULL DEFAULT 0,
                created_at      REAL    NOT NULL,
                UNIQUE(sound_id, field, value)
            );
            CREATE INDEX IF NOT EXISTS idx_suggestions_pending ON suggestions(field, value) WHERE status = 0;
            CREATE TABLE IF NOT EXISTS operations (
                id        INTEGER PRIMARY KEY,
                date      REAL    NOT NULL,
                kind      TEXT    NOT NULL,
                summary   TEXT    NOT NULL,
                is_error  INTEGER NOT NULL DEFAULT 0,
                undo      TEXT,
                undone    INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS idx_operations_date ON operations(date);
            """)
        },
        // v11 -> v12: loudness analysis, ratings and colour labels, where a sound comes from and how it
        // was recorded (searchable, so the FTS table is rebuilt with five more columns), smart collections.
        // The recording fields are read from the file, so MetadataReader.version went up as well.
        11: { db in
            try db.execute("""
            ALTER TABLE sounds ADD COLUMN rating INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE sounds ADD COLUMN label INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE sounds ADD COLUMN source TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN licence TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN licence_expires REAL;
            ALTER TABLE sounds ADD COLUMN microphone TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN location TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN latitude REAL;
            ALTER TABLE sounds ADD COLUMN longitude REAL;
            ALTER TABLE sounds ADD COLUMN recorded_at REAL;
            ALTER TABLE sounds ADD COLUMN gear TEXT NOT NULL DEFAULT '';
            CREATE INDEX IF NOT EXISTS idx_sounds_rating ON sounds(rating) WHERE rating > 0;
            CREATE INDEX IF NOT EXISTS idx_sounds_label ON sounds(label) WHERE label > 0;
            CREATE TABLE IF NOT EXISTS sound_analysis (
                sound_id        INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
                version         INTEGER NOT NULL,
                file_mtime      REAL    NOT NULL,
                failed          INTEGER NOT NULL DEFAULT 0,
                loudness        REAL,
                loudness_range  REAL,
                sample_peak     REAL,
                true_peak       REAL,
                rms             REAL,
                centroid        REAL,
                layout          TEXT    NOT NULL DEFAULT ''
            );
            CREATE INDEX IF NOT EXISTS idx_sound_analysis_loudness ON sound_analysis(loudness);
            CREATE TABLE IF NOT EXISTS smart_collections (
                id          INTEGER PRIMARY KEY,
                name        TEXT    NOT NULL UNIQUE COLLATE NOCASE,
                rules       TEXT    NOT NULL,
                created_at  REAL    NOT NULL
            );
            DROP TRIGGER IF EXISTS sounds_ai;
            DROP TRIGGER IF EXISTS sounds_ad;
            DROP TRIGGER IF EXISTS sounds_au;
            DROP TABLE IF EXISTS sounds_vocab;
            DROP TABLE IF EXISTS sounds_fts;
            CREATE VIRTUAL TABLE sounds_fts USING fts5(
                file_name, folders, library, title, description, designer, keywords,
                source, licence, microphone, location, gear,
                content='sounds', content_rowid='id',
                tokenize='unicode61 remove_diacritics 2'
            );
            CREATE TRIGGER sounds_ai AFTER INSERT ON sounds BEGIN
                INSERT INTO sounds_fts(rowid, file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear)
                VALUES (new.id, new.file_name, new.folders, new.library, new.title, new.description, new.designer, new.keywords, new.source, new.licence, new.microphone, new.location, new.gear);
            END;
            CREATE TRIGGER sounds_ad AFTER DELETE ON sounds BEGIN
                INSERT INTO sounds_fts(sounds_fts, rowid, file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear)
                VALUES ('delete', old.id, old.file_name, old.folders, old.library, old.title, old.description, old.designer, old.keywords, old.source, old.licence, old.microphone, old.location, old.gear);
            END;
            CREATE TRIGGER sounds_au
            AFTER UPDATE OF file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear ON sounds BEGIN
                INSERT INTO sounds_fts(sounds_fts, rowid, file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear)
                VALUES ('delete', old.id, old.file_name, old.folders, old.library, old.title, old.description, old.designer, old.keywords, old.source, old.licence, old.microphone, old.location, old.gear);
                INSERT INTO sounds_fts(rowid, file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear)
                VALUES (new.id, new.file_name, new.folders, new.library, new.title, new.description, new.designer, new.keywords, new.source, new.licence, new.microphone, new.location, new.gear);
            END;
            CREATE VIRTUAL TABLE sounds_vocab USING fts5vocab(sounds_fts, 'row');
            INSERT INTO sounds_fts(sounds_fts) VALUES('rebuild');
            """)
        },
        // v12 -> v13: four types instead of three (Cinema becomes Foley/Field, Effects becomes Sound design and is
        // marked to look at again, Musical stays Music), types a folder passes to the sounds inside, folder names
        // and icons, and lists that are playlists and smart collections at once (the smart collections move in).
        12: { db in
            try db.execute("""
            ALTER TABLE sounds ADD COLUMN kind_inherited INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE sounds ADD COLUMN kind_review INTEGER NOT NULL DEFAULT 0;
            UPDATE sounds SET kind = 'foley' WHERE kind = 'cinema';
            UPDATE sounds SET kind = 'design', kind_review = 1 WHERE kind = 'effects';
            UPDATE suggestions SET value = 'foley' WHERE field = 'kind' AND value = 'cinema';
            UPDATE suggestions SET value = 'design' WHERE field = 'kind' AND value = 'effects';
            CREATE TABLE IF NOT EXISTS folders (
                root_id       INTEGER NOT NULL REFERENCES library_roots(id) ON DELETE CASCADE,
                path          TEXT    NOT NULL,
                kind          TEXT    NOT NULL DEFAULT '',
                display_name  TEXT    NOT NULL DEFAULT '',
                icon          TEXT    NOT NULL DEFAULT '',
                PRIMARY KEY (root_id, path)
            );
            ALTER TABLE playlists ADD COLUMN smart INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE playlists ADD COLUMN rules TEXT NOT NULL DEFAULT '';
            """)
            let collections = try db.query("SELECT name, rules, created_at FROM smart_collections ORDER BY id") {
                (name: $0.text(0), rules: $0.text(1), created: $0.double(2))
            }
            for collection in collections {
                var rules = CollectionRules(json: collection.rules)
                for index in rules.rules.indices where rules.rules[index].field == .kind {
                    rules.rules[index].value = SoundKind.storedValue(rules.rules[index].value)
                }
                var name = collection.name
                while try db.query("SELECT 1 FROM playlists WHERE name = ?", [.text(name)], map: { $0.int(0) }).first != nil {
                    name += " (Smart)"
                }
                try db.run(
                    "INSERT INTO playlists(name, created_at, smart, rules) VALUES(?, ?, 1, ?)",
                    [.text(name), .double(collection.created), .text(rules.json)])
            }
            try db.execute("DROP TABLE IF EXISTS smart_collections;")
        },
        // v13 -> v14: the Music score from listening, and the rules Review learns from the user's decisions.
        13: { db in
            try db.execute("""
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
            """)
        },
        // v14 -> v15: when a scan last found a file changed or moved, for Library Health.
        14: { db in
            try db.execute("ALTER TABLE sounds ADD COLUMN changed_at REAL NOT NULL DEFAULT 0;")
        },
        // v15 -> v16: the music analysis (tempo, key, losslessness, faults, the picture for duplicates).
        15: { db in
            try db.execute("""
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
            """)
        },
        // v16 -> v17: a sound's own mixdown.
        16: { db in
            try db.execute("""
            -- A multichannel sound's own mixdown (JSON: target, per-channel gain/mute/solo/invert/destination, LFE, trim):
            -- an instruction; the file is never changed.
            CREATE TABLE IF NOT EXISTS mixdowns (
                sound_id  INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
                settings  TEXT    NOT NULL
            );
            """)
        },
        // v17 -> v18: tempo and key set by hand, and edits (trim, fades, gain, normalize) with their history.
        17: { db in
            try db.execute("""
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
            """)
        },
        // v19 -> v20: the bench (sounds to look at before keeping them) and regions to cut out of them.
        19: { db in
            try db.execute("""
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
            """)
        },
        // v25 -> v26: Import's history.
        25: { db in
            try db.execute("""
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
            """)
        },
        // v24 -> v25: covers kept by SoundFinder, and which Club tracks were looked up online.
        24: { db in
            try db.execute("""
            ALTER TABLE sounds ADD COLUMN cover TEXT NOT NULL DEFAULT '';
            CREATE TABLE IF NOT EXISTS track_lookups (
                sound_id    INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
                looked_at   REAL    NOT NULL
            );
            """)
        },
        // v23 -> v24: CLAP's point for each sound (search by what it sounds like).
        23: { db in
            try db.execute("""
            CREATE TABLE IF NOT EXISTS clap_vectors (
                sound_id    INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
                version     INTEGER NOT NULL,
                file_mtime  REAL    NOT NULL,
                vector      BLOB
            );
            """)
        },
        // v22 -> v23: Studio's instrument (decided, proposed, heard), Cinema's scene and take (searchable: the index is
        // rebuilt). Scene and take are read from the file, so MetadataReader.version went up.
        22: { db in
            try db.execute("""
            ALTER TABLE sounds ADD COLUMN instrument TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN instrument_guess TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN instrument_heard INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE sounds ADD COLUMN scene TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN take TEXT NOT NULL DEFAULT '';
            DROP TRIGGER IF EXISTS sounds_ai;
            DROP TRIGGER IF EXISTS sounds_ad;
            DROP TRIGGER IF EXISTS sounds_au;
            DROP TABLE IF EXISTS sounds_vocab;
            DROP TABLE IF EXISTS sounds_fts;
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

            CREATE VIRTUAL TABLE IF NOT EXISTS sounds_vocab USING fts5vocab(sounds_fts, 'row');
            INSERT INTO sounds_fts(sounds_fts) VALUES('rebuild');
            """)
        },
        // v21 -> v22: Club's collection. The release year, and artist, album and genre in the search index (rebuilt).
        21: { db in
            try db.execute("""
            ALTER TABLE sounds ADD COLUMN year INTEGER;
            DROP TRIGGER IF EXISTS sounds_ai;
            DROP TRIGGER IF EXISTS sounds_ad;
            DROP TRIGGER IF EXISTS sounds_au;
            DROP TABLE IF EXISTS sounds_vocab;
            DROP TABLE IF EXISTS sounds_fts;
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
                content='sounds',
                content_rowid='id',
                tokenize='unicode61 remove_diacritics 2'
            );

            CREATE TRIGGER IF NOT EXISTS sounds_ai AFTER INSERT ON sounds BEGIN
                INSERT INTO sounds_fts(rowid, file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear, artist, album, genre)
                VALUES (new.id, new.file_name, new.folders, new.library, new.title, new.description, new.designer, new.keywords, new.source, new.licence, new.microphone, new.location, new.gear, new.artist, new.album, new.genre);
            END;
            CREATE TRIGGER IF NOT EXISTS sounds_ad AFTER DELETE ON sounds BEGIN
                INSERT INTO sounds_fts(sounds_fts, rowid, file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear, artist, album, genre)
                VALUES ('delete', old.id, old.file_name, old.folders, old.library, old.title, old.description, old.designer, old.keywords, old.source, old.licence, old.microphone, old.location, old.gear, old.artist, old.album, old.genre);
            END;
            CREATE TRIGGER IF NOT EXISTS sounds_au
            AFTER UPDATE OF file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear, artist, album, genre ON sounds BEGIN
                INSERT INTO sounds_fts(sounds_fts, rowid, file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear, artist, album, genre)
                VALUES ('delete', old.id, old.file_name, old.folders, old.library, old.title, old.description, old.designer, old.keywords, old.source, old.licence, old.microphone, old.location, old.gear, old.artist, old.album, old.genre);
                INSERT INTO sounds_fts(rowid, file_name, folders, library, title, description, designer, keywords, source, licence, microphone, location, gear, artist, album, genre)
                VALUES (new.id, new.file_name, new.folders, new.library, new.title, new.description, new.designer, new.keywords, new.source, new.licence, new.microphone, new.location, new.gear, new.artist, new.album, new.genre);
            END;

            CREATE VIRTUAL TABLE IF NOT EXISTS sounds_vocab USING fts5vocab(sounds_fts, 'row');
            INSERT INTO sounds_fts(sounds_fts) VALUES('rebuild');
            """)
        },
        // v20 -> v21: the rooms. Music tags and loop information read from the files (MetadataReader.version went
        // up, so the next scan fills them in), and whether a Music sound is a track or a sample.
        20: { db in
            try db.execute("""
            ALTER TABLE sounds ADD COLUMN artist TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN album TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN genre TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN loop_hint INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE sounds ADD COLUMN music_role TEXT NOT NULL DEFAULT '';
            ALTER TABLE sounds ADD COLUMN music_role_guess TEXT NOT NULL DEFAULT '';
            """)
        },
        // v18 -> v19: how many times each sound was used.
        18: { db in
            try db.execute("""
            -- How many times a sound was used: handed to another application (Open in, dragged out) or exported, and when last.
            CREATE TABLE IF NOT EXISTS sound_uses (
                sound_id   INTEGER PRIMARY KEY REFERENCES sounds(id) ON DELETE CASCADE,
                count      INTEGER NOT NULL DEFAULT 0,
                last_used  REAL
            );
            """)
        },
    ]

    /// Fresh database: apply schema.sql. Older database: run the missing migrations in order.
    /// PRAGMA user_version tracks the version.
    private func migrate(schemaURL: URL?) throws {
        var version = try query("PRAGMA user_version") { Int($0.int(0)) }.first ?? 0
        if version == 0 {
            guard let url = schemaURL ?? Bundle.main.url(forResource: "schema", withExtension: "sql"),
                  let sql = try? String(contentsOf: url, encoding: .utf8) else {
                throw DatabaseError.open("schema.sql not found in app bundle")
            }
            try execute(sql)
            return
        }
        while version < Self.currentVersion {
            guard let migration = Self.migrations[version] else {
                throw DatabaseError.open("No migration from database version \(version)")
            }
            try transaction {
                try migration(self)
                try execute("PRAGMA user_version = \(version + 1)")
            }
            version += 1
        }
    }

    // MARK: - Execution

    /// Runs one or more statements without parameters.
    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw DatabaseError.sql(lastErrorMessage)
        }
    }

    func run(_ sql: String, _ params: [SQLValue] = []) throws {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE || code == SQLITE_ROW else {
            throw DatabaseError.sql(lastErrorMessage)
        }
    }

    func query<T>(_ sql: String, _ params: [SQLValue] = [], map: (Row) -> T) throws -> [T] {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        var result: [T] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_ROW {
                result.append(map(Row(statement: statement)))
            } else if code == SQLITE_DONE {
                return result
            } else {
                throw DatabaseError.sql(lastErrorMessage)
            }
        }
    }

    /// Runs `body` in a transaction. Inside another one it becomes a savepoint, so repository
    /// functions that use transactions can call each other.
    func transaction(_ body: () throws -> Void) throws {
        if sqlite3_get_autocommit(handle) == 0 {
            try execute("SAVEPOINT nested")
            do {
                try body()
                try execute("RELEASE nested")
            } catch {
                try? execute("ROLLBACK TO nested")
                try? execute("RELEASE nested")
                throw error
            }
            return
        }
        try execute("BEGIN")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    // MARK: - Helpers

    private func prepare(_ sql: String, _ params: [SQLValue]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DatabaseError.sql(lastErrorMessage)
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)  // SQLITE_TRANSIENT
        for (index, value) in params.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case .int(let v): sqlite3_bind_int64(statement, position, v)
            case .double(let v): sqlite3_bind_double(statement, position, v)
            case .text(let v): sqlite3_bind_text(statement, position, v, -1, transient)
            case .blob(let v):
                _ = v.withUnsafeBytes { sqlite3_bind_blob(statement, position, $0.baseAddress, Int32(v.count), transient) }
            case .null: sqlite3_bind_null(statement, position)
            }
        }
        return statement
    }

    private var lastErrorMessage: String {
        handle.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error"
    }
}
