"""Outlines of PPTX shapes: preset shapes, connectors and freeform paths as SVG path data.

The preset table is written for this app from the shapes' visible geometry. It covers common
shapes only; the caller draws and reports any other name as a rectangle. Sizes are CSS pixels.
"""
import math

# A freeform or guide list beyond these is refused, so one crafted shape cannot stall an import.
MAX_GUIDES = 4000
MAX_COMMANDS = 20000
FULL = 100000  # DrawingML writes a ratio as a count of 1/100000
DEGREE = 60000  # and an angle as a count of 1/60000 degree


class CannotDraw(Exception):
    """One object cannot be drawn. The caller keeps its place and reports it.

    Deliberately not a ValueError: a size limit refuses the whole document with ValueError, and an
    object-level fallback must never hide it.
    """


def tag(node):
    return node.tag.split("}")[-1]


class Path:
    """One outline. `points` holds each subpath's points, which give arrowheads a direction."""

    def __init__(self, fill="norm", stroke=True):
        self.data = []
        self.fill = fill
        self.stroke = stroke
        self.points = []
        self.closed = False

    def add(self, letter, *points):
        for x, y in points:
            if not (abs(x) < 1e7 and abs(y) < 1e7):  # also refuses nan and inf
                raise CannotDraw("coordinate")
        if letter == "M":
            self.points.append([])
        elif not self.points:
            raise CannotDraw("path without a start")
        self.points[-1].extend(points)
        self.data.append(letter + " ".join(f"{x:.2f} {y:.2f}" for x, y in points))
        return self

    def move(self, x, y):
        return self.add("M", (x, y))

    def line(self, *points):
        for point in points:
            self.add("L", point)
        return self

    def arc(self, cx, cy, rx, ry, start, end):
        """The ellipse from parameter angle `start` to `end` in degrees, clockwise when growing."""
        if not (abs(end - start) <= 360.001 and rx >= 0 and ry >= 0):
            raise CannotDraw("arc")
        at = lambda a: (cx + rx * math.cos(math.radians(a)), cy + ry * math.sin(math.radians(a)))
        self.add("L" if self.points else "M", at(start))
        steps = max(1, math.ceil(abs(end - start) / 90 - 1e-9))
        for i in range(1, steps + 1):
            x, y = at(start + (end - start) * i / steps)
            if not (abs(x) < 1e7 and abs(y) < 1e7):
                raise CannotDraw("coordinate")
            # A point just before the end keeps the tangent for an arrowhead.
            self.points[-1].extend([at(start + (end - start) * (i - 0.02) / steps), (x, y)])
            self.data.append(f"A{rx:.2f} {ry:.2f} 0 0 {int(end > start)} {x:.2f} {y:.2f}")
        return self

    def close(self):
        self.data.append("Z")
        self.closed = True
        return self

    @property
    def d(self):
        return "".join(self.data)


def polygon(*points, fill="norm", stroke=True):
    return Path(fill, stroke).move(*points[0]).line(*points[1:]).close()


def polyline(*points):
    return Path("none").move(*points[0]).line(*points[1:])


def ellipse(cx, cy, rx, ry, **paint):
    return Path(**paint).arc(cx, cy, rx, ry, 0, 360).close()


def rounded(w, h, radii, cut=False):
    """A rectangle with its corners (top left, top right, bottom right, bottom left) rounded or cut."""
    path = Path()
    tl, tr, br, bl = radii
    for radius, x, y, start in ((tl, 0, 0, 180), (tr, w, 0, 270), (br, w, h, 0), (bl, 0, h, 90)):
        cx, cy = x + (radius if x == 0 else -radius), y + (radius if y == 0 else -radius)
        if radius <= 0:
            path.add("L" if path.points else "M", (x, y))
        elif cut:
            for angle in (start, start + 90):
                path.add("L" if path.points else "M", (cx + radius * math.cos(math.radians(angle)),
                                                       cy + radius * math.sin(math.radians(angle))))
        else:
            path.arc(cx, cy, radius, radius, start, start + 90)
    return path.close()


def around(w, h, count, ratio=1.0, inner=None):
    """A regular polygon or star, stretched so that its outer points touch the box."""
    total = count * (2 if inner is not None else 1)
    points = []
    for i in range(total):
        angle = math.radians(-90 + 360 * i / total)
        reach = inner if inner is not None and i % 2 else ratio
        points.append((reach * math.cos(angle), reach * math.sin(angle)))
    outer = points[::2] if inner is not None else points
    left, right = min(p[0] for p in outer), max(p[0] for p in outer)
    top, bottom = min(p[1] for p in outer), max(p[1] for p in outer)
    return polygon(*[((x - left) / (right - left) * w, (y - top) / (bottom - top) * h) for x, y in points])


def clamp(value, low, high):
    return max(low, min(high, value))


# Each entry: the default adjustments and a function of (width, height, shorter side, adjustments)
# that returns the paths and, when text does not use the whole box, the text rectangle.
PRESETS = {}


def shape(*names, adjust=()):
    def register(function):
        for name in names:
            PRESETS[name] = adjust, function
        return function
    return register


@shape("rect", "flowChartProcess")
def _rect(w, h, s, a):
    return [rounded(w, h, (0, 0, 0, 0))], None


@shape("roundRect", "flowChartAlternateProcess", adjust=(16667,))
def _round_rect(w, h, s, a):
    r = s * clamp(a[0], 0, 50000) / FULL
    inset = r * (1 - math.sqrt(0.5))
    return [rounded(w, h, (r,) * 4)], (inset, inset, w - inset, h - inset)


