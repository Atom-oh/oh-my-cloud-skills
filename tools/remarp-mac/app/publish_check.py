#!/usr/bin/env python3
"""Pre-publish check: a static, deterministic quality score for an audience bundle.

The Mac app runs this through `compile.py publish-check` right before the final publish
confirmation. It reads the `public/` folder that will be uploaded and the slide titles and
speaker notes the app holds, and returns a 0-100 score, per-category results and findings.

It never blocks publishing and never calls a network or an AI model. It is not the
content-review-agent gate: it cannot judge accuracy, terminology or message clarity, and its
text-density rules estimate overflow without rendering. Matched sensitive values are masked in
every finding; the raw value never leaves this module.

Request (stdin JSON):
    {"folder": "<public dir>", "slides": [{"title": str, "notes": str, "text": str}],
     "public_notes": [str]}
`slides` is optional (notes are then "not measured"). Their `notes` are the presenter's notes,
private edits on this Mac included; `text` is the slide's text as the app knows it and is used
only when the bundle has no recognisable slide elements. `public_notes`, present only when the
deck's own notes ship inside the bundle, are scanned for sensitive data with the page text.

Stdlib only.
"""
import html as html_mod
import json
import re
import struct
import sys
import time
import zlib
from html.parser import HTMLParser
from pathlib import Path

VERSION = 1

# Categories and their weights (sum 100).
CATEGORIES = (
    ("structure", "구성", 20),
    ("density", "텍스트 분량", 20),
    ("notes", "발표자 노트", 15),
    ("assets", "이미지·리소스", 15),
    ("sensitive", "민감 정보", 20),
    ("polish", "마무리", 10),
)
WEIGHTS = {key: weight for key, _, weight in CATEGORIES}
NAMES = {key: name for key, name, _ in CATEGORIES}

# A per-slide rule costs BASE of the category plus SLOPE times the share of slides it hits; a
# deck-level warning costs DECK_WARNING of the category; a critical finding empties the category.
BASE = 0.15
SLOPE = 2.0
DECK_WARNING = 0.25
# A category at or below this share of its weight keeps the deck from GOOD, whatever the total.
WEAK_CATEGORY = 0.4
# What a viewer sees failing: empty slides, text that overflows, broken images. When these alone
# take a category to this share of its weight or less, the deck cannot score above REVIEW - 1.
# Missing titles or `alt` text cost points but are not a screen that fails.
FAILED_CATEGORY = 0.2
SCREEN_RULES = {"empty_slide", "wall_of_text", "dense_text", "many_bullets", "broken_image", "render_partial"}
# A deck that renders blank or broken: the score is held at FATAL_CAP whatever else passes.
FATAL = {"blank_page": "빈 화면", "blank_deck": "대부분 빈 슬라이드", "missing_script": "없는 스크립트",
         "missing_style": "없는 스타일시트", "empty_script": "빈 스크립트 파일",
         "render_blank": "브라우저 화면에 슬라이드 없음", "render_missing": "표시되지 않는 슬라이드"}
FATAL_CAP = 30
# The app opens the bundle in an offscreen browser before the check and passes what it measured
# as `render`. Without that measurement (it timed out, failed or never ran) the deck cannot be GOOD.
RENDER_UNMEASURED = {
    "timeout": "브라우저로 화면을 여는 검사가 제한 시간 안에 끝나지 않아 화면 표시를 확인하지 못했습니다.",
    "load": "브라우저로 시작 페이지를 불러오지 못해 화면 표시를 확인하지 못했습니다.",
}
RENDER_DEFAULT = "브라우저로 화면을 여는 검사를 하지 못해 화면 표시를 확인하지 못했습니다."
# A slide the browser does not show is "far fewer" when fewer than half of the expected show.
RENDER_SHORTFALL = 0.5
# The sensitive scan stops reading further files after this many seconds; those files are unscanned.
SCAN_SECONDS = 8.0
# Plain defects, not estimates: any one of them keeps the deck from GOOD. An empty stylesheet is
# one, not FATAL: when it leaves the screen blank or drops slides, render_blank or render_missing
# already holds the score at FATAL_CAP; an empty override file alone is not a deck that fails.
DEFECTS = {"empty_slide": "빈 슬라이드", "broken_image": "깨진 이미지", "placeholder": "임시 문구",
           "script_error": "스크립트 오류", "render_partial": "표시되지 않는 슬라이드",
           "empty_style": "빈 스타일시트 파일",
           "rrn": "주민등록번호", "thin_deck": "적은 슬라이드 수", "sparse_deck": "적은 내용"}

# Grade bands. They mirror the content-review-agent numbers so the scale reads the same, but
# this is a different, static check.
GOOD = 85
REVIEW = 70
# With less than this share of the weight measured, the score cannot reach GOOD.
COVERAGE_FOR_GOOD = 0.7

# Text density, in visible characters with whitespace collapsed.
DENSE_CHARS = 450
WALL_CHARS = 800
MAX_BULLETS = 10
LONG_TITLE = 60
SHORT_NOTE = 20
THIN_DECK = 3

TEXT_SUFFIXES = {".html", ".htm", ".js", ".mjs", ".css", ".json", ".md", ".txt", ".svg", ".csv",
                 ".yaml", ".yml", ".xml"}
# The framework folders are scanned for secrets only: they are shared code, not slide text.
FRAMEWORK_DIRS = ("common/", "_fw/")
SCAN_FILE_LIMIT = 4 << 20
SCAN_TOTAL_LIMIT = 48 << 20
LARGE_IMAGE = 5 << 20
LARGE_BUNDLE = 60 << 20
IMAGE_SUFFIXES = {".png", ".jpg", ".jpeg", ".gif", ".webp", ".avif", ".bmp", ".tif", ".tiff"}

VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param",
        "source", "track", "wbr"}
HIDDEN = {"script", "style", "template", "noscript", "head", "title"}
# Text inside these runs on with its neighbours, so a value split by `<b>` is still one value.
INLINE = {"a", "abbr", "b", "bdi", "bdo", "cite", "code", "data", "dfn", "em", "font", "i", "kbd", "mark", "q",
          "s", "samp", "small", "span", "strong", "sub", "sup", "time", "u", "var", "wbr"}
MEDIA = {"img", "canvas", "svg", "video", "iframe", "object", "embed", "picture", "audio"}
HEADINGS = {"h1", "h2", "h3"}
PANEL_CLASSES = {"tab-content", "tab-panel", "tab-pane"}
CODE = {"pre", "code"}
CSS_URL = re.compile(r"url\(\s*['\"]?([^'\")]+?)['\"]?\s*\)")
GENERIC_TITLE = re.compile(r"^(슬라이드|slide|page|페이지)\s*\d+$", re.I)

