"""Synthetic document imports, including an independent Chromium reference canvas."""
import base64
import os
import re
import sys
import tempfile
import unittest
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

ROOT = Path(__file__).resolve().parents[3]
COMPILER = ROOT / "plugins/aws-content-plugin/skills/reactive-presentation"
APP = ROOT / "tools/remarp-mac/app"
sys.path[:0] = [str(APP), str(COMPILER / "scripts")]

import document_html
import compile as tool  # noqa: E402
import rebuild
import rp_html

try:
    from playwright.sync_api import sync_playwright
except ImportError:
    sync_playwright = None


def presentation(path, extra="", media=b"GIF89a"):
    # 10 x 7.5 inches. The reference below is drawn at 96 dpi (960 x 720).
    ns = ('xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
          'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
          f'xmlns:r="{rebuild.REL[1:-1]}"')
    with ZipFile(path, "w") as z:
        z.writestr("ppt/presentation.xml", f"""<p:presentation {ns}>
          <p:sldIdLst><p:sldId r:id="b"/><p:sldId r:id="a"/></p:sldIdLst>
          <p:sldSz cx="9144000" cy="6858000"/></p:presentation>""")
        z.writestr("ppt/_rels/presentation.xml.rels", """<rels>
          <r Id="a" Target="slides/a.xml"/><r Id="b" Target="slides/b.xml"/></rels>""")
        z.writestr("ppt/slides/a.xml", f"""<p:sld {ns}><p:cSld><p:spTree>
          <p:sp><p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="9144000" cy="6858000"/></a:xfrm>
          <a:solidFill><a:srgbClr val="008844"/></a:solidFill></p:spPr>
          <p:txBody><a:p><a:r><a:t>Last</a:t></a:r></a:p></p:txBody></p:sp>
          </p:spTree></p:cSld></p:sld>""")
        z.writestr("ppt/slides/b.xml", f"""<p:sld {ns}><p:cSld><p:spTree>
          <p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr>
          <p:txBody><a:p><a:r><a:t>First &amp; &lt;script&gt;</a:t></a:r></a:p></p:txBody></p:sp>
          <p:grpSp><p:grpSpPr><a:xfrm>
          <a:off x="914400" y="1828800"/><a:ext cx="3657600" cy="1828800"/>
          <a:chOff x="457200" y="457200"/><a:chExt cx="1828800" cy="914400"/>
          </a:xfrm></p:grpSpPr>
          <p:sp><p:spPr><a:xfrm><a:off x="914400" y="457200"/><a:ext cx="914400" cy="914400"/></a:xfrm>
          <a:prstGeom prst="ellipse"/><a:solidFill><a:schemeClr val="accent1"/></a:solidFill>
          </p:spPr></p:sp></p:grpSp>{extra}</p:spTree></p:cSld></p:sld>""")
        z.writestr("ppt/slides/_rels/b.xml.rels", """<rels>
          <r Id="bg" Target="../slideLayouts/layout.xml"/><r Id="notes" Target="../notesSlides/n.xml"/>
          <r Id="img" Target="../media/picture.gif"/><r Id="other" TargetMode="External" Target="https://invalid.test/"/>
          </rels>""")
        z.writestr("ppt/media/picture.gif", media)
        z.writestr("ppt/slideLayouts/layout.xml", f"""<p:sldLayout {ns}><p:cSld><p:spTree>
          <p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr>
          <p:spPr><a:xfrm><a:off x="914400" y="457200"/><a:ext cx="7315200" cy="914400"/></a:xfrm></p:spPr>
          <p:txBody><a:bodyPr anchor="ctr"/><a:p><a:r><a:t>Prompt</a:t></a:r></a:p></p:txBody></p:sp>
          </p:spTree></p:cSld></p:sldLayout>""")
        z.writestr("ppt/slideLayouts/_rels/layout.xml.rels",
                   '<rels><r Id="master" Target="../slideMasters/master.xml"/></rels>')
        z.writestr("ppt/slideMasters/master.xml", f"""<p:sldMaster {ns}><p:cSld>
          <p:bg><p:bgPr><a:solidFill><a:srgbClr val="eef0f2"/></a:solidFill></p:bgPr></p:bg>
          <p:spTree><p:sp><p:spPr><a:xfrm><a:off x="0" y="6400800"/>
          <a:ext cx="9144000" cy="457200"/></a:xfrm>
          <a:solidFill><a:srgbClr val="112233"/></a:solidFill></p:spPr></p:sp></p:spTree>
          </p:cSld><p:txStyles><p:titleStyle><a:lvl1pPr algn="ctr"><a:defRPr sz="2400" b="1">
          <a:latin typeface="DejaVu Sans"/><a:solidFill><a:srgbClr val="123456"/></a:solidFill>
          </a:defRPr></a:lvl1pPr></p:titleStyle></p:txStyles></p:sldMaster>""")
        z.writestr("ppt/slideMasters/_rels/master.xml.rels",
                   '<rels><r Id="theme" Target="../theme/theme.xml"/></rels>')
        z.writestr("ppt/theme/theme.xml", f"""<a:theme {ns}><a:themeElements>
          <a:clrScheme><a:accent1><a:srgbClr val="ed4422"/></a:accent1></a:clrScheme>
          </a:themeElements></a:theme>""")
        z.writestr("ppt/notesSlides/n.xml", """<notes><sp><ph type="body"/>
          <p><t>Private &lt;/aside&gt;&lt;script&gt;</t></p></sp></notes>""")


