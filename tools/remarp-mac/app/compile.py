"""Compile-only helper for the Remarp Mac app; the Rust core runs it per build and exits.

    compile.py build <source-dir> <output-dir> [<entry.md>]
        Compile staged sources into audience HTML (no speaker notes) and print one JSON line:
        {"html": <file in output-dir>, "slides": [{title, body, notes, file, span, eol}]}.
    compile.py discover <folder>
        Print {"sources": [file names]}: the block sources of a project folder, by the
        compiler's own rules (Remarp front matter or .remarp.md, no "_" names).
    compile.py references <folder> <name.md>...
        Print {"files": [paths]}: the files the named sources read from their folder at build
        time (archify spec files, icon maps and the theme folder or file the front matter
        names), relative to it, so the core can stage them.
    compile.py splice-notes        (stdin: {"source": str, "notes": str})
        Replace, add or remove the :::notes block of one slide's source and print {"source": str}.
    compile.py split-notes         (stdin: {"source": str})
        Split one slide's source into {"body": str, "notes": str, "stray": bool} by the compiler's
        notes rules. "stray" is true when notes markup is left outside one final, closed block.
    compile.py hide-source         (stdin: {"source": str, "hidden": bool})
        Set or remove the `@hidden` directive of one slide's source and print {"source": str}.
    compile.py hide-tag            (stdin: {"tag": str, "hidden": bool})
        Set or remove `data-hidden` on one slide's HTML start tag and print {"tag": str}.
    compile.py document            (stdin: {"title": str, "pptx": path} or {"title": str, "pages": [...]})
        Render a PPTX or PDF straight into a Remarp v1 page (app/document_html.py, no Markdown)
        and print the v1 reply ({"html", "slides", "title"}, notes moved out of the page) with
        "assets" ({"images/<name>": base64}), "notice" and "document_text" ({slide id: {"text",
        "image"}}): a PDF page's extracted text, kept private for the editor (see pdf_texts).
    compile.py publish-check       (stdin: {"folder": path, "slides": [{title, notes, text}], "public_notes": [str]})
        Score the audience folder before publishing (app/publish_check.py) and print the score,
        categories and masked findings. Its errors name only their type, never file content.

Everything the compiler prints goes to stderr; stdout carries only the JSON reply. A failure
prints {"error": str} and exits 1.
"""
import contextlib
import json
import posixpath
import re
import sys
from pathlib import Path

APP_ROOT = Path(__file__).resolve().parent.parent
COMPILER = APP_ROOT / "vendor/remarp"
if not COMPILER.is_dir():
    COMPILER = APP_ROOT.parents[1] / "plugins/aws-content-plugin/skills/reactive-presentation"
sys.path[:0] = [str(COMPILER / "scripts"), str(APP_ROOT / "vendor")]


def safe(path):
    if not isinstance(path, str) or any(not part or part.startswith(".") or ":" in part or "\\" in part
                                       or any(ord(c) < 32 for c in part) for part in path.split("/")):
        raise ValueError("허용되지 않는 상대 파일 경로")
    return path


def split_notes(compiler, raw):
    """(body, notes) of one slide's source, using the compiler's own fence and notes rules."""
    masked, literals = compiler._mask_code_fences(raw.replace("\r\n", "\n"))
    match = compiler.RemarpParser.NOTES_PATTERN.search(masked) or \
        compiler.RemarpParser.LEGACY_NOTES_PATTERN.search(masked)
    if not match:
        return raw, ""
    notes = compiler._restore_literals(match[1], literals).strip()
    body = compiler._restore_literals(masked[:match.start()] + masked[match.end():], literals)
    return body, notes


def archify_files(blocks):
    """Archify spec files and icon maps parsed `blocks` read, relative to their folder."""
    files = []
    for group in blocks.values():
        for slide in group:
            for block in slide.archify_blocks:
                if not block["raw"].lstrip().startswith("{"):
                    files.append(safe(posixpath.normpath(block["raw"])))
                if block.get("icons") not in (None, "off"):
                    files.append(safe(posixpath.normpath(block["icons"])))
    return files


