"""Browser fixture for framework v4 decks served through rp_serve.DeckServer."""
from __future__ import annotations

import atexit
import os
import re
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True

ROOT = Path(__file__).resolve().parents[2]
RP = ROOT / "plugins/aws-content-plugin/skills/reactive-presentation"
FW_ROOT = RP / "framework"
FIXTURE = ROOT / "tests/fixtures/remarp-v1/basic"
sys.path.insert(0, str(RP / "scripts"))
from rp_serve import DeckServer  # noqa: E402

# Only true when deck-pen's initDeck ran: the canvas is created there and nowhere else.
PEN_ACTIVE_JS = "!!document.querySelector('#rp-pen-canvas')"

# Deck readiness for both formats (as measure_deck.py checks it): `typeof deck`, not window.deck.
WAIT_DECK_JS = ("() => typeof deck !== 'undefined' && deck && deck.slides.length > 0 "
                "&& !deck.transitioning")

# Page globals, installed before every document so they survive reloads. They go through
# the framework's own hidden-slide methods, addressed by data-rp-id.
HIDDEN_BY_ID_JS = """
window.HIDE_BY_ID = function (id) {
  const i = deck.slides.findIndex(s => s.dataset.rpId === id);
  if (i < 0) throw new Error('no slide ' + id);
  deck.setHidden(i, true);
};
window.IS_HIDDEN_BY_ID = function (id) {
  const i = deck.slides.findIndex(s => s.dataset.rpId === id);
  if (i < 0) throw new Error('no slide ' + id);
  return deck.isHidden(i);
};
"""


def _load_playwright():
    try:
        from playwright.sync_api import sync_playwright
        return sync_playwright
    except Exception:  # pragma: no cover
        return None


class V4Fixture(unittest.TestCase):
    """Serves a temp copy of the basic fixture with fw_root=RP/framework."""

    @classmethod
    def setUpClass(cls):
        sync_playwright = _load_playwright()
        if sync_playwright is None:
            raise unittest.SkipTest("playwright for Python is not installed")
        cls.tmp = tempfile.TemporaryDirectory(prefix="rp-v4-")
        cls.tmp_root = Path(cls.tmp.name)
        cls.deck_dir = cls.deck_copy_into(cls.tmp_root / "basic")
        cls.servers = {}
        cls.pw = sync_playwright().start()
        try:
            cls.browser = cls.pw.chromium.launch()
        except Exception as exc:  # pragma: no cover
            cls.pw.stop()
            cls.tmp.cleanup()
            raise unittest.SkipTest(f"chromium unavailable: {exc}")

    @classmethod
    def tearDownClass(cls):
        cls.browser.close()
        cls.pw.stop()
        for server in cls.servers.values():
            server.stop()
        cls.tmp.cleanup()

    @staticmethod
    def deck_copy_into(dest: Path) -> Path:
        shutil.copytree(FIXTURE, dest)
        return dest

    def deck_copy(self) -> Path:
        dest = Path(tempfile.mkdtemp(prefix="deck-", dir=self.tmp_root))
        shutil.rmtree(dest)
        return self.deck_copy_into(dest)

    def setUp(self):
        self.errors = []
        self.warnings = []
        self.presenter_errors = []
        self.ctx = self.browser.new_context(viewport={"width": 1600, "height": 900})
        self.addCleanup(self.ctx.close)
        # Hermetic: the theme's remote font imports never leave the machine.
        self.ctx.route(re.compile(r"^https?://(?!127\.0\.0\.1[:/])"), lambda route: route.abort())
        self.ctx.add_init_script(HIDDEN_BY_ID_JS)

    # --- serving and pages -------------------------------------------------
    def serve(self, deck_dir) -> str:
        key = str(Path(deck_dir).resolve())
        server = self.servers.get(key)
        if server is None:
            server = DeckServer(Path(deck_dir), fw_root=FW_ROOT).start()
            self.servers[key] = server
        return server.url

    def open(self, path="index.html", deck_dir=None):
        page = self.open_url(self.serve(deck_dir or self.deck_dir) + path)
        self.wait_deck(page)
        return page

    def open_url(self, url):
        """Any page (old-format deck, plain page): navigation and load only."""
        page = self.ctx.new_page()
        page.set_default_timeout(5000)
        page.on("pageerror", lambda exc: self.errors.append(str(exc)))
        page.on("console", lambda msg: self.warnings.append(msg.text) if msg.type == "warning" else None)
        page.goto(url, wait_until="networkidle")
        return page

    @staticmethod
    def wait_deck(page):
        """Wait for a deck of either format: old decks bind a top-level `const deck`, not window.deck."""
        page.wait_for_function(WAIT_DECK_JS)
        page.wait_for_timeout(200)

    # --- helpers -------------------------------------------------------------
    @staticmethod
    def active(page) -> int:
        return page.evaluate("() => deck.currentSlide")

    @staticmethod
    def press(page, key):
        page.keyboard.press(key)
        page.wait_for_function("() => !deck.transitioning")

    def open_search(self, page, query=None):
        page.keyboard.press("Meta+K")
        page.wait_for_timeout(100)
        if query is not None:
            page.keyboard.type(query)
            page.wait_for_timeout(150)

    def open_presenter(self, page):
        with page.expect_popup() as info:
            page.keyboard.press("n")
        win = info.value
        win.on("pageerror", lambda exc: self.presenter_errors.append(str(exc)))
        win.set_default_timeout(5000)
        win.wait_for_selector("#p-current .slide", state="attached")
        return win


