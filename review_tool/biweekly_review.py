"""Build an offline review from the gateway, a JSON/JSONL export or a SQLite copy."""
import argparse
import csv
import html
import json
import os
import random
import sqlite3
import sys
from collections import defaultdict
from contextlib import closing
from datetime import timedelta
from pathlib import Path
from urllib.parse import urlsplit
from urllib.request import Request, build_opener

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from server.gemini_client import COUNTS, NoRedirect
from server.telemetry_db import TABLES, export_rows, identifier, now, sanitize_event, timestamp


def gateway(url, token, path, payload=None):
    parsed = urlsplit(url)
    if (not token or not parsed.hostname or parsed.username or parsed.password or parsed.query
            or parsed.fragment or not (parsed.scheme == "https" or
            (parsed.scheme == "http" and parsed.hostname in ("127.0.0.1", "localhost", "::1")))):
        raise ValueError("请使用 HTTPS 网关地址并提供口令")
    data = json.dumps(payload).encode() if payload is not None else None
    request = Request(url.rstrip("/") + "/api/v1/" + path, data=data, headers={
        "Authorization": "Bearer " + token, "Content-Type": "application/json"})
    with build_opener(NoRedirect()).open(request, timeout=270) as response:
        return json.load(response)


def load_export(path, days):
    path = Path(path)
    if path.suffix.lower() in (".sqlite", ".sqlite3", ".db"):
        with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as conn:
            return export_rows(conn, days)
    with path.open(encoding="utf-8-sig") as source:
        if path.suffix.lower() != ".jsonl":
            return json.load(source)
        result = {k: [] for k in TABLES}
        for line in source:
            if line.strip():
                row = json.loads(line)
                table = row.pop("table", "review_events")
                result[table].append(row)
        return result


RUN_STATS = ("requested_count", "accepted_count", "dropped_count", "missing_evidence_count",
             "duplicate_count")


def normalize(data, days, secrets=()):
    cutoff = (now() - timedelta(days=days)).isoformat()
    clean = {k: [] for k in TABLES}
    clean["rules_version"] = identifier(data.get("rules_version") or "unknown", secrets)
    seen = set()
    for table in TABLES:
        for raw in data.get(table, []):
            at = timestamp(raw["at"])
            if at < cutoff:
                continue
            if table == "review_events":
                event = sanitize_event(raw, secrets)
                if event["event_id"] not in seen:
                    clean[table].append(event)
                    seen.add(event["event_id"])
                continue
            row = {"at": at, "rules_version": identifier(raw.get("rules_version") or "unknown", secrets)}
            if table == "generation_runs":
                for key in ("run_id", "source_type", "parser_version", "status"):
                    row[key] = identifier(raw.get(key) or "unknown", secrets)
            for key in RUN_STATS if table == "generation_runs" else COUNTS:
                n = raw.get(key, 0)
                if type(n) is not int or n < 0:
                    raise ValueError("invalid counter")
                row[key] = n
            clean[table].append(row)
        clean[table].sort(key=lambda x: x["at"])
    return clean


def question_key(event):
    return event["question_id"] or event["event_id"]


def question_rows(events, seed):
    pool, complaints, overrides = {}, [], []
    for event in events:
        key = question_key(event)
        merged = pool.setdefault(key, {"payload": {}})
        merged.update({k: v for k, v in event.items() if v and k != "payload"})
        merged["payload"].update(event["payload"])
        if event["event_type"] == "question_feedback":
            complaints.append(event)
        if event["event_type"] == "answer_overridden":
            overrides.append(event)

    def expand(event):
        latest = pool[question_key(event)]
        return {**latest, **{k: v for k, v in event.items() if v},
                "payload": {**latest["payload"], **event["payload"]}}

    excluded = {question_key(event) for event in complaints}
    strata = defaultdict(list)
    for key, event in sorted(pool.items()):
        if key not in excluded and event.get("question_id"):
            strata[event.get("source_type", ""), event.get("question_type", "")].append(event)
    rng = random.Random(seed)
    buckets = list(strata.values())
    for bucket in buckets:
        rng.shuffle(bucket)
    sample = []
    while buckets and len(sample) < 20:
        rng.shuffle(buckets)
        for bucket in buckets:
            sample.append(bucket.pop())
            if len(sample) == 20:
                break
        buckets = [b for b in buckets if b]
    return list(map(expand, complaints)), list(map(expand, overrides)), sample


def percent(n, d):
    return f"{n / d:.1%}" if d else "—"


