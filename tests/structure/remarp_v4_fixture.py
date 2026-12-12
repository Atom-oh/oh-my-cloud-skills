"""Browser fixture for framework v4 decks served through rp_serve.DeckServer."""
from __future__ import annotations

import atexit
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

    # --- serving and pages -------------------------------------------------
    def serve(self, deck_dir) -> str:
        key = str(Path(deck_dir).resolve())
        server = self.servers.get(key)
        if server is None:
            server = DeckServer(Path(deck_dir), fw_root=FW_ROOT).start()
            self.servers[key] = server
        return server.url

    def open(self, path="index.html", deck_dir=None):
        return self.open_url(self.serve(deck_dir or self.deck_dir) + path)

    def open_url(self, url):
        page = self.ctx.new_page()
        page.set_default_timeout(5000)
        page.on("pageerror", lambda exc: self.errors.append(str(exc)))
        page.on("console", lambda msg: self.warnings.append(msg.text) if msg.type == "warning" else None)
        page.goto(url, wait_until="networkidle")
        page.wait_for_function("() => window.deck && deck.slides.length > 0 && !deck.transitioning")
        page.wait_for_timeout(200)
        return page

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
