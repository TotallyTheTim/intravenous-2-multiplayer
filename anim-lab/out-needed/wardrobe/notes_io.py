"""Format of notes.json, shared by notes_server.py (writes it) and build_wardrobe.py (only reads it).

{"version": 1, "entries": {"item:balaclava": {"verdict": "sure", "note": "...", "updated": "2026-01-01T10:00:00Z"}}}
"""
import json, re

VERDICTS = {"": "none", "sure": "sure", "probably": "probably", "wrong": "wrong, redo", "skip": "skip for now"}
KEY = re.compile(r"(item|look|art):[A-Za-z0-9_-]{1,64}")
MAX_NOTE = 4000
MAX_ENTRIES = 1000


def check_entry(key, verdict, note):
    if not isinstance(key, str) or not KEY.fullmatch(key):
        raise ValueError("bad key")
    if not isinstance(verdict, str) or verdict not in VERDICTS:
        raise ValueError("bad verdict")
    if not isinstance(note, str) or len(note) > MAX_NOTE:
        raise ValueError("bad note")
    note.encode("utf-8")   # rejects lone surrogates


def load(path):
    """Entries of notes.json; {} if there is no file. Raises ValueError on a damaged file, so nobody overwrites it."""
    try:
        text = path.read_text(encoding="utf-8-sig")
    except FileNotFoundError:
        return {}
    doc = json.loads(text)
    if not isinstance(doc, dict) or doc.get("version") != 1 or not isinstance(doc.get("entries"), dict):
        raise ValueError('expected {"version": 1, "entries": {...}}')
    for key, e in doc["entries"].items():
        if not isinstance(e, dict):
            raise ValueError(f"{key}: not an object")
        check_entry(key, e.get("verdict", ""), e.get("note", ""))
    return doc["entries"]
