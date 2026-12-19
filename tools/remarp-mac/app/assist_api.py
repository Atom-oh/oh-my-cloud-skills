"""Send one presentation-assist prompt to the Claude API with the official Anthropic Python SDK.

The core runs this file as ``python3 -E -B assist_api.py`` in an empty temporary folder and
writes one JSON object to stdin: ``{"model": "claude-...", "prompt": "...", "max_tokens": N}``.
Nothing the user wrote is passed as an argument. It prints exactly one JSON line to stdout:
``{"text": "<the reply>"}`` or ``{"error": "<code>"}`` with a code from ``CODES``. The core maps
codes to messages and validates the reply itself; this script never prints SDK error text,
credentials or the environment.

Only an explicit ``ANTHROPIC_API_KEY`` is used: without one the script stops with ``no_key``
before the SDK is imported, and every other ``ANTHROPIC_*`` variable (auth token, profile,
federation, base URL) is dropped first, so neither a login session nor a saved profile can be
billed in its place. The endpoint is pinned to the public API, and the SDK does not retry, so
one request is at most one billed call.
"""
import json
import os
import re
import sys

API_URL = "https://api.anthropic.com"
MODEL = re.compile(r"claude-[a-z0-9][a-z0-9.\-]{0,99}")
MAX_PROMPT = 200_000
MAX_TOKENS = 16_000
TIMEOUT = 150.0
CODES = {
    "bad_request", "no_sdk", "no_key", "auth", "permission", "model", "rate_limit", "overloaded",
    "connection", "timeout", "refusal", "max_tokens", "invalid", "api", "empty",
}


def answer(**reply):
    sys.stdout.write(json.dumps(reply, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def fail(code):
    answer(error=code if code in CODES else "api")
    return 1


def read_request():
    try:
        request = json.loads(sys.stdin.read())
    except ValueError:
        return None
    if not isinstance(request, dict):
        return None
    model, prompt, limit = request.get("model"), request.get("prompt"), request.get("max_tokens", MAX_TOKENS)
    if not isinstance(model, str) or not MODEL.fullmatch(model):
        return None
    if not isinstance(prompt, str) or not prompt.strip() or len(prompt) > MAX_PROMPT:
        return None
    if not isinstance(limit, int) or isinstance(limit, bool) or not 1 <= limit <= MAX_TOKENS:
        return None
    return model, prompt, limit


def only_api_key():
    """The API key, after removing every other ANTHROPIC_* variable the SDK could read instead."""
    for name in [n for n in os.environ if n.startswith("ANTHROPIC_") and n != "ANTHROPIC_API_KEY"]:
        del os.environ[name]
    return os.environ.get("ANTHROPIC_API_KEY", "").strip()


def main():
    # The script folder (the app bundle) stays first on sys.path; the working folder never counts.
    sys.path[:] = [p for p in sys.path if p not in ("", ".", os.getcwd())]
    request = read_request()
    if request is None:
        return fail("bad_request")
    model, prompt, limit = request
    key = only_api_key()
    if not key:
        return fail("no_key")
    try:
        import anthropic
    except Exception:  # noqa: BLE001 - missing, or too new for this Python (anthropic 1.x needs 3.10+)
        return fail("no_sdk")
    # 529 has its own class in newer SDKs; every other 5xx is an InternalServerError.
    overloaded = tuple(c for c in (getattr(anthropic, "OverloadedError", None), anthropic.InternalServerError) if c)
    try:
        client = anthropic.Anthropic(api_key=key, base_url=API_URL, max_retries=0, timeout=TIMEOUT)
        response = client.messages.create(
            model=model,
            max_tokens=limit,
            messages=[{"role": "user", "content": prompt}],
        )
    except anthropic.AuthenticationError:
        return fail("auth")
    except anthropic.PermissionDeniedError:
        return fail("permission")
    except anthropic.NotFoundError:
        return fail("model")
    except anthropic.RateLimitError:
        return fail("rate_limit")
    except overloaded:
        return fail("overloaded")
    except anthropic.BadRequestError:
        return fail("invalid")
    except anthropic.APITimeoutError:
        return fail("timeout")
    except anthropic.APIConnectionError:
        return fail("connection")
    except anthropic.APIStatusError:
        return fail("api")
    except Exception:  # noqa: BLE001 - no SDK text may reach the app
        return fail("api")
    stop = getattr(response, "stop_reason", None)
    if stop == "refusal":
        return fail("refusal")
    if stop == "max_tokens":
        return fail("max_tokens")
    text = "".join(
        block.text for block in getattr(response, "content", None) or []
        if getattr(block, "type", None) == "text" and isinstance(getattr(block, "text", None), str)
    ).strip()
    if not text:
        return fail("empty")
    answer(text=text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
