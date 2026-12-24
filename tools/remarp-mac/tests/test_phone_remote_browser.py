"""The phone remote in a real browser: the keyword card the presenter sends and the phone page.

Deck side: tests/fixtures/cards.remarp.md is built with the plugin's compiler and opened with
app/compat.js and app/presenter.js injected at document end, as DeckView does. The presenter's own
probe (PresentationController.tick) and ↓ path (navigate("down")) run as the app runs them.
Phone side: the page in RemotePage.swift, served from 127.0.0.1 with a scripted WebSocket. Swipes
are real touch input through the Chrome DevTools Protocol in a phone-sized touch context.

Needs Python Playwright with Chromium (`python3 -m playwright install chromium`); without it every
test is skipped. WKWebView itself is checked by tests/swift/PhoneRemoteCheck on a Mac.
"""
import http.server
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "app"
COMPILER = ROOT.parents[1] / "plugins/aws-content-plugin/skills/reactive-presentation/scripts/remarp_to_slides.py"
FIXTURE = Path(__file__).resolve().parent / "fixtures" / "cards.remarp.md"

try:
    from playwright.sync_api import sync_playwright
except ImportError:  # pragma: no cover - depends on the machine
    sync_playwright = None


def _chromium():
    handle, reason = _launch_chromium()
    if handle is None and os.environ.get("REMARP_REQUIRE_CHROMIUM") == "1":
        raise RuntimeError(reason)
    return handle, reason


def _launch_chromium():
    if sync_playwright is None:
        return None, "Python Playwright is not installed"
    try:
        pw = sync_playwright().start()
    except Exception as error:  # pragma: no cover
        return None, f"Playwright does not start: {error}"
    try:
        return (pw, pw.chromium.launch()), ""
    except Exception as error:  # pragma: no cover
        pw.stop()
        return None, f"Chromium does not launch: {str(error).splitlines()[0]}"


def swift_block(path, start, end):
    text = path.read_text(encoding="utf-8")
    i = text.index(start) + len(start)
    return text[i:text.index(end, i)]


def deck_api():
    match = re.search(r'static let api = "((?:[^"\\]|\\.)*)"', (APP / "Sources/Web/DeckJS.swift").read_text(encoding="utf-8"))
    return match.group(1).replace('\\"', '"')


def deck_ready():
    source = (APP / "Sources/Web/DeckJS.swift").read_text(encoding="utf-8")
    match = re.search(r'static let ready = ((?:"(?:[^"\\]|\\.)*"\s*\+?\s*)+)', source)
    return "".join(re.findall(r'"((?:[^"\\]|\\.)*)"', match.group(1))).replace('\\"', '"')


# The presenter's probe, with the Swift interpolations it fills in.
PROBE = swift_block(APP / "Sources/Presenter/PresentationController.swift", 'let probe = """', '"""')


def probe(slide_index, presses):
    return (PROBE.replace(r"\(DeckJS.api)", deck_api()).replace(r"\(slideIndex)", str(slide_index))
            .replace(r"\(presses)", str(presses)))


def at_document_end(*files):
    """An init script that runs each file as a page script once the document is parsed."""
    sources = json.dumps([f.read_text(encoding="utf-8") for f in files])
    return ("document.addEventListener('DOMContentLoaded', function () { " + sources +
            ".forEach(function (src) { var s = document.createElement('script'); s.textContent = src; "
            "document.documentElement.appendChild(s); }); });")


class Presenter:
    """The app's presentation state around the deck: slide index and ↓ presses, as in tick()."""

    def __init__(self, page):
        self.page, self.slide, self.presses = page, -1, 0

    def tick(self):
        info = self.page.evaluate(probe(self.slide, self.presses))
        if info[0] != self.slide:
            self.slide, self.presses = info[0], 0
        return {"index": info[0], "cue": info[3], "card": info[4]}

    def down(self):
        self.presses += 1
        self.page.evaluate(f"{deck_ready()} && {deck_api()}.handleNavigationAction('down')")
        self.page.wait_for_timeout(50)
        return self.tick()

    def settle(self):
        # A slide transition ignores moves, as for keys.
        self.page.wait_for_function("!deck.transitioning")
        self.page.wait_for_timeout(700)


class DeckCardTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.handle, reason = _chromium()
        if cls.handle is None:
            raise unittest.SkipTest(reason)
        cls.work = Path(tempfile.mkdtemp(prefix="remarp-cards-"))
        built = subprocess.run([sys.executable, "-B", str(COMPILER), "build", str(FIXTURE), "-o", str(cls.work / "deck")],
                               capture_output=True, text=True, timeout=120)
        if built.returncode != 0:
            cls.tearDownClass()
            raise AssertionError(built.stdout + built.stderr[-1500:])
        cls.deck = next((cls.work / "deck").glob("*.html"))

    @classmethod
    def tearDownClass(cls):
        if getattr(cls, "handle", None):
            pw, browser = cls.handle
            browser.close()
            pw.stop()
        if getattr(cls, "work", None):
            shutil.rmtree(cls.work, ignore_errors=True)

    def setUp(self):
        self.context = self.handle[1].new_context(viewport={"width": 1280, "height": 720})
        self.context.add_init_script(at_document_end(APP / "compat.js", APP / "presenter.js"))
        self.page = self.context.new_page()
        self.errors = []
        self.page.on("pageerror", lambda error: self.errors.append(str(error)))
        self.page.goto(self.deck.as_uri())
        self.page.wait_for_function("typeof deck !== 'undefined' && deck.totalSlides === 5 && !!window.__remarpPresenter")
        self.app = Presenter(self.page)

    def tearDown(self):
        self.context.close()
        self.assertEqual(self.errors, [])

    def go(self, index):
        self.page.evaluate(f"deck.showSlide({index}, false)")
        self.app.settle()
        return self.app.tick()

    def test_web_draft_uses_static_editor_navigation(self):
        for count in (1, 3):
            slides = "".join(f'<div class="slide" data-remarp-id="s{i}"><h2>Slide {i}</h2></div>' for i in range(count))
            page = self.work / f"private-draft-{count}.html"
            page.write_text('<html data-remarp-web-draft><style>.slide{display:none}.slide.active{display:flex}</style>'
                            f'<body><div class="slide-deck">{slides}</div></body></html>', encoding="utf-8")
            self.page.goto(page.as_uri())
            self.assertEqual(self.page.evaluate("__remarpApi().totalSlides"), count)
            for index in range(count):
                self.page.evaluate("n => __remarpApi().showSlide(n)", index)
                self.assertEqual(self.page.evaluate("__remarpApi().currentSlide"), index)
                self.assertEqual(self.page.locator(".slide:visible").all_text_contents(), [f"Slide {index}"])
            self.page.evaluate("__remarpApi().handleNavigationAction('first')")
            self.assertEqual(self.page.evaluate("__remarpApi().currentSlide"), 0)

    def test_catalog_viewer_uses_all_slides_without_phone_cards(self):
        self.assertEqual(self.page.evaluate("__remarpPresenter.prepareViewer([])"), [5])
        self.assertIsNone(self.app.tick()["card"])
        self.go(4)
        self.assertEqual(self.app.tick()["index"], 4)
        self.assertIsNone(self.app.tick()["card"])

    def test_local_block_index_editor_and_presenter(self):
        # DeckView injects the adapter only in the main document and its block frames.
        source = APP / "Sources/Web/DeckView.swift"
        prefix = swift_block(source, 'let localFrame = """', '"""')
        ready = swift_block(source, 'let ready = """', '"""').replace(r"\(DeckJS.ready)", deck_ready())
        context = self.handle[1].new_context()
        self.addCleanup(context.close)
        scripts = [prefix + "{\n" + (APP / name).read_text() + "\n}" for name in ("compat.js", "presenter.js")]
        context.add_init_script("document.addEventListener('DOMContentLoaded', () => {" + "\n".join(scripts) + "});")
        page = context.new_page()
        root = "http://127.0.0.1:8081/local/"
        rows = [{"path": name + ".html", "count": 5} for name in ("first", "second")]

        def serve(route):
            path = route.request.url.removeprefix(root).split("?")[0]
            if path == "index.html":
                route.fulfill(content_type="text/html", body='<body><script type="application/json" '
                              'id="remarp-local-blocks">' + json.dumps(rows) + '</script></body>')
            elif path in ("first.html", "second.html"):
                route.fulfill(path=self.deck)
            elif (self.deck.parent / path).is_file():
                route.fulfill(path=self.deck.parent / path)
            else:
                route.abort()

        page.route(root + "**", serve)
        page.goto(root + "index.html")
        self.assertTrue(page.evaluate("async () => {" + ready + "}"))
        page.evaluate("__remarpApi().showSlide(6)")
        self.assertEqual(page.evaluate(probe(-1, 0))[:3], [6, 7, 10])
        self.assertEqual(page.locator("iframe:visible").count(), 1)

    def presenter_views(self, address=None, **options):
        """The audience deck and the presenter window's next-slide preview, driven as tick() does."""
        context = self.handle[1].new_context(viewport={"width": 640, "height": 480}, **options)
        self.addCleanup(context.close)
        context.add_init_script(at_document_end(APP / "compat.js", APP / "presenter.js"))
        views = []
        for _ in range(2):
            page = context.new_page()
            page.set_default_timeout(5000)
            page.goto(address or self.deck.as_uri())
            page.wait_for_function("__remarpApi() && !!window.__remarpPresenter")
            views.append(page)
        audience, preview = views
        preview.evaluate("__remarpPresenter.stage(true); __remarpPresenter.preview()")
        return audience, preview

    def follow(self, audience, preview):
        """What tick() does: take the preview's jump to the audience, then show the slide after it."""
        for _ in range(2):  # a deck without goTo must rest on a slide for two reads
            jump = preview.evaluate("__remarpPresenter.takeJump()")
            if jump is not None:
                audience.evaluate(f"__remarpApi().showSlide({jump}, false)")
                # A page without goTo moves on a timer, late on a busy machine.
                audience.wait_for_function(f"__remarpApi().currentSlide === {jump}", polling=50)
                break
        now, after = audience.evaluate(probe(-1, 0))[:2]
        if after >= 0:
            preview.evaluate(f"__remarpPresenter.follow(__remarpApi(), {after})")
            preview.wait_for_function(f"__remarpApi().currentSlide === {after}", polling=50)
        return now, preview.evaluate("__remarpApi().currentSlide")

    def test_every_jump_in_the_next_preview_moves_the_audience(self):
        audience, preview = self.presenter_views()
        self.assertEqual(self.follow(audience, preview), (0, 1))

        def pick(index):
            preview.mouse.move(300, 300)
            preview.mouse.move(634, 6)  # the slide list opens from the top right corner
            preview.click(f".rp-agenda-row[data-goto='{index}']")

        pick(3)
        self.assertEqual(self.follow(audience, preview), (3, 4), "a row of the slide list")
        pick(4)
        self.assertEqual(self.follow(audience, preview)[0], 4, "the row the preview already shows")
        preview.keyboard.press("Home")
        self.assertEqual(self.follow(audience, preview), (0, 1), "Home")
        preview.keyboard.press("End")
        self.assertEqual(self.follow(audience, preview)[0], 4, "End")
        preview.evaluate("deck.toggleSidebar()")
        preview.click(".sidebar-thumb[data-index='2'] .sidebar-thumb-number")
        self.assertEqual(self.follow(audience, preview), (2, 3), "a number in the sidebar")
        preview.evaluate("deck.toggleSidebar()")
        title = preview.evaluate("deck.slides[1].querySelector('h1, h2').textContent.trim()")
        preview.keyboard.press("/")
        preview.keyboard.type(title)
        preview.keyboard.press("Enter")
        self.assertEqual(self.follow(audience, preview), (1, 2), "a search result")

    def test_a_deck_moving_by_itself_in_the_preview_leaves_the_audience(self):
        audience, preview = self.presenter_views()
        self.follow(audience, preview)
        preview.evaluate("deck.goTo(4)")
        preview.wait_for_function("!deck.transitioning")
        self.assertEqual(self.follow(audience, preview), (0, 1), "a script's goTo is not the presenter's")
        preview.mouse.click(320, 240)
        self.assertEqual(self.follow(audience, preview), (0, 1), "a click on the slide moves nothing")
        # The app's own move of the preview right after a click is not a jump either.
        preview.mouse.click(320, 240)
        preview.evaluate("__remarpPresenter.follow(__remarpApi(), 3)")
        self.assertIsNone(preview.evaluate("__remarpPresenter.takeJump()"))
        self.assertIsNone(preview.evaluate("__remarpPresenter.takeJump()"))

    def test_a_jump_in_a_later_block_counts_the_blocks_before_it(self):
        audience, preview = self.presenter_views()
        for page in (audience, preview):
            page.route("https://viewer.example/catalog/**", self.serve_blocks)
            page.goto("https://viewer.example/catalog/index.html")
            page.wait_for_function("!!window.__remarpPresenter")
            page.evaluate("links => __remarpPresenter.prepareViewer(links)",
                          ["https://viewer.example/catalog/" + name + ".html" for name in ("first", "second")])
        preview.evaluate("__remarpPresenter.preview()")
        audience.evaluate("__remarpApi().showSlide(5)")
        self.assertEqual(self.follow(audience, preview), (5, 6))
        preview.mouse.click(320, 240)
        preview.keyboard.press("End")
        self.assertEqual(self.follow(audience, preview)[0], 9)

    def test_a_foreign_deck_moved_by_its_own_keys_moves_the_audience(self):
        page = self.work / "numbers.html"
        page.write_text(FOREIGN.replace("else return;", "else if (e.key === 'Home') i = 0;\n"
                                         "  else if (/^[1-3]$/.test(e.key)) i = e.key - 1;\n  else return;")
                        .replace("</script></body>", "document.addEventListener('click', function () { document.dispatchEvent("
                                 "new KeyboardEvent('keydown', { key: 'ArrowRight' })); });</script></body>"), encoding="utf-8")
        audience, preview = self.presenter_views(page.as_uri())
        self.assertEqual(self.follow(audience, preview), (0, 1))
        preview.keyboard.press("3")
        self.assertEqual(self.follow(audience, preview)[0], 2, "a number key of the page")
        preview.keyboard.press("1")
        self.assertEqual(self.follow(audience, preview), (0, 1))
        preview.mouse.click(320, 240)  # this page turns on a click
        self.assertEqual(self.follow(audience, preview), (1, 2), "a click on the next slide shows that slide")
        preview.evaluate("__remarpPresenter.follow(__remarpApi(), 0)")
        preview.wait_for_function("__remarpApi().currentSlide === 0", polling=50)
        self.assertEqual([preview.evaluate("__remarpPresenter.takeJump()") for _ in range(2)], [None, None])
        preview.keyboard.press("3")  # soon after the app's own move
        self.assertEqual(self.follow(audience, preview)[0], 2)

    def serve_blocks(self, route):
        name = route.request.url.split("/")[-1]
        if name == "index.html":
            route.fulfill(content_type="text/html", body="<body>Index</body>")
        elif name in ("first.html", "second.html"):
            route.fulfill(path=self.deck)
        else:
            path = self.deck.parent / route.request.url.partition("/catalog/")[2].split("?")[0]
            if path.is_file():
                route.fulfill(path=path)
            else:
                route.abort()

    def test_catalog_blocks_share_navigation_and_keep_relative_assets(self):
        self.page.route("https://viewer.example/catalog/**", self.serve_blocks)
        self.page.goto("https://viewer.example/catalog/index.html")
        links = ["https://viewer.example/catalog/" + name + ".html" for name in ("first", "second")]
        self.assertEqual(self.page.evaluate("links => __remarpPresenter.prepareViewer(links)", links), [5, 5])
        self.page.evaluate("__remarpApi().showSlide(4)")
        self.assertEqual(self.page.evaluate(probe(-1, 0))[:3], [4, 5, 10])
        self.page.evaluate("__remarpApi().handleNavigationAction('next')")
        self.assertEqual(self.page.evaluate(probe(-1, 0))[:3], [5, 6, 10])
        self.assertIsNone(self.app.tick()["card"])
        self.page.evaluate("__remarpApi().handleNavigationAction('prev')")
        self.assertEqual(self.app.tick()["index"], 4)

    def hide_in_blocks(self, **hidden):
        """The two catalog blocks with the named slides of each hidden, as the app's save writes them."""
        html = self.deck.read_text(encoding="utf-8")

        def serve(route):
            name = route.request.url.split("/")[-1].partition(".")[0]
            if name not in hidden:
                return self.serve_blocks(route)
            text = html
            for index in hidden[name]:
                mark = f'data-remarp-id="s{index}"'
                self.assertEqual(text.count(mark), 1)
                text = text.replace(mark, mark + ' data-hidden="true"')
            return route.fulfill(content_type="text/html; charset=utf-8", body=text)

        self.page.route("https://viewer.example/catalog/**", serve)
        self.page.goto("https://viewer.example/catalog/index.html")
        links = ["https://viewer.example/catalog/" + name + ".html" for name in hidden]
        self.page.evaluate("links => __remarpPresenter.prepareViewer(links)", links)
        return self.page.evaluate(probe(-1, 0))[:3]

    def test_a_presentation_starts_after_a_hidden_first_slide_and_first_returns_there(self):
        self.page.evaluate("deck.slides[0].dataset.hidden = 'true'")
        self.page.evaluate("__remarpPresenter.prepareViewer([])")
        self.assertEqual(self.page.evaluate(probe(-1, 0))[:3], [1, 2, 5])
        # The phone's 처음으로, with the script the app runs (PresentationController.first).
        source = (APP / "Sources/Presenter/PresentationController.swift").read_text(encoding="utf-8")
        block = source[source.index("func first(attempt"):]
        block = block[:block.index("player.evaluateJavaScript(script)")]
        script = "".join(re.findall(r'"((?:[^"\\]|\\.)*)"', block))
        script = script.replace(r"\(DeckJS.ready)", deck_ready()).replace(r"\(DeckJS.api)", deck_api())
        for start in (4, 1):
            self.go(start)
            self.assertEqual(self.page.evaluate(script), "done")
            self.assertEqual(self.app.tick()["index"], 1)
        self.page.evaluate("deck.slides[0].dataset.hidden = 'false'")
        self.app.settle()
        self.assertEqual(self.page.evaluate(script), "done")
        self.assertEqual(self.app.tick()["index"], 0)

    def test_blocks_pass_over_hidden_slides_and_a_wholly_hidden_block(self):
        everything = range(5)
        self.assertEqual(self.hide_in_blocks(first=[0, 4], second=everything, third=[0, 1]), [1, 2, 15])
        step = "a => __remarpApi().handleNavigationAction(a)"
        self.page.evaluate("__remarpApi().showSlide(3)")
        self.assertEqual(self.page.evaluate(probe(-1, 0))[:2], [3, 12], "the next preview, too")
        self.page.evaluate(step, "next")
        self.assertEqual(self.app.tick()["index"], 12)
        self.page.evaluate(step, "prev")
        self.assertEqual(self.app.tick()["index"], 3)
        self.assertEqual(self.page.evaluate("[__remarpApi().nextVisibleIndex(-1, 1), __remarpApi().nextVisibleIndex(15, -1),"
                                            " __remarpApi().nextVisibleIndex(14, 1)]"), [1, 14, -1])

    def test_blocks_start_in_the_first_block_that_shows_a_slide(self):
        self.assertEqual(self.hide_in_blocks(first=range(5), second=[0]), [6, 7, 10])

    def speaker(self, links=()):
        """What HomePresentation reads once the viewer is prepared: one title and note per slide."""
        self.page.evaluate("links => __remarpPresenter.prepareViewer(links)", list(links))
        return self.page.evaluate("__remarpPresenter.speaker()")

    def viewer_page(self, name, body):
        address = "https://viewer.example/notes/" + name
        self.page.route(address, lambda route: route.fulfill(content_type="text/html; charset=utf-8", body="<!doctype html>" + body))
        return address

    def test_catalog_viewer_gives_the_presenter_each_slides_note(self):
        rows = self.speaker()
        self.assertEqual([row["notes"] for row in rows], [
            "도입 말입니다.↓\n첫째를 말합니다.↓\n둘째를 말합니다.", "레이아웃 노트입니다.", "단계 카드 노트↓하나↓둘↓셋",
            "명시 카드 노트", "마지막 노트입니다."])
        self.assertEqual([row["title"] for row in rows],
                         self.page.evaluate("deck.slides.map(s => s.querySelector('h1,h2,h3').textContent.trim())"))
        self.assertIsNone(self.app.tick()["card"], "the phone gets the note, not the page's card")
        for index in range(5):
            self.go(index)
            shown = self.page.evaluate("document.body.innerText")
            self.assertFalse([row["notes"] for row in rows if row["notes"] in shown], "the audience page never shows a note")

    def test_catalog_viewer_reads_timed_and_missing_notes(self):
        # The runtime keeps {text, timing} for a note with data-timing; a slide's own .notes block
        # is audience text there, not its note.
        self.page.evaluate("() => { deck.presenterNotes = {3: {text: ' 시간 노트 ', timing: '2:00'}}; "
                           "deck.slides[1].insertAdjacentHTML('beforeend', '<div class=\"notes\">청중용 참고</div>'); }")
        self.assertEqual([row["notes"] for row in self.speaker()], ["", "", "시간 노트", "", ""])

    def test_catalog_blocks_give_notes_in_the_shown_order(self):
        def serve(route):
            name = route.request.url.split("/")[-1].split("?")[0]
            path = self.deck.parent / route.request.url.partition("/catalog/")[2].split("?")[0]
            if name == "index.html":
                route.fulfill(content_type="text/html", body="<body>Index</body>")
            elif name in ("first.html", "second.html"):
                html = self.deck.read_text(encoding="utf-8")
                script = f"<script>deck.presenterNotes = {{1: '{name} 하나 ↓ 둘', 5: '{name} 다섯'}};</script></body>"
                route.fulfill(content_type="text/html", body=html.replace("</body>", script))
            elif path.is_file():
                route.fulfill(path=path)
            else:
                route.abort()

        self.page.route("https://viewer.example/catalog/**", serve)
        self.page.goto("https://viewer.example/catalog/index.html")
        rows = self.speaker("https://viewer.example/catalog/" + name + ".html" for name in ("first", "second"))
        self.assertEqual({i: row["notes"] for i, row in enumerate(rows) if row["notes"]},
                         {0: "first.html 하나 ↓ 둘", 4: "first.html 다섯", 5: "second.html 하나 ↓ 둘", 9: "second.html 다섯"})
        # The shown block renders the note, so its ↓ marks stay badges the notes pane can follow.
        self.page.evaluate("__remarpApi().showSlide(5)")
        self.assertIn("rp-step-mark", self.page.evaluate("text => __remarpPresenter.notes(text)", rows[5]["notes"]) or "")

    def test_catalog_viewer_reads_notes_of_pages_remarp_did_not_build(self):
        self.page.goto(self.viewer_page("aside.html", """<style>.slide{height:100vh}</style><main class="slide-deck">
            <div class="slide"><h2>하나</h2>보이는 글<aside class="notes">비공개 노트</aside></div>
            <div class="slide">둘째</div></main>"""))
        self.assertEqual(self.speaker(), [{"title": "하나", "notes": "비공개 노트"}, {"title": "슬라이드 2", "notes": ""}])
        self.assertNotIn("비공개", self.page.evaluate("document.body.innerText"))
        self.page.goto(self.viewer_page("single.html", '<html data-rp-web-slides="1"><body><section><h1>한 장</h1>'
                                        '<aside class="notes">한 장 노트</aside></section></body></html>'))
        self.assertEqual(self.speaker(), [{"title": "한 장", "notes": "한 장 노트"}])

    def test_assist_respects_existing_steps_and_opt_in_cues(self):
        self.page.evaluate("__remarpPresenter.setCueCounts([9, 3, 0, 0, 0])")
        navigate = "action => __remarpPresenter.navigate(__remarpApi(), action)"
        self.page.evaluate(navigate, "down")
        self.app.settle()
        self.assertEqual(self.page.evaluate("deck.getStepInfo().cur"), 1)
        self.assertEqual(self.app.tick()["card"], "첫째 요점")
        self.go(1)
        before = self.page.evaluate("deck.slides[1].innerHTML")
        for action, step in [("down", 1), ("up", 0), ("down", 1), ("down", 2)]:
            self.page.evaluate(navigate, action)
            self.assertEqual(self.app.tick()["cue"]["step"], step)
        self.assertEqual(self.page.evaluate("deck.slides[1].innerHTML"), before)
        self.page.evaluate(navigate, "down")
        self.app.settle()
        self.assertEqual(self.app.tick()["index"], 2)
        self.go(1)
        self.assertEqual(self.app.tick()["cue"]["step"], 0)
        self.page.evaluate("__remarpPresenter.setCueCounts([])")
        self.page.evaluate(navigate, "down")
        self.app.settle()
        self.assertEqual(self.app.tick()["index"], 2)

    def test_step_card_wins_then_slide_card_phrase(self):
        first = self.app.tick()
        self.assertEqual((first["index"], first["card"]), (0, "도입"))
        self.assertEqual(first["cue"]["step"], 0)
        one = self.app.down()
        self.assertEqual((one["index"], one["cue"]["step"], one["card"]), (0, 1, "첫째 요점"))
        two = self.app.down()
        self.assertEqual((two["index"], two["cue"]["step"], two["card"]), (0, 2, "둘째 전용 키워드"))
        self.assertEqual(self.page.evaluate("document.querySelectorAll('.slide.active .fragment.visible').length"), 2,
                         "↓ is the deck's own step: both fragments are revealed")

    def test_down_at_the_last_step_moves_on_and_up_comes_back(self):
        self.app.down()
        self.app.down()
        moved = self.app.down()
        self.app.settle()
        moved = self.app.tick()
        self.assertEqual((moved["index"], moved["card"]), (1, None), "a slide with layout cards only sends the notes")
        self.page.evaluate(f"{deck_api()}.handleNavigationAction('up')")
        self.app.settle()
        back = self.app.tick()
        self.assertEqual(back["index"], 0)

    def test_layout_cards_never_reach_the_phone(self):
        self.assertIsNone(self.go(1)["card"])
        shown = self.page.evaluate("Array.from(deck.slides[1].querySelectorAll('.card')).map(function (e) { return e.textContent.trim(); })")
        self.assertEqual(len(shown), 4, f"the fixture keeps its four layout cards ({shown})")

    def test_step_cards_carry_forward_and_fall_back_to_notes(self):
        self.assertIsNone(self.go(2)["card"], "no card for step 0: the phone gets the notes")
        self.assertEqual(self.app.down()["card"], "하나 키워드")
        self.assertEqual(self.app.down()["card"], "하나 키워드", "step 2 has no card of its own: the latest earlier one stays")
        self.assertEqual(self.app.down()["card"], "셋 키워드")

    def test_marked_card_and_no_card(self):
        self.assertEqual(self.go(3)["card"], "명시 카드\n둘째 줄")
        self.assertIsNone(self.go(4)["card"])

    def test_indexes_follow_the_runtime_slide_list(self):
        same = self.page.evaluate("deck.slides.every(function (s, i) { return __remarpSlideAt(i) === s; })")
        self.assertTrue(same)
        # A copy of slide 0's markup earlier in the page (a sidebar or overview) changes nothing.
        self.page.evaluate("document.body.insertAdjacentHTML('afterbegin', '<div class=\"slide\" data-remarp-id=\"copy\">"
                           "<template class=\"card\">복제</template></div>')")
        self.assertEqual(self.app.tick()["card"], "도입")

    def test_bad_input_and_a_failing_card_keep_the_probe(self):
        values = self.page.evaluate("[undefined, null, -1, NaN, 1.5, '2'].map(function (s) { return __remarpPresenter.phoneCard(0, s); })")
        self.assertEqual(values, ["도입"] * 6)
        self.assertIsNone(self.page.evaluate("__remarpPresenter.phoneCard(99, 0)"))
        self.page.evaluate("() => { __remarpPresenter.phoneCard = function () { throw new Error('broken'); }; }")
        info = self.page.evaluate(probe(0, 0))
        self.assertEqual(len(info), 5)
        self.assertEqual((info[0], info[2], info[4]), (0, 5, None), "slide, total and cue still arrive")


