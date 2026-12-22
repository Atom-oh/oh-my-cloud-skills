"""PPTX drawings: shapes, lines, effects, groups, pictures, charts, tables and text details.

Every deck here is written by the test itself. Hostile and oversized parts are covered too: a PPTX is
an untrusted file.
"""
import base64
import os
import re
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock
from zipfile import ZIP_DEFLATED, ZipFile

ROOT = Path(__file__).resolve().parents[3]
COMPILER = ROOT / "plugins/aws-content-plugin/skills/reactive-presentation"
APP = ROOT / "tools/remarp-mac/app"
sys.path[:0] = [str(APP), str(COMPILER / "scripts")]

import compile as tool  # noqa: E402
import document_html
import pptx_chart
import pptx_shapes
import rebuild
import rp_html
import svg_clean

try:
    from playwright.sync_api import sync_playwright
except ImportError:
    sync_playwright = None

NS = ('xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
      'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
      'xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" '
      'xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" '
      f'xmlns:r="{rebuild.REL[1:-1]}"')
# At this slide height (6858000 EMU for 1080 px) one CSS pixel is 6350 EMU.
PX = 6350
RED = '<a:solidFill><a:srgbClr val="FF0000"/></a:solidFill>'
BLUE = '<a:solidFill><a:srgbClr val="0000FF"/></a:solidFill>'
THEME = """<a:clrScheme><a:dk1><a:srgbClr val="101010"/></a:dk1><a:lt1><a:srgbClr val="FEFEFE"/></a:lt1>
  <a:accent1><a:srgbClr val="112233"/></a:accent1><a:accent2><a:srgbClr val="445566"/></a:accent2></a:clrScheme>
  <a:fmtScheme><a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:fillStyleLst>
  <a:lnStyleLst><a:ln w="25400"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln></a:lnStyleLst>
  <a:effectStyleLst><a:effectStyle><a:effectLst><a:outerShdw blurRad="12700" dist="63500" dir="5400000">
  <a:schemeClr val="phClr"/></a:outerShdw></a:effectLst></a:effectStyle></a:effectStyleLst></a:fmtScheme>"""


def xfrm(x, y, w, h, attrs="", tag="a:xfrm"):
    return (f'<{tag} {attrs}><a:off x="{x * PX}" y="{y * PX}"/><a:ext cx="{w * PX}" cy="{h * PX}"/></{tag}>')


def words(text, run="", para="", body=""):
    return f'<p:txBody><a:bodyPr {body}/><a:p>{para}<a:r>{run}<a:t>{text}</a:t></a:r></a:p></p:txBody>'


def sp(geometry, paint=RED, text="", at=(0, 0, 200, 100), attrs="", style=""):
    if not geometry.startswith("<"):
        geometry = f'<a:prstGeom prst="{geometry}"/>'
    return f'<p:sp><p:spPr>{xfrm(*at, attrs)}{geometry}{paint}</p:spPr>{style}{text}</p:sp>'


def cxn(name, ends="", at=(0, 0, 200, 100), attrs=""):
    return (f'<p:cxnSp><p:spPr>{xfrm(*at, attrs)}<a:prstGeom prst="{name}"/><a:ln w="19050">{BLUE}{ends}</a:ln>'
            '</p:spPr></p:cxnSp>')


def frame(data, at=(0, 0, 400, 300)):
    return (f'<p:graphicFrame>{xfrm(*at, tag="p:xfrm")}<a:graphic><a:graphicData>{data}</a:graphicData></a:graphic>'
            '</p:graphicFrame>')


def pic(link="img", extra="", at=(0, 0, 200, 100)):
    return (f'<p:pic><p:nvPicPr><p:cNvPr id="3" name="n" descr="그림 설명"/></p:nvPicPr><p:blipFill>'
            f'<a:blip r:embed="{link}">{extra}</a:blip></p:blipFill><p:spPr>{xfrm(*at)}</p:spPr></p:pic>')


def series(values, name="", index=0, extra="", kinds=("c:cat", "c:val")):
    names = "".join(f'<c:pt idx="{i}"><c:v>항목{i}</c:v></c:pt>' for i in range(len(values)))
    points = "".join(f'<c:pt idx="{i}"><c:v>{v}</c:v></c:pt>' for i, v in enumerate(values) if v is not None)
    size = f'<c:ptCount val="{len(values)}"/>'
    return (f'<c:ser><c:idx val="{index}"/><c:tx><c:strRef><c:strCache><c:ptCount val="1"/><c:pt idx="0"><c:v>{name}'
            f'</c:v></c:pt></c:strCache></c:strRef></c:tx>{extra}<{kinds[0]}><c:strRef><c:strCache>{size}{names}'
            f'</c:strCache></c:strRef></{kinds[0]}><{kinds[1]}><c:numRef><c:numCache><c:formatCode>General</c:formatCode>'
            f'{size}{points}</c:numCache></c:numRef></{kinds[1]}></c:ser>')


def chart(groups, axes=None, extra=""):
    if axes is None:
        axes = ('<c:catAx><c:axId val="1"/></c:catAx><c:valAx><c:axId val="2"/><c:majorGridlines/></c:valAx>')
    return f'<c:chartSpace {NS}><c:chart><c:plotArea>{groups}{axes}</c:plotArea>{extra}</c:chart></c:chartSpace>'


AXES = '<c:axId val="1"/><c:axId val="2"/>'


