"""Render document pages directly on the fixed-height Remarp 4.0 canvas."""
import base64
import colorsys
import hashlib
import math
import re
import zipfile
from collections import namedtuple
from html import escape
from pathlib import Path
from xml.etree.ElementTree import Element, ParseError, fromstring

import metafile
import pptx_shapes
import svg_clean
from pptx_chart import Chart
from pptx_shapes import CannotDraw, tag
from rebuild import LIMIT, REL, LimitError, Presentation, paragraphs

DRAWING = "{http://schemas.openxmlformats.org/drawingml/2006/main}"
LINK = Element("solidFill")
LINK.append(Element("schemeClr", val="hlink"))
# Fonts about as wide as Menlo. The narrower D2Coding is not one: its lines would outgrow their box.
FIXED_WIDTH = re.compile(r"consolas|courier|menlo|monaco|\bmono|mono\b|lucida console|(source|fira) code", re.I)
TEXT_EFFECTS = "글자의 그림자와 윤곽선은 생략되고 글자 그라데이션은 단색으로 표시됩니다"
# Path commands of all freeforms in one document. Past it they are drawn as rectangles.
FREEFORM_LIMIT = 1000000
# Pieces of the drawing objects are drawn from; other children of a slide's tree are reported.
OBJECTS = ("sp", "pic", "cxnSp", "graphicFrame", "grpSp")
PRESET_COLORS = {"black": "000000", "white": "FFFFFF", "red": "FF0000", "green": "008000", "blue": "0000FF",
                 "yellow": "FFFF00", "gray": "808080", "orange": "FFA500", "purple": "800080"}
# Dash and gap lengths in line widths.
DASHES = {"dash": "4 3", "sysDash": "3 1", "dot": "1 3", "sysDot": "1 1", "lgDash": "8 3", "dashDot": "4 3 1 3",
          "sysDashDot": "3 1 1 1", "lgDashDot": "8 3 1 3", "lgDashDotDot": "8 3 1 3 1 3", "sysDashDotDot": "3 1 1 1 1 1"}
# What the common codes of the Wingdings font look like, as ordinary characters.
WINGDINGS = {0x28: "☎", 0x2A: "✉", 0x46: "☞", 0x4A: "☺", 0x4C: "☹", 0x6C: "●", 0x6E: "■", 0x6F: "□", 0x71: "❑", 0x72: "❒",
             0x73: "⬧", 0x74: "⧫", 0x75: "◆", 0x76: "❖", 0x77: "⬥", 0x9F: "•", 0xA1: "○", 0xA7: "▪", 0xA8: "◻", 0xAB: "★",
             0xD8: "➢", 0xDF: "←", 0xE0: "→", 0xE1: "↑", 0xE2: "↓", 0xE3: "↖", 0xE4: "↗", 0xE5: "↙", 0xE6: "↘", 0xE8: "➔",
             0xEF: "⇦", 0xF0: "⇨", 0xF1: "⇧", 0xF2: "⇩", 0xF3: "⬄", 0xF4: "⇳", 0xFB: "✗", 0xFC: "✓", 0xFD: "☒", 0xFE: "☑"}
WINGDINGS.update({0x81 + i: chr(0x2460 + i) for i in range(10)})
WINGDINGS.update({0x8C + i: chr(0x2776 + i) for i in range(10)})
SYMBOL = {0xB7: "•", 0xAC: "←", 0xAD: "↑", 0xAE: "→", 0xAF: "↓", 0xA5: "∞", 0xB1: "±", 0xB3: "≥", 0xA3: "≤", 0xB9: "≠"}

# Table styles PowerPoint knows by id without saving them in the file: "Medium Style 2" in the theme's
# colours, "No Style, Table Grid" and "No Style, No Grid".
MEDIUM_STYLES = {"{073A0DAA-6AF3-43AB-8588-CEC1D06C72B9}": "dk1", "{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}": "accent1",
                 "{21E4AEA4-8DFA-4A89-87EB-49C32662AFE0}": "accent2", "{F5AB1C69-6EDB-4FF4-983F-18BD219EF322}": "accent3",
                 "{00A15C55-8517-42AA-B614-E9B94910E393}": "accent4", "{7DF18680-E054-41AD-8BC1-D1AEF772440D}": "accent5",
                 "{93296810-A885-4BE3-A3E7-6D5BEEA58F35}": "accent6"}
GRID_STYLE = "{5940675A-B579-460E-94D1-54222C63F5DA}"
PLAIN_STYLE = "{2D5ABB26-0587-4C30-8999-92F81FD0307C}"

# What an enclosing group does to its children: scale, origin, the mirroring that text must undo,
# and the fill a child may ask for with `grpFill`.
Group = namedtuple("Group", "sx sy x y mx my fill", defaults=(1, 1, 0, 0, 1, 1, ""))


def child(node, path):
    if node is not None:
        return node.find("/".join("{*}" + part for part in path.split("/")))


def first(nodes, path):
    return next((item for node in nodes if (item := child(node, path)) is not None), None)


def attr(nodes, key, default=""):
    return next((node.get(key) for node in nodes if node is not None and key in node.attrib), default)


def integer(text):
    """A PPTX integer attribute, refused with the renderer's own message when it is malformed."""
    try:
        value = int(text)
    except (TypeError, ValueError):
        raise ValueError("PPTX의 숫자 값을 읽을 수 없습니다.") from None
    if abs(value) > 10**13:
        raise ValueError("PPTX 좌표가 너무 큽니다.")
    return value


def number(node, key, default=0):
    return integer(attr([node], key, default))


def detail(node, key, default=0):
    """A number that only changes how something looks: a malformed one is ignored, not refused."""
    try:
        return number(node, key, default)
    except ValueError:
        return default


def placed(node):
    """Whether every position inside an object can be read."""
    try:
        for xfrm in (n for n in node.iter() if tag(n) == "xfrm"):
            number(xfrm, "rot")
            for name, keys in (("off", "xy"), ("ext", ("cx", "cy")), ("chOff", "xy"), ("chExt", ("cx", "cy"))):
                for key in keys:
                    number(child(xfrm, name), key)
    except ValueError:
        return False
    return True


def preview(frame):
    """The picture saved with an embedded object. PowerPoint often keeps it in alternative content."""
    embedded = (n for n in frame.iter() if tag(n) == "oleObj")
    return next((n for item in embedded for n in item.iter() if tag(n) == "pic"), None)


def enabled(value):
    return value in ("1", "true", "on")


def alt_text(shape):
    """The author's alternative text of a picture shape, escaped for an attribute; empty when the
    picture is marked decorative or has none."""
    props = shape.find("./*/{*}cNvPr")
    if props is None:
        return ""
    if any(tag(node) == "decorative" and enabled(node.get("val", "1")) for node in props.iter()):
        return ""
    text = props.get("descr", "").strip() or props.get("title", "").strip()
    return escape(" ".join(text.split())[:1000], quote=True)


def box(x, y, w, h):
    return f"position:absolute;left:{x:g}px;top:{y:g}px;width:{w:g}px;height:{h:g}px;"


def symbols(text, face, ascii_too=False):
    """Text set in a symbol font, as characters every font has. Unknown codes stay as they are."""
    table = WINGDINGS if "wingdings" == face.lower() else SYMBOL if face.lower() == "symbol" else {}

    def plain(char):
        code = ord(char)
        code = code - 0xF000 if 0xF020 <= code <= 0xF0FF else code
        return table.get(code, char) if code > 0x7F or char != chr(code) or ascii_too else char
    return "".join(map(plain, text)) if table else text