PLACEHOLDERS = tuple(re.compile(p) for p in (
    r"(?<![\w-])(?:TODO|TBD|FIXME|XXX)(?![\w-])",
)) + tuple(re.compile(p, re.I) for p in (
    r"lorem\s+ipsum",
    r"(?:여기에|텍스트를|내용을|제목을)\s*입력", r"\[(?:제목|내용|이미지|텍스트)\]",
    r"내용\s*추가\s*예정", r"click\s+to\s+add", r"\binsert\s+(?:text|title|image)\b",
))

# Values that look like secrets but are documentation examples or obvious placeholders.
# A run of `x` counts only in lower case or as the whole tail: real keys can contain `XXX`.
PLACEHOLDER_VALUE = re.compile(r"(?i:example|sample|your[_-]|placeholder|dummy|changeme|password$)|<[^>]*>|x{3,}|"
                               r"[xX]{4,}$|\*{3,}|\.\.\.|^0+$|^1234")

# `\b` is not used at the edges: Hangul is a word character, so `{key}입니다` has no boundary.
RAW_SECRETS = (
    ("aws_access_key", "AWS 액세스 키", re.compile(r"(?<![A-Za-z0-9])(?:AKIA|ASIA|ABIA|ACCA)[A-Z0-9]{16}(?![A-Za-z0-9])")),
    ("aws_secret_key", "AWS 비밀 액세스 키",
     re.compile(r"(?i)aws_?secret_?access_?key\W{0,4}[:=]\s*['\"]?([A-Za-z0-9/+=]{40})(?![A-Za-z0-9/+=])")),
    ("private_key", "개인 키", re.compile(r"-----BEGIN (?:RSA |EC |DSA |OPENSSH |ENCRYPTED )?PRIVATE KEY-----")),
    ("github_token", "GitHub 토큰", re.compile(r"(?<![A-Za-z0-9_])gh[pousr]_[A-Za-z0-9]{36,}")),
    ("slack_token", "Slack 토큰", re.compile(r"(?<![A-Za-z0-9_-])xox[abprs]-[A-Za-z0-9-]{10,}")),
    ("ai_api_key", "AI API 키", re.compile(r"(?<![A-Za-z0-9_-])sk-(?:ant-)?[A-Za-z0-9_-]{32,}")),
)
# A cheap literal that every match contains, so a large file without it skips the pattern.
SECRET_HINTS = {"aws_access_key": ("AKIA", "ASIA", "ABIA", "ACCA"), "aws_secret_key": ("ecret", "ECRET"),
                "private_key": ("PRIVATE KEY",), "github_token": ("ghp_", "gho_", "ghu_", "ghs_", "ghr_"),
                "slack_token": ("xox",), "ai_api_key": ("sk-",)}
# `암호` is left out: in Korean slides it usually means a cipher (`대칭 암호: AES-256`).
PASSWORD_RULE = re.compile(r"(?i)(?:password|passwd|pwd|비밀번호|패스워드)\s*[:=：]\s*['\"]?([^\s'\"<>,;]{4,})")
RRN = re.compile(r"(?<![\d-])\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])-[1-4]\d{6}(?![\d-])")
PHONE = re.compile(r"(?<![\d-])(?:01[016789]|0(?:2|[3-6][1-5]))[-. ]\d{3,4}[-. ]\d{4}(?![\d-])")
# Explicit edges rather than `\b`: Hangul is a word character, so `문의hong@corp.kr` has no boundary.
EMAIL = re.compile(r"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,})(?![A-Za-z0-9-])")
PRIVATE_IP = re.compile(r"(?<![\d.])(10\.\d{1,3}\.\d{1,3}\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3}|"
                        r"192\.168\.\d{1,3}\.\d{1,3})(?!\.?\d|/\d)")
ACCOUNT_ARN = re.compile(r"arn:aws[a-z-]*:[a-z0-9-]*:[a-z0-9-]*:(\d{12}):")
EXAMPLE_DOMAINS = re.compile(r"(?:^|\.)(?:example\.(?:com|org|net)|example|test|invalid|localhost|domain\.com|email\.com|"
                             r"company\.com|corp\.com)$", re.I)
EXAMPLE_ACCOUNTS = {"123456789012", "111122223333", "000000000000", "444455556666", "999999999999"}


def mask(value, prefix=""):
    """A shape of the value safe to show: its length, after a public format prefix such as `AKIA`."""
    value = value.strip()
    head = prefix if prefix and value.startswith(prefix) else "•••"
    return f"{head}…({len(value)}자)"


def mask_email(value):
    """`h***@•••.kr`: the domain can carry anything, so only a short alphabetic top level stays."""
    local, _, domain = value.partition("@")
    tld = domain.rsplit(".", 1)[-1]
    return f"{local[:1]}***@•••." + (tld if re.fullmatch(r"[A-Za-z]{2,6}", tld) else "•••")


# A file name shown in a finding must not carry the value it points at.
SAFE_NAME = re.compile(r"[A-Za-z0-9._/ -]{1,80}")


def place(name):
    """The file a finding names, or only its extension when the name could hold sensitive text."""
    suffix = Path(name).suffix.lower()
    runs = re.findall(r"[A-Za-z0-9]+", name)
    keylike = any(len(r) >= 16 or (len(r) >= 10 and re.search(r"\d", r) and re.search(r"[A-Za-z]", r)) for r in runs)
    risky = (not SAFE_NAME.fullmatch(name) or keylike or re.search(r"\d{6,}", name)
             or any(p.search(name) for _, _, p in RAW_SECRETS) or EMAIL.search(name) or PHONE.search(name))
    if not risky:
        return name
    return "이름을 가린 파일" + (f"({suffix})" if re.fullmatch(r"\.[a-z0-9]{1,5}", suffix) else "")


def mask_phone(value):
    digits = re.sub(r"\D", "", value)
    return f"{digits[:3]}-****-**{digits[-2:]}"


def _chars(parts):
    return len(" ".join(" ".join(parts).split()))


class Slide:
    __slots__ = ("text", "title", "bullets", "images", "media", "notes", "file", "prose", "code", "panels",
                 "hidden")

    def __init__(self, file, hidden=False):
        self.file = file
        self.hidden = hidden  # skipped by the viewer, though its content is in the page
        self.text = []
        self.title = ""
        self.bullets = 0
        self.images = []
        self.media = 0
        self.notes = []
        # Shown at once: prose and code outside tab panels. Each tab panel is shown alone.
        self.prose = []
        self.code = []
        self.panels = []  # [prose, code, bullets] each

    @property
    def plain(self):
        return " ".join(" ".join(self.text).split())

    @property
    def prose_text(self):
        """Text outside code: a TODO in a code sample is the sample, not an unfinished slide."""
        parts = self.prose + [t for p in self.panels for t in p[0]]
        return " ".join(" ".join(parts).split())

    @property
    def items(self):
        """List items on screen at once: those outside tab panels and the largest panel's."""
        return self.bullets + max((p[2] for p in self.panels), default=0)

    @property
    def density(self):
        """Characters on screen at once, estimated: code counts half, only the largest tab panel."""
        def weigh(prose, code):
            return _chars(prose) + _chars(code) / 2
        panel = max((weigh(p, c) for p, c, _ in self.panels), default=0)
        return round(weigh(self.prose, self.code) + panel)


