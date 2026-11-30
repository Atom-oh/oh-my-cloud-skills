"""Build an offline audience package and a separate local editor map."""
import base64
import contextlib
import hashlib
import json
import posixpath
import re
import sys
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urlsplit

APP_ROOT = Path(__file__).resolve().parent.parent
COMPILER = APP_ROOT / "vendor/remarp"
if not COMPILER.is_dir():
    COMPILER = APP_ROOT.parents[1] / "plugins/aws-content-plugin/skills/reactive-presentation"
sys.path[:0] = [str(COMPILER / "scripts"), str(APP_ROOT / "vendor")]
import remarp_to_slides as compiler
import remarp_studio as studio

def safe(path):
    if not isinstance(path, str) or any(not part or part.startswith(".") or ":" in part or "\\" in part
                                       or any(ord(c) < 32 for c in part) for part in path.split("/")):
        raise ValueError("허용되지 않는 상대 파일 경로")
    return path

def digest(obj):
    return hashlib.sha256(json.dumps(obj, sort_keys=True, separators=(",", ":")).encode()).hexdigest()

def encode(raw):
    return base64.b64encode(raw).decode()

def unpack(files, folder):
    for name, value in files.items():
        path = folder / safe(name)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(base64.b64decode(value, validate=True))

class Assets(HTMLParser):
    def __init__(self, local_playback=False):
        super().__init__()
        self.local_playback = local_playback
        self.metadata = {}
        self.styles = []
        self.in_style = False
        self.links = []
        self.scripts = []
        self.in_script = False
    def handle_data(self, data):
        if self.in_script:
            self.scripts.append(data)
        if self.in_style:
            self.styles.append(data)
    def handle_endtag(self, tag):
        if tag == "style":
            self.in_style = False
        if tag == "script":
            self.in_script = False
    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "meta" and attrs.get("name"):
            self.metadata[attrs["name"].lower()] = attrs.get("content") or ""
        if tag == "style":
            self.in_style = True
        if attrs.get("style"):
            self.styles.append(attrs["style"])
        if not self.local_playback and tag == "template" and "notes" in attrs.get("class", "").split():
            raise ValueError("발표자 노트를 Remarp :::notes 블록으로 옮겨 주세요.")
        if tag == "script":
            self.in_script = True
        if tag in ("img", "video", "audio", "source", "script", "iframe", "track", "embed"):
            self.links.extend(attrs[k] for k in ("src", "poster") if attrs.get(k))
        if tag == "link" and attrs.get("rel") in ("stylesheet", "icon", "preload") and attrs.get("href"):
            self.links.append(attrs["href"])
        if attrs.get("srcset") and "data:" not in attrs["srcset"]:
            self.links.extend(item.split()[0] for item in attrs["srcset"].split(",") if item.strip())