def theme_refs(config):
    """The theme folder or file the front matter names (`theme.source`, `pptx_theme`)."""
    theme = config.get("theme", {})
    for ref in (theme.get("source") if isinstance(theme, dict) else None, config.get("pptx_theme")):
        if ref:
            yield safe(posixpath.normpath(str(ref)))


def theme_files(folder, config):
    """Files of the named theme that exist under `folder`, relative to it; hidden files skipped."""
    files = []
    for ref in theme_refs(config):
        path = folder / ref
        if path.is_file():
            files.append(ref)
        elif path.is_dir():
            for item in sorted(path.rglob("*")):
                rel = item.relative_to(folder).as_posix()
                if item.is_file() and not any(part.startswith(".") for part in rel.split("/")):
                    files.append(safe(rel))
    return files


def references(folder, names):
    import remarp_to_slides as compiler
    files = []
    for name in names:
        config, blocks = compiler.RemarpParser((folder / safe(name)).read_text(encoding="utf-8")).parse()
        files.extend(archify_files(blocks))
        files.extend(theme_files(folder, config))
    return {"files": sorted(set(files))}


def build(source, output, entry=""):
    import remarp_to_slides as compiler
    import remarp_studio as studio
    author = None
    master = entry or ("_presentation.md" if (source / "_presentation.md").exists() else "_presentation.remarp.md")
    for path in sorted(source.glob("*.md")):
        config, blocks = compiler.RemarpParser(path.read_text(encoding="utf-8")).parse()
        if path.name == master and isinstance(config.get("author"), str):
            author = config["author"].strip() or None
        list(theme_refs(config))  # raises on a theme path outside the staged folder
        if config.get("_theme_dir"):
            safe(posixpath.normpath(str(config["_theme_dir"])))
        archify_files(blocks)  # raises on a path outside the staged folder
    target = source / safe(entry) if entry else source
    # Notes go only into the editor map; every generated HTML file is audience-safe.
    # The patch depends on the compiler passing everything after `config` by keyword
    # (canvas_scripts, source_file, block_name); a positional call would land in **kwargs wrongly.
    original = compiler.RemarpHTMLGenerator.wrap_html

    def public_html(self, title, slides_html, notes, config, **kwargs):
        return original(self, title, slides_html, {}, config, **kwargs)

    compiler.RemarpHTMLGenerator.wrap_html = public_html
    try:
        if studio.export_studio(compiler, target, output):
            raise ValueError("Remarp 빌드 실패")
    finally:
        compiler.RemarpHTMLGenerator.wrap_html = original
    manifest = json.loads((output / "studio.json").read_text())
    slides = []
    for slide in manifest["slides"]:
        body, notes = split_notes(compiler, slide["source"])
        slides.append(dict(title=slide["title"], body=body.rstrip(), notes=notes,
                           file=slide["file"], span=slide["range"], eol=slide["eol"]))
    if not slides:
        raise ValueError("발표할 슬라이드가 없습니다.")
    return {"html": manifest["html"], "slides": slides, "author": author}


def stray_notes(compiler, raw):
    """True when `raw` keeps a :::notes opener outside its notes block, or text after that block.

    The compiler's NOTES_PATTERN finds an opener anywhere on a line, so an opener is any line
    that starts a notes block after optional indentation, and the block itself must begin a line.
    """
    masked, _ = compiler._mask_code_fences(raw.replace("\r\n", "\n"))
    opener = re.compile(r"(?m)^[ \t]*:::\s*notes\b")
    match = compiler.RemarpParser.NOTES_PATTERN.search(masked)
    if not match:
        return bool(opener.search(masked))
    at_line_start = match.start() == 0 or masked[match.start() - 1] == "\n"
    return (not at_line_start or bool(masked[match.end():].strip())
            or bool(opener.search(masked[:match.start()])))


