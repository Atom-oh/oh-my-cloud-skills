"""Named private theme library, toc.html theming, cover/ending classes, STATIC_HTML.

Every theme here is an invented fixture; no real brand assets belong in this repository.
"""
import importlib.util
import json
import os
import re
import shutil
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "plugins/aws-content-plugin/skills/reactive-presentation/scripts/remarp_to_slides.py"
sys.dont_write_bytecode = True
SPEC = importlib.util.spec_from_file_location("remarp_theme_library", SCRIPT)
remarp = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = remarp
SPEC.loader.exec_module(remarp)

NOTES = "\n\n:::notes\n{timing: 1min}\n[요약]\n- 요약 한 줄입니다.\n:::\n"
FAKE_CSS = ":root{--bg-primary:#fefefe}\n.fake-theme{color:#123456}\n"


class Case(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="remarp-theme-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.library = self.root / "library"
        self.deck = self.root / "deck"
        self.home = self.root / "home"
        for d in (self.library, self.deck, self.home):
            d.mkdir()
        env = patch.dict(os.environ, {"REMARP_THEME_PATH": str(self.library), "HOME": str(self.home)})
        env.start()
        self.addCleanup(env.stop)
        self.bundled = self.root / "bundled"
        self.bundled.mkdir()
        bundled = patch.object(remarp, "_BUNDLED_THEMES", self.bundled, create=True)
        bundled.start()
        self.addCleanup(bundled.stop)

    def make_theme(self, name="fake-brand", library=None, manifest=None, css=FAKE_CSS):
        base = (library or self.library) / name
        (base / "images").mkdir(parents=True)
        (base / "fonts").mkdir()
        (base / "theme-override.css").write_text(css, encoding="utf-8")
        (base / "images" / "mark.svg").write_text("<svg/>", encoding="utf-8")
        (base / "images" / "mark-dark.svg").write_text("<svg/>", encoding="utf-8")
        (base / "fonts" / "Fake.woff2").write_bytes(b"wOF2fake")
        (base / "README.md").write_text("private notes", encoding="utf-8")
        (base / "source.potx").write_bytes(b"PK")
        if manifest is not None:
            (base / "theme-manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
        return base

    def write_deck(self, front="", body="## One\n\ntext" + NOTES, name="talk.md"):
        path = self.deck / name
        path.write_text("---\nremarp: true\n" + front + "---\n\n" + body, encoding="utf-8")
        return path

    def build(self, target, out=None):
        out = out or self.root / "out"
        with patch("sys.stdout"), patch("sys.stderr") as err:
            try:
                code = remarp.main(["build", str(target), "-o", str(out)])
            except SystemExit as exc:
                code = exc.code
        message = "".join(c.args[0] for c in err.write.call_args_list)
        return code or 0, out, message


def snapshot(directory):
    return {str(p.relative_to(directory)): p.read_bytes()
            for p in sorted(directory.rglob("*")) if p.is_file()}


class NamedThemeTests(Case):
    FRONT = "theme:\n  name: fake-brand\n"

    def test_single_file_build_copies_theme_assets_only(self):
        self.make_theme()
        code, out, err = self.build(self.write_deck(self.FRONT))
        self.assertEqual(code, 0, err)
        dest = out / "common" / "pptx-theme"
        self.assertIn(".fake-theme", (dest / "theme-override.css").read_text())
        self.assertTrue((dest / "images" / "mark.svg").is_file())
        self.assertTrue((dest / "fonts" / "Fake.woff2").is_file())
        self.assertFalse((dest / "README.md").exists())
        self.assertFalse((dest / "source.potx").exists())
        self.assertIn('href="./common/pptx-theme/theme-override.css"',
                      (out / "default.html").read_text())

    def test_project_build_applies_theme(self):
        self.make_theme()
        (self.deck / "_presentation.md").write_text(
            "---\nremarp: true\n" + self.FRONT + "---\n", encoding="utf-8")
        self.write_deck(name="01-intro.md")
        code, out, err = self.build(self.deck)
        self.assertEqual(code, 0, err)
        self.assertIn("theme-override.css", (out / "index.html").read_text())
        self.assertTrue((out / "common" / "pptx-theme" / "fonts" / "Fake.woff2").is_file())

    def test_library_folder_is_never_written(self):
        theme = self.make_theme(manifest={"colors": {"accent1": "#abcdef"}})
        before = snapshot(theme)
        code, out, err = self.build(self.write_deck(self.FRONT))
        self.assertEqual(code, 0, err)
        self.assertEqual(snapshot(theme), before)
        self.assertIn("#abcdef", (out / "common" / "pptx-theme" / "theme-override.css").read_text())

    def test_env_path_wins_over_home_default(self):
        self.make_theme(library=self.home / "remarp-themes", css=".from-home{}")
        code, out, _ = self.build(self.write_deck(self.FRONT))
        self.assertIn(".from-home", (out / "common/pptx-theme/theme-override.css").read_text())
        self.make_theme(css=".from-env{}")
        code, out, _ = self.build(self.write_deck(self.FRONT), self.root / "out2")
        self.assertIn(".from-env", (out / "common/pptx-theme/theme-override.css").read_text())

    def test_bundled_theme_wins_over_home_folder_and_env_wins_over_bundled(self):
        self.make_theme(library=self.home / "remarp-themes", css=".from-home{}")
        self.make_theme(library=self.bundled, css=".from-bundle{}")
        code, out, err = self.build(self.write_deck(self.FRONT))
        self.assertEqual(code, 0, err)
        self.assertIn(".from-bundle", (out / "common/pptx-theme/theme-override.css").read_text())
        self.make_theme(css=".from-env{}")
        code, out, err = self.build(self.write_deck(self.FRONT), self.root / "out2")
        self.assertIn(".from-env", (out / "common/pptx-theme/theme-override.css").read_text())

    def test_missing_theme_lists_searched_paths_despite_stale_copy(self):
        stale = self.deck / "common" / "pptx-theme"
        stale.mkdir(parents=True)
        (stale / "theme-manifest.json").write_text("{}")
        (stale / "theme-override.css").write_text(".stale{}")
        code, _, err = self.build(self.write_deck("theme:\n  name: nope\n"), self.deck)
        self.assertNotEqual(code, 0)
        self.assertIn(str(self.library / "nope"), err)
        self.assertIn(str(self.home / "remarp-themes" / "nope"), err)
        self.assertIn(str(self.bundled / "nope"), err)

    def test_folder_without_override_css_is_not_a_theme(self):
        (self.library / "empty").mkdir()
        code, _, err = self.build(self.write_deck("theme:\n  name: empty\n"))
        self.assertNotEqual(code, 0)
        self.assertIn("theme-override.css", err)

    def test_names_with_path_characters_are_rejected(self):
        self.make_theme(library=self.root, name="outside")
        for name in ("'../outside'", "'a/b'", "'..'", "'/etc'", "'a\\\\b'", "'.hidden'"):
            with self.subTest(name=name):
                code, out, err = self.build(self.write_deck(f"theme:\n  name: {name}\n"))
                self.assertNotEqual(code, 0)
                self.assertIn("theme.name", err)
                self.assertFalse((out / "common" / "pptx-theme").exists())

    def test_name_and_source_together_are_rejected(self):
        self.make_theme()
        code, _, err = self.build(self.write_deck("theme:\n  name: fake-brand\n  source: x\n"))
        self.assertNotEqual(code, 0)
        self.assertIn("theme.source", err)

    def test_source_folder_still_works(self):
        self.make_theme(library=self.deck, name="local-look", css=".local{}")
        code, out, err = self.build(self.write_deck("theme:\n  source: local-look\n"))
        self.assertEqual(code, 0, err)
        self.assertIn(".local", (out / "common/pptx-theme/theme-override.css").read_text())

    def test_manifest_supplies_defaults_logos_and_footer(self):
        self.make_theme(manifest={
            "deck_defaults": {"size": "1600x900", "fit": "off", "title": "ignored"},
            "logos": [{"filename": "mark.svg"}], "logo_dark": "mark-dark.svg",
            "footer_text": "Fake footer"})
        code, out, err = self.build(self.write_deck(self.FRONT))
        self.assertEqual(code, 0, err)
        html = (out / "default.html").read_text()
        self.assertIn("--slide-width: 1600px", html)
        self.assertIn('data-fit="off"', html)
        self.assertIn("./common/pptx-theme/images/mark.svg", html)
        self.assertIn("./common/pptx-theme/images/mark-dark.svg", html)
        self.assertIn("Fake footer", html)

    def test_frontmatter_overrides_manifest_defaults(self):
        self.make_theme(manifest={"deck_defaults": {"size": "1600x900", "fit": "off"}})
        code, out, err = self.build(self.write_deck("size: 960x540\nfit: auto\n" + self.FRONT))
        self.assertEqual(code, 0, err)
        html = (out / "default.html").read_text()
        self.assertIn("--slide-width: 960px", html)
        self.assertNotIn("1600px; --slide-height: 900px; }</style>", html)
        self.assertNotIn('data-fit="off"', html)


class ThemeSafetyTests(Case):
    FRONT = "theme:\n  name: fake-brand\n"

    def test_symlinks_inside_a_theme_are_refused(self):
        # A folder that does not contain the outputs: following a link into one would copy forever.
        private = self.root / "private"
        private.mkdir()
        secret = private / "secret.txt"
        secret.write_text("outside", encoding="utf-8")
        cases = {"nested file": "images/leak.svg", "entry file": "theme-manifest.json", "entry dir": "extra"}
        for label, rel in cases.items():
            with self.subTest(label):
                theme = self.make_theme(library=self.root / label.replace(" ", "-"))
                if rel == "extra":
                    (theme / "fonts" / "Fake.woff2").unlink()
                    (theme / "fonts").rmdir()
                    (theme / "fonts").symlink_to(private)
                else:
                    (theme / rel).symlink_to(secret)
                os.environ["REMARP_THEME_PATH"] = str(theme.parent)
                out = self.root / ("out-" + label.replace(" ", "-"))
                code, _, err = self.build(self.write_deck(self.FRONT), out)
                self.assertNotEqual(code, 0)
                self.assertIn("symbolic link", err)
                self.assertEqual([p for p in out.rglob("*") if p.is_file() and "pptx-theme" in p.parts], [])

    def test_a_symlinked_theme_folder_is_allowed(self):
        real = self.make_theme(library=self.root / "elsewhere")
        (self.library / "fake-brand").symlink_to(real)
        code, _, err = self.build(self.write_deck(self.FRONT))
        self.assertEqual(code, 0, err)

    def test_manifest_image_names_cannot_leave_the_images_folder_or_the_attribute(self):
        for key in ("cover_background", "logo_dark"):
            for value in ("""x.svg');" onmouseover="alert(1)""", "a b.svg", "../mark.svg",
                          "missing.svg", 5):
                with self.subTest(key=key, value=value):
                    theme = self.library / "fake-brand"
                    if not theme.exists():
                        self.make_theme(manifest={})
                    (theme / "theme-manifest.json").write_text(json.dumps({key: value}), encoding="utf-8")
                    code, _, err = self.build(self.write_deck(self.FRONT))
                    self.assertNotEqual(code, 0)
                    self.assertIn(key, err)


class ThemeSwitchTests(Case):
    def test_switching_themes_drops_the_previous_theme_assets(self):
        first = self.make_theme("first")
        (first / "images" / "only-first.svg").write_text("<svg/>", encoding="utf-8")
        second = self.make_theme("second")
        (second / "fonts" / "Fake.woff2").unlink()
        (second / "fonts").rmdir()
        deck = self.write_deck("theme:\n  name: first\n")
        code, out, err = self.build(deck)
        self.assertEqual(code, 0, err)
        dest = out / "common" / "pptx-theme"
        (dest / "source.pptx").write_bytes(b"PK")
        self.write_deck("theme:\n  name: second\n")
        code, out, err = self.build(deck)
        self.assertEqual(code, 0, err)
        self.assertFalse((dest / "images" / "only-first.svg").exists())
        self.assertFalse((dest / "fonts").exists())
        self.assertFalse((dest / "source.pptx").exists())
        self.assertTrue((dest / "images" / "mark.svg").is_file())

    def test_an_in_place_build_keeps_other_files_in_the_theme_folder(self):
        self.make_theme()
        mine = self.deck / "common" / "pptx-theme" / "my-notes.txt"
        mine.parent.mkdir(parents=True)
        mine.write_text("hand placed", encoding="utf-8")
        deck = self.write_deck("theme:\n  name: fake-brand\n")
        code, _, err = self.build(deck, self.deck)
        self.assertEqual(code, 0, err)
        self.assertEqual(mine.read_text(encoding="utf-8"), "hand placed")

    def test_malformed_manifest_is_reported_as_an_input_error(self):
        theme = self.make_theme()
        (theme / "theme-manifest.json").write_text("{not json", encoding="utf-8")
        code, _, err = self.build(self.write_deck("theme:\n  name: fake-brand\n"))
        self.assertNotEqual(code, 0)
        self.assertIn("ERROR:", err)
        self.assertIn("theme-manifest.json", err)


class ManifestShapeTests(Case):
    def build_with(self, manifest):
        self.make_theme(manifest=manifest)
        return self.build(self.write_deck("theme:\n  name: fake-brand\n"))

    def test_footer_logo_name_is_checked_like_other_images(self):
        for logos in ([{"filename": "../x.png"}], [{"filename": 'a" onerror="x'}], ["mark.svg"], {"a": 1}):
            with self.subTest(logos=logos):
                shutil.rmtree(self.library / "fake-brand", ignore_errors=True)
                code, _, err = self.build_with({"logos": logos})
                self.assertNotEqual(code, 0)
                self.assertIn("ERROR:", err)

    def test_a_rejected_theme_leaves_no_copy_in_the_output(self):
        code, out, _ = self.build_with({"cover_background": "missing.svg"})
        self.assertNotEqual(code, 0)
        self.assertFalse((out / "common" / "pptx-theme" / "theme-override.css").exists())

    def test_deck_defaults_must_be_an_object(self):
        code, _, err = self.build_with({"deck_defaults": ["size"]})
        self.assertNotEqual(code, 0)
        self.assertIn("deck_defaults", err)


class ThemeLocationTests(Case):
    def test_env_path_entries_are_stripped(self):
        self.make_theme()
        with patch.dict(os.environ, {"REMARP_THEME_PATH": f"  {self.library} "}):
            code, _, err = self.build(self.write_deck("theme:\n  name: fake-brand\n"))
        self.assertEqual(code, 0, err)

    def test_a_theme_that_is_the_output_copy_is_refused_and_left_alone(self):
        out = self.root / "out"
        theme = self.make_theme("pptx-theme", library=out / "common")
        with patch.dict(os.environ, {"REMARP_THEME_PATH": str(out / "common")}):
            code, _, err = self.build(self.write_deck("theme:\n  name: pptx-theme\n"), out)
        self.assertNotEqual(code, 0)
        self.assertIn("output folder", err)
        self.assertEqual((theme / "theme-override.css").read_text(), FAKE_CSS)


class TocTests(Case):
    def project(self, front):
        (self.deck / "_presentation.md").write_text(
            "---\nremarp: true\ntitle: T\n" + front + "---\n", encoding="utf-8")
        self.write_deck(name="01-intro.md")
        code, out, err = self.build(self.deck)
        self.assertEqual(code, 0, err)
        return (out / "toc.html").read_text()

    def test_toc_background_follows_theme_tokens(self):
        self.assertIn("background: var(--bg-primary)", self.project(""))

    def test_toc_uses_theme_override_mode_and_preset(self):
        self.make_theme()
        toc = self.project("theme:\n  name: fake-brand\n  mode: dark\n  preset: paper\n")
        self.assertIn('href="./common/pptx-theme/theme-override.css"', toc)
        self.assertLess(toc.index("./common/theme.css"), toc.index("theme-override.css"))
        self.assertIn('<body class="theme-dark preset-paper">', toc)


class CoverEndingClassTests(Case):
    BODY = ("@type: cover\n@background: ../common/pptx-theme/images/mark.svg\n\n"
            "# Title\n\nSub\n\nSpeaker\nRole\nOrg" + "\n\n---\n@type: thankyou\n\n## Thanks\n")

    def html(self, body):
        code, out, err = self.build(self.write_deck(body=body))
        self.assertEqual(code, 0, err)
        return (out / "default.html").read_text()

    def test_cover_and_ending_use_classes_not_typography_styles(self):
        for body in (self.BODY, self.BODY.replace("@background: ../common/pptx-theme/images/mark.svg\n", "")):
            html = self.html(body)
            deck = html[html.index('class="slide-deck'):html.index("<script")]
            for cls in ("rp-cover-title", "rp-cover-subtitle", "rp-cover-speaker",
                        "rp-ending-title", "rp-ending-actions"):
                self.assertIn(cls, deck)
            self.assertNotIn("font-size", deck)
            self.assertNotIn("color:#fff", deck)
            self.assertNotIn("text-decoration:none", deck)

    def test_cover_keeps_background_inline_for_existing_theme_selectors(self):
        self.assertIn("style=\"background:url('./common/pptx-theme/images/mark.svg')", self.html(self.BODY))


    def test_cover_and_ending_rules_reach_sidebar_thumbnails(self):
        # The sidebar clones a slide's children into .sidebar-thumb-content, not into .slide.
        css = (SCRIPT.parents[1] / "assets/theme.css").read_text(encoding="utf-8")
        block = css[css.index("/* --- Cover and ending slides"):]
        block = block[block.index("*/") + 2:]
        rules = [r.split("{")[0].strip() for r in block.split("}") if "{" in r]
        self.assertTrue(rules)
        for rule in rules:
            for selector in rule.replace(":is(.slide, .sidebar-thumb-content)", "@").split(","):
                self.assertTrue(selector.strip().startswith("@ "), rule)


class CompilerClassCollisionTests(unittest.TestCase):
    def test_shared_rules_do_not_take_over_the_example_deck_classes(self):
        skill = SCRIPT.parent.parent
        deck = (skill / "assets" / "example-deck" / "index.html").read_text(encoding="utf-8")
        local = set(re.findall(r"^\s*\.((?:cover|ending)[a-z-]*)\s*\{", deck, re.M))
        self.assertIn("cover-title", local)
        shared = (skill / "assets" / "theme.css").read_text(encoding="utf-8")
        shared = set(re.findall(r"\.((?:cover|ending)[a-z-]*)", shared))
        self.assertEqual(shared & local, set())
        self.assertNotIn("ending", shared)


class StaticHtmlRuleTests(Case):
    def rules(self, block):
        path = self.write_deck(body="## T\n\n:::html\n" + block + "\n:::" + NOTES)
        with patch("sys.stdout"):
            return [f["rule"] for f in remarp.validate_presentation(path)]

    def test_static_card_grid_is_not_reported(self):
        cards = '<div class="g3">' + '<div class="cd"><h3>A</h3><p>x → y</p></div>' * 3 + "</div>"
        self.assertNotIn("STATIC_HTML", self.rules(cards))

    def test_ordered_content_without_fragments_is_reported(self):
        box = '<div class="box">A</div>'
        cases = {
            "arrow separators": f'<div class="row">{box}<div>→</div>{box}</div>',
            "entity arrows": f'<div class="row">{box}<span>&rarr;</span>{box}</div>',
            "flow class": f'<div class="flow-h">{box}{box}{box}</div>',
            "step class": '<div class="row">' + '<div class="step">A</div>' * 3 + "</div>",
            "timeline class": f'<div class="timeline">{box}{box}{box}</div>',
            "ordered list": f'<div><div><ol><li>a</li></ol></div>{box}</div>',
            "numbered steps": "".join(f"<div>Step {n}</div>" for n in (1, 2, 3)),
            "korean steps": "".join(f"<div>{n}단계</div>" for n in (1, 2, 3)),
        }
        for label, block in cases.items():
            with self.subTest(label):
                self.assertIn("STATIC_HTML", self.rules(block))

    def test_ordered_content_with_fragments_passes(self):
        block = '<div class="flow-h">' + '<div class="fragment" data-fragment-index="1">A</div>' * 3 + "</div>"
        self.assertNotIn("STATIC_HTML", self.rules(block))


class ThemeCoverTests(Case):
    FRONT = "theme:\n  name: fake-brand\n"
    BODY = "@type: cover\n\n# Title\n\nSub"

    def html(self, body, manifest, front=None):
        if not (self.library / "fake-brand").exists():
            self.make_theme(manifest=manifest)
        code, out, err = self.build(self.write_deck(self.FRONT, body))
        self.assertEqual(code, 0, err)
        return (out / "default.html").read_text()

    def test_theme_cover_background_applies_when_the_cover_has_none(self):
        html = self.html(self.BODY, {"cover_background": "mark.svg"})
        self.assertIn("url('./common/pptx-theme/images/mark.svg')", html)
        self.assertNotIn("rp-cover-title rp-cover-plain", html)

    def test_slide_background_wins_over_theme_cover(self):
        body = self.BODY.replace("cover\n", "cover\n@background: ./own.png\n")
        html = self.html(body, {"cover_background": "mark.svg"})
        self.assertIn("url('./own.png')", html)
        self.assertNotIn("images/mark.svg')", html)

    def test_project_build_uses_theme_cover(self):
        self.make_theme(manifest={"cover_background": "mark.svg"})
        (self.deck / "_presentation.md").write_text(
            "---\nremarp: true\n" + self.FRONT + "---\n", encoding="utf-8")
        self.write_deck(name="01-intro.md", body=self.BODY)
        code, out, err = self.build(self.deck)
        self.assertEqual(code, 0, err)
        for page in ("index.html", "01-intro.html"):
            self.assertIn("images/mark.svg')", (out / page).read_text(), page)


class BundledThemeTests(unittest.TestCase):
    """The themes shipped with the skill, built the way a fresh install sees them."""

    THEMES = SCRIPT.parents[1] / "themes"

    def test_aws_2026_builds_by_name_with_an_empty_home(self):
        with tempfile.TemporaryDirectory(prefix="remarp-bundled-") as temp:
            root = Path(temp)
            deck = root / "deck.md"
            deck.write_text("---\nremarp: true\ntheme:\n  name: aws-2026\n---\n\n"
                            "@type: cover\n\n# Title\n\nSub\n", encoding="utf-8")
            with patch.dict(os.environ, {"REMARP_THEME_PATH": "", "HOME": temp}), patch("sys.stdout"):
                self.assertIn(remarp.main(["build", str(deck), "-o", str(root / "out")]), (0, None))
            out = root / "out"
            html = (out / "default.html").read_text(encoding="utf-8")
            self.assertIn("images/cover-2026.svg')", html)
            self.assertIn("--slide-width: 1920px", html)
            theme = out / "common" / "pptx-theme"
            css = (theme / "theme-override.css").read_text(encoding="utf-8")
            refs = re.findall(r"url\(([^)'\"]+)\)", css)
            self.assertTrue(refs)
            for ref in refs:
                self.assertTrue((theme / ref).is_file(), ref)

    def test_bundled_theme_holds_only_build_material(self):
        theme = self.THEMES / "aws-2026"
        files = sorted(p.relative_to(theme).as_posix() for p in theme.rglob("*") if p.is_file())
        self.assertEqual(files, [
            "fonts/OFL.txt", "fonts/Pretendard-Medium.woff2", "fonts/Pretendard-Regular.woff2",
            "fonts/Pretendard-SemiBold.woff2", "images/cover-2026.svg", "images/logo-dark.svg",
            "images/logo-light.png", "images/quote-2026.svg", "images/section-2026.svg",
            "images/thanks-2026.svg", "theme-manifest.json", "theme-override.css"])
        manifest = json.loads((theme / "theme-manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(sorted(manifest), ["colors", "cover_background", "deck_defaults",
                                            "footer_text", "logo_dark", "logos"])
        for name in files:
            if not name.endswith((".woff2", ".png")):
                text = (theme / name).read_text(encoding="utf-8").lower()
                self.assertNotIn("confidential", text, name)
                self.assertNotIn("/home/", text, name)


class SingleFileTests(Case):
    def test_index_block_marker_builds_only_index_html(self):
        deck = self.write_deck(body="<!-- block: index -->\n## One\n\ntext" + NOTES
                               + "\n---\n\n## Two\n\ntext" + NOTES)
        code, out, err = self.build(deck, self.deck)
        self.assertEqual(code, 0, err)
        self.assertEqual([p.name for p in out.glob("*.html")], ["index.html"])


if __name__ == "__main__":
    unittest.main()