def resource_files(output, source, html, *, local_playback=False):
    files, pending = {}, [("index.html", html.encode())]
    while pending:
        name, data = pending.pop()
        if name in files:
            continue
        files[name] = encode(data)
        suffix = Path(name).suffix.lower()
        if suffix not in (".html", ".css", ".svg", ".js", ".mjs"):
            continue
        text = data.decode()
        links = []
        if suffix == ".html":
            refs = Assets(local_playback)
            refs.feed(text)
            links.extend(refs.links)
            links.extend(json.loads(m) for m in re.findall(r'\b(?:logoSrc|logoDarkSrc):\s*("(?:[^"\\]|\\.)*")', text))
        if suffix in (".html", ".css", ".svg"):
            css = "\n".join(refs.styles) if suffix == ".html" else text
            links.extend(re.findall(r"""url\(\s*['"]?([^'"()]+?)['"]?\s*\)""", css))
        if suffix in (".js", ".mjs", ".html"):
            script = "\n".join(refs.scripts) if suffix == ".html" else text
            script = re.sub(r"/\*.*?\*/|^\s*//[^\n]*", "", script, flags=re.S|re.M)
            links.extend(re.findall(r"""(?:\.src\s*=|\b(?:src|icon|poster)\s*:)\s*['"](\.{1,2}/[^'"]+)['"]""", script))
            links.extend(re.findall(r"""\bdrawIcon\(\s*ctx\s*,\s*['"]([^'"]+)['"]""", script))
            links.extend(re.findall(r"""new URL\(\s*['"](\.{1,2}/[^'"]+)['"],\s*import\.meta\.url""", script))
            links.extend(re.findall(r"""(?:\bfrom\s+|\bimport\s*\(?\s*)['"](\.{1,2}/[^'"]+)['"]""", script))
        for link in links:
            url = urlsplit(link.strip())
            if url.scheme == "data" or not url.path and not url.netloc:
                continue
            if url.scheme or url.netloc or url.path.startswith("/"):
                raise ValueError("오프라인 재생을 위해 리소스를 프로젝트 안에 저장하세요: " + link)
            ref = safe(posixpath.normpath(posixpath.join(posixpath.dirname(name), unquote(url.path))))
            if Path(ref).suffix.lower() not in PUBLIC_TYPES:
                raise ValueError("지원하지 않는 공개 리소스: " + ref)
            if ref in files:
                continue
            for folder in (output, source):
                path = folder / ref
                if path.is_file() and path.resolve().is_relative_to(folder.resolve()):
                    payload = path.read_bytes()
                    if ref == "common/theme.css":
                        payload = re.sub(rb"(?m)^@import url\(['\"]https?://[^\n]+\n", b"", payload)
                    pending.append((ref, payload))
                    break
            else:
                raise ValueError("리소스를 찾을 수 없습니다: " + ref)
    return files

PUBLIC_TYPES = set(".html .css .js .mjs .svg .png .gif .webp .jpg .jpeg .avif .woff .woff2 .ttf .otf .ico .mp4 .mov .webm .mp3 .wav .vtt".split())
def initial_source(path):
    folder = path if path.is_dir() else path.parent
    sources = list(compiler._discover_sources(folder).values()) if path.is_dir() else [path]
    if path.is_dir():
        sources += [p for p in (folder / "_presentation.md", folder / "_presentation.remarp.md") if p.exists()]
    if not sources:
        raise ValueError("Remarp 원본이 없습니다.")
    for p in sources:
        if not p.resolve().is_relative_to(folder.resolve()):
            raise ValueError("원본 파일이 프로젝트 밖에 있습니다.")
    assets = {}
    theme = folder / "common/pptx-theme"
    if theme.is_dir():
        for item in theme.rglob("*"):
            if (item.is_file() and item.resolve().is_relative_to(folder.resolve()) and
                (item.suffix.lower() in PUBLIC_TYPES or item.name == "theme-manifest.json")):
                assets[item.relative_to(folder).as_posix()] = encode(item.read_bytes())
    return {"entry": "" if path.is_dir() else path.name,
            "sources": {p.name: studio.read_source(p) for p in sources},
            "assets": assets, "sizes": {}}