class Page(HTMLParser):
    """Slides (outermost elements with the class token `slide`) and the page's readable text."""

    def __init__(self, file):
        super().__init__(convert_charrefs=True)
        self.file = file
        self.stack = []  # (tag, flags)
        self.slides = []
        self.current = None
        self.slide_depth = None
        # All visible and note text, for the sensitive-data scan. Block edges add a line break;
        # inline tags add nothing, so `AKIA…<b>…</b>` stays one value. Joined with "".
        self.readable = []
        self.images = []  # (src, alt or None) outside slides
        self.visible = 0  # characters a viewer could see without scripts: text outside hidden and notes
        self.visible_media = 0
        self.scripts = []  # `<script src>` values
        self.inline_script = False
        self.styles = []  # `<link rel="stylesheet" href>` values
        self.heading_depth = None
        self.heading_text = []
        self.panel = None
        self.panel_depth = None
        self.panel_container = False  # the open panel is a `.tab-content` that may hold `.tab-pane`s
        self.outer_panels = []

    def _hidden(self):
        return any(flags.get("hidden") for _, flags in self.stack)

    def _in_notes(self):
        return any(flags.get("notes") for _, flags in self.stack)

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        classes = (attrs.get("class") or "").split()
        flags = {}
        opens_slide = self.current is None and "slide" in classes and tag not in VOID and not self._hidden()
        # `hidden` content (Remarp's `.rp-detail-store` detail bodies, for one) is not on the slide.
        # A slide's own `hidden` is the deck showing one slide at a time, so it does not count.
        if tag in HIDDEN or (not opens_slide and ("hidden" in attrs or "rp-detail-store" in classes)):
            flags["hidden"] = True
        if tag == "aside" and "notes" in classes:
            flags["notes"] = True
        if tag not in INLINE:
            self.readable.append("\n")
        for key in ("alt", "title", "aria-label"):
            if attrs.get(key):
                self.readable.append(f"\n{attrs[key]}\n")
        if tag == "meta" and (attrs.get("name") or "").lower() in ("description", "author", "rp:description", "rp:footer"):
            self.readable.append(f"\n{attrs.get('content') or ''}\n")
        # Scripts and stylesheets load whether or not their element is hidden.
        if tag == "script" and attrs.get("src") is not None:
            self.scripts.append(attrs.get("src") or "")
        if tag == "link" and "stylesheet" in (attrs.get("rel") or "").lower().split() and attrs.get("href"):
            self.styles.append(attrs["href"])
        if opens_slide:
            self.current = Slide(self.file, attrs.get("data-hidden") == "true")
            self.slides.append(self.current)
            self.slide_depth = len(self.stack)
        target = self.current
        is_panel = bool(PANEL_CLASSES & set(classes)) or attrs.get("role") == "tabpanel"
        # Remarp's `.tab-content` is one pane; Bootstrap's wraps the `.tab-pane`s, which then open their own.
        inner = is_panel and self.panel_container and ("tab-pane" in classes or attrs.get("role") == "tabpanel")
        if target is not None and is_panel and (self.panel is None or inner):
            if self.panel is not None:
                self.outer_panels.append((self.panel, self.panel_depth))
            self.panel = [[], [], 0]
            target.panels.append(self.panel)
            self.panel_depth = len(self.stack)
            self.panel_container = "tab-content" in classes and not inner
        # An element's own `hidden` (`<img hidden>`) hides it too, void elements included.
        if not self._hidden() and not flags.get("hidden"):
            style = attrs.get("style") or ""
            if tag in MEDIA or "url(" in style:
                self.visible_media += 1
                if target is not None:
                    target.media += 1
            images = target.images if target is not None else self.images
            if tag == "img":
                srcset = (attrs.get("srcset") or "").strip().split(" ")[0].rstrip(",")
                # An `<img>` with no source at all shows as broken, as does an empty `src`.
                images.append((attrs.get("src") or attrs.get("data-src") or srcset or "", attrs.get("alt")))
            # Inline backgrounds are images too; they need no `alt`.
            for ref in CSS_URL.findall(style):
                images.append((ref, ""))
            if tag == "li" and target is not None:
                if self.panel is not None:
                    self.panel[2] += 1
                else:
                    target.bullets += 1
            if tag in HEADINGS and target is not None and not target.title and self.heading_depth is None:
                self.heading_depth = len(self.stack)
                self.heading_text = []
        if tag not in VOID:
            self.stack.append((tag, flags))

    def handle_startendtag(self, tag, attrs):
        self.handle_starttag(tag, attrs)
        if tag not in VOID:
            # A self-closed element (`<section class="slide"/>`) ends here, slide and heading included.
            self.handle_endtag(tag)

    def handle_endtag(self, tag):
        if tag in VOID:
            return
        if tag not in INLINE:
            self.readable.append("\n")
        for depth in range(len(self.stack) - 1, -1, -1):
            if self.stack[depth][0] == tag:
                del self.stack[depth:]
                break
        else:
            return
        if self.heading_depth is not None and len(self.stack) <= self.heading_depth:
            if self.current is not None:
                self.current.title = " ".join(" ".join(self.heading_text).split())
            self.heading_depth = None
        if self.panel_depth is not None and len(self.stack) <= self.panel_depth:
            self.panel, self.panel_depth = self.outer_panels.pop() if self.outer_panels else (None, None)
            self.panel_container = self.panel is not None  # only a `.tab-content` ever holds an inner pane
        if self.slide_depth is not None and len(self.stack) <= self.slide_depth:
            self.current = None
            self.slide_depth = None
            # Malformed HTML can close a slide with panels still open; none outlives its slide.
            self.panel, self.panel_depth, self.panel_container, self.outer_panels = None, None, False, []

    def handle_data(self, data):
        tag = self.stack[-1][0] if self.stack else ""
        if tag in ("script", "style"):
            if tag == "script" and data.strip():
                self.inline_script = True
            return
        if not data.strip():
            self.readable.append(" ")
            return
        in_notes = self._in_notes()
        hidden = self._hidden()
        self.readable.append(data)
        # Notes count even under a hidden ancestor: they ship with the page either way.
        if in_notes:
            if self.current is not None:
                self.current.notes.append(data)
            return
        if hidden:
            return
        self.visible += len(data.strip())
        if self.current is not None:
            self.current.text.append(data)
            code = any(tag in CODE for tag, _ in self.stack)
            prose, codes = self.panel[:2] if self.panel is not None else (self.current.prose, self.current.code)
            (codes if code else prose).append(data)
            if self.heading_depth is not None:
                self.heading_text.append(data)


class Findings:
    def __init__(self):
        self.items = []

    def add(self, rule, category, severity, message, slides=None, share=None, count=None):
        self.items.append({"rule": rule, "category": category, "severity": severity, "message": message,
                           "slides": slides or [], "share": share, "count": count})


