"""Build a private, editable Remarp source from document text and raster images."""
import base64
import hashlib
import html
import posixpath
import re
import zipfile
from pathlib import Path
from xml.etree.ElementTree import ParseError

try:
    from defusedxml import ElementTree as ET
except ImportError:
    from xml.etree import ElementTree as ET

LIMIT = 96 << 20
REL = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"


class LimitError(ValueError):
    """The document is over a size limit: always refused whole, never handled for one object."""


def parse_xml(raw):
    """Untrusted XML of a PPTX part: UTF-8 only, no DTD and no entities."""
    if len(raw) > 8 << 20 or b"\0" in raw or re.search(rb"<!\s*(DOCTYPE|ENTITY)", raw, re.I):
        raise ValueError("허용되지 않는 PPTX XML입니다.")
    return ET.fromstring(raw.decode("utf-8-sig"))


class Presentation:
    def __init__(self, archive):
        self.archive = archive
        self.remaining = LIMIT

    def read(self, name):
        # Never extract archive paths. Charge repeated references against the same budget.
        size = self.archive.getinfo(name).file_size
        self.remaining -= size
        if self.remaining < 0:
            raise LimitError("PPTX 압축 해제 한도를 초과했습니다.")
        return self.archive.read(name)

    def xml(self, name):
        return parse_xml(self.read(name))

    def relationships(self, name):
        folder, file = posixpath.split(name)
        rels = posixpath.join(folder, "_rels", file + ".rels")
        if rels not in self.archive.NameToInfo:
            return {}
        return {r.attrib["Id"]: posixpath.normpath(posixpath.join(folder, r.attrib["Target"])).lstrip("/")
                for r in self.xml(rels) if r.get("TargetMode", "Internal") == "Internal"}

    def slides(self):
        name = "ppt/presentation.xml"
        order = self.relationships(name)
        for item in self.xml(name).findall("./{*}sldIdLst/{*}sldId"):
            path = order[item.attrib[REL + "id"]]
            slide = self.xml(path)
            links = self.relationships(path)
            lines = paragraphs(slide)
            images = []
            for node in slide.findall(".//{*}blip"):
                target = links.get(node.get(REL + "embed"), "")
                if target.startswith("ppt/media/") and target.lower().endswith((".png", ".jpg", ".jpeg", ".gif")):
                    images.append(base64.b64encode(self.read(target)).decode())
            notes = []
            for target in links.values():
                if target.startswith("ppt/notesSlides/"):
                    for shape in self.xml(target).findall(".//{*}sp"):
                        if shape.find(".//{*}ph[@type='body']") is not None:
                            notes.extend(paragraphs(shape))
            yield {"lines": lines, "images": images, "notes": "\n".join(notes),
                   "hidden": slide.get("show", "1").strip().lower() in ("0", "false", "off")}


def paragraphs(element):
    return [line for p in element.findall(".//{*}p")
            if (line := "".join(t.text or "" for t in p.findall(".//{*}t")).strip())]


def literal(value):
    # Document text cannot introduce source directives, HTML, slide breaks or resource links.
    escaped = html.escape(value.strip(), quote=False)
    # Keep ordinary punctuation readable, including dates, parentheses and hyphenated words.
    return re.sub(r"~{3,}|:{3,}|^[#>@:+*-]|[\\\[\]{}|\x60]|[*_]{2}",
                  lambda m: "".join("&#%d;" % ord(c) for c in m[0]), escaped)


def rebuild(request):
    if "pptx" in request:
        path = Path(request["pptx"])
        if path.stat().st_size > LIMIT:
            raise ValueError("PPTX가 너무 큽니다.")
        try:
            with zipfile.ZipFile(path) as archive:
                return source(Presentation(archive).slides())
        except (KeyError, ParseError, zipfile.BadZipFile, UnicodeError) as exc:
            raise ValueError("PPTX 파일의 슬라이드 또는 연결된 리소스를 읽을 수 없습니다.") from exc
    return source(request["pages"])