def corners(names, adjust, pick, cut):
    """Rectangles where only some corners are rounded or cut."""
    @shape(*names, adjust=adjust)
    def draw(w, h, s, a):
        radii = pick([s * clamp(v, 0, 50000) / FULL for v in a])
        inset = max(radii) * (0.5 if cut else 1 - math.sqrt(0.5))
        return [rounded(w, h, radii, cut)], (inset, inset, w - inset, h - inset)
    return draw


corners(("round1Rect",), (16667,), lambda r: (0, r[0], 0, 0), False)
corners(("round2SameRect",), (16667, 0), lambda r: (r[0], r[0], r[1], r[1]), False)
corners(("round2DiagRect",), (16667, 0), lambda r: (r[0], r[1], r[0], r[1]), False)
corners(("snip1Rect",), (16667,), lambda r: (0, r[0], 0, 0), True)
corners(("snip2SameRect",), (16667, 0), lambda r: (r[0], r[0], r[1], r[1]), True)
corners(("snip2DiagRect",), (0, 16667), lambda r: (r[0], r[1], r[0], r[1]), True)


def inscribed(w, h):
    dx, dy = w / 2 * (1 - math.sqrt(0.5)), h / 2 * (1 - math.sqrt(0.5))
    return dx, dy, w - dx, h - dy


@shape("ellipse", "flowChartConnector")
def _ellipse(w, h, s, a):
    return [ellipse(w / 2, h / 2, w / 2, h / 2)], inscribed(w, h)


def junction(name, spokes):
    @shape(name)
    def draw(w, h, s, a):
        lines = [polyline(*[(w / 2 + side * w / 2 * math.cos(angle), h / 2 + side * h / 2 * math.sin(angle))
                            for side in (-1, 1)]) for angle in map(math.radians, spokes)]
        return [ellipse(w / 2, h / 2, w / 2, h / 2)] + lines, inscribed(w, h)
    return draw


junction("flowChartSummingJunction", (45, 135))
junction("flowChartOr", (0, 90))


@shape("triangle", "flowChartExtract", adjust=(50000,))
def _triangle(w, h, s, a):
    x = w * clamp(a[0], 0, FULL) / FULL
    return [polygon((0, h), (x, 0), (w, h))], (x / 2, h / 2, (x + w) / 2, h)


@shape("flowChartMerge")
def _merge(w, h, s, a):
    return [polygon((0, 0), (w, 0), (w / 2, h))], (w / 4, 0, w * 3 / 4, h / 2)


@shape("rtTriangle")
def _right_triangle(w, h, s, a):
    return [polygon((0, h), (0, 0), (w, h))], (w / 12, h * 7 / 12, w * 7 / 12, h * 11 / 12)


@shape("diamond", "flowChartDecision")
def _diamond(w, h, s, a):
    return [polygon((0, h / 2), (w / 2, 0), (w, h / 2), (w / 2, h))], (w / 4, h / 4, w * 3 / 4, h * 3 / 4)


@shape("parallelogram", adjust=(25000,))
def _parallelogram(w, h, s, a):
    x = clamp(s * a[0] / FULL, 0, w)
    return [polygon((0, h), (x, 0), (w, 0), (w - x, h))], (x / 2, 0, w - x / 2, h)


@shape("flowChartInputOutput")
def _input_output(w, h, s, a):
    return [polygon((0, h), (w / 5, 0), (w, 0), (w * 4 / 5, h))], (w / 5, 0, w * 4 / 5, h)


@shape("trapezoid", adjust=(25000,))
def _trapezoid(w, h, s, a):
    x = clamp(s * a[0] / FULL, 0, w / 2)
    return [polygon((0, h), (x, 0), (w - x, 0), (w, h))], (x / 2, 0, w - x / 2, h)


@shape("flowChartManualOperation")
def _manual_operation(w, h, s, a):
    return [polygon((0, 0), (w, 0), (w * 4 / 5, h), (w / 5, h))], (w / 5, 0, w * 4 / 5, h)


@shape("flowChartManualInput")
def _manual_input(w, h, s, a):
    return [polygon((0, h / 5), (w, 0), (w, h), (0, h))], (0, h / 5, w, h)


@shape("flowChartPunchedCard")
def _punched_card(w, h, s, a):
    return [polygon((0, h / 5), (w / 5, 0), (w, 0), (w, h), (0, h))], (0, h / 5, w, h)


@shape("flowChartOffpageConnector")
def _offpage(w, h, s, a):
    return [polygon((0, 0), (w, 0), (w, h * 4 / 5), (w / 2, h), (0, h * 4 / 5))], (0, 0, w, h * 4 / 5)


@shape("flowChartPredefinedProcess")
def _predefined(w, h, s, a):
    x = w / 8
    return [rounded(w, h, (0,) * 4), polyline((x, 0), (x, h)), polyline((w - x, 0), (w - x, h))], (x, 0, w - x, h)


@shape("flowChartInternalStorage")
def _internal_storage(w, h, s, a):
    x, y = w / 8, h / 8
    return [rounded(w, h, (0,) * 4), polyline((x, 0), (x, h)), polyline((0, y), (w, y))], (x, y, w, h)


@shape("flowChartTerminator")
def _terminator(w, h, s, a):
    r = min(w / 2, h / 2, w * 0.161)
    path = Path().arc(r, h / 2, r, h / 2, 90, 270).arc(w - r, h / 2, r, h / 2, 270, 450).close()
    return [path], (r * 0.3, h * 0.15, w - r * 0.3, h * 0.85)