def list_files(folder):
    files = {}
    for path in sorted(folder.rglob("*")):
        if path.is_file() and not path.is_symlink():
            files[path.relative_to(folder).as_posix()] = path
    return files


def html_order(files):
    pages = [name for name in files if Path(name).suffix.lower() in (".html", ".htm")
             and not name.startswith(FRAMEWORK_DIRS)]
    return sorted(pages, key=lambda n: (n != "index.html", n.count("/"), n))


def read_text(path, budget):
    size = path.stat().st_size
    if size > SCAN_FILE_LIMIT or size > budget[0]:
        return None
    budget[0] -= size
    return path.read_bytes().decode("utf-8", errors="replace")


def resolve(base, ref):
    """The bundle path an `src` names; "remote" or "root" for remote and site-root references; None for data and anchors."""
    ref = html_mod.unescape(ref).strip()
    if not ref or ref.startswith(("data:", "blob:", "#", "javascript:")):
        return None
    if re.match(r"^[a-z][a-z0-9+.-]*:|^//", ref, re.I):
        return "remote"
    if ref.startswith("/"):
        return "root"  # names the site root, not the deck: the deck is served under its own path
    ref = re.split(r"[?#]", ref, maxsplit=1)[0]
    from urllib.parse import unquote
    ref = unquote(ref)
    parts = list(Path(base).parent.parts)
    for piece in ref.split("/"):
        if piece in ("", "."):
            continue
        if piece == "..":
            if parts:
                parts.pop()
            continue
        parts.append(piece)
    return "/".join(parts)


DECODE_LIMIT = 16 << 20


def image_ok(path):
    """Whether an image file is one a browser can show: a known header, and for PNG (the format a
    screenshot or export writes) its compressed pixels decompress to the size the header states.
    An unknown format or an image too large to decode here is given the benefit of the doubt."""
    try:
        size = path.stat().st_size
        if size == 0:
            return False
        suffix = path.suffix.lower()
        with path.open("rb") as handle:
            head = handle.read(64)
            if suffix == ".svg":
                return b"<svg" in head + handle.read(4096)
            if suffix == ".png":
                if not head.startswith(b"\x89PNG\r\n\x1a\n") or head[12:16] != b"IHDR" or size > DECODE_LIMIT:
                    return head.startswith(b"\x89PNG\r\n\x1a\n") and head[12:16] == b"IHDR"
                return png_decodes(head + handle.read())
            if suffix in (".jpg", ".jpeg"):
                if not head.startswith(b"\xff\xd8\xff"):
                    return False
                body = head + handle.read(min(size, DECODE_LIMIT))
                # A frame header (SOF0-SOF15 but DHT, JPG and DAC) and an end marker near the end.
                frame = re.search(rb"\xff[\xc0-\xc3\xc5-\xc7\xc9-\xcb\xcd-\xcf]", body[2:])
                return frame is not None and (size > DECODE_LIMIT or b"\xff\xd9" in body[-4096:])
            if suffix == ".gif":
                return head[:6] in (b"GIF87a", b"GIF89a") and size > 13
            if suffix == ".webp":
                return head[:4] == b"RIFF" and head[8:12] == b"WEBP" and struct.unpack("<I", head[4:8])[0] + 8 <= size + 1
            if suffix == ".avif":
                return head[4:8] == b"ftyp" and (b"avif" in head[8:32] or b"avis" in head[8:32])
            if suffix == ".bmp":
                return head[:2] == b"BM" and size > 26
            if suffix in (".tif", ".tiff"):
                return head[:4] in (b"II*\x00", b"MM\x00*")
    except OSError:
        return False
    return True


INFLATE_LIMIT = 64 << 20


def png_decodes(data):
    """The IDAT stream inflates to exactly the bytes the IHDR's size, depth and color type need.
    Never inflates more than that plus one byte; an image whose pixels need more than
    INFLATE_LIMIT is not decoded here (its header was checked)."""
    try:
        width, height, depth, color, _, _, interlace = struct.unpack(">IIBBBBB", data[16:29])
        channels = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}.get(color)
        if not width or not height or channels is None or depth not in (1, 2, 4, 8, 16):
            return False
        row = (width * channels * depth + 7) // 8
        expected = height * (row + 1)
        if interlace or expected > INFLATE_LIMIT:
            expected = None  # Adam7 rows are laid out differently; a huge image is not inflated
        stream, offset = [], 8
        while offset + 8 <= len(data):
            length, kind = struct.unpack(">I4s", data[offset:offset + 8])
            if kind == b"IDAT":
                stream.append(data[offset + 8:offset + 8 + length])
            if kind == b"IEND":
                break
            offset += 12 + length
        if not stream:
            return False
        inflater = zlib.decompressobj()
        pixels = inflater.decompress(b"".join(stream), (expected or 1 << 16) + 1)
    except (struct.error, zlib.error, ValueError):
        return False
    if expected is None:
        return len(pixels) > 0
    return len(pixels) == expected


def slide_numbers(indices, limit=8):
    return [i + 1 for i in indices][:limit]


def share_rule(findings, rule, category, indices, total, message):
    if not indices or not total:
        return
    share = len(indices) / total
    findings.add(rule, category, "warning", message.format(n=len(indices)), slide_numbers(indices), share, len(indices))


def looks_like_secret(value):
    """A password value, not prose or a reference: no Hangul, no `${…}`, `{{…}}`, `$NAME` or URL,
    not a length rule such as `12-16`, and a digit, a symbol or mixed case."""
    if re.search(r"[\uac00-\ud7a3\u3131-\u318e]", value) or re.match(r"\$|%\(|\{\{|[/~.]", value) or "://" in value:
        return False
    if re.fullmatch(r"\d{1,3}(?:\s*[-~–]\s*\d{1,3})?\+?", value):
        return False
    return bool(re.search(r"\d|[^\w]", value) or (re.search(r"[a-z]", value) and re.search(r"[A-Z]", value)))


