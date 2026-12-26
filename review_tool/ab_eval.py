"""Compare two pre-installed rule versions on the same fixed JSONL corpus."""
import argparse
import json
import os
import random
import sys
import uuid
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from review_tool.biweekly_review import gateway
from server.prompt_rules import SOURCES, check_quiz, nonempty, validate_rule
from server.telemetry_db import identifier


def sample_request(sample):
    fields = ("material_hash", "source_type", "parser_version", "question_count", "chunks")
    req = {k: sample[k] for k in fields}
    identifier(req["material_hash"])
    identifier(req["parser_version"])
    if (req["source_type"] not in SOURCES or type(req["question_count"]) is not int
            or not 1 <= req["question_count"] <= 25 or not isinstance(req["chunks"], list)
            or not req["chunks"]):
        raise ValueError("invalid sample")
    sources = {}
    for chunk in req["chunks"]:
        key = identifier(chunk["id"])
        if key in sources or not nonempty(chunk["text"]) or chunk.keys() - {"id", "chapter", "page", "text"}:
            raise ValueError("invalid chunk")
        sources[key] = chunk["text"]
    return req, sources


def score(rows):
    if not rows:
        return dict.fromkeys(("pass_rate", "duplicate_rate", "evidence_coverage", "tokens"))
    requested = accepted = duplicates = missing = generated = tokens = 0
    measured = True
    for req, sources, result in rows:
        checked = check_quiz(result, sources, req["question_count"])
        requested += req["question_count"]
        accepted += len(checked["questions"])
        generated += len(result["questions"]) + result.get("dropped_count", 0)
        duplicates += checked["duplicate_count"] + result.get("duplicate_count", 0)
        missing += checked["missing_evidence_count"] + result.get("missing_evidence_count", 0)
        usage = result.get("usage", {})
        if "totalTokenCount" not in usage:
            measured = False
        tokens += usage.get("totalTokenCount", 0)
    return {"pass_rate": accepted / requested,
            "duplicate_rate": duplicates / generated if generated else None,
            "evidence_coverage": (generated - missing) / generated if generated else None,
            "tokens": tokens if measured else None}


def evaluate(samples, current, candidate, seed=0, url=None, token=None):
    versions = [validate_rule(rule)["version"] for rule in (current, candidate)]
    if versions[0] == versions[1] or not samples:
        raise ValueError("need two distinct rules and a nonempty sample set")
    prepared = [(sample_request(s), s.get("responses", {})) for s in samples]
    rng = random.Random(seed)
    order = versions.copy()
    rng.shuffle(order)
    groups = dict(zip(("A", "B"), order))
    rows = {"A": [], "B": []}
    for (req, sources), recorded in prepared:
        labels = list(groups)
        rng.shuffle(labels)
        for label in labels:
            version = groups[label]
            if url:
                payload = dict(req, request_id=str(uuid.uuid4()), rule_version_override=version)
                result = gateway(url, token, "quiz/generate", payload)
                if result["rules_version"] != version:
                    raise ValueError("rule mismatch")
            elif recorded:
                result = recorded[version]
            else:
                continue
            rows[label].append((req, sources, result))
    if 0 < len(rows["A"]) < len(samples):
        raise ValueError("incomplete recordings")
    metrics = {label: score(group) for label, group in rows.items()}
    diff = {k: metrics["B"][k] - v if v is not None and metrics["B"][k] is not None else None
            for k, v in metrics["A"].items()}
    return {"sample_count": len(samples), "evaluated": len(rows["A"]), **metrics, "B_minus_A": diff}, groups


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", type=Path, required=True)
    parser.add_argument("--current", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--reveal", action="store_true")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--dry-run", action="store_true")
    mode.add_argument("--gateway-url")
    parser.add_argument("--token", default=os.getenv("DEVICE_TOKEN"))
    args = parser.parse_args()
    try:
        samples = [json.loads(line) for line in args.samples.read_text(encoding="utf-8-sig").splitlines()
                   if line.strip()]
        rules = [json.loads(p.read_text(encoding="utf-8-sig")) for p in (args.current, args.candidate)]
        metrics, groups = evaluate(samples, *rules, args.seed, args.gateway_url, args.token)
        if args.reveal:
            metrics["versions"] = groups
        print(json.dumps(metrics, indent=2, allow_nan=False))
    except Exception:
        raise SystemExit("盲测失败，请检查规则版本、样本、网关和设备口令") from None


if __name__ == "__main__":
    main()