def with_modules(mods: str) -> Path:
    """A temp copy of the basic fixture whose <html data-rp-modules> is `mods`."""
    dest = Path(tempfile.mkdtemp(prefix="rp-v4-mods-"))
    atexit.register(shutil.rmtree, dest, ignore_errors=True)
    shutil.rmtree(dest)
    shutil.copytree(FIXTURE, dest)
    index = dest / "index.html"
    with open(index, encoding="utf-8", newline="") as f:
        text = f.read()
    text, n = re.subn(r'data-rp-modules="[^"]*"', f'data-rp-modules="{mods}"', text, count=1)
    if n != 1:
        raise AssertionError("fixture has no data-rp-modules attribute")
    with open(index, "w", encoding="utf-8", newline="") as f:
        f.write(text)
    return dest


# --- deck file rewriting -----------------------------------------------------
_TAG = re.compile(r"<!--.*?-->|<(/?)([A-Za-z][A-Za-z0-9-]*)\b[^>]*?(/?)>", re.S)
_CLASS = re.compile(r"""\bclass\s*=\s*(?:"([^"]*)"|'([^']*)')""")
_VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"}


def _has_class(open_tag: str, name: str) -> bool:
    m = _CLASS.search(open_tag)
    return bool(m) and name in (m.group(1) or m.group(2) or "").split()


def _slides(text: str):
    """Sorted (start, end) of every element whose class list contains `slide`."""
    out, stack, i = [], [], 0
    while True:
        m = _TAG.search(text, i)
        if not m:
            return sorted(out)
        i = m.end()
        if m.group(2) is None:
            continue                                   # comment
        closing, tag = m.group(1), m.group(2).lower()
        if closing:
            while stack:
                top_tag, top_start, is_slide = stack.pop()
                if top_tag == tag:
                    if is_slide:
                        out.append((top_start, m.end()))
                    break
        elif tag in ("script", "style"):
            close = text.lower().find("</" + tag, i)
            stack.append((tag, m.start(), False))
            i = len(text) if close < 0 else close
        elif not m.group(3) and tag not in _VOID:
            stack.append((tag, m.start(), _has_class(m.group(0), "slide")))


def _line_span(text: str, start: int, end: int):
    """Widen [start, end) to whole lines: leading indentation and the trailing newline."""
    ls = text.rfind("\n", 0, start) + 1
    if text[ls:start].strip():
        ls = start
    le = end
    if text.startswith("\r\n", le):
        le += 2
    elif text.startswith("\n", le):
        le += 1
    return ls, le


def move_step_slide(deck_dir, to_index: int) -> None:
    """Move the slide carrying the inline Remarp.onSlide script so its global index is to_index.

    Rewrites deck_dir/index.html in place. The slide joins the block that owns that position:
    before the slide now there, or at the end of the last block.
    """
    index = Path(deck_dir) / "index.html"
    before = os.stat(index).st_mtime
    with open(index, encoding="utf-8", newline="") as f:
        text = f.read()
    step = [s for s in _slides(text) if "Remarp.onSlide" in text[s[0]:s[1]]]
    if len(step) != 1:
        raise AssertionError(f"expected one scripted slide, found {len(step)}")
    ls, le = _line_span(text, *step[0])
    moved = text[ls:le]
    if not moved.endswith("\n"):
        moved += "\r\n" if "\r\n" in text else "\n"
    rest = text[:ls] + text[le:]
    slides = _slides(rest)
    if not 0 <= to_index <= len(slides):
        raise AssertionError(f"to_index {to_index} outside 0..{len(slides)}")
    at = (_line_span(rest, *slides[to_index])[0] if to_index < len(slides)
          else _line_span(rest, *slides[-1])[1])
    with open(index, "w", encoding="utf-8", newline="") as f:
        f.write(rest[:at] + moved + rest[at:])
    # The server answers If-Modified-Since in whole seconds; a reload must never get a 304.
    stamp = max(os.stat(index).st_mtime, before + 1.0)
    os.utime(index, (stamp, stamp))


def deck_variant(edit) -> Path:
    """A temp copy of the basic fixture whose index.html text is edit(text)."""
    dest = Path(tempfile.mkdtemp(prefix="rp-v4-var-"))
    atexit.register(shutil.rmtree, dest, ignore_errors=True)
    shutil.rmtree(dest)
    shutil.copytree(FIXTURE, dest)
    index = dest / "index.html"
    with open(index, encoding="utf-8", newline="") as f:
        text = f.read()
    new = edit(text)
    if new == text:
        raise AssertionError("deck_variant edit changed nothing")
    with open(index, "w", encoding="utf-8", newline="") as f:
        f.write(new)
    return dest