def scan_sensitive(findings, text, raw_files, public_notes=(), deadline=None, late=None):
    """Secrets in every text file, the page text and the published notes; personal data and
    passwords in the page text (published notes included). Values are masked, and the raw values
    are returned so the caller can make sure no finding repeats them. Past `deadline` (a
    `time.monotonic()` value) no further file is read; their names are added to `late`."""
    seen = {}

    def note(rule, label, severity, shown, where, value, only_new=False):
        # Distinct values stay distinct even when their masked shapes match; the value stays here.
        key = (rule, value)
        if key in seen:
            if only_new:
                return
            item, places = seen[key]
            item["count"] += 1
            if where not in places:
                places.append(where)
                more = f" 외 {len(places) - 3}곳" if len(places) > 3 else ""
                item["message"] = f"{label} 의심 · {shown} ({', '.join(places[:3])}{more})"
            return
        item = {"rule": rule, "category": "sensitive", "severity": severity,
                "message": f"{label} 의심 · {shown} ({where})", "slides": [], "share": None, "count": 1}
        seen[key] = (item, [where])
        findings.items.append(item)

    notes_text = "\n".join(public_notes)
    # The page text last: a value split by inline tags is found there, and one already found in a
    # file is not counted again.
    sources = [(place(name), raw, False) for name, raw in raw_files] + [("노트", notes_text, False), ("본문", text, True)]
    searched = []
    for number, (where, body, only_new) in enumerate(sources):
        # The notes and page text are always searched; a file past the deadline is left unsearched.
        if number < len(raw_files) and deadline is not None and time.monotonic() > deadline:
            if late is not None:
                late.append(raw_files[number][0])
            continue
        searched.append((where, body, only_new))
        for rule, label, pattern in RAW_SECRETS:
            if not any(hint in body for hint in SECRET_HINTS[rule]):
                continue
            for match in pattern.finditer(body):
                value = match.group(match.lastindex or 0)
                if PLACEHOLDER_VALUE.search(value) or "EXAMPLE" in value:
                    continue
                note(rule, label, "critical", mask(value, value[:4] if rule == "aws_access_key" else ""), where, value,
                     only_new)
    text = text + "\n" + notes_text
    for match in PASSWORD_RULE.finditer(text):
        value = match.group(1)
        if PLACEHOLDER_VALUE.search(value) or re.fullmatch(r"[*•●·xX]+", value) or not looks_like_secret(value):
            continue
        note("password", "비밀번호", "critical", mask(value), "본문", value)
    for match in RRN.finditer(text):
        note("rrn", "주민등록번호", "warning", "******-*******", "본문", match.group(0))
    for match in PHONE.finditer(text):
        digits = re.sub(r"\D", "", match.group(0))
        if re.search(r"0000|1234|5678$|(\d)\1{6,}", digits):
            continue
        note("phone", "전화번호", "warning", mask_phone(match.group(0)), "본문", digits)
    for match in EMAIL.finditer(text):
        if EXAMPLE_DOMAINS.search(match.group(1)):
            continue
        note("email", "이메일 주소", "warning", mask_email(match.group(0)), "본문", match.group(0).lower())
    for match in PRIVATE_IP.finditer(text):
        note("private_ip", "내부 IP 주소", "warning", match.group(1).split(".", 1)[0] + ".*.*.*", "본문", match.group(1))
    for where, body, only_new in searched:
        if "arn:aws" not in body:
            continue
        for match in ACCOUNT_ARN.finditer(body):
            if match.group(1) not in EXAMPLE_ACCOUNTS:
                note("account_id", "AWS 계정 ID", "warning", match.group(1)[:4] + "********", where, match.group(1),
                     only_new)
    return {value for _, value in seen}


def scrub(result, values):
    """Last line of defence: no finding or cap may repeat a matched value or eight characters of
    it, whatever route (a file name, a domain, a title) carried it there."""
    pieces = set()
    for value in values:
        value = str(value).lower()
        if len(value) <= 8:
            pieces.add(value)
        else:
            pieces.update(value[i:i + 8] for i in range(len(value) - 7))
    if not pieces:
        return result

    def leaks(text):
        text = str(text).lower()
        return any(piece in text for piece in pieces)
    for item in result["findings"]:
        if leaks(item["message"]):
            item["message"] = f"{NAMES[item['category']]} 항목 · 세부 내용은 민감 정보 보호를 위해 가렸습니다"
    result["caps"] = [c if not leaks(c) else "세부 내용은 민감 정보 보호를 위해 가렸습니다" for c in result["caps"]]
    return result


class CheckError(ValueError):
    """A message written for the user, safe to show as it is."""


def run_request(request):
    """`check` for the command line: any other error becomes a message that names only its type,
    so no file content, path or matched value can reach the confirmation through an error."""
    try:
        return check(request)
    except CheckError:
        raise
    except Exception as exc:  # noqa: BLE001 - reported without its text
        raise CheckError(f"점검 도중 오류가 발생했습니다 ({type(exc).__name__}).") from None


