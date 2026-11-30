"""Local workspace commands. Requests and replies are JSON over stdin/stdout."""
import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import Request, HTTPRedirectHandler, build_opener

from render import build, digest, initial_source, open_html, safe, unpack

LIMIT = 96 * 1024 * 1024
ROOT = Path(os.environ.get("REACTIVE_LIBRARY", Path.home() / "Library/Application Support/Reactive Studio"))

def write_json(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False))
    os.replace(tmp, path)

def read(path):
    return json.loads(path.read_text())

def endpoint(url):
    p = urlsplit(url.strip())
    match = re.fullmatch(r"/d/([a-z0-9][a-z0-9-]{0,63})/?", p.path)
    if (not match or not p.hostname or p.username or p.password or p.query or p.fragment
        or not (p.scheme == "https" or p.scheme == "http" and p.hostname in ("localhost", "127.0.0.1", "::1"))):
        raise ValueError("https://도메인/d/덱이름/ 형식의 주소가 필요합니다. 로컬 서버는 HTTP도 가능합니다.")
    return f"{p.scheme}://{p.netloc}/api/{match[1]}"

class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None

def request(url, key, data=None, create=""):
    headers = {"Content-Type": "application/json"}
    if key:
        headers["Authorization"] = "Bearer " + key
    if create:
        headers["X-Create-Key"] = create
    payload = json.dumps(data).encode() if data is not None else None
    if payload and len(payload) > LIMIT:
        raise ValueError("공유 묶음이 96 MiB를 초과합니다.")
    req = Request(endpoint(url), data=payload, headers=headers, method="PUT" if payload else "GET")
    try:
        with build_opener(NoRedirect()).open(req, timeout=45) as response:
            body = response.read(LIMIT + 1)
            if len(body) > LIMIT:
                raise ValueError("공유 묶음이 96 MiB를 초과합니다.")
            return json.loads(body)
    except HTTPError as exc:
        raise ValueError({403: "편집 키 또는 서비스 생성 키를 확인하세요.", 404: "공유본이 없습니다.",
                          409: "다른 버전이 게시되었습니다. 최신 공유본을 별도 작업본으로 열어 비교하세요."}.get(exc.code, str(exc))) from exc

def commit_generation(folder, meta, files, private, slides):
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        stage = Path(tmp)
        unpack(files, stage / "public")
        if "index.html" not in files:
            raise ValueError("공개 묶음에 index.html이 없습니다.")
        write_json(stage / "data.json", {"private": private, "slides": slides})
        gen = uuid.uuid4().hex
        stage.rename(folder / gen)
    previous = meta.get("gen")
    meta.update(gen=gen, hash=digest(files))
    write_json(folder / "head.json", meta)
    # Keep one previous generation so a recently loaded preview can finish reading.
    for item in folder.iterdir():
        if item.is_dir() and re.fullmatch(r"[a-f0-9]{32}", item.name) and item.name not in (gen, previous):
            with (item / "data.json").open() as lease:
                try:
                    fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    continue
                shutil.rmtree(item)
    return view(folder)

def view(folder):
    meta = read(folder / "head.json")
    gen = folder / meta["gen"]
    data = read(gen / "data.json")
    return dict(id=folder.name, title=meta["title"], url=meta.get("url",""), version=meta.get("version",0),
                localHTML=meta.get("localHTML", False), sourcePath=meta.get("sourcePath",""),
                generation=meta["gen"], entry=str(gen / "public/index.html"), slides=data["slides"],
                sizes=(data["private"] or {}).get("sizes", {}), editable=data["private"] is not None,
                dirty=meta["hash"] != meta.get("published"))

def create_folder():
    folder = ROOT / uuid.uuid4().hex
    folder.mkdir(mode=0o700)
    return folder

def compile_generation(folder, meta, private, imported=None):
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        files, slides = build(private, Path(tmp), imported)
    return commit_generation(folder, meta, files, private, slides)