@shape("flowChartDelay")
def _delay(w, h, s, a):
    path = Path().move(0, 0).arc(w / 2, h / 2, w / 2, h / 2, 270, 450).line((0, h)).close()
    return [path], (0, h * 0.15, w * 0.85, h * 0.85)


@shape("flowChartDocument")
def _document(w, h, s, a):
    path = Path().move(0, 0).line((w, 0), (w, h * 0.8))
    path.add("C", (w / 2, h * 0.8), (w / 2, h * 1.1), (0, h * 0.93)).close()
    return [path], (0, 0, w, h * 0.8)


@shape("flowChartMultidocument")
def _multidocument(w, h, s, a):
    at = lambda *points: [(x * w / 21600, y * h / 21600) for x, y in points]
    front = Path().move(*at((0, 20782))[0]).add("C", *at((9298, 23542), (9298, 18022), (18595, 18022)))
    sheets = [front.line(*at((18595, 3675), (0, 3675))).close()]
    for left, top, right, bottom, inner, edge, under in ((1532, 1815, 20000, 16252, 18595, 16352, 3675),
                                                         (2972, 0, 21600, 14392, 20000, 14467, 1815)):
        sheet = Path().move(*at((left, under))[0]).line(*at((left, top), (right, top), (right, bottom)))
        sheet.add("C", *at(((right + inner) / 2, bottom), (inner, edge), (inner, edge)))
        sheets.append(sheet.line(*at((inner, under))).close())
    return sheets, (0, h * 3675 / 21600, w * 18595 / 21600, h * 18022 / 21600)


@shape("flowChartPunchedTape")
def _punched_tape(w, h, s, a):
    rx, ry = w / 4, h / 10
    path = Path().arc(rx, ry, rx, ry, 180, 0).arc(w - rx, ry, rx, ry, 180, 360)
    path.arc(w - rx, h - ry, rx, ry, 0, -180).arc(rx, h - ry, rx, ry, 0, 180).close()
    return [path], (0, h / 5, w, h * 4 / 5)


@shape("hexagon", adjust=(25000,))
def _hexagon(w, h, s, a):
    x = clamp(s * a[0] / FULL, 0, w / 2)
    return [polygon((0, h / 2), (x, 0), (w - x, 0), (w, h / 2), (w - x, h), (x, h))], (x / 2, h / 8, w - x / 2, h * 7 / 8)


@shape("flowChartPreparation")
def _preparation(w, h, s, a):
    x = w / 5
    return [polygon((0, h / 2), (x, 0), (w - x, 0), (w, h / 2), (w - x, h), (x, h))], (x, 0, w - x, h)


@shape("octagon", adjust=(29289,))
def _octagon(w, h, s, a):
    r = s * clamp(a[0], 0, 50000) / FULL
    return [rounded(w, h, (r,) * 4, cut=True)], (r / 2, r / 2, w - r / 2, h - r / 2)


def regular(name, count):
    @shape(name)
    def draw(w, h, s, a):
        return [around(w, h, count)], inscribed(w, h)
    return draw


for _name, _count in (("pentagon", 5), ("heptagon", 7), ("decagon", 10), ("dodecagon", 12)):
    regular(_name, _count)


def star(count, inner):
    @shape(f"star{count}", adjust=(inner,))
    def draw(w, h, s, a):
        reach = clamp(a[0], 0, 50000) / 50000
        dx, dy = (1 - reach * math.sqrt(0.5)) * w / 2, (1 - reach * math.sqrt(0.5)) * h / 2
        return [around(w, h, count, inner=reach)], (dx, dy, w - dx, h - dy)
    return draw


for _count, _inner in ((4, 12500), (5, 19098), (6, 28868), (7, 34601), (8, 37500), (10, 42533),
                       (12, 37500), (16, 37500), (24, 37500), (32, 37500)):
    star(_count, _inner)


@shape("plus", adjust=(25000,))
def _plus(w, h, s, a):
    r = s * clamp(a[0], 0, 50000) / FULL
    return [cross(0, 0, w, h, r, r)], (0, r, w, h - r) if w >= h else (r, 0, w - r, h)


def cross(left, top, right, bottom, dx, dy):
    x1, x2, y1, y2 = left + dx, right - dx, top + dy, bottom - dy
    return polygon((left, y1), (x1, y1), (x1, top), (x2, top), (x2, y1), (right, y1),
                   (right, y2), (x2, y2), (x2, bottom), (x1, bottom), (x1, y2), (left, y2))


# The operators leave a margin of about 13% around the sign.
MARGIN = 0.13255


@shape("mathPlus", adjust=(23520,))
def _math_plus(w, h, s, a):
    half = s * clamp(a[0], 0, 73490) / FULL / 2
    x, y = w * MARGIN, h * MARGIN
    return [cross(x, y, w - x, h - y, w / 2 - x - half, h / 2 - y - half)], None


@shape("mathMinus", adjust=(23520,))
def _math_minus(w, h, s, a):
    x, half = w * MARGIN, h * clamp(a[0], 0, FULL) / FULL / 2
    return [polygon((x, h / 2 - half), (w - x, h / 2 - half), (w - x, h / 2 + half), (x, h / 2 + half))], None


@shape("mathEqual", adjust=(23520, 11760))
def _math_equal(w, h, s, a):
    x, bar = w * MARGIN, h * clamp(a[0], 0, 36745) / FULL
    gap = h * clamp(a[1], 0, FULL) / FULL / 2
    bars = [(h / 2 - gap - bar, h / 2 - gap), (h / 2 + gap, h / 2 + gap + bar)]
    return [polygon((x, top), (w - x, top), (w - x, bottom), (x, bottom)) for top, bottom in bars], None


