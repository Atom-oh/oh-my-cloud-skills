"""Animation technique contracts for the app's AI requests, taken from the plugin's own references.

    techniques.py contract <id>
        Print {"contract": str}: the authoring rules a CLI gets for one technique.
    techniques.py check
        Print {"ok": true, "sizes": {id: bytes}} when every contract resolves, carries its
        markers and fits the size limit; otherwise {"error": str} and exit 1.
    techniques.py bundle <vendor-dir>
        Copy every catalogued file into <vendor-dir> at the path this script reads it from in
        the app bundle, and print {"files": [paths relative to <vendor-dir>]}.

Files come from APP_ROOT/vendor when it exists (the app bundle), otherwise from the checkout's
plugin skills, as compile.py finds the compiler. stdout carries only the JSON reply; a failure
prints {"error": str} and exits 1.
"""
import json
import re
import shutil
import sys
from pathlib import Path

APP_ROOT = Path(__file__).resolve().parent.parent
VENDOR = APP_ROOT / "vendor"
CHECKOUT = APP_ROOT.parents[1] / "plugins/aws-content-plugin/skills"
# Vendor folder per skill; the compiler's skill is bundled as vendor/remarp (see build.sh).
VENDOR_DIRS = {"reactive-presentation": "remarp"}
LIMIT = 65536

GUIDE = ("reactive-presentation", "references/remarp-format-guide.md")
SMIL_NOTE = ("Embed the <svg> inside a :::html block with blank lines around it. Put its CSS in a <style> "
             "element inside the same block. Use theme variables (var(--...)), never hex colours.")
DOWN_MARKS = ("reactive-presentation", "references/step-guidance.md", "3. Down marks in the speaker notes")
# Each part is (skill, file, heading) — heading None for the whole file — or fixed text.
CATALOG = {
    "fragments": [(*GUIDE, "Element Animations (Fragments)")],
    "canvas": [(*GUIDE, "Canvas DSL")],
    "line-art": [("line-art-scene", "references/slide-embedding.md", None),
                 ("line-art-scene", "references/scene-spec.md", None),
                 ("line-art-scene", "references/motion.md", None),
                 ("line-art-scene", "templates/scene-example.remarp.md", None)],
    "sketch": [("sketch-diagram", "references/slide-embedding.md", None),
               ("sketch-diagram", "references/recipes.md", None),
               ("sketch-diagram", "templates/sketch-opener.html", None)],
    "smil": [("animated-diagram", "references/smil-animation-guide.md", None), SMIL_NOTE],
}
MARKERS = {"fragments": ["{.click}"], "canvas": [":::canvas"], "line-art": ["flowscene.js"],
           "sketch": ["sk-wrap"], "smil": ["<animate"]}
IDS = ["auto", *CATALOG]
FENCE = re.compile(r"^\s*(`{3,}|~{3,})")
HEADING = re.compile(r"^(#{1,6})\s+(.*?)\s*#*\s*$")


def source(skill, file):
    if VENDOR.is_dir():
        return VENDOR / VENDOR_DIRS.get(skill, skill) / file
    return CHECKOUT / skill / file


def section(text, heading):
    """The lines from `heading` to the next heading of the same or a higher level, skipping fences."""
    lines, fence, level = [], None, None
    for line in text.split("\n"):
        mark = FENCE.match(line)
        if mark and fence is None:
            fence = mark[1]
        elif mark and fence is not None and mark[1][0] == fence[0] and len(mark[1]) >= len(fence) and not line.strip()[len(mark[1]):]:
            fence = None
        elif fence is None:
            found = HEADING.match(line)
            if found and level is not None and len(found[1]) <= level:
                break
            if found and level is None and found[2] == heading:
                level = len(found[1])
        if level is not None:
            lines.append(line)
    if level is None:
        raise ValueError(f"heading not found: {heading}")
    return "\n".join(lines).strip()


def part(entry):
    if isinstance(entry, str):
        return entry
    skill, file, heading = entry
    path = source(skill, file)
    try:
        text = path.read_text(encoding="utf-8")
    except OSError:
        raise ValueError(f"missing reference: {skill}/{file}") from None
    if heading is not None:
        return section(text, heading)
    if file.startswith("templates/"):
        return f"Example ({file}):\n\n````\n{text.strip()}\n````"
    return text.strip()


def technique_body(technique):
    try:
        return "\n\n".join(part(entry) for entry in CATALOG[technique])
    except ValueError as exc:
        raise ValueError(f"{technique}: {exc}") from None


def contract(technique):
    if technique == "auto":
        body = "\n\n".join(f"## Technique: {t}\n\n{technique_body(t)}" for t in CATALOG)
    elif technique in CATALOG:
        body = technique_body(technique)
    else:
        raise ValueError(f"unknown technique: {technique}")
    return body + "\n\n" + section(source(*DOWN_MARKS[:2]).read_text(encoding="utf-8"), DOWN_MARKS[2])


def check():
    sizes, problems = {}, []
    for technique in IDS:
        try:
            text = contract(technique)
        except (OSError, ValueError) as exc:
            message = str(exc)
            problems.append(message if message.startswith(f"{technique}:") else f"{technique}: {message}")
            continue
        markers = [m for marks in MARKERS.values() for m in marks] if technique == "auto" else MARKERS[technique]
        missing = [m for m in markers + ["↓"] if m not in text]
        size = len(text.encode("utf-8"))
        if missing:
            problems.append(f"{technique}: missing {', '.join(missing)}")
        if size > LIMIT:
            problems.append(f"{technique}: {size} bytes is over {LIMIT}")
        sizes[technique] = size
    if problems:
        raise ValueError("; ".join(problems))
    return {"ok": True, "sizes": sizes}


def bundle(vendor):
    entries = {(e[0], e[1]) for parts in CATALOG.values() for e in parts if not isinstance(e, str)}
    entries.add(DOWN_MARKS[:2])
    files = []
    for skill, file in sorted(entries):
        relative = f"{VENDOR_DIRS.get(skill, skill)}/{file}"
        (vendor / relative).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source(skill, file), vendor / relative)
        files.append(relative)
    return {"files": files}


def main(argv):
    if argv[:1] == ["contract"] and len(argv) == 2:
        reply = {"contract": contract(argv[1])}
    elif argv == ["check"]:
        reply = check()
    elif argv[:1] == ["bundle"] and len(argv) == 2:
        reply = bundle(Path(argv[1]))
    else:
        raise ValueError("usage: techniques.py contract <id> | check | bundle <vendor-dir>")
    print(json.dumps(reply, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except Exception as exc:  # the caller shows the message; it never sees a traceback
        print(json.dumps({"error": str(exc)}, ensure_ascii=False))
        sys.exit(1)
