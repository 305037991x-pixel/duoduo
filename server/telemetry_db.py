"""SQLite storage for usage counters, run totals and short review excerpts only."""
import json
import re
import sqlite3
from contextlib import closing, contextmanager
from datetime import datetime, timedelta, timezone

if __package__:
    from .gemini_client import COUNTS
else:
    from gemini_client import COUNTS

UTC = timezone.utc
EVENT_TYPES = ("deck_adopted", "question_edited", "question_deleted", "answer_submitted",
               "answer_overridden", "question_feedback")
IDENTIFIERS = ("event_id", "run_id", "material_hash", "source_type", "question_id",
               "question_type", "rules_version")
EXCERPTS = ("content", "question", "question_summary", "answer", "reference_answer",
            "explanation", "evidence_quote", "source_chunk_id", "chapter", "source",
            "reason", "feedback_reason", "note", "attribution", "confidence", "parser_version")
CREDENTIAL = re.compile(
    r"""(?i)(?:bearer\s+\S+|(?:api[_-]?key|password|secret|tokens?|authorization|cookie|密码|口令)"""
    r"""['"]?\s*[:=：]\s*(?:(?:bearer|basic)\s+)?\S+|AIza[a-z0-9_-]{20,}|sk-[a-z0-9_-]{12,}"""
    r"""|https?://\S+|[a-z0-9_+/=-]{64,})"""
)
TABLES = ("model_calls", "generation_runs", "review_events")


def now():
    return datetime.now(UTC)


def timestamp(value):
    if not isinstance(value, str):
        raise ValueError("invalid time")
    dt = datetime.fromisoformat(value)
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=UTC)
    return dt.astimezone(UTC).isoformat()


def identifier(value, secrets=()):
    if isinstance(value, int) and not isinstance(value, bool):
        value = str(value)
    if (not isinstance(value, str) or not re.fullmatch(r"[a-zA-Z0-9_.:-]{1,128}", value)
            or any(s and s in value for s in secrets) or CREDENTIAL.search(value)):
        raise ValueError("invalid identifier")
    return value


def excerpt(value, secrets=()):
    for secret in secrets:
        if secret:
            value = value.replace(secret, "[已隐藏]")
    return CREDENTIAL.sub("[已隐藏]", value)[:300]


def sanitize_payload(payload, secrets=()):
    if not isinstance(payload, dict):
        raise ValueError("invalid payload")
    clean = {k: excerpt(payload[k], secrets) for k in EXCERPTS if isinstance(payload.get(k), str)}
    for key in ("options", "match_left", "match_right"):
        items = payload.get(key)
        if isinstance(items, list) and all(isinstance(v, str) for v in items):
            clean[key] = [excerpt(v, secrets) for v in items[:25]]
    for key in ("correct", "is_correct", "bad_question", "has_evidence", "is_bad"):
        if type(payload.get(key)) is bool:
            clean[key] = payload[key]
    for key in ("page", "adopted_count", "question_count", "preview_count"):
        if type(payload.get(key)) is int and 0 <= payload[key] <= 10**7:
            clean[key] = payload[key]
    return clean


def sanitize_event(event, secrets=()):
    if not isinstance(event, dict) or event.get("event_type") not in EVENT_TYPES:
        raise ValueError("invalid event")
    row = {key: identifier(event[key], secrets) if event.get(key) not in (None, "") else ""
           for key in IDENTIFIERS}
    if not row["event_id"]:
        raise ValueError("missing event_id")
    row.update(event_type=event["event_type"], at=timestamp(event.get("at")),
               payload=sanitize_payload(event.get("payload", {}), secrets))
    if row["event_type"] in ("answer_submitted", "answer_overridden"):
        row["payload"].pop("answer", None)  # May be free text. Use reference_answer instead.
    return row


def export_rows(conn, days):
    cutoff = (now() - timedelta(days=days)).isoformat()
    conn.row_factory = sqlite3.Row
    result = {}
    for name in TABLES:
        rows = [dict(row) for row in conn.execute(
            f"SELECT * FROM {name} WHERE at >= ? ORDER BY at, rowid", (cutoff,))]
        if name == "review_events":
            for row in rows:
                row["payload"] = json.loads(row["payload"])
        result[name] = rows
    return result