def built_in_style(name):
    """A table style PowerPoint has built in, as the element a file would carry, or None."""
    def edges(sides, width, color):
        return "<tcBdr>" + "".join(f'<{side}><ln w="{width}"><solidFill><schemeClr val="{color}"/></solidFill></ln></{side}>'
                                   for side in sides.split()) + "</tcBdr>"

    def filled(color, tint=""):
        tint = f'<tint val="{tint}"/>' if tint else ""
        return f'<fill><solidFill><schemeClr val="{color}">{tint}</schemeClr></solidFill></fill>'
    every = "left right top bottom insideH insideV"
    if name == GRID_STYLE:
        return fromstring(f"<style><wholeTbl><tcStyle>{edges(every, 12700, 'tx1')}</tcStyle></wholeTbl></style>")
    if name not in MEDIUM_STYLES:
        return None
    color = MEDIUM_STYLES[name]
    text = '<tcTxStyle b="on"><schemeClr val="lt1"/></tcTxStyle>'
    strong = "".join(f"<{part}>{text}<tcStyle>{edges(side, 38100, 'lt1') if side else ''}{filled(color)}</tcStyle></{part}>"
                     for part, side in (("firstRow", "bottom"), ("lastRow", "top"), ("firstCol", ""), ("lastCol", "")))
    bands = "".join(f"<{part}><tcStyle>{filled(color, 40000)}</tcStyle></{part}>" for part in ("band1H", "band1V"))
    return fromstring(f'<style><wholeTbl><tcTxStyle><schemeClr val="dk1"/></tcTxStyle><tcStyle>{edges(every, 12700, "lt1")}'
                      f"{filled(color, 20000)}</tcStyle></wholeTbl>{bands}{strong}</style>")