def stats(runs, calls, events, sample):
    accepted = sum(r["accepted_count"] for r in runs)
    generated = accepted + sum(r["dropped_count"] for r in runs)
    adopted = sum(e["payload"].get("adopted_count", e["payload"].get("question_count", 1 if e["question_id"] else 0))
                  for e in events if e["event_type"] == "deck_adopted")
    submissions = [e["payload"] for e in events if e["event_type"] == "answer_submitted"]
    correct = [p.get("correct", p.get("is_correct")) for p in submissions]
    graded = [x for x in correct if isinstance(x, bool)]
    assessed = [e["payload"].get("bad_question", e["payload"].get("is_bad")) for e in sample]
    labels = [x for x in assessed if isinstance(x, bool)]
    tokens = sum(c["totalTokenCount"] for c in calls)
    return {
        "总生成批次": len(runs), "总采纳题数": adopted, "预览采纳率": percent(adopted, accepted),
        "依据缺失率": percent(sum(r["missing_evidence_count"] for r in runs), generated),
        "抽检坏题率": percent(sum(labels), len(labels)),
        "用户做错率": percent(graded.count(False), len(graded)),
        "判题改判率": percent(sum(e["event_type"] == "answer_overridden" for e in events), len(submissions)),
        "总 Token": tokens, "缓存命中率": percent(sum(c["cachedContentTokenCount"] for c in calls),
                                              sum(c["promptTokenCount"] for c in calls)),
        "每道采纳题平均 Token": round(tokens / adopted, 1) if adopted else "—",
    }


def escape(value):
    return html.escape(str(value), quote=True)


def table(headers, rows):
    head = "".join(f"<th>{escape(h)}</th>" for h in headers)
    cells = "".join("<tr>" + "".join(f"<td>{escape(v)}</td>" for v in row) + "</tr>" for row in rows)
    if not cells:
        return "<p>本期无记录</p>"
    return f'<div class="scroll"><table><thead><tr>{head}</tr></thead><tbody>{cells}</tbody></table></div>'


def question_table(events):
    def row(event):
        p = event["payload"]
        source = [event.get("source_type"), event.get("question_type"), p.get("chapter"),
                  f"第 {p['page']} 页" if p.get("page") else "", p.get("source_chunk_id"), p.get("source"),
                  event.get("question_id"), event.get("rules_version")]
        items = [*p.get("options", []), *p.get("match_left", []), *p.get("match_right", [])]
        return (p.get("content") or p.get("question_summary") or p.get("question") or "—",
                "\n".join(items + ["答案　" + (p.get("reference_answer") or p.get("answer") or "—")]),
                p.get("explanation", "—"), p.get("evidence_quote", "—"),
                "\n".join(filter(None, source)),
                "\n".join(filter(None, (p.get("reason"), p.get("feedback_reason"), p.get("note")))) or "—")
    return table(("题干", "选项与答案", "解析", "原文依据", "来源与题号", "反馈与备注"), map(row, events))


STYLE = """
*{box-sizing:border-box}body{margin:0;background:#f3f6fa;color:#142e48;font:15px/1.65 'Microsoft YaHei',sans-serif}
main{max-width:1420px;margin:auto;padding:3vw}header{border-top:6px solid #136c62;padding:20px 0}
h1,h2{font-family:'STKaiti','KaiTi',serif;margin:0}h1{font-size:36px}h2{margin:36px 0 12px;font-size:24px}
p,small{color:#485e73}section{display:grid;grid-template-columns:repeat(auto-fit,minmax(185px,1fr));gap:10px}
article,.scroll{background:white;border-radius:8px}article{padding:15px 18px}
strong{display:block;font:600 26px/1.45 Consolas,monospace;color:#136c62}
.scroll{overflow:auto}table{width:100%;border-collapse:collapse;text-align:left}
td,th{vertical-align:top;min-width:112px;max-width:320px;padding:13px;white-space:pre-wrap;overflow-wrap:anywhere}
th{background:#deebe9;white-space:nowrap}td{border-bottom:1px solid #deebe9}td:first-child{font-weight:600}
td:nth-child(4){background:#f0f8f6;border-left:3px solid #67ac9c}tr:hover td{background:#fff3d2}
@media print{body{background:white;font-size:10pt}td,th{min-width:0;padding:4px;white-space:pre-wrap}tr{break-inside:avoid}}
"""