def run(req):
    ROOT.mkdir(parents=True, mode=0o700, exist_ok=True)
    op = req["op"]
    if op == "recent":
        return sorted((dict(id=f.parent.name, title=read(f)["title"], url=read(f).get("url",""),
                            touched=f.stat().st_mtime) for f in ROOT.glob("*/head.json")),
                      key=lambda d:d["touched"], reverse=True)
    if op == "new":
        title = req.get("title", "").strip()
        if not title or len(title) > 120 or any(ord(ch) < 32 for ch in title):
            raise ValueError("한 줄로 1~120자의 발표 제목을 입력하세요.")
        from html import escape
        source = ('---\nremarp: true\nlang: ko\ntitle: ' + json.dumps(title, ensure_ascii=False) +
                  '\n---\n\n@type: cover\n# ' + escape(title) + '\n')
        private = {"entry":"deck.remarp.md","sources":{"deck.remarp.md":source},"assets":{},"sizes":{}}
        return compile_generation(create_folder(), {"title":title}, private)
    if op == "import":
        path = Path(req["path"]).resolve(strict=True)
        if path.is_file() and path.suffix.lower() in (".html", ".htm"):
            files, metadata = open_html(path)
            # An existing HTML deck may contain private notes. Keep this copy playback-only.
            return commit_generation(create_folder(), metadata, files, None, [])
        private = initial_source(path)
        return compile_generation(create_folder(), {"title":path.name}, private, path if path.is_dir() else path.parent)
    if op == "download":
        url = req["url"].strip().rstrip("/") + "/"
        endpoint(url)
        if not req.get("fresh"):
            for item in run({"op":"recent"}):
                if item["url"] == url:
                    cached = view(ROOT / item["id"])
                    if not req.get("key") or cached["editable"]:
                        return cached
        data = request(url, req.get("key"))
        folder = create_folder()
        private = data.get("private")
        # Server includes the pinned private map for editing without a network rebuild.
        slides = private.pop("map", []) if private is not None else []
        if private is not None:
            for name in private.pop("publicAssets", []):
                private["assets"][name] = data["files"][name]
        return commit_generation(folder, {"title":urlsplit(url).path.strip("/").split("/")[-1],
            "url":url, "version":data["version"], "published":digest(data["files"])}, data["files"], private, slides)
    if op == "agent":
        return agent(req)
    if not re.fullmatch(r"[a-f0-9]{32}", req.get("id","")):
        raise ValueError("작업본을 선택하세요.")
    folder = ROOT / req["id"]
    if op == "open":
        return view(folder)
    with (folder / "lock").open("a") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        meta = read(folder / "head.json")
        if req.get("generation") != meta["gen"]:
            raise ValueError("작업본이 변경되었습니다. 다시 열어 확인하세요.")
        gen = folder / meta["gen"]
        data = read(gen / "data.json")
        private = data["private"]
        if private is None:
            raise ValueError("편집 키로 원본을 여세요.")
        if op == "insert":
            index = req["index"]
            if type(index) is not int or not 0 <= index < len(data["slides"]):
                raise ValueError("슬라이드를 선택하세요.")
            current = data["slides"][index]
            filename = current["file"]
            raw = private["sources"][filename].encode("utf-16-le")
            offset = 2 * current["span"]["end"]
            section = "\n\n---\n\n## 새 슬라이드\n".replace("\n", current["eol"]).encode("utf-16-le")
            private["sources"][filename] = (raw[:offset] + section + raw[offset:]).decode("utf-16-le")
            private["sizes"] = {(str(int(k) + 1) if k.isdecimal() and int(k) > index else k): v
                                for k, v in private["sizes"].items()}
            return compile_generation(folder, meta, private)
        if op == "save":
            i = req["index"]
            slide = data["slides"][i]
            if req["body"] != slide["body"] or req["notes"] != slide["notes"]:
                eol = slide["eol"]
                body = req["body"].replace("\r\n", "\n").rstrip()
                notes = req["notes"].replace("\r\n","\n").strip()
                if re.search(r"(?m)^:::+|^---[ \t]*$", notes):
                    raise ValueError("노트에는 Remarp 블록 또는 슬라이드 구분자를 단독 행으로 넣을 수 없습니다.")
                if notes:
                    body += "\n\n:::notes\n" + notes + "\n:::"
                raw = private["sources"][slide["file"]].encode("utf-16-le")
                span = slide["span"]
                if req["body"] == slide["body"]:
                    from render import compiler
                    old = raw[2*span["start"]:2*span["end"]].decode("utf-16-le").replace("\r\n", "\n")
                    masked, literals = compiler._mask_code_fences(old)
                    match = (compiler.RemarpParser.NOTES_PATTERN.search(masked) or
                             compiler.RemarpParser.LEGACY_NOTES_PATTERN.search(masked))
                    if match:
                        block = ":::notes\n" + notes + "\n:::" if notes else ""
                        body = (compiler._restore_literals(masked[:match.start()], literals) + block +
                                compiler._restore_literals(masked[match.end():], literals))
                raw = raw[:2*span["start"]] + body.replace("\n",eol).encode("utf-16-le") + raw[2*span["end"]:]
                private["sources"][slide["file"]] = raw.decode("utf-16-le")
            scope = "all" if req.get("all") else str(i)
            if req.get("size"):
                private["sizes"][scope] = int(req["size"])
            else:
                private["sizes"].pop(scope, None)
            return compile_generation(folder, meta, private)
        if op == "publish":
            url = req["url"].strip().rstrip("/") + "/"
            if meta.get("url") and meta["url"] != url:
                raise ValueError("연결된 공유 주소가 다릅니다.")
            from render import encode
            files = {p.relative_to(gen / "public").as_posix():encode(p.read_bytes())
                     for p in (gen / "public").rglob("*") if p.is_file()}
            private["map"] = data["slides"]
            private["publicAssets"] = [name for name, value in private["assets"].items() if files.get(name) == value]
            for name in private["publicAssets"]:
                del private["assets"][name]
            reply = request(url, req["key"], {"files":files,"private":private,"base":meta.get("version",0),"requestId":meta["gen"]}, req.get("create",""))
            meta.update(url=url, version=reply["version"], published=meta["hash"])
            write_json(folder / "head.json", meta)
            return view(folder)
        raise ValueError("알 수 없는 명령입니다.")