def check(request):
    raw = request.get("folder") if isinstance(request, dict) else None
    # Test the string itself: `Path("")` is the current folder, which must never be scanned.
    if not isinstance(raw, str) or not raw.strip() or not Path(raw).is_dir():
        raise CheckError("게시할 폴더를 찾을 수 없습니다.")
    folder = Path(raw)
    app_slides = request.get("slides")
    # An empty list says as little about the notes as no list at all.
    app_slides = app_slides if isinstance(app_slides, list) and app_slides else None
    public_notes = request.get("public_notes")
    public_notes = [str(n) for n in public_notes] if isinstance(public_notes, list) else []
    render = request.get("render")
    render = render if isinstance(render, dict) else None
    deadline = time.monotonic() + SCAN_SECONDS
    files = list_files(folder)
    findings = Findings()
    measured = set(WEIGHTS)
    budget = [SCAN_TOTAL_LIMIT]
    skipped = []

    slides, readable, loose_images = [], [], []
    raw_files = []
    parsed = {}  # page name -> Page
    for name in html_order(files):
        text = read_text(files[name], budget)
        if text is None:
            skipped.append(name)
            continue
        page = Page(name)
        try:
            page.feed(text)
            page.close()
        except Exception:  # noqa: BLE001 - a page the parser cannot read is reported, not fatal
            skipped.append(name)
            continue
        parsed[name] = page
        slides.extend(page.slides)
        # Every readable text of the page, notes and text outside slides included, once.
        readable.extend(page.readable)
        readable.append("\n")
        loose_images.extend((name, src, alt) for src, alt in page.images)
        raw_files.append((name, text))
    pages = {name for name, _ in raw_files} | set(skipped)
    for name, path in files.items():
        if name in pages or Path(name).suffix.lower() not in TEXT_SUFFIXES:
            continue
        text = read_text(path, budget)
        if text is None:
            skipped.append(name)
            continue
        raw_files.append((name, text))
        # A stylesheet's own images break like an `<img>` does; the framework's are its own.
        if name.endswith(".css") and not name.startswith(FRAMEWORK_DIRS):
            loose_images.extend((name, ref, "") for ref in CSS_URL.findall(text)
                                if Path(ref.split("?")[0]).suffix.lower() in IMAGE_SUFFIXES | {".svg"})

    # --- rendering: what a viewer gets before anything else is judged ---
    entry = parsed.get("index.html")
    blank = False
    # The start page was not read (too large, or unparsable): what it shows is unknown, so the
    # editor's slides do not stand in for it and nothing that depends on the page earns points.
    unread_entry = "index.html" in files and entry is None
    if "index.html" not in files:
        blank = True
        findings.add("blank_page", "structure", "critical", "시작 페이지(index.html)가 없어 화면이 열리지 않습니다.")
    elif unread_entry:
        blank = True
        for key in ("structure", "density", "assets", "polish"):
            measured.discard(key)
        findings.add("entry_unscanned", "structure", "warning",
                     "시작 페이지(index.html)를 크기 제한으로 읽지 못해 구성·텍스트 분량·이미지·마무리 점수를 줄 수 없습니다.")
    elif entry is not None and not entry.visible and not entry.visible_media:
        scripted = entry.inline_script or bool(entry.scripts)
        if not scripted:
            blank = True
            findings.add("blank_page", "structure", "critical",
                         "시작 페이지에 보이는 내용이 없어 화면이 비어 보입니다 (글자·이미지·스크립트 없음).")
        else:
            # Only a script draws this page: what it draws cannot be seen without running it.
            blank = True
            findings.add("script_only", "structure", "warning",
                         "시작 페이지에 정적 내용이 없고 스크립트로만 그려져 화면 내용을 확인하지 못했습니다 (구성·텍스트 분량 점수 없음).")
    missing_scripts, missing_styles, rooted_files = set(), set(), set()
    empty_scripts, empty_styles = set(), set()
    for name, page in parsed.items():
        for refs, missing, empty in ((page.scripts, missing_scripts, empty_scripts),
                                     (page.styles, missing_styles, empty_styles)):
            for ref in refs:
                target = resolve(name, ref)
                if target in ("remote", None):
                    continue
                if target == "root":
                    rooted_files.add(ref)  # depends on where the platform serves the deck
                elif target not in files:
                    missing.add(target)
                elif is_empty(files[target]):
                    empty.add(target)  # present but empty: the page loads nothing from it
    if missing_scripts:
        findings.add("missing_script", "assets", "critical",
                     f"번들에 없는 스크립트 {len(missing_scripts)}개 (슬라이드가 표시되지 않거나 동작하지 않음)",
                     count=len(missing_scripts))
    if missing_styles:
        findings.add("missing_style", "assets", "critical",
                     f"번들에 없는 스타일시트 {len(missing_styles)}개 (화면 배치가 깨짐)", count=len(missing_styles))
    if empty_scripts:
        findings.add("empty_script", "assets", "critical",
                     f"내용이 비어 있는 스크립트 파일 {len(empty_scripts)}개 (슬라이드가 표시되지 않거나 동작하지 않음)",
                     count=len(empty_scripts))
    if empty_styles:
        findings.add("empty_style", "assets", "warning",
                     f"내용이 비어 있는 스타일시트 파일 {len(empty_styles)}개 (화면 배치가 깨질 수 있음)",
                     count=len(empty_styles))
    if rooted_files:
        findings.add("root_resource", "assets", "warning",
                     f"사이트 루트 기준 경로(/…)로 불러오는 스크립트·스타일시트 {len(rooted_files)}개 (게시 주소 아래에서 깨질 수 있음)",
                     count=len(rooted_files))

    # Without slide elements in the bundle, fall back to the app's own slide texts: never for a
    # page that shows nothing, since the editor's text is not what the viewer gets.
    from_app = False
    app_texts = [str(s.get("text") or "") for s in app_slides or []]
    if not slides and app_slides and any(t.strip() for t in app_texts):
        # Their text is scanned either way: a script can put it on screen.
        readable.extend(["\n", "\n".join(app_texts), "\n"])
    # A page without scripts shows only its own text: when that is a small part of the editor's
    # (a lone "Loading…"), the editor's slides are not what the viewer gets.
    static_entry = entry is not None and not entry.inline_script and not entry.scripts
    stand_in = sum(len(t.strip()) for t in app_texts)
    if not slides and not blank and static_entry and stand_in and entry.visible < stand_in * 0.2:
        blank = True
        measured.discard("structure")
        measured.discard("density")
        findings.add("app_mismatch", "structure", "warning",
                     "시작 페이지의 내용이 앱의 슬라이드보다 훨씬 적어 구성·텍스트 분량 점수를 줄 수 없습니다.")
    if not slides and not blank and app_slides and any(t.strip() for t in app_texts):
        from_app = True
        for row in app_slides:
            slide = Slide("index.html")
            slide.text = [str(row.get("text") or "")]
            slide.prose = list(slide.text)
            slide.title = str(row.get("title") or "")
            slides.append(slide)
    total = len(slides)
    aligned = app_slides is not None and len(app_slides) == total
    rendered = judge_render(findings, render, len(app_slides or []))

    # --- structure ---
    if total == 0 or (blank and not slides):
        measured.discard("structure")
        measured.discard("density")
        if not blank:
            findings.add("no_slides", "structure", "info",
                         "슬라이드 구조를 읽지 못해 구성·텍스트 분량 검사를 건너뛰었습니다 (해당 점수 없음).")
        if any(f["severity"] == "critical" for f in findings.items if f["category"] == "structure"):
            measured.add("structure")  # a blank page is measured: it failed
    else:
        empty = [i for i, s in enumerate(slides) if not s.plain and not s.media]
        if len(empty) * 2 >= total:
            findings.add("blank_deck", "structure", "critical",
                         f"슬라이드 {total}장 중 {len(empty)}장이 비어 있어 화면이 거의 비어 보입니다.",
                         slide_numbers(empty), None, len(empty))
        else:
            share_rule(findings, "empty_slide", "structure", empty, total, "빈 슬라이드 {n}장 (텍스트와 이미지가 없음)")

        def titled(i, s):
            if s.title:
                return True
            if aligned:
                own = str((app_slides[i] if aligned and app_slides else {}).get("title") or s.title or "").strip()
                return bool(own) and not GENERIC_TITLE.match(own)
            return False
        if not from_app:  # the app's own slide list has no title markup to judge
            untitled = [i for i, s in enumerate(slides) if i not in empty and not titled(i, s)]
            share_rule(findings, "no_title", "structure", untitled, total, "제목(h1~h3)이 없는 슬라이드 {n}장")
        if total < THIN_DECK:
            findings.add("thin_deck", "structure", "warning", f"슬라이드가 {total}장뿐입니다. 게시할 내용이 충분한지 확인하세요.")
        content = sum(len(s.plain) for s in slides) / total
        if total >= 2 and content < 40 and not any(s.media for s in slides):
            findings.add("sparse_deck", "structure", "warning",
                         f"슬라이드당 평균 글자 수가 {content:.0f}자로 매우 적고 이미지도 없습니다.")

        # --- density (estimates: no rendering) ---
        wall = [i for i, s in enumerate(slides) if s.density > WALL_CHARS]
        dense = [i for i, s in enumerate(slides) if DENSE_CHARS < s.density <= WALL_CHARS]
        bullets = [i for i, s in enumerate(slides) if s.items > MAX_BULLETS]
        long_title = [i for i, s in enumerate(slides) if len(s.title) > LONG_TITLE]
        share_rule(findings, "wall_of_text", "density", wall, total,
                   f"글자가 {WALL_CHARS}자를 넘는 슬라이드 {{n}}장 (넘침 추정)")
        share_rule(findings, "dense_text", "density", dense, total,
                   f"글자가 {DENSE_CHARS}자를 넘는 슬라이드 {{n}}장 (넘침 추정)")
        share_rule(findings, "many_bullets", "density", bullets, total, f"항목이 {MAX_BULLETS}개를 넘는 슬라이드 {{n}}장")
        share_rule(findings, "long_title", "polish", long_title, total, f"제목이 {LONG_TITLE}자를 넘는 슬라이드 {{n}}장")

    # --- notes ---
    if app_slides is None and not any(s.notes for s in slides):
        measured.discard("notes")
        findings.add("notes_unknown", "notes", "info", "발표자 노트를 확인하지 못해 노트 검사를 건너뛰었습니다.")
    else:
        if app_slides:
            notes = [str(s.get("notes") or "").strip() for s in app_slides]
            if aligned:
                notes = [n or " ".join(" ".join(s.notes).split()) for n, s in zip(notes, slides)]
        else:
            notes = [" ".join(" ".join(s.notes).split()) for s in slides]
        count = len(notes)
        missing = [i for i, n in enumerate(notes) if not n]
        short = [i for i, n in enumerate(notes) if n and len(n) < SHORT_NOTE]
        # The app's own numbering differs from the bundle's when the counts differ: name no slides.
        unnumbered = app_slides is not None and not aligned and not from_app
        share_rule(findings, "missing_notes", "notes", missing, count, "발표자 노트가 없는 슬라이드 {n}장")
        share_rule(findings, "short_notes", "notes", short, count, f"발표자 노트가 {SHORT_NOTE}자보다 짧은 슬라이드 {{n}}장")
        if unnumbered:
            for item in findings.items:
                if item["rule"] in ("missing_notes", "short_notes"):
                    item["slides"] = []

    # --- assets ---
    image_rows = [(s.file, src, alt, i) for i, s in enumerate(slides) for src, alt in s.images] + \
                 [(name, src, alt, None) for name, src, alt in loose_images]
    broken, remote, rooted, no_alt = set(), set(), set(), set()
    decodes = {}
    for file, src, alt, index in image_rows:
        target = resolve(file, src)
        where = index if index is not None else -1
        if not src.strip():
            broken.add(where)  # no source at all: the browser shows a broken image
        elif target == "remote":
            remote.add(where)
        elif target == "root":
            rooted.add(where)
        elif target is not None and target not in files:
            broken.add(where)
        elif target is not None:
            if target not in decodes:  # one decode per file, however many slides show it
                decodes[target] = image_ok(files[target])
            if not decodes[target]:
                broken.add(where)  # present but empty, not an image, or pixels that do not decode
        if alt is None:
            no_alt.add(where)
    # Places (slides, or -1 outside every slide) with a broken image, from the files and from the
    # browser, each counted once. The browser numbers the runtime's slides: when its count is not
    # this check's, the two cannot be matched and the larger of the two counts stands.
    places = set(broken)
    count = len(places)
    if rendered is not None:
        shown = rendered["places"]
        if shown is not None and rendered["total"] == total:
            places |= shown
            count = len(places)
        else:
            count = max(count, len(shown) if shown is not None else rendered["count"])
    if count:
        message = ("번들에 없거나 주소가 비었거나 손상된 이미지가 있는 곳" if count == len(broken)
                   else "번들에 없거나 손상됐거나 브라우저에서 표시되지 않은 이미지가 있는 곳")
        findings.add("broken_image", "assets", "warning", f"{message} {count}곳",
                     slide_numbers(sorted(i for i in places if i >= 0)), count / max(total, 1), count)
    if remote:
        findings.add("remote_image", "assets", "warning",
                     f"외부 주소 이미지를 쓰는 슬라이드 {len(remote)}곳 (네트워크·차단 시 깨짐)",
                     slide_numbers(sorted(i for i in remote if i >= 0)), None, len(remote))
    if rooted:
        findings.add("root_image", "assets", "warning",
                     f"사이트 루트 기준 경로(/…)로 쓴 이미지가 있는 슬라이드 {len(rooted)}곳 (게시 주소 아래에서 깨질 수 있음)",
                     slide_numbers(sorted(i for i in rooted if i >= 0)), None, len(rooted))
    if no_alt and image_rows:
        findings.add("missing_alt", "assets", "warning",
                     f"대체 텍스트(alt)가 없는 이미지가 있는 슬라이드 {len(no_alt)}곳",
                     slide_numbers(sorted(i for i in no_alt if i >= 0)), len(no_alt) / max(total, 1), len(no_alt))
    large = [n for n, p in files.items() if Path(n).suffix.lower() in IMAGE_SUFFIXES and p.stat().st_size > LARGE_IMAGE]
    if large:
        findings.add("large_image", "assets", "warning", f"5 MB를 넘는 이미지 {len(large)}개 (느린 로딩)", count=len(large))
    bundle = sum(p.stat().st_size for p in files.values())
    if bundle > LARGE_BUNDLE:
        findings.add("large_bundle", "assets", "warning", f"게시 용량이 {bundle / (1 << 20):.0f} MB입니다 (느린 로딩).")

    # --- sensitive ---
    late = []
    values = scan_sensitive(findings, "".join(readable), raw_files, public_notes, deadline, late)
    if late:
        measured.discard("sensitive")
        findings.add("scan_timeout", "sensitive", "warning",
                     f"검사 시간 제한({SCAN_SECONDS:.0f}초)으로 민감 정보를 확인하지 못한 파일 {len(late)}개 (민감 정보 점수 없음)",
                     count=len(late))
    if skipped:
        # A key in an unread file is still published: no points for a scan that did not happen.
        measured.discard("sensitive")
        findings.add("unscanned", "sensitive", "warning",
                     f"크기 제한으로 검사하지 못한 파일 {len(skipped)}개 (민감 정보 점수 없음)", count=len(skipped))

    # A hidden slide is skipped, not removed: say so without scoring it.
    concealed = [i for i, s in enumerate(slides) if s.hidden]
    if concealed:
        findings.add("hidden_slides", "sensitive", "info",
                     f"숨긴 슬라이드 {len(concealed)}장은 발표에서 건너뛰지만 내용은 게시한 HTML 소스에 그대로 남아, 자료를 열 수 있는 사람은 볼 수 있습니다",
                     slide_numbers(concealed), None, len(concealed))

    # --- polish ---
    marked = [i for i, s in enumerate(slides) if any(p.search(s.prose_text) or p.search(s.title) for p in PLACEHOLDERS)]
    share_rule(findings, "placeholder", "polish", marked, max(total, 1), "임시 문구(TODO, TBD, lorem ipsum 등)가 남은 슬라이드 {n}장")

    return scrub(score(findings, measured, total, from_app, rendered is not None), values)


