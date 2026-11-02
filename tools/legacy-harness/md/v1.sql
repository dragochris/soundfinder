CREATE TABLE library_roots (id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, added_at REAL NOT NULL, last_scan REAL);
CREATE TABLE categories (id INTEGER PRIMARY KEY, code TEXT NOT NULL UNIQUE, label TEXT NOT NULL, parent TEXT);
CREATE TABLE sounds (id INTEGER PRIMARY KEY, root_id INTEGER NOT NULL REFERENCES library_roots(id) ON DELETE CASCADE, path TEXT NOT NULL UNIQUE, file_name TEXT NOT NULL, format TEXT NOT NULL, duration REAL, sample_rate REAL, channels INTEGER, file_size INTEGER NOT NULL, file_mtime REAL NOT NULL, added_at REAL NOT NULL, category_id INTEGER REFERENCES categories(id) ON DELETE SET NULL);
CREATE INDEX idx_sounds_category ON sounds(category_id);
CREATE TABLE tags (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE);
CREATE TABLE sound_tags (sound_id INTEGER NOT NULL REFERENCES sounds(id) ON DELETE CASCADE, tag_id INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE, PRIMARY KEY (sound_id, tag_id));
CREATE VIRTUAL TABLE sounds_fts USING fts5(file_name, content='sounds', content_rowid='id', tokenize='unicode61 remove_diacritics 2');
CREATE TRIGGER sounds_ai AFTER INSERT ON sounds BEGIN INSERT INTO sounds_fts(rowid, file_name) VALUES (new.id, new.file_name); END;
CREATE TRIGGER sounds_ad AFTER DELETE ON sounds BEGIN INSERT INTO sounds_fts(sounds_fts, rowid, file_name) VALUES ('delete', old.id, old.file_name); END;
CREATE TRIGGER sounds_au AFTER UPDATE OF file_name ON sounds BEGIN INSERT INTO sounds_fts(sounds_fts, rowid, file_name) VALUES ('delete', old.id, old.file_name); INSERT INTO sounds_fts(rowid, file_name) VALUES (new.id, new.file_name); END;
INSERT INTO library_roots(path,added_at) VALUES('/m/x',0);
INSERT INTO sounds(root_id,path,file_name,format,file_size,file_mtime,added_at) VALUES
 (1,'/m/x/ANNO 1/Door slam.wav','Door slam.wav','wav',1,0,0),
 (1,'/m/x/Foley/Door creak.wav','Door creak.wav','wav',1,0,0),
 (1,'/m/x/Foley/Hits/Boom hit.wav','Boom hit.wav','wav',1,0,0),
 (1,'/m/x/ANNO 1/Sub/Rain.wav','Rain.wav','wav',1,0,0),
 (1,'/m/x/Loose.wav','Loose.wav','wav',1,0,0);
PRAGMA user_version = 1;