def splice_notes(source, notes):
    import remarp_to_slides as compiler
    masked, literals = compiler._mask_code_fences(source.replace("\r\n", "\n"))
    match = compiler.RemarpParser.NOTES_PATTERN.search(masked) or \
        compiler.RemarpParser.LEGACY_NOTES_PATTERN.search(masked)
    block = ":::notes\n" + notes + "\n:::" if notes else ""
    if match:
        text = (compiler._restore_literals(masked[:match.start()], literals) + block +
                compiler._restore_literals(masked[match.end():], literals))
        return text.rstrip() if not notes else text
    return source.rstrip() + "\n\n" + block if notes else source


def hide_source(source, hidden):
    """One slide's source with `@hidden: true` set or every `@hidden` directive removed.

    The compiler reads a directive on any line outside a code fence and the last one wins, so all
    of them go before one is written. The new line replaces the first one there was, else follows
    the slide's leading directives, else starts the slide.
    """
    import remarp_to_slides as compiler
    masked, literals = compiler._mask_code_fences(source.replace("\r\n", "\n"))
    directive = compiler.RemarpParser.DIRECTIVE_PATTERN
    lines, first = [], None
    for line in masked.split("\n"):
        match = directive.match(line)
        if match and match[1].lower() == "hidden":
            first = len(lines) if first is None else first
        else:
            lines.append(line)
    if hidden:
        at, own = first, []
        if at is None:
            at = next((i for i, line in enumerate(lines) if line.strip()), len(lines))
            if at < len(lines) and lines[at].rstrip() == "---":  # left by a per-slide front matter block
                at += 1
            start = at
            while at < len(lines) and directive.match(lines[at]):
                at += 1
            own = [""] if at == start and at < len(lines) and lines[at].strip() else []
        lines[at:at] = ["@hidden: true"] + own
    text = compiler._restore_literals("\n".join(lines), literals)
    # Masking ends a fence on the last line with a line break the source did not have.
    return text if source.endswith("\n") else text.removesuffix("\n")


DOCUMENT_ASSET = re.compile(r"images/[A-Za-z0-9][A-Za-z0-9._-]{0,127}\.(?:png|jpe?g|gif|svg)")
DOCUMENT_TEXT_LIMIT = 8 << 20


def document(request):
    """A PPTX or PDF rendered as a v1 page, checked before the core writes any of it."""
    import base64
    import binascii
    import document_html
    from pptx_shapes import CannotDraw
    from rebuild import LIMIT, v1
    from svg_clean import clean
    if not isinstance(request, dict) or not ("pptx" in request or isinstance(request.get("pages"), list)):
        raise ValueError("가져올 PPTX 또는 PDF 페이지가 없습니다.")
    rendered = document_html.render(request)
    html, assets, notice = rendered.get("html"), rendered.get("assets"), rendered.get("notice", "")
    if not isinstance(html, str) or not isinstance(assets, dict) or not isinstance(notice, str):
        raise ValueError("문서 변환 결과를 읽지 못했습니다.")
    if len(html.encode("utf-8")) > LIMIT:
        raise ValueError("변환한 HTML이 너무 큽니다.")
    if len(assets) > 10000:
        raise ValueError("문서 이미지가 너무 많습니다.")
    total = 0
    for name, encoded in assets.items():
        if not isinstance(name, str) or not DOCUMENT_ASSET.fullmatch(name) or not isinstance(encoded, str):
            raise ValueError(f"허용되지 않는 문서 리소스: {name}")
        safe(name)
        try:
            data = base64.b64decode(encoded, validate=True)
            if name.endswith(".svg"):  # an SVG can carry scripts, so no unfiltered one gets past here
                data = clean(data)[0]
                assets[name] = base64.b64encode(data).decode()
            total += len(data)
        except (binascii.Error, CannotDraw, ValueError) as exc:
            raise ValueError(f"문서 리소스를 읽지 못했습니다: {name}") from exc
        if total > LIMIT:
            raise ValueError("문서 이미지가 너무 큽니다.")
    reply = v1({"html": html})
    return dict(reply, assets=assets, notice=notice.strip(), document_text=pdf_texts(request, reply["slides"]))