def build(private, staging, imported=None):
    source, output = staging / "source", staging / "output"
    source.mkdir()
    output.mkdir()
    unpack(private["assets"], source)
    for name, value in private["sources"].items():
        if "/" in safe(name) or not name.endswith(".md"):
            raise ValueError("잘못된 Remarp 원본 이름")
        config, blocks = compiler.RemarpParser(value).parse()
        theme = config.get("theme", {})
        for ref in (theme.get("source") if isinstance(theme, dict) else None, config.get("pptx_theme"), config.get("_theme_dir")):
            if ref:
                safe(posixpath.normpath(str(ref)))
        for group in blocks.values():
            for slide in group:
                for block in slide.archify_blocks:
                    if not block["raw"].lstrip().startswith("{"):
                        safe(posixpath.normpath(block["raw"]))
                    if block.get("icons") not in (None, "off"):
                        safe(posixpath.normpath(block["icons"]))
        (source / name).write_bytes(value.encode())
    entry = private["entry"]
    target = source / safe(entry) if entry else source
    # Render notes only into the private editor map. All generated HTML is audience-safe.
    original = compiler.RemarpHTMLGenerator.wrap_html
    def public_html(self, title, slides_html, notes, config, **kwargs):
        return original(self, title, slides_html, {}, config, **kwargs)
    compiler.RemarpHTMLGenerator.wrap_html = public_html
    try:
        with contextlib.redirect_stdout(sys.stderr):
            if studio.export_studio(compiler, target, output):
                raise ValueError("Remarp 빌드 실패")
    finally:
        compiler.RemarpHTMLGenerator.wrap_html = original
    manifest = json.loads((output / "studio.json").read_text())
    html = (output / manifest["html"]).read_text()
    slides = []
    for i, slide in enumerate(manifest["slides"]):
        raw = slide["source"]
        masked, literals = compiler._mask_code_fences(raw.replace("\r\n", "\n"))
        match = compiler.RemarpParser.NOTES_PATTERN.search(masked) or compiler.RemarpParser.LEGACY_NOTES_PATTERN.search(masked)
        notes = compiler._restore_literals(match[1], literals).strip() if match else ""
        body = compiler._restore_literals(masked[:match.start()] + masked[match.end():], literals) if match else raw
        slides.append(dict(title=slide["title"], body=body.rstrip(), notes=notes,
                           file=slide["file"], span=slide["range"], eol=slide["eol"]))
    if not slides:
        raise ValueError("발표할 슬라이드가 없습니다.")
    styles = []
    for key, size in sorted(private["sizes"].items(), key=lambda item: (item[0] != "all", item[0])):
        if not (key == "all" or key.isdecimal()) or type(size) is not int or not 10 <= size <= 96:
            raise ValueError("글자 크기는 10~96px입니다.")
        selector = ".slide" if key == "all" else f'[data-remarp-id="s{int(key)}"]'
        styles.append(f"{selector} :is(.slide-body,p,li,.card){{font-size:{size}px!important}}")
    policy = ("default-src 'self' data: blob:; script-src 'self' 'unsafe-inline' 'unsafe-eval'; "
              "style-src 'self' 'unsafe-inline'; connect-src 'self'; object-src 'none'; base-uri 'none'")
    html = html.replace("<head>", f'<head><meta http-equiv="Content-Security-Policy" content="{policy}">', 1)
    html = html.replace("</head>", "<style>" + "".join(styles) + "</style></head>", 1)
    theme = "common/pptx-theme/theme-override.css"
    if theme in private["assets"] and theme not in html:
        html = html.replace("</head>", f'<link rel="stylesheet" href="./{theme}"></head>', 1)
    files = resource_files(output, imported or source, html)
    # Only referenced source assets are carried forward. Built-in JS/CSS is regenerated.
    for name, data in files.items():
        if name != "index.html" and not (output / name).is_file():
            private["assets"][name] = data
    return files, slides

def open_html(path):
    html = path.read_text(encoding="utf-8-sig")
    refs = Assets(local_playback=True)
    refs.feed(html)
    if refs.metadata.get("generator", "").lower() != "remarp" and not any(
            re.search(r"\bnew\s+SlideFramework\s*\(", script) for script in refs.scripts):
        raise ValueError("Remarp 슬라이드 HTML을 선택하세요.")
    files = resource_files(path.parent, path.parent, html, local_playback=True)
    metadata = {"title": path.name, "localHTML": True}
    source = refs.metadata.get("remarp-source", "")
    if source == "index" and refs.metadata.get("remarp-block") == "merged":
        if compiler._discover_sources(path.parent):
            metadata["sourcePath"] = str(path.parent)
    elif source and Path(source).name == source and source.lower().endswith(".md"):
        candidate = path.parent / source
        if candidate.is_file() and candidate.resolve().parent == path.parent:
            metadata["sourcePath"] = str(candidate)
    return files, metadata
