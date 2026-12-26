"""Minimal Gemini transport. Never forward upstream errors or credentials."""
import json
import re
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener

COUNTS = ("promptTokenCount", "cachedContentTokenCount", "candidatesTokenCount",
          "thoughtsTokenCount", "totalTokenCount")


class ModelError(Exception):
    def __init__(self, usage=None):
        super().__init__("invalid model response")
        self.usage = usage or dict.fromkeys(COUNTS, 0)


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def parse_response(response):
    usage = dict.fromkeys(COUNTS, 0)
    try:
        metadata = response["usageMetadata"]
        for key in COUNTS:
            n = metadata.get(key, 0)
            if type(n) is not int or not 0 <= n < 2**40:
                raise ModelError(usage)
            usage[key] = n
        if not usage["totalTokenCount"]:
            raise ModelError(usage)
        first = response["candidates"][0]
        if first["finishReason"] != "STOP":
            raise ModelError(usage)
        body = "".join(p["text"] for p in first["content"]["parts"] if not p.get("thought"))
        data = json.loads(body)
        if not isinstance(data, dict):
            raise ModelError(usage)
        return data, usage
    except (TypeError, ValueError, AttributeError, IndexError, KeyError, RecursionError):
        raise ModelError(usage) from None


class Gemini:
    def __init__(self, key, model="gemini-helium", proxy=None):
        if not key or not re.fullmatch(r"[A-Za-z0-9._-]+", model):
            raise ValueError("check GEMINI_API_KEY and GEMINI_MODEL")
        self.key = key
        self.model = model
        self.opener = build_opener(ProxyHandler({"https": proxy} if proxy else {}), NoRedirect())

    def generate(self, prompt, parts, schema, level):
        payload = {
            "systemInstruction": {"parts": [{"text": prompt}]},
            "contents": [{"role": "user", "parts": parts}],
            "generationConfig": {"thinkingConfig": {"thinkingLevel": level},
                                 "responseMimeType": "application/json",
                                 "responseJsonSchema": schema},
        }
        request = Request(
            f"https://generativelanguage.googleapis.com/v1beta/models/{self.model}:generateContent",
            data=json.dumps(payload, ensure_ascii=False).encode(),
            headers={"Content-Type": "application/json", "x-goog-api-key": self.key},
        )
        try:
            with self.opener.open(request, timeout=120) as response:
                return parse_response(json.load(response))
        except (OSError, ValueError, RecursionError):
            raise ModelError() from None