def report(data, out_dir, days=14, seed=0, secrets=()):
    clean = normalize(data, days, secrets)
    calls, runs, events = (clean[k] for k in TABLES)
    complaints, overrides, sample = question_rows(events, seed)
    blocked = [r for r in runs if r["dropped_count"] or r["status"] == "blocked"]
    metrics = stats(runs, calls, events, sample)
    cards = "".join(f"<article>{k}<strong>{v}</strong></article>" for k, v in metrics.items())
    versions = sorted({row["rules_version"] or "unknown" for row in calls + runs + events})
    comparison = []
    for version in versions:
        subsets = [[r for r in group if (r.get("rules_version") or "unknown") == version]
                   for group in (runs, calls, events, sample)]
        comparison.append([version, *stats(*subsets).values()])

    causes = [
        ("解析问题", "核对低置信度页面、漏行、表格与公式", {"parse", "parser", "解析问题"}),
        ("出题规则问题", "核对依据、答案歧义、重复题和拦截批次", {"generation", "rules", "出题规则问题"}),
        ("判题问题", "核对参考答案、语义等价和人工改判", {"judge", "判题问题"}),
    ]
    checks = []
    for title, instruction, labels in causes:
        ids = [question_key(e) for e in events if e["payload"].get("attribution") in labels
               or (title == "判题问题" and e["event_type"] == "answer_overridden")
               or (title == "解析问题" and e["payload"].get("confidence") == "low")]
        if title == "出题规则问题":
            ids += [r["run_id"] for r in blocked]
        checks.append((title, instruction, "、".join(dict.fromkeys(ids)) or "—"))
    sections = [
        ("投诉反馈", complaints, question_table(complaints)),
        ("人工改判", overrides, question_table(overrides)),
        ("拦截与异常批次", blocked, table(
            ("批次", "来源", "解析版本", "规则", "请求", "通过", "拦截", "缺依据", "重复", "状态"),
            ((r["run_id"], r["source_type"], r["parser_version"], r["rules_version"],
              *(r[k] for k in RUN_STATS), r["status"]) for r in blocked))),
        ("未投诉题抽检", sample, question_table(sample)),
        ("归因清单", checks, table(("方向", "核查内容", "相关题号或批次"), checks)),
        ("规则版本对比", comparison, table(("规则版本", *metrics), comparison)),
    ]
    content = "".join(f"<h2>{title} · {len(rows)}</h2>{body}" for title, rows, body in sections)
    page = f"""<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
<title>多多学 · 双周质量审查</title><style>{STYLE}</style><main>
<header><h1>多多学 · 双周质量审查</h1><small>近 {days} 天　当前规则 {escape(clean['rules_version'])}　抽样种子 {seed}</small></header>
<section>{cards}</section><p>坏题率只统计抽样中已人工标注的题。做错率按有效作答计算。无分母时显示 —。</p>
{content}</main></html>"""
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    (out / "biweekly_report.html").write_text(page, encoding="utf-8")
    with (out / "summary.csv").open("w", newline="", encoding="utf-8-sig") as stream:
        writer = csv.writer(stream)
        writer.writerow(["规则版本", *metrics])
        writer.writerow(["合计", *metrics.values()])
        for version, *values in comparison:
            writer.writerow([("'" if version.startswith(("-", "+", "=", "@")) else "") + version, *values])
    with (out / "events.jsonl").open("w", encoding="utf-8") as stream:
        for event in events:
            stream.write(json.dumps(event, ensure_ascii=False) + "\n")
    return metrics


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--gateway-url")
    group.add_argument("--input-json", "--input-jsonl", "--input-sqlite", dest="path")
    parser.add_argument("--token", default=os.getenv("REVIEW_READ_TOKEN"))
    parser.add_argument("--days", type=int, default=14)
    parser.add_argument("--out-dir", default="review")
    parser.add_argument("--seed", type=int, default=0)
    args = parser.parse_args()
    if not 1 <= args.days <= 90:
        parser.error("天数范围为 1 到 90")
    try:
        data = (load_export(args.path, args.days) if args.path else
                gateway(args.gateway_url, args.token, f"review/export?days={args.days}"))
        secrets = [args.token, os.getenv("GEMINI_API_KEY"), os.getenv("REVIEW_READ_TOKEN"),
                   *[v.strip() for v in os.getenv("DEVICE_TOKENS", "").split(",")]]
        report(data, args.out_dir, args.days, args.seed, secrets)
    except Exception:
        raise SystemExit("审查失败，请检查导出格式、路径、网关和只读口令") from None


if __name__ == "__main__":
    main()