def ordinal(number, kind):
    """The label of a numbered paragraph for an `autoNumTypeScheme` name."""
    if kind.startswith("circle") and number <= 20:
        return chr(0x245F + number)
    text = str(number)
    if kind.startswith("alpha"):
        text = ""
        while number:
            number, rest = divmod(number - 1, 26)
            text = chr(97 + rest) + text
    elif kind.startswith("roman"):
        text = ""
        for value, letters in ((1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"), (50, "l"),
                               (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")):
            count, number = divmod(number, value)
            text += letters * count
    if "Uc" in kind:
        text = text.upper()
    return {"ParenBoth": f"({text})", "ParenR": f"{text})", "Period": f"{text}."}.get(
        next((end for end in ("ParenBoth", "ParenR", "Period") if kind.endswith(end)), ""), text)


class Deck:
    def __init__(self):
        self.assets = {}
        self.sections = []
        self.warnings = set()
        self.losses = {}
        self.remaining = LIMIT
        self.html_remaining = LIMIT
        self.metafiles = metafile.Budget()  # None leaves EMF and WMF pictures out
        self.ratio = None
        self.units = 0

    def lose(self, message):
        """Report something the current slide does not show as the original does."""
        self.losses.setdefault(message, set()).add(len(self.sections) + 1)

    def notice(self):
        lines = sorted(self.warnings)
        for message, slides in sorted(self.losses.items()):
            slides = sorted(slides)
            more = f" 외 {len(slides) - 10}장" if len(slides) > 10 else ""
            lines.append(f"{message} (슬라이드 {', '.join(map(str, slides[:10]))}{more})")
        return "\n".join(lines)

    def unit(self):
        self.units += 1
        if self.units > 0xfffff:
            raise ValueError("문서의 편집 요소가 너무 많습니다.")
        return f'data-rp-id="u{self.units:03x}"'

    def charge(self, data):
        self.remaining -= len(data)
        if self.remaining < 0:
            raise LimitError("이미지가 너무 큽니다.")

    def store(self, data, ext):
        name = "images/" + hashlib.sha256(data).hexdigest() + "." + ext
        self.assets[name] = base64.b64encode(data).decode("ascii")
        return name

    def drawing(self, data):
        """An SVG picture, rebuilt from the allowlist. Raises CannotDraw when it is not one."""
        self.charge(data)
        data, partial = svg_clean.clean(data)
        if partial:
            self.lose("SVG 그림에서 허용하지 않는 일부 요소를 뺐습니다")
        return self.store(data, "svg")

    def image(self, data):
        self.charge(data)
        for header, ext in ((b"\x89PNG\r\n\x1a\n", "png"), (b"\xff\xd8", "jpg"), (b"GIF8", "gif")):
            if data.startswith(header):
                return self.store(data, ext)
        raise ValueError("지원하지 않는 이미지입니다.")

    def layers(self, data):
        """An EMF or WMF picture as (asset name, place, blend) from back to front, back layer first."""
        self.charge(data)
        layers = []
        for layer in metafile.draw(data, self.metafiles):
            if layer.ext == "svg":
                clean, partial = svg_clean.clean(layer.data)
                if partial:
                    raise CannotDraw("metafile drawing")
            layers.append(layer._replace(data=clean if layer.ext == "svg" else layer.data))
        for layer in layers:
            self.charge(layer.data)
        return [(self.store(layer.data, layer.ext), layer.box, layer.multiply) for layer in layers]

    def add(self, width, height, body, notes="", hidden=False):
        if not (width > 0 and height > 0 and 0.01 <= width / height <= 100):
            raise ValueError("페이지 크기를 확인하세요.")
        if self.ratio is None:
            self.ratio = width / height
        if notes:
            body += f'<aside class="notes">{escape(notes)}</aside>'
        self.html_remaining -= len(body.encode("utf-8"))
        if self.html_remaining < 0:
            raise ValueError("변환된 HTML이 너무 큽니다.")
        index = len(self.sections) + 1
        visibility = ' data-hidden="true"' if hidden else ""
        self.sections.append(f'<section class="slide" data-hide-chrome data-rp-id="s{index:03d}"{visibility}>'
                             f'{body}</section>')

    def pdf(self, pages):
        if len(pages) > 500:
            raise ValueError("최대 500장까지 변환할 수 있습니다.")
        for page in pages:
            images = page.get("images", [])
            if not isinstance(images, list) or len(images) != 1 or not isinstance(images[0], str):
                raise ValueError("PDF 페이지 이미지를 확인하세요.")
            if len(images[0]) > 4 * ((self.remaining + 2) // 3):
                raise ValueError("PDF 페이지 이미지를 확인하세요.")
            src = self.image(base64.b64decode(images[0], validate=True))
            # PDFKit already rendered every glyph. Discard extracted text, including hidden OCR: the
            # alternative text names the page only, so the page never carries the extracted text.
            page_number = len(self.sections) + 1
            self.add(float(page.get("width", 16)), float(page.get("height", 9)),
                     f'<img src="{src}" alt="PDF {page_number}페이지" style="width:100%;height:100%;object-fit:contain">')
        self.warnings.add("PDF는 페이지 이미지로 가져와 개별 글자와 도형을 편집할 수 없습니다.")

    def result(self, title):
        if not self.sections:
            raise ValueError("변환할 슬라이드가 없습니다.")
        title = escape(title)
        sections = "\n".join(self.sections)
        html = f"""<!DOCTYPE html>
<html lang="ko" data-rp-format="1" data-rp-fw="4.0" data-rp-modules="nav pen">
<head>
<meta charset="utf-8">
<meta name="generator" content="remarp">
<title>{title}</title>
<link rel="stylesheet" href="_fw/4.0/theme.css">
<style>
:root {{ --slide-ratio-w:{self.ratio:.10g}; --slide-ratio-h:1 }}
.slide-deck .slide {{ padding:0; overflow:hidden; background:#fff }}
.slide .doc-text {{ display:flex; flex-direction:column; position:absolute; inset:0 }}
.slide .doc-text :is(p,h2) {{ all:unset; display:block; flex:none; white-space:pre-wrap;
    overflow-wrap:break-word; word-break:normal; text-wrap:wrap; line-height:1.15 }}
.slide .doc-table {{ margin:0; table-layout:fixed; border-collapse:collapse }}
.slide .doc-table td {{ padding:0; border:0; position:relative; background:transparent }}
.slide .doc-table .doc-text {{ position:static }}
</style>
<script src="_fw/4.0/remarp.js"></script>
</head>
<body>
<div class="slide-deck" data-fit="off">
<div class="rp-block" data-rp-block="01-document" data-rp-title="{title}">
{sections}
</div>
</div>
</body>
</html>"""
        return {"html": html, "assets": self.assets, "notice": self.notice()}


class PowerPoint(Presentation):
    def __init__(self, archive, deck):
        super().__init__(archive)
        self.deck = deck
        self.warn = deck.warnings.add
        self.cache = {}
        # Each media part becomes one asset, so a picture reused by the master, a background or
        # many slides is read and charged against the limits once for this document.
        self.images = {}
        self.gradients = {}
        self.drawings = 0
        self.freeform_left = FREEFORM_LIMIT
        self.styles = None

    def lose(self, message):
        self.deck.lose(message)

    def related(self, links, folder):
        path = next((p for p in links.values() if p.startswith(f"ppt/{folder}/") and p.endswith(".xml")), None)
        if not path:
            return None, {}
        # Keep only the current part per layer. Each slide usually has its own notes.
        if folder not in self.cache or self.cache[folder][0] != path:
            self.cache[folder] = path, self.xml(path), self.relationships(path)
        return self.cache[folder][1:]

    def render(self):
        path = "ppt/presentation.xml"
        presentation = self.xml(path)
        order = self.relationships(path)
        size = child(presentation, "sldSz")
        width = number(size, "cx", 12192000)
        height = number(size, "cy", 6858000)
        if width <= 0 or height <= 0:
            raise ValueError("슬라이드 크기를 확인하세요.")
        self.scale = 1080 / height
        self.defaults = child(presentation, "defaultTextStyle")
        for index, item in enumerate(presentation.findall("./{*}sldIdLst/{*}sldId"), 1):
            if index > 500:
                raise ValueError("최대 500장까지 변환할 수 있습니다.")
            path = order[item.attrib[REL + "id"]]
            if not path.startswith("ppt/slides/"):
                raise ValueError("PPTX 슬라이드 경로를 확인하세요.")
            slide, links = self.xml(path), self.relationships(path)
            layout, layout_links = self.related(links, "slideLayouts")
            master, master_links = self.related(layout_links, "slideMasters")
            theme, _ = self.related(master_links, "theme")
            self.master = master
            self.theme = child(theme, "themeElements")
            self.palette = {"dk1": "000000", "lt1": "FFFFFF"}
            scheme = child(self.theme, "clrScheme")
            if scheme is not None:
                for entry in scheme:
                    if len(entry):
                        self.palette[tag(entry)] = entry[0].get("lastClr", entry[0].get("val", ""))
            self.mapping = {"tx1": "dk1", "bg1": "lt1", "tx2": "dk2", "bg2": "lt2"}
            mapping = first([slide, layout], "clrMapOvr/overrideClrMapping")
            if mapping is None:
                mapping = child(master, "clrMap")
            if mapping is not None:
                self.mapping.update(mapping.attrib)
            layers = [(slide, links), (layout, layout_links), (master, master_links)]
            self.placeholders = [self.placeholder_map(layer) for layer in (layout, master)]
            parts = []
            for layer, rels in layers:
                bg = child(layer, "cSld/bg")
                if bg is not None:
                    props = child(bg, "bgPr")
                    background_ref = child(bg, "bgRef")
                    color = self.fill(props) or self.color(background_ref, "#fff")
                    if number(background_ref, "idx") > 1001:
                        self.lose("일부 테마 배경은 단색으로 표시됩니다")
                    parts.append(f'<div style="position:absolute;inset:0;background:{color}">'
                                 f'{self.picture(child(props, "blipFill"), rels, keep_place=False)}</div>')
                    break
            for layer, rels in reversed(layers):
                if layer is None:
                    continue
                if layer is master and any(not enabled(n.get("showMasterSp", "1"))
                                           for n in (slide, layout) if n is not None):
                    continue
                tree = child(layer, "cSld/spTree")
                if tree is not None:
                    parts.append(self.shapes(tree, rels, layer is slide))
                elif layer is slide:
                    self.lose("배치 정보가 없어 텍스트와 이미지를 기본 순서로 표시합니다")
                    for line in paragraphs(slide):
                        parts.append(f'<p {self.deck.unit()}>{escape(line)}</p>')
                    for blip in slide.findall(".//{*}blip"):
                        try:
                            images = self.image_layers(blip, rels)
                            if images and (len(images) > 1 or images[0][1:] != ((0, 0, 1, 1), False)):
                                raise CannotDraw("EMF/WMF 그림은 변환하지 못해 자리만 표시했습니다")
                        except CannotDraw as exc:
                            self.lose(str(exc))
                        else:
                            parts += [f'<img src="{src}" alt="" style="max-width:100%;max-height:100%">'
                                      for src, *_ in images]
                kinds = {tag(n) for n in layer.iter()}
                if kinds & {"timing", "transition", "videoFile", "audioFile", "hlinkClick"}:
                    self.lose("애니메이션, 링크, 미디어는 정적으로 단순화됩니다")
                if kinds & {"effectDag", "scene3d", "sp3d", "innerShdw", "glow", "softEdge", "reflection", "prstTxWarp",
                            "prstShdw", "blur", "fillOverlay"}:
                    self.lose("입체, 안쪽 그림자, 네온, 반사, 글자 변형 같은 효과는 생략됩니다")
            notes, _ = self.related(links, "notesSlides")
            lines = []
            if notes is not None:
                for shape in notes.findall(".//{*}sp"):
                    if shape.find(".//{*}ph[@type='body']") is not None:
                        lines.extend(paragraphs(shape))
            self.deck.add(width, height, "".join(parts), "\n".join(lines), not enabled(slide.get("show", "1")))
        self.warn("설치된 글꼴에 따라 글자 폭과 줄바꿈이 달라질 수 있습니다.")

    @staticmethod
    def placeholder_map(layer):
        tree = child(layer, "cSld/spTree")
        result = {}
        if tree is not None:
            for shape in tree:
                ph = shape.find("./*/{*}nvPr/{*}ph")
                if ph is not None:
                    result.setdefault(ph.get("idx", "0"), shape)
                    result.setdefault(ph.get("type", "obj"), shape)
        return result

    def color(self, node, fallback="", base=""):
        if node is None:
            return fallback
        for spec in node:
            kind = tag(spec)
            value = spec.get("val", "")
            if kind == "schemeClr":
                if value == "phClr":
                    value = base.lstrip("#")
                else:
                    value = self.palette.get(self.mapping.get(value, value), "")
            elif kind == "sysClr":
                value = spec.get("lastClr", "")
            elif kind == "prstClr":
                value = PRESET_COLORS.get(value, "")
            elif kind != "srgbClr":
                continue
            if not re.fullmatch("[0-9a-fA-F]{6}", value):
                self.lose("일부 테마 색상은 기본색으로 표시됩니다")
                return fallback
            if not len(spec):
                return "#" + value
            rgb = [v / 255 for v in bytes.fromhex(value)]
            alpha = 1
            for transform in spec:
                factor = number(transform, "val") / 100000
                op = tag(transform)
                if op == "alpha":
                    alpha = factor
                elif op in ("lumMod", "lumOff"):
                    hue, light, sat = colorsys.rgb_to_hls(*rgb)
                    light = light * factor if op == "lumMod" else light + factor
                    rgb = colorsys.hls_to_rgb(hue, min(1, max(0, light)), sat)
                elif op in ("tint", "shade"):
                    rgb = [c * factor + (1 - factor if op == "tint" else 0) for c in rgb]
            return "#" + bytes(round(255 * min(1, max(0, c))) for c in (*rgb, alpha)).hex()
        return fallback

    def gradient(self, gradient, base):
        """The gradient as CSS. Its stops are kept as well, for shapes drawn as SVG."""
        angle = number(child(gradient, "lin"), "ang") / 60000
        points = gradient.findall("./{*}gsLst/{*}gs")
        # A theme fill may be reused by every shape on every slide.
        if not points or len(points) > 64:
            return base
        stops = sorted(((number(s, "pos") / 1000, self.color(s, "#fff", base)) for s in points), key=lambda stop: stop[0])
        radial = child(gradient, "path") is not None
        if radial:
            self.lose("원형이나 사각형 그라데이션은 가운데에서 퍼지는 원으로 근사합니다")
        listed = ",".join(f"{color} {position:g}%" for position, color in stops)
        css = f"radial-gradient(closest-side,{listed})" if radial else f"linear-gradient({angle + 90:g}deg,{listed})"
        self.gradients[css] = angle, stops, radial
        return css

    def fill(self, props, base=""):
        if child(props, "noFill") is not None:
            return "transparent"
        gradient = child(props, "gradFill")
        if gradient is not None:
            return self.gradient(gradient, base)
        pattern = child(props, "pattFill")
        if pattern is not None:
            self.lose("패턴 채우기는 단색으로 표시됩니다")
            # The colour that covers more of the pattern: the background, but for the dense ones.
            dense = re.match(r"dk|pct[5-9]\d|solid", pattern.get("prst", ""))
            return self.color(child(pattern, "fgClr" if dense else "bgClr")) or self.color(child(pattern, "fgClr"), base)
        return self.color(child(props, "solidFill"), base, base)

    def svg(self, css, out):
        """A fill as an SVG paint. A gradient's definition is added to `out` first."""
        if css in ("", "transparent"):
            return "none"
        if css not in self.gradients:
            return css
        angle, stops, radial = self.gradients[css]
        self.drawings += 1
        name = f"rp-fill-{self.drawings}"
        listed = "".join(f'<stop offset="{position:g}%" stop-color="{color}"/>' for position, color in stops)
        if radial:
            out.append(f'<defs><radialGradient id="{name}">{listed}</radialGradient></defs>')
        else:
            x, y = math.cos(math.radians(angle)), math.sin(math.radians(angle))
            reach = 2 * max(abs(x), abs(y))
            x, y = x / reach, y / reach
            out.append(f'<defs><linearGradient id="{name}" x1="{.5 - x:.3f}" y1="{.5 - y:.3f}" x2="{.5 + x:.3f}" '
                       f'y2="{.5 + y:.3f}">{listed}</linearGradient></defs>')
        return f"url(#{name})"

    def accent(self, index):
        value = self.palette.get(f"accent{index % 6 + 1}", "")
        return "#" + (value if re.fullmatch("[0-9a-fA-F]{6}", value) else "4472C4")

    def missing(self, message, alt=""):
        """Keep the place of something that cannot be drawn, and report it. The box holds no text,
        so nothing the author did not write is presented or published."""
        self.lose(message)
        label = "변환하지 못한 개체" + (f": {alt}" if alt else "")
        return (f'<div role="img" aria-label="{label}" style="position:absolute;inset:0;border:2px dashed #8a8f98;'
                'background:repeating-linear-gradient(45deg,#8a8f9822 0 8px,transparent 8px 16px)"></div>')

    def image_layers(self, blip, links):
        """The picture's assets as (name, place in fractions of the picture, whether it multiplies what is
        below), from back to front. Raises CannotDraw, with the report's words, when it has none."""
        path = links.get(attr([blip], REL + "embed"), "")
        vector = links.get(attr([n for n in blip.iter() if tag(n) == "svgBlip"], REL + "embed"), "") if blip is not None else ""
        if vector and not (path.lower().endswith((".png", ".jpg", ".jpeg", ".gif")) and path in self.archive.NameToInfo):
            path = vector
        if path.lower().endswith((".emf", ".wmf")):
            if path not in self.images:
                try:
                    self.images[path] = self.deck.layers(self.read(path)) if self.deck.metafiles else None
                except (CannotDraw, KeyError):
                    self.images[path] = None
            if self.images[path] is None:
                raise CannotDraw("EMF/WMF 그림은 변환하지 못해 자리만 표시했습니다")
            return self.images[path]
        if not path.startswith("ppt/media/") or not path.lower().endswith((".png", ".jpg", ".jpeg", ".gif", ".svg")):
            raise CannotDraw("외부 연결 또는 지원하지 않는 형식의 이미지는 자리만 표시했습니다")
        if path not in self.archive.NameToInfo:
            raise CannotDraw("파일에 없는 이미지는 자리만 표시했습니다")
        if path not in self.images:
            if path.lower().endswith(".svg"):
                try:
                    self.images[path] = self.deck.drawing(self.read(path))
                except CannotDraw:
                    self.images[path] = ""
            else:
                self.images[path] = self.deck.image(self.read(path))
        if not self.images[path]:
            raise CannotDraw("안전하게 읽을 수 없는 SVG 그림은 자리만 표시했습니다")
        return [(self.images[path], (0, 0, 1, 1), False)]

    def picture(self, fill, links, alt="", keep_place=True):
        if fill is None:
            return ""
        blip = child(fill, "blip")
        try:
            layers = self.image_layers(blip, links)
        except CannotDraw as exc:
            if keep_place:
                return self.missing(str(exc), alt)
            self.lose(str(exc).replace("자리만 표시했습니다", "배경에서 생략됩니다"))
            return ""
        crop = child(fill, "srcRect")
        left, top, right, bottom = [number(crop, key) / 100000 for key in "ltrb"]
        w, h = 1 - left - right, 1 - top - bottom
        if min(w, h) <= 0:
            raise ValueError("PPTX 이미지 자르기 영역을 확인하세요.")
        alpha = number(child(blip, "alphaModFix"), "amt", 100000) / 100000
        if child(fill, "tile") is not None:
            self.lose("바둑판식 이미지는 한 장으로 표시됩니다")
        if any(tag(n) not in ("alphaModFix", "extLst") for n in blip):
            self.lose("그림의 색 보정은 생략됩니다")
        images = "".join(
            f'<img src="{src}" alt="{alt if not i else ""}" style="position:absolute;left:{-100*(left-x)/w:g}%;'
            f'top:{-100*(top-y)/h:g}%;width:{100*wide/w:g}%;height:{100*high/h:g}%;opacity:{alpha:g}'
            f'{";mix-blend-mode:multiply" if multiply else ""}">'
            for i, (src, (x, y, wide, high), multiply) in enumerate(layers))
        return images and f'<div style="position:absolute;inset:0;overflow:hidden;border-radius:inherit">{images}</div>'

    def objects(self, tree):
        """The drawable children of a tree, with one branch taken of each alternative content."""
        known = lambda n: tag(n) in OBJECTS and (tag(n) != "graphicFrame" or preview(n) is not None or any(
            child(n, "graphic/graphicData/" + kind) is not None for kind in ("tbl", "chart")))
        for node in tree:
            kind = tag(node)
            if kind in OBJECTS:
                branch = [node]
            elif kind == "AlternateContent":
                choice, fallback = [list(n) if n is not None else [] for n in (child(node, "Choice"), child(node, "Fallback"))]
                # A choice this converter knows, then the picture saved for older apps, then the choice's place.
                # An equation is kept as the picture older apps get.
                usable = choice and all(known(n) and n.find(".//{*}oMath") is None for n in choice)
                branch = choice if usable or not any(tag(n) in OBJECTS for n in fallback) else fallback
                branch = [n for n in branch if tag(n) in OBJECTS]
            else:
                branch = []
            if not branch and kind not in ("nvGrpSpPr", "grpSpPr", "extLst"):
                self.lose("지원하지 않는 개체 또는 대체 콘텐츠는 생략됩니다")
            for item in branch:
                # A damaged position refuses the document, but not in an object earlier versions left out.
                new = kind == "AlternateContent" or tag(item) == "graphicFrame" and child(item, "graphic/graphicData/tbl") is None
                if new and not placed(item):
                    self.lose("위치 값이 손상된 개체는 생략됩니다")
                else:
                    yield item

    def shapes(self, tree, links, foreground, depth=0, group=Group()):
        if depth > 32:
            raise ValueError("도형 그룹이 너무 깊습니다.")
        parts = []
        for shape in self.objects(tree):
            kind = tag(shape)
            if enabled(attr([shape.find("./*/{*}cNvPr")], "hidden")):
                continue
            ph = shape.find("./*/{*}nvPr/{*}ph")
            chain = [shape]
            role = ""
            if ph is not None:
                if not foreground:
                    continue
                layout = self.placeholders[0].get(ph.get("idx", "0"))
                layout_ph = layout.find("./*/{*}nvPr/{*}ph") if layout is not None else None
                role = attr([ph, layout_ph], "type", "obj")
                master_type = {"ctrTitle": "title", "subTitle": "body", "obj": "body"}.get(role, role)
                chain.extend([layout, self.placeholders[1].get(master_type)])
            props = [child(n, "spPr") for n in chain]
            if kind == "grpSp":
                xfrm = child(shape, "grpSpPr/xfrm")
            elif kind == "graphicFrame":
                xfrm = child(shape, "xfrm")
            else:
                xfrm = first(props, "xfrm")
            off, ext = child(xfrm, "off"), child(xfrm, "ext")
            x, y = number(off, "x") * self.scale - group.x, number(off, "y") * self.scale - group.y
            w, h = number(ext, "cx") * self.scale, number(ext, "cy") * self.scale
            if ext is None:
                self.lose("위치 정보가 없는 요소는 기본 위치에 배치됩니다")
                w, h = 960, 120
            rot = number(xfrm, "rot") / 60000
            flip = [-1 if enabled(attr([xfrm], key)) else 1 for key in ("flipH", "flipV")]
            # The group's scale goes into the child's own box, so lines and letters keep their size.
            # A child turned on its side is stretched along the other axis.
            cx, cy = (x + w / 2) * group.sx, (y + h / 2) * group.sy
            sideways = 45 <= rot % 180 < 135
            w, h = w * (group.sy if sideways else group.sx), h * (group.sx if sideways else group.sy)
            style = box(*[round(v, 2) for v in (cx - w / 2, cy - h / 2, w, h)])
            if kind == "grpSp":
                if rot or -1 in flip:
                    style += f"transform:rotate({rot:g}deg) scale({flip[0]},{flip[1]});"
                offset, extent = child(xfrm, "chOff"), child(xfrm, "chExt")
                cw = number(extent, "cx") * self.scale or w or 1
                ch = number(extent, "cy") * self.scale or h or 1
                fill = self.fill(child(shape, "grpSpPr")) or group.fill
                style += self.shadow([], [child(shape, "grpSpPr")])
                inner = Group(w / cw, h / ch, number(offset, "x") * self.scale, number(offset, "y") * self.scale,
                              group.mx * flip[0], group.my * flip[1], fill)
                content = self.shapes(shape, links, foreground, depth + 1, inner)
            else:
                if rot:
                    style += f"transform:rotate({rot:g}deg);"
                if kind == "graphicFrame":
                    content = self.frame(shape, links, w, h, group)
                else:
                    css, content, area = self.outline(shape, chain, props, w, h, flip, links, group)
                    style += css
                    text = self.text([child(n, "txBody") for n in chain], role, first(chain, "style/fontRef"),
                                     width=area[2] - area[0])
                    content += self.place_text(text, area, w, h, flip, group)
            parts.append(f'<div style="{style}">{content}</div>')
        return "".join(parts)

    @staticmethod
    def place_text(text, area, w, h, flip, group):
        """Put text into the shape's text rectangle. Flipping a shape moves that rectangle but never
        mirrors the letters; flipping it upside down turns them half round, as PowerPoint does."""
        left, top, right, bottom = area
        if flip[0] < 0:
            left, right = w - right, w - left
        if flip[1] < 0:
            top, bottom = h - bottom, h - top
        turn = f"scale({group.mx},{group.my})" if group.mx < 0 or group.my < 0 else ""
        turn += " rotate(180deg)" if flip[1] < 0 else ""
        if not text or not turn and max(abs(left), abs(top), abs(w - right), abs(h - bottom)) < 0.5:
            return text
        style = box(*[round(v, 2) for v in (left, top, max(0, right - left), max(0, bottom - top))])
        return f'<div style="{style}{f"transform:{turn.strip()};" if turn else ""}">{text}</div>'

    def frame(self, shape, links, w, h, group):
        """A table, a chart, or the saved picture of an embedded object."""
        data = child(shape, "graphic/graphicData")
        table = child(data, "tbl")
        if table is not None:
            return self.table(table, group.sx, group.sy)
        chart = child(data, "chart")
        if chart is not None:
            return self.chart(links.get(chart.get(REL + "id"), ""), w, h, alt_text(shape))
        picture = preview(shape)
        if picture is not None:
            return self.picture(child(picture, "blipFill"), links, alt_text(shape))
        if shape.find(".//{*}oleObj") is not None:
            return self.missing("포함된 개체는 자리만 표시했습니다", alt_text(shape))
        return self.missing("SmartArt와 지원하지 않는 개체는 자리만 표시했습니다", alt_text(shape))

    def chart(self, path, w, h, alt):
        failed = "지원하지 않는 종류이거나 저장된 값이 없는 차트는 자리만 표시했습니다"
        if not path.startswith("ppt/charts/") or path not in self.archive.NameToInfo:
            return self.missing(failed, alt)
        keep = self.palette, self.mapping
        try:
            root, linked = self.xml(path), self.relationships(path).values()
            override = next((p for p in linked if p.startswith("ppt/theme/")), None)
            colors = child(self.xml(override), "clrScheme") if override else None
            if colors is not None:
                self.palette = {**self.palette, **{tag(c): c[0].get("lastClr", c[0].get("val", "")) for c in colors if len(c)}}
            mapping = child(root, "clrMapOvr")
            if mapping is not None:
                self.mapping = {**self.mapping, **mapping.attrib}
            chart = Chart(root, self, w, h)
            drawn = chart.draw()
        except LimitError:
            raise
        except (CannotDraw, ArithmeticError, KeyError, ParseError, ValueError):
            return self.missing(failed, alt)  # a damaged chart does not stop the rest of the deck
        finally:
            self.palette, self.mapping = keep
        self.lose("차트는 저장된 값으로 그린 그림이라 글자를 편집할 수 없고 레이블 위치가 다를 수 있습니다")
        if chart.left_out:
            self.lose("차트의 추세선, 오차 막대, 데이터 표 같은 보조 요소는 생략됩니다")
        family = self.family([], "minor")
        return (f'<svg role="img" aria-label="{alt or "차트"}" width="{w:.1f}" height="{h:.1f}" '
                f'style="position:absolute;left:0;top:0;overflow:visible;font-family:{family}">{drawn}</svg>')

    def shadow(self, chain, props):
        """The outer shadow as a CSS filter, from the shape or its theme effect."""
        effects, base = first(props, "effectLst"), ""
        if effects is None:
            ref = first(chain, "style/effectRef")
            index = number(ref, "idx")
            listed = child(self.theme, "fmtScheme/effectStyleLst")
            if listed is None or not 0 < index <= len(listed):
                return ""
            effects, base = child(listed[index - 1], "effectLst"), self.color(ref)
        shadow = child(effects, "outerShdw")
        if shadow is None:
            return ""
        far, angle = detail(shadow, "dist") * self.scale, math.radians(detail(shadow, "dir") / 60000)
        return (f"filter:drop-shadow({far * math.cos(angle):.1f}px {far * math.sin(angle):.1f}px "
                f'{detail(shadow, "blurRad") * self.scale / 2:.1f}px {self.color(shadow, "#0006", base)});')

    def geometry(self, shape, props, w, h):
        """(preset name or "", paths, text rectangle) of a shape; a rectangle when it cannot be drawn."""
        node = next((n for p in props if p is not None for n in p if tag(n) in ("prstGeom", "custGeom")), None)
        name = "line" if node is None and tag(shape) == "cxnSp" else "rect" if node is None else node.get("prst", "rect")
        try:
            if node is not None and tag(node) == "custGeom":
                if self.freeform_left <= 0:
                    raise CannotDraw("document budget")
                paths, area, used = pptx_shapes.freeform(node, w, h, self.scale)
                self.freeform_left -= used
                return "", paths, area
            found = pptx_shapes.preset(node, name, w, h)
            if found:
                return (name, *found)
        except (CannotDraw, ArithmeticError):
            pass
        self.lose("지원하지 않거나 너무 복잡한 도형은 사각형으로 표시됩니다")
        # A box too large to draw a path for still gets its rectangle.
        w, h = [min(max(side, 0), 1e6) for side in (w, h)]
        return ("rect", *pptx_shapes.preset(None, "rect", w, h))

    def outline(self, shape, chain, props, w, h, flip, links, group):
        """(CSS for the shape's box, its drawing, text rectangle)."""
        name, paths, area = self.geometry(shape, props, w, h)
        open_line = tag(shape) == "cxnSp" or name == "line"
        fill = "" if open_line else self.shape_fill(chain, props, group)
        line, size, color = self.outline_line(chain, props)
        shadow = self.shadow(chain, props)
        picture = self.picture(child(shape, "blipFill") if tag(shape) == "pic" else first(props, "blipFill"),
                               links, alt_text(shape) if tag(shape) == "pic" else "")
        mirror = f"transform:scale({flip[0]},{flip[1]});" if -1 in flip else ""
        if picture:
            clip = "" if name == "rect" else f"clip-path:path(evenodd,'{''.join(p.d for p in paths)}');"
            if clip or mirror:
                picture = f'<div style="position:absolute;inset:0;{clip}{mirror}">{picture}</div>'
            if shadow:
                picture = f'<div style="position:absolute;inset:0;{shadow}">{picture}</div>'
                shadow = ""
        filled = fill not in ("", "transparent")
        turned = mirror and fill in self.gradients  # CSS would keep the gradient's direction
        if not color and not shadow and not picture and not turned and name in ("rect", "ellipse"):
            round_box = "border-radius:50%;" if name == "ellipse" else ""
            return (f"background:{fill};{round_box}" if filled else ""), "", area
        if not color and not filled:
            return "", picture, area
        out, css = [], ""
        if picture and filled:  # behind a transparent picture, not over it
            if name == "rect":
                css = f"background:{fill};"
            else:
                under = []
                ink = self.svg(fill, under)
                under.extend(f'<path d="{p.d}" fill="{ink}" fill-rule="evenodd"/>' for p in paths if p.fill != "none")
                picture = (f'<svg aria-hidden="true" width="{max(w, 1):.2f}" height="{max(h, 1):.2f}" style="position:absolute;'
                           f'left:0;top:0;transform-origin:{w / 2:.2f}px {h / 2:.2f}px;{mirror}">{"".join(under)}</svg>{picture}')
            fill = ""
        ink, pen = self.svg(fill, out), self.svg(color, out)
        dash = DASHES.get(attr([child(line, "prstDash")], "val"), "")
        if attr([line], "cmpd", "sng") != "sng":
            self.lose("겹선은 한 줄로 표시됩니다")
        if dash:
            dash = ' stroke-dasharray="' + " ".join(f"{float(n) * max(size, 1):.1f}" for n in dash.split()) + '"'
        heads = []
        for path in paths:
            d = path.d
            if path.stroke and color and line is not None and not path.closed and len(path.points) == 1 and len(path.points[0]) > 1:
                d, heads_here = self.arrowheads(path, line, size, pen)
                heads.extend(heads_here)
            paint = "none" if path.fill == "none" or open_line else ink
            stroke = f' stroke="{pen}" stroke-width="{size:.2f}"{dash}' if path.stroke and color else ""
            out.append(f'<path d="{d}" fill="{paint}" fill-rule="evenodd"{stroke}/>')
            shade = {"darken": ("#000", .4), "darkenLess": ("#000", .2), "lighten": ("#fff", .4), "lightenLess": ("#fff", .2)}
            if path.fill in shade and paint != "none":
                out.append('<path d="{}" fill="{}" fill-opacity="{}"/>'.format(d, *shade[path.fill]))
        # Drawn over the box without taking part in its layout; the text comes after it.
        return css, (f'{picture}<svg aria-hidden="true" width="{max(w, 1):.2f}" height="{max(h, 1):.2f}" '
                    f'style="position:absolute;left:0;top:0;overflow:visible;transform-origin:{w / 2:.2f}px {h / 2:.2f}px;'
                    f'{mirror}{shadow}">{"".join(out + heads)}</svg>'), area

    def shape_fill(self, chain, props, group):
        for item in props:
            fill = group.fill if child(item, "grpFill") is not None else self.fill(item)
            if fill:
                return fill
            if child(item, "blipFill") is not None:
                return ""
        ref = first(chain, "style/fillRef")
        index = number(ref, "idx")
        base = self.color(ref) if index else ""
        styles = child(self.theme, "fmtScheme/fillStyleLst")
        if styles is None or not 0 < index <= len(styles):
            return base
        template = styles[index - 1]
        return (self.gradient(template, base) if tag(template) == "gradFill" else self.color(template, base, base)) or base

    def outline_line(self, chain, props):
        """(the shape's own line element, width in pixels, colour or "" for no line)."""
        line = first(props, "ln")
        ref = first(chain, "style/lnRef")
        index = number(ref, "idx")
        lines = child(self.theme, "fmtScheme/lnStyleLst")
        template = lines[index - 1] if lines is not None and 0 < index <= len(lines) else None
        size = number(line, "w", number(template, "w", 9525)) * self.scale
        base = self.color(ref) if index else ""
        color = self.fill(line) or self.fill(template, base) or base
        return line, size, "" if color == "transparent" else color

    @staticmethod
    def arrowheads(path, line, size, pen):
        """The path, shortened under its arrowheads, and the heads as SVG."""
        points, d, heads = path.points[0], path.d, []
        for key, tip, rest in (("headEnd", points[0], points[1:]), ("tailEnd", points[-1], points[-2::-1])):
            before = next((p for p in rest if p != tip), tip)
            end = child(line, key)
            kind = attr([end], "type", "none")
            if kind == "none":
                continue
            unit = max(size, 2.8)
            long, wide = [{"sm": 2, "lg": 5}.get(end.get(k), 3) * unit for k in ("len", "w")]
            dx, dy = tip[0] - before[0], tip[1] - before[1]
            length = math.hypot(dx, dy) or 1
            cos, sin = dx / length, dy / length
            at = lambda back, side: f"{tip[0] - back * cos - side * sin:.2f} {tip[1] - back * sin + side * cos:.2f}"
            if kind == "arrow":
                heads.append(f'<path d="M{at(long, wide / 2)}L{at(0, 0)}L{at(long, -wide / 2)}" fill="none" '
                             f'stroke="{pen}" stroke-width="{size:.2f}"/>')
                continue
            if kind == "oval":
                heads.append(f'<ellipse cx="{tip[0]:.2f}" cy="{tip[1]:.2f}" rx="{long / 2:.2f}" ry="{wide / 2:.2f}" '
                             f'transform="rotate({math.degrees(math.atan2(dy, dx)):.1f} {tip[0]:.2f} {tip[1]:.2f})" fill="{pen}"/>')
                continue
            if kind == "diamond":
                heads.append(f'<path d="M{at(long / 2, 0)}L{at(0, wide / 2)}L{at(-long / 2, 0)}L{at(0, -wide / 2)}Z" fill="{pen}"/>')
                continue
            notch = f"L{at(long * .6, 0)}" if kind == "stealth" else ""
            heads.append(f'<path d="M{at(0, 0)}L{at(long, wide / 2)}{notch}L{at(long, -wide / 2)}Z" fill="{pen}"/>')
            if length > long:  # keep the line's square end from showing past the tip
                old, new = f"{tip[0]:.2f} {tip[1]:.2f}", at(long * .6, 0)
                if key == "headEnd" and d.startswith("M" + old):
                    d = "M" + new + d[1 + len(old):]
                elif key == "tailEnd" and d.endswith(old):
                    d = d[:-len(old)] + new
        return d, heads

    def table_style(self, table):
        """The table's named style from the presentation, or None."""
        name = child(table, "tblPr/tableStyleId")
        if name is None or not (name.text or "").strip("{}0- \n"):
            return None
        if self.styles is None:
            self.styles = {}
            try:
                self.styles = {s.get("styleId"): s for s in self.xml("ppt/tableStyles.xml")}
            except LimitError:
                raise
            except (KeyError, ParseError, ValueError):
                pass  # reported below for each table that names a style
        name = name.text.strip()
        if name not in self.styles:
            self.styles[name] = built_in_style(name)
        style = self.styles[name]
        if style is None and name != PLAIN_STYLE:
            self.lose("읽을 수 없거나 파일에 없는 표 스타일은 생략됩니다")
        return style

    @staticmethod
    def table_regions(props, row, column, rows, columns):
        """The style parts that apply to a cell, the strongest first."""
        on = lambda key: enabled(attr([props], key))
        regions = [name for name, applies in (
            ("firstRow", row == 0), ("lastRow", row == rows - 1), ("firstCol", column == 0),
            ("lastCol", column == columns - 1)) if on(name) and applies]
        if on("bandRow") and not {"firstRow", "lastRow"} & set(regions):
            regions.append("band1H" if (row - on("firstRow")) % 2 == 0 else "band2H")
        if on("bandCol") and not {"firstCol", "lastCol"} & set(regions):
            regions.append("band1V" if (column - on("firstCol")) % 2 == 0 else "band2V")
        return regions + ["wholeTbl"]

    def border(self, node):
        """(width in pixels, CSS line style, colour) of `a:ln` or of a style's reference to a theme line."""
        width, ref = detail(node, "w", 12700), None
        if tag(node) == "lnRef":
            lines, index = child(self.theme, "fmtScheme/lnStyleLst"), detail(node, "idx")
            if index <= 0:
                return 0, "none", ""
            ref = self.color(node, "#000")
            width = detail(lines[index - 1], "w", 9525) if lines is not None and index <= len(lines) else 9525
        color = ref or self.fill(node) or "#000"
        dash = attr([child(node, "prstDash")], "val", "solid")
        if color == "transparent" or not width:
            return 0, "none", ""
        kind = "solid" if dash == "solid" else "dotted" if dash in ("dot", "sysDot") else "dashed"
        return width * self.scale, kind, self.flat(color)

    def flat(self, css):
        """A gradient's first colour, where CSS takes a plain colour only."""
        return self.gradients[css][1][0][1] if css in self.gradients else css

    def styled_edge(self, style, regions, side, inner):
        """The line a table style gives one side of a cell. Sides between cells use the inner lines."""
        across = "insideV" if side in ("left", "right") else "insideH"
        for region in regions:
            borders = child(style, region + "/tcStyle/tcBdr")
            # Only the whole table and its bands continue past this cell's side.
            names = (across,) if inner and region == "wholeTbl" else (side, across) if inner else (side,)
            for name in names:
                found = child(borders, name)
                if found is not None and len(found):
                    return found[0]
        return None

    @staticmethod
    def styled_text(style, regions):
        """The style's text colour and weight as run defaults."""
        result = Element(DRAWING + "defRPr")
        for region in regions:
            text = child(style, region + "/tcTxStyle")
            if text is None:
                continue
            for key in ("b", "i"):
                if key not in result.attrib and text.get(key) in ("on", "off"):
                    result.set(key, "1" if text.get(key) == "on" else "0")
            color = next((n for n in text if tag(n).endswith("Clr")), None)
            if color is not None and not len(result):
                fill = Element(DRAWING + "solidFill")
                fill.append(color)
                result.append(fill)
        return result

    def table(self, table, sx, sy):
        """Rows are at least as high as saved and grow with their text, as in PowerPoint. The frame's own
        height is ignored: some tools never update it. `sx` and `sy` are the scale of the group around it."""
        style, look = self.table_style(table), child(table, "tblPr")
        columns = [number(col, "w") * self.scale * sx for col in table.findall("./{*}tblGrid/{*}gridCol")]
        listed = table.findall("./{*}tr")
        rows = []
        for i, row in enumerate(listed):
            cells = []
            line = row.findall("./{*}tc")
            for j, cell in enumerate(line):
                if enabled(cell.get("hMerge")) or enabled(cell.get("vMerge")):
                    continue
                props = child(cell, "tcPr")
                across, down = max(1, number(cell, "gridSpan", 1)), max(1, number(cell, "rowSpan", 1))
                regions = self.table_regions(look, i, j, len(listed), len(line)) if style is not None else []
                fill = self.fill(props)
                if not fill:
                    fill = next((value for region in regions if (value := self.fill(
                        child(style, region + "/tcStyle/fill")) or self.color(child(style, region + "/tcStyle/fillRef")))), "")
                align = {"ctr": "middle", "b": "bottom"}.get(attr([props], "anchor"), "top")
                css = f'background:{fill or "transparent"};vertical-align:{align};'
                inner = {"left": j > 0, "right": j + across < len(line), "top": i > 0, "bottom": i + down < len(listed)}
                for side, key in zip(("left", "right", "top", "bottom"), "LRTB"):
                    edge = child(props, "ln" + key)
                    if edge is None and regions:
                        edge = self.styled_edge(style, regions, side, inner[side])
                    if edge is not None:
                        width, kind, color = self.border(edge)
                        if color:
                            css += f"border-{side}:{width:g}px {kind} {color};"
                if child(props, "blipFill") is not None:
                    self.lose("표 칸의 그림 채우기는 생략됩니다")
                if any(child(n, "noFill") is None and len(n) for n in (child(props, "lnTlToBr"), child(props, "lnBlToTr"))
                       if n is not None):
                    self.lose("표 칸의 대각선은 생략됩니다")
                body = self.text([child(cell, "txBody")], "", None, props,
                                 width=sum(columns[j:j + across]), styled=self.styled_text(style, regions) if regions else None)
                cells.append(f'<td {self.deck.unit()} colspan="{across}" rowspan="{down}" style="{css}">{body}</td>')
            rows.append(f'<tr style="height:{number(row, "h") * self.scale * sy:g}px">{"".join(cells)}</tr>')
        grid = "".join(f'<col style="width:{width:g}px">' for width in columns)
        return ('<table class="doc-table" style="width:100%">'
                f'<colgroup>{grid}</colgroup><tbody>{"".join(rows)}</tbody></table>')

    def text(self, bodies, role, font_ref, cell=None, width=None, styled=None):
        """The text of a shape or table cell. `width` is the room it has, `styled` the run defaults
        of a table style."""
        body = bodies[0]
        if body is None:
            return ""
        body_props = [child(n, "bodyPr") for n in bodies]
        anchor = attr([cell] + body_props, "anchor")
        align = {"ctr": "center", "b": "flex-end"}.get(anchor, "flex-start")
        style = f"justify-content:{align};"
        margins = {}
        for side, key in zip(("left", "top", "right", "bottom"), "ltrb"):
            margin = attr([cell], "mar" + key.upper(), attr(body_props, key + "Ins", 91440 if key in "lr" else 45720))
            margins[side] = integer(margin) * self.scale
        # Margins wider than the shape (a small badge) leave no line at all; PowerPoint then lets the
        # text run over them.
        narrow = width is not None and margins["left"] + margins["right"] >= width * 0.9
        if narrow:
            margins["left"] = margins["right"] = 0
        for side, margin in margins.items():
            style += f"padding-{side}:{margin:g}px;"
        if attr([cell] + body_props, "vert", "horz") != "horz":
            self.lose("세로쓰기와 회전된 글자는 가로쓰기로 표시될 수 있습니다")
        if detail(next((n for n in body_props if n is not None and "numCol" in n.attrib), None), "numCol", 1) > 1:
            self.lose("여러 단으로 나눈 글은 한 단으로 표시됩니다")
        factor = number(first(body_props, "normAutofit"), "fontScale", 100000) / 100000
        heading = role in ("title", "ctrTitle")
        group = "titleStyle" if heading else ("bodyStyle" if role in ("body", "obj", "subTitle") else "otherStyle")
        lists = [child(n, "lstStyle") for n in bodies]
        lists.extend([child(self.master, "txStyles/" + group), self.defaults])
        result = []
        counts = {}
        for p in body.findall("./{*}p"):
            props = child(p, "pPr")
            level = number(props, "lvl") + 1
            levels = [props]
            for lst in lists:
                levels.extend([child(lst, f"lvl{level}pPr"), child(lst, "defPPr")])
            defaults = [child(n, "defRPr") for n in levels]
            # Shape font references take precedence over master/default text colors.
            defaults.insert(1 + 2 * len(bodies), font_ref)
            if styled is not None:
                defaults.insert(1, styled)
            alignment = {"ctr": "center", "r": "right", "just": "justify", "dist": "justify"}.get(
                attr(levels, "algn"), "left")
            css = f"text-align:{alignment};"
            if attr(body_props, "wrap") == "none" or narrow and alignment == "center":
                css += "white-space:pre;"
                if alignment in ("center", "right"):  # a longer line grows from its anchor, not to the right
                    css += f'min-width:100%;align-self:{"center" if alignment == "center" else "flex-end"};'
            indent = integer(attr(levels, "indent", 0)) * self.scale
            for key, prop in (("marL", "margin-left"), ("marR", "margin-right"), ("indent", "text-indent")):
                css += f"{prop}:{integer(attr(levels, key, 0))*self.scale:g}px;"
            for key, prop in (("spcBef", "margin-top"), ("spcAft", "margin-bottom"), ("lnSpc", "line-height")):
                if key == "spcBef" and not result:
                    continue  # PowerPoint ignores the space before the first paragraph of a box
                spacing = first(levels, key)
                points, percent = child(spacing, "spcPts"), child(spacing, "spcPct")
                if points is not None:
                    css += f"{prop}:{number(points, 'val')*127*self.scale:g}px;"
                elif percent is not None:
                    # 100% is the font's own line height, about 1.2 times its size.
                    unit, share = ("", 1.2) if key == "lnSpc" else ("em", 1)
                    amount = number(percent, "val") / 100000
                    css += f"{prop}:{amount*share:g}{unit};"
                    if key == "lnSpc" and 0 < amount < 1:
                        # Tighter lines lose room above the letters only; CSS takes half from below.
                        css += f"position:relative;top:{(amount-1)*share/2:g}em;"
            runs = []
            for run in p:
                if tag(run) == "br":
                    runs.append("<br>")
                elif run.find(".//{*}oMath") is not None or tag(run) == "oMath":
                    self.lose("수식은 생략됩니다")
                elif tag(run) in ("r", "fld", "t"):
                    t = run if tag(run) == "t" else child(run, "t")
                    if t is not None and t.text:
                        fonts = [child(run, "rPr")] + defaults
                        written = t.text
                        if tag(run) == "fld" and run.get("type") == "slidenum":
                            written = str(len(self.deck.sections) + 1)
                        face = attr([child(fonts[0], "sym")], "typeface")
                        written = symbols(written, face)
                        if any(0xF000 <= ord(c) <= 0xF0FF for c in written):
                            self.lose("일부 기호 글꼴의 문자는 다르게 보일 수 있습니다")
                        run_style = self.font(fonts, font_ref, factor, heading)
                        runs.append(f'<span style="{run_style}">{escape(written)}</span>')
            first_run = [child(p, "r/rPr"), child(p, "endParaRPr")] + defaults
            css += self.font(first_run, font_ref, factor, heading, whole=True)
            element = "h2" if heading and not result else "p"
            prefix = self.bullet(levels, level, counts, first_run, indent) if runs else ""
            text = prefix + ("".join(runs) or "<br>")
            result.append(f'<{element} {self.deck.unit()} style="{css}">{text}</{element}>')
        return f'<div class="doc-text" style="{style}">{"".join(result)}</div>'

    def bullet(self, levels, level, counts, fonts, indent):
        """The paragraph's bullet or number, as wide as its hanging indent. `counts` holds the running
        number of each level."""
        for deeper in [n for n in counts if n > level]:
            del counts[deeper]
        mark = next((c for n in levels if n is not None for c in n
                     if tag(c) in ("buNone", "buChar", "buAutoNum", "buBlip")), None)
        kind = tag(mark) if mark is not None else "buNone"
        face = attr([first(levels, "buFont")], "typeface")
        if kind == "buAutoNum":
            scheme = mark.get("type", "arabicPeriod")
            before, last = counts.get(level, ("", 0))
            count = last + 1 if before == scheme else min(32767, max(1, detail(mark, "startAt", 1)))
            counts[level] = scheme, count
            label, face = ordinal(count, scheme), ""
        else:
            counts.pop(level, None)
            label = symbols(mark.get("char", "")[:1], face, ascii_too=True) if kind == "buChar" else ""
            if kind == "buBlip":
                label, face = "•", ""
                self.lose("그림 글머리 기호는 점으로 표시됩니다")
            if label and 0xF000 <= ord(label) <= 0xF0FF:
                label = "•"
        if not label:
            return ""
        style = "display:inline-block;text-indent:0;letter-spacing:0;text-decoration:none;"
        if indent < 0:
            style += f"min-width:{-indent:g}px;"
        color = self.color(first(levels, "buClr"))
        if color:
            style += f"color:{color};"
        elif next((n for n in fonts if child(n, "solidFill") is not None), None) is fonts[0]:
            style += f'color:{self.color(child(fonts[0], "solidFill"), "#000")};'
        if face and face.lower() not in ("wingdings", "symbol") and re.fullmatch(r"[\w .()-]{1,100}", face):
            style += f"font-family:'{face}',sans-serif;"
        return f'<span style="{style}">{escape(label)}{"" if indent < -4 else " "}</span>'

    def font(self, props, ref, factor, heading, whole=False):
        """The CSS of a run, or with `whole` of its paragraph: what every run in it may override."""
        size = integer(attr(props, "sz", 3200 if heading else 1800)) * 127 * self.scale * factor
        weight = "bold" if enabled(attr(props, "b")) else "normal"
        italic = "italic" if enabled(attr(props, "i")) else "normal"
        color = "#000"
        for node in props:
            fill = node if node is ref else child(node, "solidFill")
            if fill is not None:
                color = self.color(fill, "#000")
                break
            if child(node, "gradFill") is not None:
                color = self.flat(self.fill(node)) or color
                self.lose(TEXT_EFFECTS)
                break
        link = None if whole else child(props[0], "hlinkClick")
        if link is not None and not any(tag(n) == "hlinkClr" and n.get("val") == "tx" for n in link.iter()):
            color = self.color(LINK, color)  # the theme's link colour wins over the run's own
        raised = 0 if whole else detail(next((p for p in props if p is not None and "baseline" in p.attrib), None), "baseline")
        lift, size = raised / 100000 * size, size * (2 / 3 if raised else 1)
        outline = child(props[0], "ln")
        if not whole and (outline is not None and child(outline, "noFill") is None or
                          child(props[0], "effectLst/outerShdw") is not None):
            self.lose(TEXT_EFFECTS)
        style = f"font-size:{size:g}px;font-weight:{weight};font-style:{italic};color:{color};"
        if not whole:
            lines = [name for key, none, name in (("u", "none", "underline"), ("strike", "noStrike", "line-through"))
                     if attr(props, key, none) != none or key == "u" and link is not None]
            if lines:
                style += f"text-decoration:{' '.join(lines)};"
            if raised:
                style += f"position:relative;top:{-lift:g}px;"  # unlike vertical-align, keeps the line's height
            spacing = detail(next((p for p in props if p is not None and "spc" in p.attrib), None), "spc")
            if spacing:
                style += f"letter-spacing:{spacing*127*self.scale:g}px;"
            caps = attr(props, "cap", "none")
            if caps != "none":
                # The stored text keeps the author's letters.
                style += "font-variant:small-caps;" if caps == "small" else "text-transform:uppercase;"
        return style + "font-family:" + self.family(props, attr([ref], "idx", "major" if heading else "minor")) + ";"

    def family(self, props, default):
        families = []
        for script in ("latin", "ea"):
            name = attr([first(props, script)], "typeface")
            family = default
            if name.startswith("+mj"):
                family = "major"
            elif name.startswith("+mn"):
                family = "minor"
            if not name or name.startswith("+"):
                theme = child(self.theme, "fontScheme/" + ("majorFont" if family == "major" else "minorFont"))
                name = attr([child(theme, script)], "typeface")
                if not name and theme is not None and script == "ea":
                    name = attr([theme.find("./{*}font[@script='Hang']")], "typeface")
            if re.fullmatch(r"[\w .()-]{1,100}", name):
                families.append("'" + name + "'")
                if script == "latin" and FIXED_WIDTH.search(name):
                    families += ["Menlo", "monospace"]  # before the Korean font, which has Latin letters too
        return ",".join(families + ["sans-serif"])


def render(request):
    deck = Deck()
    if "pptx" in request:
        path = Path(request["pptx"])
        if not path.is_file() or path.stat().st_size > LIMIT:
            raise ValueError("PPTX 파일 또는 크기를 확인하세요.")
        try:
            with zipfile.ZipFile(path) as archive:
                try:
                    PowerPoint(archive, deck).render()
                except LimitError:
                    # A document near the size limits keeps its place for EMF and WMF pictures instead.
                    deck = Deck()
                    deck.metafiles = None
                    PowerPoint(archive, deck).render()
        except (KeyError, ParseError, zipfile.BadZipFile, UnicodeError, RuntimeError) as exc:
            raise ValueError("PPTX 파일의 슬라이드 또는 연결된 리소스를 읽을 수 없습니다.") from exc
    else:
        deck.pdf(request["pages"])
    return deck.result(request.get("title", ""))
