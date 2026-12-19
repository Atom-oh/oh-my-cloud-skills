"""Render document pages directly on the fixed-height Remarp 4.0 canvas."""
import base64
import colorsys
import hashlib
import math
import re
import zipfile
from html import escape
from pathlib import Path
from xml.etree.ElementTree import ParseError

from rebuild import LIMIT, REL, Presentation, paragraphs


def child(node, path):
    if node is not None:
        return node.find("/".join("{*}" + part for part in path.split("/")))


def first(nodes, path):
    return next((item for node in nodes if (item := child(node, path)) is not None), None)


def attr(nodes, key, default=""):
    return next((node.get(key) for node in nodes if node is not None and key in node.attrib), default)


def tag(node):
    return node.tag.split("}")[-1]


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


class Deck:
    def __init__(self):
        self.assets = {}
        self.sections = []
        self.warnings = set()
        self.remaining = LIMIT
        self.html_remaining = LIMIT
        self.ratio = None
        self.units = 0

    def unit(self):
        self.units += 1
        if self.units > 0xfffff:
            raise ValueError("문서의 편집 요소가 너무 많습니다.")
        return f'data-rp-id="u{self.units:03x}"'

    def image(self, data):
        self.remaining -= len(data)
        if self.remaining < 0:
            raise ValueError("이미지가 너무 큽니다.")
        for header, ext in ((b"\x89PNG\r\n\x1a\n", "png"), (b"\xff\xd8", "jpg"), (b"GIF8", "gif")):
            if data.startswith(header):
                name = "images/" + hashlib.sha256(data).hexdigest() + "." + ext
                self.assets[name] = base64.b64encode(data).decode("ascii")
                return name
        raise ValueError("지원하지 않는 이미지입니다.")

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
        return {"html": html, "assets": self.assets, "notice": " ".join(sorted(self.warnings))}