def pdf_texts(request, slides):
    """{slide id: {"text", "image"}} for a PDF whose slides are each one page image.

    PDFKit draws every glyph into that image, so the page's extracted lines (`pages[].lines`) are
    the only text the editor can read for it. A PPTX gets none: its slides show their own text.
    "image" is the page image the text describes; the core drops the text once a slide no longer
    shows that image, so text the user removed is never offered again.
    """
    pages = request.get("pages")
    if "pptx" in request or not isinstance(pages, list) or len(pages) != len(slides):
        return {}
    texts, budget = {}, DOCUMENT_TEXT_LIMIT
    for row, page in zip(slides, pages):
        image = re.fullmatch(r'\s*<img\b[^<>]*\bsrc="(images/[^"<>]+)"[^<>]*>\s*', row["body"])
        lines = page.get("lines", []) if isinstance(page, dict) else []
        text = "\n".join(line.strip() for item in lines if isinstance(item, str)
                         for line in item.splitlines() if line.strip())
        size = len(text.encode("utf-8"))
        # A page whose text no longer fits is left without it; the pages after it still get theirs.
        if image and text and size <= budget:
            budget -= size
            texts[row["id"]] = {"text": text, "image": image[1]}
    return texts


def main(argv):
    with contextlib.redirect_stdout(sys.stderr):
        if argv[:1] == ["build"] and len(argv) in (3, 4):
            reply = build(Path(argv[1]), Path(argv[2]), argv[3] if len(argv) == 4 else "")
        elif argv[:1] == ["discover"] and len(argv) == 2:
            import remarp_to_slides as compiler
            reply = {"sources": [p.name for p in compiler._discover_sources(Path(argv[1])).values()]}
        elif argv[:1] == ["references"] and len(argv) >= 3:
            reply = references(Path(argv[1]), argv[2:])
        elif argv == ["v1"]:
            from rebuild import v1
            reply = v1(json.load(sys.stdin))
        elif argv == ["publish-check"]:
            from publish_check import run_request
            reply = run_request(json.load(sys.stdin))
        elif argv == ["document"]:
            reply = document(json.load(sys.stdin))
        elif argv == ["rebuild"]:
            from rebuild import rebuild
            reply = rebuild(json.load(sys.stdin))
        elif argv == ["splice-notes"]:
            request = json.loads(sys.stdin.read())
            reply = {"source": splice_notes(request["source"], request["notes"])}
        elif argv == ["hide-source"]:
            request = json.load(sys.stdin)
            reply = {"source": hide_source(request["source"], request["hidden"] is True)}
        elif argv == ["hide-tag"]:
            from rebuild import hide_tag
            request = json.load(sys.stdin)
            reply = {"tag": hide_tag(request["tag"], request["hidden"] is True)}
        elif argv == ["split-notes"]:
            import remarp_to_slides as compiler
            source = json.loads(sys.stdin.read())["source"]
            body, notes = split_notes(compiler, source)
            reply = {"body": body, "notes": notes, "stray": stray_notes(compiler, source)}
        else:
            raise ValueError("사용법: compile.py build <source> <output> [<entry.md>] | discover <folder> | "
                             "references <folder> <name.md>... | splice-notes | split-notes | hide-source | hide-tag | v1 | rebuild | document | publish-check")
    print(json.dumps(reply, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except Exception as exc:  # the caller shows the message; it never sees a traceback
        print(json.dumps({"error": str(exc)}, ensure_ascii=False))
        sys.exit(1)
