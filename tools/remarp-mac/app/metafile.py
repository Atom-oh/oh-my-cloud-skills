"""Draw EMF and WMF pictures without Windows or an office suite.

A metafile is a recording of GDI calls. `draw` plays it and returns layers from back to front: SVG for
lines, areas and text, PNG for bitmaps. A file is drawn whole or not at all: a record, raster operation
or value this player does not know raises CannotDraw, so no picture silently lacks a part.

Files written by EMF+ programs usually carry the same picture as plain records, and those are played.
Some hold only one EMF+ bitmap; that one form is read too.
"""
import copy
import heapq
import math
import re
import struct
import zlib
from array import array
from collections import namedtuple
from html import escape

from pptx_shapes import CannotDraw

# Where a layer goes is given in fractions of the picture: left, top, width, height.
Layer = namedtuple("Layer", "data ext box multiply")
Pen = namedtuple("Pen", "color width dash cap join", defaults=("", "round", "round"))
Brush = namedtuple("Brush", "color pattern", defaults=((),))
Font = namedtuple("Font", "height bold italic underline strike face charset angle")
Bitmap = namedtuple("Bitmap", "width height channels rows")

MAX_FILE = 32 << 20
MAX_RECORDS = 200000
MAX_LAYERS = 32
MAX_CLIPS = 24
IDENTITY = (1.0, 0.0, 0.0, 1.0, 0.0, 0.0)
KOREAN = "Malgun Gothic,Apple SD Gothic Neo,Noto Sans CJK KR,Noto Sans KR,sans-serif"
CODEPAGES = {0: "cp1252", 77: "mac_roman", 128: "cp932", 129: "cp949", 134: "gbk", 136: "big5", 161: "cp1253",
             162: "cp1254", 177: "cp1255", 178: "cp1256", 186: "cp1257", 204: "cp1251", 238: "cp1250"}
NOT_LETTERS = re.compile(r"symbol|wingdings|webdings|marlett|mt extra", re.I)
SRCCOPY, SRCPAINT, SRCAND, SRCINVERT = 0xCC0020, 0xEE0086, 0x8800C6, 0x660046
PATCOPY, NOTHING, BLACKNESS, WHITENESS = 0xF00021, 0xAA0029, 0x42, 0xFF0062
STOCK = {0: Brush("#ffffff"), 1: Brush("#c0c0c0"), 2: Brush("#808080"), 3: Brush("#404040"), 4: Brush("#000000"),
         5: Brush(""), 6: Pen("#ffffff", 0), 7: Pen("#000000", 0), 8: Pen("", 0)}


class Budget:
    """What all metafiles of one document may use together."""

    def __init__(self, size=64 << 20, pixels=48 << 20, points=1000000, layers=2000):
        self.left = {"size": size, "pixels": pixels, "points": points, "layers": layers}

    def take(self, kind, count):
        self.left[kind] -= count
        if count < 0 or self.left[kind] < 0:
            raise CannotDraw("metafile " + kind)


def draw(raw, budget=None):
    """The layers of a metafile; none when it draws nothing. Raises CannotDraw for anything else."""
    budget = budget or Budget()
    if len(raw) > MAX_FILE:
        raise CannotDraw("metafile size")
    budget.take("size", len(raw))
    try:
        layers = enhanced(raw, budget) if raw[40:44] == b" EMF" and raw[:4] == b"\1\0\0\0" else windows(raw, budget)
    except (struct.error, ArithmeticError, LookupError, TypeError, ValueError) as exc:
        raise CannotDraw("damaged metafile") from exc
    budget.take("layers", len(layers))
    return layers


# Coordinates and colours

def multiply(first, second):
    """The transform that applies `first` and then `second`."""
    a, b, c, d, e, f = first
    g, h, i, j, k, m = second
    return a * g + b * i, a * h + b * j, c * g + d * i, c * h + d * j, e * g + f * i + k, e * h + f * j + m


def finite(values):
    values = tuple(values)
    if not all(math.isfinite(v) and abs(v) < 1e9 for v in values):
        raise CannotDraw("metafile value")
    return values


def text_of(value):
    return f"{round(value, 3):.10g}"


def colour(value):
    """A COLORREF. Palette-relative ones hold the same three bytes; an index into a palette does not."""
    if value >> 24 == 1:
        raise CannotDraw("metafile palette index")
    return f"#{value & 255:02x}{value >> 8 & 255:02x}{value >> 16 & 255:02x}"


def rectangle(x0, y0, x1, y1):
    return [("M", x0, y0), ("L", x1, y0), ("L", x1, y1), ("L", x0, y1), ("Z",)]


def both(one, other):
    return max(one[0], other[0]), max(one[1], other[1]), min(one[2], other[2]), min(one[3], other[3])


def path_data(path):
    return "".join(step[0] + " ".join(map(text_of, step[1:])) for step in path)


def as_rectangle(path):
    """(left, top, right, bottom) when the path is one upright rectangle."""
    lines = path[:-1] if path and path[-1][0] == "Z" else path
    if not 4 <= len(lines) <= 6 or lines[0][0] != "M" or any(step[0] != "L" for step in lines[1:]):
        return None
    # Writers repeat the first point, at the start or the end.
    points = [step[1:] for step, before in zip(lines, [None, *lines]) if before is None or step[1:] != before[1:]]
    if len(points) == 5 and points[4] == points[0]:
        points.pop()
    if len(points) != 4:
        return None
    (ax, ay), (bx, by), (cx, cy), (dx, dy) = points
    if (ax, by, cx, dy) == (bx, cy, dx, ay) or (ay, bx, cy, dx) == (by, cx, dy, ax):
        return min(ax, cx), min(ay, cy), max(ax, cx), max(ay, cy)
    return None


class State:
    """The device context: what SAVEDC keeps."""

    def __init__(self):
        self.mode = 1
        self.window, self.window_size = (0, 0), (1, 1)
        self.view, self.view_size = (0, 0), (1, 1)
        self.world = IDENTITY
        self.clip, self.meta = (None, ()), (None, ())  # an upright rectangle and other paths, all intersected
        self.pen, self.brush = STOCK[7], STOCK[0]
        self.font = Font(0, False, False, False, False, "", 0, 0)
        self.color, self.back, self.opaque = "#000000", "#ffffff", True
        self.align, self.rule, self.rop = 0, "evenodd", 13
        self.at, self.origin, self.miter = (0, 0), (0, 0), 10


