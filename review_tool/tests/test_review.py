import csv
import json
import subprocess
import sys
import threading
from datetime import timedelta
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from review_tool import ab_eval as ab
from review_tool import biweekly_review as review
from server.gateway import Gateway, Server
from server.gemini_client import COUNTS
from server.prompt_rules import BUILTIN, load_rules
from server.telemetry_db import Store, now

RULE = {"version": "v2", "instructions": "强调不同知识点"}
WHEN = now().isoformat()


def event(i, kind="answer_submitted", **payload):
    return {"event_type": kind, "event_id": f"{kind}-{i}", "question_id": f"q{i}", "at": WHEN,
            "source_type": "text" if i % 2 else "pdf", "question_type": "essay" if i % 3 else "multiple_choice",
            "run_id": "run1", "material_hash": "m1", "rules_version": "v1",
            "payload": {"content": f"测试题干 {i}", "correct": False, "bad_question": False,
                        "options": ["甲", "乙"], "reference_answer": "甲", "explanation": "要点分析",
                        "source_chunk_id": "c2", "page": 5, "evidence_quote": "依据摘录",
                        "user_answer": "不应保存的长篇作答", "book": "整本材料", **payload}}


def dataset():
    events = [event(i) for i in range(1, 45)]
    events += [event(i, "question_feedback", note=f"投诉标记{i}号", reason="歧义") for i in range(1, 24)]
    events += [event(25, "answer_overridden", note="人工纠正"), event(0, "deck_adopted", adopted_count=12)]
    events[-1]["question_id"] = ""
    events.append(dict(event(45), at=(now() - timedelta(days=15)).isoformat()))
    events.append(event(24, "question_feedback", note="<script>危险</script> Bearer private-token",
                        reason="密钥 api_key=abc123", attribution="parse"))
    return {"rules_version": "v2", "review_events": events,
            "generation_runs": [{"at": WHEN, "run_id": "run1", "source_type": "pdf",
                                 "rules_version": "v1", "requested_count": 25, "accepted_count": 20,
                                 "dropped_count": 5, "missing_evidence_count": 2, "status": "ok"},
                                {"at": WHEN, "run_id": "run2", "status": "blocked", "rules_version": "v2"}],
            "model_calls": [{"at": WHEN, "rules_version": "v1", "totalTokenCount": 1200,
                             "promptTokenCount": 800, "cachedContentTokenCount": 400}]}


def test_biweekly_three_files_and_redaction(tmp_path):
    data = dataset()
    metrics = review.report(data, tmp_path, seed=47)
    assert metrics == {"总生成批次": 2, "总采纳题数": 12, "预览采纳率": "60.0%", "依据缺失率": "8.0%",
                       "抽检坏题率": "0.0%", "用户做错率": "100.0%", "判题改判率": "2.3%",
                       "总 Token": 1200, "缓存命中率": "50.0%", "每道采纳题平均 Token": 100.0}
    assert {p.name for p in tmp_path.iterdir()} == {"summary.csv", "biweekly_report.html", "events.jsonl"}
    html = (tmp_path / "biweekly_report.html").read_text(encoding="utf-8")
    assert "投诉反馈 · 24" in html and "人工改判 · 1" in html and "人工纠正" in html
    assert all(f"投诉标记{i}号" in html for i in range(1, 24))
    assert "拦截与异常批次 · 2" in html and "run1" in html and "run2" in html
    assert "未投诉题抽检 · 20" in html and "规则版本对比 · 2" in html
    assert "解析问题" in html and "出题规则问题" in html and "判题问题" in html
    assert "&lt;script&gt;" in html and "<script>" not in html and "http" + "://" not in html
    assert all(text in html for text in ("要点分析", "依据摘录", "第 5 页", "甲", "乙", "c2"))
    with (tmp_path / "summary.csv").open(encoding="utf-8-sig") as f:
        rows = list(csv.DictReader(f))
    assert len(rows) == 3 and rows[0]["总采纳题数"] == "12" and rows[1]["规则版本"] == "v1"
    events = review.load_export(tmp_path / "events.jsonl", 14)["review_events"]
    assert len(events) == 70 and not any(e["question_id"] == "q45" for e in events)
    for file in tmp_path.iterdir():
        text = file.read_text(encoding="utf-8-sig")
        assert all(s not in text for s in ("不应保存的长篇作答", "整本材料", "private-token", "abc123"))


def test_stratified_reproducible_no_complaints_or_duplicate_questions():
    events = review.normalize(dataset(), 14)["review_events"]
    events += [event(25, "question_edited"), *(event(i) for i in range(100, 170))]
    complaints, _, sample = review.question_rows(events, 15)
    ids = {q["question_id"] for q in sample}
    assert len(ids) == 20 and not ids.intersection(q["question_id"] for q in complaints)
    assert len({(q["source_type"], q["question_type"]) for q in sample}) == 4
    assert sample == review.question_rows(events, 15)[2]
    assert sample != review.question_rows(events, 16)[2]
    assert len(review.question_rows(events[:5], 1)[2]) == 5
    assert review.question_rows([], 0) == ([], [], [])