def agent(req):
    name = req["provider"]
    path = Path(req["executable"]).expanduser()
    if not path.is_absolute() or not os.access(path, os.X_OK):
        raise ValueError("설치한 CLI의 절대 경로를 입력하세요.")
    task = ("Return only the revised speaker notes." if req.get("target") == "notes" else
            "Return only replacement Remarp Markdown for one slide body, without notes or enclosing code fences.")
    prompt = task + "\n" + json.dumps(
        {"instruction":req["instruction"],"slide":req["body"]}, ensure_ascii=False)
    args = {"Claude":["--print","--tools",""], "Codex":["exec","--sandbox","read-only","--skip-git-repo-check"],
            "Kiro":["chat","--no-interactive","--trust-tools=","--wrap","never"]}[name]
    if req.get("model"):
        args += ["--model",req["model"]]
    with tempfile.TemporaryDirectory() as tmp:
        result = Path(tmp) / "reply"
        if name == "Codex":
            args += ["--output-last-message",str(result),"-"]
        elif name == "Kiro":
            args += [prompt]
        proc = subprocess.run([str(path),*args], input=prompt if name != "Kiro" else "", text=True,
                              cwd=tmp, capture_output=True, timeout=180)
        if proc.returncode:
            raise ValueError(f"{name} CLI 실패 ({proc.returncode}). 로그인, 실행 경로, 모델을 확인하세요.")
        reply = result.read_text() if name == "Codex" else proc.stdout
        if not reply.strip():
            raise ValueError("수정 제안이 비어 있습니다.")
        return reply.strip()

if __name__ == "__main__":
    try:
        print(json.dumps({"result":run(json.load(sys.stdin))}, ensure_ascii=False))
    except Exception as exc:
        print(json.dumps({"error":str(exc)}, ensure_ascii=False))
        sys.exit(1)