class Player:
    """The GDI calls both formats record, drawn on a canvas in reference device pixels."""

    def __init__(self, budget, frame, pixels_per_mm=(0, 0)):
        self.budget, self.per_mm = budget, pixels_per_mm
        self.left, self.top, self.width, self.height = finite(frame)
        if not (0 < self.width < 1e6 and 0 < self.height < 1e6 and 1e-4 < self.width / self.height < 1e4):
            raise CannotDraw("metafile frame")
        self.dc, self.saved, self.objects, self.free = State(), [], {}, []
        self.path = None  # the steps of an open path bracket
        self.finished = []
        self.layers, self.out, self.clips = [], [], {}
        self.stroke, self.joined = None, []  # the attributes and the data of lines that share one element
        self.mask = None
        self.blends = set()

    # Coordinates

    def matrix(self):
        """Logical coordinates to pixels of the picture."""
        dc = self.dc
        if dc.mode == 1:
            sx = sy = 1
        elif dc.mode in (7, 8):
            sx, sy = [view / window for view, window in zip(dc.view_size, dc.window_size)]
            if dc.mode == 7:
                small = min(abs(sx), abs(sy))
                sx, sy = math.copysign(small, sx), math.copysign(small, sy)
        elif 2 <= dc.mode <= 6 and all(self.per_mm):
            unit = {2: .1, 3: .01, 4: .254, 5: .0254, 6: 25.4 / 1440}[dc.mode]
            sx, sy = unit * self.per_mm[0], -unit * self.per_mm[1]
        else:
            raise CannotDraw("metafile map mode")
        page = (sx, 0, 0, sy, dc.view[0] - dc.window[0] * sx - self.left, dc.view[1] - dc.window[1] * sy - self.top)
        return finite(multiply(dc.world, page))

    def points(self, values):
        """Pixels of consecutive x, y logical values."""
        self.budget.take("points", len(values) // 2)
        a, b, c, d, e, f = self.matrix()
        return [finite((x * a + y * c + e, x * b + y * d + f)) for x, y in zip(values[::2], values[1::2])]

    def corners(self, x0, y0, x1, y1):
        (ax, ay), (bx, by), (cx, cy), (dx, dy) = self.points((x0, y0, x1, y0, x1, y1, x0, y1))
        return [("M", ax, ay), ("L", bx, by), ("L", cx, cy), ("L", dx, dy), ("Z",)]

    # State

    def save(self):
        if len(self.saved) >= 1000:
            raise CannotDraw("metafile states")
        self.saved.append(copy.copy(self.dc))

    def restore(self, count):
        """-1 is the last saved state, 1 the first."""
        index = len(self.saved) + count if count < 0 else count - 1
        if not count or not 0 <= index < len(self.saved):
            raise CannotDraw("metafile states")
        self.dc = self.saved[index]
        del self.saved[index:]

    def select(self, handle):
        if handle >> 31:
            item = STOCK.get(handle & 255)
            if item is None:  # a system font or palette
                if handle & 255 not in (10, 11, 12, 13, 14, 15, 16, 17):
                    raise CannotDraw("metafile stock object")
                if handle & 255 != 15:
                    self.dc.font = State().font
                return
        else:
            item = self.objects[handle]
        if isinstance(item, Pen):
            self.dc.pen = item
        elif isinstance(item, Brush):
            self.dc.brush = item
        elif isinstance(item, Font):
            self.dc.font = item

    def clip_to(self, path, start=None):
        """Intersect the clip with a path; `start` replaces the clip first."""
        area, others = self.dc.clip if start is None else start
        box = as_rectangle(path)
        if box is None:
            others += (path_data(path),)
            if len(others) > MAX_CLIPS:
                raise CannotDraw("metafile clips")
        elif area is None:
            area = box
        else:
            area = both(area, box)
        self.dc.clip = area, others

    def region(self, data):
        """The rectangles of region data, which are in device pixels."""
        size, kind, count = struct.unpack_from("<3I", data)
        self.budget.take("points", count * 2)
        if size != 32 or kind != 1:
            raise CannotDraw("metafile region")
        path = []
        for x0, y0, x1, y1 in struct.iter_unpack("<4i", data[32:32 + 16 * count]):
            path += rectangle(*finite((x0 - self.left, y0 - self.top, x1 - self.left, y1 - self.top)))
        if len(path) != 5 * count:
            raise CannotDraw("metafile region")
        return path

    def visible(self):
        """The clip and the meta region together."""
        area, meta = self.dc.clip[0], self.dc.meta[0]
        return meta if area is None else area if meta is None else both(area, meta), self.dc.meta[1] + self.dc.clip[1]

    def clipping(self):
        """(whether anything can show, the attribute that says where)."""
        area, parts = self.visible()
        if area is not None:
            if area[0] >= area[2] or area[1] >= area[3]:
                return False, ""
            if area[0] > 0 or area[1] > 0 or area[2] < self.width or area[3] < self.height:
                parts += (path_data(rectangle(*area)),)
        above = ""
        for data in dict.fromkeys(parts):
            key = above, data
            if key not in self.clips:
                self.clips[key] = name = f"c{len(self.clips) + 1}"
                self.budget.take("points", len(data) // 16)
                self.element(f'<clipPath id="{name}"{above}><path d="{data}" clip-rule="evenodd"/></clipPath>')
            above = f' clip-path="url(#{self.clips[key]})"'
        return True, above

    # Drawing

    def element(self, text):
        self.lines()
        self.out.append(text)

    def flush(self):
        """Close the vector layer, so that what follows lies above it."""
        self.lines()
        if self.out:
            head = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {text_of(self.width)} {text_of(self.height)}">'
            self.layer((head + "".join(self.out) + "</svg>").encode("utf-8"), "svg", (0, 0, 1, 1))
        self.out, self.clips = [], {}

    def layer(self, data, ext, box):
        self.layers.append(Layer(data, ext, box, False))
        if len(self.layers) > MAX_LAYERS:
            raise CannotDraw("metafile layers")

    def finish(self):
        if self.mask is not None:
            raise CannotDraw("metafile mask")
        self.flush()
        if len(self.blends) > 1:
            raise CannotDraw("metafile raster operations")
        return [layer._replace(multiply=self.blends == {9}) for layer in self.layers]

    def ink(self, color):
        """Note the binary raster operation. "And" equals the multiply blend when every channel is 0 or 255."""
        rop = self.dc.rop
        if rop not in (9, 13) or rop == 9 and set(re.findall("..", color[1:])) - {"00", "ff"}:
            raise CannotDraw("metafile raster operation")
        self.blends.add(rop)
        if self.mask is not None:
            raise CannotDraw("metafile mask")
        return color

    def paint(self, path, fill=True, stroke=True, rule=None):
        brush, pen = self.dc.brush, self.dc.pen
        if not path:
            return
        shown, clip = self.clipping()
        if not shown:
            return
        data = path_data(path)
        if fill and brush.pattern:
            raise CannotDraw("metafile pattern brush")
        if fill and brush.color:
            rule = ' fill-rule="evenodd"' if (rule or self.dc.rule) == "evenodd" else ""
            self.element(f'<path d="{data}" fill="{self.ink(brush.color)}"{rule}{clip}/>')
        if stroke and pen.color:
            a, b, c, d = self.matrix()[:4]
            width = pen.width * math.sqrt(abs(a * d - b * c)) or 1
            if not width < 1e6:
                raise CannotDraw("metafile pen")
            style = f' fill="none" stroke="{self.ink(pen.color)}" stroke-width="{text_of(width)}"'
            if pen.cap != "butt":
                style += f' stroke-linecap="{pen.cap}"'
            style += f' stroke-miterlimit="{text_of(self.dc.miter)}"' if pen.join == "miter" else f' stroke-linejoin="{pen.join}"'
            if pen.dash:
                style += f' stroke-dasharray="{" ".join(text_of(n * width) for n in pen.dash)}"'
            self.lines(data, style + clip)

    def lines(self, data="", style=None):
        """Lines alike share one element, written when something else follows."""
        if self.stroke != style:
            if self.joined:
                self.out.append(f'<path d="{"".join(self.joined)}"{self.stroke}/>')
            self.stroke, self.joined = style, []
        if data:
            self.joined.append(data)

    def add(self, steps, fill=False):
        """Steps of a figure: kept while a path is open, else drawn."""
        if self.path is not None:
            self.path += steps
        else:
            self.paint(steps, fill)

    def move(self, x, y):
        self.dc.at = x, y
        if self.path is not None:
            self.path.append(("M", *self.points((x, y))[0]))

    def polygon(self, values, close=True):
        points = self.points(values)
        if points:
            self.add([("M", *points[0]), *(("L", *p) for p in points[1:])] + [("Z",)] * close, close)

    def polygons(self, counts, values, close=True):
        if sum(counts) * 2 != len(values):
            raise CannotDraw("metafile polygons")
        self.budget.take("points", len(counts))
        steps, points, at = [], self.points(values), 0
        for count in counts:
            part = points[at:at + count]
            at += count
            if part:
                steps += [("M", *part[0]), *(("L", *p) for p in part[1:])] + [("Z",)] * close
        self.add(steps, close)

    def onward(self, values, curve=False):
        """Lines or curves from the current position, which moves to their end."""
        points = self.points(values)
        if not points or curve and len(points) % 3:
            raise CannotDraw("metafile curve")
        if curve:
            steps = [("C", *points[i], *points[i + 1], *points[i + 2]) for i in range(0, len(points), 3)]
        else:
            steps = [("L", *p) for p in points]
        if self.path is None or not self.path or self.path[-1][0] == "Z":
            steps.insert(0, ("M", *self.points(self.dc.at)[0]))
        self.add(steps)
        self.dc.at = values[-2], values[-1]

    def ellipse(self, x0, y0, x1, y1):
        cx, cy, rx, ry = (x0 + x1) / 2, (y0 + y1) / 2, (x1 - x0) / 2, (y1 - y0) / 2
        k = .5522847498
        ring = [(1, 0), (1, k), (k, 1), (0, 1), (-k, 1), (-1, k), (-1, 0), (-1, -k), (-k, -1), (0, -1), (k, -1), (1, -k), (1, 0)]
        points = self.points([v for x, y in ring for v in (cx + x * rx, cy + y * ry)])
        self.add([("M", *points[0]), *(("C", *points[i], *points[i + 1], *points[i + 2]) for i in range(1, 13, 3)), ("Z",)], True)

    def patch(self, x, y, w, h, rop):
        """BitBlt without a source: the area in the brush, black or white."""
        if rop == NOTHING or not w or not h:
            return
        brush = {PATCOPY: self.dc.brush, BLACKNESS: STOCK[4], WHITENESS: STOCK[0]}.get(rop)
        if brush is None:
            raise CannotDraw("metafile raster operation")
        path = self.corners(x, y, x + w, y + h)
        if not brush.pattern:
            keep, self.dc.brush, self.dc.rop = (self.dc.brush, self.dc.rop), brush, 13
            self.paint(path, stroke=False)
            self.dc.brush, self.dc.rop = keep
        else:
            self.dotted(path, brush.pattern)

    def dotted(self, path, pattern):
        """A thin area of an 8 by 8 pattern, the way spreadsheets draw dotted borders: a dashed line per pixel row."""
        box, (shown, clip) = as_rectangle(path), self.clipping()
        if not shown:
            return
        x0, y0, x1, y1 = [round(v) for v in box or (0, 0, 9, 9)]
        across = x1 - x0 >= y1 - y0
        if min(x1 - x0, y1 - y0) > 4:
            raise CannotDraw("metafile pattern brush")
        ox, oy = round(self.dc.origin[0] - self.left), round(self.dc.origin[1] - self.top)
        for line in range(y0, y1) if across else range(x0, x1):
            cells = [pattern[(line - oy) % 8][(x0 + i - ox) % 8] if across else pattern[(y0 + i - oy) % 8][(line - ox) % 8]
                     for i in range(8)]
            data = f"M{x0} {line + .5}H{x1}" if across else f"M{line + .5} {y0}V{y1}"
            for color in dict.fromkeys(cells):
                style = f' fill="none" stroke="{self.ink(color)}" stroke-width="1"'
                if len(set(cells)) > 1:
                    # Turn the period so that it starts with this colour, then list its runs.
                    start = next(i for i in range(8) if cells[i] == color and cells[i - 1] != color)
                    turned, runs = cells[start:] + cells[:start], []
                    for i, cell in enumerate(turned):
                        if i and (cell == color) == (turned[i - 1] == color):
                            runs[-1] += 1
                        else:
                            runs.append(1)
                    style += f' stroke-dasharray="{" ".join(map(str, runs))}" stroke-dashoffset="{-start % 8}"'
                self.lines(data, style + clip)

    # Text

    def write(self, text, x, y, steps, options=0, box=None, extent=None):
        """ExtTextOut. `steps` are the advance widths and `extent` the recorded top and bottom in pixels."""
        dc, font = self.dc, self.dc.font
        if options & ~0x4106 or dc.align & ~0x1F or font.charset == 2 or NOT_LETTERS.search(font.face):
            raise CannotDraw("metafile text")
        self.budget.take("points", len(text))
        if box and options & 6 and self.path is None:
            if options & 2:
                self.fill(self.corners(*box), dc.back)
            if options & 4:
                keep = dc.clip
                self.clip_to(self.corners(*box))
                self.write(text, x, y, steps, 0, None, extent)
                dc.clip = keep
                return
        a, b, c, d = self.matrix()[:4]
        # Letters are never mirrored: a page whose y axis points up only moves them.
        turn = math.atan2(b, a) - math.radians(font.angle)
        sx, sy = math.hypot(a, b), math.hypot(c, d)
        em = abs(font.height or 12) * sy
        if not 0 < em < 1e5 or not 0 < sx < 1e6 or a * d - b * c < 0 and (b or c) or a < 0 and not b:
            raise CannotDraw("metafile text")
        cell = extent[1] - extent[0] if extent and not turn else 0
        if font.height > 0:  # the height of the whole cell
            em, cell = em / 1.2, em
        ratio = cell / em
        if not .95 <= ratio <= 1.7:
            ratio = 1.33 if font.face.lower() in ("맑은 고딕", "malgun gothic") else 1.17
        # The space a font adds to its letters goes mostly above them: 0.86 of 1, 1.09 of 1.33.
        above = (.86 + (ratio - 1) * .69) * em
        width = sum(steps) * sx
        px, py = self.points(dc.at if dc.align & 1 else (x, y))[0]
        side = {0: 0, 2: 1, 6: .5}[dc.align & 6]
        down = {0: above, 8: above - ratio * em, 24: 0}[dc.align & 24]
        if dc.align & 1:
            dc.at = dc.at[0] + (0 if side == .5 else -sum(steps) if side else sum(steps)), dc.at[1]
        places, at = [], -side * width
        letters = []
        encoded = text.encode("utf-16-le", "replace")
        for unit, step in zip(array_of("H", encoded), steps or [0] * (len(encoded) // 2)):
            if unit >= 32 and unit not in (0xFFFE, 0xFFFF):
                letters.append(unit)
                places.append(at)
            at += step * sx
        line = array("H", letters).tobytes().decode("utf-16", "replace")
        shown, clip = self.clipping()
        if not shown:
            return
        if self.path is not None:
            raise CannotDraw("metafile text path")
        upright = abs(turn) < 1e-6
        ox, oy = (px, py) if upright else (0, 0)
        turned = math.cos(turn), math.sin(turn), -math.sin(turn), math.cos(turn), px, py
        frame = "" if upright else f' transform="matrix({" ".join(map(text_of, turned))})"'
        within = clip if upright else ""
        drawn = []

        def bar(top, height, color):
            left = ox - side * width
            data = path_data(rectangle(left, oy + top, left + width, oy + top + height))
            drawn.append(f'<path d="{data}" fill="{self.ink(color)}"{frame}{within}/>')
        if dc.opaque and steps:
            bar(down - above, ratio * em, dc.back)
        if line.strip():
            spots = " ".join(text_of(ox + p) for p in places) if steps else text_of(ox)
            style = f' font-family="{families(font.face)}" font-size="{text_of(em)}" fill="{self.ink(dc.color)}"'
            style += ' font-weight="bold"' if font.bold else ""
            style += ' font-style="italic"' if font.italic else ""
            style += {0: "", 1: ' text-anchor="end"', .5: ' text-anchor="middle"'}[side] if not steps else ""
            # A browser drops spaces at the ends and joins repeated ones, which would shift the places.
            line = re.sub(r"^ | $|(?<= ) ", "\xa0", line)
            drawn.append(f'<text x="{spots}" y="{text_of(oy + down)}"{style}{frame}{within}>{escape(line)}</text>')
        if (font.underline or font.strike) and not steps:
            raise CannotDraw("metafile text")
        if font.underline:
            bar(down + .1 * em, .06 * em, dc.color)
        if font.strike:
            bar(down - .3 * em, .06 * em, dc.color)
        if drawn:
            # The clip is in the picture's coordinates, not in those of turned text.
            self.element("".join(drawn) if upright or not clip else f"<g{clip}>{''.join(drawn)}</g>")

    def fill(self, path, color):
        keep, self.dc.brush = self.dc.brush, Brush(color)
        self.paint(path, stroke=False)
        self.dc.brush = keep

    # Bitmaps

    def raster(self, bitmap, source, dest, rop):
        """An area of a bitmap stretched to `dest`; both are x, y, width and height."""
        (sx, sy, sw, sh), (x, y, w, h) = source, dest
        if rop == NOTHING or not w or not h:
            return
        # Screen copies often name an area a few pixels larger than the bitmap; nothing is drawn there.
        left, top, right, bottom = both((sx, sy, sx + sw, sy + sh), (0, 0, bitmap.width, bitmap.height))
        if sw <= 0 or sh <= 0 or left >= right or top >= bottom:
            raise CannotDraw("metafile bitmap area")
        bitmap = part(bitmap, left, top, right - left, bottom - top)
        x, y = x + (left - sx) * w / sw, y + (top - sy) * h / sh
        w, h = w * bitmap.width / sw, h * bitmap.height / sh
        if self.dc.rop != 13 and rop != SRCCOPY:
            raise CannotDraw("metafile raster operation")
        a, b, c, d = self.matrix()[:4]
        if b or c or a * w <= 0 or d * h <= 0 or self.path is not None:
            raise CannotDraw("metafile turned bitmap")
        (x0, y0), (x1, y1) = self.points((x, y, x + w, y + h))
        box = x0, y0, x1, y1
        # An icon is recorded as a mask ("and") followed by its colours ("or", "exclusive or").
        if rop == SRCAND and self.mask is None:
            self.mask = bitmap, box
            return
        if self.mask is not None:
            mask, place = self.mask
            if rop not in (SRCPAINT, SRCINVERT) or place != box or mask[:2] != bitmap[:2]:
                raise CannotDraw("metafile mask")
            bitmap, self.mask = masked(mask, bitmap), None
        elif rop != SRCCOPY:
            raise CannotDraw("metafile raster operation")
        area, others = self.visible()
        if others:
            raise CannotDraw("metafile clipped bitmap")
        if area is not None:
            bitmap, box = cut(bitmap, box, area)
            if not bitmap.rows:
                return
        self.blends.add(13)
        self.flush()
        x0, y0, x1, y1 = box
        self.layer(png(bitmap), "png", (x0 / self.width, y0 / self.height, (x1 - x0) / self.width, (y1 - y0) / self.height))


def families(face):
    """The recorded face, when a style may name it without quotes, and fonts that have Korean letters."""
    named = all(re.fullmatch(r"[^\W\d][\w-]*", word) for word in face.split()) and face.strip()
    return escape((" ".join(face.split()) + "," if named else "") + KOREAN)


# Bitmaps

def array_of(kind, data):
    """Little-endian numbers."""
    values = array(kind)
    values.frombytes(bytes(data))
    if struct.pack("=H", 1) != b"\1\0":
        values.byteswap()
    return values


def dib(header, bits, budget, alpha=False):
    """A device-independent bitmap as rows of RGB, or RGBA when its own alpha counts."""
    size, width, height, _, depth, compression = struct.unpack_from("<IiiHHI", header)
    colors = struct.unpack_from("<I", header, 32)[0]
    down, height = height < 0, abs(height)
    if size < 40 or not (0 < width <= 32767 and 0 < height <= 32767) or compression not in (0, 3):
        raise CannotDraw("metafile bitmap")
    budget.take("pixels", width * height)
    stride = (width * depth + 31) // 32 * 4
    if len(bits) < stride * height:
        raise CannotDraw("metafile bitmap")
    lines = [bytes(bits[i * stride:(i + 1) * stride]) for i in range(height)]
    if not down:
        lines.reverse()
    if compression == 3 or depth == 16:
        masks = struct.unpack_from("<3I", header, 40) if compression == 3 else (0x7C00, 0x3E0, 0x1F)
        if depth == 32 and masks != (0xFF0000, 0xFF00, 0xFF) or depth not in (16, 32):
            raise CannotDraw("metafile bitmap")
    if depth in (1, 4, 8) and not compression:
        entries = min(colors or 1 << depth, 1 << depth)
        table = [bytes(header[size + 4 * i:size + 4 * i + 3][::-1]) for i in range(entries)]
        if any(len(entry) != 3 for entry in table):
            raise CannotDraw("metafile bitmap")
        table += [b"\0\0\0"] * (256 - len(table))
        if depth < 8:
            parts = range(8 - depth, -1, -depth)
            spread = [b"".join(table[byte >> shift & (1 << depth) - 1] for shift in parts) for byte in range(256)]
        else:
            spread = table
        return Bitmap(width, height, 3, [b"".join(map(spread.__getitem__, line))[:3 * width] for line in lines])
    if depth == 16:
        shifts = [(mask, mask.bit_length() - bin(mask).count("1"), (1 << bin(mask).count("1")) - 1) for mask in masks]
        if not all(top for _, _, top in shifts):
            raise CannotDraw("metafile bitmap")
        known = {}

        def rgb(value):
            if value not in known:
                known[value] = bytes(((value & mask) >> shift) * 255 // top for mask, shift, top in shifts)
            return known[value]
        return Bitmap(width, height, 3, [b"".join(map(rgb, array_of("H", line)[:width])) for line in lines])
    if depth not in (24, 32):
        raise CannotDraw("metafile bitmap")
    return swapped(width, lines, depth // 8, alpha and depth == 32)


def swapped(width, lines, step, alpha):
    """Rows stored as blue, green, red and perhaps a fourth byte, which only `alpha` keeps."""
    rows, channels = [], 4 if alpha else 3
    for line in lines:
        row = bytearray(channels * width)
        for to, source in enumerate((2, 1, 0, 3)[:channels]):
            row[to::channels] = line[source:step * width:step]
        rows.append(bytes(row))
    return Bitmap(width, len(rows), channels, rows)


def straight(bitmap, opacity=255):
    """Undo premultiplied alpha, and apply one opacity to all pixels."""
    rows = []
    for row in bitmap.rows:
        alphas = row[3::4]
        if alphas.count(255) != len(alphas):
            row = bytearray(row)
            for i, alpha in enumerate(alphas):
                if 0 < alpha < 255:
                    for j in range(4 * i, 4 * i + 3):
                        row[j] = min(255, (row[j] * 255 + alpha // 2) // alpha)
        if opacity < 255:
            row = bytearray(row)
            row[3::4] = bytes(alpha * opacity // 255 for alpha in alphas)
        rows.append(bytes(row))
    return bitmap._replace(rows=rows)


def masked(mask, bitmap):
    """The colours where the mask is black, and nothing where it is white."""
    rows = []
    for hidden, row in zip(mask.rows, bitmap.rows):
        out = bytearray(4 * bitmap.width)
        for i in range(bitmap.width):
            cover, ink = hidden[3 * i:3 * i + 3], row[3 * i:3 * i + 3]
            if cover == b"\0\0\0":
                out[4 * i:4 * i + 4] = ink + b"\xff"
            elif cover != b"\xff\xff\xff" or ink != b"\0\0\0":  # a pixel that inverts what is below it
                raise CannotDraw("metafile mask")
        rows.append(bytes(out))
    return Bitmap(bitmap.width, bitmap.height, 4, rows)


def part(bitmap, x, y, w, h):
    if (x, y, w, h) == (0, 0, *bitmap[:2]):
        return bitmap
    step = bitmap.channels
    return Bitmap(w, h, step, [row[x * step:(x + w) * step] for row in bitmap.rows[y:y + h]])


def cut(bitmap, box, area):
    """The part of a placed bitmap inside an area, in whole pixels of the bitmap."""
    spans = []
    for low, high, start, end, count in ((box[0], box[2], area[0], area[2], bitmap.width),
                                         (box[1], box[3], area[1], area[3], bitmap.height)):
        scale = (high - low) / count
        first = min(count, max(0, round((start - low) / scale)))
        last = min(count, max(first, round((end - low) / scale)))
        spans.append((first, last - first, low + first * scale, low + last * scale))
    (x, w, x0, x1), (y, h, y0, y1) = spans
    if not w or not h:
        return bitmap._replace(rows=[]), box
    return part(bitmap, x, y, w, h), (x0, y0, x1, y1)


def png(bitmap):
    """The bitmap as a PNG file, with a palette when 256 colours are enough."""
    width, height, channels, rows = bitmap
    chunks, kind = [], {3: 2, 4: 6}[channels]
    colors = set()
    if channels == 3 and width * height > 256:
        for row in rows:
            colors.update(zip(row[::3], row[1::3], row[2::3]))
            if len(colors) > 256:
                break
    if 0 < len(colors) <= 256:
        index = {color: i for i, color in enumerate(sorted(colors))}
        rows = [bytes(map(index.__getitem__, zip(row[::3], row[1::3], row[2::3]))) for row in rows]
        chunks.append((b"PLTE", b"".join(map(bytes, index))))
        kind = 3
        data = b"".join(b"\0" + row for row in rows)
    else:
        # Each byte less the same channel of the pixel before it, for a whole row at once.
        size = channels * width
        high = int.from_bytes(b"\x80" * size, "little")
        low, every, out = high ^ (1 << 8 * size) - 1, (1 << 8 * size) - 1, []
        for row in rows:
            now = int.from_bytes(row, "little")
            before = now << 8 * channels & every
            less = ((now | high) - (before & low)) ^ ((now ^ before ^ high) & high)
            out.append(b"\1" + less.to_bytes(size, "little"))
        data = b"".join(out)
    chunks.insert(0, (b"IHDR", struct.pack(">IIBBBBB", width, height, 8, kind, 0, 0, 0)))
    chunks += [(b"IDAT", zlib.compress(data, 6)), (b"IEND", b"")]
    return b"\x89PNG\r\n\x1a\n" + b"".join(
        struct.pack(">I", len(body)) + name + body + struct.pack(">I", zlib.crc32(name + body)) for name, body in chunks)


# EMF

# Records that change nothing a drawing shows here: colour matching, palettes, mappers, hints and comments.
SILENT = {1, 16, 21, 23, 48, 49, 50, 51, 52, 57, 65, 70, 98, 99, 100, 101, 112, 113, 121, 122}
SMALL = {85: 2, 86: 3, 87: 4, 88: 5, 89: 6, 90: 7, 91: 8}  # the same calls with 16-bit points
DASH = {0: (), 1: (3, 1), 2: (1, 1), 3: (3, 1, 1, 1), 4: (3, 1, 1, 1, 1, 1), 5: ()}


def enhanced(raw, budget):
    bounds, frame = struct.unpack_from("<4i", raw, 8), struct.unpack_from("<4i", raw, 24)
    device, size_mm = struct.unpack_from("<2i", raw, 72), struct.unpack_from("<2i", raw, 80)
    if min(*device, *size_mm) <= 0:
        raise CannotDraw("metafile device")
    records, plus, at = [], [], 0
    while True:
        kind, size = struct.unpack_from("<II", raw, at)
        if size < 8 or size % 4 or at + size > len(raw) or len(records) >= MAX_RECORDS:
            raise CannotDraw("damaged metafile")
        records.append((kind, at, size))
        if kind == 70 and raw[at + 12:at + 16] == b"EMF+":
            length = struct.unpack_from("<I", raw, at + 8)[0]
            if not 4 <= length <= size - 12:
                raise CannotDraw("damaged metafile")
            plus.append((at + 16, at + 12 + length))
        if kind == 14:
            break
        at += size
    # Without a plain picture in the file, the EMF+ part is the picture.
    plain = any(kind not in SILENT and kind != 14 for kind, _, _ in records)
    if not plain and not plus:
        return []
    per_mm = device[0] / size_mm[0], device[1] / size_mm[1]
    left, top, right, bottom = [value / 100 * per_mm[i % 2] for i, value in enumerate(frame)]
    if right <= left or bottom <= top:
        left, top, right, bottom = bounds[0], bounds[1], bounds[2] + 1, bounds[3] + 1
    player = Player(budget, (left, top, right - left, bottom - top), per_mm)
    if not plain:
        return enhanced_plus(raw, plus, player)
    if plus and not dual(raw, plus):
        raise CannotDraw("metafile without plain records")
    for kind, at, size in records:
        if kind not in SILENT:
            enhanced_record(player, kind, raw[at:at + size])
    return player.finish()


def enhanced_record(player, kind, record):
    """Play one record. Every offset in it is checked by `struct` against the record's own bytes."""
    dc = player.dc
    get = lambda form, at: struct.unpack_from("<" + form, record, at)
    piece = lambda at: record[get("I", at)[0]:sum(get("II", at))]  # an offset and a size

    form = "i"
    if kind in SMALL:
        kind, form = SMALL[kind], "h"
    width = {"i": 4, "h": 2}[form]
    if 2 <= kind <= 6:
        count = get("I", 24)[0]
        if count > len(record):
            raise CannotDraw("damaged metafile")
        values = get(f"{2 * count}{form}", 28)
        if not count:
            return
        if kind == 2:
            keep, dc.at = dc.at, values[:2]
            if player.path is not None:
                player.move(*values[:2])
            player.onward(values[2:], True)
            dc.at = keep
        elif kind in (3, 4):
            player.polygon(values, kind == 3)
        else:
            player.onward(values, kind == 5)
    elif kind in (7, 8):
        parts, count = get("II", 24)
        if max(parts, count) > len(record):
            raise CannotDraw("damaged metafile")
        player.polygons(get(f"{parts}I", 32), get(f"{2 * count}{form}", 32 + 4 * parts), kind == 8)
    elif kind == 9:
        dc.window_size = get("ii", 8)
    elif kind == 10:
        dc.window = get("ii", 8)
    elif kind == 11:
        dc.view_size = get("ii", 8)
    elif kind == 12:
        dc.view = get("ii", 8)
    elif kind == 13:
        dc.origin = get("ii", 8)
    elif kind == 14:
        pass
    elif kind == 17:
        dc.mode = get("I", 8)[0]
    elif kind == 18:
        dc.opaque = get("I", 8)[0] == 2
    elif kind == 19:
        dc.rule = "nonzero" if get("I", 8)[0] == 2 else "evenodd"
    elif kind == 20:
        dc.rop = get("I", 8)[0]
    elif kind == 22:
        dc.align = get("I", 8)[0]
    elif kind == 24:
        dc.color = colour(get("I", 8)[0])
    elif kind == 25:
        dc.back = colour(get("I", 8)[0])
    elif kind == 27:
        player.move(*get("ii", 8))
    elif kind == 28:
        area, others = player.visible()
        dc.meta, dc.clip = (area, tuple(dict.fromkeys(others))), (None, ())
        if len(dc.meta[1]) > MAX_CLIPS:
            raise CannotDraw("metafile clips")
    elif kind == 30:
        player.clip_to(player.corners(*get("4i", 8)))
    elif kind == 33:
        player.save()
    elif kind == 34:
        player.restore(get("i", 8)[0])
    elif kind == 35:
        dc.world = finite(get("6f", 8))
    elif kind == 36:
        change, how = finite(get("6f", 8)), get("I", 32)[0]
        dc.world = {1: lambda: IDENTITY, 2: lambda: multiply(change, dc.world), 3: lambda: multiply(dc.world, change),
                    4: lambda: change}[how]()
    elif kind == 37:
        player.select(get("I", 8)[0])
    elif kind == 38:
        style, wide, _, color = get("IiiI", 12)
        # Such a pen draws dashes only when it is one unit wide.
        player.objects[get("I", 8)[0]] = pen(0 if wide > 1 and 1 <= style & 0xF <= 4 else style & 0xF, wide, color)
    elif kind == 39:
        style, color = get("II", 12)
        if style not in (0, 1):
            raise CannotDraw("metafile hatched brush")
        player.objects[get("I", 8)[0]] = Brush("" if style else colour(color))
    elif kind == 40:
        player.objects.pop(get("I", 8)[0], None)
    elif kind == 42:
        player.ellipse(*get("4i", 8))
    elif kind == 43:
        player.add(player.corners(*get("4i", 8)), True)
    elif kind == 54:
        player.onward(get("ii", 8))
    elif kind == 58:
        dc.miter = max(1, finite((get("I", 8)[0],))[0])
    elif kind == 59:
        player.path, player.finished = [], []
    elif kind == 60:
        player.path, player.finished = None, player.path or []
    elif kind == 61:
        if player.path:
            player.path.append(("Z",))
    elif kind in (62, 63, 64):
        path, player.finished = player.finished, []
        player.paint(path, kind != 64, kind != 62)
    elif kind == 67:
        path, player.finished = player.finished, []
        how = get("I", 8)[0]
        if how not in (1, 5):
            raise CannotDraw("metafile clip mode")
        player.clip_to(path or rectangle(0, 0, 0, 0), None if how == 1 else (None, ()))
    elif kind == 68:
        player.path, player.finished = None, []
    elif kind == 71:
        size, brush = get("II", 24)
        keep = dc.brush
        player.select(brush)
        player.paint(player.region(record[32:32 + size]), stroke=False, rule="nonzero")
        dc.brush = keep
    elif kind == 75:
        size, how = get("II", 8)
        if how == 5 and not size:
            dc.clip = None, ()
        elif how in (1, 5) and size:
            player.clip_to(player.region(record[16:16 + size]) or rectangle(0, 0, 0, 0), None if how == 1 else (None, ()))
        else:
            raise CannotDraw("metafile clip mode")
    elif kind in (76, 77, 114):
        enhanced_blit(player, kind, record, get, piece)
    elif kind == 81:
        x, y, sx, sy, sw, sh = get("6i", 24)
        usage, rop, w, h = get("IIii", 64)
        if usage:
            raise CannotDraw("metafile palette")
        image = dib(piece(48), piece(56), player.budget)
        upright = struct.unpack_from("<i", piece(48), 8)[0] < 0
        player.raster(image, (sx, sy if upright else image.height - sy - sh, sw, sh), (x, y, w, h), rop)
    elif kind == 82:
        height, _, angle, _, weight, italic, underline, strike, charset = get("5i4B", 12)
        face = record[40:104].decode("utf-16-le", "replace").split("\0")[0]
        player.objects[get("I", 8)[0]] = Font(height, weight >= 600, bool(italic), bool(underline), bool(strike), face, charset, angle / 10)
    elif kind == 84:
        x, y, count, text, options = get("iiIII", 36)
        steps = get("I", 72)[0]
        bounds = get("4i", 8)
        if count > len(record):
            raise CannotDraw("damaged metafile")
        words = record[text:text + 2 * count]
        if len(words) != 2 * count:
            raise CannotDraw("damaged metafile")
        player.write(words.decode("utf-16-le", "replace"), x, y, get(f"{count}i", steps) if steps else (), options,
                     get("4i", 56), (bounds[1], bounds[3] + 1))
    elif kind == 94:
        head, bits = struct.unpack("<4I", record[16:32])[:2], struct.unpack("<4I", record[16:32])[2:]
        image = dib(record[head[0]:sum(head)], record[bits[0]:sum(bits)], player.budget)
        if image[:2] != (8, 8):
            raise CannotDraw("metafile pattern brush")
        cells = [["#" + row[3 * i:3 * i + 3].hex() for i in range(8)] for row in image.rows]
        alone = {cell for row in cells for cell in row}
        player.objects[get("I", 8)[0]] = Brush(cells[0][0]) if len(alone) == 1 else Brush("", tuple(map(tuple, cells)))
    elif kind == 95:
        style, wide, brush, color, _, count = get("6I", 28)
        if brush not in (0, 1) or count > 16:
            raise CannotDraw("metafile pen brush")
        geometric = style & 0xF0000 == 0x10000
        made = pen(style & 0xF, wide if geometric else 0, color, get(f"{count}I", 52), {0: "round", 0x100: "square", 0x200: "butt"}[style & 0xF00],
                   {0: "round", 0x1000: "bevel", 0x2000: "miter"}[style & 0xF000])
        player.objects[get("I", 8)[0]] = made._replace(color="") if brush == 1 else made
    elif kind == 115:
        if get("I", 8)[0]:
            raise CannotDraw("metafile layout")
    else:
        raise CannotDraw(f"metafile record {kind}")


def pen(style, width, color, lengths=(), cap="round", join="round"):
    if width < 0 or style > 7 or style == 7 and not lengths:
        raise CannotDraw("metafile pen")
    dash = tuple(length / (width or 1) for length in lengths) if style == 7 else DASH.get(style, ())
    return Pen("" if style == 5 else colour(color), width, dash, "butt" if dash else cap, join)


def enhanced_blit(player, kind, record, get, piece):
    """BitBlt, StretchBlt and AlphaBlend."""
    x, y, w, h = get("4i", 24)
    rop = get("I", 40)[0]
    if not get("I", 88)[0] and kind != 114:
        player.patch(x, y, w, h, rop)
        return
    sx, sy = get("ii", 44)
    turn = get("6f", 52)
    if turn[:4] != (1, 0, 0, 1) or get("I", 80)[0]:
        raise CannotDraw("metafile source transform")
    sw, sh = (w, h) if kind == 76 else get("ii", 100)
    opacity, blend = rop >> 16 & 255, kind == 114
    if blend and (rop & 0xFF or rop >> 24 not in (0, 1)):
        raise CannotDraw("metafile blend")
    image = dib(piece(84), piece(92), player.budget, alpha=blend)
    if blend:
        if image.channels == 3 and rop >> 24:
            raise CannotDraw("metafile blend")
        if not rop >> 24:  # one opacity for all, whatever the fourth byte says
            rows = []
            for row in image.rows:
                full = bytearray(b"\xff" * (4 * image.width))
                for channel in range(3):
                    full[channel::4] = row[channel::image.channels]
                rows.append(bytes(full))
            image = image._replace(channels=4, rows=rows)
        image, rop = straight(image, opacity), SRCCOPY
    player.raster(image, (sx + int(turn[4]), sy + int(turn[5]), sw, sh), (x, y, w, h), rop)


# EMF+

def plus_records(raw, spans):
    for at, end in spans:
        while at < end:
            kind, flags, size, length = struct.unpack_from("<HHII", raw, at)
            if size < 12 or size % 4 or at + size > end or length > size - 12:
                raise CannotDraw("damaged metafile")
            yield kind, flags, raw[at + 12:at + 12 + length]
            at += size


def dual(raw, spans):
    """Whether the plain records are a whole picture: the header says so, or the EMF+ part draws nothing."""
    header = next(plus_records(raw, spans), (0, 0, b""))
    return header[0] == 0x4001 and header[1] & 1 or not any(
        kind == 0x4009 or 0x400A <= kind <= 0x401C or kind in (0x4036, 0x4037) for kind, _, _ in plus_records(raw, spans))


def enhanced_plus(raw, spans, player):
    """An EMF+ picture that is one bitmap on a clear ground: what screen copies are saved as."""
    objects = {}
    for kind, flags, data in plus_records(raw, spans):
        if kind == 0x4008:
            form = flags >> 8 & 127
            if flags >> 15 or form not in (5, 8):
                raise CannotDraw("EMF+ object")
            objects[flags & 255] = form, data
        elif kind == 0x4009:
            if data[3]:
                raise CannotDraw("EMF+ ground")
        elif kind == 0x4030:
            if flags & 255 != 2 or struct.unpack_from("<f", data)[0] != 1:  # pixels
                raise CannotDraw("EMF+ page")
        elif kind == 0x4023:
            if flags & 255:
                raise CannotDraw("EMF+ compositing")
        elif kind == 0x401A:
            form, image = objects[flags & 255]
            if form != 5:
                raise CannotDraw("EMF+ picture")
            unit, sx, sy, sw, sh = struct.unpack_from("<I4f", data, 4)
            x, y, w, h = struct.unpack_from("<4h" if flags & 0x4000 else "<4f", data, 24)
            if unit != 2 or any(v % 1 for v in (sx, sy, sw, sh)):
                raise CannotDraw("EMF+ picture")
            player.raster(plus_bitmap(image, player.budget), tuple(map(int, (sx, sy, sw, sh))), (x, y, w, h), SRCCOPY)
        elif kind not in (0x4001, 0x4002, 0x4003, 0x401D, 0x401E, 0x401F, 0x4020, 0x4021, 0x4022, 0x4024):
            raise CannotDraw(f"EMF+ record {kind}")
    if not player.layers:
        raise CannotDraw("EMF+ picture")
    return player.finish()


def plus_bitmap(data, budget):
    _, kind, width, height, stride, pixels, stored = struct.unpack_from("<IIiiiII", data)
    channels = {0x21808: 3, 0x22009: 3, 0x26200A: 4, 0xE200B: 4}.get(pixels)
    if kind != 1 or stored or channels is None or not (0 < width <= 32767 and 0 < height <= 32767):
        raise CannotDraw("EMF+ bitmap")
    budget.take("pixels", width * height)
    step = 3 if pixels == 0x21808 else 4
    if stride < width * step or len(data) < 28 + stride * height:
        raise CannotDraw("EMF+ bitmap")
    image = swapped(width, [data[28 + i * stride:28 + (i + 1) * stride] for i in range(height)], step, channels == 4)
    return straight(image) if pixels == 0xE200B else image


# WMF

def windows(raw, budget):
    at = 22 if raw[:4] == b"\xd7\xcd\xc6\x9a" else 0
    kind, words = struct.unpack_from("<HH", raw, at)
    if kind not in (1, 2) or words != 9:
        raise CannotDraw("not a metafile")
    at += 18
    records = []
    while True:
        size, kind = struct.unpack_from("<IH", raw, at)
        if size < 3 or at + 2 * size > len(raw) or len(records) >= MAX_RECORDS:
            raise CannotDraw("damaged metafile")
        if not kind:
            break
        records.append((kind, raw[at + 6:at + 2 * size]))
        at += 2 * size
    # The window is the picture: nothing else says how large it is.
    window = {kind: struct.unpack("<hh", data[:4])[::-1] for kind, data in reversed(records) if kind in (0x20B, 0x20C)}
    if 0x20C not in window:
        raise CannotDraw("metafile window")
    player = Player(budget, (0, 0, *window[0x20C]))
    player.dc.mode, player.dc.view_size = 8, window[0x20C]
    for kind, data in records:
        windows_record(player, kind, data)
    return player.finish()


def windows_record(player, kind, data):
    dc = player.dc
    get = lambda form, at=0: struct.unpack_from("<" + form, data, at)
    if kind in (0x626, 0x35, 0x107, 0x231, 0x234, 0x103):  # escapes, palettes, hints; the window sets the scale
        return
    if kind == 0x20B:
        dc.window = get("hh")[::-1]
    elif kind == 0x20C:
        dc.window_size = get("hh")[::-1]
    elif kind == 0x201:
        dc.back = colour(get("I")[0])
    elif kind == 0x209:
        dc.color = colour(get("I")[0])
    elif kind == 0x102:
        dc.opaque = get("H")[0] == 2
    elif kind == 0x104:
        dc.rop = get("H")[0]
    elif kind == 0x106:
        dc.rule = "nonzero" if get("H")[0] == 2 else "evenodd"
    elif kind == 0x12E:
        dc.align = get("H")[0]
    elif kind == 0x1E:
        player.save()
    elif kind == 0x127:
        player.restore(get("h")[0])
    elif kind == 0x2FA:
        style, width, _, color = get("HhhI")
        create(player, pen(style & 0xF, width, color))
    elif kind == 0x2FC:
        style, color = get("HI")
        if style not in (0, 1):
            raise CannotDraw("metafile hatched brush")
        create(player, Brush("" if style else colour(color)))
    elif kind == 0x2FB:
        height, _, angle, _, weight, italic, underline, strike, charset = get("5h4B")
        name = data[18:50].split(b"\0")[0]
        create(player, Font(height, weight >= 600, bool(italic), bool(underline), bool(strike), decoded(name, charset), charset, angle / 10))
    elif kind == 0x12D:
        player.select(get("H")[0])
    elif kind == 0x1F0:
        place = get("H")[0]
        if player.objects.pop(place, None) is not None:
            heapq.heappush(player.free, place)
    elif kind == 0x214:
        player.move(*get("hh")[::-1])
    elif kind == 0x213:
        player.onward(get("hh")[::-1])
    elif kind in (0x324, 0x325):
        player.polygon(get(f"{2 * get('H')[0]}h", 2), kind == 0x324)
    elif kind == 0x538:
        counts = get(f"{get('H')[0]}H", 2)
        player.polygons(counts, get(f"{2 * sum(counts)}h", 2 + 2 * len(counts)))
    elif kind in (0x41B, 0x418):
        bottom, right, top, left = get("4h")
        if kind == 0x418:
            player.ellipse(left, top, right, bottom)
        else:
            player.add(player.corners(left, top, right, bottom), True)
    elif kind == 0xA32:
        y, x, count, options = get("hhHH")
        at = 16 if options & 6 else 8
        words = data[at:at + count]
        if len(words) != count:
            raise CannotDraw("damaged metafile")
        steps = get(f"{count}h", at + count + count % 2) if len(data) >= at + count + count % 2 + 2 * count else ()
        text = decoded(words, dc.font.charset)
        if steps and len(text) != count:  # one width per byte; a letter of two bytes takes both
            widths, spot = [], 0
            for letter in text:
                length = 2 if ord(letter) > 127 else 1
                widths.append(sum(steps[spot:spot + length]))
                spot += length
            if spot != count:
                raise CannotDraw("metafile text")
            steps = tuple(widths)
        player.write(text, x, y, steps, options, get("4h", 8) if options & 6 else None)
    elif kind == 0xB41:
        rop, sh, sw, sy, sx, h, w, y, x = get("I8h")
        header = data[20:]
        size, _, _, _, depth, compression = struct.unpack_from("<IiiHHI", header)
        colors = struct.unpack_from("<I", header, 32)[0]
        start = size + 4 * (min(colors or 1 << depth, 1 << depth) if depth <= 8 else 0) + (12 if compression == 3 else 0)
        player.raster(dib(header, header[start:], player.budget), (sx, sy, sw, sh), (x, y, w, h), rop)
    else:
        raise CannotDraw(f"metafile record {kind:#x}")


def create(player, item):
    """An object takes the lowest free place."""
    place = heapq.heappop(player.free) if player.free else len(player.objects)
    player.objects[place] = item


def decoded(data, charset):
    if charset == 1:  # the writer's own system, unnamed: Korean text is taken as such
        try:
            return data.decode("cp949")
        except UnicodeDecodeError:
            charset = 0
    return data.decode(CODEPAGES[charset])