def media_deck(path, pictures, distinct=False, slides=1, size=2_380_000):
    """`slides` slides on one layout and master; the first has `pictures` pictures of `size` bytes
    each, the same media part throughout or a different part per picture. The master's background
    (the only one, so every slide shows it) uses the first part."""
    ns = ('xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
          'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
          f'xmlns:r="{rebuild.REL[1:-1]}"')
    parts = range(pictures if distinct else 1)
    pics = "".join(f'<p:pic><p:nvPicPr><p:cNvPr id="{i + 2}" name="p{i}"/></p:nvPicPr>'
                   f'<p:blipFill><a:blip r:embed="m{i if distinct else 0}"/></p:blipFill>'
                   '<p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="914400" cy="914400"/></a:xfrm></p:spPr></p:pic>'
                   for i in range(pictures))
    background = ('<p:bg><p:bgPr><a:blipFill><a:blip r:embed="m0"/></a:blipFill></p:bgPr></p:bg>')
    with ZipFile(path, "w", compression=ZIP_DEFLATED) as z:
        ids = "".join(f'<p:sldId r:id="s{n}"/>' for n in range(slides))
        z.writestr("ppt/presentation.xml", f"""<p:presentation {ns}><p:sldIdLst>{ids}
          </p:sldIdLst><p:sldSz cx="9144000" cy="6858000"/></p:presentation>""")
        order = "".join(f'<r Id="s{n}" Target="slides/s{n}.xml"/>' for n in range(slides))
        z.writestr("ppt/_rels/presentation.xml.rels", f"<rels>{order}</rels>")
        links = "".join(f'<r Id="m{i}" Target="../media/m{i}.png"/>' for i in parts)
        for n in range(slides):
            z.writestr(f"ppt/slides/s{n}.xml", f'<p:sld {ns}><p:cSld><p:spTree>{pics if n == 0 else ""}'
                       '</p:spTree></p:cSld></p:sld>')
            z.writestr(f"ppt/slides/_rels/s{n}.xml.rels", f'<rels><r Id="l" Target="../slideLayouts/l.xml"/>{links}</rels>')
        z.writestr("ppt/slideLayouts/l.xml", f'<p:sldLayout {ns}><p:cSld><p:spTree/></p:cSld></p:sldLayout>')
        z.writestr("ppt/slideLayouts/_rels/l.xml.rels", '<rels><r Id="m" Target="../slideMasters/m.xml"/></rels>')
        z.writestr("ppt/slideMasters/m.xml", f'<p:sldMaster {ns}><p:cSld>{background}<p:spTree/></p:cSld></p:sldMaster>')
        z.writestr("ppt/slideMasters/_rels/m.xml.rels", '<rels><r Id="m0" Target="../media/m0.png"/></rels>')
        for i in parts:
            z.writestr(f"ppt/media/m{i}.png", b"\x89PNG\r\n\x1a\n" + i.to_bytes(4, "big") + bytes(size))


