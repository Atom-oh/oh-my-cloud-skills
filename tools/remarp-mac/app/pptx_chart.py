"""Draw a PPTX chart as SVG from the values saved in the file.

Bar, line, area, pie and doughnut charts only. Anything else raises CannotDraw, and the caller keeps
the chart's place and reports it: a chart drawn on the wrong scale would be worse than none.
"""
import datetime
import math
import re
from decimal import ROUND_HALF_UP, Decimal
from html import escape

from pptx_shapes import CannotDraw, tag

DRAWN = {"areaChart": 0, "barChart": 1, "lineChart": 2, "pieChart": 3, "doughnutChart": 3}  # back to front
MAX_POINTS = 20000  # in one chart, cached blanks included
MAX_SERIES = 256
LEFT_OUT = {"trendline", "errBars", "dTable", "upDownBars", "hiLowLines", "dropLines"}
TEXT = "#404040"


def find(node, path):
    return node.find("/".join("{*}" + part for part in path.split("/"))) if node is not None else None


def val(node, path, default=None):
    """The `val` attribute of a child; a present element without one means true."""
    found = find(node, path)
    return default if found is None else found.get("val", "1")


def on(node, path):
    return val(node, path, "0") in ("1", "true")


def real(text, default=None):
    try:
        value = float(text)
    except (TypeError, ValueError):
        return default
    return value if abs(value) < 1e300 else default  # nan compares false as well


def whole(text, default=0):
    value = real(text)
    return default if value is None or abs(value) > 1e9 else int(value)


def date_text(value, code):
    try:
        day = datetime.date(1899, 12, 30) + datetime.timedelta(days=int(value))
    except OverflowError:
        return f"{value:g}"
    names = {"yyyy": f"{day.year}", "yy": f"{day.year % 100:02d}", "mmmm": day.strftime("%B"), "mmm": day.strftime("%b"),
             "mm": f"{day.month:02d}", "m": f"{day.month}", "dddd": day.strftime("%A"), "ddd": day.strftime("%a"),
             "dd": f"{day.day:02d}", "d": f"{day.day}"}
    return re.sub(r'"([^"]*)"|\\(.)|\[[^\]]*\]|@|[A-Za-z]+',
                  lambda m: m[1] or m[2] or names.get(m[0].lower(), ""), code)


def number_text(value, code):
    """A value in the common subset of spreadsheet number formats."""
    code = (code or "General")[:200].split(";")[0]
    bare = re.sub(r'"[^"]*"|\\.|\[[^\]]*\]', "", code)
    if bare.strip().lower() in ("general", "@", ""):
        return f"{value:.10g}"
    if re.search(r"[ymd]", bare, re.I):
        return date_text(value, code)
    # Quoted text, escapes, currency tags and padding become literals around the digits.
    pieces = re.findall(r'"[^"]*"|\\.|\[[^\]]*\]|[_*].|[#0?][#0?,.]*|.', code)
    digits = next((i for i, piece in enumerate(pieces) if piece[0] in "#0?"), None)
    if digits is None:
        return f"{value:g}"

    def literal(piece):
        if piece[0] == "[":
            currency = re.match(r"\[\$([^\]\-]*)", piece)
            return currency[1] if currency else ""
        return piece[1:-1] if piece[0] == '"' else piece[1:] if piece[0] == "\\" else "" if piece[0] in "_*#0?" else piece

    core = pieces[digits].rstrip(",")
    value /= 1000 ** (len(pieces[digits]) - len(core))
    if "%" in bare:
        value *= 100
    decimals = min(15, len(core.partition(".")[2]))
    value = float(f"{value:.15g}")  # the digits a spreadsheet keeps
    if abs(value) < 1e12:  # halves round up there, not to the even digit
        value = Decimal(repr(value)).quantize(Decimal(1).scaleb(-decimals), ROUND_HALF_UP)
    text = f"{abs(value):,.{decimals}f}" if "," in core else f"{abs(value):.{decimals}f}"
    return ("-" if value < 0 else "") + "".join(map(literal, pieces[:digits])) + text + "".join(
        map(literal, pieces[digits + 1:]))