def count_of(value):
    return value if is_count(value) else 0


def is_count(value):
    """A non-negative integer from JSON: `true` and `false` are not numbers here."""
    return isinstance(value, int) and not isinstance(value, bool) and value >= 0


def judge_render(findings, render, app_count):
    """The app's offscreen browser measurement: slides a viewer can see and uncaught script errors.
    Returns the images the browser could not show ({total, places, count}), or None when nothing
    was measured."""
    if not render or render.get("measured") is not True:
        reason = render.get("reason") if render else None
        findings.add("render_unmeasured", "structure", "warning", RENDER_UNMEASURED.get(reason, RENDER_DEFAULT))
        return None
    visible = count_of(render.get("visible"))
    # What should show: the runtime's own slide list, or the app's, whichever is longer.
    expected = max(count_of(render.get("total")), app_count, 1)
    visible = min(visible, expected)
    hidden = render.get("hidden")
    hidden = sorted({i for i in hidden if is_count(i) and i < expected}) if isinstance(hidden, list) else []
    if visible == 0:
        findings.add("render_blank", "structure", "critical",
                     "브라우저로 열어 보니 화면에 보이는 슬라이드가 없습니다.")
    elif visible < expected * RENDER_SHORTFALL:
        findings.add("render_missing", "structure", "critical",
                     f"브라우저로 열어 보니 슬라이드 {expected}장 중 {visible}장만 화면에 표시됩니다.",
                     slide_numbers(hidden), None, expected - visible)
    elif visible < expected:
        findings.add("render_partial", "structure", "warning",
                     f"브라우저 화면에 표시되지 않는 슬라이드 {expected - visible}장", slide_numbers(hidden),
                     (expected - visible) / expected, expected - visible)
    errors = count_of(render.get("errors"))
    if errors:
        findings.add("script_error", "structure", "warning",
                     f"페이지를 여는 동안 스크립트 오류 {errors}건이 발생했습니다 (일부 화면이 동작하지 않을 수 있음).",
                     count=errors)
    # Images the browser loaded and could not show: the slides they are on (-1 for outside every
    # slide), or only their number from a measurement without slide numbers.
    places = render.get("broken_slides")
    places = {i for i in places if is_count(i)} if isinstance(places, list) else None
    if places is not None and count_of(render.get("broken_outside")):
        places.add(-1)
    return {"total": count_of(render.get("total")), "places": places, "count": count_of(render.get("broken_images"))}