class DocumentHTML(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.path = self.root / "test.pptx"

    def render(self):
        return document_html.render({"pptx": str(self.path), "title": 'A "title" & </title>'})

    def test_order_inheritance_notes_and_ids(self):
        presentation(self.path)
        result = self.render()
        public = rebuild.v1(result)
        self.assertEqual(public["title"], 'A "title" & </title>')
        self.assertEqual(public["slides"][0]["title"], "First & <script>")
        self.assertIn("Last", public["slides"][1]["body"])
        self.assertEqual(public["slides"][0]["notes"], "Private </aside><script>")
        self.assertNotIn("Private", public["html"])
        self.assertNotIn("Prompt", public["html"])
        self.assertIn("font-size:48px", public["html"])
        self.assertIn("DejaVu Sans", public["html"])
        self.assertIn("background:#ed4422", public["html"])
        contract = rp_html.load_contract(COMPILER / "framework", "4.0")
        ids = [e.id for e in rp_html.scan(public["html"]) if rp_html.is_edit_unit(e, contract)]
        self.assertEqual(len(ids), len(set(ids)))
        for identifier in ids:
            self.assertRegex(identifier, contract["idPattern"])

    def test_images_table_and_notice(self):
        presentation(self.path, """<p:pic><p:blipFill><a:blip r:embed="img"/><a:srcRect l="50000"/></p:blipFill></p:pic>
          <p:pic><p:blipFill><a:blip r:link="other"/></p:blipFill></p:pic>
          <p:graphicFrame><a:graphic><a:graphicData><a:tbl><a:tblGrid><a:gridCol w="914400"/></a:tblGrid>
          <a:tr h="457200"><a:tc><a:txBody><a:p><a:r><a:rPr><a:latin typeface="bad';background:url(bad)"/>
          </a:rPr><a:t>Cell</a:t></a:r></a:p></a:txBody><a:tcPr><a:solidFill><a:srgbClr val="987654"/>
          </a:solidFill></a:tcPr></a:tc></a:tr></a:tbl></a:graphicData></a:graphic></p:graphicFrame>
          <p:graphicFrame><a:graphic><a:graphicData><a:chart/></a:graphicData></a:graphic></p:graphicFrame>""")
        result = self.render()
        self.assertEqual(list(result["assets"].values()), [base64.b64encode(b"GIF89a").decode()])
        self.assertIn(next(iter(result["assets"])), result["html"])
        for value in ["<td ", "Cell", "#987654", "left:-100%"]:
            self.assertIn(value, result["html"])
        self.assertNotIn("invalid.test", result["html"])
        self.assertNotIn("url(bad)", result["html"])
        self.assertIn("차트", result["notice"])
        self.assertIn("외부", result["notice"])

    def test_pdf_deduplication_and_limits(self):
        page = {"images": [base64.b64encode(b"\xff\xd8test").decode()], "lines": ["SECRET"],
                "width": 600, "height": 800}
        result = document_html.render({"pages": [page, page]})
        self.assertEqual(len(result["assets"]), 1)
        self.assertEqual(len(rebuild.v1(result)["slides"]), 2)
        self.assertEqual(result["html"].count("<img "), 2)
        self.assertIn("--slide-ratio-w:0.75", result["html"])
        self.assertIn("object-fit:contain", result["html"])
        self.assertNotIn("SECRET", result["html"])
        for pages in ([], [page] * 501, [dict(page, height=0)], [dict(page, images=["AAAA"])]):
            with self.assertRaises(ValueError):
                document_html.render({"pages": pages})

    def test_a_reused_picture_is_read_and_charged_once(self):
        # 44 uses of one 2.38 MB picture (about 105 MB if charged per use), plus the master
        # background with the same part: one asset, every use pointing at it.
        media_deck(self.path, 44)
        result = self.render()
        self.assertEqual(len(result["assets"]), 1)
        name = next(iter(result["assets"]))
        self.assertEqual(result["html"].count(f'src="{name}"'), 45)
        # The master background alone on 44 slides.
        media_deck(self.path, 0, slides=44)
        result = self.render()
        self.assertEqual(len(result["assets"]), 1)
        self.assertEqual(len(rebuild.v1(result)["slides"]), 44)
        self.assertEqual(result["html"].count(f'src="{next(iter(result["assets"]))}"'), 44)
        # As many different pictures of the same size still go over the limits.
        media_deck(self.path, 44, distinct=True)
        with self.assertRaisesRegex(ValueError, "한도|너무 큽니다"):
            self.render()

    def test_picture_alternative_text(self):
        presentation(self.path, """<p:pic><p:nvPicPr><p:cNvPr id="7" name="a" descr='Q1 "매출" &lt;b&gt; &amp; 성장'/>
          </p:nvPicPr><p:blipFill><a:blip r:embed="img"/></p:blipFill></p:pic>
          <p:pic><p:nvPicPr><p:cNvPr id="8" name="b" title="제목만"/></p:nvPicPr>
          <p:blipFill><a:blip r:embed="img"/></p:blipFill></p:pic>
          <p:pic><p:nvPicPr><p:cNvPr id="9" name="c" descr="장식 설명"><a:extLst><a:ext uri="{C183D7F6-B498-43B3-948B-1728B52AA6E4}">
          <adec:decorative xmlns:adec="http://schemas.microsoft.com/office/drawing/2017/decorative" val="1"/>
          </a:ext></a:extLst></p:cNvPr></p:nvPicPr><p:blipFill><a:blip r:embed="img"/></p:blipFill></p:pic>
          <p:sp><p:spPr><a:blipFill><a:blip r:embed="img"/></a:blipFill></p:spPr></p:sp>""")
        html = self.render()["html"]
        alts = re.findall(r'<img [^>]*alt="([^"]*)"', html)
        self.assertEqual(alts, ["Q1 &quot;매출&quot; &lt;b&gt; &amp; 성장", "제목만", "", ""])
        self.assertNotIn("장식 설명", html)

    def test_pdf_pages_are_named_without_their_text(self):
        jpeg = base64.b64encode(b"\xff\xd8test").decode()
        pages = [{"images": [jpeg], "lines": ["SECRET first"], "width": 960, "height": 540},
                 {"images": [jpeg], "lines": ["SECRET second"], "width": 960, "height": 540}]
        reply = tool.document({"title": "x.pdf", "pages": pages})
        self.assertEqual(re.findall(r'alt="([^"]*)"', reply["html"]), ["PDF 1페이지", "PDF 2페이지"])
        self.assertEqual([t["text"] for t in reply["document_text"].values()], ["SECRET first", "SECRET second"])
        public = reply["html"] + "".join(base64.b64decode(v).decode("latin-1") for v in reply["assets"].values())
        self.assertNotIn("SECRET", public)
        if sync_playwright is None:
            if os.environ.get("REMARP_REQUIRE_CHROMIUM") == "1":
                self.fail("Chromium check requires Playwright")
            self.skipTest("Chromium check requires Playwright")
        # The page text the assistance reads is empty, so the app falls back to the private text.
        (self.root / "_fw").symlink_to(COMPILER / "framework", target_is_directory=True)
        index = self.root / "index.html"
        index.write_text(reply["html"])
        with sync_playwright() as pw:
            try:
                browser = pw.chromium.launch()
            except Exception as exc:
                if os.environ.get("REMARP_REQUIRE_CHROMIUM") == "1":
                    raise
                self.skipTest(str(exc).splitlines()[0])
            page = browser.new_page()
            page.route("https://**/*", lambda route: route.abort())
            page.goto(index.as_uri())
            page.wait_for_function("window.Remarp && Remarp.deck && Remarp.deck.initialized")
            page.add_script_tag(path=str(APP / "compat.js"))
            self.assertEqual(page.evaluate("__remarpAssistText()"), [{"title": "", "text": ""}] * 2)
            self.assertNotIn("SECRET", page.content())
            browser.close()

    def test_a_malformed_number_is_refused_in_korean(self):
        for extra in ('<p:sp><p:spPr><a:xfrm><a:off x="1e3" y="0"/></a:xfrm></p:spPr></p:sp>',
                      '<p:sp><p:txBody><a:bodyPr lIns="wide"/><a:p><a:r><a:t>x</a:t></a:r></a:p></p:txBody></p:sp>',
                      '<p:sp><p:txBody><a:p><a:r><a:rPr sz="big"/><a:t>x</a:t></a:r></a:p></p:txBody></p:sp>'):
            presentation(self.path, extra)
            with self.assertRaisesRegex(ValueError, "^PPTX의 숫자 값을 읽을 수 없습니다.$", msg=extra):
                self.render()

    def test_rejects_unsafe_xml_and_invalid_image(self):
        with ZipFile(self.path, "w") as z:
            z.writestr("ppt/presentation.xml", '<!DOCTYPE x [<!ENTITY a "foo">]><x>&a;</x>')
        with self.assertRaisesRegex(ValueError, "XML"):
            self.render()
        presentation(self.path, '<p:pic><p:blipFill><a:blip r:embed="img"/></p:blipFill></p:pic>', b"<svg/>")
        with self.assertRaisesRegex(ValueError, "이미지"):
            self.render()

    def test_reference_pixels_resize_navigation(self):
        required = os.environ.get("REMARP_REQUIRE_CHROMIUM") == "1"
        if sync_playwright is None:
            if required:
                self.fail("Chromium visual check requires Playwright")
            self.skipTest("Chromium visual check requires Playwright")
        presentation(self.path)
        (self.root / "_fw").symlink_to(COMPILER / "framework", target_is_directory=True)
        index = self.root / "index.html"
        index.write_text(rebuild.v1(self.render())["html"])
        with sync_playwright() as pw:
            try:
                browser = pw.chromium.launch()
            except Exception as exc:
                if required:
                    raise
                self.skipTest(str(exc).splitlines()[0])
            page = browser.new_page(viewport={"width": 960, "height": 720})
            page.route("https://**/*", lambda route: route.abort())
            page.goto(index.as_uri())
            page.wait_for_function("Remarp.deck.initialized && Remarp.current().id === 's001'")
            page.evaluate("Remarp.deck.hideSidebar()")
            page.wait_for_selector(".slide.active h2")

            def painted_frame(target):
                # Visibility of the heading alone doesn't ensure Chromium has painted the
                # resized deck. Give both the deck and the independent reference a paint
                # after font layout before sampling their pixels.
                target.bring_to_front()
                target.evaluate("""async () => {
                    await document.fonts.ready
                    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
                }""")
                return target.screenshot(animations="disabled")

            actual = painted_frame(page)
            reference = browser.new_page(viewport={"width": 960, "height": 720})
            reference.set_content("""<body style="margin:0;background:#eef0f2">
                <div style="position:absolute;top:48px;width:960px;text-align:center;
                  font:bold 32px/96px 'DejaVu Sans';color:#123456">First &amp; &lt;script&gt;</div>
                <div style="position:absolute;top:192px;left:192px;width:192px;height:192px;
                  border-radius:50%;background:#ed4422"></div>
                <div style="position:absolute;top:672px;width:960px;height:48px;background:#112233"></div>""")
            reference.evaluate("""() => {
                window.pixels = async png => {
                    const img = new Image()
                    img.src = 'data:image/png;base64,' + png
                    await img.decode()
                    const canvas = document.createElement('canvas')
                    canvas.width = img.width
                    canvas.height = img.height
                    const ctx = canvas.getContext('2d')
                    ctx.drawImage(img, 0, 0)
                    return ctx.getImageData(0, 0, img.width, img.height).data
                }
            }""")
            images = [base64.b64encode(png).decode() for png in (actual, painted_frame(reference))]
            difference = reference.evaluate("""async images => {
                const [actual, expected] = await Promise.all(images.map(pixels))
                let changed = 0
                for (let i = 0; i < actual.length; i += 4) {
                    if ([0, 1, 2].some(k => Math.abs(actual[i+k] - expected[i+k]) >= 16)) changed++
                }
                return changed / (actual.length / 4)
            }""", images)
            self.assertLess(difference, 0.01)
            page.set_viewport_size({"width": 480, "height": 480})
            page.wait_for_function("Math.abs(document.querySelector('.slide-deck').getBoundingClientRect().width-480)<1")
            self.assertAlmostEqual(page.locator(".slide-deck").bounding_box()["height"], 360, delta=1)
            page.keyboard.press("ArrowRight")
            page.wait_for_function("Remarp.current().id === 's002' && !Remarp.deck.transitioning")
            page.keyboard.press("ArrowLeft")
            page.wait_for_function("Remarp.current().id === 's001'")
            # A portrait first page and a landscape second page share one deck canvas.
            pages = []
            for width, height in ((360, 480), (480, 360)):
                jpeg = reference.evaluate("""([width, height]) => {
                    const canvas = document.createElement('canvas')
                    canvas.width = width
                    canvas.height = height
                    const ctx = canvas.getContext('2d')
                    ctx.fillStyle = '#008844'
                    ctx.fillRect(0, 0, width, height)
                    return canvas.toDataURL('image/jpeg').split(',')[1]
                }""", [width, height])
                pages.append({"width": width, "height": height, "lines": ["OCR"],
                              "images": [jpeg]})
            result = document_html.render({"pages": pages})
            for name, data in result["assets"].items():
                asset = self.root / name
                asset.parent.mkdir(exist_ok=True)
                asset.write_bytes(base64.b64decode(data))
            pdf = self.root / "pdf.html"
            pdf.write_text(result["html"])
            page.goto(pdf.as_uri())
            page.evaluate("Remarp.deck.hideSidebar()")
            page.wait_for_selector(".slide.active img")
            self.assertAlmostEqual(page.locator(".slide-deck").bounding_box()["width"], 360, delta=1)
            page.keyboard.press("ArrowRight")
            page.wait_for_function("Remarp.current().id === 's002' && !Remarp.deck.transitioning")
            png = base64.b64encode(page.screenshot(animations="disabled")).decode()
            greens = reference.evaluate("""async png => {
                const data = await pixels(png)
                return [100, 110].map(y => data[(480 * y + 240) * 4 + 1])
            }""", png)
            self.assertEqual(greens[0], 255)
            self.assertAlmostEqual(greens[1], 136, delta=2)
            browser.close()


if __name__ == "__main__":
    unittest.main()
