"""The pre-publish check: seeded defects must surface and keep the score below the good band."""
import json
import shutil
import subprocess
import sys
import tempfile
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
# A shape the scanner must find. Built at runtime so the repository holds no key-shaped literal.
FAKE_KEY = "AKIA" + "Q7ZR" * 4


def slide(title, body=BODY, tag="section", extra=""):
    heading = f"<h2>{title}</h2>" if title else ""
    return f'<{tag} class="slide"{extra}>{heading}<div class="slide-body">{body}</div></{tag}>'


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

    def run_check(self, html, notes=None, count=None, public_notes=None, files=None, slides=None):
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
        result = self.run_check(html, files={"a.png": b"\x89PNG"})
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
        result = self.run_check(html, files={"images/ok.png": b"\x89PNG"})
        rules = self.rules(result)
        self.assertTrue({"broken_image", "remote_image", "missing_alt"} <= rules, rules)
        self.assertLess(result["score"], publish_check.GOOD)

    def test_relative_image_paths_resolve_from_the_page(self):
        (self.folder / "blocks").mkdir()
        (self.folder / "img").mkdir()
        (self.folder / "img" / "a.png").write_bytes(b"\x89PNG")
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

    def test_framework_files_are_not_scanned(self):
        result = self.run_check(self.good_deck(), files={"common/x.js": f"'{FAKE_KEY}'"})
        self.assertNotIn("aws_access_key", self.rules(result))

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
        html = "<html><body><main><p>스크롤 문서</p></main></body></html>"
        slides = [{"title": f"구간 {i}", "notes": NOTE, "text": "긴 설명 문장입니다. " * (90 if i == 0 else 5)}
                  for i in range(5)]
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

    def test_unscanned_files_are_a_warning(self):
        with mock.patch.object(publish_check, "SCAN_FILE_LIMIT", 100_000):
            result = self.run_check(self.good_deck(), files={"deck.js": "// " + "a" * 200_000})
        row = next(f for f in result["findings"] if f["rule"] == "unscanned")
        self.assertEqual(row["severity"], "warning")
        self.assertLess(next(c for c in result["categories"] if c["id"] == "sensitive")["score"], 20)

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
        (self.folder / "img" / "a.png").write_bytes(b"\x89PNG")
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
        html = "<html><body><main><p>스크롤 문서</p></main></body></html>"
        slides = [{"title": f"구간 {i}", "notes": NOTE, "text": "본문 " * 20} for i in range(5)]
        result = self.run_check(html, slides=slides)
        self.assertTrue(result["slides_from_app"])
        self.assertEqual(result["slides"], 5)

    def test_unreadable_structure_is_capped(self):
        html = "<html><body><main><p>스크롤 문서</p></main></body></html>"
        result = self.run_check(html, notes=False)
        self.assertTrue(result["partial"])
        self.assertIn("no_slides", self.rules(result))
        self.assertLessEqual(result["score"], publish_check.GOOD - 1)
        self.assertNotEqual(result["grade"], "good")

    def test_missing_folder_is_an_error(self):
        with self.assertRaises(ValueError):
            publish_check.check({"folder": str(self.folder / "nope")})

    def test_categories_sum_to_one_hundred(self):
        self.assertEqual(sum(publish_check.WEIGHTS.values()), 100)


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

    def test_bad_request_fails(self):
        proc = subprocess.run([sys.executable, "-B", str(APP / "compile.py"), "publish-check"],
                              input=json.dumps({"folder": str(self.root / "missing")}), capture_output=True,
                              text=True, timeout=120)
        self.assertNotEqual(proc.returncode, 0)


if __name__ == "__main__":
    unittest.main()
