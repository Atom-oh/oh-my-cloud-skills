"""EMF and WMF pictures: synthetic recordings drawn as SVG and PNG layers, and everything else kept as a placeholder."""
import base64
import re
import struct
import sys
import unittest
import zipfile
import zlib
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).parent))
import test_document_fidelity as fidelity
from test_document_fidelity import pic, tool

import document_html
import metafile
import svg_clean
from pptx_shapes import CannotDraw

EMPTY = "EMF/WMF 그림은 변환하지 못해 자리만 표시했습니다"
PATCOPY, SRCCOPY = 0xF00021, 0xCC0020


def record(kind, form="", *values, tail=b""):
    body = struct.pack("<" + form, *values) + tail
    body += b"\0" * (-len(body) % 4)
    return struct.pack("<II", kind, 8 + len(body)) + body


def emf(*records, width=100, height=50):
    """One pixel of the reference device is 0.1 mm, so the frame counts tenths of its units."""
    header = struct.pack("<8i4sIIIHHIII4i", 0, 0, width - 1, height - 1, 0, 0, width * 10, height * 10, b" EMF", 0x10000,
                         0, 0, 0, 0, 0, 0, 0, 1000, 1000, 100, 100)
    return record(1, tail=header) + b"".join(records) + record(14, "III", 0, 16, 20)


def brush(handle, color):
    return record(39, "4I", handle, 0, color, 0) + record(37, "I", handle)


def pen(handle, width, color):
    return record(38, "2I2iI", handle, 0, width, 0, color) + record(37, "I", handle)


def area(x, y, w, h, rop=PATCOPY):
    return record(76, "8iI2i6f6I", x, y, x + w, y + h, x, y, w, h, rop, 0, 0, 1, 0, 0, 1, 0, 0, *[0] * 6)


def font(handle, height, face, weight=400, italic=0, charset=129):
    return record(82, "I5i8B", handle, height, 0, 0, 0, weight, italic, 0, 0, charset, 0, 0, 0, 0,
                  tail=face.encode("utf-16-le").ljust(64, b"\0")) + record(37, "I", handle)


def words(text, x, y, steps, options=0, cell=16, kind=84):
    data = text.encode("utf-16-le")
    count = len(data) // 2
    data += b"\0" * (len(data) % 4)
    return record(kind, "4iIffiiIII4iI", x, y, x + sum(steps) - 1, y + cell - 1, 2, 0, 0, x, y, count, 76, options,
                  0, 0, -1, -1, 76 + len(data), tail=data + struct.pack(f"<{len(steps)}i", *steps))


def info(width, height, depth, compression=0, colors=0):
    return struct.pack("<IiiHHIIiiII", 40, width, height, 1, depth, compression, 0, 0, 0, colors, 0)


def stretch(header, bits, dest, source, rop=SRCCOPY):
    return record(81, "4i6i4I2I2i", 0, 0, 0, 0, *dest[:2], *source, 80, len(header), 80 + len(header), len(bits), 0, rop,
                  *dest[2:], tail=header + bits)


def plus(*records, flags=0):
    body = b"".join(struct.pack("<HHII", kind, flag, 12 + len(data), len(data)) + data
                    for kind, flag, data in ((0x4001, flags, b"\0" * 16), *records, (0x4002, 0, b"")))
    return record(70, "I", 4 + len(body), tail=b"EMF+" + body)


def plus_image(width, height, pixels, form=0xE200B):
    return 0x4008, 0x501, struct.pack("<IIiiiII", 0xDBC01002, 1, width, height, 4 * width, form, 0) + pixels


def plus_draw(width, height):
    return 0x401A, 1, struct.pack("<iI4f4f", 0, 2, 0, 0, width, height, 0, 0, width, height)


