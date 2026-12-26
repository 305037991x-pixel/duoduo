"""Duoduo personal gateway. Run with python -m server.gateway."""
import base64
import hashlib
import hmac
import json
import os
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

if __package__:
    from . import prompt_rules as rules
    from .gemini_client import Gemini, ModelError
    from .telemetry_db import Store, identifier
else:
    import prompt_rules as rules
    from gemini_client import Gemini, ModelError
    from telemetry_db import Store, identifier

MAX_BYTES = 6 * 1024 * 1024
MIMES = ("image/jpeg", "image/png", "image/webp", "application/pdf")
EXPORT = "/api/v1/review/export"


class Failure(Exception):
    def __init__(self, status, code, message):
        self.status = status
        self.details = {"error": message, "code": code}


def require(condition):
    if not condition:
        raise ValueError("invalid input")


def fields(obj, allowed):
    require(isinstance(obj, dict) and obj.keys() <= set(allowed.split()))


def inline(item):
    require(item["mime"] in MIMES and rules.nonempty(item["base64"]))
    base64.b64decode(item["base64"], validate=True)
    return {"inlineData": {"mimeType": item["mime"], "data": item["base64"]}}


def parse_parts(pages):
    require(isinstance(pages, list) and 1 <= len(pages) <= 10)
    numbers, parts = [], []
    for item in pages:
        fields(item, "page mime base64")
        n = item["page"]
        require(type(n) is int and n > 0 and n not in numbers)
        numbers.append(n)
        parts.extend([{"text": f"第{n}页"}, inline(item)])
    return numbers, parts


def check_pages(data, numbers):
    pages = data["pages"]
    require(isinstance(pages, list) and len(pages) == len(numbers))
    by_number = {}
    for page in pages:
        fields(page, "page text confidence")
        require(type(page["page"]) is int and isinstance(page["text"], str)
                and page["confidence"] in ("high", "medium", "low"))
        by_number[page["page"]] = page
    return {"parser_version": "cloud-v1", "pages": [by_number[n] for n in numbers]}


def check_judge(data):
    require(type(data["correct"]) is bool and rules.nonempty(data["feedback"]))
    return {"correct": data["correct"], "feedback": data["feedback"]}


