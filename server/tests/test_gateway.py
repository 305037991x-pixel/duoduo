import copy
import json
import sys
import threading
from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import ProxyHandler, Request, build_opener

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from server import gateway as gw
from server import prompt_rules as rules
from server.gemini_client import COUNTS, Gemini, ModelError, parse_response
from server.telemetry_db import now, sanitize_event

DEVICE, REVIEW, KEY = "device-private", "review-private", "api-private"
USAGE = dict(zip(COUNTS, (100, 20, 30, 10, 140)))
QUESTION = {"type": "multiple_choice", "content": "首都？", "options": ["北京", "天津"],
            "match_left": [], "match_right": [], "answer": "北京", "explanation": "材料说明",
            "source_chunk_id": "c1", "evidence_quote": "首都是北京"}
QUIZ = {"request_id": "test-1", "material_hash": "abcd1234efab1234", "parser_version": "v1",
        "source_type": "pdf", "question_count": 1,
        "chunks": [{"id": "c1", "page": 1, "chapter": "第一章", "text": "首都是北京。只允许即时处理的材料"}],
        "images": [], "rule_version_override": None}
JUDGE = {"mode": "essay", "question": "首都？", "reference_answer": "北京",
         "user_answer": "用户自由作答原文", "evidence_quote": "首都是北京"}
PAGE = {"page": 5, "mime": "image/jpeg", "base64": "YWJj"}
EVENT = {"event_id": "e1", "event_type": "question_feedback", "question_id": "q1",
         "material_hash": QUIZ["material_hash"], "at": now().isoformat(), "payload": {
             "question": "首都？", "note": "好" * 500, "text": "整书原文", "base64": PAGE["base64"],
             "user_answer": JUDGE["user_answer"], "api_key": KEY, "reason": f"{DEVICE} {KEY} {REVIEW}"}}


class FakeGemini:
    model = "gemini-helium"

    def __init__(self):
        self.calls = []
        self.output = {"title": "地理", "questions": [QUESTION]}

    def generate(self, prompt, parts, schema, level):
        self.calls.append((prompt, parts, schema, level))
        if isinstance(self.output, Exception):
            raise self.output
        if schema == rules.JUDGE_SCHEMA:
            return {"correct": True, "feedback": "符合要点"}, USAGE
        if schema == rules.PAGE_SCHEMA:
            pages = [{"page": int(p["text"][1:-1]), "text": "首都是北京", "confidence": "high"}
                     for p in parts if "text" in p]
            return {"pages": pages}, USAGE
        return self.output, USAGE


@pytest.fixture
def api(tmp_path):
    (tmp_path / "v2.json").write_text('{"version":"v2","instructions":"new rule"}')
    app = gw.Gateway({"GEMINI_API_KEY": KEY, "DEVICE_TOKENS": DEVICE + ",second-device",
                      "REVIEW_READ_TOKEN": REVIEW, "TELEMETRY_DB": tmp_path / "usage.sqlite3",
                      "RULES_DIR": tmp_path}, FakeGemini())
    with gw.Server(app, ("127.0.0.1", 0)) as server:
        thread = threading.Thread(target=server.serve_forever, args=(0.01,), daemon=True)
        thread.start()

        def request(path, data=None, token=DEVICE):
            body = json.dumps(data).encode() if data is not None else None
            url = f"http://127.0.0.1:{server.server_port}/api/v1/" + path
            req = Request(url, data=body, headers={"Authorization": "Bearer " + token})
            try:
                with build_opener(ProxyHandler({})).open(req, timeout=5) as response:
                    return response.status, json.load(response)
            except HTTPError as error:
                with error:
                    result = json.load(error)
                    assert set(result) == {"error", "code"}
                    return error.code, result
        try:
            yield app, request
        finally:
            server.shutdown()
            thread.join()


def test_auth_and_health(api):
    app, request = api
    assert request("health", token="")[0] == 401
    assert request("health", token=REVIEW)[0] == 401
    assert request("health", token="second-device") == (200, {
        "ok": True, "model": "gemini-helium", "thinking_level": "MEDIUM", "rules_version": "v1",
        "daily_tokens_used": 0, "daily_token_budget": 500000})
    assert request("review/export")[0] == 401
    assert request("review/export?days=14", token=REVIEW)[0] == 200
    assert request("review/export?days=0", token=REVIEW)[0] == 400
    assert request("unknown")[0] == 404
    assert request("quiz/generate", QUIZ, REVIEW)[0] == 401
    fallback = gw.Gateway({"GEMINI_API_KEY": KEY, "DEVICE_TOKENS": DEVICE,
                           "TELEMETRY_DB": app.store.path, "RULES_DIR": app.store.path.parent})
    assert fallback.authorize(gw.EXPORT, "Bearer " + DEVICE) == 0