FOREIGN = """<!doctype html><html lang="ko"><head><meta charset="utf-8"><style>
.slide { display: none; position: absolute; inset: 0; } .slide.on { display: block; }</style></head><body>
<section class="slide on"><h1>하나</h1><template class="card">외부 카드 ↓ 둘째 구절</template><div class="card">보이는 카드</div></section>
<section class="slide"><h1>둘</h1><aside class="notes">둘째 노트</aside><div class="card">레이아웃</div></section>
<section class="slide"><h1>셋</h1><template class="card" data-step="0">셋 키워드</template></section>
<script>
var i = 0, s = document.querySelectorAll('.slide');
document.addEventListener('keydown', function (e) {
  if (e.key === 'ArrowRight') i = Math.min(s.length - 1, i + 1);
  else if (e.key === 'ArrowLeft') i = Math.max(0, i - 1);
  else return;
  s.forEach(function (el, j) { el.classList.toggle('on', j === i); });
});
</script></body></html>"""


class ForeignDeckCardTest(unittest.TestCase):
    """Imported HTML: the adapter's slide group gives the card, ↓ presses the page's own →."""

    def test_assist_static_text_and_cues(self):
        handle, reason = _chromium()
        if handle is None:
            self.skipTest(reason)
        pw, browser = handle
        try:
            page = browser.new_page()
            page.set_content("""
              <section class="slide"><h2>제목<script type="text/plain">private</script></h2>
              <p>본문</p><aside class="notes">노트<script type="text/plain">private</script></aside>
              <template class="card">private</template><style>.hidden { display:none }</style>
              <img src="data:,private" alt="private"></section>
              <section class="slide"><img src="data:,private"></section>""")
            for script in ["compat.js", "presenter.js"]:
                page.add_script_tag(path=str(APP / script))
            self.assertEqual(page.evaluate("__remarpAssistText()"), [
                {"title": "제목", "text": "제목\n본문"}, {"title": "", "text": ""}])
            self.assertEqual(page.evaluate("__remarpApi().describe()[0].notes"), "노트")
            page.evaluate("__remarpPresenter.setCueCounts([2, 0])")
            page.evaluate("__remarpPresenter.navigate(__remarpApi(), 'down')")
            self.assertEqual(page.evaluate("__remarpPresenter.cue().step"), 1)
            page.evaluate("__remarpPresenter.navigate(__remarpApi(), 'down')")
            self.assertEqual(page.evaluate("__remarpApi().currentSlide"), 1)
            page.goto((ROOT / "tests/fixtures/foreign/active-steps.html").as_uri())
            for script in ["compat.js", "presenter.js"]:
                page.add_script_tag(path=str(APP / script))
            page.evaluate("__remarpPresenter.setCueCounts([4, 0, 0])")
            page.evaluate("__remarpPresenter.navigate(__remarpApi(), 'down')")
            self.assertEqual(page.evaluate("location.hash"), "#1.1")
        finally:
            browser.close()
            pw.stop()

    def test_foreign_deck(self):
        handle, reason = _chromium()
        if handle is None:
            self.skipTest(reason)
        pw, browser = handle
        work = Path(tempfile.mkdtemp(prefix="remarp-foreign-"))
        try:
            (work / "deck.html").write_text(FOREIGN, encoding="utf-8")
            context = browser.new_context(viewport={"width": 1280, "height": 720})
            context.add_init_script(at_document_end(APP / "compat.js", APP / "presenter.js"))
            page = context.new_page()
            page.goto((work / "deck.html").as_uri())
            page.wait_for_function("typeof __remarpApi === 'function' && __remarpApi() && __remarpApi().totalSlides === 3")
            app = Presenter(page)
            first = app.tick()
            self.assertEqual((first["index"], first["cue"], first["card"]), (0, None, "외부 카드"))
            # The adapter has no steps: ↓ is the page's →, so the next slide.
            moved = app.down()
            self.assertEqual((moved["index"], moved["card"]), (1, None))
            self.assertEqual(app.down()["card"], "셋 키워드")
            context.close()
        finally:
            browser.close()
            pw.stop()
            shutil.rmtree(work, ignore_errors=True)