class Gateway:
    def __init__(self, env, client=None):
        key = env.get("GEMINI_API_KEY", "").strip()
        self.devices = [s.strip() for s in env.get("DEVICE_TOKENS", "").split(",") if s.strip()]
        review = env.get("REVIEW_READ_TOKEN", "").strip()
        self.review = [review] if review else self.devices
        self.secrets = [key, *self.devices, *self.review]
        self.level = env.get("GEMINI_THINKING_LEVEL", "MEDIUM")
        self.budget = int(env.get("DAILY_TOKEN_BUDGET", "500000"))
        if (not self.devices or not key or self.level not in ("MEDIUM", "LOW")
                or self.budget < 0 or review in self.devices):
            raise ValueError("check gateway environment")
        self.client = client or Gemini(key, env.get("GEMINI_MODEL", "gemini-helium"), env.get("GEMINI_PROXY"))
        self.version, self.registry = rules.load_rules(env.get("RULES_DIR", "/etc/duoduo-gateway/rules"))
        self.store = Store(env.get("TELEMETRY_DB", "./duoduo_telemetry.sqlite3"))
        # A single paid call at a time keeps budget and request-id checks atomic.
        self.billing = threading.Lock()
        self.cache = {}

    def authorize(self, path, authorization):
        tokens = self.review if path == EXPORT else self.devices
        for index, token in enumerate(tokens):
            if hmac.compare_digest(authorization.encode(), ("Bearer " + token).encode()):
                return index
        raise Failure(401, "unauthorized", "口令无效")

    def call(self, op, version, prompt, parts, schema, level, validate):
        if self.store.used() >= self.budget:
            raise Failure(429, "budget_exceeded", "今日用量已达上限")
        usage = None
        ok = False
        try:
            data, usage = self.client.generate(prompt, parts, schema, level)
            result = validate(data)
            body = json.dumps(result, ensure_ascii=False)
            if any(s in body for s in self.secrets):
                raise ModelError(usage)
            body.encode()
            ok = True
            return {**result, "usage": usage}
        except ModelError as exc:
            usage = exc.usage
            raise Failure(502, "model_error", "模型暂时无法返回有效结果") from None
        except (KeyError, TypeError, ValueError, RecursionError):
            raise Failure(502, "model_error", "模型返回格式无效") from None
        finally:
            if usage is not None:
                self.store.record_call(op, self.client.model, version, usage, ok)

    def parse(self, pages):
        numbers, parts = parse_parts(pages)
        return self.call("parse", self.version, rules.PARSE, parts, rules.PAGE_SCHEMA,
                         "LOW", lambda data: check_pages(data, numbers))

    def quiz(self, req, device):
        fields(req, "request_id material_hash source_type parser_version question_count chunks images rule_version_override")
        version = req.get("rule_version_override")
        if version is None:
            version = self.version
        require(isinstance(version, str) and version in self.registry)
        request_id = identifier(req["request_id"], self.secrets)
        key = (device, request_id)
        fingerprint = hashlib.sha256(json.dumps(req, sort_keys=True).encode()).digest()
        self.expire()
        if key in self.cache:
            _, previous, response = self.cache[key]
            if previous != fingerprint:
                raise Failure(409, "request_conflict", "请求编号已用于其他内容")
            return response
        count = req["question_count"]
        require(type(count) is int and 1 <= count <= 25 and req["source_type"] in rules.SOURCES)
        for field in ("material_hash", "parser_version"):
            req[field] = identifier(req[field], self.secrets)
        chunks, images = req.get("chunks", []), req.get("images", [])
        require(isinstance(chunks, list) and isinstance(images, list) and (chunks or images))
        for image in images:
            fields(image, "mime base64")
            require(image["mime"] in MIMES[:3])
        sources, parts = {}, []
        for chunk in chunks:
            fields(chunk, "id chapter page text")
            cid = identifier(chunk["id"])
            require(cid not in sources and rules.nonempty(chunk["text"]))
            sources[cid] = chunk["text"]
            parts.append({"text": json.dumps(chunk, ensure_ascii=False)})
        parsed_usage = None
        if not chunks:
            # A verbatim anchor is required even for photo-only input.
            parsed = self.parse([dict(img, page=i) for i, img in enumerate(images, 1)])
            parsed_usage = parsed["usage"]
            for page in parsed["pages"]:
                cid = f"image-{page['page']}"
                sources[cid] = page["text"]
                parts.append({"text": json.dumps(dict(page, id=cid), ensure_ascii=False)})
        else:
            parts.extend(inline(img) for img in images)
        parts.append({"text": f"请生成 {count} 道题。"})
        run_id = str(uuid.uuid4())
        try:
            checked = self.call("generate", version, rules.quiz_prompt(self.registry[version]), parts,
                                rules.QUIZ_SCHEMA, self.level, lambda d: rules.check_quiz(d, sources, count))
        except Failure as exc:
            if exc.status == 502:
                self.store.record_run(run_id, version, req, {})
            raise
        self.store.record_run(run_id, version, req, checked)
        if parsed_usage:
            checked["usage"] = {k: v + parsed_usage[k] for k, v in checked["usage"].items()}
        response = dict(checked, run_id=run_id, model=self.client.model, rules_version=version)
        self.cache[key] = (time.monotonic() + 600, fingerprint, response)
        return response

    def expire(self):
        current = time.monotonic()
        self.cache = {k: entry for k, entry in self.cache.items() if entry[0] > current}

    def route(self, method, path, query, req, device):
        if method == "GET":
            if path == "/api/v1/health":
                return dict(ok=True, model=self.client.model, thinking_level=self.level,
                            rules_version=self.version, daily_tokens_used=self.store.used(),
                            daily_token_budget=self.budget)
            if path == EXPORT:
                days = int(parse_qs(query, keep_blank_values=True).get("days", ["14"])[0])
                require(1 <= days <= 90)
                return dict(self.store.export(days), rules_version=self.version)
        elif method == "POST":
            if path == "/api/v1/telemetry/events":
                fields(req, "events")
                require(isinstance(req["events"], list))
                return self.store.insert_events(req["events"], self.secrets)
            if path == "/api/v1/telemetry/delete":
                fields(req, "question_ids material_hashes")
                return dict(ok=True, deleted_count=self.store.delete(req))
            with self.billing:
                if path == "/api/v1/quiz/generate":
                    return self.quiz(req, device)
                if path == "/api/v1/quiz/judge":
                    fields(req, "mode question reference_answer user_answer evidence_quote")
                    require(req["mode"] in ("fill_blank", "essay")
                            and all(rules.nonempty(req[k]) for k in ("question", "reference_answer", "user_answer"))
                            and isinstance(req.get("evidence_quote", ""), str))
                    return self.call("judge", self.version, rules.JUDGE,
                                     [{"text": json.dumps(req, ensure_ascii=False)}],
                                     rules.JUDGE_SCHEMA, "LOW", check_judge)
                if path == "/api/v1/pdf/parse-pages":
                    fields(req, "material_hash pages")
                    identifier(req["material_hash"])
                    return self.parse(req["pages"])
        raise Failure(404, "not_found", "接口不存在")