class Series:
    def __init__(self, node, order, chart):
        self.node = node
        values, self.format = chart.cache(find(node, "val"))
        self.values = [real(v) for v in values]
        names, code = chart.cache(find(node, "cat"))
        numeric = [real(name) for name in names]
        if code != "General" and all(v is not None or not name for v, name in zip(numeric, names)):
            names = [number_text(v, code) if v is not None else "" for v in numeric]
        self.names = [name or "" for name in names]
        title = chart.cache(find(node, "tx"))[0]
        self.title = (title[0] if title else None) or f"Series{order + 1}"
        props, line = find(node, "spPr"), find(node, "spPr/ln")
        self.fill = chart.paint.fill(props) or chart.accent(order)
        self.line = chart.paint.fill(line) if line is not None else ""
        self.width = min(whole(line.get("w"), 28575) if line is not None else 28575, 10**7) * chart.paint.scale
        self.points = {whole(val(point, "idx")): chart.paint.fill(find(point, "spPr")) for point in node.findall("./{*}dPt")}
        self.smooth = on(node, "smooth")
        self.marker = val(node, "marker/symbol", "none") != "none"

    def value(self, index):
        return self.values[index] if index < len(self.values) else None

    def name(self, index):
        return self.names[index] if index < len(self.names) else ""


class Scale:
    """A value axis: `at` maps a value to 0..1 along it."""

    def __init__(self, axis, groups, chart, dense):
        self.axis = axis
        low = high = 0
        percent = stacked = False
        plain = []
        for _, node, series in groups:
            grouping = val(node, "grouping", "standard")
            count = max((len(s.values) for s in series), default=0)
            if grouping == "percentStacked":
                percent, high = True, 1
                if any((v or 0) < 0 for s in series for v in s.values):
                    low = -1
            elif grouping == "stacked":
                stacked = True
                for i in range(count):
                    column = [s.value(i) or 0 for s in series]
                    high = max(high, sum(v for v in column if v > 0))
                    low = min(low, sum(v for v in column if v < 0))
            else:
                plain += [v for s in series for v in s.values if v is not None]
        high, low = max([high] + plain), min([low] + plain)
        if plain and not stacked and all(kind == "lineChart" for kind, _, _ in groups) and min(plain) > high * 5 / 6:
            low = min(plain) - (high - min(plain)) / 2  # an all-line axis does not have to start at zero
        top, bottom = real(val(axis, "scaling/max")), real(val(axis, "scaling/min"))
        self.reverse = val(axis, "scaling/orientation") == "maxMin"
        base = real(val(axis, "scaling/logBase"))
        self.log = base is not None and base > 1
        if self.log:
            self.low = bottom if bottom and bottom > 0 else 1.0
            self.high = top or base ** math.ceil(math.log(max(high, base), base))
            self.ticks = [self.low * base ** i for i in range(20) if self.low * base ** i <= self.high * 1.001]
        else:
            nice_low, nice_high, step = (low, high, 0.2 if dense else 0.1) if percent else self.nice(low, high)
            self.low = nice_low if bottom is None else bottom
            self.high = nice_high if top is None else top
            step = real(val(axis, "majorUnit"), step)
            if self.high > self.low and step > 0:
                count = min(60, int((self.high - self.low) / step + 1.001))
                self.ticks = [self.low + i * step for i in range(count)]
        if not (self.high > self.low and (self.log or step > 0)):
            raise CannotDraw("axis")
        code = find(axis, "numFmt")
        self.format = "0%" if percent else code.get("formatCode") if code is not None else None
        if not percent and (code is None or code.get("sourceLinked") in ("1", "true")):
            source = next((s.format for _, _, series in groups for s in series), None)
            self.format = source if source not in (None, "General") else self.format
        self.labels = [number_text(tick, self.format) for tick in self.ticks]
        self.hidden = on(axis, "delete") or val(axis, "tickLblPos") == "none"

    @staticmethod
    def nice(low, high):
        if high <= low:
            high = low + 1
        step = 10 ** math.floor(math.log10((high - low) / 5))
        step = next(k * step for k in (1, 2, 5, 10, 20) if (high - low) / (k * step) <= 8)
        return math.floor(low / step) * step, math.ceil(high / step + (0.05 if high > 0 else 0)) * step, step

    def at(self, value):
        if self.log:
            ratio = math.log(max(value, self.low) / self.low) / math.log(self.high / self.low)
        else:
            ratio = (value - self.low) / (self.high - self.low)
        ratio = max(0, min(1, ratio))
        return 1 - ratio if self.reverse else ratio

    @property
    def zero(self):
        return self.at(self.low if self.log else min(max(self.low, 0), self.high))