class PowerPoint(Presentation):
    def __init__(self, archive, deck):
        super().__init__(archive)
        self.deck = deck
        self.warn = deck.warnings.add
        self.cache = {}
        # Each media part becomes one asset, so a picture reused by the master, a background or
        # many slides is read and charged against the limits once for this document.
        self.images = {}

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
                        self.warn("일부 테마 배경은 단색으로 표시됩니다.")
                    parts.append(f'<div style="position:absolute;inset:0;background:{color}">'
                                 f'{self.picture(child(props, "blipFill"), rels)}</div>')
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
                    self.warn("배치 정보가 없어 텍스트와 이미지를 기본 순서로 표시합니다.")
                    for line in paragraphs(slide):
                        parts.append(f'<p {self.deck.unit()}>{escape(line)}</p>')
                    for blip in slide.findall(".//{*}blip"):
                        src = self.image_source(blip, rels)
                        if src:
                            parts.append(f'<img src="{src}" alt="" style="max-width:100%;max-height:100%">')
                if any(tag(n) in ("timing", "transition", "effectDag", "scene3d", "sp3d",
                                  "outerShdw", "innerShdw", "glow", "softEdge", "reflection",
                                  "videoFile", "audioFile", "hlinkClick", "prstTxWarp") for n in layer.iter()):
                    self.warn("애니메이션, 링크, 미디어 또는 복잡한 효과는 정적으로 단순화됩니다.")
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
            elif kind != "srgbClr":
                continue
            if not re.fullmatch("[0-9a-fA-F]{6}", value):
                self.warn("일부 테마 색상은 기본색으로 표시됩니다.")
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
        self.warn("그라데이션은 선형으로 근사합니다.")
        angle = number(child(gradient, "lin"), "ang") / 60000 + 90
        # A theme fill may be reused by every shape on every slide.
        points = gradient.findall("./{*}gsLst/{*}gs")
        if len(points) > 64:
            return base
        stops = [f'{self.color(s, "#fff", base)} {number(s, "pos") / 1000:g}%'
                 for s in points]
        return f'linear-gradient({angle:g}deg,{",".join(stops)})' if stops else base

    def fill(self, props, base=""):
        if child(props, "noFill") is not None:
            return "transparent"
        gradient = child(props, "gradFill")
        if gradient is not None:
            return self.gradient(gradient, base)
        if child(props, "pattFill") is not None:
            self.warn("패턴 채우기는 단색으로 표시됩니다.")
            return self.color(child(props, "pattFill/fgClr"), base)
        return self.color(child(props, "solidFill"), base, base)

    def image_source(self, blip, links):
        path = links.get(attr([blip], REL + "embed"), "")
        if not path.startswith("ppt/media/") or not path.lower().endswith((".png", ".jpg", ".jpeg", ".gif")):
            self.warn("외부 연결 또는 지원하지 않는 형식의 이미지는 생략됩니다.")
            return ""
        if path not in self.images:
            self.images[path] = self.deck.image(self.read(path))
        return self.images[path]

    def picture(self, fill, links, alt=""):
        if fill is None:
            return ""
        blip = child(fill, "blip")
        src = self.image_source(blip, links)
        if not src:
            return ""
        crop = child(fill, "srcRect")
        left, top, right, bottom = [number(crop, key) / 100000 for key in "ltrb"]
        w, h = 1 - left - right, 1 - top - bottom
        if min(w, h) <= 0:
            raise ValueError("PPTX 이미지 자르기 영역을 확인하세요.")
        alpha = number(child(blip, "alphaModFix"), "amt", 100000) / 100000
        if child(fill, "tile") is not None:
            self.warn("바둑판식 이미지는 한 장으로 표시됩니다.")
        return ('<div style="position:absolute;inset:0;overflow:hidden;border-radius:inherit">'
                f'<img src="{src}" alt="{alt}" style="position:absolute;left:{-100*left/w:g}%;'
                f'top:{-100*top/h:g}%;width:{100/w:g}%;height:{100/h:g}%;opacity:{alpha:g}"></div>')

    def shapes(self, tree, links, foreground, depth=0):
        if depth > 32:
            raise ValueError("도형 그룹이 너무 깊습니다.")
        parts = []
        for shape in tree:
            kind = tag(shape)
            if kind in ("nvGrpSpPr", "grpSpPr", "extLst"):
                continue
            if kind not in ("sp", "pic", "cxnSp", "graphicFrame", "grpSp"):
                self.warn("지원하지 않는 개체 또는 대체 콘텐츠는 생략됩니다.")
                continue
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
            if kind == "graphicFrame" and child(shape, "graphic/graphicData/tbl") is None:
                self.warn("차트, SmartArt 및 포함된 개체는 생략됩니다.")
                continue
            props = [child(n, "spPr") for n in chain]
            if kind == "grpSp":
                xfrm = child(shape, "grpSpPr/xfrm")
            elif kind == "graphicFrame":
                xfrm = child(shape, "xfrm")
            else:
                xfrm = first(props, "xfrm")
            off, ext = child(xfrm, "off"), child(xfrm, "ext")
            x, y = number(off, "x") * self.scale, number(off, "y") * self.scale
            w, h = number(ext, "cx") * self.scale, number(ext, "cy") * self.scale
            if ext is None:
                self.warn("위치 정보가 없는 요소는 기본 위치에 배치됩니다.")
                w, h = 960, 120
            rot = number(xfrm, "rot") / 60000
            flip_x, flip_y = [-1 if enabled(attr([xfrm], key)) else 1 for key in ("flipH", "flipV")]
            style = box(x, y, w, h) + f"transform:rotate({rot:g}deg) scale({flip_x},{flip_y});"
            if kind == "grpSp":
                offset, extent = child(xfrm, "chOff"), child(xfrm, "chExt")
                cw = number(extent, "cx") * self.scale or w or 1
                ch = number(extent, "cy") * self.scale or h or 1
                dx, dy = -number(offset, "x") * self.scale, -number(offset, "y") * self.scale
                transform = f"scale({w/cw:g},{h/ch:g}) translate({dx:g}px,{dy:g}px)"
                content = (f'<div style="transform-origin:0 0;transform:{transform}">'
                           f'{self.shapes(shape, links, foreground, depth + 1)}</div>')
            elif kind == "graphicFrame":
                content = self.table(child(shape, "graphic/graphicData/tbl"))
            else:
                geometry, line = self.geometry(chain, props, w, h)
                style += geometry
                image_fill = child(shape, "blipFill") if kind == "pic" else first(props, "blipFill")
                content = line + self.picture(image_fill, links, alt_text(shape) if kind == "pic" else "")
                content += self.text([child(n, "txBody") for n in chain], role, first(chain, "style/fontRef"))
            parts.append(f'<div style="{style}">{content}</div>')
        return "".join(parts)

    def geometry(self, chain, props, width, height):
        if number(first(chain, "style/effectRef"), "idx"):
            self.warn("도형의 테마 효과는 단순화됩니다.")
        preset = attr([first(props, "prstGeom")], "prst", "rect")
        ref = first(chain, "style/fillRef")
        index = number(ref, "idx")
        base = self.color(ref) if index else ""
        styles = child(self.theme, "fmtScheme/fillStyleLst")
        fill = next((value for p in props if (value := self.fill(p))), "")
        if not fill and styles is not None and 0 < index <= len(styles):
            template = styles[index - 1]
            if tag(template) == "gradFill":
                fill = self.gradient(template, base)
            else:
                fill = self.color(template, base, base)
        style = f"background:{fill or base or 'transparent'};"
        line = first(props, "ln")
        ref = first(chain, "style/lnRef")
        index = number(ref, "idx")
        lines = child(self.theme, "fmtScheme/lnStyleLst")
        template = lines[index - 1] if lines is not None and 0 < index <= len(lines) else None
        size = number(line, "w", number(template, "w", 12700)) * self.scale
        color = self.fill(line) or self.fill(template, self.color(ref) if index else "")
        if child(line, "headEnd") is not None or child(line, "tailEnd") is not None:
            self.warn("연결선 끝의 화살표는 생략됩니다.")
        if line is not None and not color:
            color = "#000"
        if preset in ("line", "straightConnector1") or tag(chain[0]) == "cxnSp":
            if preset not in ("line", "straightConnector1"):
                self.warn("꺾은선과 곡선 연결선은 직선으로 표시됩니다.")
            angle = math.degrees(math.atan2(height, width))
            length = math.hypot(width, height)
            stroke = (f'<div style="width:{length:g}px;height:{size:g}px;background:{color or "#000"};'
                      f'transform-origin:0 0;transform:rotate({angle:g}deg) translateY(-50%)"></div>')
            return "", stroke
        if color:
            dash = attr([child(line, "prstDash")], "val")
            pattern = "solid" if dash in ("", "solid") else "dashed"
            style += f"border:{size:g}px {pattern} {color};"
        if preset == "ellipse":
            style += "border-radius:50%;"
        elif preset == "roundRect":
            style += f"border-radius:{min(width, height)/6:g}px;"
        elif preset == "triangle":
            style += "clip-path:polygon(50% 0,100% 100%,0 100%);"
        elif preset == "diamond":
            style += "clip-path:polygon(50% 0,100% 50%,50% 100%,0 50%);"
        elif preset != "rect" or first(props, "custGeom") is not None:
            self.warn("일부 도형과 자유형 경로는 사각형으로 표시됩니다.")
        return style, ""

    def table(self, table):
        self.warn("표의 테마, 셀 테두리 및 간격은 원본과 다를 수 있습니다.")
        columns = "".join(f'<col style="width:{number(col, "w") * self.scale:g}px">'
                          for col in table.findall("./{*}tblGrid/{*}gridCol"))
        rows = []
        for row in table.findall("./{*}tr"):
            cells = []
            for cell in row.findall("./{*}tc"):
                if enabled(cell.get("hMerge")) or enabled(cell.get("vMerge")):
                    continue
                props = child(cell, "tcPr")
                style = f'background:{self.fill(props) or "transparent"};'
                for side, key in zip(("left", "right", "top", "bottom"), "LRTB"):
                    line = child(props, "ln" + key)
                    if line is not None:
                        style += (f'border-{side}:{number(line, "w", 12700)*self.scale:g}px '
                                  f'solid {self.fill(line) or "#000"};')
                cells.append(f'<td {self.deck.unit()} colspan="{number(cell, "gridSpan", 1)}" '
                             f'rowspan="{number(cell, "rowSpan", 1)}" style="{style}">'
                             f'{self.text([child(cell, "txBody")], "", None, props)}</td>')
            rows.append(f'<tr style="height:{number(row, "h")*self.scale:g}px">{"".join(cells)}</tr>')
        return ('<table class="doc-table" style="width:100%;height:100%">'
                f'<colgroup>{columns}</colgroup><tbody>{"".join(rows)}</tbody></table>')

    def text(self, bodies, role, font_ref, cell=None):
        body = bodies[0]
        if body is None:
            return ""
        body_props = [child(n, "bodyPr") for n in bodies]
        anchor = attr([cell] + body_props, "anchor")
        align = {"ctr": "center", "b": "flex-end"}.get(anchor, "flex-start")
        style = f"justify-content:{align};"
        for side, key in zip(("left", "top", "right", "bottom"), "ltrb"):
            margin = attr([cell], "mar" + key.upper(), attr(body_props, key + "Ins", 91440 if key in "lr" else 45720))
            style += f"padding-{side}:{integer(margin)*self.scale:g}px;"
        if attr(body_props, "vert", "horz") != "horz":
            self.warn("세로쓰기와 회전된 글자는 가로쓰기로 표시될 수 있습니다.")
        factor = number(first(body_props, "normAutofit"), "fontScale", 100000) / 100000
        heading = role in ("title", "ctrTitle")
        group = "titleStyle" if heading else ("bodyStyle" if role in ("body", "obj", "subTitle") else "otherStyle")
        lists = [child(n, "lstStyle") for n in bodies]
        lists.extend([child(self.master, "txStyles/" + group), self.defaults])
        result = []
        for p in body.findall("./{*}p"):
            props = child(p, "pPr")
            level = number(props, "lvl") + 1
            levels = [props]
            for lst in lists:
                levels.extend([child(lst, f"lvl{level}pPr"), child(lst, "defPPr")])
            defaults = [child(n, "defRPr") for n in levels]
            # Shape font references take precedence over master/default text colors.
            defaults.insert(1 + 2 * len(bodies), font_ref)
            alignment = {"ctr": "center", "r": "right", "just": "justify", "dist": "justify"}.get(
                attr(levels, "algn"), "left")
            css = f"text-align:{alignment};"
            if attr(body_props, "wrap") == "none":
                css += "white-space:pre;"
            for key, prop in (("marL", "margin-left"), ("marR", "margin-right"), ("indent", "text-indent")):
                css += f"{prop}:{integer(attr(levels, key, 0))*self.scale:g}px;"
            for key, prop in (("spcBef", "margin-top"), ("spcAft", "margin-bottom"), ("lnSpc", "line-height")):
                spacing = first(levels, key)
                points, percent = child(spacing, "spcPts"), child(spacing, "spcPct")
                if points is not None:
                    css += f"{prop}:{number(points, 'val')*127*self.scale:g}px;"
                elif percent is not None:
                    unit = "" if key == "lnSpc" else "em"
                    css += f"{prop}:{number(percent, 'val')/100000:g}{unit};"
            bullet = next((n for n in levels if n is not None and any(tag(c) in
                           ("buNone", "buChar", "buAutoNum") for c in n)), None)
            prefix = attr([child(bullet, "buChar")], "char")[:1]
            if child(bullet, "buAutoNum") is not None:
                prefix = str(len(result) + 1) + "."
                self.warn("자동 번호 목록의 표기는 달라질 수 있습니다.")
            runs = []
            for run in p:
                if tag(run) == "br":
                    runs.append("<br>")
                elif tag(run) in ("r", "fld", "t"):
                    t = run if tag(run) == "t" else child(run, "t")
                    if t is not None and t.text:
                        run_style = self.font([child(run, "rPr")] + defaults, font_ref, factor, heading)
                        runs.append(f'<span style="{run_style}">{escape(t.text)}</span>')
            css += self.font([child(p, "r/rPr"), child(p, "endParaRPr")] + defaults, font_ref, factor, heading)
            element = "h2" if heading and not result else "p"
            text = (escape(prefix) + " " if prefix and runs else "") + ("".join(runs) or "<br>")
            result.append(f'<{element} {self.deck.unit()} style="{css}">{text}</{element}>')
        return f'<div class="doc-text" style="{style}">{"".join(result)}</div>'

    def font(self, props, ref, factor, heading):
        size = integer(attr(props, "sz", 3200 if heading else 1800)) * 127 * self.scale * factor
        weight = "bold" if enabled(attr(props, "b")) else "normal"
        italic = "italic" if enabled(attr(props, "i")) else "normal"
        color = "#000"
        for node in props:
            fill = node if node is ref else child(node, "solidFill")
            if fill is not None:
                color = self.color(fill, "#000")
                break
        style = f"font-size:{size:g}px;font-weight:{weight};font-style:{italic};color:{color};"
        if attr(props, "u", "none") != "none":
            style += "text-decoration:underline;"
        families = []
        for script in ("latin", "ea"):
            name = attr([first(props, script)], "typeface")
            family = attr([ref], "idx", "major" if heading else "minor")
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
        return style + "font-family:" + ",".join(families + ["sans-serif"]) + ";"


def render(request):
    deck = Deck()
    if "pptx" in request:
        path = Path(request["pptx"])
        if not path.is_file() or path.stat().st_size > LIMIT:
            raise ValueError("PPTX 파일 또는 크기를 확인하세요.")
        try:
            with zipfile.ZipFile(path) as archive:
                PowerPoint(archive, deck).render()
        except (KeyError, ParseError, zipfile.BadZipFile, UnicodeError, RuntimeError) as exc:
            raise ValueError("PPTX 파일의 슬라이드 또는 연결된 리소스를 읽을 수 없습니다.") from exc
    else:
        deck.pdf(request["pages"])
    return deck.result(request.get("title", ""))