class Handler(BaseHTTPRequestHandler):
    timeout = 135

    def log_message(self, *args):
        pass

    def send_error(self, code, message=None, explain=None):
        self.reply(code, {"error": "请求无法处理", "code": "http_error"})

    def reply(self, status, result):
        raw = json.dumps(result, ensure_ascii=False, allow_nan=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        try:
            app = self.server.app
            url = urlsplit(self.path)
            device = app.authorize(url.path, self.headers.get("Authorization", ""))
            body = None
            require("Transfer-Encoding" not in self.headers and len(self.headers.get_all("Content-Length", [])) <= 1)
            size = int(self.headers.get("Content-Length", "0"))
            if size > MAX_BYTES:
                raise Failure(413, "request_too_large", "请求超过 6 MB")
            if self.command == "POST":
                require(size > 0)
                raw = self.rfile.read(size)
                require(len(raw) == size)
                body = json.loads(raw.decode("utf-8"))
                require(isinstance(body, dict))
                json.dumps(body, ensure_ascii=False, allow_nan=False).encode()
            result = app.route(self.command, url.path, url.query, body, device)
            self.reply(200, result)
        except Failure as exc:
            self.reply(exc.status, exc.details)
        except (TypeError, KeyError, ValueError, RecursionError, OverflowError):
            self.reply(400, {"error": "请检查请求字段和范围", "code": "invalid_request"})
        except Exception:
            self.reply(500, {"error": "网关暂时不可用", "code": "internal_error"})

    do_POST = do_GET


class Server(ThreadingHTTPServer):
    def __init__(self, app, address=("127.0.0.1", 18762)):
        self.app = app
        self.next_cleanup = time.monotonic() + 60
        super().__init__(address, Handler)

    def service_actions(self):
        if time.monotonic() >= self.next_cleanup:
            self.app.store.cleanup()
            if self.app.billing.acquire(blocking=False):
                try:
                    self.app.expire()
                finally:
                    self.app.billing.release()
            self.next_cleanup = time.monotonic() + 60

    def handle_error(self, request, client_address):
        # Do not print exceptions containing request data or upstream details.
        pass


if __name__ == "__main__":
    try:
        with Server(Gateway(os.environ)) as server:
            server.serve_forever()
    except Exception:
        raise SystemExit("网关无法运行，请检查环境配置、规则、数据目录和端口") from None