@shape("mathMultiply", adjust=(23520,))
def _math_multiply(w, h, s, a):
    diagonal = math.hypot(w, h) or 1
    cos, sin = max(w / diagonal, 1e-6), max(h / diagonal, 1e-6)
    half, reach = s * clamp(a[0], 0, 51965) / FULL / 2, diagonal * 0.51965 / 2
    # The upper right arm; the other three mirror it. The bars' edges cross on the box's axes.
    tip = [(reach * cos - half * sin, -reach * sin - half * cos), (reach * cos + half * sin, -reach * sin + half * cos)]
    points = [(0, -half / cos), *tip, (half / sin, 0), *[(x, -y) for x, y in reversed(tip)],
              (0, half / cos), *[(-x, -y) for x, y in tip], (-half / sin, 0), *[(-x, y) for x, y in reversed(tip)]]
    return [polygon(*[(w / 2 + x, h / 2 + y) for x, y in points])], None


@shape("donut", adjust=(25000,))
def _donut(w, h, s, a):
    t = s * clamp(a[0], 0, 50000) / FULL
    path = Path().arc(w / 2, h / 2, w / 2, h / 2, 0, 360).close()
    return [hole(path, ellipse(w / 2, h / 2, w / 2 - t, h / 2 - t))], inscribed(w, h)


def hole(path, *others):
    """Add outlines to a path; the even-odd rule leaves their overlap empty."""
    for other in others:
        path.data.extend(other.data)
        path.points.extend(other.points)
    return path


@shape("noSmoking", adjust=(18750,))
def _no_smoking(w, h, s, a):
    t = s * clamp(a[0], 0, 50000) / FULL
    rx, ry = w / 2 - t, h / 2 - t
    angle = math.atan2(h, w)
    # Where the bar's two edges, half its width from the diagonal, meet the inner ellipse.
    nx, ny = -math.sin(angle) * rx, math.cos(angle) * ry
    reach, turn = math.hypot(nx, ny), math.degrees(math.atan2(ny, nx))
    path = ellipse(w / 2, h / 2, w / 2, h / 2)
    if reach > t / 2:
        spread = math.degrees(math.acos(t / 2 / reach))
        path = hole(path, *[Path().arc(w / 2, h / 2, rx, ry, middle - spread, middle + spread).close()
                            for middle in (turn, turn + 180)])
    return [path], inscribed(w, h)


def turn(start, end):
    """Start and end angles in degrees with the sweep running clockwise."""
    start, end = start / DEGREE % 360, end / DEGREE % 360
    return start, end + (360 if end <= start else 0)


def along(angle, rx, ry):
    """The parameter angle of the ellipse point seen at `angle` from the centre."""
    if rx <= 0 or ry <= 0:
        return angle
    seen = math.radians(angle)
    base = math.degrees(math.atan2(rx * math.sin(seen), ry * math.cos(seen)))
    return base + 360 * round((angle - base) / 360)


@shape("arc", adjust=(16200000, 0))
def _arc(w, h, s, a):
    start, end = [along(v, w, h) for v in turn(*a)]
    area = Path("norm", False).arc(w / 2, h / 2, w / 2, h / 2, start, end).line((w / 2, h / 2)).close()
    return [area, Path("none").arc(w / 2, h / 2, w / 2, h / 2, start, end)], None


@shape("pie", adjust=(0, 16200000))
def _pie(w, h, s, a):
    start, end = [along(v, w, h) for v in turn(*a)]
    return [Path().arc(w / 2, h / 2, w / 2, h / 2, start, end).line((w / 2, h / 2)).close()], inscribed(w, h)


@shape("chord", adjust=(2700000, 16200000))
def _chord(w, h, s, a):
    start, end = [along(v, w, h) for v in turn(*a)]
    return [Path().arc(w / 2, h / 2, w / 2, h / 2, start, end).close()], inscribed(w, h)


@shape("blockArc", adjust=(10800000, 0, 25000))
def _block_arc(w, h, s, a):
    start, end = turn(*a[:2])
    t = s * clamp(a[2], 0, 50000) / FULL
    rx, ry = w / 2 - t, h / 2 - t
    path = Path().arc(w / 2, h / 2, w / 2, h / 2, along(start, w, h), along(end, w, h))
    return [path.arc(w / 2, h / 2, rx, ry, along(end, rx, ry), along(start, rx, ry)).close()], None


@shape("teardrop", adjust=(100000,))
def _teardrop(w, h, s, a):
    reach = clamp(a[0], 0, 200000) / FULL
    tip = w / 2 + w / 2 * reach, h / 2 - h / 2 * reach
    path = Path().arc(w / 2, h / 2, w / 2, h / 2, 0, 270)
    path.add("Q", ((w / 2 + tip[0]) / 2, 0), tip).add("Q", (w, (h / 2 + tip[1]) / 2), (w, h / 2))
    return [path.close()], inscribed(w, h)


@shape("heart")
def _heart(w, h, s, a):
    path = Path().move(w / 2, h / 4).add("C", (w * 0.71, -h / 3), (w * 1.52, h / 4), (w / 2, h))
    path.add("C", (-w * 0.52, h / 4), (w * 0.29, -h / 3), (w / 2, h / 4)).close()
    return [path], (w / 6, h / 4, w * 5 / 6, h * 2 / 3)


@shape("moon", adjust=(50000,))
def _moon(w, h, s, a):
    depth = w * clamp(a[0], 0, 87500) / FULL
    path = Path().arc(w, h / 2, w, h / 2, 90, 270).arc(w, h / 2, w - depth, h / 2, 270, 90).close()
    return [path], (w * 0.15, h / 4, depth, h * 3 / 4)