def is_empty(path):
    """A file with nothing in it but whitespace (or a byte-order mark)."""
    try:
        size = path.stat().st_size
        if size > 4096:
            return False
        return not path.read_bytes().lstrip(b"\xef\xbb\xbf").strip()
    except OSError:
        return False


def deduction(item):
    if item["severity"] != "warning":
        return 0.0
    weight = WEIGHTS[item["category"]]
    if item["share"] is None:
        return weight * DECK_WARNING
    return weight * min(1.0, BASE + SLOPE * item["share"])


def score(findings, measured, total, from_app, rendered=True):
    categories = []
    earned = possible = 0.0
    for key, name, weight in CATEGORIES:
        items = [f for f in findings.items if f["category"] == key]
        if key not in measured:
            categories.append({"id": key, "name": name, "max": weight, "score": None, "measured": False})
            continue
        if any(f["severity"] == "critical" for f in items):
            value = 0.0
        else:
            value = max(0.0, weight - sum(deduction(f) for f in items))
        for f in items:
            f["deduction"] = round(weight if f["severity"] == "critical" else deduction(f), 1)
        categories.append({"id": key, "name": name, "max": weight, "score": round(value, 1), "measured": True})
        earned += value
        possible += weight
    coverage = possible / 100
    # A category that was not checked earns nothing: the score is never scaled up to hide it.
    value = round(earned)
    partial = coverage < 1 or not rendered
    limits = []  # (ceiling, message): the card shows the first, so the tightest comes first
    if not rendered:
        limits.append((GOOD - 1, "브라우저로 화면을 확인하지 못해 양호 등급을 줄 수 없습니다."))
    if coverage < COVERAGE_FOR_GOOD:
        limits.append((GOOD - 1, "검사하지 못한 항목이 많아 양호 등급을 줄 수 없습니다."))
    weak = [c["name"] for c in categories if c["measured"] and c["score"] <= c["max"] * WEAK_CATEGORY]
    if weak:
        limits.append((GOOD - 1, f"배점의 {WEAK_CATEGORY:.0%} 이하인 항목이 있어 양호 등급을 줄 수 없습니다: {', '.join(weak)}"))
    defects = sorted({DEFECTS[f["rule"]] for f in findings.items if f["rule"] in DEFECTS})
    if defects:
        limits.append((GOOD - 1, f"다음 결함이 있어 양호 등급을 줄 수 없습니다: {', '.join(defects)}"))
    failed = []
    for c in categories:
        on_screen = [f for f in findings.items if f["category"] == c["id"] and f["rule"] in SCREEN_RULES]
        if c["measured"] and on_screen and c["max"] - sum(deduction(f) for f in on_screen) <= c["max"] * FAILED_CATEGORY:
            failed.append(c["name"])
    if failed:
        limits.append((REVIEW - 1, f"화면에서 보이는 문제가 커서 {REVIEW - 1}점 이하로 제한합니다: {', '.join(failed)}"))
    critical = sum(1 for f in findings.items if f["severity"] == "critical")
    if critical:
        limits.append((REVIEW - 1, f"위험 항목이 있어 {REVIEW - 1}점 이하로 제한합니다."))
    fatal = sorted({FATAL[f["rule"]] for f in findings.items if f["rule"] in FATAL})
    if fatal:
        limits.append((FATAL_CAP, f"화면이 비거나 깨져 보일 수 있어 {FATAL_CAP}점 이하로 제한합니다: {', '.join(fatal)}"))
    limits.sort(key=lambda limit: limit[0])
    caps = [message for _, message in limits]
    if limits:
        value = min(value, limits[0][0])
    warnings = sum(1 for f in findings.items if f["severity"] == "warning")
    if critical:
        grade, label = "risk", "위험"
    elif value >= GOOD:
        grade, label = "good", "양호"
    elif value >= REVIEW:
        grade, label = "review", "검토 권장"
    else:
        grade, label = "fix", "수정 권장"
    order = {"critical": 0, "warning": 1, "info": 2}
    items = sorted(findings.items, key=lambda f: (order[f["severity"]], -f.get("deduction", 0)))
    for f in items:
        f.pop("share", None)
        f.setdefault("deduction", 0.0)
    return {"version": VERSION, "score": value, "max": 100, "grade": grade, "label": label,
            "critical": critical, "warnings": warnings, "slides": total, "partial": partial,
            "coverage": round(coverage, 2), "slides_from_app": from_app, "rendered": rendered, "caps": caps,
            "categories": categories, "findings": items}


def main(argv):
    if argv:
        request = {"folder": argv[0]}
    else:
        request = json.load(sys.stdin)
    print(json.dumps(run_request(request), ensure_ascii=False))


if __name__ == "__main__":
    main(sys.argv[1:])
