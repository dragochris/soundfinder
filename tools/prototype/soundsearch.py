#!/usr/bin/env python3
"""Local sound-library search modelled on Soundly's documented behaviour.

  index  <root> [--db FILE]   scan a folder tree into an SQLite FTS5 index
  search <query> [--db FILE]  query it

Query syntax (as documented by Soundly):
  word             match word (plus thesaurus synonyms unless --no-thesaurus)
  -word            exclude results containing word
  "exact phrase"   phrase match
  library:term    restrict term to a library (= top-level folder under root)

Only the standard library is used; sqlite must have FTS5 (stock Python does).
"""
import argparse, os, re, shlex, sqlite3, sys

AUDIO = {".wav", ".flac", ".mp3", ".aif", ".aiff", ".ogg", ".m4a", ".aac"}
THESAURUS = {  # tiny starter set; extend or load from a file
    "explosion": ["blast", "boom", "detonation"],
    "footstep": ["footsteps", "step", "walk"],
    "door": ["doors", "slam", "creak"],
    "gameover": ["game over", "lose", "fail"],
    "win": ["victory", "success"],
    "levelup": ["level up", "upgrade"],
    "crunch": ["crush", "crackle"],
}
DEFAULT_DB = "soundsearch.db"


def tokens(text):
    # split on non-alphanumerics and camelCase / digit boundaries
    text = re.sub(r"([a-z])([A-Z])", r"\1 \2", text)
    return " ".join(re.findall(r"[^\W_]+", text.lower()))


def connect(db):
    con = sqlite3.connect(db)
    con.execute("CREATE TABLE IF NOT EXISTS files(id INTEGER PRIMARY KEY, path TEXT UNIQUE,"
                " library TEXT, name TEXT, ext TEXT, size INTEGER, mtime REAL)")
    con.execute("CREATE VIRTUAL TABLE IF NOT EXISTS fts USING fts5("
                "name, folders, library, tokenize='porter unicode61 remove_diacritics 2')")
    return con


def index(root, db):
    root = os.path.abspath(root)
    con = connect(db)
    seen = set()
    for dp, _, fs in os.walk(root):
        for f in fs:
            stem, ext = os.path.splitext(f)
            if ext.lower() not in AUDIO or f.startswith("."):
                continue
            p = os.path.join(dp, f)
            rel = os.path.relpath(p, root)
            parts = rel.split(os.sep)
            lib = parts[0] if len(parts) > 1 else "(root)"
            st = os.stat(p)
            seen.add(p)
            row = con.execute("SELECT id, mtime FROM files WHERE path=?", (p,)).fetchone()
            if row and row[1] == st.st_mtime:
                continue
            if row:
                con.execute("DELETE FROM fts WHERE rowid=?", (row[0],))
                con.execute("DELETE FROM files WHERE id=?", (row[0],))
            cur = con.execute("INSERT INTO files(path,library,name,ext,size,mtime) VALUES(?,?,?,?,?,?)",
                              (p, lib, stem, ext.lower(), st.st_size, st.st_mtime))
            con.execute("INSERT INTO fts(rowid,name,folders,library) VALUES(?,?,?,?)",
                        (cur.lastrowid, tokens(stem), tokens(" ".join(parts[:-1])), tokens(lib)))
    for pid, p in con.execute("SELECT id, path FROM files").fetchall():
        if p not in seen and p.startswith(root + os.sep):  # removed from disk
            con.execute("DELETE FROM fts WHERE rowid=?", (pid,))
            con.execute("DELETE FROM files WHERE id=?", (pid,))
    con.commit()
    n = con.execute("SELECT COUNT(*) FROM files").fetchone()[0]
    print(f"indexed {n} files into {db}")


def q(s):
    return '"' + s.replace('"', '""') + '"'


def build_match(query, thesaurus=True):
    """Translate Soundly-style query into (fts MATCH string, library filters)."""
    inc, exc, libs = [], [], []
    for t in shlex.split(query, posix=True) if query.count('"') % 2 == 0 else query.split():
        quoted = " " in t  # shlex strips quotes; multi-word => was a phrase
        neg = t.startswith("-") and len(t) > 1
        if neg:
            t = t[1:]
        lib = None
        if ":" in t and not quoted:
            lib, t = t.split(":", 1)
        words = tokens(t)
        if not words:
            continue
        if neg:
            exc.append(q(words)); continue
        alts = [q(words)]
        if thesaurus and not quoted:
            alts += [q(tokens(s)) for s in THESAURUS.get(words, [])]
        expr = "(" + " OR ".join(alts) + ")"
        if lib:
            expr = f"(name:{expr} OR folders:{expr}) AND library:{q(tokens(lib))}"
            libs.append(lib)
        else:
            expr = f"(name:{expr} OR folders:{expr})"
        inc.append(expr)
    if not inc:
        return None
    m = " AND ".join(inc)
    for e in exc:
        m += f" NOT (name:{e} OR folders:{e})"
    return m


def search(query, db, thesaurus=True, limit=25):
    con = connect(db)
    m = build_match(query, thesaurus)
    if not m:
        return []
    return con.execute(
        "SELECT f.path, f.library, bm25(fts, 10.0, 2.0, 1.0) AS score "
        "FROM fts JOIN files f ON f.id = fts.rowid WHERE fts MATCH ? "
        "ORDER BY score LIMIT ?", (m, limit)).fetchall()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("index"); a.add_argument("root"); a.add_argument("--db", default=DEFAULT_DB)
    b = sub.add_parser("search"); b.add_argument("query"); b.add_argument("--db", default=DEFAULT_DB)
    b.add_argument("--no-thesaurus", action="store_true"); b.add_argument("--limit", type=int, default=25)
    a_ = ap.parse_args()
    if a_.cmd == "index":
        index(a_.root, a_.db)
    else:
        rows = search(a_.query, a_.db, not a_.no_thesaurus, a_.limit)
        for p, lib, s in rows:
            print(f"[{lib}] {p}")
        if not rows:
            print("no results — check spelling, or try more general words", file=sys.stderr)


if __name__ == "__main__":
    main()