def source(pages):
    assets, slides = {}, []
    remaining = LIMIT
    for number, page in enumerate(pages, 1):
        if number > 500:
            raise ValueError("최대 500장까지 변환할 수 있습니다.")
        lines = [literal(line) for item in page["lines"] for line in item.splitlines() if line.strip()]
        parts = ["## " + (lines[0] if lines else f"Slide {number}")] + lines[1:]
        if page.get("hidden") is True:
            parts.insert(0, "@hidden: true")
        for encoded in page.get("images", []):
            image = base64.b64decode(encoded, validate=True)
            remaining -= len(image)
            if remaining < 0:
                raise ValueError("이미지가 너무 큽니다.")
            ext = next((ext for magic, ext in [(b"\x89PNG\r\n\x1a\n", "png"), (b"\xff\xd8", "jpg"), (b"GIF8", "gif")]
                        if image.startswith(magic)), None)
            if not ext:
                raise ValueError("지원하지 않는 이미지입니다.")
            name = "images/" + hashlib.sha256(image).hexdigest() + "." + ext
            assets[name] = encoded
            parts.append(f"![image]({name})")
        notes = "\n".join(page.get("notes", "").splitlines()).strip()
        if notes:
            # Fences are masked before the compiler separates slides or extracts notes.
            notes = re.sub(r"(?m)^([ \t]*)(:::|---|~{3,}|\x60{3,})", r"\1\\\2", notes)
            parts.append(":::notes\n" + notes + "\n:::")
        slides.append("\n\n".join(parts))
    if not slides:
        raise ValueError("변환할 슬라이드가 없습니다.")
    text = "---\nremarp: true\n---\n\n" + "\n\n---\n\n".join(slides) + "\n"
    return {"entry": "draft.remarp.md", "sources": {"draft.remarp.md": text}, "assets": assets, "sizes": {}}


ATTRIBUTE = re.compile(r"""[ \t\n\r\f/]*([^ \t\n\r\f/>][^ \t\n\r\f/>=]*)"""
                       r"""(?:[ \t\n\r\f]*=[ \t\n\r\f]*(?:"[^"]*"|'[^']*'|[^ \t\n\r\f>]*))?""")


def hide_tag(tag, hidden):
    """A slide's start tag with `data-hidden="true"` set, or without any `data-hidden`.

    The first of two attributes with one name wins, so every existing one (`"false"`, no value,
    other quotes or case) goes first. The rest of the tag keeps its bytes.
    """
    name = re.match(r"<[A-Za-z][^ \t\n\r\f/>]*", tag)
    if not name:
        raise ValueError("슬라이드 태그를 읽지 못했습니다.")
    out, at = [name[0]], name.end()
    while match := ATTRIBUTE.match(tag, at):
        if match[1].lower() != "data-hidden":
            out.append(match[0])
        at = match.end()
    if not re.fullmatch(r"[ \t\n\r\f/]*>", tag[at:]):
        raise ValueError("슬라이드 태그를 읽지 못했습니다.")
    return "".join(out) + (' data-hidden="true"' if hidden else "") + tag[at:]


def v1(request):
    """Keep slide HTML editable while holding speaker notes outside the audience bundle.

    With "index", replace that slide's content by "body", or set its hidden state by "hidden";
    "notes" holds every slide's notes either way.
    """
    import rp_html
    text = request["html"]
    elements = rp_html.scan(text)
    nodes = rp_html.slides(elements)
    version = next((el.attrs.get("data-rp-fw") for el in elements if el.tag == "html"), None)
    if rp_html.deck_format(elements) != "1" or version != "4.0" or not nodes:
        raise ValueError("지원하지 않는 Remarp HTML 형식입니다.")
    if "index" in request:
        slide = nodes[request["index"]]
        if "hidden" in request:
            start, end = slide.start, slide.start_tag_end
            text = text[:start] + hide_tag(text[start:end], request["hidden"] is True) + text[end:]
        else:
            start, end = rp_html.content_span(text, slide)
            text = text[:start] + request["body"] + text[end:]
        elements = rp_html.scan(text)
        edited = rp_html.slides(elements)
        if [n.id for n in nodes] != [n.id for n in edited]:
            raise ValueError("슬라이드 구조를 확인하세요.")
        nodes = edited
    rows, cuts = [], []
    for i, slide in enumerate(nodes):
        if not slide.end:
            raise ValueError("닫히지 않은 슬라이드입니다.")
        start, end = rp_html.content_span(text, slide)
        body = text[start:end]
        title, notes = "", ""
        for el in elements:
            if not start <= el.start < end or el.excluded:
                continue
            a, b = rp_html.content_span(text, el)
            if el.tag in ("h1", "h2", "h3") and not title:
                title = html.unescape(re.sub(r"<[^>]+>", "", text[a:b])).strip()
            if el.tag == "aside" and "notes" in el.classes:
                if not el.end or el.end > end or "index" in request:
                    raise ValueError("발표자 노트는 노트 입력란에 작성하세요.")
                note = html.unescape(re.sub(r"<[^>]+>", "", text[a:b])).strip()
                notes = "\n".join(filter(None, (notes, note)))
                cuts.append((el.start, el.end))
        for a, b in reversed(cuts):
            if start <= a < end:
                body = body[:a-start] + body[b-start:]
        if "index" in request:
            notes = request["notes"][i]
        rows.append(dict(id=slide.id, title=title or f"Slide {i+1}", body=body, notes=notes, file="index.html"))
    for a, b in reversed(cuts):
        text = text[:a] + text[b:]
    title = next((el for el in elements if el.tag == "title" and not el.excluded), None)
    label = ""
    if title:
        first, last = rp_html.content_span(text, title)
        label = html.unescape(text[first:last]).strip()
    return {"html": text, "slides": rows, "title": label}
