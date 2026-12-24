"""The pre-publish check: seeded defects must surface and keep the score below the good band."""
import json
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "app"
sys.path.insert(0, str(APP))
import publish_check  # noqa: E402

EXAMPLE = Path(__file__).with_name("example.remarp.md")
V1 = Path(__file__).resolve().parents[3] / "tests/fixtures/remarp-v1/basic"
NOTE = "이 장에서는 핵심 개념을 한 문장으로 소개하고 다음 장으로 넘어갑니다."
BODY = "<ul><li>첫째 요점을 짧게 적습니다</li><li>둘째 요점도 짧게 적습니다</li><li>셋째 요점으로 마무리합니다</li></ul>"


def png(width=2, height=2):
    """A real RGB PNG the decode check accepts."""
    import struct
    import zlib

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
    rows = b"".join(b"\x00" + b"\x7f" * (width * 3) for _ in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


PNG = png()
# A shape the scanner must find. Built at runtime so the repository holds no key-shaped literal.
FAKE_KEY = "AKIA" + "Q7ZR" * 4


def slide(title, body=BODY, tag="section", extra=""):
    heading = f"<h2>{title}</h2>" if title else ""
    return f'<{tag} class="slide"{extra}>{heading}<div class="slide-body">{body}</div></{tag}>'


HIDDEN = ' data-hidden="true"'


def page(*slides, head=""):
    return (f'<!DOCTYPE html><html lang="ko"><head><meta charset="utf-8"><title>덱</title>{head}</head>'
            f'<body><div class="slide-deck">{"".join(slides)}</div>'
            '<script>const x = 1;</script></body></html>')


class Check(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = Path(self.tmp.name) / "public"
        self.folder.mkdir()

    def run_check(self, html, notes=None, count=None, public_notes=None, files=None, slides=None, render=None):
        (self.folder / "index.html").write_text(html, encoding="utf-8")
        for name, data in (files or {}).items():
            path = self.folder / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data if isinstance(data, bytes) else data.encode())
        request = {"folder": str(self.folder)}
        if public_notes is not None:
            request["public_notes"] = public_notes
        if slides is not None:
            request["slides"] = slides
        elif notes is not False:
            count = count if count is not None else html.count('class="slide"')
            request["slides"] = [{"title": "", "notes": NOTE if notes is None else notes[i], "text": ""}
                                 for i in range(count)]
        if render is None:
            # What the app's offscreen browser reports for a deck that shows every slide.
            shown = len(request.get("slides") or []) or html.count('class="slide"')
            render = {"measured": True, "total": shown, "visible": shown, "errors": 0}
        if render is not False:
            request["render"] = render
        result = publish_check.check(request)
        json.dumps(result)  # always serialisable
        return result

    def rules(self, result):
        return {f["rule"] for f in result["findings"]}

    def good_deck(self, count=6):
        return page(*(slide(f"요점 {i + 1}") for i in range(count)))

    def test_clean_deck_is_good_with_no_findings(self):
        result = self.run_check(self.good_deck())
        self.assertEqual(result["score"], 100)
        self.assertEqual(result["grade"], "good")
        self.assertEqual(result["findings"], [])
        self.assertEqual(result["slides"], 6)
        self.assertEqual(result["caps"], [])

    def test_hidden_slides_are_named_as_published_and_cost_nothing(self):
        html = page(*(slide(f"요점 {i + 1}", extra=HIDDEN if i in (1, 4) else "") for i in range(6)))
        result = self.run_check(html, count=6)
        self.assertEqual((result["score"], result["grade"], result["warnings"]), (100, "good", 0))
        notice, = result["findings"]
        self.assertEqual((notice["rule"], notice["severity"], notice["slides"]), ("hidden_slides", "info", [2, 5]))
        self.assertIn("자료를 열 수 있는 사람은 볼 수 있습니다", notice["message"])

    def test_one_empty_slide_is_reported_and_blocks_good(self):
        html = page(*(slide(f"요점 {i}") for i in range(5)), '<section class="slide"></section>')
        result = self.run_check(html)
        empty = [f for f in result["findings"] if f["rule"] == "empty_slide"]
        self.assertEqual(empty[0]["slides"], [6])
        self.assertLess(result["score"], publish_check.GOOD)
        self.assertEqual(result["grade"], "review")

    def test_image_only_slide_is_not_empty(self):
        html = page(*(slide(f"요점 {i}") for i in range(5)),
                    '<section class="slide"><img src="a.png" alt="구성도"></section>')
        result = self.run_check(html, files={"a.png": PNG})
        self.assertNotIn("empty_slide", self.rules(result))

    def test_missing_notes_everywhere_cannot_be_good(self):
        result = self.run_check(self.good_deck(), notes=[""] * 6)
        self.assertIn("missing_notes", self.rules(result))
        notes = next(c for c in result["categories"] if c["id"] == "notes")
        self.assertEqual(notes["score"], 0)
        self.assertLessEqual(result["score"], publish_check.GOOD - 1)
        self.assertNotEqual(result["grade"], "good")

    def test_one_missing_note_costs_but_stays_good(self):
        notes = [NOTE] * 9 + [""]
        result = self.run_check(self.good_deck(10), notes=notes)
        missing = next(f for f in result["findings"] if f["rule"] == "missing_notes")
        self.assertEqual(missing["slides"], [10])
        self.assertGreater(missing["deduction"], 0)
        self.assertLess(result["score"], 100)
        self.assertEqual(result["grade"], "good")

    def test_notes_inside_the_bundle_count(self):
        body = BODY + f'<aside class="notes">{NOTE}</aside>'
        result = self.run_check(page(*(slide(f"요점 {i}", body) for i in range(4))), notes=False)
        self.assertNotIn("missing_notes", self.rules(result))
        self.assertTrue(next(c for c in result["categories"] if c["id"] == "notes")["measured"])

    def test_unknown_notes_are_not_a_pass(self):
        result = self.run_check(self.good_deck(), notes=False)
        notes = next(c for c in result["categories"] if c["id"] == "notes")
        self.assertFalse(notes["measured"])
        self.assertIn("notes_unknown", self.rules(result))
        self.assertTrue(result["partial"])

    def test_wall_of_text_on_a_third_of_slides_cannot_be_good(self):
        wall = "<p>" + "이 문장은 슬라이드를 가득 채우는 긴 설명입니다. " * 40 + "</p>"
        html = page(*(slide(f"요점 {i}", wall if i % 3 == 0 else BODY) for i in range(6)))
        result = self.run_check(html)
        wall_rule = next(f for f in result["findings"] if f["rule"] == "wall_of_text")
        self.assertEqual(wall_rule["slides"], [1, 4])
        self.assertIn("추정", wall_rule["message"])
        self.assertLess(result["score"], publish_check.GOOD)

    def test_tab_panels_and_code_are_weighed_as_shown(self):
        pane = "<p>" + "가" * 300 + "</p>"
        tabs = "".join(f'<div class="tab-content">{pane}</div>' for _ in range(3))
        code = "<pre><code>" + "x = 1\n" * 120 + "</code></pre>"
        html = page(slide("탭", tabs), slide("코드", code), *(slide(f"요점 {i}") for i in range(4)))
        result = self.run_check(html)
        self.assertFalse({"wall_of_text", "dense_text"} & self.rules(result), result["findings"])

    def test_too_many_bullets(self):
        many = "<ul>" + "".join(f"<li>항목 {i}</li>" for i in range(12)) + "</ul>"
        result = self.run_check(page(slide("목록", many), *(slide(f"요점 {i}") for i in range(5))))
        self.assertEqual(next(f for f in result["findings"] if f["rule"] == "many_bullets")["slides"], [1])

    def test_broken_and_remote_images_and_missing_alt(self):
        body = ('<img src="images/missing.png" alt="없는 그림"><img src="https://cdn.example.net/a.png" alt="외부">'
                '<img src="images/ok.png">')
        html = page(slide("그림", body), *(slide(f"요점 {i}") for i in range(5)))
        result = self.run_check(html, files={"images/ok.png": PNG})
        rules = self.rules(result)
        self.assertTrue({"broken_image", "remote_image", "missing_alt"} <= rules, rules)
        self.assertLess(result["score"], publish_check.GOOD)

    def test_relative_image_paths_resolve_from_the_page(self):
        (self.folder / "blocks").mkdir()
        (self.folder / "img").mkdir()
        (self.folder / "img" / "a.png").write_bytes(PNG)
        (self.folder / "blocks" / "b.html").write_text(page(slide("블록", '<img src="../img/a.png" alt="a">')))
        result = self.run_check(self.good_deck(5))
        self.assertNotIn("broken_image", self.rules(result))
        self.assertEqual(result["slides"], 6)

    def test_aws_key_is_critical_and_masked(self):
        html = page(slide("설정", f"<pre><code>aws_access_key_id = {FAKE_KEY}</code></pre>"),
                    *(slide(f"요점 {i}") for i in range(5)))
        result = self.run_check(html)
        self.assertEqual(result["grade"], "risk")
        self.assertGreaterEqual(result["critical"], 1)
        self.assertEqual(next(c for c in result["categories"] if c["id"] == "sensitive")["score"], 0)
        self.assertLessEqual(result["score"], 80)
        self.assertNotIn(FAKE_KEY, json.dumps(result, ensure_ascii=False))
        self.assertNotIn(FAKE_KEY[4:], json.dumps(result, ensure_ascii=False))

    def test_key_in_a_script_file_is_found(self):
        result = self.run_check(self.good_deck(), files={"deck.js": f"const key = '{FAKE_KEY}';"})
        self.assertIn("aws_access_key", self.rules(result))

    def test_framework_folders_are_scanned_for_secrets(self):
        result = self.run_check(self.good_deck(), files={"common/data.js": f"'{FAKE_KEY}'"})
        self.assertIn("aws_access_key", self.rules(result))

    def test_documentation_examples_are_not_findings(self):
        # Documentation shapes, split so the repository's own secret scan sees no assignment.
        body = ("<p>" + "AKIA" + "IOSFODNN7EXAMPLE · contact@example.com · " + "pass" + "word: YOUR_PASSWORD · "
                "VPC 10.0.0.0/16 · arn:aws:iam::123456789012:role/demo · 010-1234-5678</p>")
        result = self.run_check(page(slide("예시", body), *(slide(f"요점 {i}") for i in range(5))))
        self.assertEqual([f for f in result["findings"] if f["category"] == "sensitive"], [])

    def test_password_is_critical_and_masked(self):
        secret = "Tq9" + "vLm2" + "zz"
        result = self.run_check(page(slide("접속", f"<p>비밀번호: {secret}</p>"), *(slide(f"요점 {i}") for i in range(5))))
        self.assertIn("password", self.rules(result))
        self.assertEqual(result["grade"], "risk")
        self.assertNotIn(secret, json.dumps(result, ensure_ascii=False))

    def test_personal_data_is_masked_and_consolidated(self):
        phone = "010-" + "3141" + "-5926"
        mail = "hong.gildong" + "@corp-mail.kr"
        rrn = "900101" + "-1234567"
        body = f"<p>{phone} · {mail} · {mail} · {rrn} · 서버 10.1.2.3</p>"
        result = self.run_check(page(slide("연락처", body), *(slide(f"요점 {i}") for i in range(5))))
        text = json.dumps(result, ensure_ascii=False)
        for value in (phone, mail, rrn, "10.1.2.3", "10.1.2"):
            self.assertNotIn(value, text)
        emails = [f for f in result["findings"] if f["rule"] == "email"]
        self.assertEqual(len(emails), 1)
        self.assertEqual(emails[0]["count"], 2)
        self.assertTrue({"phone", "rrn", "private_ip"} <= self.rules(result))
        self.assertNotEqual(result["grade"], "good")

    def test_notes_are_scanned_only_when_published(self):
        mail = "kim.cs" + "@corp-mail.kr"
        notes = [f"{NOTE} 문의 {mail}"] + [NOTE] * 5
        self.assertNotIn("email", self.rules(self.run_check(self.good_deck(), notes=notes)))
        self.assertIn("email", self.rules(self.run_check(self.good_deck(), public_notes=notes)))

    def test_password_policy_prose_is_not_a_leak(self):
        body = "<p>비밀번호: 영문+숫자 조합 · " + "pass" + "word: required · 암호: 매달변경</p>"
        result = self.run_check(page(slide("정책", body), *(slide(f"요점 {i}") for i in range(5))))
        self.assertNotIn("password", self.rules(result))

    def test_resident_number_shows_no_digits_and_distinct_numbers_stay_apart(self):
        first, second = "900101" + "-1234567", "851231" + "-2345678"
        result = self.run_check(page(slide("명단", f"<p>{first} · {second} · {first}</p>"),
                                     *(slide(f"요점 {i}") for i in range(5))))
        rows = [f for f in result["findings"] if f["rule"] == "rrn"]
        self.assertEqual(sorted(f["count"] for f in rows), [1, 2])
        text = json.dumps(result, ensure_ascii=False)
        self.assertNotIn("900101", text)
        self.assertNotIn("851231", text)

    def test_each_page_is_read_and_counted_once(self):
        arn = "arn:aws:iam::" + "210987654321" + ":role/ops"
        mail = "lee.ops" + "@corp-mail.kr"
        notes = f'<aside class="notes">{NOTE} {mail}</aside>'
        html = page(slide("역할", f"<p>{arn}</p>" + notes), *(slide(f"요점 {i}") for i in range(5)))
        result = self.run_check(html, notes=False)
        account = [f for f in result["findings"] if f["rule"] == "account_id"]
        emails = [f for f in result["findings"] if f["rule"] == "email"]
        self.assertEqual([f["count"] for f in account], [1])
        self.assertEqual([f["count"] for f in emails], [1])

    def test_scroll_page_text_from_the_app_is_measured_for_density(self):
        slides = [{"title": f"구간 {i}", "notes": NOTE, "text": "긴 설명 문장입니다. " * (90 if i == 0 else 5)}
                  for i in range(5)]
        html = "<html><body><main>" + "".join(f"<section><p>{s['text']}</p></section>" for s in slides) + "</main></body></html>"
        result = self.run_check(html, slides=slides)
        self.assertEqual(next(f for f in result["findings"] if f["rule"] == "wall_of_text")["slides"], [1])

    def test_self_closed_slide_ends_where_it_closes(self):
        html = page('<section class="slide"/>', *(slide(f"요점 {i}") for i in range(5)))
        result = self.run_check(html)
        self.assertEqual(result["slides"], 6)
        self.assertEqual(next(f for f in result["findings"] if f["rule"] == "empty_slide")["slides"], [1])
        self.assertNotIn("no_title", self.rules(result))

    def test_hidden_detail_bodies_do_not_count_but_hidden_slides_do(self):
        store = '<div class="rp-detail-store" hidden><section>' + "숨은 상세 설명입니다. " * 120 + "</section></div>"
        html = page(slide("상세", BODY + store), *(slide(f"요점 {i}", extra=" hidden") for i in range(5)))
        result = self.run_check(html)
        self.assertFalse({"wall_of_text", "dense_text", "empty_slide"} & self.rules(result), result["findings"])
        self.assertEqual(result["slides"], 6)

    def test_distinct_keys_with_one_shape_stay_apart(self):
        keys = ["AKIA" + "Q7ZR" * 4, "AKIA" + "Q7ZS" * 4]
        result = self.run_check(page(slide("키", f"<pre>{keys[0]} {keys[1]}</pre>"), *(slide(f"요점 {i}") for i in range(5))))
        self.assertEqual(len([f for f in result["findings"] if f["rule"] == "aws_access_key"]), 2)

    def test_private_ip_at_sentence_end(self):
        result = self.run_check(page(slide("서버", "<p>서버는 10.1.2.3.</p>"), *(slide(f"요점 {i}") for i in range(5))))
        self.assertIn("private_ip", self.rules(result))

    def test_empty_slide_list_leaves_notes_unmeasured(self):
        result = self.run_check(self.good_deck(), slides=[])
        self.assertFalse(next(c for c in result["categories"] if c["id"] == "notes")["measured"])

    def test_password_references_are_not_leaks(self):
        word = "pass" + "word"
        body = f"<p>{word}: ${{DB_PASSWORD}} · {word}: https://vault.internal/db · {word}: $DB_PASS</p>"
        result = self.run_check(page(slide("설정", body), *(slide(f"요점 {i}") for i in range(5))))
        self.assertNotIn("password", self.rules(result))

    def test_password_shape_reveals_no_characters_and_distinct_values_stay_apart(self):
        first, second = "Tq9" + "vLm2zz1", "Tq9" + "vLm2zz2"
        body = f"<p>비밀번호: {first} · 비밀번호: {second}</p>"
        result = self.run_check(page(slide("접속", body), *(slide(f"요점 {i}") for i in range(5))))
        rows = [f for f in result["findings"] if f["rule"] == "password"]
        self.assertEqual(len(rows), 2)
        self.assertNotIn("Tq9", json.dumps(result, ensure_ascii=False))

    def test_cipher_and_path_terms_are_not_passwords(self):
        body = "<p>대칭 암호: AES-256 · pwd: /home/ec2-user</p>"
        result = self.run_check(page(slide("암호화", body), *(slide(f"요점 {i}") for i in range(5))))
        self.assertNotIn("password", self.rules(result))

    def test_keys_in_published_notes_are_found(self):
        key = "AKIA" + "Q7ZR" * 4
        notes = [f"{NOTE} {key}"] + [NOTE] * 5
        result = self.run_check(self.good_deck(), notes=notes, public_notes=notes)
        self.assertIn("aws_access_key", self.rules(result))
        self.assertNotIn(key, json.dumps(result, ensure_ascii=False))

    def test_tokens_show_only_their_length(self):
        token = "ghp_" + "Zq7Yw3" * 7
        result = self.run_check(self.good_deck(), files={"deck.js": f"const t = '{token}';"})
        row = next(f for f in result["findings"] if f["rule"] == "github_token")
        self.assertIn("•••…(46자)", row["message"])
        self.assertNotIn("ghp_", row["message"])

    def test_own_hidden_image_is_not_counted(self):
        html = page(slide("그림", BODY + '<img hidden src="gone.png">'), *(slide(f"요점 {i}") for i in range(5)))
        result = self.run_check(html)
        self.assertFalse({"broken_image", "missing_alt"} & self.rules(result), result["findings"])

    def test_misaligned_app_notes_name_no_slides(self):
        result = self.run_check(self.good_deck(), notes=[""] * 4, count=4)
        row = next(f for f in result["findings"] if f["rule"] == "missing_notes")
        self.assertEqual(row["slides"], [])
        self.assertEqual(row["count"], 4)

    def test_distinct_phones_with_one_shape_stay_apart(self):
        numbers = ["010-" + "3141" + "-5926", "010-" + "2718" + "-2826"]
        result = self.run_check(page(slide("연락처", f"<p>{numbers[0]} · {numbers[1]}</p>"),
                                     *(slide(f"요점 {i}") for i in range(5))))
        self.assertEqual(len([f for f in result["findings"] if f["rule"] == "phone"]), 2)

    def test_secret_key_ending_in_a_symbol(self):
        name = "aws_secret_" + "access_key"
        value = "wJalrXUtnFEMIK7MDENGbPxRfiCYzz" + "Q7ZRQ7ZR/="
        result = self.run_check(self.good_deck(), files={"deck.js": f"{name} = '{value}'\n"})
        self.assertIn("aws_secret_key", self.rules(result))
        self.assertNotIn(value, json.dumps(result, ensure_ascii=False))

    def test_bootstrap_panes_inside_a_tab_content_are_separate(self):
        pane = "<p>" + "가" * 300 + "</p>"
        tabs = '<div class="tab-content">' + "".join(f'<div class="tab-pane">{pane}</div>' for _ in range(3)) + "</div>"
        result = self.run_check(page(slide("탭", tabs), *(slide(f"요점 {i}") for i in range(5))))
        self.assertFalse({"wall_of_text", "dense_text"} & self.rules(result), result["findings"])

    def test_email_right_after_hangul(self):
        address = "hong" + "@" + "corp.kr"
        result = self.run_check(page(slide("문의", f"<p>문의{address}로 연락</p>"), *(slide(f"요점 {i}") for i in range(5))))
        self.assertIn("email", self.rules(result))

    def test_real_key_containing_xxx_is_found(self):
        key = "AKIA" + "Q7XXXZR9" * 2
        result = self.run_check(self.good_deck(), files={"deck.js": f"const key = '{key}';"})
        self.assertIn("aws_access_key", self.rules(result))

    def test_account_id_in_published_notes(self):
        arn = "arn:aws:iam::" + "3141" + "59265358:role/x"
        notes = [f"{NOTE} {arn}"] + [NOTE] * 5
        result = self.run_check(self.good_deck(), notes=notes, public_notes=notes)
        self.assertIn("account_id", self.rules(result))

    def test_unscanned_files_earn_no_sensitive_points(self):
        with mock.patch.object(publish_check, "SCAN_FILE_LIMIT", 100_000):
            result = self.run_check(self.good_deck(), files={"deck.js": "// " + "a" * 200_000 + f"\n'{FAKE_KEY}'"})
        row = next(f for f in result["findings"] if f["rule"] == "unscanned")
        self.assertEqual(row["severity"], "warning")
        sensitive = next(c for c in result["categories"] if c["id"] == "sensitive")
        self.assertFalse(sensitive["measured"])
        self.assertIsNone(sensitive["score"])
        self.assertLessEqual(result["score"], 80)  # not scaled back up to 100
        self.assertNotEqual(result["grade"], "good")
        self.assertTrue(result["partial"])

    def test_notes_under_a_hidden_ancestor_count(self):
        body = BODY + f'<div hidden><aside class="notes">{NOTE}</aside></div>'
        result = self.run_check(page(*(slide(f"요점 {i}", body) for i in range(4))), notes=False)
        self.assertNotIn("missing_notes", self.rules(result))
        self.assertTrue(next(c for c in result["categories"] if c["id"] == "notes")["measured"])

    def test_panels_left_open_do_not_outlive_their_slide(self):
        pane = "<p>" + "가" * 300 + "</p>"
        # The inner pane is never closed before the slide ends.
        broken = '<section class="slide"><h2>탭</h2><div class="tab-content"><div class="tab-pane">' + pane + "</section>"
        # The next slide's text comes before any end tag that could close the stale panel.
        result = self.run_check(page(broken, slide("", "<p>" + "나" * 500 + "</p>"),
                                     *(slide(f"요점 {i}") for i in range(4))))
        dense = next(f for f in result["findings"] if f["rule"] == "dense_text")
        self.assertEqual(dense["slides"], [2])

    def test_one_key_in_two_files_names_both(self):
        result = self.run_check(self.good_deck(), files={"deck.js": f"'{FAKE_KEY}'", "data.json": f'"{FAKE_KEY}"'})
        row = next(f for f in result["findings"] if f["rule"] == "aws_access_key")
        self.assertEqual(row["count"], 2)
        self.assertIn("deck.js", row["message"])
        self.assertIn("data.json", row["message"])

    def test_root_relative_images_are_flagged(self):
        (self.folder / "img").mkdir()
        (self.folder / "img" / "a.png").write_bytes(PNG)
        html = page(slide("그림", BODY + '<img src="/img/a.png" alt="a">'), *(slide(f"요점 {i}") for i in range(5)))
        result = self.run_check(html)
        row = next(f for f in result["findings"] if f["rule"] == "root_image")
        self.assertEqual(row["slides"], [1])
        self.assertNotIn("broken_image", self.rules(result))

    def test_long_title(self):
        result = self.run_check(page(slide("가" * 70), *(slide(f"요점 {i}") for i in range(5))))
        self.assertIn("long_title", self.rules(result))

    def test_large_image_and_bundle(self):
        with mock.patch.object(publish_check, "LARGE_IMAGE", 1000), mock.patch.object(publish_check, "LARGE_BUNDLE", 2000):
            result = self.run_check(self.good_deck(), files={"img/big.png": b"\x89PNG" + b"0" * 3000})
        self.assertTrue({"large_image", "large_bundle"} <= self.rules(result), result["findings"])

    def test_private_key_and_tokens_are_critical_and_masked(self):
        values = {
            "private_key": "-----BEGIN RSA " + "PRIVATE KEY-----",
            "slack_token": "xox" + "b-" + "31415926535-8979323846",
            "ai_api_key": "sk-" + "ant-" + "Zq7Yw3Tx" * 5,
        }
        script = "\n".join(f"const v{i} = '{v}';" for i, v in enumerate(values.values()))
        result = self.run_check(self.good_deck(), files={"deck.js": script})
        rows = {f["rule"]: f for f in result["findings"]}
        for rule in values:
            self.assertEqual(rows[rule]["severity"], "critical", rule)
        dumped = json.dumps(result, ensure_ascii=False)
        self.assertNotIn(values["slack_token"], dumped)
        self.assertNotIn(values["ai_api_key"][7:], dumped)
        self.assertEqual(result["grade"], "risk")

    # --- C1: no matched value, nor eight characters of it, reaches the output ---
    def assertNoTrace(self, value, blob):
        value, blob = value.lower(), blob.lower()
        pieces = [value[i:i + 8] for i in range(len(value) - 7)] or [value]
        self.assertFalse([p for p in pieces if p in blob], "a piece of the matched value reached the output")

    def test_value_in_a_file_name_is_not_shown(self):
        result = self.run_check(self.good_deck(), files={f"{FAKE_KEY}.js": f"var k = '{FAKE_KEY}';"})
        row = next(f for f in result["findings"] if f["rule"] == "aws_access_key")
        self.assertIn("이름을 가린 파일(.js)", row["message"])
        self.assertNoTrace(FAKE_KEY, json.dumps(result, ensure_ascii=False))

    def test_value_in_a_folder_name_is_not_shown(self):
        result = self.run_check(self.good_deck(), files={f"{FAKE_KEY}/data.json": f'"{FAKE_KEY}"'})
        self.assertNoTrace(FAKE_KEY, json.dumps(result, ensure_ascii=False))

    def test_value_in_an_email_domain_is_not_shown(self):
        address = "hong@" + FAKE_KEY.lower() + ".kr"
        result = self.run_check(page(slide("연락", f"<p>{address} 문의</p>"), *(slide(f"요점 {i}") for i in range(5))))
        row = next(f for f in result["findings"] if f["rule"] == "email")
        self.assertEqual(row["message"].split(" · ")[1].split(" ")[0], "h***@•••.kr")
        self.assertNoTrace(FAKE_KEY, json.dumps(result, ensure_ascii=False))

    def test_plain_file_names_stay_readable(self):
        self.assertEqual(publish_check.place("blocks/deck-overview.js"), "blocks/deck-overview.js")
        self.assertEqual(publish_check.place("img/" + "Q7ZR" * 3 + "9.png"), "이름을 가린 파일(.png)")
        self.assertEqual(publish_check.place("홍길동_010-3141-5926.html"), "이름을 가린 파일(.html)")

    def test_scrub_replaces_any_message_that_repeats_a_value(self):
        value = "Zq7Yw3Tx" + "Pl9Kd2"
        result = {"findings": [{"category": "sensitive", "message": f"비밀번호 의심 · ({value[2:12]}.js)"},
                               {"category": "polish", "message": "제목이 긴 슬라이드 1장"}], "caps": []}
        publish_check.scrub(result, {value})
        self.assertNotIn(value[2:12], result["findings"][0]["message"])
        self.assertEqual(result["findings"][1]["message"], "제목이 긴 슬라이드 1장")

    def test_empty_or_missing_folder_is_refused(self):
        for request in ({}, {"folder": ""}, {"folder": "  "}, {"folder": None}, []):
            with self.assertRaises(publish_check.CheckError):
                publish_check.run_request(request)

    def test_errors_name_only_their_type(self):
        with mock.patch.object(publish_check, "check", side_effect=ValueError(f"bad {FAKE_KEY}")):
            with self.assertRaises(publish_check.CheckError) as caught:
                publish_check.run_request({"folder": str(self.folder)})
        self.assertNoTrace(FAKE_KEY, str(caught.exception))
        self.assertIn("ValueError", str(caught.exception))

    # --- C2: a deck that renders blank or broken is risk and scores low ---
    def test_blank_page_with_app_rows_is_risk(self):
        rows = [{"title": f"요점 {i}", "notes": NOTE, "text": "편집기에는 내용이 있습니다 " * 4} for i in range(8)]
        result = self.run_check("", slides=rows)
        self.assertIn("blank_page", self.rules(result))
        self.assertEqual(result["grade"], "risk")
        self.assertLessEqual(result["score"], publish_check.FATAL_CAP)
        self.assertFalse(result["slides_from_app"])

    def test_missing_index_is_risk(self):
        (self.folder / "deck.html").write_text(self.good_deck(), encoding="utf-8")
        result = publish_check.check({"folder": str(self.folder), "slides": [{"title": "", "notes": NOTE, "text": ""}] * 6})
        self.assertIn("blank_page", self.rules(result))
        self.assertLessEqual(result["score"], publish_check.FATAL_CAP)

    def test_missing_script_is_risk(self):
        head = '<script src="common/slide-framework.js"></script>'
        result = self.run_check(page(*(slide(f"요점 {i}") for i in range(6)), head=head))
        self.assertIn("missing_script", self.rules(result))
        self.assertEqual(result["grade"], "risk")
        self.assertLessEqual(result["score"], publish_check.FATAL_CAP)

    def test_present_script_and_stylesheet_are_fine(self):
        head = '<link rel="stylesheet" href="./common/theme.css"><script src="./common/slide-framework.js"></script>'
        result = self.run_check(page(*(slide(f"요점 {i}") for i in range(6)), head=head),
                                files={"common/theme.css": "body{}", "common/slide-framework.js": "1;"})
        self.assertEqual(result["score"], 100, result["findings"])

    def test_missing_stylesheet_is_risk(self):
        head = '<link rel="stylesheet" href="common/theme.css">'
        result = self.run_check(page(*(slide(f"요점 {i}") for i in range(6)), head=head))
        self.assertIn("missing_style", self.rules(result))
        self.assertLessEqual(result["score"], publish_check.FATAL_CAP)

    def test_script_only_page_earns_no_structure_points(self):
        rows = [{"title": "", "notes": NOTE, "text": "스크립트가 그리는 본문 " * 4} for _ in range(6)]
        result = self.run_check("<html><body><script src='app.js'></script></body></html>", slides=rows,
                                files={"app.js": "document.body.textContent = '안녕';"})
        self.assertIn("script_only", self.rules(result))
        self.assertIsNone(next(c for c in result["categories"] if c["id"] == "structure")["score"])
        self.assertLessEqual(result["score"], 60)
        self.assertNotEqual(result["grade"], "good")

    def test_mostly_empty_slides_are_a_blank_deck(self):
        html = page(*(['<section class="slide"></section>'] * 6), *(slide(f"요점 {i}") for i in range(4)))
        result = self.run_check(html)
        self.assertIn("blank_deck", self.rules(result))
        self.assertEqual(result["grade"], "risk")
        self.assertLessEqual(result["score"], publish_check.FATAL_CAP)

    # --- warnings of the independent review ---
    def test_key_right_before_hangul(self):
        result = self.run_check(page(slide("키", f"<p>키는 {FAKE_KEY}입니다</p>"), *(slide(f"요점 {i}") for i in range(5))))
        self.assertIn("aws_access_key", self.rules(result))

    def test_key_split_by_inline_tags(self):
        body = f"<p>{FAKE_KEY[:8]}<b>{FAKE_KEY[8:14]}</b><span>{FAKE_KEY[14:]}</span></p>"
        result = self.run_check(page(slide("키", body), *(slide(f"요점 {i}") for i in range(5))))
        row = next(f for f in result["findings"] if f["rule"] == "aws_access_key")
        self.assertEqual(row["count"], 1)

    def test_words_in_separate_blocks_do_not_join(self):
        body = f"<p>{FAKE_KEY[:8]}</p><p>{FAKE_KEY[8:]}</p>"
        result = self.run_check(page(slide("목록", body), *(slide(f"요점 {i}") for i in range(5))))
        self.assertNotIn("aws_access_key", self.rules(result))

    def test_length_rule_is_not_a_password(self):
        body = "<p>Password: 12-16 characters required</p><p>비밀번호: 8+ 자리</p>"
        result = self.run_check(page(slide("정책", body), *(slide(f"요점 {i}") for i in range(5))))
        self.assertNotIn("password", self.rules(result))

    def test_app_text_of_a_slideless_page_is_scanned(self):
        rows = [{"title": "", "notes": NOTE, "text": "접속 " + "pass" + "word: Qw3rty!9z"}] + \
               [{"title": "", "notes": NOTE, "text": "본문"}] * 5
        result = self.run_check("<html><body><script src='a.js'></script></body></html>", slides=rows,
                                files={"a.js": "1;"})
        self.assertIn("password", self.rules(result))

    def test_empty_and_missing_image_sources_are_broken(self):
        bodies = [BODY + '<img src="" alt="a">', BODY + '<img alt="a">', BODY + '<div style="background:url(img/gone.png)"></div>']
        result = self.run_check(page(*(slide(f"그림 {i}", b) for i, b in enumerate(bodies)), *(slide(f"요점 {i}") for i in range(3))))
        row = next(f for f in result["findings"] if f["rule"] == "broken_image")
        self.assertEqual(row["slides"], [1, 2, 3])

    def test_stylesheet_images_are_checked(self):
        head = '<link rel="stylesheet" href="deck.css">'
        result = self.run_check(page(*(slide(f"요점 {i}") for i in range(6)), head=head),
                                files={"deck.css": ".hero { background: url('img/hero.png'); }"})
        self.assertIn("broken_image", self.rules(result))

    def test_every_image_broken_cannot_reach_review(self):
        html = page(*(slide(f"그림 {i}", BODY + f'<img src="img/{i}.png" alt="a">') for i in range(10)))
        result = self.run_check(html)
        self.assertLess(result["score"], publish_check.REVIEW)
        self.assertEqual(result["grade"], "fix")

    def test_every_slide_a_wall_cannot_reach_review(self):
        html = page(*(slide(f"글 {i}", "<p>" + "가" * 1100 + "</p>") for i in range(6)))
        result = self.run_check(html)
        self.assertLess(result["score"], publish_check.REVIEW)

    def test_any_critical_stays_below_review(self):
        result = self.run_check(self.good_deck(), files={"deck.js": f"'{FAKE_KEY}'"})
        self.assertEqual(result["grade"], "risk")
        self.assertLess(result["score"], publish_check.REVIEW)

    def test_missing_alt_or_titles_are_not_a_failed_screen(self):
        bodies = [BODY + '<img src="img/a.png">' if i % 3 == 0 else BODY for i in range(9)]
        (self.folder / "img").mkdir()
        (self.folder / "img" / "a.png").write_bytes(PNG)
        result = self.run_check(page(*(slide(f"그림 {i}", b) for i, b in enumerate(bodies))))
        self.assertIn("missing_alt", self.rules(result))
        self.assertGreaterEqual(result["score"], publish_check.REVIEW)
        untitled = self.run_check(page(*(slide("") for _ in range(6))))
        self.assertIn("no_title", self.rules(untitled))
        self.assertGreaterEqual(untitled["score"], publish_check.REVIEW)

    def test_tightest_cap_comes_first(self):
        result = self.run_check(page(*(['<section class="slide"></section>'] * 6)))
        self.assertTrue(result["caps"][0].startswith("화면이 비거나 깨져"), result["caps"])

    def test_site_root_script_is_a_warning(self):
        head = '<script src="/assets/app.js"></script>'
        result = self.run_check(page(*(slide(f"요점 {i}") for i in range(6)), head=head))
        row = next(f for f in result["findings"] if f["rule"] == "root_resource")
        self.assertEqual(row["severity"], "warning")
        self.assertNotIn("missing_script", self.rules(result))

    def test_unmeasured_notes_are_not_scaled_up(self):
        result = self.run_check(self.good_deck(), notes=False)
        self.assertEqual(result["score"], 85)

    def test_todo_inside_code_is_content(self):
        body = BODY + "<pre><code># TODO: 이 주석을 찾아 봅니다</code></pre>"
        result = self.run_check(page(slide("주석 찾기", body), *(slide(f"요점 {i}") for i in range(5))))
        self.assertNotIn("placeholder", self.rules(result))

    def test_large_text_files_are_checked_quickly(self):
        # Library-like text that contains every pattern's hint, so each pattern really runs.
        lines = "var task-id = mask-x; // secret AKIA ghp_ xox sk- arn:aws PRIVATE KEY lorem\n" * 13000
        files = {f"lib{i}.js": lines for i in range(8)}  # about 8 MB
        start = time.monotonic()
        result = self.run_check(self.good_deck(), files=files)
        # Every file was searched (no time or size limit hit). The bound is loose for a loaded
        # runner: about 0.5 s here, several seconds before the hint pre-checks.
        self.assertFalse({"scan_timeout", "unscanned"} & self.rules(result))
        self.assertLess(time.monotonic() - start, 20.0)

    def test_placeholder_text_blocks_good(self):
        html = page(slide("요약", "<p>TODO: 수치 확인</p>"), *(slide(f"요점 {i}") for i in range(5)))
        result = self.run_check(html)
        self.assertIn("placeholder", self.rules(result))
        self.assertLess(result["score"], publish_check.GOOD)

    def test_identifiers_with_xxx_are_not_placeholders(self):
        html = page(slide("엔드포인트", "<pre><code>https://ws-xxx.example/api</code></pre>"),
                    *(slide(f"요점 {i}") for i in range(5)))
        self.assertNotIn("placeholder", self.rules(self.run_check(html)))

    def test_missing_titles(self):
        html = page(slide(""), slide(""), *(slide(f"요점 {i}") for i in range(4)))
        result = self.run_check(html)
        self.assertEqual(next(f for f in result["findings"] if f["rule"] == "no_title")["slides"], [1, 2])

    def test_thin_and_sparse_decks_are_not_good(self):
        html = page(slide("안녕하세요", "<p>시작</p>"), slide("끝", "<p>감사합니다</p>"))
        result = self.run_check(html)
        self.assertTrue({"thin_deck", "sparse_deck"} <= self.rules(result))
        self.assertLess(result["score"], publish_check.GOOD)

    def test_page_without_slides_uses_the_app_slides(self):
        slides = [{"title": f"구간 {i}", "notes": NOTE, "text": "본문 " * 20} for i in range(5)]
        html = "<html><body><main>" + "".join(f"<section><p>{s['text']}</p></section>" for s in slides) + "</main></body></html>"
        result = self.run_check(html, slides=slides)
        self.assertTrue(result["slides_from_app"])
        self.assertEqual(result["slides"], 5)

    def test_unreadable_structure_is_capped(self):
        html = "<html><body><main><p>스크롤 문서</p></main></body></html>"
        # The browser showed the page: the cap comes from the unread structure, not a blank screen.
        result = self.run_check(html, notes=False, render={"measured": True, "total": 1, "visible": 1})
        self.assertTrue(result["partial"])
        self.assertIn("no_slides", self.rules(result))
        self.assertFalse({"render_blank", "render_missing"} & self.rules(result))
        self.assertLessEqual(result["score"], publish_check.GOOD - 1)
        self.assertNotEqual(result["grade"], "good")

    def test_missing_folder_is_an_error(self):
        with self.assertRaises(ValueError):
            publish_check.check({"folder": str(self.folder / "nope")})

    def test_categories_sum_to_one_hundred(self):
        self.assertEqual(sum(publish_check.WEIGHTS.values()), 100)


    # --- the offscreen browser's measurement, empty resources and undecodable images ---
    def test_empty_script_file_is_risk(self):
        html = page(*(slide(f"요점 {i}") for i in range(6)),
                    head='<link rel="stylesheet" href="common/theme.css"><script src="common/slide-framework.js"></script>')
        result = self.run_check(html, files={"common/theme.css": "body{}", "common/slide-framework.js": b""})
        self.assertIn("empty_script", self.rules(result))
        self.assertEqual(result["grade"], "risk")
        self.assertLessEqual(result["score"], publish_check.FATAL_CAP)
        intact = self.run_check(html, files={"common/theme.css": "body{}", "common/slide-framework.js": "deck()"})
        self.assertFalse({"empty_script", "empty_style"} & self.rules(intact))
        self.assertEqual(intact["grade"], "good")

    def test_empty_style_file_is_a_warning_that_keeps_the_deck_from_good(self):
        html = page(*(slide(f"요점 {i}") for i in range(6)),
                    head='<link rel="stylesheet" href="common/theme.css"><script src="common/slide-framework.js"></script>')
        for empty in (" \n\t", b"", b"\xef\xbb\xbf"):
            result = self.run_check(html, files={"common/theme.css": empty, "common/slide-framework.js": "deck()"})
            found = [f for f in result["findings"] if f["rule"] == "empty_style"]
            self.assertEqual([f["severity"] for f in found], ["warning"])
            self.assertEqual(result["grade"], "review")
            self.assertLessEqual(result["score"], publish_check.GOOD - 1)
            self.assertGreater(result["score"], publish_check.FATAL_CAP)
            self.assertTrue(any("빈 스타일시트 파일" in cap for cap in result["caps"]))

    def test_empty_style_that_blanks_the_screen_is_still_risk(self):
        html = page(*(slide(f"요점 {i}") for i in range(6)),
                    head='<link rel="stylesheet" href="common/theme.css"><script src="common/slide-framework.js"></script>')
        files = {"common/theme.css": b"", "common/slide-framework.js": "deck()"}
        for render, rule in (({"measured": True, "total": 6, "visible": 0}, "render_blank"),
                             ({"measured": True, "total": 6, "visible": 2, "hidden": [2, 3, 4, 5]}, "render_missing")):
            result = self.run_check(html, files=files, render=render)
            self.assertTrue({"empty_style", rule} <= self.rules(result))
            self.assertEqual(result["grade"], "risk")
            self.assertLessEqual(result["score"], publish_check.FATAL_CAP)

    def test_images_that_do_not_decode_are_broken(self):
        truncated = PNG[:40] + PNG[-12:]  # header intact, pixels cut
        for data in (b"", b"\x89PNG", truncated, b"<html>not an image</html>"):
            files = {f"img/{i}.png": data for i in range(10)}
            html = page(*(slide(f"그림 {i}", BODY + f'<img src="img/{i}.png" alt="그림">') for i in range(10)))
            result = self.run_check(html, files=files)
            self.assertIn("broken_image", self.rules(result), data[:8])
            self.assertLess(result["score"], publish_check.REVIEW)
        jpeg = {"a.jpg": b"\xff\xd8\xff\xe0" + b"\x00" * 40}
        result = self.run_check(page(slide("사진", BODY + '<img src="a.jpg" alt="사진">'),
                                     *(slide(f"요점 {i}") for i in range(5))), files=jpeg)
        self.assertIn("broken_image", self.rules(result))
        healthy = self.run_check(page(*(slide(f"그림 {i}", BODY + '<img src="ok.png" alt="그림">') for i in range(6))),
                                 files={"ok.png": PNG})
        self.assertNotIn("broken_image", self.rules(healthy))

    def test_a_compressed_pixel_bomb_is_not_inflated(self):
        import struct
        import zlib

        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
        bomb = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 10, 10, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(b"\x00" * (64 << 20), 1)) + chunk(b"IEND", b""))
        path = self.folder / "bomb.png"
        path.write_bytes(bomb)
        inflate = zlib.decompressobj

        class Counting:
            def __init__(self):
                self.inner, self.limits = inflate(), []

            def decompress(self, data, limit=0):
                self.limits.append(limit)
                return self.inner.decompress(data, limit)
        made = []
        with mock.patch.object(publish_check.zlib, "decompressobj", lambda: made.append(Counting()) or made[-1]):
            self.assertFalse(publish_check.image_ok(path))
        self.assertEqual(made[0].limits, [10 * (10 * 3 + 1) + 1])

    def test_images_the_browser_could_not_show_are_broken(self):
        result = self.run_check(self.good_deck(), render={"measured": True, "total": 6, "visible": 6, "broken_images": 3})
        self.assertIn("broken_image", self.rules(result))
        self.assertLess(result["score"], publish_check.GOOD)

    def test_broken_images_of_both_kinds_are_counted_once_each(self):
        corrupt = "data:image/png;base64,iVBORw0KGgoAAAAN"  # a PNG signature, then nothing
        every = {"measured": True, "total": 10, "visible": 10, "broken_images": 10, "broken_slides": list(range(10))}
        def deck(sources):
            return page(*(slide(f"그림 {i}", BODY + f'<img src="{src}" alt="그림">') for i, src in enumerate(sources)))
        local = self.run_check(deck([f"img/{i}.png" for i in range(10)]),
                               files={f"img/{i}.png": b"" for i in range(10)}, render=every)
        inline = self.run_check(deck([corrupt] * 10), render=every)
        mixed = self.run_check(deck(["img/0.png"] + [corrupt] * 9), files={"img/0.png": b""}, render=every)
        for result in (local, inline, mixed):
            row = next(f for f in result["findings"] if f["rule"] == "broken_image")
            self.assertEqual(row["count"], 10, row)
            self.assertEqual(row["slides"], publish_check.slide_numbers(range(10)))
        self.assertEqual(local["score"], inline["score"])
        self.assertEqual(local["score"], mixed["score"])
        self.assertLess(mixed["score"], publish_check.REVIEW)

    def test_broken_images_the_browser_numbers_differently_take_the_larger_count(self):
        html = page(*(slide(f"그림 {i}", BODY + f'<img src="img/{i}.png" alt="그림">') for i in range(4)),
                    *(slide(f"요점 {i}") for i in range(6)))
        # The runtime lists 12 slides, this check 10: its numbers cannot be matched with these.
        result = self.run_check(html, files={f"img/{i}.png": b"" for i in range(4)},
                                render={"measured": True, "total": 12, "visible": 12, "broken_images": 6,
                                        "broken_slides": [0, 1, 2, 3, 4, 5]})
        row = next(f for f in result["findings"] if f["rule"] == "broken_image")
        self.assertEqual(row["count"], 6)
        self.assertEqual(row["slides"], [1, 2, 3, 4])

    def test_a_broken_image_outside_every_slide_is_one_place(self):
        result = self.run_check(self.good_deck(), render={"measured": True, "total": 6, "visible": 6, "broken_images": 2,
                                                          "broken_slides": [], "broken_outside": 1})
        row = next(f for f in result["findings"] if f["rule"] == "broken_image")
        self.assertEqual((row["count"], row["slides"]), (1, []))

    def test_an_unread_start_page_earns_no_page_points(self):
        rows = [{"title": f"요점 {i}", "notes": NOTE, "text": "본문 " * 20} for i in range(10)]
        with mock.patch.object(publish_check, "SCAN_FILE_LIMIT", 1000):
            result = self.run_check(" " * 2000, slides=rows)
        self.assertIn("entry_unscanned", self.rules(result))
        self.assertFalse(result["slides_from_app"])
        unmeasured = {c["id"] for c in result["categories"] if not c["measured"]}
        self.assertTrue({"structure", "density", "assets", "polish"} <= unmeasured, unmeasured)
        self.assertLess(result["score"], publish_check.REVIEW)

    def test_a_loading_page_does_not_borrow_the_app_slides(self):
        rows = [{"title": f"요점 {i}", "notes": NOTE, "text": "본문 " * 20} for i in range(10)]
        result = self.run_check("<html><body><p>Loading…</p></body></html>", slides=rows)
        self.assertIn("app_mismatch", self.rules(result))
        self.assertFalse(result["slides_from_app"])
        self.assertLess(result["score"], publish_check.GOOD)
        # The browser shows one block of the ten slides the app knows: far fewer, so risk.
        seen = self.run_check("<html><body><p>Loading…</p></body></html>", slides=rows,
                              render={"measured": True, "total": 0, "visible": 1})
        self.assertIn("render_missing", self.rules(seen))
        self.assertLessEqual(seen["score"], publish_check.FATAL_CAP)

    def test_a_deck_the_browser_shows_blank_is_risk(self):
        result = self.run_check(self.good_deck(), render={"measured": True, "total": 6, "visible": 0, "errors": 0})
        self.assertIn("render_blank", self.rules(result))
        self.assertEqual(result["grade"], "risk")
        self.assertLessEqual(result["score"], publish_check.FATAL_CAP)

    def test_far_fewer_slides_on_screen_is_risk_and_a_few_is_a_warning(self):
        far = self.run_check(self.good_deck(10), render={"measured": True, "total": 10, "visible": 3,
                                                         "hidden": [3, 4, 5, 6, 7, 8, 9]})
        finding = next(f for f in far["findings"] if f["rule"] == "render_missing")
        self.assertEqual(finding["slides"], [4, 5, 6, 7, 8, 9, 10])
        self.assertLessEqual(far["score"], publish_check.FATAL_CAP)
        few = self.run_check(self.good_deck(10), render={"measured": True, "total": 10, "visible": 9, "hidden": [9]})
        self.assertIn("render_partial", self.rules(few))
        self.assertLess(few["score"], publish_check.GOOD)
        self.assertGreater(few["score"], publish_check.FATAL_CAP)

    def test_render_hidden_numbers_ignore_booleans(self):
        result = self.run_check(self.good_deck(10), render={"measured": True, "total": 10, "visible": 3,
                                                            "hidden": [False, True, 5, "6", -1, 99]})
        self.assertEqual(next(f for f in result["findings"] if f["rule"] == "render_missing")["slides"], [6])

    def test_one_image_shown_on_many_slides_is_decoded_once(self):
        html = page(*(slide(f"그림 {i}", BODY + '<img src="shared.png" alt="그림">') for i in range(8)))
        calls = []
        real = publish_check.image_ok
        with mock.patch.object(publish_check, "image_ok", lambda path: calls.append(path) or real(path)):
            result = self.run_check(html, files={"shared.png": PNG})
        self.assertEqual(len(calls), 1)
        self.assertNotIn("broken_image", self.rules(result))

    def test_script_errors_keep_the_deck_from_good(self):
        result = self.run_check(self.good_deck(), render={"measured": True, "total": 6, "visible": 6, "errors": 2})
        self.assertIn("script_error", self.rules(result))
        self.assertLess(result["score"], publish_check.GOOD)

    def test_a_render_that_did_not_run_is_not_a_pass(self):
        for render in (False, {"measured": False, "reason": "timeout"}, {"measured": False, "reason": "<b>x</b>"},
                       {"measured": "yes", "visible": 6}):
            result = self.run_check(self.good_deck(), render=render)
            self.assertIn("render_unmeasured", self.rules(result))
            self.assertTrue(result["partial"])
            self.assertFalse(result["rendered"])
            self.assertLess(result["score"], publish_check.GOOD)
            self.assertFalse(any("<b>" in f["message"] for f in result["findings"]))
        timeout = self.run_check(self.good_deck(), render={"measured": False, "reason": "timeout"})
        self.assertIn("제한 시간", next(f for f in timeout["findings"] if f["rule"] == "render_unmeasured")["message"])
        clean = self.run_check(self.good_deck())
        self.assertTrue(clean["rendered"])
        self.assertEqual(clean["grade"], "good")

    def test_files_past_the_time_limit_are_unscanned(self):
        with mock.patch.object(publish_check, "SCAN_SECONDS", -1.0):
            result = self.run_check(self.good_deck(), files={"a.js": f"var k = '{FAKE_KEY}';", "b.css": "body{}"})
        self.assertIn("scan_timeout", self.rules(result))
        self.assertNotIn("aws_access_key", self.rules(result))
        self.assertFalse(next(c for c in result["categories"] if c["id"] == "sensitive")["measured"])
        self.assertLess(result["score"], publish_check.GOOD)
        # The page text is always searched.
        with mock.patch.object(publish_check, "SCAN_SECONDS", -1.0):
            inline = self.run_check(page(slide("키", f"<code>{FAKE_KEY}</code>"), *(slide(f"요점 {i}") for i in range(5))))
        self.assertIn("aws_access_key", self.rules(inline))