class PhonePageThemeTest(unittest.TestCase):
    """The page carries the Astryx light tokens inline and colours itself only through them."""

    def test_tokens_only(self):
        html = swift_block(APP / "Sources/Remote/RemotePage.swift", 'static let html = #"""', '"""#')
        style = html[html.index("<style>"):html.index("</style>")]
        self.assertIn("/* Astryx Butter · generated by platform/scripts/butter-css.mjs */", style)
        for token in ("color-scheme: light;", "--color-background-body: #f5f7fa;", "--color-background-surface: #ffffff;",
                      "--color-accent: #2454d6;", "--color-text-primary: #182336;", "--radius-container: 0.75rem;"):
            self.assertIn(token, style)
        self.assertIn('<meta name="color-scheme" content="light">', html)
        rules = style[style.index("--radius-full"):]
        self.assertEqual(re.findall(r"#[0-9a-fA-F]{3,8}\b|rgba?\(", rules), [], "no colour outside the tokens")
        self.assertEqual(re.findall(r"var\(--(?:bg|card|line|text|dim|accent|go|warn)\)", rules), [])


# A WebSocket the test drives: what the page sends is kept, what the Mac sends is pushed in.
FAKE_SOCKET = """
window.__sent = [];
window.__vibrations = [];
navigator.vibrate = ms => window.__vibrations.push(ms);
window.WebSocket = function (url) {
  var ws = this; ws.url = url; ws.readyState = 0; window.__ws = ws;
  ws.send = function (text) { window.__sent.push(JSON.parse(text)); };
  ws.close = function () { ws.readyState = 3; };
  setTimeout(function () { ws.readyState = 1; ws.onopen && ws.onopen(); }, 0);
};
window.__push = function (m) { window.__ws.onmessage({ data: JSON.stringify(m) }); };
"""