@shape("cloud")
def _cloud(w, h, s, a):
    # Nine even bumps around an ellipse.
    path, count = Path(), 9
    at = lambda i, reach: (w / 2 + w * reach * math.cos(math.tau * i / count),
                           h / 2 + h * reach * math.sin(math.tau * i / count))
    path.move(*at(0, 0.42))
    for i in range(count):
        path.add("C", at(i + 0.15, 0.56), at(i + 0.85, 0.56), at(i + 1, 0.42))
    return [path.close()], (w * 0.15, h * 0.15, w * 0.85, h * 0.85)


@shape("frame", adjust=(12500,))
def _frame(w, h, s, a):
    t = s * clamp(a[0], 0, 50000) / FULL
    inner = polygon((t, t), (w - t, t), (w - t, h - t), (t, h - t))
    return [hole(rounded(w, h, (0,) * 4), inner)], (t, t, w - t, h - t)


@shape("halfFrame", adjust=(33333, 33333))
def _half_frame(w, h, s, a):
    x = clamp(s * a[1] / FULL, 0, w)
    y = clamp(s * a[0] / FULL, 0, h - x * h / w if w else 0)
    slope = w / h if h else 0
    return [polygon((0, 0), (w, 0), (w - y * slope, y), (x, y), (x, h - (x / slope if slope else 0)), (0, h))], None


@shape("corner", adjust=(50000, 50000))
def _corner(w, h, s, a):
    x, y = clamp(s * a[1] / FULL, 0, w), h - clamp(s * a[0] / FULL, 0, h)
    return [polygon((0, 0), (x, 0), (x, y), (w, y), (w, h), (0, h))], (0, y, w, h)


@shape("diagStripe", adjust=(50000,))
def _diagonal_stripe(w, h, s, a):
    r = clamp(a[0], 0, FULL) / FULL
    return [polygon((0, h * r), (w * r, 0), (w, 0), (0, h))], (0, 0, w * (1 + r) / 2, h * (1 + r) / 2)


@shape("plaque", adjust=(16667,))
def _plaque(w, h, s, a):
    r = s * clamp(a[0], 0, 50000) / FULL
    path = Path()
    for x, y, start in ((0, 0, 90), (w, 0, 180), (w, h, 270), (0, h, 360)):
        path.arc(x, y, r, r, start, start - 90)
    inset = r * math.sqrt(0.5)
    return [path.close()], (inset, inset, w - inset, h - inset)


@shape("foldedCorner", adjust=(16667,))
def _folded_corner(w, h, s, a):
    r = s * clamp(a[0], 0, 50000) / FULL
    page = polygon((0, 0), (w, 0), (w, h - r), (w - r, h), (0, h))
    return [page, polygon((w - r, h), (w - r * 0.8, h - r * 0.8), (w, h - r), fill="darkenLess")], (0, 0, w, h - r)


@shape("bevel", adjust=(12500,))
def _bevel(w, h, s, a):
    t = s * clamp(a[0], 0, 50000) / FULL
    outer, inner = ((0, 0), (w, 0), (w, h), (0, h)), ((t, t), (w - t, t), (w - t, h - t), (t, h - t))
    sides = [polygon(outer[i], outer[(i + 1) % 4], inner[(i + 1) % 4], inner[i], fill=fill)
             for i, fill in enumerate(("lightenLess", "darken", "darkenLess", "lighten"))]
    return [polygon(*inner)] + sides, (t, t, w - t, h - t)


@shape("cube", adjust=(25000,))
def _cube(w, h, s, a):
    t = s * clamp(a[0], 0, FULL) / FULL
    return [polygon((0, t), (w - t, t), (w - t, h), (0, h)),
            polygon((0, t), (t, 0), (w, 0), (w - t, t), fill="lightenLess"),
            polygon((w - t, t), (w, 0), (w, h - t), (w - t, h), fill="darkenLess")], (0, t, w - t, h)


@shape("can", adjust=(25000,))
def _can(w, h, s, a):
    r = clamp(s * a[0] / FULL / 2, 0, h / 2)
    body = Path().arc(w / 2, r, w / 2, r, 180, 0).arc(w / 2, h - r, w / 2, r, 0, 180).close()
    return [body, ellipse(w / 2, r, w / 2, r, fill="lighten")], (0, 2 * r, w, h - r)


@shape("flowChartMagneticDisk")
def _magnetic_disk(w, h, s, a):
    r = h / 6
    body = Path().arc(w / 2, r, w / 2, r, 180, 360).arc(w / 2, h - r, w / 2, r, 0, 180).close()
    return [body, Path("none").arc(w / 2, r, w / 2, r, 180, 0)], (0, h / 3, w, h * 5 / 6)


def arrow(names, draw, adjust=(50000, 50000)):
    """A block arrow drawn pointing right, then turned to each named direction."""
    turns = {"right": lambda w, h: lambda x, y: (x, y), "left": lambda w, h: lambda x, y: (w - x, y),
             "down": lambda w, h: lambda x, y: (y, x), "up": lambda w, h: lambda x, y: (y, h - x)}
    for name, direction in names:
        def place(w, h, s, a, direction=direction):
            tall = direction in ("down", "up")
            points, (l, t, r, b) = draw(*((h, w) if tall else (w, h)), s, a)
            put = turns[direction](w, h)
            (x1, y1), (x2, y2) = put(l, t), put(r, b)
            return [polygon(*[put(x, y) for x, y in points])], (min(x1, x2), min(y1, y2), max(x1, x2), max(y1, y2))
        PRESETS[name] = adjust, place