def test_budget_and_concurrent_idempotency(api):
    app, request = api
    app.budget = 140
    with ThreadPoolExecutor(4) as pool:
        responses = list(pool.map(lambda _: request("quiz/generate", QUIZ), range(4)))
    status, result = responses[0]
    assert status == 200 and result["questions"] == [QUESTION] and result["usage"] == USAGE
    assert result["rules_version"] == "v1" and result["run_id"]
    assert responses.count(responses[0]) == 4 and len(app.client.calls) == 1
    assert app.client.calls[0][3] == "MEDIUM"
    assert request("health")[1]["daily_tokens_used"] == 140
    assert request("quiz/generate", dict(QUIZ, question_count=2))[0] == 409
    assert request("quiz/generate", dict(QUIZ, request_id="another"))[0] == 429
    assert request("quiz/judge", JUDGE)[0] == 429
    key = next(iter(app.cache))
    app.cache[key] = (0, *app.cache[key][1:])
    assert request("quiz/generate", QUIZ)[0] == 429
    export = request("review/export", token=REVIEW)[1]
    assert len(export["model_calls"]) == len(export["generation_runs"]) == 1
    assert "只允许即时处理的材料" not in json.dumps(export, ensure_ascii=False)


@pytest.mark.parametrize("changes", [{"question_count": 0}, {"question_count": 26},
                                     {"question_count": True}, {"model": "other"}, {"url": "http://evil"},
                                     {"chunks": []}, {"rule_version_override": "../../test"}])
def test_generation_limits(api, changes):
    app, request = api
    assert request("quiz/generate", dict(QUIZ, **changes))[0] == 400
    assert not app.client.calls


def test_body_limit(api, monkeypatch):
    app, request = api
    assert gw.MAX_BYTES == 6 * 1024 * 1024
    monkeypatch.setattr(gw, "MAX_BYTES", len(json.dumps(QUIZ).encode()) - 1)
    assert request("quiz/generate", QUIZ)[0] == 413
    assert not app.client.calls


def test_structure_evidence_and_rule_version(api):
    app, request = api
    app.client.output["questions"] = [
        dict(QUESTION, answer="不存在"), dict(QUESTION, evidence_quote="伪造"), QUESTION, QUESTION]
    status, result = request("quiz/generate", dict(QUIZ, rule_version_override="v2"))
    assert status == 200 and result["rules_version"] == "v2" and "new rule" in app.client.calls[0][0]
    assert result["dropped_count"] == 3 and result["questions"] == [QUESTION]
    run = app.store.export(14)["generation_runs"][0]
    assert run["missing_evidence_count"] == run["duplicate_count"] == run["accepted_count"] == 1
    assert run["dropped_count"] == 3


def test_judge_and_page_limits(api):
    app, request = api
    assert request("quiz/judge", JUDGE) == (200, {"correct": True, "feedback": "符合要点", "usage": USAGE})
    path = "pdf/parse-pages"
    assert request(path, {"material_hash": "h", "pages": [PAGE] * 11})[0] == 400
    assert request(path, {"material_hash": "h", "pages": [dict(PAGE, mime="audio/mp3")]})[0] == 400
    assert request(path, {"material_hash": "h", "pages": [dict(PAGE, base64="??")]})[0] == 400
    pages = [dict(PAGE, page=i, mime=mime) for i, mime in enumerate(gw.MIMES, 1)]
    status, result = request(path, {"material_hash": "h", "pages": pages})
    assert status == 200 and result["parser_version"] == "cloud-v1"
    assert [p["page"] for p in result["pages"]] == [1, 2, 3, 4]
    assert [p["inlineData"]["mimeType"] for p in app.client.calls[-1][1] if "inlineData" in p] == list(gw.MIMES)
    assert [c[-1] for c in app.client.calls] == ["LOW", "LOW"]
    raw = app.store.path.read_bytes()
    assert JUDGE["user_answer"].encode() not in raw and PAGE["base64"].encode() not in raw


def test_raw_photos_grounded_in_recognized_text(api):
    app, request = api
    app.client.output["questions"] = [dict(QUESTION, source_chunk_id="image-1")]
    status, result = request("quiz/generate", dict(QUIZ, chunks=[], images=[{
        "mime": PAGE["mime"], "base64": PAGE["base64"]}]))
    assert status == 200 and result["questions"] and result["usage"]["totalTokenCount"] == 280
    assert [c[-1] for c in app.client.calls] == ["LOW", "MEDIUM"]