class Store:
    def __init__(self, path):
        self.path = path
        with self.connect() as db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS model_calls(
                    at TEXT, operation TEXT, model TEXT, rules_version TEXT, ok INTEGER,
                    promptTokenCount INTEGER, cachedContentTokenCount INTEGER,
                    candidatesTokenCount INTEGER, thoughtsTokenCount INTEGER, totalTokenCount INTEGER);
                CREATE TABLE IF NOT EXISTS generation_runs(
                    run_id TEXT PRIMARY KEY, at TEXT, rules_version TEXT, material_hash TEXT,
                    source_type TEXT, parser_version TEXT, requested_count INTEGER,
                    accepted_count INTEGER, dropped_count INTEGER, missing_evidence_count INTEGER,
                    duplicate_count INTEGER, status TEXT);
                CREATE TABLE IF NOT EXISTS review_events(
                    event_id TEXT PRIMARY KEY, at TEXT, event_type TEXT, run_id TEXT,
                    material_hash TEXT, source_type TEXT, question_id TEXT, question_type TEXT,
                    rules_version TEXT, payload TEXT);
                CREATE INDEX IF NOT EXISTS event_time ON review_events(at);
                CREATE INDEX IF NOT EXISTS call_time ON model_calls(at);
                CREATE INDEX IF NOT EXISTS run_time ON generation_runs(at);
            """)
        self.cleanup()

    @contextmanager
    def connect(self):
        with closing(sqlite3.connect(self.path)) as db, db:
            yield db

    def cleanup(self):
        with self.connect() as db:
            for name in TABLES:
                cutoff = now() - timedelta(days=90 if name == "model_calls" else 30)
                db.execute(f"DELETE FROM {name} WHERE at < ?", (cutoff.isoformat(),))

    def used(self):
        china = timezone(timedelta(hours=8))
        midnight = now().astimezone(china).replace(hour=0, minute=0, second=0, microsecond=0)
        with self.connect() as db:
            return db.execute("SELECT COALESCE(SUM(totalTokenCount),0) FROM model_calls WHERE at >= ?",
                              (midnight.astimezone(UTC).isoformat(),)).fetchone()[0]

    def record_call(self, operation, model, version, usage, ok):
        with self.connect() as db:
            db.execute("INSERT INTO model_calls VALUES (?,?,?,?,?,?,?,?,?,?)",
                       (now().isoformat(), operation, model, version, ok, *(usage[k] for k in COUNTS)))

    def record_run(self, run_id, version, request, result):
        with self.connect() as db:
            db.execute("INSERT INTO generation_runs VALUES (?,?,?,?,?,?,?,?,?,?,?,?)", (
                run_id, now().isoformat(), version, request["material_hash"], request["source_type"],
                request["parser_version"], request["question_count"], len(result.get("questions", [])),
                result.get("dropped_count", 0), result.get("missing_evidence_count", 0),
                result.get("duplicate_count", 0), "ok" if result.get("questions") else "blocked"))

    def insert_events(self, events, secrets):
        rows = []
        for raw in events:
            event = sanitize_event(raw, secrets)
            if event["at"] > (now() + timedelta(minutes=5)).isoformat():
                raise ValueError("future event")
            event["payload"] = json.dumps(event["payload"], ensure_ascii=False)
            rows.append(event)
        accepted, duplicates = [], []
        with self.connect() as db:
            for row in rows:
                written = db.execute("""INSERT OR IGNORE INTO review_events VALUES
                    (:event_id,:at,:event_type,:run_id,:material_hash,:source_type,
                     :question_id,:question_type,:rules_version,:payload)""", row).rowcount
                (accepted if written else duplicates).append(row["event_id"])
            db.execute("DELETE FROM review_events WHERE at < ?", ((now() - timedelta(days=30)).isoformat(),))
        return {"ok": True, "accepted_ids": accepted, "duplicate_ids": duplicates}

    def delete(self, filters):
        ids, hashes = filters.get("question_ids", []), filters.get("material_hashes", [])
        if not isinstance(ids, list) or not isinstance(hashes, list) or not (ids or hashes):
            raise ValueError("missing filter")
        with self.connect() as db:
            db.executemany("DELETE FROM review_events WHERE question_id=?", [(identifier(v),) for v in ids])
            db.executemany("DELETE FROM review_events WHERE material_hash=?", [(identifier(v),) for v in hashes])
            return db.total_changes

    def export(self, days):
        with self.connect() as db:
            db.execute("BEGIN")
            return export_rows(db, days)