LONG = "\n".join(f"{n}번째 줄의 긴 발표자 노트입니다." for n in range(60))


class PhonePageTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.handle, reason = _chromium()
        if cls.handle is None:
            raise unittest.SkipTest(reason)
        html = swift_block(APP / "Sources/Remote/RemotePage.swift", 'static let html = #"""', '"""#').lstrip("\n")

        class Page(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                body = html.encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        cls.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.url = f"http://127.0.0.1:{cls.server.server_address[1]}/r/" + "a" * 43

    @classmethod
    def tearDownClass(cls):
        if getattr(cls, "server", None):
            cls.server.shutdown()
        if getattr(cls, "handle", None):
            pw, browser = cls.handle
            browser.close()
            pw.stop()

    def setUp(self):
        self.context = self.handle[1].new_context(viewport={"width": 390, "height": 844}, device_scale_factor=3,
                                                  is_mobile=True, has_touch=True)
        self.context.add_init_script(FAKE_SOCKET)
        self.page = self.context.new_page()
        self.errors = []
        self.page.on("pageerror", lambda error: self.errors.append(str(error)))
        self.page.goto(self.url)
        self.page.wait_for_function("window.__ws && window.__ws.readyState === 1")
        self.cdp = self.context.new_cdp_session(self.page)

    def tearDown(self):
        self.context.close()
        self.assertEqual(self.errors, [])

    def state(self, **fields):
        m = {"type": "state", "deck": "덱", "index": 0, "total": 3, "title": "첫 장", "notes": "", "cue": "",
             "nextIndex": 1, "nextTitle": "둘째 장", "elapsed": 5, "paused": False, "blackout": False}
        m.update(fields)
        self.page.evaluate("m => window.__push(m)", m)

    def commands(self):
        return [m["command"] for m in self.page.evaluate("window.__sent") if m.get("type") == "command"]

    def notes(self):
        return self.page.evaluate("""() => { var n = document.getElementById('notes');
            return { cls: n.className, text: n.textContent, label: n.getAttribute('aria-label'), top: n.scrollTop,
                     overflow: n.scrollHeight > n.clientHeight, now: Array.from(n.querySelectorAll('.now')).map(e => e.textContent),
                     marks: n.querySelectorAll('.mark').length }; }""")

    def swipe(self, selector, dx, dy, during=None):
        box = self.page.locator(selector).bounding_box()
        x, y = box["x"] + box["width"] / 2, box["y"] + box["height"] / 2
        before = len(self.commands())
        self.cdp.send("Input.dispatchTouchEvent", {"type": "touchStart", "touchPoints": [{"x": x, "y": y}]})
        for n in range(1, 11):
            self.cdp.send("Input.dispatchTouchEvent", {"type": "touchMove", "touchPoints": [{"x": x + dx * n / 10, "y": y + dy * n / 10}]})
            self.page.wait_for_timeout(16)
        if during:
            during()
        self.cdp.send("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})
        self.page.wait_for_timeout(200)
        return self.commands()[before:]

    def test_button_press_cannot_cross_play_or_reconnect(self):
        for device in ("touch", "mouse"):
            for transition in ("play", "reconnect"):
                with self.subTest(device=device, transition=transition):
                    self.state(total=0 if transition == "play" else 3, paused=True)
                    box = self.page.locator("#go").bounding_box()
                    x, y = box["x"] + box["width"]/2, box["y"] + box["height"]/2
                    before = self.commands()
                    vibrations = self.page.evaluate("window.__vibrations.length")
                    if device == "touch":
                        self.cdp.send("Input.dispatchTouchEvent", {"type": "touchStart", "touchPoints": [{"x": x, "y": y}]})
                    else:
                        self.page.mouse.move(x, y)
                        self.page.mouse.down()
                    if transition == "reconnect":
                        self.page.evaluate("window.__old = window.__ws; window.__old.onclose({code: 1006})")
                        self.page.wait_for_function("window.__ws !== window.__old && window.__ws.readyState === 1")
                    self.state()
                    if device == "touch":
                        self.cdp.send("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})
                    else:
                        self.page.mouse.up()
                    self.page.wait_for_timeout(100)
                    self.assertEqual(self.commands(), before)
                    self.assertEqual(self.page.evaluate("window.__vibrations.length"), vibrations)
                    if device == "touch":
                        self.page.tap("#go")
                    else:
                        self.page.click("#go")
                    self.assertEqual(self.commands(), before + ["next"])
        self.page.locator("#prev").focus()
        self.page.keyboard.press("Enter")
        self.page.keyboard.press("Space")
        self.page.locator("#go").evaluate("button => button.click()")
        self.assertEqual(self.commands()[-3:], ["prev", "prev", "next"])

    def test_first_live_card_gates_input_and_discards_interrupted_swipes(self):
        def no_input():
            self.assertEqual(self.page.locator("button:enabled").count(), 0)
            self.page.locator("button").evaluate_all("buttons => buttons.forEach(b => b.click())")
            self.assertEqual(self.swipe("#card", -100, 0), [])
            self.assertEqual(self.page.evaluate("window.__vibrations"), [])
            self.assertEqual(self.commands(), [])

        no_input()
        for total in (None, -1, "2", 0):
            self.state(total=total, paused=True, nextIndex=-1)
            no_input()
        self.assertEqual(self.swipe("#card", 100, 0, during=self.state), [])

        def reconnect():
            self.page.evaluate("window.__old = window.__ws; window.__old.onclose({code: 1006})")
            self.page.wait_for_function("window.__ws !== window.__old && window.__ws.readyState === 1")
            self.assertEqual(self.page.locator("button:enabled").count(), 0)
            self.state()

        self.assertEqual(self.swipe("#card", 100, 0, during=reconnect), [])
        self.assertEqual(self.page.evaluate("window.__vibrations"), [])
        self.assertEqual(self.swipe("#card", -100, 0), ["next"])
        self.assertEqual(self.page.evaluate("window.__vibrations"), [12])

    def test_wait_for_play_and_clear_private_content_on_end(self):
        self.state(total=0, paused=True, title="발표 시작 대기", nextIndex=-1)
        self.assertEqual(self.page.inner_text("#title"), "발표 시작 대기")
        self.assertEqual(self.page.locator("button:enabled").count(), 0)
        self.assertEqual(self.swipe("#card", 100, 0), [])
        self.state(notes="private notes", nextThumb=1)
        self.page.tap("#go")
        self.assertEqual(self.commands(), ["next"])
        self.assertIn("private notes", self.notes()["text"])
        self.page.evaluate("window.__ws.onclose({code: 4000})")
        self.state(notes="late private notes")
        self.assertEqual(self.notes()["text"], "")
        self.assertIsNone(self.page.locator("#thumb").get_attribute("src"))
        self.assertEqual(self.page.locator("button:enabled").count(), 0)

    def test_buttons_say_down_and_send_the_same_commands(self):
        self.state()
        self.assertEqual(self.page.inner_text("#go"), "↓ 다음 단계")
        self.assertEqual(self.page.inner_text("#prev"), "↑ 이전")
        self.page.tap("#go")
        self.page.tap("#prev")
        self.assertEqual(self.commands(), ["next", "prev"], "the wire commands stay next and prev")

    def test_notes_then_keyword_card_then_notes(self):
        self.state(notes="도입입니다.↓첫째입니다.↓둘째입니다.", step=1, more=True)
        shown = self.notes()
        self.assertEqual((shown["cls"], shown["label"], shown["marks"], shown["now"]), ("", "발표자 노트", 2, ["첫째입니다."]))
        self.state(notes="첫째 요점", hasCard=True, step=1, more=True)
        shown = self.notes()
        self.assertEqual((shown["cls"], shown["label"], shown["text"], shown["marks"]), ("keywords", "핵심 키워드", "첫째 요점", 0))
        self.state(notes="도입입니다.↓첫째입니다.", hasCard=False, step=0, more=True)
        shown = self.notes()
        self.assertEqual((shown["cls"], shown["label"], shown["now"]), ("", "발표자 노트", ["도입입니다."]))
        self.state(notes="", hasCard=True)
        self.assertEqual(self.notes()["cls"], "empty", "an empty card shows the empty notes box")

    def test_scroll_stays_when_the_same_notes_or_card_return(self):
        self.state(notes=LONG)
        self.assertTrue(self.notes()["overflow"])
        self.page.evaluate("document.getElementById('notes').scrollTop = 300")
        for change in ({"paused": True}, {"blackout": True}, {"elapsed": 99}, {"cue": "↓ 다음 단계 있음"}):
            self.state(notes=LONG, **change)
            self.assertEqual(self.notes()["top"], 300, f"notes scroll kept after {change}")
        card = LONG.replace("발표자 노트", "키워드")
        self.state(notes=card, hasCard=True)
        self.assertEqual(self.notes()["top"], 0, "a new card starts at its top")
        self.page.evaluate("document.getElementById('notes').scrollTop = 250")
        self.state(notes=card, hasCard=True, paused=True)
        self.assertEqual(self.notes()["top"], 250, "the same card again keeps its scroll")
        self.state(notes="다른 카드", hasCard=True)
        self.assertEqual(self.notes()["top"], 0)

    def test_real_swipes(self):
        self.state(notes="짧은 노트")
        self.assertEqual(self.swipe("#title", 0, 160), ["next"], "swipe down is ↓")
        self.assertEqual(self.swipe("#title", 0, -160), ["prev"], "swipe up is ↑")
        self.assertEqual(self.swipe("#title", -160, 0), ["next"], "swipe left still goes on")
        self.assertEqual(self.swipe("#title", 160, 0), ["prev"], "swipe right still goes back")
        self.assertEqual(self.swipe("#notes", 0, 160), ["next"], "short notes take the swipe too")
        self.assertEqual(self.page.evaluate("scrollY"), 0)

    def test_swipe_in_long_notes_scrolls_and_sends_nothing(self):
        self.state(notes=LONG)
        self.page.evaluate("document.getElementById('notes').scrollTop = 600")
        self.assertEqual(self.swipe("#notes", 0, 200), [], "a drag in long notes is a scroll")
        self.assertLess(self.notes()["top"], 600, "the notes scrolled")
        self.assertEqual(self.swipe("#notes", -160, 0), ["next"], "a sideways swipe on the notes still goes on")
        self.state(notes=LONG, hasCard=True)
        self.assertEqual(self.swipe("#notes", 0, -200), [], "a long keyword card scrolls as well")
        self.assertGreater(self.notes()["top"], 0)
        self.assertEqual(self.swipe("#title", 0, 160), ["next"], "outside the notes a swipe is still a command")

    def test_swipes_where_the_page_itself_scrolls(self):
        # A phone on its side: the card is taller than the screen and scrolls.
        self.page.set_viewport_size({"width": 844, "height": 390})
        self.state(notes=LONG)
        card = "(() => { var m = document.getElementById('card'); return [m.scrollTop, m.scrollHeight > m.clientHeight]; })()"
        self.assertEqual(self.page.evaluate(card), [0, True])
        self.assertEqual(self.swipe("#title", 0, 160), ["next"], "nothing above to scroll to: swipe down is ↓")
        self.assertEqual(self.swipe("#title", 0, -160), [], "the first swipe up scrolls the card")
        self.assertGreater(self.page.evaluate(card)[0], 0)
        self.assertEqual(self.swipe("#title", 0, -160), ["prev"], "at its end the next swipe up is ↑")
        self.page.evaluate("document.getElementById('notes').scrollTop = 0")
        self.assertEqual(self.swipe("#notes", 0, 160), [], "long notes keep the swipe at the top")

    def test_scrollable_notes_and_keywords_keep_both_edges(self):
        for card in [False, True]:
            self.state(notes=LONG, hasCard=card)
            self.assertTrue(self.notes()["overflow"])
            self.page.locator("#notes").evaluate("el => el.scrollTop = 0")
            self.assertEqual(self.swipe("#notes", 0, 160), [])
            self.page.locator("#notes").evaluate("el => el.scrollTop = el.scrollHeight")
            self.assertEqual(self.swipe("#notes", 0, -160), [])
            self.assertEqual(self.swipe("#notes", -160, 0), ["next"])
        self.state(notes="키워드", hasCard=True)
        self.assertEqual(self.swipe("#notes", 0, 160), ["next"])

    def test_landscape_keyword_line_fits_and_long_cards_scroll(self):
        for width, height in [(844, 390), (667, 375)]:
            with self.subTest(width=width, height=height):
                self.page.set_viewport_size({"width": width, "height": height})
                self.state(hasCard=True, notes="핵심 키워드")
                self.assertFalse(self.notes()["overflow"])
                self.state(hasCard=True, notes=LONG)
                self.assertTrue(self.notes()["overflow"])
                self.page.locator("#notes").evaluate("el => el.scrollTop = 60")
                self.assertEqual(self.notes()["top"], 60)

    def test_landscape_controls_with_and_without_reconnecting_banner(self):
        self.state(hasCard=True, notes=LONG)
        for width, height in [(844, 390), (667, 375)]:
            self.page.set_viewport_size({"width": width, "height": height})
            for visible in [True, False]:
                with self.subTest(width=width, height=height, banner=visible):
                    self.page.locator("#banner").evaluate("""(el, visible) => {
                        el.textContent = 'Mac과 연결이 끊겼습니다. 다시 연결하는 중…';
                        el.hidden = !visible;
                    }""", visible)
                    for selector in ["#prev", "#go"]:
                        box = self.page.locator(selector).bounding_box()
                        self.assertGreaterEqual(box["y"], 0)
                        self.assertLessEqual(box["y"] + box["height"], height)
                    self.assertTrue(self.page.locator("#notes").evaluate("""el => {
                        const style = getComputedStyle(el);
                        const firstLine = el.getBoundingClientRect().top + el.clientTop +
                            parseFloat(style.paddingTop) + parseFloat(style.lineHeight);
                        return firstLine <= el.parentElement.getBoundingClientRect().bottom;
                    }"""))

    def test_light_theme_in_the_browser(self):
        self.state()
        colors = self.page.evaluate("""() => ['body', '#notes', '#go', '#prev', '#cue'].map(s => {
            var c = getComputedStyle(document.querySelector(s)); return [c.backgroundColor, c.color]; })""")
        self.assertEqual(colors[0][0], "rgb(245, 247, 250)", "light page")
        self.assertEqual(colors[1][0], "rgb(255, 255, 255)", "white notes surface")
        self.assertEqual(colors[2], ["rgb(36, 84, 214)", "rgb(255, 255, 255)"], "blue next button")
        self.assertEqual(colors[3][0], "rgb(255, 255, 255)")
        self.state(notes="a↓b", step=0, cue="↓ 다음 단계 있음", more=True, blackout=True)
        self.assertEqual(self.page.evaluate("getComputedStyle(document.getElementById('cue')).color"), "rgb(29, 67, 173)")
        self.assertEqual(self.page.evaluate("getComputedStyle(document.getElementById('black')).backgroundColor"), "rgb(24, 35, 54)")

        self.assertEqual(self.page.locator("#notes .now").evaluate(
            "el => [getComputedStyle(el).backgroundColor, getComputedStyle(el).color]"),
            ["rgb(232, 239, 255)", "rgb(29, 67, 173)"])
        self.page.locator("#prev").focus()
        self.page.keyboard.press("Tab")
        self.assertEqual(self.page.locator("#go:focus-visible").evaluate(
            "el => getComputedStyle(el).outlineColor"), "rgb(36, 84, 214)")

    def test_remote_status_colors(self):
        def colors(selector):
            return self.page.locator(selector).evaluate(
                "el => [getComputedStyle(el).backgroundColor, getComputedStyle(el).color]")

        self.state(notes="a↓b↓c", step=1, paused=True, blackout=True, more=True)
        self.assertEqual(colors("#timer"), ["rgb(255, 243, 223)", "rgb(137, 74, 11)"])
        self.assertEqual(colors("#notes .mark:has(+ .now)"), ["rgb(36, 84, 214)", "rgb(255, 255, 255)"])
        self.assertEqual(colors("#notes .mark:not(:has(+ .now))"), ["rgb(238, 241, 246)", "rgb(83, 98, 121)"])

    def test_disconnected_controls_keep_last_known_states(self):
        muted = ["rgb(238, 241, 246)", "rgb(83, 98, 121)"]
        normal = ["rgb(255, 255, 255)", "rgb(24, 35, 54)"]
        warning = ["rgb(255, 243, 223)", "rgb(137, 74, 11)"]
        inverted = ["rgb(24, 35, 54)", "rgb(255, 255, 255)"]

        for paused in (False, True):
            for blackout in (False, True):
                with self.subTest(paused=paused, blackout=blackout):
                    self.page.reload()
                    self.page.wait_for_function("window.__ws && window.__ws.readyState === 1")
                    self.state(paused=paused, blackout=blackout)
                    self.page.locator("#timer").click()
                    self.page.locator("#black").click()
                    self.assertEqual(self.commands(), ["pause", "blackout"])
                    self.page.evaluate("window.__ws.onclose({code: 4001})")
                    self.assertTrue(self.page.locator("#banner.bad").is_visible())
                    self.assertTrue(self.page.locator("#dot.off").is_visible())
                    self.assertIn("연결 끊김", self.page.locator("#timer").get_attribute("aria-label"))
                    for selector, expected in (
                        ("#banner", ["rgb(253, 236, 239)", "rgb(173, 48, 60)"]),
                        ("#timer", warning if paused else normal),
                        ("#black", inverted if blackout else muted),
                        ("#go", muted), ("#prev", muted),
                    ):
                        colors = self.page.locator(selector).evaluate(
                            "el => [getComputedStyle(el).backgroundColor, getComputedStyle(el).color]")
                        self.assertEqual(colors, expected, selector)
                    self.assertEqual(self.page.locator("button:enabled").count(), 0)
                    self.page.locator("button").evaluate_all("buttons => buttons.forEach(b => b.click())")
                    self.assertEqual(self.commands(), ["pause", "blackout"])

    def test_transient_disconnect_disables_timer_until_reconnected(self):
        self.state(paused=True, blackout=True)
        enabled = self.page.evaluate("""() => {
            window.__old = window.__ws; window.__ws.onclose({code: 1006})
            return document.querySelectorAll('button:enabled').length
        }""")
        self.assertEqual(enabled, 0)
        self.page.wait_for_function("window.__ws !== window.__old && window.__ws.readyState === 1")
        self.assertEqual(self.page.locator("button:enabled").count(), 0)
        self.state(paused=True)
        self.page.locator("#timer").click()
        self.assertEqual(self.commands(), ["pause"])

    def test_touch_rules(self):
        styles = self.page.evaluate("""() => ['card', 'notes'].map(id => {
            var s = getComputedStyle(document.getElementById(id)); return [s.touchAction, s.overscrollBehaviorY]; })
            .concat([[getComputedStyle(document.documentElement).overscrollBehaviorY]])""")
        self.assertEqual(styles, [["pan-y pinch-zoom", "contain"], ["pan-y pinch-zoom", "contain"], ["none"]])


if __name__ == "__main__":
    unittest.main()