def _block_arrow(w, h, s, a, notch=False):
    y = h / 2 - h * clamp(a[0], 0, FULL) / FULL / 2
    head = clamp(s * a[1] / FULL, 0, w)
    slope = head / (h / 2) if h else 0  # how far the head runs per pixel from its tip
    points = [(0, y), (w - head, y), (w - head, 0), (w, h / 2), (w - head, h), (w - head, h - y), (0, h - y)]
    left = (h / 2 - y) * slope if notch else 0
    return points + ([(left, h / 2)] if notch else []), (left, y, w - head + y * slope, h - y)


def _double_arrow(w, h, s, a):
    y = h / 2 - h * clamp(a[0], 0, FULL) / FULL / 2
    head = clamp(s * a[1] / FULL, 0, w / 2)
    inset = head - y * head / (h / 2) if h else 0
    return [(0, h / 2), (head, 0), (head, y), (w - head, y), (w - head, 0), (w, h / 2), (w - head, h),
            (w - head, h - y), (head, h - y), (head, h)], (inset, y, w - inset, h - y)


def _arrow_callout(w, h, s, a):
    """A box with a block arrow on one side; the text stays in the box."""
    half = clamp(s * a[1] / FULL, 0, h / 2)
    shaft = clamp(s * a[0] / FULL / 2, 0, half)
    head = clamp(s * a[2] / FULL, 0, w)
    box = clamp(w * a[3] / FULL, 0, w - head)
    y = h / 2
    return [(0, 0), (box, 0), (box, y - shaft), (w - head, y - shaft), (w - head, y - half), (w, y),
            (w - head, y + half), (w - head, y + shaft), (box, y + shaft), (box, h), (0, h)], (0, 0, box, h)


arrow((("rightArrowCallout", "right"), ("leftArrowCallout", "left"), ("downArrowCallout", "down"),
       ("upArrowCallout", "up")), _arrow_callout, (25000, 25000, 25000, 64977))
arrow((("rightArrow", "right"), ("leftArrow", "left"), ("downArrow", "down"), ("upArrow", "up")), _block_arrow)
arrow((("notchedRightArrow", "right"),), lambda w, h, s, a: _block_arrow(w, h, s, a, True))
arrow((("leftRightArrow", "right"), ("upDownArrow", "down")), _double_arrow)


@shape("homePlate", adjust=(50000,))
def _home_plate(w, h, s, a):
    x = w - clamp(s * a[0] / FULL, 0, w)
    return [polygon((0, 0), (x, 0), (w, h / 2), (x, h), (0, h))], (0, 0, (x + w) / 2, h)


@shape("chevron", adjust=(50000,))
def _chevron(w, h, s, a):
    x = clamp(s * a[0] / FULL, 0, w)
    points = (0, 0), (w - x, 0), (w, h / 2), (w - x, h), (0, h), (x, h / 2)
    return [polygon(*points)], (x, 0, w - x, h) if w > 2 * x else None


def bracket(name, mirror):
    @shape(name, adjust=(8333,))
    def draw(w, h, s, a):
        r = clamp(s * a[0] / FULL, 0, h / 2)
        if mirror:
            paths = [Path(*paint).arc(0, r, w, r, 270, 360).arc(0, h - r, w, r, 0, 90)
                     for paint in (("norm", False), ("none", True))]
            rect = 0, r * 0.29, w * 0.71, h - r * 0.29
        else:
            paths = [Path(*paint).arc(w, h - r, w, r, 90, 180).arc(w, r, w, r, 180, 270)
                     for paint in (("norm", False), ("none", True))]
            rect = w * 0.29, r * 0.29, w, h - r * 0.29
        paths[0].close()
        return paths, rect
    return draw


bracket("leftBracket", False)
bracket("rightBracket", True)


def _brace(path, x0, x1, top, bottom, middle, r):
    """A curly brace from (x0, top) to (x0, bottom) with its point at (x1, middle)."""
    mid, dx, down = (x0 + x1) / 2, (x1 - x0) / 2, 1 if bottom > top else -1
    r *= down
    path.add("Q", (mid, top), (mid, top + r)).line((mid, middle - r)).add("Q", (mid, middle), (mid + dx, middle))
    return path.add("Q", (mid, middle), (mid, middle + r)).line((mid, bottom - r)).add("Q", (mid, bottom), (x0, bottom))


def brace(name, mirror):
    @shape(name, adjust=(8333, 50000))
    def draw(w, h, s, a):
        middle = h * clamp(a[1], 0, FULL) / FULL
        r = clamp(s * a[0] / FULL, 0, min(middle, h - middle) / 2)
        x0, x1 = (0, w) if mirror else (w, 0)
        paths = [_brace(Path(*paint).move(x0, 0), x0, x1, 0, h, middle, r) for paint in (("norm", False), ("none", True))]
        paths[0].close()
        return paths, (0, 0, w * 0.65, h) if mirror else (w * 0.35, 0, w, h)
    return draw


brace("leftBrace", False)
brace("rightBrace", True)


@shape("bracketPair", adjust=(16667,))
def _bracket_pair(w, h, s, a):
    r = s * clamp(a[0], 0, 50000) / FULL
    area = rounded(w, h, (r,) * 4)
    area.stroke = False
    left = Path("none").arc(r, h - r, r, r, 90, 180).arc(r, r, r, r, 180, 270)
    right = Path("none").arc(w - r, r, r, r, 270, 360).arc(w - r, h - r, r, r, 0, 90)
    inset = r * 0.29
    return [area, left, right], (inset, inset, w - inset, h - inset)


