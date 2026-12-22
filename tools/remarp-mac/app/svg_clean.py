"""Rebuild an SVG picture from an allowlist of static drawing elements, attributes and CSS.

The output is written from scratch: only names and values listed here reach it, so scripts, event
handlers, foreignObject, animation, embedded pictures and every reference outside the file are gone.
"""
import re
from html import escape
from xml.etree.ElementTree import ParseError

from pptx_shapes import CannotDraw, tag
from rebuild import parse_xml

SVG = "{http://www.w3.org/2000/svg}"
XLINK = "{http://www.w3.org/1999/xlink}href"
MAX_ELEMENTS = 20000
MAX_DEPTH = 64

ELEMENTS = set("svg g path rect circle ellipse line polyline polygon text tspan defs linearGradient radialGradient "
               "stop clipPath style title desc".split())
# Dropping these changes nothing visible, so it is not reported.
INVISIBLE = {"metadata", "script"}
PRESENTATION = set("fill fill-opacity fill-rule stroke stroke-width stroke-opacity stroke-linecap stroke-linejoin "
                   "stroke-miterlimit stroke-dasharray stroke-dashoffset opacity color clip-path clip-rule display "
                   "visibility overflow stop-color stop-opacity font-family font-size font-weight font-style "
                   "text-anchor letter-spacing".split())
# Not kept, but the drawing looks different without them.
MISSED = set("filter mask marker marker-start marker-mid marker-end mix-blend-mode paint-order transform".split())
GEOMETRY = set("id class x y x1 y1 x2 y2 cx cy r rx ry fx fy dx dy width height viewBox preserveAspectRatio points "
               "transform gradientUnits gradientTransform spreadMethod offset clipPathUnits".split())
FUNCTIONS = {"rgb", "rgba", "hsl", "hsla", "matrix", "translate", "scale", "rotate", "skewX", "skewY"}
PATH_DATA = re.compile(r"[\s\d.,+\-eEMmLlHhVvCcSsQqTtAaZz]*")
# No quotes, backslashes, semicolons, angle brackets, @ or colons: nothing CSS could read as more.
PLAIN = re.compile(r"[\w\s.,#%()+\-]*")


def safe_value(value):
    """The value, or None when it is anything but plain numbers, names and local references."""
    value = re.sub(r"""url\(\s*(["']?)(#[\w.\-]+)\1\s*\)""", r"url(\2)", value.strip())
    if not PLAIN.fullmatch(value):
        return None
    # Split rather than searched: a pattern with a free start takes quadratic time on a long value.
    for before in re.sub(r"url\(#[\w.\-]+\)", "", value).split("(")[:-1]:
        if re.search(r"[\w\-]*$", before.rstrip()[-16:])[0] not in FUNCTIONS:
            return None
    return value


def declarations(text):
    """Safe `property:value` pairs of a style attribute or rule, and whether any was refused."""
    kept, refused = [], False
    for item in filter(str.strip, text.split(";")):
        name, _, value = item.partition(":")
        name, value = name.strip().lower(), value.replace("!important", "")
        if name == "font-family":
            value = re.sub(r"[\"']", "", value)
        safe = safe_value(value)
        if name in PRESENTATION and safe is not None:
            kept.append(f"{name}:{safe}")
        elif name in PRESENTATION or name in MISSED and value.strip() not in ("none", "normal"):
            refused = True
    return ";".join(kept), refused


def stylesheet(text):
    """Rules with plain element, class and id selectors only, read in linear time."""
    first, *rest = text.split("/*")
    text = first + "".join(part.partition("*/")[2] for part in rest)
    kept = []
    refused = "@" in text or "\\" in text
    depth = 0
    for chunk in text.split("}")[:-1]:
        head, brace, body = chunk.rpartition("{")
        depth += chunk.count("{")
        nested, depth = depth > 1, max(0, depth - 1)
        if not brace or nested:  # the end of a block such as @media, or a rule that applies only inside it
            continue
        selector = head.rpartition(";")[2].strip()  # past an @import line
        rule, bad = declarations(body)
        refused |= bad
        if re.fullmatch(r"[\w\s.#,\-]+", selector):
            kept.append(f"{selector}{{{rule}}}")
        else:
            refused = True
    return "".join(kept), refused


def clean(raw):
    """(SVG bytes, whether a visible part was left out). Raises CannotDraw for anything else."""
    try:
        root = parse_xml(raw)
    except (ParseError, UnicodeError, ValueError) as exc:
        raise CannotDraw("svg") from exc
    if root.tag != SVG + "svg":
        raise CannotDraw("svg")
    out, partial, count = [], False, 0

    def attributes(node, name):
        nonlocal partial
        kept = {}
        for key, value in node.attrib.items():
            if key == "style":
                kept[key], refused = declarations(value)
                partial |= refused
            elif key == "d" and name == "path":
                if PATH_DATA.fullmatch(value):
                    kept[key] = value
                else:
                    partial = True
            elif key in ("href", XLINK) and name in ("linearGradient", "radialGradient"):
                if re.fullmatch(r"#[\w.\-]+", value):
                    kept["href"] = value
            elif key in PRESENTATION or key in GEOMETRY:
                safe = safe_value(re.sub(r"[\"']", "", value) if key == "font-family" else value)
                if safe is None:
                    partial = True
                else:
                    kept[key] = safe
            elif key in MISSED and value.strip() not in ("none", "normal"):
                partial = True
        return kept

    def write(node, depth):
        nonlocal partial, count
        count += 1
        if count > MAX_ELEMENTS or depth > MAX_DEPTH:
            raise CannotDraw("svg size")
        name = tag(node)
        kept = attributes(node, name)
        if depth == 0:
            kept = root_attributes(kept)
            partial |= "viewBox" not in kept  # nothing says how to fit it to the frame
        out.append("<" + name + "".join(f' {key}="{escape(value)}"' for key, value in kept.items()) + ">")
        if name == "style":
            css, refused = stylesheet("".join(node.itertext()))
            partial |= refused
            out.append(css)
        else:
            shows_text = name in ("text", "tspan", "title", "desc")
            if shows_text:
                out.append(escape(node.text or ""))
            for item in node:
                if isinstance(item.tag, str) and item.tag.startswith(SVG) and tag(item) in ELEMENTS:
                    write(item, depth + 1)
                elif isinstance(item.tag, str) and item.tag.startswith(SVG) and tag(item) not in INVISIBLE:
                    partial = True
                if shows_text:
                    out.append(escape(item.tail or ""))
        out.append(f"</{name}>")

    write(root, 0)
    return "".join(out).encode("utf-8"), partial


def root_attributes(kept):
    """PowerPoint stretches a picture to its frame, so the drawing must scale with it."""
    if not kept.get("viewBox"):
        size = [re.fullmatch(r"(\d{1,9}(?:\.\d{1,9})?)(px|pt|pc|mm|cm|in)?", kept.get(key, "")) for key in ("width", "height")]
        if all(size):
            kept["viewBox"] = "0 0 " + " ".join(f"{float(n[1]) * PIXELS[n[2] or 'px']:.10g}" for n in size)
    if kept.get("viewBox"):
        kept["preserveAspectRatio"] = "none"
    return {"xmlns": SVG[1:-1], **kept}


PIXELS = {"px": 1, "pt": 4 / 3, "pc": 16, "mm": 96 / 25.4, "cm": 96 / 2.54, "in": 96}