def test_empty_and_unlabelled(tmp_path):
    result = review.report({}, tmp_path)
    assert result["抽检坏题率"] == "—" and result["总生成批次"] == 0
    row = event(1)
    del row["payload"]["bad_question"]
    assert review.report({"review_events": [row]}, tmp_path)["抽检坏题率"] == "—"


def run_script(*args):
    return subprocess.run([sys.executable, "-B", *args], cwd=ROOT, capture_output=True, check=True)


def test_cli_offline_inputs_and_read_only_sqlite(tmp_path):
    source = tmp_path / "source.json"
    source.write_text(json.dumps(dataset()), encoding="utf-8")
    db = tmp_path / "copy.sqlite3"
    store = Store(db)
    store.insert_events([event(1)], [])
    original = db.read_bytes()
    for i, file in enumerate([source, tmp_path / "out0/events.jsonl", db]):
        out = tmp_path / f"out{i}"
        run_script("review_tool/biweekly_review.py", "--input-json", file, "--out-dir", out, "--seed", "25")
        assert "测试题干 1" in (out / "biweekly_report.html").read_text(encoding="utf-8")
    assert original == db.read_bytes()


def sample():
    q = {"type": "essay", "answer": "甲", "content": "测试题", "source_chunk_id": "c1",
         "evidence_quote": "材料", "explanation": "解析"}
    return {"source_type": "text", "material_hash": "m1", "parser_version": "v1", "question_count": 2,
            "chunks": [{"id": "c1", "text": "样本文档材料"}],
            "responses": {"v1": {"title": "题", "questions": [q, q, dict(q, evidence_quote="伪造")],
                                 "usage": {"totalTokenCount": 100}},
                          "v2": {"title": "题", "questions": [q, dict(q, content="另一题")],
                                 "usage": {"totalTokenCount": 80}}}}


def test_ab_offline_cli_and_validation(tmp_path):
    files = [tmp_path / name for name in ("v1.json", "v2.json", "sample.jsonl")]
    for file, value in zip(files, [BUILTIN, RULE, sample()]):
        file.write_text(json.dumps(value), encoding="utf-8")
    command = ["review_tool/ab_eval.py", "--current", files[0], "--candidate", files[1],
               "--samples", files[2], "--dry-run"]
    stats = json.loads(run_script(*command).stdout)
    assert "versions" not in stats and stats["evaluated"] == 1
    revealed = json.loads(run_script(*command, "--reveal").stdout)
    assert stats == {k: v for k, v in revealed.items() if k != "versions"}
    a, b = [next(k for k, v in revealed["versions"].items() if v == version) for version in ("v1", "v2")]
    assert stats[a]["pass_rate"] == .5 and stats[b]["pass_rate"] == 1
    assert stats[a]["duplicate_rate"] == 1/3 and stats[a]["evidence_coverage"] == 2/3
    assert abs(stats["B_minus_A"]["tokens"]) == 20
    assert ab.evaluate([dict(sample(), responses={})], BUILTIN, RULE)[0]["A"]["tokens"] is None
    with pytest.raises(ValueError):
        ab.evaluate([dict(sample(), chunks=[])], BUILTIN, RULE)
    with pytest.raises(ValueError):
        ab.evaluate([sample()], RULE, RULE)
    for version in ("v2", "v1"):
        (tmp_path / "active").write_text(version)
        assert load_rules(tmp_path)[0] == version


def test_review_and_blind_eval_via_local_gateway(tmp_path):
    (tmp_path / "v2.json").write_text(json.dumps(RULE))

    class Client:
        model = "gemini-helium"

        def generate(self, prompt, *args):
            result = sample()["responses"]["v2" if "v2" in prompt else "v1"]
            return result, dict.fromkeys(COUNTS, result["usage"]["totalTokenCount"])

    app = Gateway({"GEMINI_API_KEY": "private-api", "DEVICE_TOKENS": "personal-secret",
                   "REVIEW_READ_TOKEN": "reader-secret", "TELEMETRY_DB": tmp_path / "db.sqlite",
                   "RULES_DIR": tmp_path}, Client())
    app.store.insert_events([event(42)], [])
    with Server(app, ("127.0.0.1", 0)) as server:
        thread = threading.Thread(target=server.serve_forever, args=(.01,), daemon=True)
        thread.start()
        try:
            url = f"http://127.0.0.1:{server.server_port}"
            result, groups = ab.evaluate([sample()], BUILTIN, RULE, url=url, token="personal-secret")
            assert result["evaluated"] == 1 and abs(result["B_minus_A"]["tokens"]) == 20
            assert result[next(k for k, v in groups.items() if v == "v1")]["duplicate_rate"] == 1/3
            run_script("review_tool/biweekly_review.py", "--gateway-url", url, "--token", "reader-secret",
                       "--out-dir", tmp_path)
            assert "测试题干 42" in (tmp_path / "biweekly_report.html").read_text(encoding="utf-8")
        finally:
            server.shutdown()
            thread.join()