@shape("bracePair", adjust=(8333,))
def _brace_pair(w, h, s, a):
    r = s * clamp(a[0], 0, 25000) / FULL
    left = _brace(Path("none").move(2 * r, 0), 2 * r, 0, 0, h, h / 2, r)
    right = _brace(Path("none").move(w - 2 * r, 0), w - 2 * r, w, 0, h, h / 2, r)
    area = hole(_brace(Path("norm", False).move(2 * r, 0), 2 * r, 0, 0, h, h / 2, r))
    _brace(area.line((w - 2 * r, h)), w - 2 * r, w, h, 0, h / 2, r).close()
    return [area, left, right], (1.3 * r, 0.3 * r, w - 1.3 * r, h - 0.3 * r)


def _pointer(w, h, a):
    """A callout's tip, the side it leaves from and that side's two foot points."""
    dx, dy = w * a[0] / FULL, h * a[1] / FULL
    x, y = w / 2 + dx, h / 2 + dy
    near = lambda size, offset: (size * 7 / 12, size * 10 / 12) if offset > 0 else (size * 2 / 12, size * 5 / 12)
    if abs(dy) * w >= abs(dx) * h:
        first, last = near(w, dx)
        return (x, y), ("bottom" if dy > 0 else "top"), (first, last)
    first, last = near(h, dy)
    return (x, y), ("right" if dx > 0 else "left"), (first, last)


def callout(name, radius):
    @shape(name, adjust=(-20833, 62500, 16667) if radius else (-20833, 62500))
    def draw(w, h, s, a):
        r = s * clamp(a[2], 0, 50000) / FULL if radius else 0
        tip, side, (first, last) = _pointer(w, h, a)
        path = Path()
        edges = (("top", (0, 0), 180, lambda t: (t, 0), (first, last)), ("right", (w, 0), 270, lambda t: (w, t), (first, last)),
                 ("bottom", (w, h), 0, lambda t: (t, h), (last, first)), ("left", (0, h), 90, lambda t: (0, t), (last, first)))
        for edge, (x, y), start, at, feet in edges:
            if r:
                path.arc(x + (r if x == 0 else -r), y + (r if y == 0 else -r), r, r, start, start + 90)
            else:
                path.add("L" if path.points else "M", (x, y))
            if edge == side:
                path.line(at(feet[0]), tip, at(feet[1]))
        inset = r * 0.29
        return [path.close()], (inset, inset, w - inset, h - inset)
    return draw


callout("wedgeRectCallout", False)
callout("wedgeRoundRectCallout", True)


@shape("wedgeEllipseCallout", adjust=(-20833, 62500))
def _ellipse_callout(w, h, s, a):
    dx, dy = w * a[0] / FULL, h * a[1] / FULL
    middle = math.degrees(math.atan2(dy * w, dx * h))  # on the circle the ellipse is stretched from
    path = Path().arc(w / 2, h / 2, w / 2, h / 2, middle + 11, middle + 349)
    return [path.line((w / 2 + dx, h / 2 + dy)).close()], inscribed(w, h)


def line_callout(name, border):
    @shape(name, adjust=(18750, -8333, 112500, -38333))
    def draw(w, h, s, a):
        box = rounded(w, h, (0,) * 4)
        box.stroke = border
        y1, x1, y2, x2 = [v / FULL for v in a]
        return [box, polyline((w * x1, h * y1), (w * x2, h * y2))], None
    return draw


line_callout("borderCallout1", True)
line_callout("callout1", False)


def connector(names, adjust, corners_of):
    """Straight connectors through the corner points; the curved ones round every corner."""
    def bent(w, h, s, a):
        return [polyline(*corners_of(w, h, a))], None

    def curved(w, h, s, a):
        points = corners_of(w, h, a)
        path = Path("none").move(*points[0])
        for i in range(1, len(points) - 1):
            corner, after = points[i], points[i + 1]
            end = after if i == len(points) - 2 else ((corner[0] + after[0]) / 2, (corner[1] + after[1]) / 2)
            path.add("Q", corner, end)
        return [path], None
    PRESETS[names[0]] = adjust, bent
    if len(names) > 1:
        PRESETS[names[1]] = adjust, curved


connector(("line",), (), lambda w, h, a: [(0, 0), (w, h)])
connector(("straightConnector1",), (), lambda w, h, a: [(0, 0), (w, h)])
connector(("bentConnector2", "curvedConnector2"), (), lambda w, h, a: [(0, 0), (w, 0), (w, h)])
connector(("bentConnector3", "curvedConnector3"), (50000,), lambda w, h, a: [
    (0, 0), (w * a[0] / FULL, 0), (w * a[0] / FULL, h), (w, h)])
connector(("bentConnector4", "curvedConnector4"), (50000, 50000), lambda w, h, a: [
    (0, 0), (w * a[0] / FULL, 0), (w * a[0] / FULL, h * a[1] / FULL), (w, h * a[1] / FULL), (w, h)])
connector(("bentConnector5", "curvedConnector5"), (50000, 50000, 50000), lambda w, h, a: [
    (0, 0), (w * a[0] / FULL, 0), (w * a[0] / FULL, h * a[1] / FULL), (w * a[2] / FULL, h * a[1] / FULL),
    (w * a[2] / FULL, h), (w, h)])


