"""app/compile.py: the only Python left at run time, a thin wrapper around the plugin compiler."""
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "app"
EXAMPLE = Path(__file__).with_name("example.remarp.md")
NOTE = "발표자 전용 메모 🕒"


def run(*args, stdin=None):
    return subprocess.run([sys.executable, "-B", str(APP / "compile.py"), *args], input=stdin,
                          capture_output=True, text=True, timeout=120)


class Build(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.source, self.output = self.root / "source", self.root / "output"
        self.source.mkdir()
        self.output.mkdir()

    def test_build_strips_notes_from_html(self):
        (self.source / "deck.md").write_text(EXAMPLE.read_text(encoding="utf-8").replace("---\n", "---\nauthor: 박하늘\n", 1), encoding="utf-8")
        proc = run("build", str(self.source), str(self.output), "deck.md")
        self.assertEqual(proc.returncode, 0, proc.stderr[-800:])
        lines = proc.stdout.strip().splitlines()
        self.assertEqual(len(lines), 1, "stdout carries one JSON line; reports go to stderr")
        reply = json.loads(lines[0])
        self.assertEqual(reply["author"], "박하늘")
        self.assertEqual(reply["slides"][0]["notes"], NOTE)
        self.assertEqual([s["title"] for s in reply["slides"]], ["발표 리허설", "공유와 편집"])
        self.assertEqual(set(reply["slides"][0]), {"title", "body", "notes", "file", "span", "eol"})
        html = (self.output / reply["html"]).read_text()
        self.assertNotIn("발표자 전용 메모", html)
        self.assertNotIn("박하늘", html, "local author metadata stays out of the audience bundle")

    def test_build_failure_is_json_on_exit_1(self):
        (self.source / "deck.md").write_text(
            "---\nremarp: true\ntitle: x\ntheme:\n  source: ../x\n---\n\n## a\n")
        proc = run("build", str(self.source), str(self.output), "deck.md")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("error", json.loads(proc.stdout.strip().splitlines()[-1]))


class Discover(unittest.TestCase):
    def test_discover_lists_block_sources_with_the_compiler_rules(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            shutil.copy(EXAMPLE, folder / "02-second.md")
            shutil.copy(EXAMPLE, folder / "01-first.remarp.md")
            (folder / "_presentation.md").write_text("---\nremarp: true\n---\n")
            (folder / "notes.md").write_text("# plain markdown, not Remarp\n")
            proc = run("discover", str(folder))
            self.assertEqual(proc.returncode, 0, proc.stderr[-800:])
            names = json.loads(proc.stdout.strip().splitlines()[-1])["sources"]
            self.assertEqual(names, ["01-first.remarp.md", "02-second.md"])


class References(unittest.TestCase):
    def test_references_list_archify_spec_files_and_icon_maps(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / "deck.md").write_text(
                "---\nremarp: true\n---\n\n# 첫 장\n\n:::archify id=web icons=maps/icons.json\n"
                "specs/web.json\n:::\n\n---\n\n# 둘째 장\n\n:::archify id=inline icons=off\n"
                '{"components": []}\n:::\n', encoding="utf-8")
            done = run("references", str(folder), "deck.md")
            self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
            self.assertEqual(json.loads(done.stdout.splitlines()[-1]), {"files": ["maps/icons.json", "specs/web.json"]})

    def test_references_list_the_theme_folder_or_file_the_front_matter_names(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / "brand/img").mkdir(parents=True)
            (folder / "brand/theme-manifest.json").write_text("{}", encoding="utf-8")
            (folder / "brand/img/logo.png").write_bytes(b"png")
            (folder / "brand/.DS_Store").write_bytes(b"x")
            (folder / "corp.pptx").write_bytes(b"pptx")
            (folder / "deck.md").write_text("---\nremarp: true\ntheme:\n  source: brand\n---\n\n# 장\n",
                                            encoding="utf-8")
            (folder / "other.md").write_text("---\nremarp: true\ntheme:\n  source: corp.pptx\n"
                                             "pptx_theme: missing\n---\n\n# 장\n", encoding="utf-8")
            done = run("references", str(folder), "deck.md", "other.md")
            self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
            self.assertEqual(json.loads(done.stdout.splitlines()[-1]),
                             {"files": ["brand/img/logo.png", "brand/theme-manifest.json", "corp.pptx"]})

    def test_references_refuse_a_path_outside_the_folder(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / "deck.md").write_text("---\nremarp: true\n---\n\n# 장\n\n:::archify id=x\n../secret.json\n:::\n",
                                            encoding="utf-8")
            done = run("references", str(folder), "deck.md")
            self.assertEqual(done.returncode, 1)
            self.assertIn("error", json.loads(done.stdout.splitlines()[-1]))


class SpliceNotes(unittest.TestCase):
    def splice(self, source, notes):
        proc = run("splice-notes", stdin=json.dumps({"source": source, "notes": notes}))
        self.assertEqual(proc.returncode, 0, proc.stderr[-800:])
        return json.loads(proc.stdout.strip().splitlines()[-1])["source"]

    def test_splice_replaces_existing_notes(self):
        out = self.splice("## T\n\nbody\n\n:::notes\nold\n:::", "new")
        self.assertIn(":::notes\nnew\n:::", out)
        self.assertNotIn("old", out)
        self.assertTrue(out.startswith("## T\n\nbody"))

    def test_splice_ignores_notes_inside_code_fence(self):
        fenced = "## T\n\n```\n:::notes\nfake\n:::\n```"
        out = self.splice(fenced, "real")
        self.assertIn(fenced, out, "a notes block inside a code fence is slide content")
        self.assertTrue(out.endswith(":::notes\nreal\n:::"))

    def test_splice_with_empty_notes_removes_the_block(self):
        out = self.splice("## T\n\nbody\n\n:::notes\nold\n:::", "")
        self.assertNotIn(":::notes", out)
        self.assertIn("body", out)


class Hide(unittest.TestCase):
    def reply(self, command, request):
        proc = run(command, stdin=json.dumps(request))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr[-800:])
        return json.loads(proc.stdout)

    def source(self, text, hidden):
        return self.reply("hide-source", {"source": text, "hidden": hidden})["source"]

    def tag(self, text, hidden=True):
        return self.reply("hide-tag", {"tag": text, "hidden": hidden})["tag"]

    def test_the_directive_goes_with_the_slides_own_directives(self):
        for before, after in (
            ("## T\n\nbody", "@hidden: true\n\n## T\n\nbody"),
            ("@type: content\n@fit: off\n\n## T", "@type: content\n@fit: off\n@hidden: true\n\n## T"),
            ("@type: content\n@hidden: false\n## T", "@type: content\n@hidden: true\n## T"),
            ("---\n@type: content\n## T", "---\n@type: content\n@hidden: true\n## T"),
        ):
            self.assertEqual(self.source(before, True), after)
        self.assertEqual(self.source(after, False), "---\n@type: content\n## T")

    def test_a_directive_in_a_code_fence_is_content(self):
        text = "## T\n\n~~~md\n@hidden: true\n~~~"
        self.assertEqual(self.source(text, False), text)
        self.assertEqual(self.source(text, True), "@hidden: true\n\n" + text)

    def test_the_tag_keeps_its_other_bytes(self):
        tag = "<section  class='slide'\n data-x=\"a > data-hidden='1'\" data-rp-id=s1>"
        hidden = tag[:-1] + ' data-hidden="true">'
        self.assertEqual(self.tag(tag), hidden)
        self.assertEqual(self.tag(hidden), hidden)
        self.assertEqual(self.tag(hidden, False), tag)
        for form in ("data-hidden", "data-hidden=no", "DATA-HIDDEN = 'false'", 'data-hidden="true" data-hidden="false"'):
            self.assertEqual(self.tag(f'<div class="slide" {form} id="a">'), '<div class="slide" id="a" data-hidden="true">')
            self.assertEqual(self.tag(f'<div class="slide" {form}>', False), '<div class="slide">')


class SplitNotes(unittest.TestCase):
    def split(self, source):
        proc = run("split-notes", stdin=json.dumps({"source": source}))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr[-800:])
        return json.loads(proc.stdout.strip().splitlines()[-1])

    def test_split_takes_the_notes_block_out(self):
        out = self.split("## T\n\n- a {.click}\n\n:::notes\n하나↓\n:::\n")
        self.assertEqual(out["notes"], "하나↓")
        self.assertNotIn(":::notes", out["body"])
        self.assertIn("- a {.click}", out["body"])

    def test_split_keeps_a_notes_block_inside_a_code_fence(self):
        fenced = "## T\n\n```\n:::notes\nfake\n:::\n```\n"
        out = self.split(fenced)
        self.assertEqual(out["notes"], "")
        self.assertIn(fenced.strip(), out["body"])

    def test_split_without_notes_returns_the_source(self):
        out = self.split("## T\n\nbody\n")
        self.assertEqual(out, {"body": "## T\n\nbody\n", "notes": "", "stray": False})

    def test_split_flags_notes_markup_left_in_the_body(self):
        for source in ["## T\n\n- a\n\n:::notes\nA↓\nB↓",
                       "## T\n\n:::notes\nA↓\n:::\n\n:::notes\nB↓\n:::",
                       "## T\n\n:::notes\nA↓\n:::script\nx\n:::\nB↓\n:::",
                       "## T\n\n- a {.click}\n  :::notes\n  하나↓\n  :::\n",
                       "## T\n\n- a\n  :::notes\n하나↓\n:::\n",
                       "## T\n\n- a\n  :::notes\n  A↓\n  :::\n\n:::notes\nB↓\n:::\n"]:
            self.assertTrue(self.split(source)["stray"], source)

    def test_split_of_one_final_notes_block_is_not_stray(self):
        self.assertFalse(self.split("## T\n\n- a\n\n:::notes\nA↓\n:::\n")["stray"])


if __name__ == "__main__":
    unittest.main()
