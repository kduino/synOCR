#!/usr/bin/env python3
"""Store keyword trend insights per processed document in synOCR SQLite DB."""

import argparse
import json
import math
import re
import sqlite3
from collections import Counter
from datetime import datetime
from pathlib import Path

TOKEN_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._/-]{2,}")

# Small bilingual stopword baseline; can be extended later.
STOPWORDS = {
    "der", "die", "das", "und", "oder", "aber", "nicht", "mit", "von", "fuer", "auf", "im", "in", "zu", "den", "dem",
    "ein", "eine", "einer", "eines", "ist", "sind", "war", "wurde", "werden", "bei", "am", "an", "als", "auch",
    "the", "and", "or", "for", "with", "from", "this", "that", "are", "was", "were", "been", "into", "onto", "your",
    "our", "you", "they", "their", "invoice", "rechnung", "seite", "page", "document", "dokument", "datum",
}

PATTERN_SPECS = [
    ("iban", re.compile(r"\b[A-Z]{2}[0-9]{2}[A-Z0-9]{10,30}\b"), 4.0),
    ("uuid", re.compile(r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}\b"), 4.0),
    ("contract", re.compile(r"\b(?:vertrag|contract|customer|kundennr|invoice|rechnung|auftragsnr|ordernr)[:\s#-]*[A-Z0-9-]{4,}\b", re.IGNORECASE), 3.0),
    ("alnum_id", re.compile(r"\b(?=[A-Za-z0-9-]{6,}\b)(?=.*[A-Za-z])(?=.*\d)[A-Za-z0-9-]+\b"), 2.0),
]


def normalize_token(token: str) -> str:
    token = token.strip("._-/").lower()
    return token


def tokenize(text: str):
    for raw in TOKEN_RE.findall(text):
        token = normalize_token(raw)
        if len(token) < 3:
            continue
        if token in STOPWORDS:
            continue
        if token.isdigit() and len(token) < 4:
            continue
        yield token


def top_frequency(counter: Counter, top_n: int):
    total = sum(counter.values()) or 1
    ranked = []
    for term, tf in counter.items():
        score = tf / total
        ranked.append((term, score))
    ranked.sort(key=lambda x: (-x[1], x[0]))
    return ranked[:top_n]


def fetch_doc_freqs(conn: sqlite3.Connection, terms):
    if not terms:
        return {}
    placeholders = ",".join(["?"] * len(terms))
    rows = conn.execute(
        f"SELECT term, doc_freq FROM keyword_trend_corpus WHERE term IN ({placeholders})",
        list(terms),
    ).fetchall()
    return {term: int(df) for term, df in rows}


def top_tfidf(counter: Counter, doc_count_prev: int, df_map: dict, top_n: int):
    ranked = []
    for term, tf in counter.items():
        df = df_map.get(term, 0)
        idf = math.log((doc_count_prev + 1.0) / (df + 1.0)) + 1.0
        score = (1.0 + math.log(tf)) * idf
        ranked.append((term, score))
    ranked.sort(key=lambda x: (-x[1], x[0]))
    return ranked[:top_n]


def top_identifying(counter: Counter, doc_count_prev: int, df_map: dict, top_n: int):
    ranked = []
    for term, tf in counter.items():
        df = df_map.get(term, 0)
        rarity_local = 1.0 / tf
        rarity_global = math.log((doc_count_prev + 2.0) / (df + 1.0))
        char_div = len(set(term)) / max(len(term), 1)
        digit_bonus = 0.6 if any(c.isdigit() for c in term) else 0.0
        symbol_bonus = 0.4 if ("-" in term or "/" in term or "_" in term) else 0.0
        length_bonus = 0.25 if len(term) >= 10 else 0.0
        score = rarity_local * (1.0 + rarity_global + char_div + digit_bonus + symbol_bonus + length_bonus)
        ranked.append((term, score))
    ranked.sort(key=lambda x: (-x[1], x[0]))
    return ranked[:top_n]


def top_pattern(text: str, top_n: int):
    counter = Counter()
    for _name, regex, weight in PATTERN_SPECS:
        for m in regex.finditer(text):
            token = normalize_token(m.group(0))
            if not token:
                continue
            counter[token] += weight
    ranked = list(counter.items())
    ranked.sort(key=lambda x: (-x[1], x[0]))
    return ranked[:top_n]


def ensure_schema(conn: sqlite3.Connection):
    conn.executescript(
        """
        CREATE TABLE IF NOT EXISTS keyword_trend_runs (
            run_id INTEGER PRIMARY KEY,
            timestamp TEXT NOT NULL DEFAULT (datetime('now','localtime')),
            profile_id INTEGER,
            profile TEXT,
            input_filename TEXT,
            output_filename TEXT,
            input_path TEXT,
            output_path TEXT,
            token_count INTEGER DEFAULT 0,
            unique_token_count INTEGER DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS keyword_trend_items (
            item_id INTEGER PRIMARY KEY,
            run_id INTEGER NOT NULL,
            method TEXT NOT NULL,
            rank INTEGER NOT NULL,
            term TEXT NOT NULL,
            score REAL NOT NULL,
            FOREIGN KEY(run_id) REFERENCES keyword_trend_runs(run_id)
        );

        CREATE TABLE IF NOT EXISTS keyword_trend_corpus (
            term TEXT PRIMARY KEY,
            doc_freq INTEGER NOT NULL DEFAULT 0,
            last_seen TEXT
        );

        CREATE INDEX IF NOT EXISTS idx_keyword_trend_items_method_term
            ON keyword_trend_items(method, term);
        CREATE INDEX IF NOT EXISTS idx_keyword_trend_items_run
            ON keyword_trend_items(run_id);
        """
    )


def update_corpus(conn: sqlite3.Connection, unique_terms):
    now = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    for term in unique_terms:
        cur = conn.execute("SELECT doc_freq FROM keyword_trend_corpus WHERE term=?", (term,)).fetchone()
        if cur is None:
            conn.execute(
                "INSERT INTO keyword_trend_corpus(term, doc_freq, last_seen) VALUES (?, 1, ?)",
                (term, now),
            )
        else:
            conn.execute(
                "UPDATE keyword_trend_corpus SET doc_freq=doc_freq+1, last_seen=? WHERE term=?",
                (now, term),
            )


def insert_method_items(conn, run_id: int, method: str, items):
    for idx, (term, score) in enumerate(items, start=1):
        conn.execute(
            "INSERT INTO keyword_trend_items(run_id, method, rank, term, score) VALUES (?, ?, ?, ?, ?)",
            (run_id, method, idx, term, float(score)),
        )


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", required=True)
    ap.add_argument("--text-file", required=True)
    ap.add_argument("--profile-id", default="")
    ap.add_argument("--profile", default="")
    ap.add_argument("--input-name", default="")
    ap.add_argument("--output-name", default="")
    ap.add_argument("--input-path", default="")
    ap.add_argument("--output-path", default="")
    ap.add_argument("--top-n", type=int, default=10)
    args = ap.parse_args()

    text_path = Path(args.text_file)
    if not text_path.exists():
        raise SystemExit("text file missing")

    text = text_path.read_text(encoding="utf-8", errors="ignore")
    tokens = list(tokenize(text))
    counter = Counter(tokens)
    unique_terms = set(counter.keys())

    conn = sqlite3.connect(args.db)
    conn.execute("PRAGMA journal_mode=WAL;")
    conn.execute("PRAGMA busy_timeout=5000;")

    ensure_schema(conn)

    doc_count_prev = conn.execute("SELECT COUNT(*) FROM keyword_trend_runs").fetchone()[0]
    df_map = fetch_doc_freqs(conn, unique_terms)

    freq_items = top_frequency(counter, args.top_n)
    tfidf_items = top_tfidf(counter, doc_count_prev, df_map, args.top_n)
    identifying_items = top_identifying(counter, doc_count_prev, df_map, args.top_n)
    pattern_items = top_pattern(text, args.top_n)

    profile_id_val = None
    if str(args.profile_id).strip().isdigit():
        profile_id_val = int(str(args.profile_id).strip())

    cur = conn.execute(
        """
        INSERT INTO keyword_trend_runs(
            profile_id, profile, input_filename, output_filename, input_path, output_path, token_count, unique_token_count
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """,
        (
            profile_id_val,
            args.profile,
            args.input_name,
            args.output_name,
            args.input_path,
            args.output_path,
            sum(counter.values()),
            len(unique_terms),
        ),
    )
    run_id = cur.lastrowid

    insert_method_items(conn, run_id, "frequency", freq_items)
    insert_method_items(conn, run_id, "tfidf", tfidf_items)
    insert_method_items(conn, run_id, "identifying", identifying_items)
    insert_method_items(conn, run_id, "pattern", pattern_items)

    update_corpus(conn, unique_terms)

    conn.commit()

    summary = {
        "run_id": run_id,
        "input": args.input_name,
        "output": args.output_name,
        "methods": {
            "frequency": len(freq_items),
            "tfidf": len(tfidf_items),
            "identifying": len(identifying_items),
            "pattern": len(pattern_items),
        },
    }
    print(json.dumps(summary, ensure_ascii=True))


if __name__ == "__main__":
    main()