def preset(node, name, w, h):
    """The paths and text rectangle of a preset shape, or None for a name the table does not have."""
    if name not in PRESETS:
        return None
    adjust, draw = PRESETS[name]
    values = list(adjust)
    for guide in (node.findall("./{*}avLst/{*}gd") if node is not None else [])[:16]:
        key, formula = guide.get("name", ""), guide.get("fmla", "").split()
        index = 0 if key == "adj" else int(key[3:]) - 1 if key[:3] == "adj" and key[3:].isdecimal() and len(key) < 6 else -1
        if 0 <= index < len(values) and len(formula) == 2 and formula[0] == "val":
            values[index] = clamp(real(formula[1]), -1e8, 1e8)
    paths, rect = draw(w, h, min(w, h), values)
    return paths, rect or (0, 0, w, h)


def real(text):
    try:
        value = float(text)
    except (TypeError, ValueError):
        raise CannotDraw("number") from None
    if not math.isfinite(value):
        raise CannotDraw("number")
    return value


def formula(text, value):
    """One DrawingML guide formula. `value` resolves a guide name or a number."""
    parts = text.split()
    if not 2 <= len(parts) <= 4:
        raise CannotDraw("formula")
    operator, args = parts[0], [value(part) for part in parts[1:]]
    x, y, z = (args + [0, 0])[:3]
    radians = lambda angle: math.radians(angle / DEGREE)
    if operator == "val":
        return x
    if operator == "*/":
        return x * y / z if z else 0
    if operator == "+-":
        return x + y - z
    if operator == "+/":
        return (x + y) / z if z else 0
    if operator == "?:":
        return y if x > 0 else z
    if operator == "abs":
        return abs(x)
    if operator == "sqrt":
        return math.sqrt(max(0, x))
    if operator == "max":
        return max(x, y)
    if operator == "min":
        return min(x, y)
    if operator == "mod":
        return math.hypot(x, y, z)
    if operator == "pin":
        return clamp(y, x, z)
    if operator == "sin":
        return x * math.sin(radians(y))
    if operator == "cos":
        return x * math.cos(radians(y))
    if operator == "tan":
        return x * math.tan(radians(y))
    if operator == "at2":
        return math.degrees(math.atan2(y, x)) * DEGREE
    if operator == "cat2":
        return x * math.cos(math.atan2(z, y))
    if operator == "sat2":
        return x * math.sin(math.atan2(z, y))
    raise CannotDraw("formula")


def freeform(node, w, h, emu):
    """The paths and text rectangle of `custGeom`. `emu` is the number of CSS pixels per EMU.

    Returns the number of path commands as well, which the caller charges to the document.
    """
    if w < 0 or h < 0 or not emu:
        raise CannotDraw("size")
    width, height = w / emu, h / emu
    short = min(width, height)
    guides = {"w": width, "h": height, "l": 0, "t": 0, "r": width, "b": height, "hc": width / 2, "vc": height / 2,
              "ss": short, "ls": max(width, height)}
    for count in (2, 3, 4, 5, 6, 8, 10, 12, 16, 32):
        guides.update({f"wd{count}": width / count, f"hd{count}": height / count, f"ssd{count}": short / count})
    for name, degrees in (("cd2", 180), ("cd4", 90), ("cd8", 45), ("3cd4", 270), ("3cd8", 135), ("5cd8", 225), ("7cd8", 315)):
        guides[name] = degrees * DEGREE

    def value(name):
        return guides[name] if name in guides else real(name)

    try:
        listed = node.findall("./{*}avLst/{*}gd") + node.findall("./{*}gdLst/{*}gd")
        if len(listed) > MAX_GUIDES:
            raise CannotDraw("guides")
        for guide in listed:
            guides[guide.get("name", "")] = formula(guide.get("fmla", ""), value)
        paths, used = [], 0
        for item in node.findall("./{*}pathLst/{*}path"):
            used += len(item) + 1
            if used > MAX_COMMANDS:
                raise CannotDraw("commands")
            paths.append(_freeform_path(item, w, h, emu, value))
        rect = node.find("./{*}rect")
        area = [value(rect.get(key)) * emu for key in "ltrb"] if rect is not None else (0, 0, w, h)
    except (ArithmeticError, ValueError) as exc:  # a guide overflowed or left a function's domain
        raise CannotDraw("formula") from exc
    if not all(map(math.isfinite, area)):
        raise CannotDraw("rectangle")
    return paths, area, used


def _freeform_path(item, w, h, emu, value):
    wide, high = real(item.get("w", 0)), real(item.get("h", 0))
    sx, sy = w / wide if wide else emu, h / high if high else emu
    path = Path(item.get("fill", "norm"), item.get("stroke", "1") not in ("0", "false"))
    wanted = {"moveTo": ("M", 1), "lnTo": ("L", 1), "quadBezTo": ("Q", 2), "cubicBezTo": ("C", 3)}
    for command in item:
        kind = tag(command)
        if kind == "close":
            if path.points:
                path.close()
        elif kind == "arcTo":
            if not path.points:
                raise CannotDraw("path without a start")
            rx, ry = value(command.get("wR")) * sx, value(command.get("hR")) * sy
            start = value(command.get("stAng")) / DEGREE
            sweep = clamp(value(command.get("swAng")) / DEGREE, -360, 360)
            if rx > 0 and ry > 0 and sweep:
                first, last = along(start, rx, ry), along(start + sweep, rx, ry)
                x, y = path.points[-1][-1]
                centre = x - rx * math.cos(math.radians(first)), y - ry * math.sin(math.radians(first))
                path.arc(*centre, rx, ry, first, clamp(last, first - 360, first + 360))
        elif kind in wanted:
            letter, count = wanted[kind]
            points = [(value(p.get("x")) * sx, value(p.get("y")) * sy) for p in command]
            if len(points) != count:
                raise CannotDraw("points")
            path.add(letter, *points)
    return path