def test_telemetry_redaction_and_deletion(api):
    app, request = api
    events = [EVENT, EVENT, dict(EVENT, event_id="e2", question_id="q2", material_hash="other")]
    assert request("telemetry/events", {"events": events}) == (
        200, {"ok": True, "accepted_ids": ["e1", "e2"], "duplicate_ids": ["e1"]})
    assert request("telemetry/events", {"events": [EVENT]})[1]["duplicate_ids"] == ["e1"]
    saved = request("review/export?days=14", token=REVIEW)[1]["review_events"]
    assert len(saved) == 2 and len(saved[0]["payload"]["note"]) == 300
    assert set(saved[0]["payload"]) == {"question", "note", "reason"}
    assert all(x.encode() not in app.store.path.read_bytes() for x in (
        "整书原文", DEVICE, KEY, REVIEW, JUDGE["user_answer"]))
    assert request("telemetry/delete", {"question_ids": [], "material_hashes": []})[0] == 400
    assert request("telemetry/delete", {"question_ids": ["q1"]}) == (200, {"ok": True, "deleted_count": 1})
    assert request("telemetry/delete", {"material_hashes": ["other"]})[1]["deleted_count"] == 1
    assert app.store.export(14)["review_events"] == []


def test_retention(api):
    app, request = api
    app.store.record_call("judge", "model", "v1", USAGE, True)
    app.store.record_run("run", "v1", QUIZ, {})
    for age in (1, 15, 31):
        event = dict(EVENT, event_id=str(age), at=(now() - timedelta(days=age)).isoformat())
        assert request("telemetry/events", {"events": [event]})[0] == 200
    with app.store.connect() as db:
        for table in ("generation_runs", "model_calls"):
            db.execute(f"UPDATE {table} SET at=?", ((now() - timedelta(days=31)).isoformat(),))
    app.store.cleanup()
    assert len(app.store.export(14)["review_events"]) == 1
    export = app.store.export(90)
    assert len(export["review_events"]) == 2 and export["generation_runs"] == []
    assert len(export["model_calls"]) == 1 and app.store.used() == 0
    with app.store.connect() as db:
        db.execute("UPDATE model_calls SET at=?", ((now() - timedelta(days=91)).isoformat(),))
    app.store.cleanup()
    with app.store.connect() as db:
        assert db.execute("SELECT COUNT(*) FROM model_calls").fetchone()[0] == 0


def test_embedded_credentials_and_free_answers_never_persist():
    event = dict(EVENT, event_type="answer_submitted", payload={
        "answer": "自由作答", "reference_answer": "标准答案",
        "note": 'Authorization: Bearer auth-value cookie=other-value "api_key": "secret-value"',
        "content": "请检查 https://example.org/?token=private-value",
    })
    result = sanitize_event(event)["payload"]
    assert result["reference_answer"] == "标准答案" and "answer" not in result
    assert "-value" not in str(result) and "example.org" not in str(result)


def test_reject_invalid_batch_before_any_insert(api):
    app, request = api
    bad = dict(EVENT, event_id="bad", at="not a date")
    assert request("telemetry/events", {"events": [EVENT, bad]})[0] == 400
    assert app.store.export(14)["review_events"] == []
    assert request("telemetry/events", {"events": [dict(EVENT, run_id=DEVICE)]})[0] == 400
    assert app.store.export(14)["review_events"] == []


def test_model_failure_accounted_without_leak(api, capsys):
    app, request = api
    app.client.output = ModelError(USAGE)
    assert request("quiz/generate", QUIZ)[0] == 502
    app.client.output = {"title": KEY, "questions": []}
    assert request("quiz/generate", QUIZ)[0] == 502
    assert app.store.used() == 280
    assert all(not r["ok"] for r in app.store.export(14)["model_calls"])
    assert all(r["status"] == "blocked" for r in app.store.export(14)["generation_runs"])
    assert not capsys.readouterr().err


def test_gemini_wire_and_thoughts(monkeypatch):
    from io import BytesIO
    raw = {"usageMetadata": USAGE, "candidates": [{"finishReason": "STOP", "content": {
        "parts": [{"thought": True, "text": "hidden"}, {"text": '{"ok":'}, {"text": "true}"}]}}]}
    client = Gemini(KEY, proxy="http://127.0.0.1:7890")

    def open_request(req, timeout):
        assert req.full_url == "https://generativelanguage.googleapis.com/v1beta/models/gemini-helium:generateContent"
        assert req.get_header("X-goog-api-key") == KEY and req.get_method() == "POST"
        assert json.loads(req.data) == {
            "systemInstruction": {"parts": [{"text": "fixed"}]},
            "contents": [{"role": "user", "parts": [{"text": "material"}]}],
            "generationConfig": {"thinkingConfig": {"thinkingLevel": "MEDIUM"},
                                 "responseMimeType": "application/json", "responseJsonSchema": rules.QUIZ_SCHEMA}}
        return BytesIO(json.dumps(raw).encode())

    monkeypatch.setattr(client.opener, "open", open_request)
    assert client.generate("fixed", [{"text": "material"}], rules.QUIZ_SCHEMA, "MEDIUM") == ({"ok": True}, USAGE)
    for reason in ("SAFETY", "MAX_TOKENS"):
        bad = copy.deepcopy(raw)
        bad["candidates"][0]["finishReason"] = reason
        with pytest.raises(ModelError) as exc:
            parse_response(bad)
        assert exc.value.usage == USAGE