class Fidelity(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.path = self.root / "deck.pptx"

    def deck(self, *slides, links=(), parts=None, theme=THEME):
        rels = "".join(f'<r Id="{key}" Target="{target}"/>' for key, target in dict(links).items())
        with ZipFile(self.path, "w", ZIP_DEFLATED) as z:
            order = "".join(f'<p:sldId r:id="s{i}"/>' for i in range(len(slides)))
            z.writestr("ppt/presentation.xml", f'<p:presentation {NS}><p:sldIdLst>{order}</p:sldIdLst>'
                       '<p:sldSz cx="12192000" cy="6858000"/></p:presentation>')
            z.writestr("ppt/_rels/presentation.xml.rels", "<rels>" + "".join(
                f'<r Id="s{i}" Target="slides/s{i}.xml"/>' for i in range(len(slides))) + "</rels>")
            for i, shapes in enumerate(slides):
                z.writestr(f"ppt/slides/s{i}.xml", f'<p:sld {NS}><p:cSld><p:spTree>{shapes}</p:spTree></p:cSld></p:sld>')
                z.writestr(f"ppt/slides/_rels/s{i}.xml.rels", f'<rels><r Id="l" Target="../slideLayouts/l.xml"/>{rels}</rels>')
            z.writestr("ppt/slideLayouts/l.xml", f'<p:sldLayout {NS}/>')
            z.writestr("ppt/slideLayouts/_rels/l.xml.rels", '<rels><r Id="m" Target="../slideMasters/m.xml"/></rels>')
            z.writestr("ppt/slideMasters/m.xml", f'<p:sldMaster {NS}/>')
            z.writestr("ppt/slideMasters/_rels/m.xml.rels", '<rels><r Id="t" Target="../theme/theme.xml"/></rels>')
            z.writestr("ppt/theme/theme.xml", f"<a:theme {NS}><a:themeElements>{theme}</a:themeElements></a:theme>")
            for name, data in (parts or {}).items():
                z.writestr(name, data)
        return document_html.render({"pptx": str(self.path), "title": "deck"})

    def draw(self, shapes, **parts):
        result = self.deck(shapes, **parts)
        return result["html"][result["html"].index("<section"):], result["notice"]

    # Shapes and lines

    def test_every_preset_draws_inside_a_sane_range(self):
        for name in pptx_shapes.PRESETS:
            for w, h in ((200, 100), (100, 200), (200, 0), (0, 100), (0, 0)):
                paths, rect = pptx_shapes.preset(None, name, w, h)
                self.assertTrue(paths, name)
                for path in paths:
                    self.assertTrue(path.d.startswith("M"), name)
                    self.assertNotRegex(path.d, "nan|inf", name)
                self.assertEqual(len(rect), 4, name)
        for name in ("hexagon", "chevron", "rightArrow", "round2SameRect", "can", "leftBrace", "bentConnector3",
                     "downArrowCallout", "flowChartPunchedTape"):
            for path in pptx_shapes.preset(None, name, 200, 100)[0]:
                for x, y in (point for run in path.points for point in run):
                    self.assertTrue(-0.01 <= x <= 200.01 and -0.01 <= y <= 100.01, (name, x, y))

    def test_presets_adjustments_and_unknown_names(self):
        html, notice = self.draw(sp("hexagon") + sp('<a:prstGeom prst="rightArrow"><a:avLst><a:gd name="adj1" '
                                                   'fmla="val 100000"/></a:avLst></a:prstGeom>'))
        self.assertEqual(html.count("<path "), 2)
        self.assertIn('fill="#FF0000"', html)
        self.assertIn("M0.00 0.00L150.00 0.00", html)  # a full-width shaft starts at the top edge
        self.assertNotIn("도형", notice)
        html, notice = self.draw(sp("gear9"))
        self.assertIn("background:#FF0000", html)
        self.assertIn("도형은 사각형으로 표시됩니다 (슬라이드 1)", notice)

    def test_freeform_paths_and_guides(self):
        html, notice = self.draw(sp("""<a:custGeom><a:avLst/><a:gdLst><a:gd name="half" fmla="*/ w 1 2"/></a:gdLst>
          <a:pathLst><a:path><a:moveTo><a:pt x="0" y="b"/></a:moveTo><a:lnTo><a:pt x="half" y="0"/></a:lnTo>
          <a:lnTo><a:pt x="r" y="b"/></a:lnTo><a:close/></a:path>
          <a:path w="100" h="100"><a:moveTo><a:pt x="0" y="50"/></a:moveTo>
          <a:arcTo wR="50" hR="50" stAng="10800000" swAng="10800000"/>
          <a:cubicBezTo><a:pt x="1" y="2"/><a:pt x="3" y="4"/><a:pt x="5" y="6"/></a:cubicBezTo></a:path>
          </a:pathLst></a:custGeom>"""))
        self.assertIn("M0.00 100.00L100.00 0.00L200.00 100.00Z", html)
        self.assertRegex(html, r"A100\.00 50\.00 0 0 1 100\.00 -?0\.00A100\.00 50\.00 0 0 1 200\.00 50\.00")
        self.assertIn("C2.00 2.00 6.00 4.00 10.00 6.00", html)
        self.assertNotIn("도형", notice)

    def test_connectors_bend_and_carry_arrowheads(self):
        ends = '<a:prstDash val="dash"/><a:headEnd type="oval"/><a:tailEnd type="triangle" w="lg" len="lg"/>'
        html, notice = self.draw(cxn("bentConnector3", ends))
        self.assertIn("M0.00 0.00L100.00 0.00L100.00 100.00L", html)
        self.assertRegex(html, r'stroke-dasharray="12\.0 9\.0"')
        self.assertEqual(html.count("<ellipse "), 1)
        # The line stops inside the head, whose tip touches the end point.
        self.assertIn('<path d="M200.00 100.00L185.00 107.50L185.00 92.50Z" fill="#0000FF"/>', html)
        self.assertIn("L191.00 100.00", html)
        self.assertNotIn("화살표", notice)
        curved, _ = self.draw(cxn("curvedConnector3"))
        self.assertIn("Q100.00 0.00 100.00 50.00", curved)

    def test_flips_mirror_the_shape_but_not_its_text(self):
        html, _ = self.draw(sp("rtTriangle", text=words("거울"), attrs='flipH="1"'))
        self.assertRegex(html, r"<svg [^>]*transform:scale\(-1,1\)")
        before = html[:html.index("거울")]
        self.assertNotIn("scale(-1", before[before.rindex("</svg>"):])
        upside, _ = self.draw(sp("rect", text=words("뒤집기"), attrs='flipV="1"'))
        self.assertIn("rotate(180deg)", upside[:upside.index("뒤집기")])
        group = (f'<p:grpSp><p:grpSpPr>{xfrm(0, 0, 200, 100, chr(32) + "flipH=" + chr(34) + "1" + chr(34))}</p:grpSpPr>'
                 + sp("rect", text=words("그룹")) + "</p:grpSp>")
        html, _ = self.draw(group)
        # The group mirrors its children; the text wrapper mirrors back.
        self.assertEqual(html[:html.index("그룹")].count("scale(-1,1)"), 2)

    def test_a_group_scales_boxes_but_not_lines_or_letters(self):
        child = sp("hexagon", RED + f'<a:ln w="{2 * PX}">{BLUE}</a:ln>', words("글자", '<a:rPr sz="1000"/>'), at=(10, 10, 50, 20))
        html, _ = self.draw(f"""<p:grpSp><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="{400 * PX}" cy="{300 * PX}"/>
          <a:chOff x="0" y="0"/><a:chExt cx="{200 * PX}" cy="{100 * PX}"/></a:xfrm>{BLUE}</p:grpSpPr>
          {child}{sp("rect", "<a:grpFill/>", at=(100, 0, 10, 10))}</p:grpSp>""")
        self.assertIn("left:20px;top:30px;width:100px;height:60px", html)
        self.assertIn('stroke-width="2.00"', html)
        self.assertIn("font-size:20px", html)
        self.assertIn("background:#0000FF", html)  # the child's fill comes from its group
        self.assertNotIn("scale(", html)

    # Fills and effects

    def test_gradients_and_shadows(self):
        stops = ('<a:gsLst><a:gs pos="100000"><a:srgbClr val="00FF00"/></a:gs><a:gs pos="0"><a:srgbClr val="FF0000"/>'
                 '</a:gs></a:gsLst>')
        gradient = f'<a:gradFill>{stops}<a:lin ang="5400000"/></a:gradFill>'
        html, notice = self.draw(sp("rect", gradient) + sp("hexagon", gradient) + sp("chevron", gradient))
        self.assertIn("background:linear-gradient(180deg,#FF0000 0%,#00FF00 100%)", html)
        self.assertIn('x1="0.500" y1="0.000" x2="0.500" y2="1.000"', html)
        names = re.findall(r'<linearGradient id="([^"]+)"', html)
        self.assertEqual(len(set(names)), 2)
        for name in names:
            self.assertIn(f'fill="url(#{name})"', html)
        self.assertNotIn("그라데이션", notice)
        mirrored, _ = self.draw(sp("rect", gradient, attrs='flipH="1"'))
        self.assertIn("transform:scale(-1,1)", mirrored)
        self.assertNotIn("background:linear-gradient", mirrored)
        html, notice = self.draw(sp("hexagon", f'<a:gradFill>{stops}<a:path path="circle"/></a:gradFill>'))
        self.assertIn("<radialGradient", html)
        self.assertIn("그라데이션", notice)
        shadow = '<a:effectLst><a:outerShdw blurRad="25400" dist="63500" dir="0"><a:srgbClr val="000000"/></a:outerShdw></a:effectLst>'
        html, notice = self.draw(sp("rect", RED + shadow))
        self.assertIn("filter:drop-shadow(10.0px 0.0px 2.0px #000000)", html)
        self.assertNotIn("효과", notice)
        themed = '<p:style><a:effectRef idx="1"><a:schemeClr val="accent1"/></a:effectRef></p:style>'
        self.assertIn("drop-shadow(0.0px 10.0px 1.0px #112233)", self.draw(sp("rect", RED, style=themed))[0])
        html, notice = self.draw(sp("rect", RED + '<a:effectLst><a:glow rad="1"/></a:effectLst>'))
        self.assertIn("네온", notice)

    # Text

    def test_caps_spacing_strike_and_symbols(self):
        html, _ = self.draw(sp("rect", text=words("Overview", '<a:rPr cap="all" spc="300" strike="sngStrike" u="sng"/>')))
        self.assertIn(">Overview<", html)
        self.assertIn("text-transform:uppercase", html)
        self.assertIn("letter-spacing:6px", html)
        self.assertIn("text-decoration:underline line-through", html)
        html, _ = self.draw(sp("rect", text=words("\uf0e0 A \uf0fc", '<a:rPr><a:sym typeface="Wingdings"/></a:rPr>')))
        self.assertIn("→ A ✓", html)

    def test_the_space_before_the_first_paragraph_is_ignored(self):
        space = '<a:pPr><a:spcBef><a:spcPts val="1000"/></a:spcBef></a:pPr>'
        one = f'<a:p>{space}<a:r><a:t>x</a:t></a:r></a:p>'
        html, _ = self.draw(sp("rect", text=f'<p:txBody><a:bodyPr/>{one}{one}</p:txBody>'))
        first, second = re.findall(r'<p [^>]*style="([^"]*)"', html)
        self.assertNotIn("margin-top", first)
        self.assertIn("margin-top:20px", second)

    def test_raised_text_links_and_fixed_width_fonts(self):
        html, _ = self.draw(sp("rect", text=words("2", '<a:rPr sz="1200" baseline="30000"/>')))
        self.assertIn('<span style="font-size:16px;', html)
        self.assertIn("position:relative;top:-7.2px;", html)
        html, _ = self.draw(sp("rect", text=words("2", '<a:rPr sz="1200" baseline="-25000"/>')))
        self.assertIn("top:6px;", html)
        theme = THEME.replace("</a:clrScheme>", '<a:hlink><a:srgbClr val="0563C1"/></a:hlink></a:clrScheme>')
        own = '<a:extLst><a:ext uri="u"><h:hlinkClr xmlns:h="h" val="tx"/></a:ext></a:extLst>'
        for extra, color in (("", "#0563C1"), (own, "#FF0000")):
            run = f'<a:rPr>{RED}<a:hlinkClick r:id="x">{extra}</a:hlinkClick></a:rPr>'
            html, _ = self.draw(sp("rect", text=words("go", run)), theme=theme)
            self.assertRegex(html, color + r";text-decoration:underline;[^>]*>go<")
        html, _ = self.draw(sp("rect", text=words("ls", '<a:rPr><a:latin typeface="Consolas"/><a:ea typeface="Malgun Gothic"/></a:rPr>')))
        self.assertIn("font-family:'Consolas',Menlo,monospace,'Malgun Gothic',sans-serif", html)
        html, _ = self.draw(sp("rect", text=words("ls", '<a:rPr><a:latin typeface="D2Coding"/></a:rPr>')))
        self.assertIn("font-family:'D2Coding',sans-serif", html)

    def test_arrow_callouts_and_paper_shapes(self):
        paths, rect = pptx_shapes.preset(None, "rightArrowCallout", 200, 100)
        self.assertEqual([round(v, 1) for v in rect], [0, 0, 130, 100])
        self.assertIn("L200.00 50.00", paths[0].d)
        paths, rect = pptx_shapes.preset(None, "leftArrowCallout", 200, 100)
        self.assertEqual([round(v, 1) for v in rect], [70, 0, 200, 100])
        self.assertIn("L0.00 50.00", paths[0].d)
        self.assertEqual(len(pptx_shapes.preset(None, "flowChartMultidocument", 200, 100)[0]), 3)
        html, notice = self.draw("".join(map(sp, ("flowChartPunchedTape", "flowChartMultidocument", "upArrowCallout"))))
        self.assertNotIn("도형", notice)

    def test_numbering_counts_by_level_and_bullets_hang(self):
        def item(text, props):
            return f'<a:p><a:pPr {props}</a:pPr><a:r><a:t>{text}</a:t></a:r></a:p>'
        number = 'marL="254000" indent="-254000"><a:buAutoNum type="{}"/>'
        body = "".join((item("a", number.format("arabicPeriod")), item("b", 'lvl="1" ' + number.format("alphaLcParenR")),
                        item("c", 'lvl="1" ' + number.format("alphaLcParenR")), item("d", number.format("arabicPeriod")),
                        item("e", '><a:buNone/>'), item("f", 'x="1"><a:buAutoNum type="romanUcPeriod" startAt="4"/>'),
                        item("g", 'marL="254000" indent="-254000"><a:buFont typeface="Wingdings"/><a:buChar char="§"/>')))
        html, notice = self.draw(sp("rect", text=f"<p:txBody><a:bodyPr/>{body}</p:txBody>"))
        text = [re.sub("<[^>]+>", "", p) for p in re.findall(r"<p .*?</p>", html)]
        self.assertEqual(text, ["1.a", "a)b", "b)c", "2.d", "e", "IV. f", "▪g"])
        self.assertIn("min-width:40px", html)
        self.assertNotIn("번호", notice)
        self.assertEqual([document_html.ordinal(n, k) for n, k in (
            (28, "alphaUcParenBoth"), (3, "circleNumDbPlain"), (1994, "romanLcParenR"))], ["(AB)", "③", "mcmxciv)"])

    # Tables

    def table(self, look, style, *rows, cell="{}"):
        cells = lambda row: "".join(f'<a:tc><a:txBody><a:p><a:r><a:t>{text}</a:t></a:r></a:p></a:txBody></a:tc>' for text in row)
        body = "".join(f'<a:tr h="{40 * PX}">{cells(row)}</a:tr>' for row in rows)
        grid = f'<a:gridCol w="{100 * PX}"/>' * len(rows[0])
        return frame(f'<a:tbl><a:tblPr {look}><a:tableStyleId>{style}</a:tableStyleId></a:tblPr>'
                     f'<a:tblGrid>{grid}</a:tblGrid>{body}</a:tbl>')

    def test_table_style_fills_text_and_row_lines(self):
        line = f'<a:ln w="{2 * PX}">{BLUE}</a:ln>'
        styles = f"""<a:tblStyleLst {NS}><a:tblStyle styleId="{{A}}"><a:wholeTbl>
          <a:tcTxStyle><a:srgbClr val="333333"/></a:tcTxStyle><a:tcStyle><a:tcBdr><a:top>{line}</a:top>
          <a:insideH><a:lnRef idx="1"><a:schemeClr val="accent2"/></a:lnRef></a:insideH>
          <a:insideV><a:ln><a:noFill/></a:ln></a:insideV></a:tcBdr></a:tcStyle></a:wholeTbl>
          <a:band1H><a:tcStyle><a:fill><a:solidFill><a:srgbClr val="EEEEEE"/></a:solidFill></a:fill></a:tcStyle></a:band1H>
          <a:firstRow><a:tcTxStyle b="on"><a:srgbClr val="FFFFFF"/></a:tcTxStyle><a:tcStyle><a:fill>{RED}</a:fill>
          </a:tcStyle></a:firstRow></a:tblStyle></a:tblStyleLst>"""
        html, notice = self.draw(self.table('firstRow="1" bandRow="1"', "{A}", "ab", "cd", "ef"),
                                 parts={"ppt/tableStyles.xml": styles})
        cells = re.findall(r'<td [^>]*style="([^"]*)">(.*?)</td>', html)
        self.assertEqual(len(cells), 6)
        self.assertIn("background:#FF0000", cells[0][0])
        self.assertIn("border-top:2px solid #0000FF", cells[0][0])
        self.assertIn("font-weight:bold;font-style:normal;color:#FFFFFF", cells[0][1])
        self.assertIn("background:#EEEEEE", cells[2][0])
        self.assertIn("color:#333333", cells[2][1])
        self.assertIn("background:transparent", cells[4][0])
        # The lines between rows are given only as a reference to a theme line.
        for index in (2, 4):
            self.assertIn("border-top:4px solid #445566", cells[index][0])
        self.assertNotIn("border-left", "".join(css for css, _ in cells))
        self.assertNotIn("표", notice)

    def test_built_in_and_unknown_table_styles(self):
        html, notice = self.draw(self.table('firstRow="1"', "{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}", "a", "b"))
        self.assertIn("background:#112233", html)
        self.assertNotIn("표 스타일", notice)
        html, notice = self.draw(self.table("", "{5940675A-B579-460E-94D1-54222C63F5DA}", "a", "b"))
        self.assertIn("border-left:2px solid #101010", html)
        for parts in ({}, {"ppt/tableStyles.xml": "<broken"}):
            html, notice = self.draw(self.table("", "{B}", "a", "b"), parts=parts)
            self.assertIn("표 스타일은 생략됩니다", notice)
            self.assertIn(">a<", html)

    # Pictures

    def picture(self, data, name="p.svg", **kwargs):
        return self.draw(pic(**kwargs), links={"img": f"../media/{name}"}, parts={f"ppt/media/{name}": data})

    def test_svg_pictures_pass_the_whole_import(self):
        svg = '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="20"><path d="M0 0L5 5z" fill="#123456"/></svg>'
        self.deck(pic(), links={"img": "../media/p.svg"}, parts={"ppt/media/p.svg": svg})
        reply = tool.document({"title": "x", "pptx": str(self.path)})
        (name, data), = reply["assets"].items()
        self.assertTrue(name.endswith(".svg"))
        self.assertIn(f'src="{name}" alt="그림 설명"', reply["html"])
        self.assertEqual(base64.b64decode(data).decode(), (
            '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="20" viewBox="0 0 10 20" '
            'preserveAspectRatio="none"><path d="M0 0L5 5z" fill="#123456"></path></svg>'))
        # A colour behind a picture cut to a shape shows through it.
        cut = pic().replace("</p:spPr>", f'<a:prstGeom prst="hexagon"/>{BLUE}</p:spPr>')
        html, _ = self.draw(cut, links={"img": "../media/p.svg"}, parts={"ppt/media/p.svg": svg})
        self.assertLess(html.index('fill="#0000FF"'), html.index("<img"))
        self.assertIn("clip-path:path(", html)
        # Even a renderer that forgot to filter cannot hand a script to the library.
        hostile = base64.b64encode(svg.replace("<path", "<script>alert(1)</script><path").encode()).decode()
        page = {"html": reply["html"], "assets": {name: hostile}, "notice": ""}
        with mock.patch.object(document_html, "render", return_value=page):
            stored = tool.document({"title": "x", "pptx": "x"})["assets"][name]
        self.assertEqual(stored, data)
        # The vector next to a picture this converter cannot use replaces it; a raster is kept.
        vector = '<a:extLst><a:ext><x:svgBlip xmlns:x="u" r:embed="svg"/></a:ext></a:extLst>'
        for raster, kind in (("p.emf", ".svg"), ("p.gif", ".gif")):
            result = self.deck(pic(extra=vector), links={"img": f"../media/{raster}", "svg": "../media/v.svg"},
                               parts={f"ppt/media/{raster}": b"GIF89a", "ppt/media/v.svg": svg})
            self.assertEqual([Path(n).suffix for n in result["assets"]], [kind])

    def test_hostile_svg_keeps_only_the_allowlist(self):
        head = '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 9 9"'
        attack = head + """ onload="alert(1)"><script>alert(2)</script><style>@import url(https://evil.test/a.css);
          .a{fill:#00ff00;background:url(https://evil.test/b)} .b{fill:url(https://evil.test/c)}
          .c{fill:u\\72l(https://evil.test/d)}</style>
          <foreignObject><body xmlns="http://www.w3.org/1999/xhtml"><iframe src="https://evil.test/e"/></body></foreignObject>
          <image xlink:href="https://evil.test/f"/><use xlink:href="https://evil.test/g#x"/><a xlink:href="javascript:alert(3)">
          <rect width="1" height="1"/></a><animate attributeName="href" values="javascript:alert(4)"/>
          <linearGradient id="g" xlink:href="https://evil.test/h"/><linearGradient id="k" href="#g"/>
          <path class="a" d="M0 0L9 9" onclick="alert(5)" style="fill:url(#g);stroke:url('https://evil.test/i')"
            fill="url(//evil.test/j)" filter="url(#z)"/>
          <x:path xmlns:x="urn:other" d="M1 1"/></svg>"""
        clean, partial = svg_clean.clean(attack.encode())
        text = clean.decode()
        self.assertTrue(partial)
        for word in ("evil", "alert", "script", "foreignObject", "iframe", "image", "use", "animate", "onload", "onclick",
                     "import", "http://www.w3.org/1999", "\\", "<a", "urn:"):
            self.assertNotIn(word, text)
        self.assertIn(".a{fill:#00ff00}", text)
        self.assertIn('style="fill:url(#g)"', text)
        self.assertIn('<linearGradient id="k" href="#g">', text)
        # Cleaning is stable: the result passes unchanged.
        self.assertEqual(svg_clean.clean(clean), (clean, False))
        html, notice = self.picture(attack)
        self.assertIn("SVG 그림에서 허용하지 않는 일부 요소를 뺐습니다", notice)
        self.assertNotIn("evil", html)

    def test_long_svg_values_take_linear_time(self):
        head = '<svg xmlns="http://www.w3.org/2000/svg">'
        for unit in ("a", "@", "/*", "{", "}", "a(", "( ", " ", ";", "url(", "url(#a", "-", "a{b:c}"):
            text = unit * (400000 // len(unit))
            for svg in (f"{head}<style>{text}</style></svg>", f'{head}<path style="fill:{text}" d="{text}" transform="{text}"/></svg>'):
                begun = time.monotonic()
                try:
                    svg_clean.clean(svg.encode())
                except pptx_shapes.CannotDraw:
                    pass
                self.assertLess(time.monotonic() - begun, 30, (unit, svg[:60]))

    def test_svg_stylesheets(self):
        css = "/* .x{fill:red} */ @import 'a'; .a, #b{fill:red;x:y} @media print{.c{stroke:blue} .e{x:y}} .d:hover{fill:red}"
        self.assertEqual(svg_clean.stylesheet(css), (".a, #b{fill:red}", True))
        self.assertEqual(svg_clean.stylesheet("path{fill:rgb(1, 2, 3)}/* open"), ("path{fill:rgb(1, 2, 3)}", False))
        for value in ("expression(1)", "scale (2) env(x)", "urlx(#a)", "xxxxxxxxxxxxxxxxscale(1)", "(1)"):
            self.assertIsNone(svg_clean.safe_value(value), value)

    def test_a_picture_missing_from_the_file_keeps_its_place(self):
        for name in ("gone.svg", "gone.png"):
            html, notice = self.draw(pic() + sp("rect", text=words("남은 글")), links={"img": f"../media/{name}"})
            self.assertIn("변환하지 못한 개체: 그림 설명", html)
            self.assertIn("남은 글", html)
            self.assertIn("파일에 없는 이미지", notice)

    def test_svg_size_becomes_a_view_box(self):
        for size, box in (("10", "10"), ("10px", "10"), ("7.5pt", "10"), ("1in", "96"), ("100%", None), ("2em", None)):
            svg = f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="20"/>'
            cleaned, partial = svg_clean.clean(svg.encode())
            self.assertEqual(f'viewBox="0 0 {box} 20"' in cleaned.decode(), box is not None, size)
            self.assertEqual(partial, box is None, size)

    def test_dropped_svg_effects_are_reported(self):
        for paint, partial in (('filter="url(#f)"', True), ('style="marker-end:url(#m)"', True), ('style="mask:none"', False),
                               ('style="cursor:pointer"', False), ('transform="scale(2)"', False)):
            svg = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9"><path d="M0 0" {paint}/></svg>'
            self.assertEqual(svg_clean.clean(svg.encode())[1], partial, paint)

    def test_the_svg_of_a_picture_whose_bitmap_is_missing_is_drawn(self):
        ext = '<a:extLst><a:ext><x:svgBlip xmlns:x="urn:x" r:embed="svg"/></a:ext></a:extLst>'
        svg = b'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9"/>'
        html, notice = self.draw(pic(extra=ext), links={"img": "../media/gone.png", "svg": "../media/p.svg"},
                                 parts={"ppt/media/p.svg": svg})
        self.assertIn("<img", html)
        self.assertNotIn("파일에 없는", notice or "")

    def test_a_table_follows_the_scale_of_its_group(self):
        table = self.table("", "", ["a"], ["b"])
        plain = re.findall(r'(?:<col style="width|<tr style="height):([\d.]+)', self.draw(table)[0])
        group = (f'<p:grpSp><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="{400 * PX}" cy="{900 * PX}"/><a:chOff x="0" y="0"/>'
                 f'<a:chExt cx="{200 * PX}" cy="{300 * PX}"/></a:xfrm></p:grpSpPr>{table}</p:grpSp>')
        scaled = re.findall(r'(?:<col style="width|<tr style="height):([\d.]+)', self.draw(group)[0])
        self.assertEqual([float(v) for v in scaled], [float(plain[0]) * 2] + [float(v) * 3 for v in plain[1:]])

    def test_refused_svg_keeps_its_place(self):
        empty = b'<svg xmlns="http://www.w3.org/2000/svg">'
        bodies = {
            "doctype": b'<!DOCTYPE svg [<!ENTITY a "x">]>' + empty + b"</svg>",
            "utf-16": ('<?xml version="1.0" encoding="utf-16"?><!DOCTYPE svg><svg/>').encode("utf-16"),
            "not svg": b"<html/>", "broken": empty,
            "deep": empty + b"<g>" * 200 + b"</g>" * 200 + b"</svg>",
            "many": empty + b"<path/>" * (svg_clean.MAX_ELEMENTS + 1) + b"</svg>",
        }
        for name, data in bodies.items():
            with self.subTest(name):
                html, notice = self.picture(data)
                self.assertNotIn("<img", html)
                self.assertIn('aria-label="변환하지 못한 개체: 그림 설명"', html)
                self.assertIn("안전하게 읽을 수 없는 SVG", notice)

    def test_emf_and_wmf_keep_their_place_and_are_reported(self):
        for name in ("p.emf", "p.WMF"):
            html, notice = self.picture(b"\x01\x00\x00\x00", name)
            self.assertIn("left:0px;top:0px;width:200px;height:100px", html)
            self.assertIn('role="img" aria-label="변환하지 못한 개체: 그림 설명"', html)
            self.assertIn("EMF/WMF 그림은 변환하지 못해 자리만 표시했습니다 (슬라이드 1)", notice)
            # Nothing the author did not write is shown as text.
            self.assertEqual(re.sub("<[^>]+>", "", html[:html.index("</section>")]).strip(), "")
        result = self.deck(*[pic()] * 13, links={"img": "../media/p.emf"}, parts={"ppt/media/p.emf": b"x"})
        self.assertIn("(슬라이드 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 외 3장)", result["notice"])

    def test_alternative_content_and_embedded_objects(self):
        gif = {"links": {"img": "../media/p.gif"}, "parts": {"ppt/media/p.gif": b"GIF89a"}}
        html, _ = self.draw(f'<mc:AlternateContent><mc:Choice Requires="a14">{sp("hexagon", text=words("새 모양"))}</mc:Choice>'
                            f'<mc:Fallback>{sp("rect", text=words("옛 모양"))}</mc:Fallback></mc:AlternateContent>')
        self.assertIn("새 모양", html)
        self.assertNotIn("옛 모양", html)
        html, _ = self.draw(f'<mc:AlternateContent><mc:Choice Requires="x">{frame("<x/>")}</mc:Choice><mc:Fallback>{pic()}'
                            '</mc:Fallback></mc:AlternateContent>', **gif)
        self.assertIn("<img", html)
        html, _ = self.draw(frame(f"<p:oleObj>{pic()}</p:oleObj>"), **gif)
        self.assertIn("<img", html)
        # PowerPoint writes the saved picture only into the fallback, inside or around the frame.
        bare, saved = "<p:oleObj/>", f"<p:oleObj>{pic()}</p:oleObj>"
        either = "<mc:AlternateContent><mc:Choice Requires=\"v\">{}</mc:Choice><mc:Fallback>{}</mc:Fallback></mc:AlternateContent>"
        for shape in (frame(either.format(bare, saved)), either.format(frame(bare), frame(saved))):
            html, notice = self.draw(shape, **gif)
            self.assertIn("<img", html)
            self.assertNotIn("자리만", notice or "")
        for data in ("<p:oleObj/>", "<x/>"):
            html, notice = self.draw(frame(data))
            self.assertIn("변환하지 못한 개체", html)
            self.assertIn("자리만 표시했습니다", notice)

    def test_every_simplified_detail_is_reported(self):
        black = '<a:srgbClr val="000000"/>'
        stop = f'<a:gradFill><a:gsLst><a:gs pos="0">{black.replace("000000", "123456")}</a:gs></a:gsLst></a:gradFill>'
        effect = lambda name: sp("rect", RED + f'<a:effectLst><a:{name}>{black}</a:{name}></a:effectLst>')
        body = lambda props: sp("rect", text=words("글", body=props))
        run = lambda props: sp("rect", text=words("글", f"<a:rPr>{props}</a:rPr>"))
        cell = lambda props: frame(f'<a:tbl><a:tblPr/><a:tblGrid><a:gridCol w="635000"/></a:tblGrid><a:tr h="9"><a:tc>'
                                   f'<a:txBody><a:p/></a:txBody><a:tcPr vert="vert">{props}</a:tcPr></a:tc></a:tr></a:tbl>')
        blip = '<a:blipFill><a:blip r:embed="img"/>{}</a:blipFill>'.format
        cases = {
            "효과": [effect(name) for name in ("innerShdw", "prstShdw", "glow", "blur")] + [
                sp("rect", RED + "<a:sp3d/>"), body("").replace("<a:bodyPr />", "<a:bodyPr><a:prstTxWarp/></a:bodyPr>")],
            "글자의 그림자와 윤곽선": [run(f"<a:effectLst><a:outerShdw>{black}</a:outerShdw></a:effectLst>"),
                              run(f"<a:ln>{RED}</a:ln>"), run(stop)],
            "세로쓰기": [body('vert="vert270"'), cell("")],
            "여러 단": [body('numCol="2"')],
            "패턴": [sp("rect", f'<a:pattFill prst="pct20"><a:fgClr>{black}</a:fgClr></a:pattFill>')],
            "색 보정": [pic(extra=f"<a:{name}/>") for name in ("duotone", "lum", "grayscl", "clrChange")],
            "바둑판식": [sp("rect", blip("<a:tile/>"))],
            "대각선": [cell(f'<a:lnTlToBr w="9">{RED}</a:lnTlToBr>')],
            "표 칸의 그림": [cell(blip(""))],
            "겹선": [sp("rect", f'<a:ln w="99999" cmpd="dbl">{RED}</a:ln>')],
            "그림 글머리": [sp("rect", text=words("글", para="<a:pPr><a:buBlip/></a:pPr>"))],
            "수식": [sp("rect", text='<p:txBody><a:p><m:oMath xmlns:m="m"/></a:p></p:txBody>')],
        }
        for word, shapes in cases.items():
            for shape in shapes:
                with self.subTest(word, shape=shape[-200:]):
                    html, notice = self.draw(shape, links={"img": "../media/p.gif"}, parts={"ppt/media/p.gif": b"GIF89a"})
                    self.assertRegex(notice, f"{word}.*슬라이드 1")
        self.assertIn("color:#123456", self.draw(run(stop))[0])
        # These two are drawn, so they need no report.
        group = (f'<p:grpSp><p:grpSpPr>{xfrm(0, 0, 9, 9)}<a:effectLst><a:outerShdw dist="6350">{black}</a:outerShdw>'
                 f'</a:effectLst></p:grpSpPr>{sp("rect")}</p:grpSp>')
        self.assertIn("filter:drop-shadow(1.0px", self.draw(group)[0])
        self.assertIn('stroke="url(#', self.draw(sp("rect", RED + f'<a:ln w="9999">{stop}</a:ln>'))[0])
        # An equation comes with a picture for apps that cannot draw it.
        html, _ = self.draw('<mc:AlternateContent><mc:Choice Requires="a14">' + cases["수식"][0] + f"</mc:Choice><mc:Fallback>{pic()}"
                            "</mc:Fallback></mc:AlternateContent>", links={"img": "../media/p.gif"},
                            parts={"ppt/media/p.gif": b"GIF89a"})
        self.assertIn("<img", html)

    # Charts

    def chart(self, xml, at=(0, 0, 400, 300), **parts):
        return self.draw(frame('<c:chart r:id="c"/>', at), links={"c": "../charts/c.xml"},
                         parts={"ppt/charts/c.xml": xml, **parts})

    def test_bar_chart_scale_colours_and_names(self):
        legend = '<c:legend><c:legendPos val="b"/></c:legend>'
        labels = '<c:dLbls><c:showVal val="1"/></c:dLbls>'
        html, notice = self.chart(chart(f'<c:barChart><c:barDir val="col"/>{series([10, 5, 20], "매출", extra=labels)}'
                                        f'{series([1, None, 3], "비용 &amp; &lt;b&gt;", 1)}{AXES}</c:barChart>', extra=legend))
        svg = html[html.index("<svg"):html.index("</svg>")]
        self.assertIn('role="img"', svg)
        bars = [float(h) for h in re.findall(r'height="([\d.]+)" fill="#112233"', svg) if h != "12.0"][:3]
        self.assertAlmostEqual(bars[0] / bars[1], 2, delta=0.02)
        self.assertAlmostEqual(bars[2] / bars[0], 2, delta=0.02)
        for text in ("매출", "비용 &amp; &lt;b&gt;", "항목2", ">20<"):
            self.assertIn(text, svg)
        # Chart letters are part of a picture, so they carry no edit id.
        self.assertNotIn("data-rp-id", svg)
        self.assertIn("차트는 저장된 값으로 그린 그림", notice)

    def test_line_area_and_a_second_axis(self):
        axes = ('<c:catAx><c:axId val="1"/></c:catAx><c:valAx><c:axId val="2"/></c:valAx>'
                '<c:catAx><c:axId val="3"/><c:delete val="1"/></c:catAx><c:valAx><c:axId val="4"/></c:valAx>')
        html, _ = self.chart(chart(
            f'<c:areaChart><c:grouping val="stacked"/>{series([1000, 2000, 3000])}{AXES}</c:areaChart>'
            f'<c:lineChart>{series([1, None, 3, 2], index=1)}<c:axId val="3"/><c:axId val="4"/></c:lineChart>', axes))
        self.assertIn('stroke-linejoin="round"', html)
        for tick in (">3000<", ">3<"):  # both axes keep their own scale
            self.assertIn(tick, html)

    def test_axis_format_and_missing_names(self):
        axes = ('<c:catAx><c:axId val="1"/></c:catAx><c:valAx><c:axId val="2"/>'
                '<c:numFmt formatCode="&quot;$&quot;#,##0" sourceLinked="1"/></c:valAx>')
        longer = series([1000, 2000, 3000], index=1).replace('<c:pt idx="2"><c:v>항목2</c:v></c:pt>', "")
        html, _ = self.chart(chart(f"<c:barChart>{longer}{AXES}</c:barChart>", axes))
        self.assertIn(">$3,000<", html)
        self.assertNotIn(">3<", html)
        unnamed = re.sub("<c:cat>.*?</c:cat>", "", series([1000, 2000, 3000]))
        self.assertIn(">3<", self.chart(chart(f"<c:barChart>{unnamed}{AXES}</c:barChart>", axes))[0])

    def test_legend_and_title_follow_the_series_and_run(self):
        title = ('<c:title><c:tx><c:rich><a:p><a:r><a:rPr sz="2400"><a:solidFill><a:srgbClr val="ABCDEF"/></a:solidFill>'
                 '</a:rPr><a:t>제목</a:t></a:r></a:p></c:rich></c:tx></c:title>')
        xml = chart(f'<c:lineChart>{series([1, 2])}{series([2, 3], "둘", 1)}{AXES}</c:lineChart>',
                    extra="<c:legend/>").replace("<c:chart>", "<c:chart>" + title)
        html, _ = self.chart(xml)
        self.assertEqual(html.count('stroke="#445566"'), 2)  # the second line and its legend entry
        self.assertRegex(html, r'font-size="48\.0" fill="#ABCDEF"[^>]*>제목')

    def test_an_empty_group_and_a_partial_theme_override(self):
        groups = f"<c:barChart>{AXES}</c:barChart><c:barChart>{series([1, 2])}{AXES}</c:barChart>"
        override = f'<a:themeOverride {NS}><a:clrScheme><a:accent1><a:srgbClr val="00AA11"/></a:accent1></a:clrScheme></a:themeOverride>'
        rels = '<rels><r Id="o" Target="../theme/override.xml"/></rels>'
        styled = chart(groups).replace("<c:chart>", '<c:spPr><a:solidFill><a:schemeClr val="accent2"/></a:solidFill></c:spPr><c:chart>')
        html, notice = self.chart(styled, **{"ppt/theme/override.xml": override, "ppt/charts/_rels/c.xml.rels": rels})
        self.assertIn('fill="#00AA11"', html)
        self.assertIn('fill="#445566"', html)
        self.assertNotIn("테마 색상", notice)

    def test_a_cache_without_a_count_is_drawn(self):
        bars = re.sub(r"<c:ptCount[^>]*/>", "", series([10, 20]))
        self.assertIn(">항목1<", self.chart(chart(f"<c:barChart>{bars}{AXES}</c:barChart>"))[0])
        huge = bars.replace('<c:pt idx="1">', '<c:pt idx="999999999">')
        self.assertIn("변환하지 못한 개체", self.chart(chart(f"<c:barChart>{huge}{AXES}</c:barChart>"))[0])

    def test_pie_and_doughnut_shares(self):
        labels = '<c:dLbls><c:showPercent val="1"/></c:dLbls>'
        html, _ = self.chart(chart(f'<c:pieChart>{series([1, 3], extra=labels)}</c:pieChart>', ""))
        self.assertIn(">25%<", html)
        self.assertIn(">75%<", html)
        html, _ = self.chart(chart(f'<c:doughnutChart>{series([5])}<c:holeSize val="60"/></c:doughnutChart>', ""))
        self.assertRegex(html, r"A\d+\.\d+ \d+\.\d+ 0 1 0 ")

    def test_charts_that_cannot_be_drawn_keep_their_place(self):
        bars = f"<c:barChart>{series([1, 2])}{AXES}</c:barChart>"
        cases = {
            "radar": chart(f"<c:radarChart>{series([1, 2])}{AXES}</c:radarChart>"),
            "mixed": chart(bars + "<c:scatterChart/>"), "empty": chart(f"<c:barChart>{AXES}</c:barChart>"),
            "broken": "<c:chartSpace", "doctype": "<!DOCTYPE x>" + chart(bars),
            "count": chart(bars).replace('<c:ptCount val="2"/>', '<c:ptCount val="999999999"/>'),
            "axis": chart(bars, f'<c:valAx><c:axId val="2"/><c:scaling><c:max val="1"/><c:min val="5"/></c:scaling></c:valAx>'),
            "step": chart(bars, '<c:valAx><c:axId val="2"/><c:majorUnit val="-1"/></c:valAx>'),
            "series": chart("<c:barChart>" + series([1]) * (pptx_chart.MAX_SERIES + 1) + "</c:barChart>"),
        }
        for name, xml in cases.items():
            with self.subTest(name):
                html, notice = self.chart(xml)
                self.assertIn("변환하지 못한 개체", html)
                self.assertNotIn("<svg", html)
                self.assertIn("차트는 자리만 표시했습니다", notice)

    def test_number_formats(self):
        for value, code, text in ((1234.5, "#,##0", "1,235"), (0.285, "0%", "29%"), (-2.5, "0", "-3"), (1e13, "0", "1" + "0" * 13), (0.256, "0.0%", "25.6%"), (-3, '"₩"#,##0', "-₩3"),
                                  (1500000, '#,##0,"천"', "1,500천"), (45292, "yyyy-mm", "2024-01"), (2.5, "General", "2.5"),
                                  (45292, 'yy"년" m"월"', "24년 1월"), (7, "[$€-407]0.00", "€7.00"), (1e300, "yyyy", "1e+300")):
            self.assertEqual(pptx_chart.number_text(value, code), text, code)

    # Limits and the working copy

    def test_huge_freeforms_and_guides_fall_back_quickly(self):
        point = '<a:lnTo><a:pt x="1" y="1"/></a:lnTo>'
        start = '<a:moveTo><a:pt x="0" y="0"/></a:moveTo>'
        shape = lambda guides, path: f'<a:custGeom><a:gdLst>{guides}</a:gdLst><a:pathLst><a:path>{path}</a:path></a:pathLst></a:custGeom>'
        grow = '<a:gd name="a" fmla="val 10"/>' + '<a:gd name="a" fmla="*/ a a 1"/>' * 12
        cases = {
            "commands": shape("", start + point * (pptx_shapes.MAX_COMMANDS + 1)),
            "guides": shape('<a:gd name="a" fmla="val 1"/>' * (pptx_shapes.MAX_GUIDES + 1), start),
            "overflow": shape(grow, start + '<a:lnTo><a:pt x="a" y="0"/></a:lnTo>'),
            "not a number": shape("", start + '<a:lnTo><a:pt x="nan" y="0"/></a:lnTo>'),
            "no start": shape("", point), "formula": shape('<a:gd name="a" fmla="exec 1"/>', start),
        }
        for name, geometry in cases.items():
            with self.subTest(name):
                begun = time.monotonic()
                html, notice = self.draw(sp(geometry, text=words("본문")))
                self.assertLess(time.monotonic() - begun, 30)
                self.assertIn("background:#FF0000", html)
                self.assertIn("본문", html)
                self.assertIn("너무 복잡한 도형은 사각형", notice)
        # All freeforms of a document share one budget.
        small = sp(shape("", start + point * 9))
        with mock.patch.object(document_html, "FREEFORM_LIMIT", 15):
            html, notice = self.draw(small * 3)
        self.assertEqual(html.count("<path "), 2)
        self.assertIn("너무 복잡한", notice)

    def test_one_damaged_detail_does_not_refuse_the_deck(self):
        shadow = '<a:effectLst><a:outerShdw blurRad="x" dist="1pt" dir=""><a:srgbClr val="000000"/></a:outerShdw></a:effectLst>'
        huge = 10**12 // PX
        html, notice = self.draw(sp("hexagon", RED + shadow, words("그대로", '<a:rPr spc="1pt"/>')) +
                                 sp("hexagon", text=words("큰 상자"), at=(0, 0, huge, huge)))
        self.assertIn("그대로", html)
        self.assertIn("큰 상자", html)
        self.assertIn("너무 복잡한 도형은 사각형", notice)
        for index in ("-1", "99", "x"):
            styles = f"""<a:tblStyleLst {NS}><a:tblStyle styleId="{{A}}"><a:wholeTbl><a:tcStyle><a:tcBdr><a:insideH>
              <a:lnRef idx="{index}"><a:schemeClr val="accent2"/></a:lnRef></a:insideH></a:tcBdr></a:tcStyle></a:wholeTbl>
              </a:tblStyle></a:tblStyleLst>"""
            self.assertIn(">ab<", self.draw(self.table("", "{A}", ["ab"], ["cd"]), parts={"ppt/tableStyles.xml": styles})[0])

    def test_a_damaged_position_in_a_newly_drawn_object_does_not_refuse_the_deck(self):
        """Earlier versions skipped these objects unread; a shape or table still refuses the document."""
        def damaged(shape):
            return re.sub(r'(<a:off x=)"[^"]*"', r'\1"1pt"', shape)
        wrapped = f'<mc:AlternateContent><mc:Choice Requires="a14">{sp("rect")}</mc:Choice></mc:AlternateContent>'
        for shape in (frame("<x/>"), wrapped):
            html, notice = self.draw(damaged(shape) + sp("rect", text=words("그대로")))
            self.assertIn("그대로", html)
            self.assertIn("위치 값이 손상된 개체는 생략됩니다 (슬라이드 1)", notice)
        unused = wrapped.replace("</mc:Choice>", f"</mc:Choice><mc:Fallback>{damaged(sp('rect'))}</mc:Fallback>")
        self.assertNotIn("손상된", self.draw(unused)[1] or "")
        with self.assertRaisesRegex(ValueError, "숫자 값"):
            self.draw(damaged(sp("rect")))

    def test_document_limits_are_not_hidden_by_a_fallback(self):
        bars = chart(f"<c:barChart>{series([1, 2])}{AXES}</c:barChart>")
        self.chart(bars)
        with mock.patch.object(rebuild.Presentation, "xml", side_effect=rebuild.LimitError("한도")):
            with self.assertRaisesRegex(ValueError, "한도"):
                document_html.render({"pptx": str(self.path)})
        reads = rebuild.Presentation.read

        def read(archive, name):
            if name.startswith(("ppt/charts/", "ppt/media/", "ppt/tableStyles")):
                raise rebuild.LimitError("한도")
            return reads(archive, name)
        decks = (lambda: self.chart(bars), lambda: self.picture("<svg/>"),
                 lambda: self.draw(self.table("", "{A}", "a"), parts={"ppt/tableStyles.xml": "<a/>"}))
        with mock.patch.object(rebuild.Presentation, "read", read):
            for deck in decks:
                with self.assertRaisesRegex(ValueError, "한도"):
                    deck()
        deep = "<p:grpSp><p:grpSpPr/>" * 40 + "</p:grpSp>" * 40
        with self.assertRaisesRegex(ValueError, "너무 깊습니다"):
            self.draw(deep)

    def test_theme_values_cannot_break_out_of_the_markup(self):
        theme = '<a:clrScheme><a:accent1><a:srgbClr val="&quot;&gt;&lt;script&gt;"/></a:accent1></a:clrScheme>'
        for shapes in (frame('<c:chart r:id="c"/>'), sp("hexagon", '<a:solidFill><a:schemeClr val="accent1"/></a:solidFill>')):
            result = self.deck(shapes, theme=theme, links={"c": "../charts/c.xml"}, parts={
                "ppt/charts/c.xml": chart(f"<c:barChart>{series([1, 2])}{AXES}</c:barChart>")})
            self.assertNotIn("<script>", result["html"].split("<section", 1)[1])

    def test_edits_in_a_shape_a_cell_and_a_group_survive_a_save(self):
        group = f'<p:grpSp><p:grpSpPr>{xfrm(0, 0, 300, 300)}</p:grpSpPr>{sp("chevron", text=words("그룹 글"))}</p:grpSp>'
        self.deck(sp("hexagon", text=words("도형 글")) + self.table("", "{X}", ["칸 글"]) + group)
        reply = tool.document({"title": "x", "pptx": str(self.path)})
        contract = rp_html.load_contract(COMPILER / "framework", "4.0")
        units = [e.id for e in rp_html.scan(reply["html"]) if rp_html.is_edit_unit(e, contract)]
        self.assertEqual(len(units), len(set(units)))
        self.assertEqual(len(units), 5)  # the slide, the cell and the three paragraphs
        body = reply["slides"][0]["body"]
        for word in ("도형", "칸", "그룹"):
            body = body.replace(word + " 글", word + " 고침 &amp; 저장")
        saved = rebuild.v1({"html": reply["html"], "index": 0, "body": body, "notes": [""]})
        again = rebuild.v1({"html": saved["html"]})
        self.assertEqual(again["slides"][0]["body"], body)
        self.assertEqual(again["html"].count("고침 &amp; 저장"), 3)
        self.assertEqual(again["html"].count("<path "), 2)

    def test_shapes_paint_where_the_original_has_them(self):
        if sync_playwright is None:
            if os.environ.get("REMARP_REQUIRE_CHROMIUM") == "1":
                self.fail("Chromium check requires Playwright")
            self.skipTest("Chromium check requires Playwright")
        svg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 1"><rect width="4" height="1" fill="#00aa00"/></svg>'
        shapes = (sp("rtTriangle", at=(0, 0, 200, 200), attrs='flipH="1"') + pic(at=(300, 0, 200, 200)) +
                  cxn("bentConnector3", at=(600, 100, 200, 200)).replace("19050", "63500") +
                  sp("donut", BLUE, at=(900, 0, 200, 200)))
        self.deck(shapes, links={"img": "../media/p.svg"}, parts={"ppt/media/p.svg": svg})
        reply = tool.document({"title": "x", "pptx": str(self.path)})
        (self.root / "_fw").symlink_to(COMPILER / "framework", target_is_directory=True)
        (self.root / "index.html").write_text(reply["html"], encoding="utf-8")
        for name, data in reply["assets"].items():
            (self.root / name).parent.mkdir(exist_ok=True)
            (self.root / name).write_bytes(base64.b64decode(data))
        with sync_playwright() as pw:
            try:
                browser = pw.chromium.launch()
            except Exception as exc:
                if os.environ.get("REMARP_REQUIRE_CHROMIUM") == "1":
                    raise
                self.skipTest(str(exc).splitlines()[0])
            page = browser.new_page(viewport={"width": 1920, "height": 1080})
            page.route("https://**/*", lambda route: route.abort())
            page.goto((self.root / "index.html").as_uri())
            page.wait_for_function("Remarp.deck.initialized")
            page.evaluate("Remarp.deck.hideSidebar()")
            page.wait_for_function("Math.abs(document.querySelector('.slide-deck').getBoundingClientRect().width-1920)<1")
            shot = base64.b64encode(page.screenshot(animations="disabled")).decode()
            colors = page.evaluate("""async ([png, points]) => {
                const img = new Image(); img.src = 'data:image/png;base64,' + png; await img.decode()
                const c = document.createElement('canvas'); c.width = img.width; c.height = img.height
                const x = c.getContext('2d'); x.drawImage(img, 0, 0)
                return points.map(([a, b]) => [...x.getImageData(a, b, 1, 1).data].slice(0, 3))
            }""", [shot, [[180, 100], [20, 100], [310, 10], [490, 190], [650, 100], [700, 200], [650, 200], [910, 100], [1000, 100]]])
            browser.close()
        red, white, green, blue = [255, 0, 0], [255] * 3, [0, 170, 0], [0, 0, 255]
        expected = [red, white, green, green, blue, blue, white, blue, white]
        for index, (color, wanted) in enumerate(zip(colors, expected)):
            self.assertLess(max(abs(a - b) for a, b in zip(color, wanted)), 12, (index, color, wanted))


if __name__ == "__main__":
    unittest.main()