def wmf(*records):
    body = b"".join(struct.pack("<IH", 3 + len(data) // 2, kind) + data for kind, data in (*records, (0, b"")))
    return struct.pack("<HHHIHIH", 1, 9, 0x300, 9 + len(body) // 2, 4, 0, 0) + body


def pixels(data):
    """(width, height, rows of pixels) of a PNG this module wrote."""
    chunks, at = {}, 8
    while at < len(data):
        size, name = struct.unpack_from(">I4s", data, at)
        chunks[name] = data[at + 8:at + 8 + size]
        assert struct.unpack_from(">I", data, at + 8 + size)[0] == zlib.crc32(name + chunks[name])
        at += 12 + size
    width, height, depth, kind = struct.unpack_from(">IIBB", chunks[b"IHDR"])
    channels = {2: 3, 3: 1, 6: 4}[kind]
    raw, rows = zlib.decompress(chunks[b"IDAT"]), []
    for y in range(height):
        method, *line = raw[y * (channels * width + 1):(y + 1) * (channels * width + 1)]
        for i in range(channels, len(line) if method else 0):
            line[i] = (line[i] + line[i - channels]) & 255
        cells = [tuple(line[i:i + channels]) for i in range(0, len(line), channels)]
        rows.append([tuple(chunks[b"PLTE"][3 * i:3 * i + 3]) for i, in cells] if kind == 3 else cells)
    return width, height, rows


class Metafiles(unittest.TestCase):
    # The deck builder of the fidelity tests.
    setUp, deck, draw, picture = (vars(fidelity.Fidelity)[name] for name in ("setUp", "deck", "draw", "picture"))

    def svg(self, *records, **size):
        layer, = metafile.draw(emf(*records, **size))
        self.assertEqual((layer.ext, layer.box), ("svg", (0, 0, 1, 1)))
        clean, partial = svg_clean.clean(layer.data)
        self.assertFalse(partial)
        self.assertEqual(svg_clean.clean(clean), (clean, False))
        return layer.data.decode()

    def refused(self, data, reason=""):
        with self.assertRaisesRegex(CannotDraw, reason):
            metafile.draw(data)

    # Lines, areas and text

    def test_a_recorded_table(self):
        dots = b"".join(b"\xff\xff\xff\0" if (x + y) % 2 else b"\0\0\0\0" for y in range(8) for x in range(8))
        pattern = record(94, "6I", 4, 0, 32, 40, 72, 256, tail=info(8, -8, 32) + dots) + record(37, "I", 4)
        svg = self.svg(brush(1, 0x50B000), area(0, 0, 100, 20), pen(2, 1, 0x0000FF), record(27, "2i", 0, 20),
                       record(54, "2i", 100, 20), record(27, "2i", 0, 40), record(54, "2i", 100, 40), pattern, area(0, 30, 100, 1),
                       record(18, "I", 1), record(24, "I", 0x112233), font(3, -12, "맑은 고딕", 700, 1), record(33),
                       record(30, "4i", 10, 0, 60, 20), words("표 <1>", 10, 2, [12, 4, 6, 7, 6]), record(34, "i", -1))
        self.assertIn('viewBox="0 0 100 50"', svg)
        self.assertIn('<path d="M0 0L100 0L100 20L0 20Z" fill="#00b050" fill-rule="evenodd"/>', svg)
        # Lines alike share one element, and a dotted border is dashes one pixel wide.
        self.assertIn('d="M0 20L100 20M0 40L100 40" fill="none" stroke="#ff0000" stroke-width="1"', svg)
        self.assertIn('d="M0 30.5H100" fill="none" stroke="#000000" stroke-width="1" stroke-dasharray="1 1 1 1 1 1 1 1"', svg)
        # The clip, the advance widths, and the baseline worked out from the height of the recorded cell.
        self.assertIn('<path d="M10 0L60 0L60 20L10 20Z" clip-rule="evenodd"/>', svg)
        text = re.search(r'<text x="10 22 26 32 39" y="([\d.]+)"([^>]*)>표 &lt;1&gt;</text>', svg)
        self.assertTrue(14.5 < float(text[1]) < 15.5, text[1])
        for part in ('font-family="맑은 고딕,Malgun Gothic,', 'font-size="12"', 'fill="#332211"', 'font-weight="bold"',
                     'font-style="italic"', 'clip-path="url(#c'):
            self.assertIn(part, text[2])

    def test_text_places(self):
        base = record(18, "I", 1), font(1, -10, "2.0 'x'", charset=0)
        for align, x in ((0, "50 60"), (2, "30 40"), (6, "40 50")):
            svg = self.svg(*base, record(22, "I", align | 24), words("ab", 50, 30, [10, 10]))
            self.assertIn(f'<text x="{x}" y="30" font-family="Malgun Gothic,', svg)  # a name CSS cannot take is left out
        # Spaces a browser would drop or join keep their places.
        self.assertIn(">\xa0a \xa0b\xa0<", self.svg(*base, words(" a  b ", 0, 0, [5] * 6)))
        # A letter outside the first plane has two widths and stays whole; control characters go with theirs.
        self.assertIn('x="0 5 15" y="8.6', self.svg(*base, words("😀\x01z", 0, 0, [5, 5, 5, 5], cell=10)))
        turned = self.svg(record(18, "I", 1), record(82, "I5i8B", 1, -10, 0, 900, 900, 400, 0, 0, 0, 0, 0, 0, 0, 0, tail=b"\0" * 64),
                          record(37, "I", 1), words("a", 20, 40, [6]))
        self.assertIn('transform="matrix(0 -1 1 0 20 40)"', turned)
        opaque = self.svg(record(25, "I", 0x00FFFF), *base[1:], words("a", 0, 0, [6], cell=10))
        self.assertIn('fill="#ffff00"', opaque)

    def test_paths_clips_and_transforms(self):
        points = lambda kind, *xy: record(kind, "4iI", 0, 0, 0, 0, len(xy) // 2, tail=struct.pack(f"<{len(xy)}h", *xy))
        ring = [record(59), record(27, "2i", 0, 0), points(89, 400, 0, 400, 400), points(88, 400, 500, 0, 500, 0, 400), record(61), record(60)]
        svg = self.svg(record(17, "I", 8), record(9, "2i", 1000, 500), record(11, "2i", 100, 50), *ring, record(67, "I", 5),
                       *ring, record(67, "I", 1), brush(1, 0x333333), record(19, "I", 2), *ring, record(62, "4i", 0, 0, 0, 0),
                       record(75, "2I", 0, 5), pen(2, 20, 0), *ring, record(64, "4i", 0, 0, 0, 0))
        steps = "M0 0L40 0L40 40C40 50 0 50 0 40Z"
        self.assertEqual(svg.count(f'<clipPath id="c1"><path d="{steps}" clip-rule="evenodd"/></clipPath>'), 1)
        self.assertIn(f'<path d="{steps}" fill="#333333" clip-path="url(#c1)"/>', svg)
        self.assertIn('stroke-width="2"', svg)
        self.assertTrue(svg.endswith('stroke-linejoin="round"/></svg>'), svg[-200:])  # the clip is gone
        # A world transform, then its removal with the saved state.
        svg = self.svg(record(33), record(36, "6fI", .5, 0, 0, .5, 10, 0, 2), record(43, "4i", 0, 0, 20, 20), record(34, "i", -1),
                       record(43, "4i", 0, 0, 20, 20))
        self.assertIn("M10 0L20 0L20 10L10 10Z", svg)
        self.assertIn("M0 0L20 0L20 20L0 20Z", svg)

    def test_a_highlighter_multiplies(self):
        mark = brush(1, 0x00FFFF), record(20, "I", 9), record(37, "I", 0x80000008), record(43, "4i", 0, 0, 50, 20)
        layer, = metafile.draw(emf(*mark))
        self.assertTrue(layer.multiply)
        html, notice = self.picture(emf(*mark), "p.emf")
        self.assertIn(";mix-blend-mode:multiply", html)
        self.assertNotIn(EMPTY, notice)
        self.refused(emf(*mark, record(20, "I", 13), record(43, "4i", 0, 0, 9, 9)), "raster")
        self.refused(emf(brush(1, 0x80FFFF), *mark[1:]), "raster")

    # Bitmaps

    def test_bitmap_forms(self):
        red, green = (255, 0, 0), (0, 255, 0)
        forms = {
            "24 bits, bottom up": (info(2, 2, 24), b"\0\xff\0\0\0\xff\0\0" + b"\0\0\xff\0\xff\0\0\0", [[red, green], [green, red]]),
            "32 bits, unused fourth byte": (info(2, -1, 32), b"\0\0\xff\0" + b"\0\xff\0\0", [[red, green]]),
            "8 bits": (info(2, 1, 8, colors=2) + b"\0\0\xff\0\0\xff\0\0", b"\0\1\0\0", [[red, green]]),
            "1 bit": (info(2, 1, 1) + b"\0\0\xff\0\0\xff\0\0", b"\x40\0\0\0", [[red, green]]),
            "16 bits": (info(2, 1, 16), struct.pack("<2H", 0x7C00, 0x3E0), [[red, green]]),
            "masks": (info(2, 1, 16, 3) + struct.pack("<3I", 0xF800, 0x7E0, 0x1F), struct.pack("<2H", 0xF800, 0x7E0), [[red, green]]),
        }
        for name, (header, bits, rows) in forms.items():
            with self.subTest(name):
                layer, = metafile.draw(emf(stretch(header, bits, (0, 0, 100, 50), (0, 0, 2, len(rows)))))
                self.assertEqual((layer.ext, layer.box), ("png", (0, 0, 1, 1)))
                self.assertEqual(pixels(layer.data), (2, len(rows), rows))
        # Many colours are stored without a palette and come back the same.
        shades = [(x * 7 % 256, y * 5 % 256, (x * y) % 256) for y in range(40) for x in range(40)]
        bits = b"".join(bytes(c[::-1]) + b"\0" for c in shades)
        layer, = metafile.draw(emf(stretch(info(40, -40, 32), bits, (0, 0, 100, 50), (0, 0, 40, 40))))
        self.assertEqual(pixels(layer.data)[2], [shades[i:i + 40] for i in range(0, 1600, 40)])

    def test_bitmap_places(self):
        header, bits = info(2, -1, 32), b"\0\0\xff\0" + b"\0\xff\0\0"
        # Nothing is drawn where the source area leaves the bitmap.
        layer, = metafile.draw(emf(stretch(header, bits, (0, 0, 100, 50), (0, 0, 4, 1))))
        self.assertEqual(layer.box, (0, 0, .5, 1))
        clip = record(30, "4i", 50, 0, 100, 50)
        layer, = metafile.draw(emf(clip, stretch(header, bits, (0, 0, 100, 50), (0, 0, 2, 1))))
        self.assertEqual((layer.box, pixels(layer.data)[2]), ((.5, 0, .5, 1), [[(0, 255, 0)]]))
        # Drawing, bitmap and drawing are three layers in that order, cropped together.
        data = emf(brush(1, 255), area(0, 0, 9, 9), stretch(header, bits, (20, 10, 40, 20), (0, 0, 2, 1)), area(5, 5, 9, 9))
        self.assertEqual([layer.ext for layer in metafile.draw(data)], ["svg", "png", "svg"])
        crop = pic().replace("</a:blip>", '</a:blip><a:srcRect l="50000"/>')
        html, notice = self.draw(crop, links={"img": "../media/p.emf"}, parts={"ppt/media/p.emf": data})
        self.assertEqual(re.findall(r'<img src="images/\w+\.(\w+)" alt="([^"]*)" style="position:absolute;left:(\S+?);top:(\S+?);width:(\S+?);',
                                    html), [("svg", "그림 설명", "-100%", "-0%", "200%"), ("png", "", "-60%", "20%", "80%"),
                                            ("svg", "", "-100%", "-0%", "200%")])
        self.assertNotIn(EMPTY, notice)

    def test_alpha(self):
        half = b"\0\0\x80\x80" + b"\0\0\0\0"
        blend = record(114, "8iI2i6f2I4I2i", 0, 0, 0, 0, 0, 0, 100, 50, 0x01FF0000, 0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 108, 40, 148, 8, 2, 1,
                       tail=info(2, -1, 32) + half)
        layer, = metafile.draw(emf(blend))
        self.assertEqual(pixels(layer.data)[2], [[(255, 0, 0, 128), (0, 0, 0, 0)]])
        copy = plus(plus_image(2, 1, half), (0x4009, 0, b"\xff\xff\xff\0"), plus_draw(2, 1))
        layer, = metafile.draw(emf(copy, width=2, height=1))
        self.assertEqual((layer.box, pixels(layer.data)[2]), ((0, 0, 1, 1), [[(255, 0, 0, 128), (0, 0, 0, 0)]]))

    def test_plain_records_win_over_emf_plus(self):
        line = 0x400D, 0, b"\0" * 16
        plain = area(0, 0, 9, 9)
        self.assertIn("<path", self.svg(plus(line, flags=1), plain))
        self.assertIn("<path", self.svg(plus((0x4004, 0, b"")), plain))  # EMF+ that only sets things up
        self.refused(emf(plus(line), plain), "without plain")
        self.refused(emf(plus(line, flags=1)), "EMF")
        self.refused(emf(plus(plus_image(1, 1, b"\0\0\0\0"))), "picture")

    # WMF

    def test_an_icon_with_a_korean_label(self):
        dib = lambda bits: info(2, 1, 24) + bits
        blit = lambda rop, bits: (0xB41, struct.pack("<I8h", rop, 1, 2, 0, 0, 20, 20, 0, 40) + dib(bits))
        label = "한글 ab".encode("cp949")
        steps = struct.pack("<7h", 12, 0, 12, 0, 4, 6, 6)
        data = wmf((0x103, b"\x08\0"), (0x20B, b"\0" * 4), (0x20C, struct.pack("<2h", 50, 100)),
                   blit(0x8800C6, b"\xff\xff\xff\0\0\0\0\0"), blit(0x660046, b"\0\0\0\0\0\xff\0\0"), (0x626, b"\x0f\0\0\0"),
                   (0x209, struct.pack("<I", 255)), (0x102, b"\1\0"),
                   (0x2FB, struct.pack("<5h8B", -12, 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 0, 0) + "굴림".encode("cp949").ljust(32, b"\0")),
                   (0x12D, b"\0\0"), (0x12E, b"\6\0"), (0xA32, struct.pack("<4h", 30, 50, len(label), 0) + label + b"\0" + steps))
        icon, text = metafile.draw(data)
        self.assertEqual(icon.box, (.4, 0, .2, .4))
        self.assertEqual(pixels(icon.data)[2], [[(0, 0, 0, 0), (255, 0, 0, 255)]])
        self.assertRegex(text.data.decode(), r'<text x="30 42 54 58 64" y="[\d.]+" font-family="굴림,[^>]*fill="#ff0000"[^>]*>한글 ab</text>')
        html, notice = self.picture(data, "p.wmf")
        self.assertEqual(html.count("<img"), 2)
        self.assertNotIn(EMPTY, notice)
        self.refused(data.replace(struct.pack("<I", 0x660046), struct.pack("<I", 0x550009)), "mask")

    # Whole imports

    def test_a_metafile_passes_the_whole_import(self):
        self.deck(pic(), links={"img": "../media/p.emf"}, parts={"ppt/media/p.emf": emf(record(18, "I", 1), words("값", 0, 0, [12]))})
        reply = tool.document({"title": "x", "pptx": str(self.path)})
        (name, data), = reply["assets"].items()
        self.assertTrue(name.endswith(".svg"))
        self.assertIn(">값</text>", base64.b64decode(data).decode())
        self.assertIn(f'src="{name}" alt="그림 설명"', reply["html"])
        self.assertNotIn(EMPTY, reply["notice"])
        # A recording that draws nothing leaves nothing, not a placeholder.
        html, notice = self.picture(emf(), "p.emf")
        self.assertNotIn("<img", html)
        self.assertNotIn("변환하지 못한", html + notice)

    def test_a_slide_without_a_layout_takes_only_plain_pictures(self):
        def flow(data):
            self.deck(pic(), links={"img": "../media/p.emf"}, parts={"ppt/media/p.emf": data})
            with zipfile.ZipFile(self.path) as z:
                parts = {name: z.read(name) for name in z.namelist()}
            parts["ppt/slides/s0.xml"] = parts["ppt/slides/s0.xml"].replace(b"p:spTree>", b"p:other>")
            with zipfile.ZipFile(self.path, "w") as z:
                for name, part in parts.items():
                    z.writestr(name, part)
            return document_html.render({"pptx": str(self.path), "title": "deck"})
        plain = emf(brush(1, 255), area(0, 0, 9, 9))
        self.assertEqual(flow(plain)["html"].count("<img"), 1)
        result = flow(emf(area(0, 0, 9, 9), stretch(info(2, -1, 32), b"\0" * 8, (0, 0, 9, 9), (0, 0, 2, 1))))
        self.assertNotIn("<img", result["html"])
        self.assertIn(EMPTY, result["notice"])

    def test_anything_else_keeps_its_place(self):
        whole = emf(brush(1, 255), area(0, 0, 9, 9))
        bitmap = stretch(info(2, -1, 32), b"\0" * 8, (0, 0, 9, 9), (0, 0, 2, 1))
        damaged = {
            "cut": whole[:-10], "no end": whole[:-20], "record size": whole[:112] + b"\3" + whole[113:],
            "endless": whole[:112] + b"\0\0\0\0" + whole[116:], "unknown record": emf(area(0, 0, 9, 9), record(45, "8i", *range(8))),
            "gradient": emf(record(118, "4i", 0, 0, 0, 0)), "raster operation": emf(area(0, 0, 9, 9, 0x5A0049)),
            "missing object": emf(record(37, "I", 77)), "restore": emf(record(34, "i", -1), area(0, 0, 9, 9)),
            "points": emf(record(4, "4iI", 0, 0, 0, 0, 0x7FFFFFFF)), "text": emf(record(84, "4iIffiiIII4iI", *[0] * 9, 0xFFFFFFF, 76, *[0] * 6)),
            "symbols": emf(font(1, -9, "Wingdings", charset=2), words("a", 0, 0, [9])), "glyphs": emf(words("a", 0, 0, [9], 16)),
            "bitmap size": emf(stretch(info(30000, 30000, 32), b"\0" * 8, (0, 0, 9, 9), (0, 0, 2, 1))),
            "compressed": emf(stretch(info(2, 1, 8, 1), b"\0" * 8, (0, 0, 9, 9), (0, 0, 2, 1))),
            "mask alone": emf(bitmap.replace(struct.pack("<I", SRCCOPY), struct.pack("<I", 0x8800C6))),
            "scale": emf(record(17, "I", 8), record(9, "2i", 0, 0), area(0, 0, 9, 9)),
            "not a number": emf(record(35, "6f", *[float("nan")] * 6), area(0, 0, 9, 9)),
            "layers": emf(*[bitmap] * (metafile.MAX_LAYERS + 1)), "wmf": wmf((0x20C, struct.pack("<2h", 9, 9)), (0x817, b"\0" * 16)),
            "no size": wmf((0x213, b"\0" * 4)), "text file": b"hello", "nothing": b"",
        }
        for name, data in damaged.items():
            with self.subTest(name):
                self.refused(data)
                html, notice = self.picture(data, "p.emf")
                self.assertNotIn("<img", html)
                self.assertIn('aria-label="변환하지 못한 개체: 그림 설명"', html)
                self.assertIn(EMPTY + " (슬라이드 1)", notice)
        # A picture is whole or absent: one bad record takes the good ones before it along.
        self.assertTrue(metafile.draw(whole))

    def test_limits_leave_the_document_whole(self):
        data = emf(brush(1, 255), area(0, 0, 9, 9))
        with self.assertRaises(CannotDraw):
            metafile.draw(data, metafile.Budget(size=10))
        for kind in ("pixels", "points", "layers"):
            bitmap = stretch(info(2, -1, 32), b"\0" * 8, (0, 0, 9, 9), (0, 0, 2, 1))
            with self.subTest(kind), self.assertRaises(CannotDraw):
                metafile.draw(emf(area(0, 0, 9, 9), bitmap), metafile.Budget(**{kind: 1}))
        many = record(8, "4i2I", 0, 0, 9, 9, 5000, 0, tail=b"\0" * 20000)  # polygons without points count too
        self.assertEqual(metafile.draw(emf(many)), [])
        with self.assertRaises(CannotDraw):
            metafile.draw(emf(many), metafile.Budget(points=4000))
        # A document that fits only without its metafiles is still imported.
        padded = emf(record(70, "I", 200000, tail=b"\0" * 200000), area(0, 0, 9, 9))
        links = {"img": "../media/p.emf", "two": "../media/p.png"}
        parts = {"ppt/media/p.emf": padded, "ppt/media/p.png": b"\x89PNG\r\n\x1a\n" + b"\0" * 150000}
        both = pic() + pic().replace('"img"', '"two"')
        self.assertEqual(self.deck(both, links=links, parts=parts)["html"].count("<img"), 2)
        with mock.patch.object(document_html, "LIMIT", 300000):
            result = self.deck(both, links=links, parts=parts)
        self.assertEqual(result["html"].count("<img"), 1)
        self.assertIn(EMPTY, result["notice"])


if __name__ == "__main__":
    unittest.main()