class Command(unittest.TestCase):
    """`compile.py publish-check` on bundles built the way the app builds them."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def call(self, request):
        proc = subprocess.run([sys.executable, "-B", str(APP / "compile.py"), "publish-check"],
                              input=json.dumps(request), capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 0, proc.stderr[-800:])
        lines = proc.stdout.strip().splitlines()
        self.assertEqual(len(lines), 1)
        return json.loads(lines[0])

    def test_built_example_deck(self):
        source, output = self.root / "source", self.root / "output"
        source.mkdir()
        output.mkdir()
        shutil.copy(EXAMPLE, source / "deck.md")
        proc = subprocess.run([sys.executable, "-B", str(APP / "compile.py"), "build", str(source), str(output), "deck.md"],
                              capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 0, proc.stderr[-800:])
        reply = json.loads(proc.stdout.strip().splitlines()[-1])
        public = self.root / "public"
        public.mkdir()
        shutil.copy(output / reply["html"], public / "index.html")
        shutil.copytree(output / "common", public / "common")
        slides = [{"title": s["title"], "notes": s["notes"], "text": ""} for s in reply["slides"]]
        result = self.call({"folder": str(public), "slides": slides})
        self.assertEqual(result["slides"], len(slides))
        self.assertIn("thin_deck", {f["rule"] for f in result["findings"]})
        self.assertNotEqual(result["grade"], "good")

    def test_v1_fixture_with_inline_notes(self):
        result = self.call({"folder": str(V1)})
        self.assertGreater(result["slides"], 0)
        self.assertTrue(next(c for c in result["categories"] if c["id"] == "notes")["measured"])

    def test_masked_value_never_reaches_stdout_or_stderr(self):
        public = self.root / "public"
        public.mkdir()
        (public / "index.html").write_text(page(*(slide(f"요점 {i}") for i in range(6))), encoding="utf-8")
        (public / f"{FAKE_KEY}.js").write_text(f"var k = '{FAKE_KEY}';", encoding="utf-8")
        proc = subprocess.run([sys.executable, "-B", str(APP / "compile.py"), "publish-check"],
                              input=json.dumps({"folder": str(public)}), capture_output=True, text=True, timeout=120)
        blob = proc.stdout + proc.stderr
        self.assertIn("aws_access_key", proc.stdout)
        self.assertFalse([FAKE_KEY[i:i + 8] for i in range(len(FAKE_KEY) - 7) if FAKE_KEY[i:i + 8] in blob])

    def test_built_deck_without_its_scripts_is_risk(self):
        source, output = self.root / "source", self.root / "output"
        source.mkdir()
        output.mkdir()
        shutil.copy(EXAMPLE, source / "deck.md")
        proc = subprocess.run([sys.executable, "-B", str(APP / "compile.py"), "build", str(source), str(output), "deck.md"],
                              capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 0, proc.stderr[-800:])
        reply = json.loads(proc.stdout.strip().splitlines()[-1])
        public = self.root / "public"
        public.mkdir()
        shutil.copy(output / reply["html"], public / "index.html")
        shutil.copytree(output / "common", public / "common")
        slides = [{"title": s["title"], "notes": s["notes"] or "노트", "text": ""} for s in reply["slides"]]
        intact = self.call({"folder": str(public), "slides": slides})
        self.assertFalse({"missing_script", "missing_style", "blank_page"} & {f["rule"] for f in intact["findings"]})
        for script in (public / "common").glob("*.js"):
            script.unlink()
        broken = self.call({"folder": str(public), "slides": slides})
        self.assertIn("missing_script", {f["rule"] for f in broken["findings"]})
        self.assertEqual(broken["grade"], "risk")
        self.assertLessEqual(broken["score"], 30)

    def test_built_deck_with_an_empty_runtime_is_risk(self):
        source, output = self.root / "source", self.root / "output"
        source.mkdir()
        output.mkdir()
        shutil.copy(EXAMPLE, source / "deck.md")
        proc = subprocess.run([sys.executable, "-B", str(APP / "compile.py"), "build", str(source), str(output), "deck.md"],
                              capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 0, proc.stderr[-800:])
        reply = json.loads(proc.stdout.strip().splitlines()[-1])
        public = self.root / "public"
        public.mkdir()
        shutil.copy(output / reply["html"], public / "index.html")
        shutil.copytree(output / "common", public / "common")
        slides = [{"title": s["title"], "notes": s["notes"] or "노트", "text": ""} for s in reply["slides"]]
        scripts = sorted((public / "common").glob("*.js"))
        self.assertTrue(scripts)
        scripts[0].write_bytes(b"")
        result = self.call({"folder": str(public), "slides": slides})
        self.assertIn("empty_script", {f["rule"] for f in result["findings"]})
        self.assertEqual(result["grade"], "risk")
        self.assertLessEqual(result["score"], 30)

    def test_bad_request_fails(self):
        proc = subprocess.run([sys.executable, "-B", str(APP / "compile.py"), "publish-check"],
                              input=json.dumps({"folder": str(self.root / "missing")}), capture_output=True,
                              text=True, timeout=120)
        self.assertNotEqual(proc.returncode, 0)


if __name__ == "__main__":
    unittest.main()