class Chart:
    def __init__(self, root, paint, w, h):
        """`paint` resolves colours: fill(props), color(node, fallback), svg(css, out), accent(i), scale."""
        self.root, self.paint, self.w, self.h = root, paint, w, h
        self.out = []
        self.points = 0
        self.left_out = any(tag(node) in LEFT_OUT for node in root.iter())
        self.chart = find(root, "chart")
        self.area = find(self.chart, "plotArea")
        if self.area is None:
            raise CannotDraw("chart")
        self.groups = []
        order = 0
        for node in self.area:
            kind = tag(node)
            if not kind.endswith("Chart"):
                continue
            if kind not in DRAWN:
                raise CannotDraw("chart type")
            series = []
            for item in node.findall("./{*}ser"):
                if order >= MAX_SERIES:
                    raise CannotDraw("series")
                series.append(Series(item, whole(val(item, "idx"), order) % 1000, self))
                order += 1
            if series:
                self.groups.append((kind, node, series))
        self.series = [s for _, _, series in self.groups for s in series]
        self.count = max((len(s.values) for s in self.series), default=0)
        if not self.count:
            raise CannotDraw("no saved values")
        self.pie = self.groups[0][0] in ("pieChart", "doughnutChart")

    def accent(self, index):
        return self.paint.accent(index)

    def cache(self, node):
        """The saved values of a reference as (list with None for blanks, number format)."""
        if node is None:
            return [], "General"
        saved = next((n for n in node.iter() if tag(n) in ("numCache", "strCache", "numLit", "strLit", "multiLvlStrCache")), None)
        if saved is None:
            literal = find(node, "v")
            return ([literal.text] if literal is not None else []), "General"
        written = [whole(point.get("idx"), -1) + 1 for point in saved.iter() if tag(point) == "pt"]
        count = whole(val(saved, "ptCount", max(written, default=0)))
        self.points += max(0, count)
        if self.points > MAX_POINTS or count < 0:
            raise CannotDraw("chart size")
        levels = saved.findall("./{*}lvl")
        result = [None] * count
        for level in reversed(levels) if levels else [saved]:  # the outermost level is written last
            for point in level.findall("./{*}pt"):
                index, text = whole(point.get("idx"), -1), find(point, "v")
                if 0 <= index < count and text is not None:
                    result[index] = f"{result[index]} {text.text or ''}" if levels and result[index] else text.text
        code = find(saved, "formatCode")
        return result, (code.text or "General") if code is not None else "General"

    # Text

    def font(self, node, size=1000):
        """(size in pixels, colour, bold) of a text properties element, then the chart's own."""
        levels = [find(node, "p/r/rPr"), find(node, "p/pPr/defRPr"), find(self.root, "txPr/p/pPr/defRPr")]
        size = next((whole(n.get("sz"), size) for n in levels if n is not None and n.get("sz")), size)
        color = next((self.paint.color(find(n, "solidFill"), TEXT) for n in levels
                      if find(n, "solidFill") is not None), TEXT)
        bold = next((n.get("b") for n in levels if n is not None and n.get("b")), "0") in ("1", "true")
        return max(100, min(40000, size)) * 127 * self.paint.scale, color, bold

    @staticmethod
    def measure(text, size):
        return sum(0.95 if ord(c) > 0x1100 else 0.55 for c in text) * size

    def text(self, x, y, text, font, anchor="start", turn=0):
        size, color, bold = font
        turn = f' transform="rotate({turn} {x:.1f} {y:.1f})"' if turn else ""
        self.out.append(f'<text x="{x:.1f}" y="{y:.1f}" text-anchor="{anchor}" font-size="{size:.1f}" '
                        f'fill="{self.ink(color)}"{BOLD if bold else ""}{turn}>{escape(text[:500])}</text>')

    # Drawing

    def ink(self, css):
        return self.paint.svg(css, self.out)

    def rect(self, x, y, w, h, fill, stroke=None):
        line = f' stroke="{self.ink(stroke)}"' if stroke else ""
        ink = self.ink(fill)
        self.out.append(f'<rect x="{x:.1f}" y="{y:.1f}" width="{max(0, w):.1f}" height="{max(0, h):.1f}" fill="{ink}"{line}/>')

    def stroke(self, d, color, width, extra=""):
        ink = self.ink(color)
        self.out.append(f'<path d="{d}" fill="none" stroke="{ink}" stroke-width="{width:.1f}"{extra}/>')

    def layout(self, node, *keys):
        """Fractions of a manual layout, or None when one is missing."""
        manual = find(node, "layout/manualLayout")
        values = [real(val(manual, key)) for key in keys]
        return None if None in values else [max(-1, min(2, v)) for v in values]

    def draw(self):
        props = find(self.root, "spPr")
        fill, line = self.paint.fill(props), self.paint.fill(find(props, "ln")) if find(props, "ln") is not None else ""
        if fill not in ("", "transparent") or line not in ("", "transparent"):
            self.rect(0, 0, self.w, self.h, fill or "transparent", line)
        top = self.title()
        self.edges = [0, top, 0, 0]  # room taken on the left, top, right and bottom
        self.legend()
        if self.pie:
            self.pies()
        else:
            self.plot()
        return "".join(self.out)

    def title(self):
        node = find(self.chart, "title")
        if node is None:
            return 0
        text = "".join(t.text or "" for t in node.iter() if tag(t) == "t")
        if not text:
            text = self.series[0].title if len(self.series) == 1 else ""
        rich = find(node, "tx/rich")
        font = self.font(rich if rich is not None else find(node, "txPr"), 1800)
        place = self.layout(node, "x", "y")
        if place:
            self.text(place[0] * self.w, place[1] * self.h + font[0], text, font)
        else:
            self.text(self.w / 2, font[0] * 1.3, text, font, "middle")
        return 0 if on(node, "overlay") else font[0] * 1.8

    def legend(self):
        node = find(self.chart, "legend")
        if node is None:
            return
        if self.pie:
            first = self.series[0]
            items = [(name, first.points.get(i) or self.accent(i), "pie") for i, name in enumerate(first.names)]
        else:
            items = [(s.title, (s.line or self.accent(whole(val(s.node, "idx")))) if kind == "lineChart" else s.fill, kind)
                     for kind, _, series in self.groups for s in series]
        removed = {whole(val(entry, "idx"), -1) for entry in node.findall("./{*}legendEntry") if on(entry, "delete")}
        items = [item for i, item in enumerate(items) if i not in removed][:200]
        if not items:
            return
        font = self.font(find(node, "txPr"))
        size, side = font[0], val(node, "legendPos", "r")
        width = lambda item: self.measure(item[0], size) + size * 2.2

        def entry(x, y, item):
            if item[2] == "lineChart":
                self.stroke(f"M{x:.1f} {y - size * .35:.1f}h{size * 1.1:.1f}", item[1], max(2, size * .15))
            else:
                self.rect(x + size * .3, y - size * .65, size * .6, size * .6, item[1])
            self.text(x + size * 1.3, y, item[0], font)

        place = self.layout(node, "x", "y")
        overlay = on(node, "overlay")
        if side in ("r", "l", "tr"):
            box = self.layout(node, "h")
            widest = max(map(width, items))
            left = place[0] * self.w if place else (self.w - widest if side != "l" else size * .5)
            height = box[0] * self.h if box else len(items) * size * 1.5
            start = place[1] * self.h if place else (self.h - height) / 2
            for i, item in enumerate(items):
                entry(left, start + height / len(items) * (i + .5) + size * .35, item)
            if not overlay:
                self.edges[0 if side == "l" else 2] = left + widest if side == "l" else max(0, self.w - left + size * .6)
            return
        box = self.layout(node, "w")
        room = self.w * (box[0] if box else .96)
        rows = [[]]
        for item in items:
            if rows[-1] and sum(map(width, rows[-1])) + width(item) > room:
                rows.append([])
            rows[-1].append(item)
        height = len(rows) * size * 1.5
        y = place[1] * self.h if place else self.edges[1] if side == "t" else self.h - height - size * .2
        for row in rows:
            x, y = (self.w - sum(map(width, row))) / 2, y + size * 1.2
            for item in row:
                entry(x, y, item)
                x += width(item)
            y += size * .3
        if not overlay:
            self.edges[1 if side == "t" else 3] += height + size * .4

    def label(self, series, group, index, value, share=None):
        """The text of one data label, or an empty string when the point has none."""
        shared = find(series.node, "dLbls")
        if shared is None:
            shared = find(group, "dLbls")
        if shared is None:
            return "", None
        own = next((n for n in shared.findall("./{*}dLbl") if whole(val(n, "idx"), -1) == index), None)
        if own is not None and on(own, "delete") or own is None and on(shared, "delete"):
            return "", None
        source = own if own is not None else shared
        font = self.font(find(source, "txPr") if find(source, "txPr") is not None else find(shared, "txPr"))
        written = "".join(t.text or "" for t in source.iter() if tag(t) == "t") if own is not None else ""
        if written:
            return written, font
        code = find(source, "numFmt") if find(source, "numFmt") is not None else find(shared, "numFmt")
        code = code.get("formatCode") if code is not None and code.get("sourceLinked") not in ("1", "true") else None
        parts = [series.title] if on(source, "showSerName") else []
        parts += [series.name(index)] if on(source, "showCatName") else []
        parts += [number_text(value, code or series.format)] if on(source, "showVal") else []
        if share is not None and on(source, "showPercent"):
            parts.append(number_text(share, code if code and "%" in code else "0%"))
        return ", ".join(filter(None, parts)), font

    def frame(self):
        box = self.layout(self.area, "x", "y", "w", "h")
        return [v * size for v, size in zip(box, (self.w, self.h) * 2)] if box else None

    def pies(self):
        left, top, right, bottom = self.edges
        x, y, w, h = self.frame() or (left + self.w * .05, top + self.h * .03, self.w * .9 - left - right,
                                      self.h * .94 - top - bottom)
        kind, node, rings = self.groups[0]
        if len(self.groups) > 1 or len(rings) > 1 and kind == "pieChart" or min(w, h) <= 0:
            raise CannotDraw("combined pie")
        cx, cy, outer = x + w / 2, y + h / 2, min(w, h) / 2
        hole = max(.1, min(.9, whole(val(node, "holeSize"), 50) / 100)) if kind == "doughnutChart" else 0
        labels = []
        for ring, series in enumerate(rings):
            step = outer * (1 - hole) / len(rings)
            near = outer * hole + step * ring
            far = near + step
            values = [max(0, v or 0) for v in series.values]
            total = sum(values)
            if not total or total == math.inf:
                raise CannotDraw("pie total")
            angle = math.radians(whole(val(node, "firstSliceAng")) - 90)
            for i, value in enumerate(values):
                end = angle + value / total * math.tau
                if value:
                    line = series.line if series.line else "#fff"
                    self.slice(cx, cy, near, far, angle, end, series.points.get(i) or self.accent(i), line)
                    text, font = self.label(series, node, i, value, value / total)
                    if text:
                        reach = (near + far) / 2 if hole else far * .7
                        middle = (angle + end) / 2
                        labels.append((cx + reach * math.cos(middle), cy + reach * math.sin(middle) + font[0] * .35, text, font))
                angle = end
        for x, y, text, font in labels:
            self.text(x, y, text, font, "middle")

    def slice(self, cx, cy, near, far, start, end, fill, line):
        end = min(end, start + math.tau - 1e-4)  # a full turn has no arc of its own
        at = lambda r, a: f"{cx + r * math.cos(a):.2f} {cy + r * math.sin(a):.2f}"
        large = int(end - start > math.pi)
        back = f"L{at(near, end)}A{near:.2f} {near:.2f} 0 {large} 0 {at(near, start)}" if near else f"L{cx:.2f} {cy:.2f}"
        ink = self.ink(fill), self.ink(line)
        self.out.append(f'<path d="M{at(far, start)}A{far:.2f} {far:.2f} 0 {large} 1 {at(far, end)}{back}Z" '
                        f'fill="{ink[0]}" stroke="{ink[1]}" stroke-width="2"/>')

    def plot(self):
        if any(kind in ("pieChart", "doughnutChart") for kind, _, _ in self.groups):
            raise CannotDraw("combined pie")
        axes = {val(node, "axId"): node for node in self.area if tag(node) in ("catAx", "dateAx", "valAx", "serAx")}
        shared, category = {}, None
        for group in self.groups:
            own = [axes[key] for key in (n.get("val") for n in group[1].findall("./{*}axId")) if key in axes]
            value_axis = next((n for n in own if tag(n) == "valAx"), None)
            shared.setdefault(val(value_axis, "axId"), (value_axis, []))[1].append(group)
            category = category if category is not None else next((n for n in own if tag(n) != "valAx"), None)
        if len(shared) > 2:
            raise CannotDraw("axes")
        scales = [(Scale(axis, groups, self, self.h < 200), groups) for axis, groups in shared.values()]
        across = {val(node, "barDir", "col") == "bar" for kind, node, _ in self.groups if kind == "barChart"}
        across = across.pop() if len(across) == 1 else bool(across)
        if across and (len(scales) > 1 or any(kind != "barChart" for kind, _, _ in self.groups)):
            raise CannotDraw("combined bars")
        self.across = across
        self.category = category
        self.flip = val(category, "scaling/orientation") == "maxMin"
        names = max((s.names for s in self.series), key=len)
        names = [names[i] if i < len(names) else "" if names else str(i + 1) for i in range(self.count)]
        self.place(scales, names)
        self.grid(scales, names)
        labels = []
        for scale, groups in scales:
            for kind, node, series in sorted(groups, key=lambda group: DRAWN[group[0]]):
                (self.bars if kind == "barChart" else self.lines)(kind, node, series, scale, labels)
        for x, y, text, font, anchor in labels:
            self.text(x, y, text, font, anchor)

    def place(self, scales, names):
        """Find the plot rectangle: what the title, legend and axis labels leave, or the saved one."""
        first, second = scales[0][0], scales[1][0] if len(scales) > 1 else None
        self.name_font = self.font(find(self.category, "txPr"))
        self.names_hidden = on(self.category, "delete") or val(self.category, "tickLblPos") == "none"
        wide = lambda scale: 0 if scale is None or scale.hidden else max(
            self.measure(text, self.font(find(scale.axis, "txPr"))[0]) for text in scale.labels) + self.name_font[0] * .8
        size = self.font(find(first.axis, "txPr"))[0]
        names_high = 0 if self.names_hidden else self.name_font[0] * 1.7
        if self.across:
            names_wide = 0 if self.names_hidden else max(self.measure(n, self.name_font[0]) for n in names) + self.name_font[0] * .6
            room = min(names_wide, self.w * .5), 0, 0 if first.hidden else size * 1.7
        else:
            room = wide(first), wide(second), names_high
        titled = [self.heading(axis)[1] is not None for axis in (self.category, first.axis, second.axis if second else None)]
        extra = 0 if not any(titled) else self.name_font[0] * 1.6
        beside, below = (titled[0], titled[1]) if self.across else (titled[1], titled[0])
        room = room[0] + extra * beside, room[1] + extra * titled[2], room[2] + extra * below
        left, top, right, bottom = self.edges
        saved = self.frame()
        if saved:
            x, y, w, h = saved
            if val(find(self.area, "layout/manualLayout"), "layoutTarget") != "inner":
                x, w, h = x + room[0], w - room[0] - room[1], h - room[2]
        else:
            x, y = left + room[0] + self.w * .015, top + self.h * .03 + size * .4
            w, h = self.w * .98 - x - right - room[1], self.h * .98 - y - bottom - room[2]
        if w <= 0 or h <= 0:
            raise CannotDraw("no room")
        self.box = x, y, w, h
        self.name_titles(scales, (x, y, w, h), room)
        self.band = (h if self.across else w) / self.count
        self.edge_to_edge = (val(first.axis, "crossBetween") == "midCat" and self.count > 1 and
                             not any(kind == "barChart" for kind, _, _ in self.groups))

    def heading(self, axis):
        """(font, text) of an axis title; the text is None without one."""
        node = find(axis, "title")
        text = "".join(t.text or "" for t in node.iter() if tag(t) == "t") if node is not None else ""
        return self.font(find(node, "tx/rich")), text or None

    def name_titles(self, scales, box, room):
        x, y, w, h = box
        beside, below = (self.category, scales[0][0].axis) if self.across else (scales[0][0].axis, self.category)
        places = [(beside, x - room[0] + self.name_font[0], y + h / 2, -90), (below, x + w / 2, y + h + room[2], 0)]
        if len(scales) > 1:
            places.append((scales[1][0].axis, x + w + room[1], y + h / 2, -90))
        for axis, left, top, turn in places:
            font, text = self.heading(axis)
            if text:
                self.text(left, top, text, font, "middle", turn)

    def middle(self, index):
        """The centre of a category along its axis, in pixels from the axis start."""
        x, y, w, h = self.box
        if self.edge_to_edge:
            offset = index * w / (self.count - 1)
        else:
            offset = self.band * (index + .5)
        if self.across:  # the first category sits at the bottom unless the axis is reversed
            return offset if self.flip else h - offset
        return w - offset if self.flip else offset

    def grid(self, scales, names):
        x, y, w, h = self.box
        for i, (scale, _) in enumerate(scales):
            font = self.font(find(scale.axis, "txPr"))
            lines = find(scale.axis, "majorGridlines")
            color = self.paint.fill(find(lines, "spPr/ln")) or "#d9d9d9"
            for tick, text in zip(scale.ticks, scale.labels):
                at = scale.at(tick)
                if lines is not None and color != "transparent":
                    d = f"M{x + w * at:.1f} {y:.1f}v{h:.1f}" if self.across else f"M{x:.1f} {y + h * (1 - at):.1f}h{w:.1f}"
                    self.stroke(d, color, 1.5)
                if scale.hidden:
                    continue
                if self.across:
                    self.text(x + w * at, y + h + font[0] * 1.3, text, font, "middle")
                elif i:
                    self.text(x + w + font[0] * .5, y + h * (1 - at) + font[0] * .35, text, font)
                else:
                    self.text(x - font[0] * .5, y + h * (1 - at) + font[0] * .35, text, font, "end")
        if on(self.category, "delete"):
            return
        font, zero = self.name_font, scales[0][0].zero
        if not self.names_hidden:
            room = self.band / (font[0] * 1.2 if self.across else max(map(lambda n: self.measure(n, font[0]), names)) or 1)
            every = max(1, math.ceil(1 / room)) if room else 1
            for i in range(0, self.count, every):
                if self.across:
                    self.text(x - font[0] * .4, y + self.middle(i) + font[0] * .35, names[i], font, "end")
                else:
                    self.text(x + self.middle(i), y + h + font[0] * 1.4, names[i], font, "middle")
        color = self.paint.fill(find(self.category, "spPr/ln"))
        if color not in ("", "transparent"):
            d = f"M{x + w * zero:.1f} {y:.1f}v{h:.1f}" if self.across else f"M{x:.1f} {y + h * (1 - zero):.1f}h{w:.1f}"
            self.stroke(d, color, 1.5)

    def spans(self, node, series, scale):
        """For each series, (index, value, start, end) along the value axis, stacked as saved."""
        grouping = val(node, "grouping", "standard")
        stacked = grouping in ("stacked", "percentStacked")
        up, down = [0] * self.count, [0] * self.count
        totals = [sum(abs(s.value(i) or 0) for s in series) or 1 for i in range(self.count)]
        for s in series:
            row = []
            for i in range(self.count):
                value = s.value(i)
                if value is None or scale.log and value <= 0:
                    row.append(None)
                    continue
                amount = value / totals[i] if grouping == "percentStacked" else value
                pile = up if amount >= 0 else down
                start = pile[i] if stacked else 0
                if stacked:
                    pile[i] += amount
                row.append((value, scale.at(start) if stacked and start else scale.zero, scale.at(start + amount)))
            yield s, row

    def bars(self, kind, node, series, scale, labels):
        x, y, w, h = self.box
        stacked = val(node, "grouping") in ("stacked", "percentStacked")
        gap = max(0, min(500, whole(val(node, "gapWidth"), 150))) / 100
        overlap = max(-100, min(100, whole(val(node, "overlap"), 100 if stacked else 0))) / 100
        slots = 1 if stacked else len(series) - (len(series) - 1) * overlap
        size = self.band / (gap + slots)
        for j, (s, row) in enumerate(self.spans(node, series, scale)):
            shift = size * (gap / 2 + (0 if stacked else j * (1 - overlap))) - self.band / 2
            for i, item in enumerate(row):
                if item is None:
                    continue
                value, start, end = item
                low, high = min(start, end), max(start, end)
                fill = s.points.get(i) or s.fill
                centre = self.middle(i)
                if self.across:
                    top = y + (centre + shift if self.flip else centre - shift - size)
                    self.rect(x + w * low, top, w * (high - low), size, fill)
                else:
                    left = x + (centre - shift - size if self.flip else centre + shift)
                    self.rect(left, y + h * (1 - high), size, h * (high - low), fill)
                text, font = self.label(s, node, i, value)
                if not text:
                    continue
                outward = 1 if end >= start else -1
                inside = stacked or val(find(s.node, "dLbls"), "dLblPos") in ("ctr", "inEnd", "inBase")
                along = (start + end) / 2 if inside else end
                if self.across:
                    anchor = "middle" if inside else "start" if outward > 0 else "end"
                    labels.append((x + w * along + (0 if inside else outward * font[0] * .3), top + size / 2 + font[0] * .35,
                                   text, font, anchor))
                else:
                    labels.append((left + size / 2, y + h * (1 - along) + font[0] * (.35 if inside else -.35 if outward > 0 else 1.05),
                                   text, font, "middle"))

    def lines(self, kind, node, series, scale, labels):
        x, y, w, h = self.box
        for s, row in self.spans(node, series, scale):
            runs = [[]]
            for i, item in enumerate(row):
                if item is None:
                    runs.append([])
                    continue
                point = x + self.middle(i), y + h * (1 - item[2]), y + h * (1 - item[1])
                runs[-1].append(point)
                text, font = self.label(s, node, i, item[0])
                if text:
                    labels.append((point[0], point[1] - font[0] * .6, text, font, "middle"))
            color = s.line or (s.fill if kind == "areaChart" else self.accent(whole(val(s.node, "idx"))))
            for run in filter(None, runs):
                d = self.curve(run, s.smooth)
                if kind == "areaChart":
                    ink = self.ink(s.fill)
                    back = "".join(f"L{px:.1f} {base:.1f}" for px, _, base in reversed(run))
                    self.out.append(f'<path d="{d}{back}Z" fill="{ink}"/>')
                    if s.line in ("", "transparent"):
                        continue
                if color == "transparent":
                    continue
                self.stroke(d, color, s.width, ' stroke-linejoin="round" stroke-linecap="round"')
                if kind == "lineChart" and (s.marker or len(run) == 1):
                    ink = self.ink(color)
                    self.out.extend(f'<circle cx="{px:.1f}" cy="{py:.1f}" r="{s.width * 1.2 + 1:.1f}" fill="{ink}"/>'
                                    for px, py, _ in run)

    @staticmethod
    def curve(run, smooth):
        d = f"M{run[0][0]:.1f} {run[0][1]:.1f}"
        for i in range(1, len(run)):
            before, a, b, after = run[max(0, i - 2)], run[i - 1], run[i], run[min(len(run) - 1, i + 1)]
            if smooth:
                d += (f"C{a[0] + (b[0] - before[0]) / 6:.1f} {a[1] + (b[1] - before[1]) / 6:.1f} "
                      f"{b[0] - (after[0] - a[0]) / 6:.1f} {b[1] - (after[1] - a[1]) / 6:.1f} {b[0]:.1f} {b[1]:.1f}")
            else:
                d += f"L{b[0]:.1f} {b[1]:.1f}"
        return d


BOLD = ' font-weight="bold"'
