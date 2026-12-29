#!/usr/bin/env python3
"""
Remarp Markdown to reactive-presentation HTML converter.

Converts Remarp-style markdown (.md / .remarp.md) into reactive-presentation HTML files.
Supports the new Remarp DSL with directives, fragments, columns, canvas DSL,
and enhanced speaker notes with cues.

This is a new parser that extends Marp compatibility while adding:
- @directives for slide metadata
- :::blocks for columns, notes, canvas, fragments
- {.click} inline fragment markers
- Canvas DSL for declarative diagram definition
- Enhanced notes with {timing:} and {cue:} markers
"""

import argparse
import html
import importlib.util
import os
import re
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from html import escape as _html_escape
from typing import Dict, List, Optional, Any, Tuple
from dataclasses import dataclass, field
from enum import Enum

AI_TONE_LABELS = ("한 줄 정리", "핵심 정리", "핵심:", "Key takeaway")
AI_TONE_NOTE_CLICHES = ("꼭 기억해 두세요", "중요한 포인트는", "결론적으로")
AI_TONE_MAX_ARROWS = 3
AI_TONE_MAX_LABEL_REPEATS = 2
# Curt instructions that police when the audience may ask questions.
AUDIENCE_TONE_PATTERN = re.compile(
    r'질문[은을]\s*(?:[^.]{0,20}(?:마지막|나중|끝|종료|이후|후에)[^.]{0,20}받겠|받지\s*않|삼가|자제)'
    r"|(?<!\bnot\s)(?<!n't\s)\b(?:hold|save)\s+(?:all\s+|your\s+)*questions\b",
    re.IGNORECASE)

_EM_DASH_PATTERN = re.compile(
    r'\u2014|\u00b7|\u30fb|&mdash;|&#8212;|&#x2014;|&middot;|&#183;|&#xb7;',
    re.IGNORECASE)
_IDENTIFIER_ATTRIBUTE_PATTERN = re.compile(
    r'(\b(?:id|class|href|src|style|data-detail|data-detail-id|data-block|'
    r'data-fragment-index|data-goto)\s*=\s*)'
    r'(?:"[^"]*"|\'[^\']*\'|[^\s>]+)',
    re.IGNORECASE)

# Try to import yaml, fall back to manual parsing
try:
    import yaml
    HAS_YAML = True
except ImportError:
    HAS_YAML = False


class ArchifyBuildError(RuntimeError):
    """A :::archify block could not be built (missing/mispinned clone, bad spec, render failure)."""


class RemarpInputError(ValueError):
    """Invalid source or an ambiguous project/output identity."""


def _json_for_script(value) -> str:
    return json.dumps(value).replace('<', r'\u003c')


def _fence_open(line: str):
    match = re.match(r'^ {0,3}(`{3,}|~{3,})(.*)$', line)
    if match and match[1][0] == '`' and '`' in match[2]:
        return None
    return match


def _fence_close(line: str, fence: str) -> bool:
    return bool(re.fullmatch(r' {0,3}' + re.escape(fence[0]) +
                            '{' + str(len(fence)) + r',}\s*', line))


def _mask_code_fences(text: str) -> Tuple[str, Dict[str, str]]:
    """Protect complete fenced literals before processing Remarp directives."""
    lines = text.splitlines(keepends=True)
    output, literals = [], {}
    prefix = '__REMARP_LITERAL_'
    while prefix in text:
        prefix += '_'
    i = 0
    while i < len(lines):
        opener = _fence_open(lines[i].rstrip('\r\n'))
        if not opener:
            output.append(lines[i])
            i += 1
            continue
        start = i
        fence = opener.group(1)
        i += 1
        while i < len(lines):
            closing = _fence_close(lines[i].rstrip('\r\n'), fence)
            i += 1
            if closing:
                break
        token = f'{prefix}{len(literals)}__'
        literals[token] = ''.join(lines[start:i])
        output.append(token + '\n')
    return ''.join(output), literals


def _restore_literals(text: str, literals: Dict[str, str]) -> str:
    for token, content in literals.items():
        text = text.replace(token, content.rstrip('\n'))
    return text


def _mask_code_spans(text: str) -> Tuple[str, List[str]]:
    """Protect inline code spans while applying other inline rules."""
    spans: List[str] = []

    def mask_line(line: str) -> str:
        runs = list(re.finditer(r'`+', line))
        if not runs:
            return line
        output = []
        pos = 0
        run_idx = 0
        while run_idx < len(runs):
            opener = runs[run_idx]
            closer_idx = next(
                (idx for idx in range(run_idx + 1, len(runs))
                 if len(runs[idx].group(0)) == len(opener.group(0))),
                None)
            if closer_idx is None:
                break
            closer = runs[closer_idx]
            output.append(line[pos:opener.start()])
            token = f'\x00CS{len(spans)}\x00'
            spans.append(line[opener.end():closer.start()])
            output.append(token)
            pos = closer.end()
            run_idx = closer_idx + 1
        output.append(line[pos:])
        return ''.join(output)

    masked = ''.join(mask_line(line) for line in text.splitlines(keepends=True))
    return masked, spans


def _restore_code_spans(text: str, spans: List[str]) -> str:
    """Restore protected inline code spans as HTML code elements."""
    for idx, content in enumerate(spans):
        text = text.replace(
            f'\x00CS{idx}\x00',
            f'<code>{html.escape(content, quote=False)}</code>')
    return text


def _mask_authored_copy(text: str) -> str:
    """Remove non-visible literals and identifiers before copy linting."""
    text, _fences = _mask_code_fences(text)
    text, _spans = _mask_code_spans(text)
    text = re.sub(r'https?://\S+', '', text)
    text = re.sub(
        r'<(?:code|pre)\b[^>]*>.*?</(?:code|pre)\s*>',
        '', text, flags=re.IGNORECASE | re.DOTALL)
    text = re.sub(r'<!--.*?-->', '', text, flags=re.DOTALL)
    return _IDENTIFIER_ATTRIBUTE_PATTERN.sub(r'\1""', text)


def _unescape_quoted(value: str) -> str:
    """Unescape quotes and backslashes accepted by quoted Remarp values."""
    return re.sub(r'\\(["\\])', r'\1', value)


def _derive_block_title(config: Dict[str, Any], source: str, fallback: str) -> str:
    """Choose a block title from local frontmatter, first H1, or filename."""
    title = config.get('title') if isinstance(config, dict) else None
    if title not in (None, ''):
        return str(title)
    masked, _literals = _mask_code_fences(source)
    heading = re.search(r'^#(?!#)\s+(.+?)\s*$', masked, re.MULTILINE)
    return heading.group(1).strip() if heading else fallback


def _configured_block_title(config: Dict[str, Any], block_name: str) -> Optional[str]:
    """Return the title for a named entry in the frontmatter blocks list."""
    blocks = config.get('blocks', []) if isinstance(config, dict) else []
    if not isinstance(blocks, list):
        return None
    for block in blocks:
        if not isinstance(block, dict) or block.get('name') != block_name:
            continue
        title = block.get('title')
        if title not in (None, ''):
            return str(title)
    return None


def _remove_remarp_blocks(text: str, block_types) -> str:
    """Remove selected colon-fenced Remarp blocks, including their bodies."""
    selected = {str(block_type).lower() for block_type in block_types}
    output: List[str] = []
    skipped_colons: List[int] = []
    skipped_lines: List[str] = []
    opener = re.compile(r'^(:{3,})\s*([\w][\w-]*)(?:\s.*)?$')
    closer = re.compile(r'^(:{3,})\s*$')

    for line in text.splitlines(keepends=True):
        stripped = line.rstrip('\r\n')
        open_match = opener.match(stripped)
        close_match = closer.match(stripped)

        if skipped_colons:
            skipped_lines.append(line)
            if close_match and len(close_match.group(1)) == skipped_colons[-1]:
                skipped_colons.pop()
                if not skipped_colons:
                    skipped_lines.clear()
            elif open_match:
                skipped_colons.append(len(open_match.group(1)))
            continue

        if open_match and open_match.group(2).lower() in selected:
            skipped_colons.append(len(open_match.group(1)))
            skipped_lines.append(line)
            continue
        output.append(line)

    if skipped_colons:
        output.extend(skipped_lines)

    return ''.join(output)


def _detail_plain_text(markdown: str) -> str:
    """Convert detail Markdown to one searchable text line per source line."""
    output = []
    fence = None
    for source_line in markdown.replace('\r\n', '\n').replace('\r', '\n').split('\n'):
        if fence is None:
            opening = _fence_open(source_line)
            if opening:
                fence = opening[1]
                continue
        elif _fence_close(source_line, fence):
            fence = None
            continue
        line = source_line.strip()
        if not line:
            continue
        if fence is not None:
            output.append(line)
            continue
        line, code_spans = _mask_code_spans(line)
        if re.match(r'^\|.*\|$', line):
            cells = [cell.strip() for cell in line.strip('|').split('|')]
            if all(re.fullmatch(r'[-:]+', cell) for cell in cells):
                continue
            line = ' | '.join(cells)
        list_prefix = ''
        marker = re.match(r'^([-*]|\d+\.)\s+(.+)$', line)
        if marker:
            list_prefix = '- ' if marker.group(1) in ('-', '*') else marker.group(1) + ' '
            line = marker.group(2)
        line = re.sub(r'!\[([^\]]*)\]\([^)]+\)', r'\1', line)
        line = re.sub(r'\[([^\]]+)\]\([^)]+\)', r'\1', line)
        line = re.sub(r'[*_~]+', '', line)
        line = re.sub(r'`+([^`]+)`+', r'\1', line)
        line = re.sub(r'<[^>]+>', '', line)
        line = html.unescape(line)
        for idx, content in enumerate(code_spans):
            line = line.replace(f'\x00CS{idx}\x00', content)
        output.append(list_prefix + line.strip())
    return '\n'.join(output)


def _discover_sources(directory: Path) -> Dict[str, Path]:
    """Canonical discovery shared by build, sync, validation and issue listing."""
    sources = {}
    for path in sorted(directory.glob('*.md')):
        if path.name.startswith('_'):
            continue
        if not (path.name.endswith('.remarp.md') or
                RemarpProjectBuilder._is_remarp_file(path)):
            continue
        name = path.name[:-10] if path.name.endswith('.remarp.md') else path.stem
        if name in sources:
            raise RemarpInputError(f'Duplicate block name "{name}": {sources[name]} and {path}')
        if name in ('index', 'toc', 'common'):
            raise RemarpInputError(f'Reserved block name "{name}" in {path}')
        sources[name] = path
    return sources


# Named themes (`theme.name:`) live outside the deck and outside this repository.
# Only these entries are copied: a theme folder may also hold private sources
# (templates, notes) that must never reach a published deck.
_THEME_NAME_RE = re.compile(r'[a-z][a-z0-9-]*')
_THEME_ENTRIES = ('theme-override.css', 'theme-manifest.json', 'images', 'fonts')
_THEME_DECK_DEFAULTS = ('size', 'ratio', 'fit')


# Themes shipped with this skill (and with every package of it).
_BUNDLED_THEMES = Path(__file__).resolve().parent.parent / 'themes'


def _theme_library_roots() -> List[Path]:
    """Search order: REMARP_THEME_PATH entries, bundled themes, ~/remarp-themes.

    Bundled themes come before the home folder so that an older local folder of
    the same name cannot silently replace the one this compiler was built for.
    """
    entries = os.environ.get('REMARP_THEME_PATH', '').split(os.pathsep)
    roots = [Path(e.strip()).expanduser() for e in entries if e.strip()]
    roots += [_BUNDLED_THEMES, Path.home() / 'remarp-themes']
    return roots


def _refuse_theme_links(theme: Path) -> None:
    """A link inside a theme could copy any readable file into a published deck.

    The theme folder itself may be a link; nothing it contains may be.
    """
    for entry in _THEME_ENTRIES:
        top = theme / entry
        inside = top.rglob('*') if top.is_dir() and not top.is_symlink() else ()
        for path in (top, *inside):
            if path.is_symlink():
                raise RemarpInputError(f'Theme contains a symbolic link: {path}. Copy the file instead.')


def _theme_image(theme: Path, key: str, value: Any) -> str:
    """Deck-relative URL of a manifest image; the name ends up in HTML and CSS."""
    if (not isinstance(value, str) or not re.fullmatch(r'[A-Za-z0-9_][A-Za-z0-9._-]*', value)
            or not (theme / 'images' / value).is_file()):
        raise RemarpInputError(
            f'theme-manifest.json {key} {value!r} must name a file in images/ '
            'using letters, digits, ".", "_" or "-"')
    return f'./common/pptx-theme/images/{value}'


def _find_named_theme(name: Any) -> Path:
    if not isinstance(name, str) or not _THEME_NAME_RE.fullmatch(name):
        raise RemarpInputError(
            f'theme.name {name!r} is not a theme name: use lowercase letters, digits and '
            'hyphens, starting with a letter. For a folder path use theme.source.')
    searched = [root / name for root in _theme_library_roots()]
    for candidate in searched:
        if (candidate / 'theme-override.css').is_file():
            return candidate
    raise RemarpInputError(
        f'theme.name "{name}" not found. A theme is a folder with theme-override.css. '
        'Searched: ' + ', '.join(str(c) for c in searched)
        + '. Set REMARP_THEME_PATH to the folder that holds your themes.')


def _deck_theme_class(config: Dict[str, Any]) -> str:
    """Classes for the deck root from theme.mode/theme.dark and theme.preset."""
    theme_cfg = config.get('theme', {})
    if not isinstance(theme_cfg, dict):
        theme_cfg = {}
    # Theme mode: token theme is light by default; opt into dark via
    # `theme.mode: dark` (or `theme.dark: true`).
    mode = str(theme_cfg.get('mode', '') or config.get('mode', '')).strip().lower()
    dark_raw = theme_cfg.get('dark', config.get('dark', False))
    if isinstance(dark_raw, bool):
        dark = dark_raw
    else:  # tolerate YAML strings like "false"/"0"/"no"
        dark = str(dark_raw).strip().lower() in ('true', '1', 'yes', 'dark')
    classes = ' theme-dark' if (mode == 'dark' or dark) else ''
    # Theme preset: `theme.preset: paper` adds `preset-paper` (opt-in looks in
    # theme.css; unknown names pass through for a deck-local stylesheet).
    preset = str(theme_cfg.get('preset', '') or config.get('preset', '')).strip().lower()
    if preset and re.match(r'^[a-z][a-z0-9-]*$', preset):
        classes += f' preset-{preset}'
    return classes


# Signals that a :::html block shows an order (flow diagram or steps), which is
# what progressive reveal is for. A plain card grid has none of them.
_ORDERED_HTML_RE = re.compile(
    r"""class\s*=\s*["'][^"']*\b(?:flow|steps?|timeline|pipeline|sequence|process|arrow)\b"""
    r'|<ol\b|<marker\b|marker-end'
    r'|>\s*(?:→|➜|➔|⇒|⟶|▶|↓|&rarr;|&darr;|&#8594;|&#x2192;)\s*<',
    re.IGNORECASE)
_STEP_LABEL_RE = re.compile(r'>\s*(?:step\s*\d+|\d+\s*단계)', re.IGNORECASE)


def _is_ordered_html(block: str) -> bool:
    return bool(_ORDERED_HTML_RE.search(block)) or len(_STEP_LABEL_RE.findall(block)) >= 2


# Lazy-loaded handle to the sibling archify_icons.py module (ADR-020). Loaded
# by file path via importlib, never via `sys.path.insert` + bare `import` —
# this module is imported from other places and run from arbitrary cwds, so a
# bare import would only work when cwd/sys.path happened to contain scripts/.
_ARCHIFY_ICONS = None


def _load_archify_icons():
    """Lazy-load the sibling archify_icons module by path (cwd-independent)."""
    global _ARCHIFY_ICONS
    if _ARCHIFY_ICONS is not None:
        return _ARCHIFY_ICONS
    module_path = Path(__file__).resolve().with_name('archify_icons.py')
    spec = importlib.util.spec_from_file_location('archify_icons', module_path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    _ARCHIFY_ICONS = module
    return _ARCHIFY_ICONS


# Slide fit modes exposed to the framework via `data-fit` (`@fit:` directive or
# frontmatter `fit:` default). Callers check membership in FIT_MODES.
FIT_MODES = ('auto', 'shrink', 'off')


# `@hidden: true` marks a slide the audience skips during sequential navigation
# (data-hidden="true"); it stays reachable via sidebar, overview, search, #hash.
_HIDDEN_TRUE = ('true', 'yes', 'on', '1')
_HIDDEN_FALSE = ('false', 'no', 'off', '0')


def _is_hidden(value) -> bool:
    """True when a raw `@hidden` directive value requests a hidden slide."""
    return str(value).strip().lower() in _HIDDEN_TRUE


def _normalize_fit(value) -> str:
    """Normalize a raw `fit` value to a lowercase string mode.

    PyYAML parses `fit: off` as boolean False (and `on` as True), so booleans
    map to 'off'/'auto'. None/empty -> ''. Anything else is stripped and lowered;
    callers decide validity by membership in FIT_MODES.
    """
    if value is False:
        return 'off'
    if value is True:
        return 'auto'
    if value is None:
        return ''
    text = str(value).strip().lower()
    return text


# AWS service name to icon filename mapping
ICON_NAME_MAP = {
    # --- Compute ---
    'Lambda': 'Arch_AWS-Lambda_48.svg',
    'EC2': 'Arch_Amazon-EC2_48.svg',
    'ECS': 'Arch_Amazon-Elastic-Container-Service_48.svg',
    'EKS': 'Arch_Amazon-Elastic-Kubernetes-Service_48.svg',
    'Fargate': 'Arch_AWS-Fargate_48.svg',
    'Lightsail': 'Arch_Amazon-Lightsail_48.svg',
    'Batch': 'Arch_AWS-Batch_48.svg',
    'App-Runner': 'Arch_AWS-App-Runner_48.svg',
    # --- Containers ---
    'ECR': 'Arch_Amazon-Elastic-Container-Registry_48.svg',
    'App-Mesh': 'Arch_AWS-App-Mesh_48.svg',
    # --- Storage ---
    'S3': 'Arch_Amazon-Simple-Storage-Service_48.svg',
    'EFS': 'Arch_Amazon-EFS_48.svg',
    'EBS': 'Arch_Amazon-Elastic-Block-Store_48.svg',
    'FSx': 'Arch_Amazon-FSx_48.svg',
    # --- Database ---
    'DynamoDB': 'Arch_Amazon-DynamoDB_48.svg',
    'RDS': 'Arch_Amazon-RDS_48.svg',
    'Aurora': 'Arch_Amazon-Aurora_48.svg',
    'ElastiCache': 'Arch_Amazon-ElastiCache_48.svg',
    'Redshift': 'Arch_Amazon-Redshift_48.svg',
    'Neptune': 'Arch_Amazon-Neptune_48.svg',
    # --- Networking ---
    # Service icon (services category) — the group icon
    # Virtual-private-cloud-VPC_32.svg lives in groups/ and is not copyable
    # from the services path bare labels resolve to.
    'VPC': 'Arch_Amazon-Virtual-Private-Cloud_48.svg',
    'CloudFront': 'Arch_Amazon-CloudFront_48.svg',
    'Route53': 'Arch_Amazon-Route-53_48.svg',
    'ALB': 'Arch_Elastic-Load-Balancing_48.svg',
    'API-Gateway': 'Arch_Amazon-API-Gateway_48.svg',
    'Transit-Gateway': 'Arch_AWS-Transit-Gateway_48.svg',
    'Direct-Connect': 'Arch_AWS-Direct-Connect_48.svg',
    'PrivateLink': 'Arch_AWS-PrivateLink_48.svg',
    'Global-Accelerator': 'Arch_AWS-Global-Accelerator_48.svg',
    # --- App Integration ---
    'SQS': 'Arch_Amazon-Simple-Queue-Service_48.svg',
    'SNS': 'Arch_Amazon-Simple-Notification-Service_48.svg',
    'EventBridge': 'Arch_Amazon-EventBridge_48.svg',
    'StepFunctions': 'Arch_AWS-Step-Functions_48.svg',
    'AppSync': 'Arch_AWS-AppSync_48.svg',
    'MQ': 'Arch_Amazon-MQ_48.svg',
    # --- AI/ML ---
    'Bedrock': 'Arch_Amazon-Bedrock_48.svg',
    'SageMaker': 'Arch_Amazon-SageMaker_48.svg',
    'Comprehend': 'Arch_Amazon-Comprehend_48.svg',
    'Rekognition': 'Arch_Amazon-Rekognition_48.svg',
    'Lex': 'Arch_Amazon-Lex_48.svg',
    # --- Security ---
    'IAM': 'Arch_AWS-Identity-and-Access-Management_48.svg',
    'KMS': 'Arch_AWS-Key-Management-Service_48.svg',
    'Cognito': 'Arch_Amazon-Cognito_48.svg',
    'WAF': 'Arch_AWS-WAF_48.svg',
    'Shield': 'Arch_AWS-Shield_48.svg',
    'Secrets-Manager': 'Arch_AWS-Secrets-Manager_48.svg',
    'GuardDuty': 'Arch_Amazon-GuardDuty_48.svg',
    'Inspector': 'Arch_Amazon-Inspector_48.svg',
    'Security-Hub': 'Arch_AWS-Security-Hub_48.svg',
    'Certificate-Manager': 'Arch_AWS-Certificate-Manager_48.svg',
    # --- Management & Monitoring ---
    'CloudWatch': 'Arch_Amazon-CloudWatch_48.svg',
    'CloudTrail': 'Arch_AWS-CloudTrail_48.svg',
    'CloudFormation': 'Arch_AWS-CloudFormation_48.svg',
    'Config': 'Arch_AWS-Config_48.svg',
    'Systems-Manager': 'Arch_AWS-Systems-Manager_48.svg',
    'X-Ray': 'Arch_AWS-X-Ray_48.svg',
    'Organizations': 'Arch_AWS-Organizations_48.svg',
    'Control-Tower': 'Arch_AWS-Control-Tower_48.svg',
    'DevOps-Guru': 'Arch_Amazon-DevOps-Guru_48.svg',
    'CloudWatch-Logs': 'Arch_Amazon-CloudWatch_48.svg',
    'Health': 'Arch_AWS-Health-Dashboard_48.svg',
    'Lookout-for-Metrics': 'Arch_Amazon-Lookout-for-Metrics_48.svg',
    'Step-Functions': 'Arch_AWS-Step-Functions_48.svg',
    # --- Analytics ---
    'Kinesis': 'Arch_Amazon-Kinesis_48.svg',
    'Athena': 'Arch_Amazon-Athena_48.svg',
    'OpenSearch': 'Arch_Amazon-OpenSearch-Service_48.svg',
    'Glue': 'Arch_AWS-Glue_48.svg',
    'QuickSight': 'Arch_Amazon-QuickSight_48.svg',
    'EMR': 'Arch_Amazon-EMR_48.svg',
    # --- Developer Tools ---
    'CodePipeline': 'Arch_AWS-CodePipeline_48.svg',
    'CodeBuild': 'Arch_AWS-CodeBuild_48.svg',
    'CodeDeploy': 'Arch_AWS-CodeDeploy_48.svg',
    'CodeCommit': 'Arch_AWS-CodeCommit_48.svg',
    # --- Other ---
    'Amplify': 'Arch_AWS-Amplify_48.svg',
    'AppConfig': 'Arch_AWS-AppConfig_48.svg',
}


def _bundled_icon_filenames(category: str = '') -> set:
    """Icon filenames shipped in the skill bundle, per category (cached).

    Categories mirror the ./common/aws-icons/<category>/ output layout that
    _copy_referenced_icons copies from (services/groups/categories/resources/
    others). Pass '' for the union of all categories. Used by validation to
    fail loudly on canvas icon names that resolve to a file that does not
    exist in the category it will be copied from (otherwise they silently
    render as bare labels). Empty set when no icon bundle is present.
    """
    cache = getattr(_bundled_icon_filenames, '_cache', None)
    if cache is None:
        skill_dir = Path(__file__).parent.parent
        icons_root = skill_dir / 'icons'
        if not icons_root.is_dir():
            icons_root = skill_dir / 'assets' / 'aws-icons'
        category_dirs = {
            'services': 'Architecture-Service-Icons_07312025',
            'groups': 'Architecture-Group-Icons_07312025',
            'categories': 'Category-Icons_07312025',
            'resources': 'Resource-Icons_07312025',
            'others': 'others',
        }
        cache = {'': set()}
        for cat, subdir in category_dirs.items():
            base = icons_root / subdir
            names = set()
            if base.is_dir():
                names = {p.name for p in base.rglob('*')
                         if p.suffix.lower() in ('.svg', '.png')}
            cache[cat] = names
            cache[''] |= names
        _bundled_icon_filenames._cache = cache
    # Unknown category → empty set, so callers skip validation instead of
    # falling back to the union (which the copy step does not use).
    return cache.get(category or '', set())


class SlideType(Enum):
    """Supported slide types."""
    COVER = 'cover'
    TITLE = 'title'
    CONTENT = 'content'
    COMPARE = 'compare'
    TABS = 'tabs'
    CANVAS = 'canvas'
    QUIZ = 'quiz'
    CODE = 'code'
    CHECKLIST = 'checklist'
    STEPS = 'steps'
    TIMELINE = 'timeline'
    SLIDER = 'slider'
    CARDS = 'cards'
    THANKYOU = 'thankyou'
    AGENDA = 'agenda'
    IFRAME = 'iframe'


@dataclass
class Fragment:
    """Represents a click fragment."""
    content: str
    order: int = 0
    animation: str = 'fade-in'


@dataclass
class Note:
    """Represents speaker notes with optional cues."""
    content: str
    timing: Optional[str] = None
    cues: List[Dict[str, str]] = field(default_factory=list)


@dataclass
class CanvasElement:
    """Represents a canvas DSL element."""
    element_type: str  # box, circle, arrow, icon, group, text
    params: Dict[str, Any] = field(default_factory=dict)


@dataclass
class Slide:
    """Represents a parsed slide."""
    slide_type: SlideType
    content: str
    directives: Dict[str, str] = field(default_factory=dict)
    notes: Optional[Note] = None
    fragments: List[Fragment] = field(default_factory=list)
    columns: List[Tuple[str, str]] = field(default_factory=list)  # (side, content)
    canvas_elements: List[CanvasElement] = field(default_factory=list)
    params: Dict[str, Any] = field(default_factory=dict)
    index: int = 0
    css_overrides: Dict[str, Dict[str, str]] = field(default_factory=dict)
    references: List[Tuple[str, str]] = field(default_factory=list)
    html_blocks: List[str] = field(default_factory=list)
    script_blocks: List[str] = field(default_factory=list)
    tab_blocks: List['ParsedBlock'] = field(default_factory=list)
    issues: List[str] = field(default_factory=list)
    archify_blocks: List[Dict[str, Any]] = field(default_factory=list)
    details: List[Dict[str, str]] = field(default_factory=list)
    detail_errors: List[str] = field(default_factory=list)
    authored_copy_parts: List[str] = field(default_factory=list)
    raw_source: str = ''
    source_index: Optional[int] = None


@dataclass
class ParsedBlock:
    """Represents a ::: block extracted by the stack-based parser.

    Nested blocks are stored in ``children`` so the outer block's
    ``content`` only contains text and placeholder markers
    (``<!-- __CHILD:N__ -->``) where children were removed.
    """
    block_type: str                                       # e.g. 'left', 'click', 'canvas'
    args: str = ''                                        # text after the block type
    content: str = ''                                     # inner text (children replaced by markers)
    raw_content: str = ''                                 # inner text with original nested blocks
    children: List['ParsedBlock'] = field(default_factory=list)


def parse_yaml_simple(text: str) -> Dict[str, Any]:
    """Simple YAML parser for frontmatter when PyYAML is not available."""
    result = {}
    lines = text.strip().split('\n')
    current_key = None
    current_indent = 0
    stack = [result]

    for line in lines:
        if not line.strip() or line.strip().startswith('#'):
            continue

        # Calculate indent
        indent = len(line) - len(line.lstrip())
        stripped = line.strip()

        # Handle key: value
        if ':' in stripped:
            key_part, _, value_part = stripped.partition(':')
            key = key_part.strip()
            value = value_part.strip()

            if value:
                # Simple value
                if value.startswith('"') and value.endswith('"'):
                    value = value[1:-1]
                elif value.startswith("'") and value.endswith("'"):
                    value = value[1:-1]
                elif value.lower() == 'true':
                    value = True
                elif value.lower() == 'false':
                    value = False
                elif value.isdigit():
                    value = int(value)
                result[key] = value
            else:
                # Nested structure
                result[key] = {}
                current_key = key

    return result


class RemarpParser:
    """Parser for Remarp-style markdown files."""

    # Directive patterns
    DIRECTIVE_PATTERN = re.compile(r'^@([\w-]+):\s*(.+)$', re.MULTILINE)
    FRAGMENT_INLINE_PATTERN = re.compile(r'\{\.click(?:\s+(\w+)=([^\s}]+))*\}')
    FRAGMENT_BLOCK_PATTERN = re.compile(r':::\s*click(?:\s+(\w+)=([^\s\n]+))*\n(.*?)\n:::', re.DOTALL)
    COLUMN_PATTERN = re.compile(r':::\s*(left|right|col|cell)\n(.*?)\n:::', re.DOTALL)
    NOTES_PATTERN = re.compile(r':::\s*notes\n(.*?)\n:::', re.DOTALL)
    CANVAS_PATTERN = re.compile(r':::\s*canvas(?:\s+id=([^\s\n]+))?\n(.*?)\n:::', re.DOTALL)
    CSS_PATTERN = re.compile(r':::\s*css\s*\n(.*?)\n:::', re.DOTALL)
    HTML_BLOCK_PATTERN = re.compile(r':::\s*html\s*\n(.*?)\n:::', re.DOTALL)
    SCRIPT_BLOCK_PATTERN = re.compile(r':::\s*script\s*\n(.*?)\n:::', re.DOTALL)
    TIMING_PATTERN = re.compile(r'\{timing:\s*([^}]+)\}')
    CUE_PATTERN = re.compile(r'\{cue:\s*([^}]+)\}')

    # Legacy patterns (Marp compatibility)
    LEGACY_TYPE_PATTERN = re.compile(r'<!--\s*type:\s*([^,>]+)(?:,\s*(.+?))?\s*-->')
    LEGACY_NOTES_PATTERN = re.compile(r'<!--\s*notes:\s*(.*?)\s*-->', re.DOTALL)
    LEGACY_BLOCK_PATTERN = re.compile(r'<!--\s*block:\s*(\w+)\s*-->')

    def __init__(self, md_content: str):
        self.md_content = md_content.replace('\r\n', '\n').replace('\r', '\n')
        self.frontmatter: Dict[str, Any] = {}
        self.slides: List[Slide] = []
        self.blocks: Dict[str, List[Slide]] = {}

    def parse(self) -> Tuple[Dict[str, Any], Dict[str, List[Slide]]]:
        """Parse the entire document."""
        self.frontmatter = self.parse_frontmatter()
        self.frontmatter = self._normalize_marp_directives(self.frontmatter)
        content = self._strip_frontmatter()
        raw_slides = self._split_slides(content)

        current_block = 'default'
        slide_index = 0

        for raw_slide in raw_slides:
            raw_slide = raw_slide.strip()
            if not raw_slide:
                continue

            # Legacy block markers inside code examples are also literals.
            raw_slide, literals = _mask_code_fences(raw_slide)
            block_match = self.LEGACY_BLOCK_PATTERN.search(raw_slide)
            if block_match:
                current_block = block_match.group(1)
                raw_slide = self.LEGACY_BLOCK_PATTERN.sub('', raw_slide).strip()
                if not raw_slide:
                    continue

            raw_slide = _restore_literals(raw_slide, literals)
            slide = self._parse_slide(raw_slide, slide_index)
            if slide:
                if current_block not in self.blocks:
                    self.blocks[current_block] = []
                self.blocks[current_block].append(slide)
                slide_index += 1

        return self.frontmatter, self.blocks

    def parse_frontmatter(self) -> Dict[str, Any]:
        """Extract YAML frontmatter (supports remarp: true and marp: true)."""
        match = re.match(r'^---\s*\n(.*?)\n---', self.md_content, re.DOTALL)
        if match:
            yaml_content = match.group(1)
            if HAS_YAML:
                try:
                    result = yaml.safe_load(yaml_content) or {}
                except yaml.YAMLError as exc:
                    raise RemarpInputError(f'Invalid YAML frontmatter: {exc}') from exc
                if not isinstance(result, dict):
                    raise RemarpInputError('Frontmatter must be a YAML mapping')
                return result
            else:
                if re.search(r'^[ \t]+\S|^[^#\n]+:\s*[{\[]', yaml_content, re.MULTILINE):
                    raise RemarpInputError('Nested YAML requires PyYAML; install it with python3 -m pip install pyyaml')
                return parse_yaml_simple(yaml_content)
        return {}

    @staticmethod
    def _normalize_marp_directives(fm: Dict[str, Any]) -> Dict[str, Any]:
        """Lift top-level Marp directives into Remarp nested structure."""
        theme = fm.get('theme', {})
        if isinstance(theme, str):
            theme = {'source': theme}
        if not isinstance(theme, dict):
            raise RemarpInputError('theme must be a mapping or a source path')

        # footer: "text" → theme.footer
        if 'footer' in fm and 'footer' not in theme:
            theme['footer'] = fm.pop('footer')
        elif 'footer' in fm:
            fm.pop('footer')

        # paginate: bool → theme.pagination
        if 'paginate' in fm and 'pagination' not in theme:
            theme['pagination'] = fm.pop('paginate')
        elif 'paginate' in fm:
            fm.pop('paginate')

        # backgroundColor / backgroundImage → _global_background
        if 'backgroundColor' in fm:
            fm['_global_background'] = fm.pop('backgroundColor')
        if 'backgroundImage' in fm:
            bg = fm.pop('backgroundImage')
            fm['_global_background'] = bg if bg.startswith('url(') else f'url({bg})'

        # header → _header
        if 'header' in fm:
            fm['_header'] = fm.pop('header')

        # color → _global_color
        if 'color' in fm:
            fm['_global_color'] = fm.pop('color')

        if theme:
            fm['theme'] = theme
        return fm

    def _strip_frontmatter(self) -> str:
        """Remove frontmatter from content."""
        return re.sub(r'^---\s*\n.*?\n---\s*\n?', '', self.md_content, count=1, flags=re.DOTALL)

    def _split_slides(self, content: str) -> List[str]:
        """Split content by --- delimiter (slide separator).

        Filters out empty slides and comment-only slides that result from
        agents generating per-slide frontmatter blocks (---\\n@type:...\\n---).
        """
        masked, literals = _mask_code_fences(content)
        raw = re.split(r'\n---[ \t]*\n', masked)
        cleaned = []
        for slide in raw:
            slide = slide.strip()
            # Skip empty slides or comment-only slides
            stripped = re.sub(r'<!--.*?-->', '', slide, flags=re.DOTALL).strip()
            if not stripped:
                continue
            cleaned.append(_restore_literals(slide, literals))
        return cleaned

    def _parse_slide(self, md_text: str, index: int) -> Optional[Slide]:
        """Parse a single slide."""
        if not md_text.strip():
            return None

        raw_source = md_text
        md_text, literals = _mask_code_fences(md_text)

        # Parse directives
        directives = self.parse_directives(md_text)
        md_text = self.DIRECTIVE_PATTERN.sub('', md_text)

        # Strip residual leading --- lines left by per-slide frontmatter blocks
        md_text = re.sub(r'^---\s*\n', '', md_text)

        # Extract issues (<!-- issue: ... -->)
        issues: List[str] = re.findall(r'<!--\s*issue:\s*(.+?)\s*-->', md_text)
        md_text = re.sub(r'<!--\s*issue:\s*.+?\s*-->\n?', '', md_text)

        # Parse notes (new style)
        notes = self.parse_notes(md_text)
        md_text = self.NOTES_PATTERN.sub('', md_text)

        # Parse legacy notes
        if not notes:
            notes = self.parse_legacy_notes(md_text)
            md_text = self.LEGACY_NOTES_PATTERN.sub('', md_text)

        # ── Stack-based block extraction (handles nesting properly) ──
        # Extracts ALL ::: blocks at once with Pandoc-style colon counting.
        # Replaces the old sequential regex extraction.
        md_text, all_blocks = self.parse_all_blocks_stack(md_text)

        def restore_block(block):
            block.content = _restore_literals(block.content, literals)
            block.raw_content = _restore_literals(block.raw_content, literals)
            for child in block.children:
                restore_block(child)

        for blocks_of_type in all_blocks.values():
            for block in blocks_of_type:
                restore_block(block)
        if notes:
            notes.content = _restore_literals(notes.content, literals)

        authored_copy_parts = [
            re.sub(r'<!-- __BLOCK:[\w-]+:\d+__ -->', '', md_text)
        ]

        def collect_authored_copy(block):
            if block.block_type in ('css', 'script', 'prompt', 'detail'):
                return
            if block.block_type == 'tab' and block.args:
                authored_copy_parts.append(block.args)
            own_content = re.sub(r'<!-- __CHILD:\d+__ -->', '', block.content)
            if own_content.strip():
                authored_copy_parts.append(own_content)
            for child in block.children:
                collect_authored_copy(child)

        for blocks_of_type in all_blocks.values():
            for block in blocks_of_type:
                collect_authored_copy(block)

        # -- Distribute extracted blocks to their handlers --

        detail_errors: List[str] = []
        details: List[Dict[str, str]] = []
        detail_arg = re.compile(
            r'^([A-Za-z0-9_-]+)\s+"((?:[^"\\]|\\.)*)"\s*$')
        for blk in all_blocks.get('detail', []):
            match = detail_arg.match(blk.args)
            if not match:
                detail_errors.append('Invalid detail block declaration')
                continue
            detail_id = match.group(1)
            title = _unescape_quoted(match.group(2))
            body_lines = blk.content.split('\n')
            tip = ''
            if body_lines and re.match(r'^tip:\s*', body_lines[0]):
                tip = re.sub(r'^tip:\s*', '', body_lines.pop(0)).strip()
                while body_lines and not body_lines[0].strip():
                    body_lines.pop(0)
            details.append({
                'id': detail_id,
                'title': title,
                'tip': tip,
                'body': '\n'.join(body_lines).strip(),
            })

        def find_nested_detail(block):
            for child in block.children:
                if child.block_type == 'detail':
                    detail_errors.append('Detail blocks must be top-level')
                find_nested_detail(child)

        for blocks_of_type in all_blocks.values():
            for block in blocks_of_type:
                find_nested_detail(block)

        # Fragments (:::click)
        fragments: List[Fragment] = []
        frag_counter = 0
        for blk in all_blocks.get('click', []):
            attrs: Dict[str, str] = {}
            for m in re.finditer(r'(\w+)=([^\s]+)', blk.args):
                attrs[m.group(1)] = m.group(2)
            order = int(attrs.get('order', frag_counter))
            animation = attrs.get('animation', 'fade-in')
            fragments.append(Fragment(content=blk.content.strip(), order=order, animation=animation))
            frag_counter = max(frag_counter, order + 1)

        # HTML blocks
        html_blocks = [blk.content for blk in all_blocks.get('html', [])]

        # Columns (:::left / :::right / :::col / :::cell)
        # Content now properly preserves nested children via __CHILD:N__
        # markers which gen_column_layout will process.
        columns: List[Tuple[str, str]] = []
        for btype in ('left', 'right', 'col', 'cell'):
            for blk in all_blocks.get(btype, []):
                # Re-expand nested :::click children as fragment markers
                col_content = blk.content
                for ci, child in enumerate(blk.children):
                    if child.block_type == 'click':
                        c_attrs: Dict[str, str] = {}
                        for m in re.finditer(r'(\w+)=([^\s]+)', child.args):
                            c_attrs[m.group(1)] = m.group(2)
                        c_anim = c_attrs.get('animation', 'fade-in')
                        c_order = int(c_attrs.get('order', str(frag_counter)))
                        frag_counter = max(frag_counter, c_order + 1)
                        marker = f'<!-- FRAG:{c_order}:{c_anim} -->\n{child.content.strip()}\n<!-- /FRAG -->'
                        col_content = col_content.replace(f'<!-- __CHILD:{ci}__ -->', marker)
                    elif child.block_type == 'html':
                        col_content = col_content.replace(
                            f'<!-- __CHILD:{ci}__ -->',
                            child.content)
                    else:
                        # Other nested block types (canvas, tab, script, css, etc.)
                        # — render as raw content to avoid leaving placeholder markers
                        col_content = col_content.replace(
                            f'<!-- __CHILD:{ci}__ -->',
                            child.raw_content if child.raw_content else child.content)
                columns.append((btype, col_content))

        # CSS overrides
        css_overrides: Dict[str, Dict[str, str]] = {}
        for blk in all_blocks.get('css', []):
            css_overrides.update(self.parse_css_overrides(f':::css\n{blk.content}\n:::'))

        # Script blocks
        script_blocks = [blk.content for blk in all_blocks.get('script', [])]

        # Canvas DSL
        canvas_elements: List[CanvasElement] = []
        canvas_id: Optional[str] = None
        for blk in all_blocks.get('canvas', []):
            if blk.args:
                # Parse canvas id from args: "id=flow-1" or just "flow-1"
                id_match = re.match(r'(?:id=)?(\S+)', blk.args)
                if id_match:
                    canvas_id = id_match.group(1)
            canvas_elements, canvas_id_parsed = self.parse_canvas_dsl(
                f':::canvas{" " + blk.args if blk.args else ""}\n{blk.content}\n:::')
            if canvas_id_parsed:
                canvas_id = canvas_id_parsed

        # Archify blocks (:::archify) — parsed here, rendered at build time
        # (RemarpHTMLGenerator._render_archify_block, ADR-020).
        archify_blocks: List[Dict[str, Any]] = []
        for blk in all_blocks.get('archify', []):
            attrs: Dict[str, str] = {}
            for m in re.finditer(r'(\w+)=(\S+)', blk.args):
                attrs[m.group(1)] = m.group(2)
            archify_blocks.append({
                'id': attrs.get('id'),
                'icons': attrs.get('icons'),
                'height': attrs.get('height', '100%'),
                'raw': blk.content.strip(),
            })

        # Tab blocks (:::tab "Title") — now supported as inner blocks
        tab_blocks = all_blocks.get('tab', [])

        # Prompt blocks — remove from md flow (already removed by stack parser)

        # ── Inject fragment markers for remaining :::click placeholders ──
        # (top-level click blocks were extracted; re-inject as markers)
        for i, blk in enumerate(all_blocks.get('click', [])):
            attrs_dict: Dict[str, str] = {}
            for m in re.finditer(r'(\w+)=([^\s]+)', blk.args):
                attrs_dict[m.group(1)] = m.group(2)
            anim = attrs_dict.get('animation', 'fade-in')
            order_str = attrs_dict.get('order', str(i))
            marker = f'<!-- FRAG:{order_str}:{anim} -->\n{blk.content.strip()}\n<!-- /FRAG -->'
            md_text = md_text.replace(f'<!-- __BLOCK:click:{i}__ -->', marker)

        # Re-inject HTML block placeholders (position-preserving)
        for i, blk in enumerate(all_blocks.get('html', [])):
            md_text = md_text.replace(
                f'<!-- __BLOCK:html:{i}__ -->',
                f'<!-- __HTML_BLOCK_{i}__ -->')

        # Re-inject archify block placeholders (position-preserving)
        for i, blk in enumerate(all_blocks.get('archify', [])):
            md_text = md_text.replace(
                f'<!-- __BLOCK:archify:{i}__ -->',
                f'<!-- __ARCHIFY_BLOCK_{i}__ -->')

        md_text, nested_literals = _mask_code_fences(md_text)
        literals.update(nested_literals)

        # Extract {.reference}[text](url) patterns
        REFERENCE_PATTERN = re.compile(r'\{\.reference\}\[([^\]]+)\]\(([^)]+)\)')
        references = REFERENCE_PATTERN.findall(md_text)
        md_text = REFERENCE_PATTERN.sub('', md_text)

        # Detail labels are visible text, not checkbox or quiz syntax.
        type_text = re.sub(
            r'\[([^\]]+)\]\{tip="(?:[^"\\]|\\.)*"\}',
            r'\1', md_text)
        type_text = re.sub(
            r'\[([^\]]+)\]\{detail=[A-Za-z0-9_-]+\}',
            r'\1', type_text)

        # Detect slide type
        slide_type = self.detect_slide_type(type_text, directives, canvas_elements)
        if (slide_type == SlideType.TITLE and not directives.get('type')
                and not self.LEGACY_TYPE_PATTERN.search(md_text)
                and any(token in md_text for token in literals)):
            slide_type = SlideType.CONTENT

        # Parse legacy type params
        params = self._parse_legacy_params(md_text)
        md_text = self.LEGACY_TYPE_PATTERN.sub('', md_text)

        # Add canvas id if present
        if canvas_id:
            params['canvas_id'] = canvas_id
        elif 'canvas-id' in directives:
            params['canvas_id'] = directives['canvas-id']

        # Parse @ref directives
        ref_matches = re.findall(r'@ref\s+"([^"]+)"\s+"([^"]+)"', md_text)
        if ref_matches:
            directives['refs'] = json.dumps([{'url': m[0], 'label': m[1]} for m in ref_matches])

        return Slide(
            slide_type=slide_type,
            content=_restore_literals(md_text.strip(), literals),
            directives=directives,
            notes=notes,
            fragments=fragments,
            columns=columns,
            canvas_elements=canvas_elements,
            params=params,
            index=index,
            source_index=index,
            css_overrides=css_overrides,
            references=references,
            html_blocks=html_blocks,
            script_blocks=script_blocks,
            tab_blocks=tab_blocks,
            issues=issues,
            archify_blocks=archify_blocks,
            details=details,
            detail_errors=detail_errors,
            authored_copy_parts=authored_copy_parts,
            raw_source=raw_source,
        )

    def parse_directives(self, md_text: str) -> Dict[str, str]:
        """Parse @directive: value lines."""
        directives = {}
        for match in self.DIRECTIVE_PATTERN.finditer(md_text):
            key = match.group(1).lower()
            value = match.group(2).strip()
            directives[key] = value
        return directives

    def parse_notes(self, md_text: str) -> Optional[Note]:
        """Parse :::notes blocks with {timing:} and {cue:} markers."""
        match = self.NOTES_PATTERN.search(md_text)
        if not match:
            return None

        notes_content = match.group(1)

        # Extract timing
        timing = None
        timing_match = self.TIMING_PATTERN.search(notes_content)
        if timing_match:
            timing = timing_match.group(1)
            notes_content = self.TIMING_PATTERN.sub('', notes_content)

        # Extract cues
        cues = []
        for cue_match in self.CUE_PATTERN.finditer(notes_content):
            cue_type = cue_match.group(1)
            cues.append({'type': cue_type})
        notes_content = self.CUE_PATTERN.sub('', notes_content)

        return Note(
            content=notes_content.strip(),
            timing=timing,
            cues=cues
        )

    def parse_legacy_notes(self, md_text: str) -> Optional[Note]:
        """Parse <!-- notes: ... --> comments (legacy Marp format)."""
        match = self.LEGACY_NOTES_PATTERN.search(md_text)
        if match:
            return Note(content=match.group(1).strip())
        return None

    def parse_fragments(self, md_text: str) -> List[Fragment]:
        """Parse {.click} inline + :::click blocks."""
        fragments = []
        order_counter = 0

        # Parse block fragments
        for match in self.FRAGMENT_BLOCK_PATTERN.finditer(md_text):
            attrs = {}
            content = match.group(3) if match.lastindex >= 3 else ''

            # Parse attributes from the opening tag
            attr_text = match.group(0).split('\n')[0]
            for attr_match in re.finditer(r'(\w+)=([^\s\n]+)', attr_text):
                attrs[attr_match.group(1)] = attr_match.group(2)

            order = int(attrs.get('order', order_counter))
            animation = attrs.get('animation', 'fade-in')

            fragments.append(Fragment(
                content=content.strip(),
                order=order,
                animation=animation
            ))
            order_counter = max(order_counter, order + 1)

        return fragments

    # ---- Stack-based block parser (Pandoc-style colon-count) ---------------
    #
    # Nesting uses increasing colon counts (3 = inner, 4 = outer, etc.):
    #
    #     ::::left               ← 4 colons: outer block
    #     Some content
    #     :::click               ← 3 colons: inner block
    #     Animated part
    #     :::                    ← 3 colons: closes :::click
    #     ::::                   ← 4 colons: closes ::::left
    #
    # For backward compatibility, classic flat ::: still works when there
    # is no nesting — the parser tracks colon counts and matches closers
    # to the nearest opener with the same count.

    _BLOCK_OPEN_RE = re.compile(r'^(:{3,})\s*([\w][\w-]*)(.*)$')
    _BLOCK_CLOSE_RE = re.compile(r'^(:{3,})\s*$')

    def parse_all_blocks_stack(self, md_text: str) -> Tuple[str, Dict[str, List[ParsedBlock]]]:
        """Stack-based parser that extracts **all** fenced blocks at once.

        Uses Pandoc-style colon counting for nesting: a ``::::left`` block
        (4 colons) is closed by ``::::`` (4 colons), while a nested
        ``:::click`` (3 colons) inside it is closed by ``:::`` (3 colons).

        For backward compatibility with flat (non-nested) content, a ``:::``
        closer also matches any ``:::`` opener of the same colon count.

        Returns ``(remaining_text, blocks_by_type)`` where *remaining_text*
        has every top-level block replaced by ``<!-- __BLOCK:type:N__ -->``
        and *blocks_by_type* maps each block type to a list of
        :class:`ParsedBlock` instances (children in ``block.children``).
        """
        lines = md_text.split('\n')
        # Stack entries: [colon_count, block_type, args, content_lines,
        #                  children, raw_lines]
        stack: List[List] = []
        blocks_by_type: Dict[str, List[ParsedBlock]] = {}
        output_lines: List[str] = []
        block_counter: Dict[str, int] = {}

        for line in lines:
            stripped = line.rstrip()
            close_match = self._BLOCK_CLOSE_RE.match(stripped)
            open_match = self._BLOCK_OPEN_RE.match(stripped)

            if close_match and stack:
                close_colons = len(close_match.group(1))
                # Find the nearest stack entry with matching colon count
                matched_idx = None
                for si in range(len(stack) - 1, -1, -1):
                    if stack[si][0] == close_colons:
                        matched_idx = si
                        break

                if matched_idx is not None:
                    # Pop everything from matched_idx upward (auto-close
                    # any unclosed inner blocks for tolerance)
                    popped: List[ParsedBlock] = []
                    while len(stack) > matched_idx:
                        cc, btype, bargs, content_lines, children, raw_lines = stack.pop()
                        block = ParsedBlock(
                            block_type=btype,
                            args=bargs,
                            content='\n'.join(content_lines),
                            raw_content='\n'.join(raw_lines),
                            children=children,
                        )
                        popped.append(block)

                    # popped[-1] is the matched block; everything else
                    # was auto-closed inner blocks → attach as children
                    target = popped[-1]
                    for orphan in reversed(popped[:-1]):
                        target.children.append(orphan)

                    if stack:
                        # Still inside an outer block: attach as child
                        parent_children = stack[-1][4]
                        child_idx = len(parent_children)
                        parent_children.append(target)
                        stack[-1][3].append(f'<!-- __CHILD:{child_idx}__ -->')
                        # Record raw lines for parent
                        opener_colons = ':' * close_colons
                        stack[-1][5].append(f'{opener_colons}{target.block_type} {target.args}'.rstrip())
                        stack[-1][5].extend(target.raw_content.split('\n') if target.raw_content else [])
                        stack[-1][5].append(opener_colons)
                    else:
                        # Top-level block
                        bt = target.block_type
                        idx = block_counter.get(bt, 0)
                        block_counter[bt] = idx + 1
                        blocks_by_type.setdefault(bt, []).append(target)
                        output_lines.append(f'<!-- __BLOCK:{bt}:{idx}__ -->')
                else:
                    # No matching opener — treat as plain text
                    if stack:
                        stack[-1][3].append(line)
                        stack[-1][5].append(line)
                    else:
                        output_lines.append(line)

            elif open_match and not close_match:
                # --- Open a new block ---
                colons = len(open_match.group(1))
                btype = open_match.group(2)
                bargs = (open_match.group(3) or '').strip()
                stack.append([colons, btype, bargs, [], [], []])

            elif stack:
                # --- Inside a block: collect content ---
                stack[-1][3].append(line)
                stack[-1][5].append(line)

            else:
                # --- Outside all blocks ---
                output_lines.append(line)

        # Unclosed blocks: dump back as plain text (error tolerance)
        while stack:
            cc, btype, bargs, content_lines, _children, _raw = stack.pop()
            output_lines.append(f'{":" * cc}{btype} {bargs}'.rstrip())
            output_lines.extend(content_lines)

        return '\n'.join(output_lines), blocks_by_type

    def parse_columns(self, md_text: str) -> List[Tuple[str, str]]:
        """Parse ::: left/right/col/cell blocks."""
        columns = []
        for match in self.COLUMN_PATTERN.finditer(md_text):
            side = match.group(1)
            content = match.group(2).strip()
            columns.append((side, content))
        return columns

    def parse_css_overrides(self, md_text: str) -> Dict[str, Dict[str, str]]:
        """Parse :::css blocks with <target> sections.

        Syntax:
            :::css
            <header>
              margin-bottom: 2rem
            </header>

            <left>
              width: 40%
            </left>

            <card:1>
              border-color: var(--accent)
            </card:1>

            <canvas:lambda>
              x: 150
              y: 80
            </canvas:lambda>
            :::

        Returns dict like {"header": {"margin-bottom": "2rem"}, "left": {"width": "40%"}, ...}
        """
        overrides = {}
        match = self.CSS_PATTERN.search(md_text)
        if not match:
            return overrides

        css_content = match.group(1)

        # Parse <target> ... </target> sections
        target_pattern = re.compile(r'<([^>]+)>\s*\n(.*?)\n\s*</\1>', re.DOTALL)
        for target_match in target_pattern.finditer(css_content):
            target = target_match.group(1).strip()
            props_text = target_match.group(2)

            props = {}
            for line in props_text.split('\n'):
                line = line.strip()
                if not line or line.startswith('#'):
                    continue
                if ':' in line:
                    key, _, value = line.partition(':')
                    props[key.strip()] = value.strip()

            if props:
                overrides[target] = props

        return overrides

    def parse_canvas_dsl(self, md_text: str) -> Tuple[List[CanvasElement], Optional[str]]:
        """Parse :::canvas blocks with declarative DSL."""
        elements = []
        canvas_id = None

        # Check for mermaid variant: :::canvas mermaid
        mermaid_match = re.search(
            r':::\s*canvas\s+mermaid\s*\n(.*?)\n:::', md_text, re.DOTALL
        )
        if mermaid_match:
            code = mermaid_match.group(1).strip()
            elements.append(CanvasElement('mermaid', {'code': code}))
            return elements, canvas_id

        # Check for prompt variant: :::canvas prompt or :::prompt (shorthand)
        # Agent should replace these with :::canvas js before final build
        prompt_match = re.search(
            r':::\s*(?:canvas\s+)?prompt\s*\n(.*?)\n:::', md_text, re.DOTALL
        )
        if prompt_match:
            prompt_text = prompt_match.group(1).strip()
            elements.append(CanvasElement('prompt', {'text': prompt_text}))
            return elements, canvas_id

        match = self.CANVAS_PATTERN.search(md_text)
        if not match:
            return elements, canvas_id

        if match.group(1):
            canvas_id = match.group(1)

        dsl_content = match.group(2)

        # Check for preset block
        preset_match = re.search(r'preset\s+(\S+)\s*\{(.*?)\}', dsl_content, re.DOTALL)
        if preset_match:
            preset_type = preset_match.group(1)
            preset_body = preset_match.group(2)
            config = self._parse_preset_body(preset_body)
            elements.append(CanvasElement('preset', {'type': preset_type, 'config': config}))
            return elements, canvas_id

        # Parse lines, handling indented continuation for animate-path
        lines = dsl_content.split('\n')
        i = 0
        while i < len(lines):
            line = lines[i].strip()
            if not line or line.startswith('#'):
                i += 1
                continue

            element = self._parse_canvas_line(line)
            if element:
                # Check for indented continuation lines (animate-path:)
                i += 1
                while i < len(lines) and lines[i].startswith('  '):
                    cont_line = lines[i].strip()
                    if cont_line.startswith('animate-path:'):
                        animate_path = self._parse_animate_path(cont_line)
                        if animate_path:
                            element.params['animate_path'] = animate_path
                    i += 1
                elements.append(element)
            else:
                i += 1

        return elements, canvas_id

    def _parse_animate_path(self, line: str) -> Optional[Dict[str, Any]]:
        """Parse animate-path: (x1,y1) -> (x2,y2) -> ... duration Xs ease-in-out"""
        # Extract the path part after 'animate-path:'
        path_part = line.replace('animate-path:', '').strip()

        # Parse points: (x,y) -> (x,y) -> ...
        points = []
        point_pattern = re.compile(r'\((\d+),(\d+)\)')
        for match in point_pattern.finditer(path_part):
            points.append((int(match.group(1)), int(match.group(2))))

        if not points:
            return None

        # Parse duration (e.g., "2s", "500ms")
        duration = '1s'
        duration_match = re.search(r'duration\s+(\d+(?:\.\d+)?(?:s|ms))', path_part)
        if duration_match:
            duration = duration_match.group(1)

        # Parse easing (e.g., "ease-in-out", "linear")
        easing = 'ease-in-out'
        easing_match = re.search(r'(ease(?:-in)?(?:-out)?|linear|ease-in-out)', path_part)
        if easing_match:
            easing = easing_match.group(1)

        return {
            'points': points,
            'duration': duration,
            'easing': easing
        }

    def _parse_preset_body(self, body: str) -> Dict[str, Any]:
        """Parse preset DSL body into structured config."""
        config = {'clusters': [], 'steps': []}
        current_cluster = None

        for line in body.strip().split('\n'):
            line = line.strip()
            if not line or line.startswith('#'):
                continue

            cluster_match = re.match(r'cluster\s+"([^"]+)"(?:\s+at\s+(\d+),(\d+))?', line)
            if cluster_match:
                current_cluster = {
                    'name': cluster_match.group(1),
                    'x': int(cluster_match.group(2)) if cluster_match.group(2) else 40,
                    'y': int(cluster_match.group(3)) if cluster_match.group(3) else 30,
                    'nodes': []
                }
                config['clusters'].append(current_cluster)
                continue

            node_match = re.match(r'node\s+"([^"]+)"\s+pods=(\d+)\s+max=(\d+)', line)
            if node_match and current_cluster is not None:
                current_cluster['nodes'].append({
                    'name': node_match.group(1),
                    'pods': int(node_match.group(2)),
                    'max': int(node_match.group(3))
                })
                continue

            step_match = re.match(r'step\s+(\d+)\s+(\S+)(?:\s+node=(\d+))?(?:\s+to=(\d+))?\s+"([^"]*)"', line)
            if step_match:
                config['steps'].append({
                    'step': int(step_match.group(1)),
                    'action': step_match.group(2),
                    'node': int(step_match.group(3)) if step_match.group(3) else 0,
                    'to': int(step_match.group(4)) if step_match.group(4) else None,
                    'label': step_match.group(5)
                })
                continue

        return config

    def _parse_canvas_line(self, line: str) -> Optional[CanvasElement]:
        """Parse a single canvas DSL line."""
        # icon id "service" at X,Y size S [step N] (remarp format)
        icon_remarp_match = re.match(
            r'icon\s+(\w+)\s+"([^"]+)"\s+at\s+(\d+),(\d+)\s+size\s+(\d+)(?:\s+step\s+(\d+))?',
            line
        )
        if icon_remarp_match:
            icon_id = icon_remarp_match.group(1)
            label = icon_remarp_match.group(2)
            src = label
            if '/' not in src and '.' not in src:
                filename = ICON_NAME_MAP.get(src, f'Arch_{src}_48.svg')
                src = f'./common/aws-icons/services/{filename}'
            size = int(icon_remarp_match.group(5))
            return CanvasElement('icon', {
                'id': icon_id,
                'label': label,
                'src': src,
                'x': int(icon_remarp_match.group(3)),
                'y': int(icon_remarp_match.group(4)),
                'width': size,
                'height': size,
                'step': int(icon_remarp_match.group(6)) if icon_remarp_match.group(6) else None
            })

        # box id "label" at X,Y size W,H color #HEX [step N] (remarp format)
        box_remarp_match = re.match(
            r'box\s+(\w+)\s+"([^"]+)"\s+at\s+(\d+),(\d+)\s+size\s+(\d+),(\d+)\s+color\s+([#\w]+)(?:\s+step\s+(\d+))?',
            line
        )
        if box_remarp_match:
            return CanvasElement('box', {
                'id': box_remarp_match.group(1),
                'label': box_remarp_match.group(2),
                'x': int(box_remarp_match.group(3)),
                'y': int(box_remarp_match.group(4)),
                'width': int(box_remarp_match.group(5)),
                'height': int(box_remarp_match.group(6)),
                'color': box_remarp_match.group(7),
                'step': int(box_remarp_match.group(8)) if box_remarp_match.group(8) else None
            })

        # arrow from-id -> to-id "label" [color #HEX] [style dashed|dotted] [step N] (remarp format)
        arrow_remarp_match = re.match(
            r'arrow\s+(\w+)\s*->\s*(\w+)\s+"([^"]*)"(?:\s+color\s+([#\w]+))?(?:\s+style\s+(\w+))?(?:\s+step\s+(\d+))?',
            line
        )
        if arrow_remarp_match:
            return CanvasElement('arrow', {
                'from_id': arrow_remarp_match.group(1),
                'to_id': arrow_remarp_match.group(2),
                'label': arrow_remarp_match.group(3),
                'color': arrow_remarp_match.group(4) or 'accent',
                'dashed': arrow_remarp_match.group(5) in ('dashed', 'dotted') if arrow_remarp_match.group(5) else False,
                'step': int(arrow_remarp_match.group(6)) if arrow_remarp_match.group(6) else None
            })

        # group "label" containing id1, id2, ... [color #HEX] [step N] (remarp format)
        group_remarp_match = re.match(
            r'group\s+"([^"]+)"\s+containing\s+([\w,\s]+?)(?:\s+color\s+([#\w]+))?(?:\s+step\s+(\d+))?$',
            line
        )
        if group_remarp_match:
            members = [m.strip() for m in group_remarp_match.group(2).split(',')]
            return CanvasElement('group', {
                'name': group_remarp_match.group(1),
                'members': members,
                'color': group_remarp_match.group(3) or '#232F3E',
                'step': int(group_remarp_match.group(4)) if group_remarp_match.group(4) else None
            })

        # box "Label" at X,Y size WxH [color=COLOR]
        box_match = re.match(
            r'box\s+"([^"]+)"\s+at\s+(\d+),(\d+)\s+size\s+(\d+)x(\d+)(?:\s+color=(\w+))?',
            line
        )
        if box_match:
            return CanvasElement('box', {
                'label': box_match.group(1),
                'x': int(box_match.group(2)),
                'y': int(box_match.group(3)),
                'width': int(box_match.group(4)),
                'height': int(box_match.group(5)),
                'color': box_match.group(6) or 'accent'
            })

        # circle "Label" at X,Y radius R [color=COLOR]
        circle_match = re.match(
            r'circle\s+"([^"]+)"\s+at\s+(\d+),(\d+)\s+radius\s+(\d+)(?:\s+color=(\w+))?',
            line
        )
        if circle_match:
            return CanvasElement('circle', {
                'label': circle_match.group(1),
                'x': int(circle_match.group(2)),
                'y': int(circle_match.group(3)),
                'radius': int(circle_match.group(4)),
                'color': circle_match.group(5) or 'accent'
            })

        # arrow from "A" to "B" [color=C] [dashed] [animate=TYPE]
        arrow_match = re.match(
            r'arrow\s+from\s+"([^"]+)"\s+to\s+"([^"]+)"(?:\s+color=(\w+))?(?:\s+(dashed))?(?:\s+animate=(\w+))?',
            line
        )
        if arrow_match:
            return CanvasElement('arrow', {
                'from': arrow_match.group(1),
                'to': arrow_match.group(2),
                'color': arrow_match.group(3) or 'accent',
                'dashed': arrow_match.group(4) == 'dashed',
                'animate': arrow_match.group(5)
            })

        # arrow from X1,Y1 to X2,Y2 [color=C] [dashed] [animate=TYPE]
        arrow_coords_match = re.match(
            r'arrow\s+from\s+(\d+),(\d+)\s+to\s+(\d+),(\d+)(?:\s+color=(\w+))?(?:\s+(dashed))?(?:\s+animate=(\w+))?',
            line
        )
        if arrow_coords_match:
            return CanvasElement('arrow', {
                'x1': int(arrow_coords_match.group(1)),
                'y1': int(arrow_coords_match.group(2)),
                'x2': int(arrow_coords_match.group(3)),
                'y2': int(arrow_coords_match.group(4)),
                'color': arrow_coords_match.group(5) or 'accent',
                'dashed': arrow_coords_match.group(6) == 'dashed',
                'animate': arrow_coords_match.group(7)
            })

        # text "Label" at X,Y [size=S] [color=C]
        text_match = re.match(
            r'text\s+"([^"]+)"\s+at\s+(\d+),(\d+)(?:\s+size=(\d+))?(?:\s+color=(\w+))?',
            line
        )
        if text_match:
            return CanvasElement('text', {
                'text': text_match.group(1),
                'x': int(text_match.group(2)),
                'y': int(text_match.group(3)),
                'size': int(text_match.group(4)) if text_match.group(4) else 14,
                'color': text_match.group(5) or 'textPri'
            })

        # icon "name-or-path" at X,Y size N or NxN
        icon_match = re.match(
            r'icon\s+"([^"]+)"\s+at\s+(\d+),(\d+)\s+size\s+(\d+)(?:x(\d+))?',
            line
        )
        if icon_match:
            label = icon_match.group(1)
            src = label
            # Map short service names to icon filenames
            if '/' not in src and '.' not in src:
                filename = ICON_NAME_MAP.get(src, f'Arch_{src}_48.svg')
                src = f'./common/aws-icons/services/{filename}'
            width = int(icon_match.group(4))
            height = int(icon_match.group(5)) if icon_match.group(5) else width
            return CanvasElement('icon', {
                'label': label,
                'src': src,
                'x': int(icon_match.group(2)),
                'y': int(icon_match.group(3)),
                'width': width,
                'height': height
            })

        # step N: action description
        step_match = re.match(r'step\s+(\d+):\s*(.+)', line)
        if step_match:
            return CanvasElement('step', {
                'step': int(step_match.group(1)),
                'action': step_match.group(2)
            })

        # animate "element" [type=TYPE] [delay=D] [duration=D]
        animate_match = re.match(
            r'animate\s+"([^"]+)"(?:\s+type=(\w+))?(?:\s+delay=(\d+))?(?:\s+duration=(\d+))?',
            line
        )
        if animate_match:
            return CanvasElement('animate', {
                'target': animate_match.group(1),
                'type': animate_match.group(2) or 'fade',
                'delay': int(animate_match.group(3)) if animate_match.group(3) else 0,
                'duration': int(animate_match.group(4)) if animate_match.group(4) else 500
            })

        # group "name" { ... }
        group_match = re.match(r'group\s+"([^"]+)"', line)
        if group_match:
            return CanvasElement('group', {
                'name': group_match.group(1)
            })

        # --- Compact positional formats (no keywords like 'at', 'size', 'color') ---

        # size W H (canvas setting)
        size_match = re.match(r'size\s+(\d+)\s+(\d+)$', line)
        if size_match:
            return CanvasElement('size', {
                'width': int(size_match.group(1)),
                'height': int(size_match.group(2))
            })

        # bg #HEX (canvas background setting)
        bg_match = re.match(r'bg\s+([#\w]+)$', line)
        if bg_match:
            return CanvasElement('bg', {
                'color': bg_match.group(1)
            })

        # Compact box: box "label" X,Y W,H #color [step N]
        box_compact_match = re.match(
            r'box\s+"([^"]+)"\s+(\d+),(\d+)\s+(\d+),(\d+)\s+([#\w]+)(?:\s+step\s+(\d+))?',
            line
        )
        if box_compact_match:
            return CanvasElement('box', {
                'label': box_compact_match.group(1),
                'x': int(box_compact_match.group(2)),
                'y': int(box_compact_match.group(3)),
                'width': int(box_compact_match.group(4)),
                'height': int(box_compact_match.group(5)),
                'color': box_compact_match.group(6),
                'step': int(box_compact_match.group(7)) if box_compact_match.group(7) else None
            })

        # Compact text: text "label" X,Y size [#color] [step N]
        text_compact_match = re.match(
            r'text\s+"([^"]+)"\s+(\d+),(\d+)\s+(\d+)(?:\s+(#[\w]+))?(?:\s+step\s+(\d+))?',
            line
        )
        if text_compact_match:
            return CanvasElement('text', {
                'text': text_compact_match.group(1),
                'x': int(text_compact_match.group(2)),
                'y': int(text_compact_match.group(3)),
                'size': int(text_compact_match.group(4)),
                'color': text_compact_match.group(5) or 'textPri',
                'step': int(text_compact_match.group(6)) if text_compact_match.group(6) else None
            })

        # Compact arrow: arrow X1,Y1 -> X2,Y2 [step N]
        arrow_compact_match = re.match(
            r'arrow\s+(\d+),(\d+)\s*->\s*(\d+),(\d+)(?:\s+step\s+(\d+))?',
            line
        )
        if arrow_compact_match:
            return CanvasElement('arrow', {
                'x1': int(arrow_compact_match.group(1)),
                'y1': int(arrow_compact_match.group(2)),
                'x2': int(arrow_compact_match.group(3)),
                'y2': int(arrow_compact_match.group(4)),
                'color': 'accent',
                'dashed': False,
                'step': int(arrow_compact_match.group(5)) if arrow_compact_match.group(5) else None
            })

        return None

    def detect_slide_type(self, md: str, directives: Dict[str, str],
                          canvas_elements: List[CanvasElement]) -> SlideType:
        """Auto-detect slide type from content patterns and directives."""
        # Canvas elements present → always CANVAS (override @type: content)
        if canvas_elements:
            explicit_type = directives.get('type', '').lower()
            # Only honor explicit non-content types that aren't canvas
            if explicit_type and explicit_type != 'content' and explicit_type != 'canvas':
                try:
                    return SlideType(explicit_type)
                except ValueError:
                    pass
            return SlideType.CANVAS

        # Check explicit @type directive
        if 'type' in directives:
            type_str = directives['type'].lower()
            try:
                return SlideType(type_str)
            except ValueError:
                pass

        # Check explicit <!-- type: --> comment
        type_match = self.LEGACY_TYPE_PATTERN.search(md)
        if type_match:
            type_str = type_match.group(1).strip().lower()
            try:
                return SlideType(type_str)
            except ValueError:
                pass

        # Check for quiz (checkboxes)
        if re.search(r'\[[ x]\]', md):
            return SlideType.QUIZ

        # Check for title slide (single h1 at start, few lines)
        lines = md.strip().split('\n')
        # A block placeholder comment is real content, not decoration: without this an
        # archify/html-only slide falls under the `<= 4 lines` TITLE heuristic below and
        # the title generator discards the marker (measured: the diagram silently vanishes).
        _KEEP_MARKERS = ('__HTML_BLOCK_', '__ARCHIFY_BLOCK_')
        non_empty_lines = [l for l in lines if l.strip()
                           and not (l.strip().startswith('<!--')
                                    and not any(k in l for k in _KEEP_MARKERS))
                           and not l.strip().startswith('@')]
        if non_empty_lines and non_empty_lines[0].startswith('# '):
            h1_count = sum(1 for l in non_empty_lines if l.startswith('# '))
            if h1_count == 1 and len(non_empty_lines) <= 4:
                return SlideType.TITLE

        # Check for compare (multiple h3 sections) — exclude FRAG blocks
        md_no_frag = re.sub(r'<!-- FRAG:.*?/FRAG -->', '', md, flags=re.DOTALL)
        h3_matches = re.findall(r'^###\s+', md_no_frag, re.MULTILINE)
        if len(h3_matches) >= 2:
            return SlideType.COMPARE

        # Check for explicit steps type (must come before timeline auto-detect)
        if directives.get('type') == 'steps':
            return SlideType.STEPS

        # Check for timeline (numbered steps) — exclude content inside ::: and FRAG blocks.
        # Do NOT auto-detect as timeline when numbered items have indented sub-items
        # (sub-bullets indicate richer content that needs full list rendering).
        md_outside_blocks = re.sub(r':::\s*\w+.*?:::', '', md, flags=re.DOTALL)
        md_outside_blocks = re.sub(r'<!-- FRAG:.*?/FRAG -->', '', md_outside_blocks, flags=re.DOTALL)
        numbered_steps = re.findall(r'^\d+\.\s+', md_outside_blocks, re.MULTILINE)
        has_sub_items = bool(re.search(r'^\d+\.\s+.*\n\s{2,}[-*]\s', md_outside_blocks, re.MULTILINE))
        if len(numbered_steps) >= 3 and not has_sub_items:
            return SlideType.TIMELINE

        # Check for checklist
        if re.search(r'^[-*]\s+', md, re.MULTILINE) and 'checklist' in md.lower():
            return SlideType.CHECKLIST

        # Check for code blocks
        if re.search(r'```\w*\n', md):
            return SlideType.CODE

        return SlideType.CONTENT

    def _parse_legacy_params(self, md_text: str) -> Dict[str, Any]:
        """Parse params from <!-- type: X, key: val --> comments."""
        params = {}
        match = self.LEGACY_TYPE_PATTERN.search(md_text)
        if match and match.group(2):
            param_str = match.group(2)
            for param in param_str.split(','):
                if ':' in param:
                    key, value = param.split(':', 1)
                    params[key.strip()] = value.strip()
        return params


# Escape-out focus-return script for :::archify iframes (ADR-020, PoC's deferred
# "click-in / Escape-out focus return" item). Emitted ONCE per built page via the
# existing deferred_canvas_scripts channel, guarded by window.__archifyEscapeWired
# so a duplicate injection across block files (merged-index build) is a no-op.
# Best-effort: cross-origin contentWindow access throws — swallow it, the deck's
# own keyboard handler still works either way.
_ARCHIFY_FOCUS_RETURN_JS = """
if (!window.__archifyEscapeWired) {
  window.__archifyEscapeWired = true;
  try {
    document.querySelectorAll('iframe.archify-diagram').forEach(function (f) {
      f.addEventListener('load', function () {
        try {
          f.contentWindow.addEventListener('keydown', function (ev) {
            if (ev.key !== 'Escape') return;
            try {
              var doc = f.contentDocument || f.contentWindow.document;
              if (doc && doc.activeElement && doc.activeElement.blur) {
                doc.activeElement.blur();
              }
            } catch (e) {}
            try { window.parent.focus(); } catch (e) {}
            try { window.parent.document.body.focus(); } catch (e) {}
          });
        } catch (e) {
          // Cross-origin frame — the deck's own handler still works.
        }
      });
    });
  } catch (e) {}
}
"""


class RemarpHTMLGenerator:
    """Generator for reactive-presentation HTML from parsed Remarp slides."""

    CUE_ICONS = {
        'demo': '🎬',
        'question': '❓',
        'pause': '⏸️',
        'highlight': '⭐',
        'warning': '⚠️',
        'tip': '💡',
        'time': '⏱️',
        'action': '🎯'
    }

    # Fragment patterns (same as RemarpParser for column processing)
    FRAGMENT_BLOCK_PATTERN = re.compile(r':::\s*click(?:\s+(\w+)=([^\s\n]+))*\n(.*?)\n:::', re.DOTALL)

    def __init__(self, theme_dir: Optional[str] = None, lang: str = 'ko',
                 output_dir: Optional[str] = None):
        self.theme_dir = theme_dir
        self.lang = lang
        self.output_dir = Path(output_dir) if output_dir else None
        self.quiz_counter = 0
        self.canvas_counter = 0
        self.deferred_canvas_scripts: List[str] = []
        # Archify (ADR-020): source dir/name for resolving relative spec paths
        # and default-id disambiguation across per-block-file builds; renders
        # already emitted this run (avoids re-rendering when the merged index
        # build reuses a block file's slides); focus-return script guard.
        self.archify_source_dir: Optional[str] = None
        self.archify_source_name: str = ''
        # block_id -> spec fingerprint (raw block content). A dict, not a
        # set: a repeat of the SAME block is a cache hit, but two different
        # blocks landing on one id must fail loudly instead of the second
        # silently reusing the first diagram's iframe.
        self._archify_rendered: Dict[str, str] = {}
        self._archify_focus_wired = False
        # Deck-wide fit default from frontmatter `fit:`; '' means unset.
        # Per-slide `@fit:` overrides it in slide_to_html.
        self.default_fit = ''
        # Cover image a named theme supplies when the slide sets no @background.
        self.cover_background = ''
        self.block_key = ''
        self.block_title = ''
        self._detail_tips: Dict[str, str] = {}

    @staticmethod
    def _strip_block_prefix(title: str) -> str:
        """Remove 'Block N:' prefix from title if present."""
        import re
        return re.sub(r'^Block\s+\d+\s*:\s*', '', title)

    def generate_block(self, block_name: str, slides: List[Slide],
                       config: Dict[str, Any], source_file: str = '') -> str:
        """Generate complete HTML file for one block."""
        title = config.get('title', block_name)
        if not self.block_key:
            self.block_key = block_name
        if not self.block_title:
            self.block_title = str(config.get('title') or block_name)

        # Find block-specific title from blocks config
        blocks_config = config.get('blocks', [])
        for block in blocks_config:
            if isinstance(block, str):
                if block == block_name:
                    break
            elif isinstance(block, dict) and block.get('name') == block_name:
                title = block.get('title', title)
                break

        title = self._strip_block_prefix(title)

        # Deck-wide fit default from frontmatter (invalid values are ignored here;
        # validate_presentation reports them as INVALID_FIT).
        fm_fit = _normalize_fit(config.get('fit'))
        self.default_fit = fm_fit if fm_fit in FIT_MODES else ''
        self.cover_background = config.get('_cover_background', '')

        # Track mermaid usage and generate slides
        slides_html_list = []
        has_mermaid = False
        for slide in slides:
            slide_html = self.slide_to_html(slide)

            # Check for mermaid elements
            for elem in slide.canvas_elements:
                if elem.element_type == 'mermaid':
                    has_mermaid = True

            # Inject refs data attribute
            refs = slide.directives.get('refs', '')
            if refs:
                slide_html = slide_html.replace('<div class="slide"', f'<div class="slide" data-refs=\'{refs}\'', 1)

            slides_html_list.append(slide_html)

        slides_html = '\n\n'.join(slides_html_list)

        # Set mermaid flag in config
        if has_mermaid:
            config['_has_mermaid'] = True

        # Build notes dict
        notes_dict = {}
        for slide in slides:
            if slide.notes:
                notes_dict[slide.index] = slide.notes

        # Collect :::script blocks from all slides
        slide_script_blocks = []
        for slide in slides:
            for script_block in slide.script_blocks:
                slide_script_blocks.append(f'(function(){{\n{script_block}\n}})();')

        # Merge with canvas scripts for injection
        all_scripts = list(self.deferred_canvas_scripts or [])
        all_scripts.extend(slide_script_blocks)

        return self.wrap_html(title, slides_html, notes_dict, config,
                              canvas_scripts=all_scripts,
                              source_file=source_file, block_name=block_name)

    def slide_to_html(self, slide: Slide) -> str:
        """Convert parsed slide to HTML based on type."""
        self._detail_tips = {
            detail['id']: detail['tip'] or detail['title']
            for detail in slide.details
        }
        if slide.slide_type == SlideType.COVER:
            html = self._gen_cover_slide(slide)
        elif slide.slide_type == SlideType.TITLE:
            html = self._gen_title_slide(slide)
        elif slide.slide_type == SlideType.COMPARE:
            html = self._gen_compare_slide(slide)
        elif slide.slide_type == SlideType.TABS:
            html = self._gen_tabs_slide(slide)
        elif slide.slide_type == SlideType.CANVAS:
            html = self._gen_canvas_slide(slide)
        elif slide.slide_type == SlideType.QUIZ:
            html = self._gen_quiz_slide(slide)
        elif slide.slide_type == SlideType.CODE:
            html = self._gen_code_slide(slide)
        elif slide.slide_type == SlideType.CHECKLIST:
            html = self._gen_checklist_slide(slide)
        elif slide.slide_type == SlideType.STEPS:
            html = self._gen_steps_slide(slide)
        elif slide.slide_type == SlideType.TIMELINE:
            html = self._gen_timeline_slide(slide)
        elif slide.slide_type == SlideType.SLIDER:
            html = self._gen_slider_slide(slide)
        elif slide.slide_type == SlideType.CARDS:
            html = self._gen_cards_slide(slide)
        elif slide.slide_type == SlideType.THANKYOU:
            html = self._gen_thankyou_slide(slide)
        elif slide.slide_type == SlideType.AGENDA:
            html = self._gen_agenda_slide(slide)
        elif slide.slide_type == SlideType.IFRAME:
            html = self._gen_iframe_slide(slide)
        else:
            html = self._gen_content_slide(slide)

        # Post-process: add data-remarp-id + optional per-slide theme class to the slide div.
        # `@theme: dark|light` lets any slide opt into the dark/light token scope; cover
        # slides default to dark (white text on a dark gradient). This enables a mostly-light
        # deck to intersperse dark cover/section/emphasis slides (light:dark mix), with the
        # framework swapping to the light/white logo on dark slides (logoDarkSrc).
        _theme_dir = str(slide.directives.get('theme', '')).strip().lower()
        if slide.slide_type == SlideType.COVER and _theme_dir != 'light':
            _theme_dir = _theme_dir or 'dark'
        _theme_cls = f' theme-{_theme_dir}' if _theme_dir in ('dark', 'light') else ''
        # `@fit: auto|shrink|off` wins over the frontmatter `fit:` default; invalid
        # values emit nothing (validation reports them separately).
        # An invalid per-slide value (INVALID_FIT) falls back to the deck default.
        _fit_mode = _normalize_fit(slide.directives.get('fit'))
        if _fit_mode not in FIT_MODES:
            _fit_mode = self.default_fit
        _fit_attr = f' data-fit="{_fit_mode}"' if _fit_mode in FIT_MODES else ''
        _hidden_attr = ' data-hidden="true"' if _is_hidden(slide.directives.get('hidden', '')) else ''
        _block_attr = ''
        if self.block_key:
            _block_attr = (
                f' data-block="{_html_escape(self.block_key, quote=True)}"'
                f' data-block-title="{_html_escape(self.block_title, quote=True)}"')
        # Match the first slide div whether or not it carries extra classes
        # (e.g. `slide title-slide`), preserving them while prepending the theme class.
        html = re.sub(
            r'<div class="slide([^"]*)"',
            lambda m: (
                f'<div class="slide{_theme_cls}{m.group(1)}"'
                f' data-remarp-id="s{slide.index}"{_fit_attr}{_hidden_attr}{_block_attr}'),
            html, count=1)

        # Code examples remain literal even during HTML fragment post-processing.
        code_literals = {}
        prefix = '__REMARP_PRE_'
        while prefix in html:
            prefix += '_'

        def protect_pre(match):
            token = f'{prefix}{len(code_literals)}__'
            code_literals[token] = match.group(0)
            return token

        html = re.sub(r'<div class="code-block">.*?</div>|<pre\b[^>]*>.*?</pre>',
                      protect_pre, html, flags=re.DOTALL)
        html = self.gen_fragment_wrappers(html, slide.fragments)
        html = _restore_literals(html, code_literals)

        # Append reference links if present
        if slide.references:
            ref_html = self._gen_references_html(slide)
            # Insert before the closing </div> of the outermost slide div
            last_close = html.rfind('</div>')
            if last_close != -1:
                html = html[:last_close] + ref_html + '\n' + html[last_close:]

        if slide.details:
            sections = []
            for detail in slide.details:
                body_html = self._parse_body_content(detail['body'].split('\n'))
                sections.append(
                    '<section'
                    f' data-detail-id="{_html_escape(detail["id"], quote=True)}"'
                    f' data-title="{_html_escape(detail["title"], quote=True)}"'
                    f' data-text="{_html_escape(_detail_plain_text(detail["body"]), quote=True)}">'
                    f'{body_html}</section>')
            store = '<div class="rp-detail-store" hidden>' + ''.join(sections) + '</div>'
            last_close = html.rfind('</div>')
            if last_close != -1:
                html = html[:last_close] + store + '\n' + html[last_close:]

        # Append CSS overrides style tag if present
        css_style = self._gen_css_overrides(slide)
        if css_style:
            html = html + '\n' + css_style

        # Replace HTML block placeholders with raw HTML
        for idx, html_block in enumerate(slide.html_blocks):
            html = html.replace(f'<!-- __HTML_BLOCK_{idx}__ -->', html_block)

        # Replace archify block placeholders with the rendered iframe (ADR-020)
        for idx, blk in enumerate(slide.archify_blocks):
            archify_html = self._render_archify_block(slide, idx, blk)
            html = html.replace(f'<!-- __ARCHIFY_BLOCK_{idx}__ -->', archify_html)

        # Normalize asset paths in restored HTML blocks (../common/ → ./common/)
        html = re.sub(r'\.\./common/', './common/', html)

        return html

    def _archify_block_id(self, slide: Slide, idx: int, blk: Dict[str, Any]) -> str:
        """Resolve the stable id for one :::archify block.

        Explicit `id=` wins outright (it becomes both a filename and a URL
        path, so it must be a bare slug). Otherwise the default folds in the
        source .md stem: `_build_merged_index` constructs a NEW generator per
        block .md file, so slide numbering restarts at 0 for every file, and
        a bare `archify-<n>` default would make two different diagrams in a
        multi-block deck collide on the same `archify/archify-1.html` output
        file. Explicit `id=` is still the recommended, collision-proof form.
        """
        explicit_id = blk.get('id')
        if explicit_id:
            if not re.match(r'^[A-Za-z0-9_-]+$', explicit_id):
                raise ArchifyBuildError(
                    f":::archify id={explicit_id!r} is not a valid id — it becomes a "
                    "filename and a URL path, so it must match ^[A-Za-z0-9_-]+$")
            return explicit_id
        # A second unnamed block on the same slide must not collide with the
        # first (same derived id would silently alias it to the first diagram
        # via the render cache) — fold the block index in past the first.
        suffix = f'-{idx + 1}' if idx else ''
        source_index = slide.source_index if slide.source_index is not None else slide.index
        if self.archify_source_name:
            stem = re.sub(r'[^A-Za-z0-9_-]', '-', self.archify_source_name)
            return f'archify-{stem}-{source_index + 1}{suffix}'
        return f'archify-{source_index + 1}{suffix}'

    def _render_archify_block(self, slide: Slide, idx: int, blk: Dict[str, Any]) -> str:
        """Render one :::archify block to an icon-injected HTML file and
        return the iframe markup that embeds it (ADR-020)."""
        block_id = self._archify_block_id(slide, idx, blk)

        # Skip re-render when the same generator has already produced this
        # block (a merged-index build and a per-block build can both touch
        # the same source slides within one run) — but only for the SAME
        # content: a different block resolving to an already-used id (e.g.
        # two blocks given the same explicit id=) is an authoring error.
        fingerprint = blk['raw']
        if block_id in self._archify_rendered:
            if self._archify_rendered[block_id] == fingerprint:
                return self._archify_iframe_html(block_id, blk)
            raise ArchifyBuildError(
                f":::archify id={block_id!r} is used by two different blocks — each "
                "block needs its own id (the id becomes the rendered filename, so a "
                "duplicate would silently show the first diagram twice)")

        raw = blk['raw']
        source_dir = self.archify_source_dir or os.getcwd()
        if raw.lstrip().startswith('{'):
            try:
                spec = json.loads(raw)
            except json.JSONDecodeError as e:
                raise ArchifyBuildError(
                    f":::archify id={block_id!r} has invalid inline JSON: {e}")
        else:
            spec_path = os.path.join(source_dir, raw)
            try:
                with open(spec_path, encoding='utf-8') as fh:
                    spec_text = fh.read()
            except OSError as e:
                raise ArchifyBuildError(
                    f":::archify id={block_id!r} references spec file {spec_path!r} "
                    f"which could not be read: {e}")
            try:
                spec = json.loads(spec_text)
            except json.JSONDecodeError as e:
                raise ArchifyBuildError(
                    f":::archify id={block_id!r} spec file {spec_path!r} is not valid JSON: {e}")

        # Archify's architecture schema requires "components"; remarp's own
        # validate accepts "nodes" as an alias, so build must normalize the
        # same alias — otherwise a validate-clean deck hard-fails here and the
        # rejection-loop contract (0 CRITICAL findings ⇒ the deck builds) breaks.
        if 'components' not in spec and isinstance(spec.get('nodes'), list):
            spec = dict(spec)
            spec['components'] = spec.pop('nodes')

        ai = _load_archify_icons()
        archify_dir = ai.resolve_archify_dir()
        if archify_dir is None:
            raise ArchifyBuildError(
                "No Archify clone found for :::archify. Run:\n"
                "git clone https://github.com/tt-a1i/archify /tmp/archify && "
                f"git -C /tmp/archify checkout {ai.ARCHIFY_PIN}\n"
                "or set $ARCHIFY_DIR to an existing clone.")

        ok, actual = ai.check_pin(archify_dir)
        if not ok:
            if os.environ.get('ARCHIFY_ALLOW_UNPINNED') == '1':
                print(
                    f"WARNING: Archify clone at {archify_dir} is not at the pinned commit "
                    f"(expected {ai.ARCHIFY_PIN}, actual {actual or 'unknown'}) — continuing "
                    "because ARCHIFY_ALLOW_UNPINNED=1. The icon injector depends on Archify's "
                    "output markup shape, so an unpinned clone can silently produce a diagram "
                    "with no icons.", file=sys.stderr)
            else:
                raise ArchifyBuildError(
                    f"Archify clone at {archify_dir} is not at the pinned commit "
                    f"(expected {ai.ARCHIFY_PIN}, actual {actual or 'unknown'}). The icon "
                    "injector depends on Archify's output markup shape, so an unpinned clone "
                    "can silently produce a diagram with no icons. Re-pin the clone, or set "
                    "ARCHIFY_ALLOW_UNPINNED=1 to proceed anyway at your own risk.")

        if self.output_dir is None:
            raise ArchifyBuildError(
                f":::archify id={block_id!r} needs an output directory to render into, "
                "but this build path never set one.")

        archify_out_dir = self.output_dir / 'archify'
        archify_out_dir.mkdir(parents=True, exist_ok=True)
        out_path = archify_out_dir / f'{block_id}.html'

        tmp_fd = tempfile.NamedTemporaryFile(
            mode='w', suffix='.json', delete=False, encoding='utf-8')
        # Bind tmp_path BEFORE the try: the finally unlinks it, and a failure
        # inside the try (json.dump on an exotic spec) would otherwise raise
        # NameError from the cleanup instead of the real error.
        tmp_path = tmp_fd.name
        try:
            json.dump(spec, tmp_fd)
            tmp_fd.close()

            validate_result = subprocess.run(
                ['node', os.path.join(archify_dir, 'bin', 'archify.mjs'),
                 'validate', 'architecture', tmp_path],
                capture_output=True, text=True, check=False,
            )
            if validate_result.returncode != 0:
                msg = (validate_result.stderr or validate_result.stdout).strip()
                raise ArchifyBuildError(
                    f":::archify id={block_id!r} spec failed Archify validation: {msg}")

            render_result = subprocess.run(
                ['node', os.path.join(archify_dir, 'bin', 'archify.mjs'),
                 'render', 'architecture', tmp_path, str(out_path)],
                capture_output=True, text=True, check=False,
            )
            if render_result.returncode != 0:
                msg = (render_result.stderr or render_result.stdout).strip()
                raise ArchifyBuildError(
                    f":::archify id={block_id!r} render failed: {msg}")
        finally:
            os.unlink(tmp_path)

        # Icon injection, in-process.
        icons_opt = blk.get('icons')
        if icons_opt == 'off':
            mapping: Dict[str, str] = {}
        elif icons_opt:
            map_path = os.path.join(source_dir, icons_opt)
            # Resolve exactly as the CLI's --map does (archify_icons._mapping_from_map_file):
            # a path, an index stem, or an Arch_<stem>_<size>.svg filename. An explicit map
            # WINS over the auto mapping.
            mapping = ai._mapping_from_map_file(map_path)
        else:
            mapping = ai.auto_mapping(spec)
            for node_id in ai.unmapped_ids(spec):
                print(f"skip: node-{node_id} no icon for this id", file=sys.stderr)

        with open(out_path, encoding='utf-8') as fh:
            rendered_html = fh.read()
        injected_html, injected_n = ai.inject_icons(rendered_html, mapping)
        with open(out_path, 'w', encoding='utf-8') as fh:
            fh.write(injected_html)

        print(f'  archify: {block_id} — injected {injected_n}/{len(mapping)} icons')

        self._archify_rendered[block_id] = fingerprint
        self._wire_archify_focus_script()
        return self._archify_iframe_html(block_id, blk)

    def _archify_iframe_html(self, block_id: str, blk: Dict[str, Any]) -> str:
        """Build the iframe markup for an already-rendered archify block.

        No `autofocus`, no script that focuses the frame: focus isolation is
        the whole point of the iframe (ADR-020 Decision 3) — the escape-out
        focus-return script (see _wire_archify_focus_script) only runs on
        Escape, from inside the frame, never on load.
        """
        height = html.escape(blk.get('height', '100%'), quote=True)
        escaped_id = html.escape(block_id, quote=True)
        return (
            f'<iframe class="archify-diagram" src="archify/{escaped_id}.html" '
            f'title="{escaped_id}" loading="lazy" '
            f'style="width:100%;height:{height};border:0;border-radius:8px;'
            f'background:transparent"></iframe>'
        )

    def _wire_archify_focus_script(self):
        """Append the escape-out focus-return script once per page.

        `deferred_canvas_scripts` is the existing page-script injection
        channel already consumed by both build paths (generate_block and
        _build_merged_index) — this reuses it rather than inventing a second
        mechanism, and never adds a <script> inside the slide body.
        """
        if self._archify_focus_wired:
            return
        self._archify_focus_wired = True
        self.deferred_canvas_scripts.append(_ARCHIFY_FOCUS_RETURN_JS)

    def _gen_references_html(self, slide: Slide) -> str:
        """Generate reference links HTML for slide bottom."""
        if not slide.references:
            return ''
        links = ' | '.join(
            f'<a href="{url}" target="_blank">{text}</a>'
            for text, url in slide.references
        )
        return f'  <div class="slide-ref">{links}</div>\n'

    def _gen_css_overrides(self, slide: Slide) -> str:
        """Generate <style> tag for CSS overrides."""
        if not slide.css_overrides:
            return ''
        rules = []
        for target, props in slide.css_overrides.items():
            # Verified indexed card/step handles use hyphens in the emitted DOM.
            resolved = re.sub(r'^(card|step):(\d+)$', r'\1-\2', target)
            selector = f'[data-remarp-id="s{slide.index}-{resolved}"]'
            decls = '; '.join(f'{k}: {v}' for k, v in props.items())
            rules.append(f'{selector} {{ {decls} }}')
        return f'<style>{chr(10).join(rules)}</style>'

    @staticmethod
    def _normalize_asset_path(path: str) -> str:
        """Normalize ../common/ to ./common/ for build output compatibility."""
        return re.sub(r'(?:^|(?<=[\s"\'(]))\.\.\/common\/', './common/', path)

    def _convert_markdown(self, text: str) -> str:
        """Convert basic markdown to HTML."""
        text, code_spans = _mask_code_spans(text)
        detail_spans: List[str] = []

        def save_detail_span(markup: str) -> str:
            token = f'\x00DT{len(detail_spans)}\x00'
            detail_spans.append(markup)
            return token

        def convert_tip(match):
            label = self._convert_markdown(match.group(1))
            tip = match.group(2)
            for idx, content in enumerate(code_spans):
                tip = tip.replace(f'\x00CS{idx}\x00', f'`{content}`')
            tip = _unescape_quoted(tip)
            return save_detail_span(
                '<span class="rp-detail" tabindex="0"'
                f' data-tip="{html.escape(tip, quote=True)}">{label}</span>')

        def convert_detail(match):
            label = self._convert_markdown(match.group(1))
            detail_id = match.group(2)
            tip = self._detail_tips.get(detail_id, '')
            return save_detail_span(
                '<span class="rp-detail" tabindex="0"'
                f' data-detail="{html.escape(detail_id, quote=True)}"'
                f' data-tip="{html.escape(tip, quote=True)}">{label}</span>')

        text = re.sub(
            r'\[([^\]]+)\]\{tip="((?:[^"\\]|\\.)*)"\}',
            convert_tip, text)
        text = re.sub(
            r'\[([^\]]+)\]\{detail=([A-Za-z0-9_-]+)\}',
            convert_detail, text)
        # Normalize asset paths (../common/ → ./common/)
        text = re.sub(r'\.\./common/', './common/', text)
        # Bold
        text = re.sub(r'\*\*(.+?)\*\*', r'<strong>\1</strong>', text)
        # Italic
        text = re.sub(r'\*(.+?)\*', r'<em>\1</em>', text)
        # Images — must come before links to avoid ![alt](url) being matched as link
        text = re.sub(r'!\[([^\]]*)\]\(([^)]+)\)', r'<img src="\2" alt="\1" class="slide-img" />', text)
        # Links — negative lookbehind ensures we don't match images
        text = re.sub(r'(?<!!)\[([^\]]+)\]\(([^)]+)\)', r'<a href="\2">\1</a>', text)
        # @img directive: @img: path [alignment] [size]
        def _img_directive(m):
            parts = m.group(1).strip().split()
            src = parts[0] if parts else ''
            align = 'center'
            size = '90%'
            for p in parts[1:]:
                if p in ('left', 'center', 'right'):
                    align = p
                elif p.endswith('%') or p.endswith('px') or p.endswith('vh'):
                    size = p
            return f'<div style="text-align:{align}"><img src="{src}" class="slide-img" style="max-width:{size}" /></div>'
        text = re.sub(r'^@img:\s*(.+)$', _img_directive, text, flags=re.MULTILINE)
        for idx, markup in enumerate(detail_spans):
            text = text.replace(f'\x00DT{idx}\x00', markup)
        return _restore_code_spans(text, code_spans)

    def _parse_list(self, lines: List[str], start_idx: int = 0) -> Tuple[str, int]:
        """Parse a list (ordered or unordered) from lines."""
        if start_idx >= len(lines):
            return '', start_idx

        line = lines[start_idx]
        if re.match(r'^\d+\.\s', line):
            return self._parse_ordered_list(lines, start_idx)
        elif re.match(r'^[-*]\s', line):
            return self._parse_unordered_list(lines, start_idx)
        return '', start_idx

    def _parse_ordered_list(self, lines: List[str], start_idx: int) -> Tuple[str, int]:
        """Parse ordered list, including indented sub-items as nested lists.

        Blank lines between numbered items are tolerated so that:
            1. First item
               - sub

            2. Second item
        produces a single <ol> instead of two.
        """
        items = []
        idx = start_idx
        while idx < len(lines):
            # Skip blank lines between items
            while idx < len(lines) and not lines[idx].strip():
                idx += 1
            if idx >= len(lines):
                break
            match = re.match(r'^\d+\.\s+(.+)$', lines[idx])
            if match:
                item_text = self._convert_markdown(match.group(1))
                idx += 1
                # Collect indented sub-items (2+ spaces or tab)
                sub_lines = []
                while idx < len(lines) and re.match(r'^(\s{2,}|\t)', lines[idx]):
                    sub_lines.append(re.sub(r'^(\s{2,}|\t)', '', lines[idx], count=1))
                    idx += 1
                if sub_lines:
                    sub_html = self._parse_body_content(sub_lines)
                    items.append(f'<li>{item_text}\n{sub_html}</li>')
                else:
                    items.append(f'<li>{item_text}</li>')
            else:
                break
        if items:
            return f'<ol>{"".join(items)}</ol>', idx
        return '', start_idx

    def _parse_unordered_list(self, lines: List[str], start_idx: int) -> Tuple[str, int]:
        """Parse unordered list, including indented sub-items as nested lists."""
        items = []
        idx = start_idx
        while idx < len(lines):
            match = re.match(r'^[-*]\s+(.+)$', lines[idx])
            if match:
                item_text = self._convert_markdown(match.group(1))
                idx += 1
                # Collect indented sub-items (2+ spaces or tab)
                sub_lines = []
                while idx < len(lines) and re.match(r'^(\s{2,}|\t)', lines[idx]):
                    sub_lines.append(re.sub(r'^(\s{2,}|\t)', '', lines[idx], count=1))
                    idx += 1
                if sub_lines:
                    sub_html = self._parse_body_content(sub_lines)
                    items.append(f'<li>{item_text}\n{sub_html}</li>')
                else:
                    items.append(f'<li>{item_text}</li>')
            else:
                break
        if items:
            return f'<ul>{"".join(items)}</ul>', idx
        return '', start_idx

    def _parse_table(self, lines: List[str], start_idx: int) -> Tuple[str, int]:
        """Parse markdown table into HTML."""
        idx = start_idx
        rows = []
        while idx < len(lines) and re.match(r'^\|.+\|$', lines[idx]):
            row = lines[idx].strip('|').split('|')
            rows.append([cell.strip() for cell in row])
            idx += 1

        if len(rows) < 2:
            return '', start_idx

        # First row = headers, second row = separator (skip), rest = data
        headers = rows[0]
        data_start = 2 if len(rows) > 1 and all(re.match(r'^[-:]+$', c) for c in rows[1]) else 1

        thead = '<thead><tr>' + ''.join(f'<th>{self._convert_markdown(h)}</th>' for h in headers) + '</tr></thead>'
        tbody_rows = []
        for row in rows[data_start:]:
            cells = ''.join(f'<td>{self._convert_markdown(c)}</td>' for c in row)
            tbody_rows.append(f'<tr>{cells}</tr>')
        tbody = f'<tbody>{"".join(tbody_rows)}</tbody>'

        return f'<table>{thead}{tbody}</table>', idx

    def _parse_body_content(self, lines: List[str]) -> str:
        """Parse body content lines into HTML."""
        html_parts = []
        idx = 0
        while idx < len(lines):
            line = lines[idx]

            # Skip empty lines
            if not line.strip():
                idx += 1
                continue

            # Check for fenced code blocks (```lang ... ```)
            fence_match = _fence_open(line)
            if fence_match:
                fence = fence_match.group(1)
                lang_meta = fence_match.group(2).strip()
                lang, filename, highlight = self._parse_code_meta(lang_meta)
                code_lines = []
                idx += 1
                while idx < len(lines) and not _fence_close(lines[idx], fence):
                    code_lines.append(lines[idx])
                    idx += 1
                if idx < len(lines):
                    idx += 1  # skip closing ```
                code_text = '\n'.join(code_lines)
                highlighted = self._highlight_code(code_text, lang, highlight)
                label_html = f'<span class="code-label">{filename}</span>' if filename else ''
                html_parts.append(f'<div class="code-block">{label_html}{highlighted}</div>')
                continue

            # Check for fragment block markers (:::click → <!-- FRAG:order:animation -->)
            frag_match = re.match(r'^\s*<!-- FRAG:(\d+):(\S+) -->\s*$', line)
            if frag_match:
                order = frag_match.group(1)
                animation = frag_match.group(2)
                frag_lines = []
                idx += 1
                while idx < len(lines) and not re.match(r'^\s*<!-- /FRAG -->\s*$', lines[idx]):
                    frag_lines.append(lines[idx])
                    idx += 1
                if idx < len(lines):
                    idx += 1  # skip <!-- /FRAG -->
                inner_html = self._parse_body_content(frag_lines)
                html_parts.append(f'<div class="fragment {animation}" data-fragment-index="{order}">\n{inner_html}\n</div>')
                continue

            # Check for headers
            if line.startswith('#### '):
                html_parts.append(f'<h4>{self._convert_markdown(line[5:].strip())}</h4>')
                idx += 1
                continue
            elif line.startswith('### '):
                html_parts.append(f'<h3>{self._convert_markdown(line[4:].strip())}</h3>')
                idx += 1
                continue

            # Check for table
            if re.match(r'^\|.+\|$', line):
                table_html, idx = self._parse_table(lines, idx)
                if table_html:
                    html_parts.append(table_html)
                continue

            # Check for blockquote
            if line.startswith('> '):
                quote_lines = []
                while idx < len(lines) and lines[idx].startswith('> '):
                    quote_lines.append(lines[idx][2:])
                    idx += 1
                quote_content = ' '.join(self._convert_markdown(l) for l in quote_lines)
                html_parts.append(f'<blockquote><p>{quote_content}</p></blockquote>')
                continue

            # Check for list
            if re.match(r'^[-*]\s', line) or re.match(r'^\d+\.\s', line):
                list_html, idx = self._parse_list(lines, idx)
                if list_html:
                    html_parts.append(list_html)
                continue

            # HTML/archify block placeholders — pass through without <p>
            # wrapping: an archify iframe inside a <p> gets an auto-height
            # parent, which collapses its height:100% to the iframe default
            # (~150px) and visibly breaks the default embed.
            if re.match(r'^\s*<!-- __(?:HTML_BLOCK|COL_HTML|ARCHIFY_BLOCK)_\d+__ -->\s*$', line):
                html_parts.append(line.strip())
                idx += 1
                continue

            # Strip extracted block markers (:::script, :::css, etc.)
            if re.match(r'^\s*<!-- __BLOCK:\w+:\d+__ -->\s*$', line):
                idx += 1
                continue

            # Regular paragraph
            html_parts.append(f'<p>{self._convert_markdown(line)}</p>')
            idx += 1

        return '\n'.join(html_parts)

    def _extract_click_attrs(self, attr_str: str) -> Tuple[str, str]:
        """Extract order and animation from {.click ...} attribute string.
        Supports: {.click order=2 animation=fade-up} and {.click .fade-up} and {.click order=2}"""
        order = '0'
        animation = 'fade-in'
        if not attr_str:
            return order, animation
        # order=N
        order_match = re.search(r'order=(\d+)', attr_str)
        if order_match:
            order = order_match.group(1)
        # animation=name
        anim_match = re.search(r'animation=([\w-]+)', attr_str)
        if anim_match:
            animation = anim_match.group(1)
        # .classname shorthand (e.g., .fade-up) — only if no animation= found
        elif re.search(r'\.([\w-]+)', attr_str):
            # Find .classname that isn't .click itself
            for dot_match in re.finditer(r'\.([\w-]+)', attr_str):
                if dot_match.group(1) != 'click':
                    animation = dot_match.group(1)
                    break
        return order, animation

    # Regex pattern matching all {.click ...} variants
    _CLICK_RE = r'\{\.click([^}]*)?\}'

    def _apply_li_fragments(self, html: str, auto_idx: list = None) -> str:
        """Process {.click} inside <li> elements with proper nesting awareness.

        Simple regex cannot reliably match the outer </li> when <li> contains
        nested <ul>/<ol>.  This method tracks tag depth to find the correct
        closing tag, then applies the fragment class to the outer <li>.

        Fragment indices without an explicit ``order=N`` are auto-incremented
        so that items animate one-by-one instead of all appearing at once.
        """
        if auto_idx is None:
            auto_idx = [0]
        result: List[str] = []
        i = 0
        while i < len(html):
            li_start = html.find('<li>', i)
            if li_start == -1:
                result.append(html[i:])
                break
            result.append(html[i:li_start])

            # Find the matching </li> by tracking nesting depth
            depth = 1
            j = li_start + 4  # right after opening <li>
            while j < len(html) and depth > 0:
                if html[j:j + 4] == '<li>':
                    depth += 1
                    j += 4
                elif html[j:j + 5] == '</li>':
                    depth -= 1
                    if depth == 0:
                        break
                    j += 5
                else:
                    j += 1

            if depth != 0:
                # Malformed HTML — emit as-is and move on
                result.append(html[li_start:])
                break

            li_content = html[li_start + 4:j]  # between <li> and </li>

            # Only look for {.click} in the direct text, not inside nested lists
            nested_start = len(li_content)
            for tag in ('<ul>', '<ol>'):
                pos = li_content.find(tag)
                if pos != -1 and pos < nested_start:
                    nested_start = pos
            text_part = li_content[:nested_start]

            click_match = re.search(self._CLICK_RE, text_part)
            if click_match:
                order, animation = self._extract_click_attrs(click_match.group(1) or '')
                if order == '0' and not re.search(r'order=', click_match.group(0)):
                    order = str(auto_idx[0])
                auto_idx[0] += 1
                clean_text = text_part[:click_match.start()].rstrip() + text_part[click_match.end():]
                rest = li_content[nested_start:]
                result.append(
                    f'<li class="fragment {animation}" data-fragment-index="{order}">'
                    f'{clean_text}{rest}</li>'
                )
            else:
                result.append(f'<li>{li_content}</li>')

            i = j + 5  # skip past </li>
        return ''.join(result)

    def gen_fragment_wrappers(self, content: str, fragments: List[Fragment] = None) -> str:
        """Wrap {.click} elements in fragment spans.

        Auto-increments ``data-fragment-index`` across all fragment types
        when no explicit ``order=N`` is specified, ensuring sequential
        animation instead of all fragments appearing at once.
        """
        result = content
        auto_idx = [0]  # mutable counter shared across closures

        def _next_order(attr_str: str):
            """Return (order, animation), auto-incrementing when no explicit order."""
            order, animation = self._extract_click_attrs(attr_str)
            if order == '0' and not re.search(r'order=', attr_str or ''):
                order = str(auto_idx[0])
            auto_idx[0] += 1
            return order, animation

        # 1) <p>...</p> containing {.click}
        def _replace_p_fragment(m):
            order, animation = _next_order(m.group(2) or '')
            return f'<p class="fragment {animation}" data-fragment-index="{order}">{m.group(1)}</p>'

        result = re.sub(
            r'<p>(.*?)\s*' + self._CLICK_RE + r'\s*</p>',
            _replace_p_fragment,
            result
        )

        # 1b) Group <p class="fragment ..."> with immediately following <ul>/<ol>
        #     into a wrapper <div class="fragment"> so sub-lists animate together.
        def _group_p_with_list(m):
            frag_cls = m.group(1)    # e.g. "fragment fade-up"
            frag_idx = m.group(2)    # e.g. 'data-fragment-index="3"'
            p_text = m.group(3)      # paragraph text content
            list_block = m.group(4)  # <ul>...</ul> or <ol>...</ol>
            return (
                f'<div class="{frag_cls}" {frag_idx}>'
                f'<p>{p_text}</p>\n{list_block}'
                f'</div>'
            )
        result = re.sub(
            r'<p class="(fragment[^"]*)" (data-fragment-index="[^"]*")>([^<]*)</p>\s*(<(?:ul|ol)>.*?</(?:ul|ol)>)',
            _group_p_with_list,
            result,
            flags=re.DOTALL,
        )

        # 1c) <h3>..{.click}..</h3> → fragment heading
        def _replace_h_fragment(m):
            tag = m.group(1)  # h2, h3, h4
            inner = m.group(2)
            attr_str = m.group(3) or ''
            order, animation = _next_order(attr_str)
            return f'<{tag} class="fragment {animation}" data-fragment-index="{order}">{inner}</{tag}>'

        result = re.sub(
            r'<(h[2-4])>(.*?)\s*' + self._CLICK_RE + r'\s*</\1>',
            _replace_h_fragment,
            result
        )

        # 1d) Group <hN class="fragment ..."> with following content until next <hN> or end.
        #     This ensures heading + its children animate together as one unit.
        #     Inner fragment classes are stripped so only the wrapper div controls visibility.
        #     Column boundaries (</div> before <div class="col"> or </div>) are respected
        #     to prevent fragment wrappers from swallowing adjacent columns.
        def _group_heading_with_content(html):
            pattern = re.compile(
                r'(<h([2-4]) class="(fragment[^"]*)" (data-fragment-index="[^"]*")>.*?</h\2>)'
                r'(.*?)'
                r'(?=<h[2-4][ >]|$)',
                re.DOTALL
            )
            # Matches a </div> that closes a column (followed by next col or columns-end)
            _col_boundary_re = re.compile(r'</div>(?=\s*(?:<div class="col[ ">]|</div>))')

            def _wrap(m):
                heading = m.group(1)
                frag_cls = m.group(3)
                frag_idx = m.group(4)
                content_after = m.group(5)
                if not content_after.strip():
                    return heading + content_after
                # Truncate at column boundary to avoid wrapping across columns
                col_bound = _col_boundary_re.search(content_after)
                if col_bound:
                    wrap_part = content_after[:col_bound.start()]
                    rest_part = content_after[col_bound.start():]
                    if not wrap_part.strip():
                        return heading + content_after
                else:
                    wrap_part = content_after
                    rest_part = ''
                # Remove fragment class from heading (wrapper div handles it)
                clean_heading = re.sub(r' class="fragment[^"]*"', '', heading)
                clean_heading = re.sub(r' data-fragment-index="[^"]*"', '', clean_heading)
                # Remove fragment classes from inner elements (they animate with the group)
                clean_content = re.sub(r' class="fragment[^"]*"', '', wrap_part)
                clean_content = re.sub(r' data-fragment-index="[^"]*"', '', clean_content)
                return f'<div class="{frag_cls} heading-group" {frag_idx}>{clean_heading}{clean_content}</div>{rest_part}'
            return pattern.sub(_wrap, html)

        result = _group_heading_with_content(result)

        # 2) <li>...</li> containing {.click} — nesting-aware, uses same counter
        result = self._apply_li_fragments(result, auto_idx)

        # 2b) <td>...</td> containing {.click} → fragment on <td>
        def _replace_td_fragment(m):
            td_content = m.group(1)
            click_match = re.search(self._CLICK_RE, td_content)
            if click_match:
                order, animation = _next_order(click_match.group(1) or '')
                clean = td_content[:click_match.start()].rstrip() + td_content[click_match.end():]
                return f'<td class="fragment {animation}" data-fragment-index="{order}">{clean}</td>'
            return m.group(0)

        result = re.sub(r'<td>(.*?)</td>', _replace_td_fragment, result)

        # 3) Inline word{.click} (no space) → <span> wrap
        def _replace_inline_fragment(m):
            order, animation = _next_order(m.group(2) or '')
            return f'<span class="fragment {animation}" data-fragment-index="{order}">{m.group(1)}</span>'

        result = re.sub(
            r'(\S+)' + self._CLICK_RE,
            _replace_inline_fragment,
            result
        )

        # 4) Catch any remaining bare {.click...} that weren't inside tags — strip them
        result = re.sub(r'\s*' + self._CLICK_RE, '', result)

        return result

    def gen_column_layout(self, columns: List[Tuple[str, str]]) -> str:
        """Generate flexbox column HTML from column tuples."""
        if not columns:
            return ''

        col_html = []
        frag_counter = [0]
        for side, content in columns:
            # Process :::click blocks inside column content before parsing
            def _mark_click_block(match, _ctr=frag_counter):
                inner = match.group(3) if match.lastindex >= 3 else ''
                attrs = {}
                for am in re.finditer(r'(\w+)=([^\s\n]+)', match.group(0).split('\n')[0]):
                    attrs[am.group(1)] = am.group(2)
                animation = attrs.get('animation', 'fade-in')
                order = attrs.get('order', str(_ctr[0]))
                _ctr[0] = max(_ctr[0], int(order) + 1)
                return f'<!-- FRAG:{order}:{animation} -->\n{inner.strip()}\n<!-- /FRAG -->'
            content = self.FRAGMENT_BLOCK_PATTERN.sub(_mark_click_block, content)
            parsed_content = self._parse_body_content(content.split('\n'))
            col_html.append(f'<div class="col">\n{parsed_content}\n</div>')

        return f'<div class="columns">\n{"".join(col_html)}\n</div>'

    def gen_canvas_from_dsl(self, canvas_id: str, elements: List[CanvasElement]) -> str:
        """Compile canvas DSL to JavaScript code.

        Two-pass approach:
        1. Collect element positions for arrow coordinate resolution
        2. Generate draw code with step-conditional rendering
        """
        if not elements:
            return ''

        # --- Pass 0: Extract canvas settings (size, bg) ---
        canvas_width = 960
        canvas_height = 400
        canvas_bg = None

        for elem in elements:
            if elem.element_type == 'size':
                canvas_width = elem.params.get('width', 960)
                canvas_height = elem.params.get('height', 400)
            elif elem.element_type == 'bg':
                canvas_bg = elem.params.get('color')

        # Check for preset elements (after size extraction so dimensions are available)
        for elem in elements:
            if elem.element_type == 'preset':
                return self.compile_preset_to_js(canvas_id, elem.params['type'], elem.params['config'],
                                                 canvas_width, canvas_height)

        # --- Pass 1: Collect element positions and max step ---
        element_positions = {}
        max_step = 0

        for elem in elements:
            step = elem.params.get('step')
            if step is not None:
                max_step = max(max_step, step)

            p = elem.params
            if elem.element_type == 'box':
                pos = {
                    'cx': p['x'] + p['width'] // 2,
                    'cy': p['y'] + p['height'] // 2,
                    'right': p['x'] + p['width'],
                    'left': p['x'],
                    'top': p['y'],
                    'bottom': p['y'] + p['height']
                }
                if 'id' in p:
                    element_positions[p['id']] = pos
                element_positions[p['label']] = pos

            elif elem.element_type == 'circle':
                pos = {
                    'cx': p['x'], 'cy': p['y'],
                    'right': p['x'] + p['radius'],
                    'left': p['x'] - p['radius'],
                    'top': p['y'] - p['radius'],
                    'bottom': p['y'] + p['radius']
                }
                if 'id' in p:
                    element_positions[p['id']] = pos
                element_positions[p.get('label', '')] = pos

            elif elem.element_type == 'icon':
                x, y = p.get('x', 0), p.get('y', 0)
                size = p.get('width', 48)
                pos = {
                    'cx': x, 'cy': y,
                    'right': x + size // 2, 'left': x - size // 2,
                    'top': y - size // 2, 'bottom': y + size // 2
                }
                if 'id' in p:
                    element_positions[p['id']] = pos

        def _rect_intersects_segment(rect, x1, y1, x2, y2) -> bool:
            """Check if line segment (x1,y1)→(x2,y2) intersects a rectangle.

            Uses Liang-Barsky clipping to detect intersection with the box
            interior (shrunk by 2px to tolerate edge-touching).
            """
            left, top = rect['left'] + 2, rect['top'] + 2
            right, bottom = rect['right'] - 2, rect['bottom'] - 2
            dx = x2 - x1
            dy = y2 - y1
            p = [-dx, dx, -dy, dy]
            q = [x1 - left, right - x1, y1 - top, bottom - y1]
            t0, t1 = 0.0, 1.0
            for pi, qi in zip(p, q):
                if pi == 0:
                    if qi < 0:
                        return False
                else:
                    t = qi / pi
                    if pi < 0:
                        t0 = max(t0, t)
                    else:
                        t1 = min(t1, t)
                if t0 > t1:
                    return False
            return t0 <= t1

        def _resolve_arrow(from_key: str, to_key: str):
            """Resolve arrow endpoints with orthogonal (right-angle) routing.

            Returns a list of (x, y) waypoints forming an orthogonal path.
            Picks the best anchor pair, then generates straight, L-bend, or
            Z-bend routes using only horizontal/vertical segments.
            """
            src = element_positions.get(from_key)
            dst = element_positions.get(to_key)
            if not src or not dst:
                return None

            dx = dst['cx'] - src['cx']
            dy = dst['cy'] - src['cy']

            # Determine anchor types based on primary direction
            # side = left/right anchors, tb = top/bottom anchors
            if abs(dx) >= abs(dy):
                # Primarily horizontal movement
                if dx >= 0:
                    x1, y1 = src['right'], src['cy']
                    x2, y2 = dst['left'], dst['cy']
                    src_anchor, dst_anchor = 'right', 'left'
                else:
                    x1, y1 = src['left'], src['cy']
                    x2, y2 = dst['right'], dst['cy']
                    src_anchor, dst_anchor = 'left', 'right'
            else:
                # Primarily vertical movement
                if dy >= 0:
                    x1, y1 = src['cx'], src['bottom']
                    x2, y2 = dst['cx'], dst['top']
                    src_anchor, dst_anchor = 'bottom', 'top'
                else:
                    x1, y1 = src['cx'], src['top']
                    x2, y2 = dst['cx'], dst['bottom']
                    src_anchor, dst_anchor = 'top', 'bottom'

            # Build orthogonal path based on anchor types
            src_is_side = src_anchor in ('left', 'right')
            dst_is_side = dst_anchor in ('left', 'right')

            if src_is_side and dst_is_side:
                # Both side anchors: Z-bend (horizontal → vertical → horizontal)
                if y1 == y2:
                    points = [(x1, y1), (x2, y2)]
                else:
                    mid_x = (x1 + x2) // 2
                    points = [(x1, y1), (mid_x, y1), (mid_x, y2), (x2, y2)]
            elif not src_is_side and not dst_is_side:
                # Both top/bottom anchors: Z-bend (vertical → horizontal → vertical)
                if x1 == x2:
                    points = [(x1, y1), (x2, y2)]
                else:
                    mid_y = (y1 + y2) // 2
                    points = [(x1, y1), (x1, mid_y), (x2, mid_y), (x2, y2)]
            else:
                # Mixed anchors: L-bend
                if src_is_side:
                    # side → tb: horizontal then vertical
                    points = [(x1, y1), (x2, y1), (x2, y2)]
                else:
                    # tb → side: vertical then horizontal
                    points = [(x1, y1), (x1, y2), (x2, y2)]

            # Check for collisions and reroute if needed
            has_collision = False
            for key, rect in element_positions.items():
                if key == from_key or key == to_key:
                    continue
                for i in range(len(points) - 1):
                    px1, py1 = points[i]
                    px2, py2 = points[i + 1]
                    if _rect_intersects_segment(rect, px1, py1, px2, py2):
                        has_collision = True
                        break
                if has_collision:
                    break

            if has_collision:
                # Reroute: offset the middle segments to avoid collision
                offset = 30
                col = None
                for key, rect in element_positions.items():
                    if key == from_key or key == to_key:
                        continue
                    for i in range(len(points) - 1):
                        px1, py1 = points[i]
                        px2, py2 = points[i + 1]
                        if _rect_intersects_segment(rect, px1, py1, px2, py2):
                            col = rect
                            break
                    if col:
                        break

                if col:
                    if src_is_side and dst_is_side:
                        # Dodge vertically: shift mid segments above or below collider
                        dodge_y = col['top'] - offset if y1 <= col['cy'] else col['bottom'] + offset
                        mid_x = (x1 + x2) // 2
                        points = [(x1, y1), (mid_x, y1), (mid_x, dodge_y), (x2, dodge_y), (x2, y2)]
                    elif not src_is_side and not dst_is_side:
                        # Dodge horizontally: shift mid segments left or right of collider
                        dodge_x = col['left'] - offset if x1 <= col['cx'] else col['right'] + offset
                        mid_y = (y1 + y2) // 2
                        points = [(x1, y1), (x1, mid_y), (dodge_x, mid_y), (dodge_x, y2), (x2, y2)]
                    else:
                        # Mixed: reroute L-bend to Z-bend avoiding collider
                        if src_is_side:
                            dodge_y = col['top'] - offset if y1 <= col['cy'] else col['bottom'] + offset
                            points = [(x1, y1), (x2, y1), (x2, dodge_y), (x2, y2)] if dodge_y == y2 else \
                                     [(x1, y1), (x1, dodge_y), (x2, dodge_y), (x2, y2)]
                        else:
                            dodge_x = col['left'] - offset if x1 <= col['cx'] else col['right'] + offset
                            points = [(x1, y1), (x1, y2), (dodge_x, y2), (x2, y2)] if dodge_x == x2 else \
                                     [(x1, y1), (dodge_x, y1), (dodge_x, y2), (x2, y2)]

            # Simplify: remove consecutive duplicate points
            simplified = [points[0]]
            for pt in points[1:]:
                if pt != simplified[-1]:
                    simplified.append(pt)
            return simplified

        def _js_escape(s: str) -> str:
            return s.replace('\\', '\\\\').replace("'", "\\'")

        def _wrap_step(line: str, step) -> str:
            if step is not None:
                return f"if (step >= {step}) {{ {line} }}"
            return line

        # --- Pass 2: Generate draw code ---
        draw_lines = []

        for elem in elements:
            step = elem.params.get('step')
            p = elem.params

            if elem.element_type == 'box':
                color = f"Colors.{p['color']}" if p['color'] in ['accent', 'green', 'yellow', 'red', 'blue', 'cyan'] else f"'{p['color']}'"
                line = f"drawBox(ctx, {p['x']}, {p['y']}, {p['width']}, {p['height']}, '{_js_escape(p['label'])}', {color});"
                draw_lines.append(_wrap_step(line, step))

            elif elem.element_type == 'circle':
                color = f"Colors.{p['color']}" if p['color'] in ['accent', 'green', 'yellow', 'red', 'blue', 'cyan'] else f"'{p['color']}'"
                line = f"drawCircle(ctx, {p['x']}, {p['y']}, {p['radius']}, {color});"
                draw_lines.append(_wrap_step(line, step))

            elif elem.element_type == 'arrow':
                color = f"Colors.{p['color']}" if p['color'] in ['accent', 'green', 'yellow', 'red', 'blue', 'cyan'] else f"'{p['color']}'"
                dashed = 'true' if p.get('dashed') else 'false'
                coords = None
                label = ''

                if 'from_id' in p and 'to_id' in p:
                    coords = _resolve_arrow(p['from_id'], p['to_id'])
                    label = p.get('label', '')
                elif 'from' in p and 'to' in p:
                    coords = _resolve_arrow(p['from'], p['to'])

                if coords:
                    if len(coords) == 2:
                        # Straight arrow (2 points on same axis)
                        x1, y1 = coords[0]
                        x2, y2 = coords[1]
                        arrow_line = f"drawArrow(ctx, {x1}, {y1}, {x2}, {y2}, {color}, {dashed});"
                        draw_lines.append(_wrap_step(arrow_line, step))
                        if label:
                            mid_x = (x1 + x2) // 2
                            mid_y = (y1 + y2) // 2 - 12
                            label_line = f"drawText(ctx, '{_js_escape(label)}', {mid_x}, {mid_y}, {{size: 10, color: Colors.textSec, align: 'center'}});"
                            draw_lines.append(_wrap_step(label_line, step))
                    else:
                        # Orthogonal polyline (3+ points)
                        pts_js = ', '.join(f'{{x:{x},y:{y}}}' for x, y in coords)
                        arrow_line = f"drawOrthogonalArrow(ctx, [{pts_js}], {color}, {dashed});"
                        draw_lines.append(_wrap_step(arrow_line, step))
                        if label:
                            mid_idx = len(coords) // 2
                            mx, my = coords[mid_idx]
                            label_line = f"drawText(ctx, '{_js_escape(label)}', {mx}, {my - 12}, {{size: 10, color: Colors.textSec, align: 'center'}});"
                            draw_lines.append(_wrap_step(label_line, step))
                elif 'x1' in p:
                    cx1, cy1, cx2, cy2 = p['x1'], p['y1'], p['x2'], p['y2']
                    if cx1 == cx2 or cy1 == cy2:
                        # Already axis-aligned — straight arrow
                        line = f"drawArrow(ctx, {cx1}, {cy1}, {cx2}, {cy2}, {color}, {dashed});"
                        draw_lines.append(_wrap_step(line, step))
                    else:
                        # Diagonal coordinates — convert to orthogonal L-bend
                        pts_js = f'{{x:{cx1},y:{cy1}}}, {{x:{cx2},y:{cy1}}}, {{x:{cx2},y:{cy2}}}'
                        line = f"drawOrthogonalArrow(ctx, [{pts_js}], {color}, {dashed});"
                        draw_lines.append(_wrap_step(line, step))
                else:
                    fk = p.get('from_id', p.get('from', '?'))
                    tk = p.get('to_id', p.get('to', '?'))
                    draw_lines.append(f"// Arrow '{fk}' -> '{tk}': position not resolved")

            elif elem.element_type == 'text':
                color = f"Colors.{p['color']}" if p['color'] in ['textPri', 'textSec', 'textMuted', 'accent'] else f"'{p['color']}'"
                line = f"drawText(ctx, '{_js_escape(p['text'])}', {p['x']}, {p['y']}, {{color: {color}, size: {p['size']}}});"
                draw_lines.append(_wrap_step(line, step))

            elif elem.element_type == 'icon':
                src = p.get('src', '')
                x, y = p.get('x', 0), p.get('y', 0)
                size = p.get('width', 48)
                label = p.get('label', '')
                line = f"drawIcon(ctx, '{_js_escape(src)}', {x}, {y}, {size});"
                draw_lines.append(_wrap_step(line, step))
                if label:
                    label_y = y + size // 2 + 14
                    label_line = f"drawText(ctx, '{_js_escape(label)}', {x}, {label_y}, {{size: 9, color: Colors.textSec, align: 'center'}});"
                    draw_lines.append(_wrap_step(label_line, step))

            elif elem.element_type == 'step':
                pass  # Step metadata already captured in pass 1

        # --- Build JavaScript ---
        # Add background fill as first draw operation
        if canvas_bg:
            draw_lines.insert(0, f"ctx.fillStyle = '{canvas_bg}'; ctx.fillRect(0, 0, width, height);")

        draw_code = '\n    '.join(draw_lines)
        has_steps = max_step > 0

        resize_fn = f'''function resizeCanvas() {{
    const cw = container.clientWidth;
    const ch = container.clientHeight;
    if (cw <= 0 || ch <= 0) {{
      setupCanvas('{canvas_id}', BASE_W, BASE_H);
      return;
    }}
    const dpr = window.devicePixelRatio || 1;
    const scale = cw / BASE_W;
    const scaledH = Math.min(Math.round(BASE_H * scale), ch);
    canvas.width = Math.round(cw * dpr);
    canvas.height = Math.round(scaledH * dpr);
    canvas.style.width = cw + 'px';
    canvas.style.height = scaledH + 'px';
    canvas.style.maxWidth = 'none';
    const c = canvas.getContext('2d');
    c.setTransform(1, 0, 0, 1, 0, 0);
    c.scale(scale * dpr, scale * dpr);
  }}'''

        if has_steps:
            js = f'''(function() {{
  const canvas = document.getElementById('{canvas_id}');
  if (!canvas) return;
  const container = canvas.parentElement;
  const BASE_W = {canvas_width}, BASE_H = {canvas_height};

  {resize_fn}
  resizeCanvas();

  const ctx = canvas.getContext('2d');
  const width = BASE_W, height = BASE_H;
  let step = 0;
  const MAX_STEP = {max_step};

  function draw() {{
    ctx.clearRect(0, 0, width, height);
    {draw_code}
  }}

  draw();
  new ResizeObserver(() => {{ resizeCanvas(); draw(); }}).observe(container);
  document.addEventListener('remarp:theme-colors', () => draw());

  const slide = canvas.closest('.slide');
  if (slide) {{
    slide.dataset.slideAction = 'canvas-step';
    slide.dataset.canvasMaxStep = String(MAX_STEP);
    slide.__canvasStep = function(dir) {{
      if (dir === 'next' && step < MAX_STEP) step++;
      if (dir === 'prev' && step > 0) step--;
      draw();
      return step;
    }};
  }}
}})();'''
        else:
            js = f'''(function() {{
  const canvas = document.getElementById('{canvas_id}');
  if (!canvas) return;
  const container = canvas.parentElement;
  const BASE_W = {canvas_width}, BASE_H = {canvas_height};

  {resize_fn}
  resizeCanvas();

  const ctx = canvas.getContext('2d');
  const width = BASE_W, height = BASE_H;

  function draw() {{
    ctx.clearRect(0, 0, width, height);
    {draw_code}
  }}

  draw();
  new ResizeObserver(() => {{ resizeCanvas(); draw(); }}).observe(container);
  document.addEventListener('remarp:theme-colors', () => draw());
}})();'''

        return js

    def compile_preset_to_js(self, canvas_id: str, preset_type: str, config: Dict[str, Any],
                             canvas_width: int = 960, canvas_height: int = 400) -> str:
        """Compile a preset to JavaScript that uses CanvasPresets."""
        config_json = json.dumps(config)
        max_steps = max((s.get('step', 0) for s in config.get('steps', [{'step': 3}])), default=3)

        return f'''(function() {{
  const canvas = document.getElementById('{canvas_id}');
  if (!canvas) return;
  const container = canvas.parentElement;
  const BASE_W = {canvas_width}, BASE_H = {canvas_height};
  let currentStep = 0;
  const maxStep = {max_steps};
  const config = {config_json};

  function resizeCanvas() {{
    const cw = container.clientWidth;
    const ch = container.clientHeight;
    if (cw <= 0 || ch <= 0) {{ setupCanvas('{canvas_id}', BASE_W, BASE_H); return; }}
    const dpr = window.devicePixelRatio || 1;
    const scale = cw / BASE_W;
    const scaledH = Math.min(Math.round(BASE_H * scale), ch);
    canvas.width = Math.round(cw * dpr);
    canvas.height = Math.round(scaledH * dpr);
    canvas.style.width = cw + 'px';
    canvas.style.height = scaledH + 'px';
    canvas.style.maxWidth = 'none';
    const c = canvas.getContext('2d');
    c.setTransform(1, 0, 0, 1, 0, 0);
    c.scale(scale * dpr, scale * dpr);
  }}
  resizeCanvas();

  const ctx = canvas.getContext('2d');

  function draw() {{
    if (typeof CanvasPresets !== 'undefined' && CanvasPresets['{preset_type}']) {{
      CanvasPresets['{preset_type}'](ctx, config, currentStep, BASE_W, BASE_H);
    }}
  }}

  draw();
  new ResizeObserver(() => {{ resizeCanvas(); draw(); }}).observe(container);
  document.addEventListener('remarp:theme-colors', () => draw());

  // Register slide actions for up/down navigation
  const slideEl = canvas.closest('.slide');
  if (slideEl && typeof SlideFramework !== 'undefined') {{
    const deckInstance = document.querySelector('.slide-deck')?.__framework;
    if (deckInstance) {{
      const slideIdx = Array.from(document.querySelectorAll('.slide')).indexOf(slideEl);
      if (slideIdx >= 0) {{
        deckInstance.slideActions = deckInstance.slideActions || {{}};
        deckInstance.slideActions[slideIdx] = {{
          down: function() {{
            if (currentStep >= maxStep) return false;
            currentStep++;
            resizeCanvas();
            draw();
            return true;
          }},
          up: function() {{
            if (currentStep <= 0) return false;
            currentStep--;
            resizeCanvas();
            draw();
            return true;
          }}
        }};
      }}
    }}
  }}
}})();'''

    def gen_notes_with_cues(self, note: Note) -> str:
        """Generate rich notes with cue data attributes."""
        if not note:
            return ''

        content = note.content

        # Add timing indicator
        if note.timing:
            content = f"[{note.timing}] {content}"

        # Add cue icons
        for cue in note.cues:
            cue_type = cue.get('type', '')
            icon = self.CUE_ICONS.get(cue_type, '')
            if icon:
                content = f"{icon} {content}"

        return content

    def gen_transition_css(self, transition: str) -> str:
        """Generate per-slide transition CSS from @transition directive."""
        transitions = {
            'fade': 'opacity var(--transition-normal)',
            'slide': 'transform var(--transition-normal), opacity var(--transition-normal)',
            'zoom': 'transform var(--transition-slow), opacity var(--transition-normal)',
            'none': 'none'
        }
        return transitions.get(transition, transitions['fade'])

    def _gen_cover_slide(self, slide: Slide) -> str:
        """Generate session cover slide using absolute positioning (§0a/§0b)."""
        content = slide.content
        # Consumed block placeholders (:::detail, :::css, ...) are not meta text.
        lines = [l for l in content.split('\n')
                 if l.strip() and not re.match(r'^\s*<!-- __BLOCK:[\w-]+:\d+__ -->\s*$', l)]

        title = ''
        subtitle = ''
        speaker_name = ''
        speaker_title = ''
        speaker_company = ''

        # Parse body content: headings first, then fallback text lines
        for line in lines:
            stripped = line.strip()
            if stripped.startswith('# '):
                title = self._convert_markdown(self._strip_block_prefix(stripped[2:].strip()))
            elif stripped.startswith('## '):
                subtitle = self._convert_markdown(stripped[3:].strip())
            elif not title:
                continue  # skip lines before title
            elif not subtitle:
                subtitle = self._convert_markdown(stripped)
            elif not speaker_name:
                speaker_name = stripped
            elif not speaker_title:
                speaker_title = stripped
            elif not speaker_company:
                speaker_company = stripped

        # Directives override body-parsed values (if present)
        speaker_name = slide.directives.get('speaker', '') or speaker_name
        speaker_title = slide.directives.get('speaker-title', '') or speaker_title
        speaker_company = slide.directives.get('company', '') or speaker_company

        # Check for PPTX background and badge in directives
        pptx_bg = (slide.directives.get('background', '') or self.cover_background
                   ).replace('../common/', './common/')
        badge_src = slide.directives.get('badge', '').replace('../common/', './common/')

        # Determine background style: gradient vs image URL
        is_gradient = pptx_bg.startswith('linear-gradient') or pptx_bg.startswith('radial-gradient')

        if pptx_bg and not is_gradient:
            bg_style = f"background:url('{pptx_bg}') center/cover no-repeat"
        elif is_gradient:
            bg_style = f"background:{pptx_bg}"
        else:
            bg_style = "background:linear-gradient(135deg, #16212f 0%, #0f1b2a 55%, #14243a 100%)"

        # Layout and type live in theme.css (.rp-cover-*); only the background stays
        # inline, so decks can keep selecting a cover by its image URL.
        plain = '' if pptx_bg else ' rp-cover-plain'
        speaker_html = ''
        if speaker_name:
            speaker_html = f'''<div class="rp-cover-speaker{plain}">
    <p class="rp-cover-speaker-name">{speaker_name}</p>
    <p class="rp-cover-speaker-title">{speaker_title}</p>
    <p class="rp-cover-speaker-company">{speaker_company}</p>
  </div>'''

        subtitle_html = f'<p class="rp-cover-subtitle{plain}">{subtitle}</p>' if subtitle else ''

        if pptx_bg:
            # §0a — PPTX-style cover with absolute positioning
            badge_html = f'<img class="rp-cover-badge" src="{badge_src}" alt="" />' if badge_src else ''

            return f'''<div class="slide" style="{bg_style}; padding:0; overflow:hidden;">
  <h1 class="rp-cover-title">{title}</h1>
  {subtitle_html}
  {speaker_html}
  {badge_html}
</div>'''

        # §0b — CSS-only cover with absolute positioning
        return f'''<div class="slide" style="{bg_style}; padding:0; overflow:hidden;">
  <div class="rp-cover-glow"></div>
  <div class="rp-cover-rule"></div>
  <h1 class="rp-cover-title rp-cover-plain">{title}</h1>
  {subtitle_html}
  {speaker_html}
</div>'''

    def _gen_title_slide(self, slide: Slide) -> str:
        """Generate title slide HTML."""
        content = slide.content
        # Consumed block placeholders (:::detail, :::css, ...) are not meta text.
        lines = [l for l in content.split('\n')
                 if l.strip() and not re.match(r'^\s*<!-- __BLOCK:[\w-]+:\d+__ -->\s*$', l)]

        title = ''
        subtitle = ''
        meta = ''

        for line in lines:
            if line.startswith('# '):
                title = self._convert_markdown(line[2:].strip())
            elif line.startswith('## '):
                subtitle = self._convert_markdown(line[3:].strip())
            elif line.strip() and not title:
                continue
            elif line.strip():
                meta = self._convert_markdown(line.strip())

        parts = [f'<h1>{title}</h1>']
        if subtitle:
            parts.append(f'<p class="subtitle">{subtitle}</p>')
        if meta:
            parts.append(f'<p class="meta">{meta}</p>')

        return f'''<div class="slide title-slide">
  {chr(10).join("  " + p for p in parts)}
</div>'''

    def _gen_content_slide(self, slide: Slide) -> str:
        """Generate content slide HTML."""
        content, literals = _mask_code_fences(slide.content)
        lines = content.split('\n')

        heading = ''
        body_lines = []

        for line in lines:
            if line.startswith('## '):
                heading = self._convert_markdown(line[3:].strip())
            elif line.startswith('# '):
                heading = self._convert_markdown(line[2:].strip())
            else:
                body_lines.append(line)

        # Handle columns if present
        if slide.columns:
            body_html = self.gen_column_layout(slide.columns)
        else:
            body_html = self._parse_body_content(_restore_literals('\n'.join(body_lines), literals).split('\n'))

        header_html = f'<div class="slide-header" data-remarp-id="s{slide.index}-header"><h2>{heading}</h2></div>' if heading else ''

        # Apply transition if specified
        transition = slide.directives.get('transition', '')
        style_attr = ''
        if transition:
            style_attr = f' style="transition: {self.gen_transition_css(transition)}"'

        return f'''<div class="slide"{style_attr}>
  {header_html}
  <div class="slide-body" data-remarp-id="s{slide.index}-body">
    {body_html}
  </div>
</div>'''

    def _gen_compare_slide(self, slide: Slide) -> str:
        """Generate compare slide HTML.

        For 2 options: side-by-side col-2 layout with both visible, toggle highlights selected.
        For 3+ options: toggle buttons with one section visible at a time.
        """
        content = slide.content
        lines = content.split('\n')

        heading = ''
        sections: Dict[str, List[str]] = {}
        current_section = None

        for line in lines:
            if line.startswith('## '):
                heading = self._convert_markdown(line[3:].strip())
            elif line.startswith('### '):
                current_section = line[4:].strip()
                sections[current_section] = []
            elif current_section:
                sections[current_section].append(line)

        # Fallback: if sections empty but slide.columns has data, use columns
        if not sections and slide.columns:
            for side, col_content in slide.columns:
                col_lines = col_content.split('\n')
                col_heading = None
                for cl in col_lines:
                    if cl.startswith('### '):
                        col_heading = cl[4:].strip()
                        sections[col_heading] = []
                    elif col_heading is not None:
                        sections[col_heading].append(cl)
            if not heading:
                for line in lines:
                    if line.startswith('## '):
                        heading = self._convert_markdown(line[3:].strip())
                        break

        is_side_by_side = len(sections) == 2

        # Generate toggle buttons and content
        buttons = []
        contents = []
        first = True
        col_idx = 0  # 0=left, 1=right for side-by-side

        for section_name, section_lines in sections.items():
            slug = re.sub(r'[^a-z0-9]+', '-', section_name.lower()).strip('-')
            if not slug:
                slug = f'tab-{len(buttons)}'
            active = ' active' if first else ''

            buttons.append(
                f'<button class="compare-btn{active}" data-compare="{slug}">{section_name}</button>'
            )

            section_html = self._parse_body_content(section_lines)
            if is_side_by_side:
                highlight = ' compare-highlight' if first else ''
                col_id = 'left' if col_idx == 0 else 'right'
                contents.append(
                    f'<div class="card compare-content active{highlight}" data-compare="{slug}" data-remarp-id="s{slide.index}-{col_id}">\n<h3 style="color:var(--text-accent);margin-bottom:.5rem">{section_name}</h3>\n{section_html}\n</div>'
                )
                col_idx += 1
            else:
                contents.append(
                    f'<div class="compare-content{active}" data-compare="{slug}">\n{section_html}\n</div>'
                )
            first = False

        header_html = f'<div class="slide-header" data-remarp-id="s{slide.index}-header"><h2>{heading}</h2></div>' if heading else ''
        mode_attr = ' data-compare-mode="side-by-side"' if is_side_by_side else ''

        if is_side_by_side:
            return f'''<div class="slide">
  {header_html}
  <div class="slide-body" data-remarp-id="s{slide.index}-body"{mode_attr}>
    <div class="compare-toggle">
      {chr(10).join("      " + b for b in buttons)}
    </div>
    <div class="col-2" style="flex:1">
      {chr(10).join("      " + c for c in contents)}
    </div>
  </div>
</div>'''
        else:
            return f'''<div class="slide">
  {header_html}
  <div class="slide-body" data-remarp-id="s{slide.index}-body">
    <div class="compare-toggle">
      {chr(10).join("      " + b for b in buttons)}
    </div>
    {chr(10).join(contents)}
  </div>
</div>'''

    def _gen_tabs_slide(self, slide: Slide) -> str:
        """Generate tabs slide HTML with proper tab switching."""
        content = slide.content
        lines = content.split('\n')

        heading = ''
        sections: Dict[str, List[str]] = {}
        current_section = None

        # Prefer pre-parsed tab_blocks from the stack parser (handles nesting)
        if slide.tab_blocks:
            for line in lines:
                if line.startswith('## '):
                    heading = self._convert_markdown(line[3:].strip())
                    break
            for blk in slide.tab_blocks:
                title_match = re.match(r'"([^"]+)"', blk.args)
                title = title_match.group(1) if title_match else blk.args or f'Tab {len(sections) + 1}'
                sections[title] = blk.content.split('\n')
        else:
            # Fallback: line-by-line parsing for legacy content
            has_tab_blocks = any(re.match(r'^:::\s*tab\s+"', line) for line in lines)

            for line in lines:
                if line.startswith('## '):
                    heading = self._convert_markdown(line[3:].strip())
                elif has_tab_blocks:
                    tab_match = re.match(r'^:::\s*tab\s+"([^"]+)"', line)
                    if tab_match:
                        current_section = tab_match.group(1)
                        sections[current_section] = []
                    elif line.strip() == ':::' and current_section is not None:
                        pass  # closing marker, skip
                    elif current_section is not None:
                        sections[current_section].append(line)
                elif line.startswith('### '):
                    current_section = line[4:].strip()
                    sections[current_section] = []
                elif current_section is not None:
                    sections[current_section].append(line)

        # Generate tab buttons and content panels
        buttons = []
        panels = []
        first = True

        for section_name, section_lines in sections.items():
            slug = re.sub(r'[^a-z0-9]+', '-', section_name.lower()).strip('-')
            if not slug:
                slug = f'tab-{len(buttons)}'
            active = ' active' if first else ''

            buttons.append(
                f'<button class="tab-btn{active}" data-tab="{slug}">{section_name}</button>'
            )

            section_html = self._parse_body_content(section_lines)
            panels.append(
                f'<div class="tab-content{active}" data-tab="{slug}">\n{section_html}\n</div>'
            )
            first = False

        header_html = f'<div class="slide-header" data-remarp-id="s{slide.index}-header"><h2>{heading}</h2></div>' if heading else ''

        return f'''<div class="slide">
  {header_html}
  <div class="slide-body" data-remarp-id="s{slide.index}-body">
    <div class="tab-bar">
      {chr(10).join("      " + b for b in buttons)}
    </div>
    {chr(10).join("    " + p for p in panels)}
  </div>
</div>'''

    def _gen_canvas_slide(self, slide: Slide) -> str:
        """Generate canvas slide HTML."""
        canvas_id = slide.params.get('canvas_id', f'canvas-{slide.index}')
        self.canvas_counter += 1

        content = slide.content
        lines = content.split('\n')
        heading = ''
        description_lines = []

        for line in lines:
            if line.startswith('## '):
                heading = self._convert_markdown(line[3:].strip())
            elif line.strip():
                description_lines.append(line)

        # Generate canvas JS from DSL elements
        canvas_js = ''
        if slide.canvas_elements:
            canvas_js = self.gen_canvas_from_dsl(canvas_id, slide.canvas_elements)

        header_html = f'<div class="slide-header" data-remarp-id="s{slide.index}-header"><h2>{heading}</h2></div>' if heading else ''

        # Check for mermaid elements
        for elem in slide.canvas_elements:
            if elem.element_type == 'mermaid':
                mermaid_code = elem.params.get('code', '')
                return f'''<div class="slide">
  {header_html}
  <div class="slide-body" data-remarp-id="s{slide.index}-body">
    <div class="canvas-container" data-remarp-id="s{slide.index}-canvas" style="flex:1">
      <div class="mermaid">{mermaid_code}</div>
    </div>
  </div>
</div>'''

        # Check for prompt elements (agent should replace before final build)
        for elem in slide.canvas_elements:
            if elem.element_type == 'prompt':
                prompt_text = elem.params.get('text', '').replace('<', '&lt;').replace('>', '&gt;')
                prompt_html = prompt_text.replace('\n', '<br>')
                return f'''<div class="slide">
  {header_html}
  <div class="slide-body" data-remarp-id="s{slide.index}-body">
    <div class="canvas-container" data-remarp-id="s{slide.index}-canvas" style="flex:1; display:flex; align-items:center; justify-content:center;">
      <!-- CANVAS_PROMPT: {prompt_text[:80]} -->
      <div style="text-align:left; color:#FF9900; padding:2rem; border:2px dashed #FF9900; border-radius:12px; max-width:700px; background:rgba(255,153,0,0.05);">
        <p style="font-size:1.1rem; font-weight:600; margin-bottom:0.8rem;">\U0001f4ac Diagram Prompt</p>
        <p style="font-size:0.95rem; line-height:1.6; opacity:0.85; white-space:pre-wrap;">{prompt_html}</p>
        <p style="font-size:0.75rem; opacity:0.4; margin-top:1rem; font-style:italic;">Run reactive-presentation-agent to resolve this prompt into a diagram</p>
      </div>
    </div>
  </div>
</div>'''

        canvas_html = f'''<div class="slide">
  {header_html}
  <div class="slide-body" data-remarp-id="s{slide.index}-body">
    <div class="canvas-container" data-remarp-id="s{slide.index}-canvas" style="flex:1">
      <canvas id="{canvas_id}"></canvas>
    </div>
  </div>
</div>'''

        if canvas_js:
            self.deferred_canvas_scripts.append(canvas_js)

        return canvas_html

    def _gen_quiz_slide(self, slide: Slide) -> str:
        """Generate quiz slide HTML."""
        content = slide.content
        lines = content.split('\n')

        heading = 'Quiz'
        quizzes = []
        current_question = None
        current_options = []

        for line in lines:
            if line.startswith('## '):
                heading = self._convert_markdown(line[3:].strip())
            elif line.startswith('**') and line.rstrip().endswith('**'):
                # New question (bold format)
                if current_question:
                    quizzes.append((current_question, current_options))
                current_question = self._convert_markdown(line.strip('*').strip())
                current_options = []
            elif line.startswith('### ') and not line.startswith('## '):
                # New question (### heading format, e.g. "### Q1. Question text")
                if current_question:
                    quizzes.append((current_question, current_options))
                current_question = self._convert_markdown(line[4:].strip())
                current_options = []
            elif re.match(r'^-?\s*\[[ x]\]', line):
                # Option (with or without leading hyphen)
                is_correct = '[x]' in line
                option_text = re.sub(r'^-?\s*\[[ x]\]\s*', '', line)
                current_options.append((self._convert_markdown(option_text), is_correct))

        # Don't forget last question
        if current_question:
            quizzes.append((current_question, current_options))

        quiz_html_parts = []
        for question, options in quizzes:
            self.quiz_counter += 1
            quiz_id = f's{slide.index}-q{self.quiz_counter}'

            options_html = '\n'.join(
                f'<button class="quiz-option" data-correct="{str(correct).lower()}">{text}</button>'
                for text, correct in options
            )

            quiz_html_parts.append(f'''<div class="quiz" data-quiz="{quiz_id}">
      <div class="quiz-question">{question}</div>
      <div class="quiz-options">
        {options_html}
      </div>
      <div class="quiz-feedback"></div>
    </div>''')

        return f'''<div class="slide">
  <div class="slide-header" data-remarp-id="s{slide.index}-header"><h2>{heading}</h2></div>
  <div class="slide-body" data-remarp-id="s{slide.index}-body" style="overflow-y:auto">
    {chr(10).join(quiz_html_parts)}
  </div>
</div>'''

    def _gen_code_slide(self, slide: Slide) -> str:
        """Generate code slide HTML."""
        content = slide.content
        lines = content.split('\n')

        heading = ''
        code_blocks = []
        fence = ''
        current_code = []
        current_lang = ''
        current_fname = ''
        current_highlight = ''

        for line in lines:
            if fence:
                if _fence_close(line, fence):
                    code_blocks.append((current_lang, current_fname, current_highlight, '\n'.join(current_code)))
                    current_code = []
                    fence = ''
                else:
                    current_code.append(line)
            elif line.startswith('## '):
                heading = self._convert_markdown(line[3:].strip())
            elif _fence_open(line):
                opener = _fence_open(line)
                fence = opener.group(1)
                current_lang, current_fname, current_highlight = self._parse_code_meta(opener.group(2).strip())
        if fence:
            code_blocks.append((current_lang, current_fname, current_highlight, '\n'.join(current_code)))

        # Generate highlighted code blocks
        code_html_parts = []
        for lang, filename, highlight, code in code_blocks:
            highlighted = self._highlight_code(code, lang, highlight)
            display_label = filename or lang
            label = f'<span class="code-label">{display_label}</span>' if display_label else ''
            code_html_parts.append(f'<div class="code-block">{label}{highlighted}</div>')

        header_html = f'<div class="slide-header" data-remarp-id="s{slide.index}-header"><h2>{heading}</h2></div>' if heading else ''

        return f'''<div class="slide">
  {header_html}
  <div class="slide-body" data-remarp-id="s{slide.index}-body">
    {chr(10).join(code_html_parts)}
  </div>
</div>'''

    def _highlight_code(self, code: str, lang: str, highlight: str = '') -> str:
        """Basic syntax highlighting with optional line highlighting."""
        # Escape HTML first
        code = code.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;')

        # Use placeholders to avoid nested replacements
        placeholders = []

        def save_placeholder(match_text: str, css_class: str) -> str:
            idx = len(placeholders)
            placeholders.append(f'<span class="{css_class}">{match_text}</span>')
            return f'\x00{idx}\x00'

        # Comments first (they take precedence)
        def replace_comment(m):
            return save_placeholder(m.group(1), 'comment')
        code = re.sub(r'(//.*?)$', replace_comment, code, flags=re.MULTILINE)
        # Only match # comments if not in YAML context (line starts with #)
        if lang not in ['yaml', 'yml']:
            code = re.sub(r'(#.*?)$', replace_comment, code, flags=re.MULTILINE)
        else:
            # In YAML, only lines starting with # are comments
            code = re.sub(r'^(\s*#.*?)$', replace_comment, code, flags=re.MULTILINE)

        # Strings
        def replace_string(m):
            return save_placeholder(m.group(1), 'string')
        code = re.sub(r'(".*?")', replace_string, code)
        code = re.sub(r"('.*?')", replace_string, code)

        # Keywords
        keywords = r'\b(function|const|let|var|if|else|for|while|return|import|export|from|class|def|async|await|true|false|null|None|True|False)\b'
        def replace_keyword(m):
            return save_placeholder(m.group(1), 'keyword')
        code = re.sub(keywords, replace_keyword, code)

        # YAML/JSON keys - match word followed by colon, but not if already placeholdered
        def replace_key(m):
            # Skip if the key part contains a placeholder
            if '\x00' in m.group(2):
                return m.group(0)
            return m.group(1) + save_placeholder(m.group(2), 'key') + m.group(3)
        code = re.sub(r'^(\s*)([a-zA-Z_][\w-]*)(:)', replace_key, code, flags=re.MULTILINE)

        # Restore placeholders
        for idx, replacement in enumerate(placeholders):
            code = code.replace(f'\x00{idx}\x00', replacement)

        # Apply line highlighting if specified
        if highlight:
            hl_lines = self._parse_highlight_ranges(highlight)
            lines = code.split('\n')
            code = '\n'.join(
                f'<span class="hl-line">{l}</span>' if (i + 1) in hl_lines else l
                for i, l in enumerate(lines)
            )

        return code

    def _parse_code_meta(self, lang_meta: str) -> Tuple[str, str, str]:
        """Parse code fence metadata: 'yaml {filename="x.yaml" highlight="3-5"}'
        Returns (lang, filename, highlight_spec)."""
        lang = lang_meta.split()[0] if lang_meta else ''
        # Strip any {...} block from lang in case it's "yaml{filename=...}"
        lang = re.sub(r'\{.*', '', lang).strip()
        fname_match = re.search(r'filename="([^"]+)"', lang_meta)
        hl_match = re.search(r'highlight="([^"]+)"', lang_meta)
        filename = fname_match.group(1) if fname_match else ''
        highlight = hl_match.group(1) if hl_match else ''
        return lang, filename, highlight

    def _parse_highlight_ranges(self, spec: str) -> set:
        """Parse highlight spec like '1,3-5,8' into a set of line numbers {1,3,4,5,8}."""
        lines_set = set()
        for part in spec.split(','):
            part = part.strip()
            if '-' in part:
                try:
                    start, end = part.split('-', 1)
                    lines_set.update(range(int(start), int(end) + 1))
                except ValueError:
                    pass
            elif part.isdigit():
                lines_set.add(int(part))
        return lines_set

    def _gen_checklist_slide(self, slide: Slide) -> str:
        """Generate checklist slide HTML with expandable code blocks."""
        content = slide.content
        lines = content.split('\n')

        heading = ''
        items = []  # list of (text, detail_html_or_None)
        current_item_text = None
        current_detail_lines = []
        in_code_block = False
        code_lang = ''
        code_lines = []

        def _flush_item():
            nonlocal current_item_text, current_detail_lines
            if current_item_text is not None:
                detail_html = None
                if current_detail_lines:
                    detail_html = self._parse_body_content(current_detail_lines)
                items.append((current_item_text, detail_html))
                current_item_text = None
                current_detail_lines = []

        for line in lines:
            if line.startswith('## '):
                heading = self._convert_markdown(line[3:].strip())
                continue

            if in_code_block:
                if line.strip().startswith('```'):
                    in_code_block = False
                    current_detail_lines.append('```' + code_lang)
                    current_detail_lines.extend(code_lines)
                    current_detail_lines.append('```')
                    code_lines = []
                    code_lang = ''
                else:
                    code_lines.append(line)
                continue

            if re.match(r'^[-*]\s', line):
                _flush_item()
                item_text = re.sub(r'^[-*]\s+', '', line)
                # Strip checkbox markers if present
                item_text = re.sub(r'^\[[ x]\]\s*', '', item_text)
                current_item_text = item_text
            elif line.strip().startswith('```') and current_item_text is not None:
                in_code_block = True
                code_lang = line.strip()[3:].strip()
                code_lines = []
            elif current_item_text is not None and line.strip():
                current_detail_lines.append(line)

        _flush_item()

        # Generate HTML
        item_htmls = []
        for i, (text, detail) in enumerate(items):
            has_detail = ' has-detail' if detail else ''
            detail_div = f'\n      <div class="checklist-detail">{detail}</div>' if detail else ''
            item_htmls.append(
                f'<li class="{has_detail.strip()}" data-remarp-id="s{slide.index}-li-{i}"><span class="check"></span> <span class="checklist-text">{self._convert_markdown(text)}</span>{detail_div}</li>'
            )

        header_html = f'<div class="slide-header" data-remarp-id="s{slide.index}-header"><h2>{heading}</h2></div>' if heading else ''

        return f'''<div class="slide">
  {header_html}
  <div class="slide-body" data-remarp-id="s{slide.index}-body">
    <ul class="checklist">
      {chr(10).join("      " + item for item in item_htmls)}
    </ul>
  </div>
</div>'''

    def _gen_timeline_slide(self, slide: Slide) -> str:
        """Generate timeline slide HTML with dynamic sizing, descriptions, and keyboard nav.

        Supports two input formats:
        1. ### headings with description lines below
        2. Numbered list items (1. Step text) as fallback
        """
        content = slide.content
        lines = content.split('\n')

        heading = ''
        steps = []
        current_step_title = None
        current_step_desc_lines = []

        def _flush_step():
            nonlocal current_step_title, current_step_desc_lines
            if current_step_title is not None:
                desc = ' '.join(l.strip() for l in current_step_desc_lines if l.strip())
                steps.append({'title': current_step_title, 'desc': desc})
                current_step_title = None
                current_step_desc_lines = []

        for line in lines:
            if line.startswith('## '):
                heading = self._convert_markdown(line[3:].strip())
            elif line.startswith('### '):
                _flush_step()
                current_step_title = line[4:].strip()
            elif re.match(r'^\d+\.\s', line):
                # Numbered items always start a NEW step — this check must run
                # before the description-collector below, or every item after
                # the first gets swallowed into step 1's description.
                _flush_step()
                step_text = re.sub(r'^\d+\.\s+', '', line)
                # Support "**Title** — description" format
                bold_match = re.match(r'\*\*(.+?)\*\*\s*[-—]\s*(.*)', step_text)
                if bold_match:
                    current_step_title = bold_match.group(1)
                    current_step_desc_lines = [bold_match.group(2)] if bold_match.group(2) else []
                else:
                    steps.append({'title': step_text, 'desc': ''})
            elif current_step_title is not None:
                current_step_desc_lines.append(line)

        _flush_step()

        # Dynamic dot sizing based on step count
        n = len(steps)
        if n <= 3:
            dot_size = '2rem'
            font_size = '0.9rem'
            label_width = '6rem'
        elif n <= 5:
            dot_size = '1.67rem'
            font_size = '0.82rem'
            label_width = '5rem'
        elif n <= 7:
            dot_size = '1.33rem'
            font_size = '0.75rem'
            label_width = '4.5rem'
        else:
            dot_size = '1rem'
            font_size = '0.7rem'
            label_width = '4rem'

        # Build timeline HTML
        timeline_parts = []
        for i, step in enumerate(steps):
            step_num = i + 1
            desc_html = f'<div class="timeline-desc">{self._convert_markdown(step["desc"])}</div>' if step['desc'] else ''
            timeline_parts.append(f'''<div class="timeline-step" data-step="{step_num}" data-remarp-id="s{slide.index}-step-{i}">
      <div class="timeline-dot" style="width:{dot_size};height:{dot_size};font-size:{font_size}">{step_num}</div>
      <div class="timeline-label" style="max-width:{label_width}">{self._convert_markdown(step["title"])}</div>
      {desc_html}
    </div>''')

            if i < n - 1:
                timeline_parts.append('<div class="timeline-connector"></div>')

        header_html = f'<div class="slide-header" data-remarp-id="s{slide.index}-header"><h2>{heading}</h2></div>' if heading else ''

        # Timeline step navigation JS (inline)
        timeline_js = ''
        if n > 0:
            timeline_js = f'''
<script>(function() {{
  const slide = document.currentScript.closest('.slide');
  if (!slide) return;
  const steps = slide.querySelectorAll('.timeline-step');
  const connectors = slide.querySelectorAll('.timeline-connector');
  let current = 0;
  function update() {{
    steps.forEach((s, i) => {{
      s.classList.remove('active', 'done');
      if (i < current) s.classList.add('done');
      else if (i === current) s.classList.add('active');
    }});
    connectors.forEach((c, i) => {{
      c.classList.toggle('done', i < current);
    }});
  }}
  update();
  slide.__canvasStep = function(dir) {{
    if (dir === 'next' && current < {n - 1}) current++;
    else if (dir === 'prev' && current > 0) current--;
    else return (dir === 'next') ? false : false;
    update();
    return current;
  }};
  slide.dataset.slideAction = 'canvas-step';
  slide.dataset.canvasMaxStep = '{n - 1}';
}})();</script>'''

        return f'''<div class="slide">
  {header_html}
  <div class="slide-body" data-remarp-id="s{slide.index}-body">
    <div class="timeline">
      {chr(10).join("      " + p for p in timeline_parts)}
    </div>
  </div>
  {timeline_js}
</div>'''

    def _gen_agenda_slide(self, slide: Slide) -> str:
        """Generate agenda slide HTML with numbered dots, connectors, and time labels.

        Supports:
        - Numbered list: 1. Title (duration)
        - Break items: - Break (duration) or - 휴식 (duration)
        - @timing directive for subtitle (e.g., "총 40분 세션")
        - Callout text after the list (lines starting with >)
        """
        content = slide.content
        lines = content.split('\n')

        heading = ''
        subtitle = ''
        steps = []
        callout_lines = []

        timing = slide.directives.get('timing', '')
        if timing:
            subtitle = f'총 {timing} 세션'

        for line in lines:
            if line.startswith('## '):
                heading = self._convert_markdown(line[3:].strip())
            elif re.match(r'^[-*]\s+(Break|break|휴식)', line):
                step_text = re.sub(r'^[-*]\s+', '', line).strip()
                dur_match = re.search(r'[\(\{](\d+\s*분?|[\d]+\s*min)[\)\}]', step_text)
                duration = dur_match.group(1) if dur_match else ''
                steps.append({'title': 'Break', 'duration': duration, 'is_break': True})
            elif re.match(r'^(\d+\.|-|\*)\s', line):
                step_text = re.sub(r'^(\d+\.|-|\*)\s+', '', line).strip()
                # Extract duration in parentheses or curly braces
                dur_match = re.search(r'[\(\{](\d+\s*분?|[\d]+\s*min)[\)\}]', step_text)
                duration = dur_match.group(1) if dur_match else ''
                title = re.sub(r'\s*[\(\{](\d+\s*분?|[\d]+\s*min)[\)\}]\s*', '', step_text).strip()
                steps.append({'title': title, 'duration': duration, 'is_break': False})
            elif line.startswith('>'):
                callout_lines.append(line.lstrip('> ').strip())

        n = len(steps)

        # Build agenda steps HTML
        step_parts = []
        step_num = 0
        for i, step in enumerate(steps):
            if step['is_break']:
                dot_content = '☕'
                step_class = ' break'
            else:
                step_num += 1
                dot_content = str(step_num)
                step_class = ' active' if step_num == 1 else ''

            connector = f'<div class="agenda-connector"></div>' if i < n - 1 else ''
            dur_html = f'<span>{step["duration"]}</span>' if step['duration'] else ''

            step_parts.append(f'''<div class="agenda-step{step_class}">
          <div class="agenda-dot">{dot_content}</div>
          {connector}
          <div class="agenda-label">
            <strong>{self._convert_markdown(step["title"])}</strong>
            {dur_html}
          </div>
        </div>''')

        header_html = ''
        if heading:
            sub_html = f'<p class="subtitle">{subtitle}</p>' if subtitle else ''
            header_html = f'<div class="slide-header" data-remarp-id="s{slide.index}-header"><h2>{heading}</h2>{sub_html}</div>'

        callout_html = ''
        if callout_lines:
            callout_text = ' '.join(callout_lines)
            callout_html = f'<div class="callout callout-info" style="margin-top: 1.5rem;">{self._convert_markdown(callout_text)}</div>'

        # Agenda step navigation JS (inline) — mirrors timeline pattern
        agenda_js = ''
        if step_num > 0:
            agenda_js = f'''
<script>(function() {{
  const slide = document.currentScript.closest('.slide');
  if (!slide) return;
  const steps = slide.querySelectorAll('.agenda-step:not(.break)');
  const connectors = slide.querySelectorAll('.agenda-connector');
  let current = 0;
  function update() {{
    steps.forEach((s, i) => {{
      s.classList.remove('active', 'done');
      if (i < current) s.classList.add('done');
      else if (i === current) s.classList.add('active');
    }});
    connectors.forEach((c, i) => {{
      c.classList.toggle('done', i < current);
    }});
  }}
  update();
  slide.__canvasStep = function(dir) {{
    if (dir === 'next' && current < steps.length - 1) current++;
    else if (dir === 'prev' && current > 0) current--;
    else return false;
    update();
    return current;
  }};
  slide.dataset.slideAction = 'canvas-step';
  slide.dataset.canvasMaxStep = String(steps.length - 1);
}})();</script>'''

        return f'''<div class="slide">
  {header_html}
  <div class="slide-body" data-remarp-id="s{slide.index}-body">
    <div class="agenda-timeline">
      {chr(10).join("      " + p for p in step_parts)}
    </div>
    {callout_html}
  </div>
  {agenda_js}
</div>'''

    def _gen_steps_slide(self, slide: Slide) -> str:
        """Generate steps slide HTML for agenda/process visualization.

        Supports:
        - ### headings with description lines below
        - Numbered list items (1. **Title** — desc)
        - @steps-shape: circle|rect|icon
        - @steps-layout: horizontal|vertical
        - @steps-icon: path to icon
        """
        content = slide.content
        lines = content.split('\n')

        heading = ''
        steps = []
        current_step_title = None
        current_step_desc_lines = []

        def _flush_step():
            nonlocal current_step_title, current_step_desc_lines
            if current_step_title is not None:
                desc = ' '.join(l.strip() for l in current_step_desc_lines if l.strip())
                steps.append({'title': current_step_title, 'desc': desc})
                current_step_title = None
                current_step_desc_lines = []

        for line in lines:
            if line.startswith('## '):
                heading = self._convert_markdown(line[3:].strip())
            elif line.startswith('### '):
                _flush_step()
                current_step_title = line[4:].strip()
            elif re.match(r'^\d+\.\s', line):
                _flush_step()
                step_text = re.sub(r'^\d+\.\s+', '', line)
                bold_match = re.match(r'\*\*(.+?)\*\*\s*[-—]\s*(.*)', step_text)
                if bold_match:
                    current_step_title = bold_match.group(1)
                    current_step_desc_lines = [bold_match.group(2)] if bold_match.group(2) else []
                else:
                    steps.append({'title': step_text, 'desc': ''})
            elif current_step_title is not None:
                current_step_desc_lines.append(line)

        _flush_step()

        # Read directives
        shape = slide.directives.get('steps-shape', 'circle')  # circle|rect|icon
        layout = slide.directives.get('steps-layout', 'horizontal')  # horizontal|vertical
        icon_path = slide.directives.get('steps-icon', '')

        n = len(steps)

        # Build steps HTML
        step_parts = []
        for i, step in enumerate(steps):
            # Marker content
            if shape == 'icon' and icon_path:
                marker_html = f'<img src="{icon_path}" alt="">'
            else:
                marker_html = str(i + 1)

            desc_html = f'<div class="step-desc">{self._convert_markdown(step["desc"])}</div>' if step['desc'] else ''

            # Check for {.click} in title
            has_click = '{.click}' in step['title']
            title_clean = step['title'].replace('{.click}', '').strip()
            frag_class = ' fragment fade-in' if has_click else ''

            step_parts.append(f'''<div class="step-item{frag_class}" data-remarp-id="s{slide.index}-step-{i}">
      <div class="step-marker">{marker_html}</div>
      <div class="step-label">{self._convert_markdown(title_clean)}</div>
      {desc_html}
    </div>''')

            if i < n - 1:
                step_parts.append('<div class="step-connector"></div>')

        header_html = f'<div class="slide-header" data-remarp-id="s{slide.index}-header"><h2>{heading}</h2></div>' if heading else ''

        return f'''<div class="slide">
  {header_html}
  <div class="slide-body" data-remarp-id="s{slide.index}-body">
    <div class="steps-container steps--{layout} steps--{shape}">
      {chr(10).join("      " + p for p in step_parts)}
    </div>
  </div>
</div>'''

    def _gen_slider_slide(self, slide: Slide) -> str:
        """Generate slider slide HTML."""
        content = slide.content
        lines = content.split('\n')

        heading = ''
        body_lines = []

        for line in lines:
            if line.startswith('## '):
                heading = self._convert_markdown(line[3:].strip())
            else:
                body_lines.append(line)

        body_html = self._parse_body_content(body_lines)

        # Get slider params from directives
        slider_id = slide.directives.get('slider-id', f'slider-{self.quiz_counter}')
        min_val = slide.directives.get('min', '0')
        max_val = slide.directives.get('max', '100')
        default_val = slide.directives.get('value', '50')
        label = slide.directives.get('label', 'Value')

        header_html = f'<div class="slide-header" data-remarp-id="s{slide.index}-header"><h2>{heading}</h2></div>' if heading else ''

        return f'''<div class="slide">
  {header_html}
  <div class="slide-body" data-remarp-id="s{slide.index}-body">
    <div class="slider-container">
      <label>{label}:</label>
      <input type="range" id="{slider_id}" min="{min_val}" max="{max_val}" value="{default_val}">
      <span class="slider-value" id="{slider_id}-val">{default_val}</span>
    </div>
    <div id="{slider_id}-output">
      {body_html}
    </div>
  </div>
</div>'''

    def _gen_cards_slide(self, slide: Slide) -> str:
        """Generate cards slide HTML."""
        content = slide.content
        lines = content.split('\n')

        heading = ''
        cards = []
        current_card = None

        for line in lines:
            if line.startswith('## '):
                heading = self._convert_markdown(line[3:].strip())
            elif line.startswith('### '):
                if current_card:
                    cards.append(current_card)
                current_card = {'title': line[4:].strip(), 'content': []}
            elif current_card and line.strip():
                current_card['content'].append(line)

        if current_card:
            cards.append(current_card)

        # Generate card HTML
        cards_html = []
        columns = int(slide.directives.get('columns', '3'))

        for i, card in enumerate(cards):
            card_content = self._parse_body_content(card['content'])
            cards_html.append(f'''<div class="card" data-remarp-id="s{slide.index}-card-{i}">
      <div class="card-title">{card['title']}</div>
      {card_content}
    </div>''')

        header_html = f'<div class="slide-header" data-remarp-id="s{slide.index}-header"><h2>{heading}</h2></div>' if heading else ''

        # grid-vcenter: sparse card rows center in the remaining slide height
        # instead of hugging the header (auto margins collapse to 0 on overflow)
        return f'''<div class="slide">
  {header_html}
  <div class="slide-body" data-remarp-id="s{slide.index}-body">
    <div class="col-{columns} grid-vcenter">
      {chr(10).join("      " + c for c in cards_html)}
    </div>
  </div>
</div>'''

    def _gen_thankyou_slide(self, slide: Slide) -> str:
        """Generate thank you slide HTML."""
        content = slide.content
        # Filter out headings, links (used for nav), and directives from content lines
        lines = [l for l in content.split('\n') if l.strip()
                 and not l.strip().startswith('#')
                 and not l.strip().startswith('[')
                 and not l.strip().startswith('@')]

        # Use first content line as subtitle, or @message directive
        default_msg = lines[0] if lines else ''
        message = slide.directives.get('message', default_msg)
        toc_href = slide.directives.get('toc', 'index.html')
        next_href = slide.directives.get('next', '')
        next_label = slide.directives.get('next-label', '다음')
        more_href = slide.directives.get('more', '')
        more_label = slide.directives.get('more-label', '더 많은 예제보기 →')

        # Check if this is the final block
        is_final = not next_href

        buttons = []
        if is_final:
            buttons.append(f'<a href="{toc_href}" class="btn btn-primary btn-sm">← 목차로 돌아가기</a>')
        else:
            buttons.append(f'<a href="{toc_href}" class="btn btn-sm">← 목차로 돌아가기</a>')
            buttons.append(f'<a href="{next_href}" class="btn btn-primary btn-sm">{next_label} →</a>')
        if more_href:
            buttons.append(f'<a href="{more_href}" target="_blank" rel="noopener" class="btn btn-sm">{more_label}</a>')

        congrats = '<p class="rp-ending-note">수고하셨습니다!</p>' if is_final else ''

        return f'''<div class="slide">
  <div class="center-content rp-ending">
    <h1 class="rp-ending-title">Thank You</h1>
    <p class="rp-ending-message">{message}</p>
    {congrats}
    <div class="rp-ending-actions">
      {chr(10).join("      " + b for b in buttons)}
    </div>
  </div>
</div>'''

    def _gen_iframe_slide(self, slide: Slide) -> str:
        """Generate iframe embed slide HTML.

        Markdown format:
            ---
            @type: iframe

            ## Optional Title

            src: path/to/file.html

            :::notes
            Speaker notes here
            :::
        """
        content = slide.content
        title_html = ''
        src = ''

        # Extract title from heading
        title_match = re.search(r'^##?\s+(.+)$', content, re.MULTILINE)
        if title_match:
            title_text = self._convert_markdown(title_match.group(1).strip())
            title_html = f'<h2 style="position:absolute;top:12px;left:24px;right:24px;color:var(--text-primary);font-size:1.3rem;z-index:2;pointer-events:none;text-shadow:0 1px 4px rgba(0,0,0,0.6);">{title_text}</h2>'

        # Extract src from directive or body
        src = slide.directives.get('src', '')
        if not src:
            src_match = re.search(r'^src:\s*(.+)$', content, re.MULTILINE)
            if src_match:
                src = src_match.group(1).strip()

        if not src:
            return f'''<div class="slide">
  <div style="display:flex;align-items:center;justify-content:center;height:100%;color:var(--text-muted);">
    <p>iframe slide: no <code>src</code> specified</p>
  </div>
</div>'''

        return f'''<div class="slide" style="padding:0;overflow:hidden;">
  {title_html}
  <iframe src="{src}" style="width:100%;height:100%;border:none;display:block;" loading="lazy" sandbox="allow-scripts allow-same-origin" title="Embedded content"></iframe>
</div>'''

    def wrap_html(self, title: str, slides_html: str, notes: Dict[int, Note],
                  config: Dict[str, Any], canvas_scripts: List[str] = None,
                  source_file: str = '', block_name: str = '') -> str:
        """Wrap slides in full HTML template with key config injection."""
        # Build notes JavaScript
        notes_entries = []
        for idx, note in notes.items():
            note_text = self.gen_notes_with_cues(note)
            notes_entries.append(f'{idx + 1}: {_json_for_script(note_text)}')

        notes_js = ',\n    '.join(notes_entries)
        notes_block = f'const presenterNotes = {{\n    {notes_js}\n  }};' if notes else 'const presenterNotes = {};'

        # Key config from frontmatter
        key_config = config.get('keys', {})
        key_config_js = ''
        if key_config:
            key_config_js = f'window.__remarpKeys = {_json_for_script(key_config)};'

        # Theme paths - check config for theme directory (set by RemarpProjectBuilder)
        # Assets are copied to output_dir/common/pptx-theme/ by _copy_theme_assets_to_output()
        theme_override = ''
        theme_dir = config.get('_theme_dir', self.theme_dir)
        # Check source theme dir OR already-copied output location
        if theme_dir and os.path.exists(os.path.join(theme_dir, 'theme-override.css')):
            theme_override = '<link rel="stylesheet" href="./common/pptx-theme/theme-override.css">'
        elif self.output_dir and (self.output_dir / 'common' / 'pptx-theme' / 'theme-override.css').exists():
            theme_override = '<link rel="stylesheet" href="./common/pptx-theme/theme-override.css">'

        # Logo config — check top-level first, then fall back to theme.* nested keys
        theme_cfg = config.get('theme', {})
        if not isinstance(theme_cfg, dict):   # str/list/None → ignore (defensive)
            theme_cfg = {}
        logo_src = config.get('logoSrc', '') or config.get('logo', '') or theme_cfg.get('logo', '')
        footer = config.get('footer', '') or theme_cfg.get('footer', '')
        pagination = config.get('pagination', theme_cfg.get('pagination', True))

        deck_theme_class = _deck_theme_class(config)

        # Optional dark-slide logo (white/light logo shown on theme-dark slides).
        logo_dark = config.get('logoDark', '') or theme_cfg.get('logoDark', '')
        logo_js = f"logoSrc: {_json_for_script(logo_src)}," if logo_src else ''
        logo_dark_js = f"logoDarkSrc: {_json_for_script(logo_dark)}," if logo_dark else ''
        footer_js = f"footer: {_json_for_script(footer)}," if footer else ''
        pagination_js = f"pagination: {'true' if pagination else 'false'},"

        # Canvas deferred scripts (must load after animation-utils.js)
        canvas_scripts_html = ''
        if canvas_scripts:
            canvas_scripts_html = '\n'.join(
                f'<script>\n{js}\n</script>' for js in canvas_scripts
            )

        # Mermaid CDN injection — diagram theme follows the deck theme
        # (light default was unreadable with the old hardcoded 'dark').
        mermaid_script = ''
        if config.get('_has_mermaid'):
            mermaid_theme = 'dark' if 'theme-dark' in deck_theme_class else 'neutral'
            mermaid_script = f'''<script src="https://cdn.jsdelivr.net/npm/mermaid@11/dist/mermaid.min.js"></script>
<script>mermaid.initialize({{startOnLoad:true, theme:'{mermaid_theme}'}});</script>'''

        # Theme config injection (use same fallback logic as logo/footer above)
        theme_js = ''
        theme_colors = config.get('_theme_colors', {})
        theme_footer = footer  # reuse already-resolved footer from above
        theme_pagination = pagination  # reuse already-resolved pagination
        theme_fonts = {}
        theme_slide_size = config.get('_slide_size', {})
        if theme_colors or theme_footer or theme_slide_size:
            theme_data = {
                'colors': theme_colors,
                'footer': theme_footer,
                'pagination': theme_pagination,
                'fonts': theme_fonts
            }
            if theme_slide_size:
                theme_data['slideSize'] = theme_slide_size
            theme_js = f'<script>window.__remarpTheme = {_json_for_script(theme_data)};</script>'

        # Global Marp-compat styles (backgroundColor, color, header)
        global_styles = []
        global_bg = config.get('_global_background', '')
        global_color = config.get('_global_color', '')
        if global_bg:
            # CSS value: could be color (#hex, rgb) or url(...)
            prop = 'background-image' if global_bg.startswith('url(') else 'background-color'
            global_styles.append(f'.slide {{ {prop}: {global_bg}; }}')
        if global_color:
            global_styles.append(f'.slide {{ color: {global_color}; }}')
        # Slide size override from frontmatter (e.g. size: 960x540)
        size_str = config.get('size', '')
        size_match = re.match(r'^(\d+)x(\d+)$', str(size_str))
        if size_match:
            w, h = int(size_match.group(1)), int(size_match.group(2))
            global_styles.append(f':root {{ --slide-width: {w}px; --slide-height: {h}px; }}')
            # Derive ratio from explicit size
            from math import gcd
            g = gcd(w, h)
            global_styles.append(f':root {{ --slide-ratio-w: {w // g}; --slide-ratio-h: {h // g}; }}')

        # Aspect ratio override from frontmatter (e.g. ratio: "16:9") or PPTX manifest
        ratio_str = config.get('ratio', '')
        ratio_match = re.match(r'^(\d+)\s*:\s*(\d+)$', str(ratio_str))
        if ratio_match and not size_match:
            rw, rh = int(ratio_match.group(1)), int(ratio_match.group(2))
            global_styles.append(f':root {{ --slide-ratio-w: {rw}; --slide-ratio-h: {rh}; }}')
            # Also set pixel dimensions for canvas rendering
            if rw > rh:
                pw, ph = 960, round(960 * rh / rw)
            else:
                pw, ph = round(540 * rw / rh), 540
            global_styles.append(f':root {{ --slide-width: {pw}px; --slide-height: {ph}px; }}')

        global_style_tag = f'<style>{" ".join(global_styles)}</style>' if global_styles else ''

        # Header text (Marp-compat)
        header_text = config.get('_header', '')
        header_js = f"header: {_json_for_script(header_text)}," if header_text else ''

        remarp_version = config.get('version', '1')
        remarp_meta = f'''  <meta name="generator" content="remarp">
  <meta name="remarp-version" content="{remarp_version}">
  <meta name="remarp-source" content="{source_file}">
  <meta name="remarp-block" content="{block_name}">'''

        return f'''<!DOCTYPE html>
<html lang="{self.lang}">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>{title}</title>
{remarp_meta}
  <link rel="stylesheet" href="./common/theme.css">
  <link rel="stylesheet" href="./common/deck-overlay.css">
  <link rel="stylesheet" href="./common/deck-detail.css">
  <link rel="stylesheet" href="./common/deck-nav.css">
  <link rel="stylesheet" href="./common/deck-pen.css">
  {theme_override}
  {global_style_tag}
  {mermaid_script}
  {theme_js}
</head>
<body>
<div class="slide-deck{deck_theme_class}">
{slides_html}
</div>
<script src="./common/animation-utils.js"></script>
<script src="./common/deck-overlay.js"></script>
<script src="./common/deck-detail.js"></script>
<script src="./common/deck-nav.js"></script>
<script src="./common/deck-pen.js"></script>
<script src="./common/slide-framework.js"></script>
<script src="./common/quiz-component.js"></script>
<script src="./common/presenter-view.js"></script>
{canvas_scripts_html}
<script>
  {key_config_js}
  {notes_block}
  const deck = new SlideFramework({{
    {logo_js}
    {logo_dark_js}
    {footer_js}
    {header_js}
    {pagination_js}
    sidebar: true,
    presenterNotes: presenterNotes,
    onSlideChange: (index, slide) => {{}}
  }});
</script>
</body>
</html>'''


class RemarpProjectBuilder:
    """Multi-file project builder for Remarp presentations."""

    def __init__(self, project_dir: str, output_dir: Optional[str] = None):
        self.project_dir = Path(project_dir)
        self.output_dir = Path(output_dir) if output_dir else self.project_dir
        self.blocks: Dict[str, Path] = {}
        self.main_config: Dict[str, Any] = {}
        self.theme_dir: Optional[Path] = None
        self.theme_manifest: Dict[str, Any] = {}
        self.lang_override: Optional[str] = None

    @staticmethod
    def _is_remarp_file(path: Path) -> bool:
        """Check if a .md file has remarp: true in frontmatter."""
        try:
            with open(path, 'r', encoding='utf-8') as f:
                content = f.read()
            front = re.match(r'^---\s*\n(.*?)\n---', content, re.DOTALL)
            return bool(front and re.search(
                r'''^remarp:\s*(?:true|"true"|'true')\s*(?:#.*)?$''',
                front.group(1), re.MULTILINE))
        except (OSError, UnicodeDecodeError):
            return False

    def load_project(self) -> bool:
        """Load _presentation.md (or .remarp.md fallback) + all block files.

        Also handles theme extraction from PPTX/PDF sources.
        """
        # Try .md first, fall back to .remarp.md
        main_file = self.project_dir / '_presentation.md'
        if not main_file.exists():
            main_file = self.project_dir / '_presentation.remarp.md'  # fallback

        if main_file.exists():
            with open(main_file, 'r', encoding='utf-8') as f:
                content = f.read()
            parser = RemarpParser(content)
            self.main_config, _ = parser.parse()

        # Process theme configuration
        self._process_theme_config()

        self.blocks = _discover_sources(self.project_dir)

        return bool(self.blocks)

    def _process_theme_config(self) -> None:
        """Process theme configuration from frontmatter.

        Handles:
        - theme.source as PPTX/PDF file path -> extract theme
        - theme.source as directory path -> use as pre-extracted theme
        - theme.footer -> override footer text
        - theme.logo -> 'auto' uses extracted logo, or explicit path
        """
        theme_config = self.main_config.get('theme', {})
        if isinstance(theme_config, str):
            theme_config = {}

        source = theme_config.get('source', '') if theme_config else ''

        name = theme_config.get('name') if theme_config else None
        if name is not None:
            if source or self.main_config.get('pptx_theme'):
                raise RemarpInputError(
                    'Use either theme.name or theme.source (pptx_theme), not both')
            self._load_named_theme(name, theme_config)

        if source:
            source_path = self.project_dir / source if not os.path.isabs(source) else Path(source)

            # Check if source is a file (PPTX/PDF) or directory
            if source_path.is_file():
                ext = source_path.suffix.lower()
                if ext in ['.pptx', '.pdf']:
                    self._extract_theme_from_file(source_path, ext)
            elif source_path.is_dir():
                # Use as pre-extracted theme directory
                self.theme_dir = source_path
                manifest_path = source_path / 'theme-manifest.json'
                if manifest_path.exists():
                    with open(manifest_path, 'r', encoding='utf-8') as f:
                        self.theme_manifest = json.load(f)

        # Fallback: top-level 'pptx_theme' key as theme directory
        if not self.theme_dir:
            pptx_theme = self.main_config.get('pptx_theme', '')
            if pptx_theme:
                p = self.project_dir / pptx_theme if not os.path.isabs(pptx_theme) else Path(pptx_theme)
                if p.is_dir():
                    self.theme_dir = p
                    manifest = p / 'theme-manifest.json'
                    if manifest.exists():
                        with open(manifest, 'r', encoding='utf-8') as f:
                            self.theme_manifest = json.load(f)

        # Fallback: auto-discover common/pptx-theme/ from previous build
        if not self.theme_dir:
            for candidate in [
                self.project_dir / 'common' / 'pptx-theme',
                self.project_dir / '_theme',
            ]:
                manifest = candidate / 'theme-manifest.json'
                if manifest.exists():
                    self.theme_dir = candidate
                    with open(manifest, 'r', encoding='utf-8') as f:
                        self.theme_manifest = json.load(f)
                    break

        # Apply theme overrides to main_config (always, even without source)
        if theme_config:
            self._apply_theme_to_config(theme_config)

    def _load_named_theme(self, name: Any, theme_config: Dict[str, Any]) -> None:
        """Copy a library theme into the output and use that copy.

        Later steps append to theme-override.css, so they must never see the
        library folder itself: it is shared by every deck.
        """
        found = _find_named_theme(name)
        dest = self.output_dir / 'common' / 'pptx-theme'
        _refuse_theme_links(found)

        # Check the whole manifest first: a rejected theme must not reach the output.
        manifest_path = found / 'theme-manifest.json'
        if manifest_path.is_file():
            try:
                manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
            except ValueError as exc:
                raise RemarpInputError(f'{manifest_path} is not valid JSON: {exc}')
            if not isinstance(manifest, dict):
                raise RemarpInputError(f'{manifest_path} must hold a JSON object')
            self.theme_manifest = manifest
        defaults = self.theme_manifest.get('deck_defaults') or {}
        if not isinstance(defaults, dict):
            raise RemarpInputError('theme-manifest.json deck_defaults must be an object')
        logos = self.theme_manifest.get('logos') or []
        if not isinstance(logos, list) or (logos and not isinstance(logos[0], dict)):
            raise RemarpInputError('theme-manifest.json logos must be a list of objects')
        if logos:
            _theme_image(found, 'logos[0].filename', logos[0].get('filename'))
        cover = self.theme_manifest.get('cover_background')
        cover_url = None if cover is None else _theme_image(found, 'cover_background', cover)
        logo_dark = self.theme_manifest.get('logo_dark')
        logo_dark_url = None if logo_dark is None else _theme_image(found, 'logo_dark', logo_dark)

        if found.resolve() == dest.resolve():
            raise RemarpInputError(
                f'theme.name resolves to the output folder {dest}: builds append to that copy. '
                'Keep the theme library outside the output.')

        # In a separate output folder the copy is pure build output: drop all of it, so
        # nothing from a previous theme or PPTX extraction (such as its source file)
        # applies or is published. In an in-place build the folder may also hold the
        # author's files, so only the theme's own entries are replaced.
        if dest.is_symlink():
            dest.unlink()
        elif dest.exists() and self.output_dir.resolve() != self.project_dir.resolve():
            shutil.rmtree(dest)
        dest.mkdir(parents=True, exist_ok=True)
        for entry in _THEME_ENTRIES:
            src, dst = found / entry, dest / entry
            if dst.is_dir() and not dst.is_symlink():
                shutil.rmtree(dst)
            elif dst.is_symlink() or dst.exists():
                dst.unlink()
            if src.is_dir():
                shutil.copytree(src, dst, symlinks=True)
            elif src.is_file():
                shutil.copyfile(src, dst)
        self.theme_dir = dest

        # Canvas settings the theme's CSS is drawn for; the deck's own values win.
        for key in _THEME_DECK_DEFAULTS:
            if key in defaults and key not in self.main_config:
                self.main_config[key] = defaults[key]

        if cover_url:
            self.main_config['_cover_background'] = cover_url
        if (logo_dark_url and theme_config.get('logo', 'auto') == 'auto'
                and not theme_config.get('logoDark') and not self.main_config.get('logoDark')):
            self.main_config['logoDark'] = logo_dark_url

    def _extract_theme_from_file(self, source_path: Path, ext: str) -> None:
        """Extract theme from PPTX or PDF file.

        Uses cached extraction if available (checks theme-manifest.json mtime).
        """
        # Determine cache directory (use _theme instead of .theme-cache)
        cache_dir = self.project_dir / '_theme' / source_path.stem
        manifest_path = cache_dir / 'theme-manifest.json'

        # Check if cache is valid (source file not modified since extraction)
        if manifest_path.exists():
            source_mtime = source_path.stat().st_mtime
            cache_mtime = manifest_path.stat().st_mtime
            if cache_mtime >= source_mtime:
                # Cache is valid
                self.theme_dir = cache_dir
                with open(manifest_path, 'r', encoding='utf-8') as f:
                    self.theme_manifest = json.load(f)
                return

        # Copy source file to cache directory
        cache_dir.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source_path, cache_dir / f'source{ext}')

        # Need to extract theme
        if ext == '.pptx':
            self._extract_pptx_theme(source_path, cache_dir)
        elif ext == '.pdf':
            self._extract_pdf_theme(source_path, cache_dir)

    def _extract_pptx_theme(self, pptx_path: Path, output_dir: Path) -> None:
        """Extract theme from PPTX file using extract_pptx_theme.py."""
        import subprocess

        # Find the extract script in the same directory
        script_dir = Path(__file__).parent
        extract_script = script_dir / 'extract_pptx_theme.py'

        if not extract_script.exists():
            print(f"Warning: extract_pptx_theme.py not found at {extract_script}")
            return

        output_dir.mkdir(parents=True, exist_ok=True)

        try:
            result = subprocess.run(
                ['python3', str(extract_script), str(pptx_path), '-o', str(output_dir)],
                capture_output=True,
                text=True,
                timeout=60
            )
            if result.returncode == 0:
                self.theme_dir = output_dir
                manifest_path = output_dir / 'theme-manifest.json'
                if manifest_path.exists():
                    with open(manifest_path, 'r', encoding='utf-8') as f:
                        self.theme_manifest = json.load(f)
                print(f"Theme extracted from {pptx_path.name}")
            else:
                print(f"Warning: Theme extraction failed: {result.stderr}")
        except subprocess.TimeoutExpired:
            print(f"Warning: Theme extraction timed out for {pptx_path}")
        except Exception as e:
            print(f"Warning: Theme extraction error: {e}")

    def _extract_pdf_theme(self, pdf_path: Path, output_dir: Path) -> None:
        """Extract theme from PDF file (placeholder for future implementation)."""
        # PDF theme extraction would require additional dependencies (PyMuPDF, etc.)
        # For now, just create a minimal theme structure
        print(f"Warning: PDF theme extraction not yet implemented for {pdf_path}")
        output_dir.mkdir(parents=True, exist_ok=True)

    @staticmethod
    def _sanitize_footer_text(text: str) -> str:
        """Strip page-number placeholder ‹#› from PPTX-extracted footer text.

        PPTX footers often contain ‹#› (U+2039 # U+203A) which the slide
        master substitutes with the page number.  The HTML framework already
        renders its own pagination, so keeping ‹#› would cause duplication.
        """
        # Remove ‹#› and any surrounding separator (pipe, mid-dot, dash)
        text = re.sub(r'\s*[|·–—-]\s*‹#›', '', text)
        text = re.sub(r'‹#›\s*[|·–—-]\s*', '', text)
        text = re.sub(r'‹#›', '', text)
        return text.strip()

    def _apply_theme_to_config(self, theme_config: Dict[str, Any]) -> None:
        """Apply theme settings to main_config for use in HTML generation."""
        # Footer: explicit string overrides; 'auto' or absent → manifest fallback
        footer = theme_config.get('footer', 'auto')
        if footer and footer != 'auto':
            self.main_config['footer'] = footer
        elif self.theme_manifest.get('footer_text'):
            self.main_config['footer'] = self._sanitize_footer_text(self.theme_manifest['footer_text'])

        # Logo: 'auto' uses first extracted logo, or explicit path
        # Use relative HTML path (./common/pptx-theme/images/...) not absolute filesystem path
        logo = theme_config.get('logo', 'auto')
        if logo == 'auto' and self.theme_manifest.get('logos'):
            first_logo = self.theme_manifest['logos'][0]
            logo_filename = first_logo.get('filename', 'logo_1.png')
            self.main_config['logoSrc'] = f'./common/pptx-theme/images/{logo_filename}'
        elif logo and logo != 'auto':
            self.main_config['logoSrc'] = logo

        # Store theme directory for CSS override injection
        if self.theme_dir:
            self.main_config['_theme_dir'] = str(self.theme_dir)

        # Call additional theme processing
        self._resolve_theme_config()
        self._generate_theme_css_vars()

    def _resolve_theme_config(self) -> None:
        """Resolve theme colors, pagination, and footer from manifest."""
        if not self.theme_manifest:
            return

        # Extract color scheme (manifest key is 'colors', not 'color_scheme')
        color_scheme = self.theme_manifest.get('colors', {})
        if color_scheme:
            self.main_config['_theme_colors'] = color_scheme

        # Extract pagination setting
        theme_config = self.main_config.get('theme', {})
        self.main_config['pagination'] = theme_config.get('pagination', True)

        # Resolve footer: auto
        footer = theme_config.get('footer', '')
        if footer == 'auto' and self.theme_manifest.get('footer_text'):
            self.main_config['footer'] = self._sanitize_footer_text(self.theme_manifest['footer_text'])

        # Extract slide size / aspect ratio from manifest
        # slide_size can be at root or nested under slide_master
        slide_size = self.theme_manifest.get('slide_size', {})
        if not slide_size:
            slide_size = self.theme_manifest.get('slide_master', {}).get('slide_size', {})
        if slide_size:
            self.main_config['_slide_size'] = slide_size
            # Set aspect ratio if not already specified in frontmatter
            if 'ratio' not in self.main_config:
                aspect = slide_size.get('aspect_ratio', '')
                if aspect:
                    self.main_config['ratio'] = aspect

        # Store sanitized manifest
        self.main_config['_theme_manifest'] = {
            k: v for k, v in self.theme_manifest.items()
            if k in ('footer_text', 'colors', 'logos', 'layout_details', 'fonts', 'slide_size')
        }

    def _generate_theme_css_vars(self) -> None:
        """Write theme-override.css with PPTX color variables and slide size.

        Maps PPTX accent colors to both --pptx-* reference variables and
        the base theme variables (--accent, --accent-glow, etc.) so the
        HTML slides actually pick up the corporate color scheme.
        Also injects slide aspect ratio from the PPTX manifest.
        """
        colors = self.main_config.get('_theme_colors', {})
        slide_size = self.main_config.get('_slide_size', {})
        if (not colors and not slide_size) or not self.theme_dir:
            return

        css_lines = [':root {']

        # 0) Slide size / aspect ratio from PPTX manifest
        if slide_size:
            aspect = slide_size.get('aspect_ratio', '')
            ratio_match = re.match(r'^(\d+)\s*:\s*(\d+)$', str(aspect))
            if ratio_match:
                rw, rh = ratio_match.group(1), ratio_match.group(2)
                css_lines.append(f'  --slide-ratio-w: {rw};')
                css_lines.append(f'  --slide-ratio-h: {rh};')
            w_px = slide_size.get('width_px')
            h_px = slide_size.get('height_px')
            if w_px and h_px:
                css_lines.append(f'  --slide-width: {w_px}px;')
                css_lines.append(f'  --slide-height: {h_px}px;')
            css_lines.append('')

        # 1) Original PPTX color references
        pptx_map = {
            'accent1': '--pptx-accent1', 'accent2': '--pptx-accent2',
            'accent3': '--pptx-accent3', 'accent4': '--pptx-accent4',
            'accent5': '--pptx-accent5', 'accent6': '--pptx-accent6',
            'dk1': '--pptx-dk1', 'lt1': '--pptx-lt1',
            'dk2': '--pptx-dk2', 'lt2': '--pptx-lt2',
            'hlink': '--pptx-hlink', 'folHlink': '--pptx-folHlink',
        }
        for key, var_name in pptx_map.items():
            if key in colors:
                css_lines.append(f'  {var_name}: {colors[key]};')

        # NOTE: we deliberately emit ONLY the --pptx-* brand-input tokens here.
        # theme.css consumes them per-theme via `var(--pptx-accent1, <default>)`, so the
        # brand color flows into BOTH .theme-light and .theme-dark without writing bare
        # `:root` role tokens (--accent/--green/...) — those would override the theme
        # scopes by source order and could force a light deck dark.
        css_lines.append('}')

        # Check if extract_pptx_theme.py already wrote a theme-override.css
        # (from CSSGenerator). If so, append our overrides; otherwise create new.
        css_path = self.theme_dir / 'theme-override.css'
        existing = ''
        if css_path.exists():
            with open(css_path, 'r', encoding='utf-8') as f:
                existing = f.read()

        marker = '/* Base theme variable overrides (auto-generated) */'
        if existing:
            # Idempotent: strip any previously auto-generated block(s) before re-appending,
            # so repeated builds don't keep growing the file (the original extract_pptx_theme
            # content before the marker is preserved).
            base = existing.split(marker)[0].rstrip()
            with open(css_path, 'w', encoding='utf-8') as f:
                f.write(base)
                f.write(f'\n\n{marker}\n')
                f.write('\n'.join(css_lines))
        else:
            with open(css_path, 'w', encoding='utf-8') as f:
                f.write('\n'.join(css_lines))

    def _copy_theme_assets_to_output(self) -> None:
        """Copy _theme/{stem}/ → output_dir/common/pptx-theme/.

        Ensures theme-override.css, images/, and other extracted assets
        are available at the relative paths referenced by the HTML output.
        """
        dest = self.output_dir / 'common' / 'pptx-theme'

        # Case 1: theme_dir from PPTX extraction (skip if src == dest)
        if self.theme_dir and Path(self.theme_dir).exists():
            src = Path(self.theme_dir).resolve()
            dst = dest.resolve()
            if src != dst:
                shutil.copytree(str(self.theme_dir), str(dest), dirs_exist_ok=True)
            return

        # Case 2: Fallback — pre-extracted theme at parent level
        if not dest.exists():
            parent_theme = self.output_dir.parent / 'common' / 'pptx-theme'
            if parent_theme.exists():
                shutil.copytree(str(parent_theme), str(dest), dirs_exist_ok=True)

    def _copy_framework_assets(self) -> None:
        """Copy core framework CSS/JS to output common/ directory (no icons)."""
        scripts_dir = Path(__file__).parent
        skill_dir = scripts_dir.parent  # reactive-presentation/
        assets_dir = skill_dir / 'assets'
        dest = self.output_dir / 'common'
        dest.mkdir(parents=True, exist_ok=True)

        # Copy core framework files
        for fname in ['design-tokens.css', 'theme.css', 'deck-overlay.css',
                      'deck-detail.css', 'deck-nav.css', 'deck-pen.css', 'slide-framework.js',
                      'animation-utils.js', 'deck-overlay.js', 'deck-detail.js', 'deck-nav.js', 'deck-pen.js',
                      'quiz-component.js', 'presenter-view.js', 'export-utils.js']:
            src = assets_dir / fname
            if src.exists():
                shutil.copy2(str(src), str(dest / fname))

    def _copy_scene_assets(self, html_files: List[str]) -> None:
        """Copy the line-art-scene modules when a built page imports them.

        A page that references common/line-art-scene/ gets the sibling skill's assets
        (flowscene.js/css and its ink, gait, motion modules) copied into its common/ directory.
        """
        marker = 'common/line-art-scene/'
        used = False
        for html_file in html_files:
            if os.path.exists(html_file):
                with open(html_file, 'r', encoding='utf-8') as f:
                    if marker in f.read():
                        used = True
                        break
        if not used:
            return
        src_dir = Path(__file__).parent.parent.parent / 'line-art-scene' / 'assets'
        if not src_dir.exists():
            print(f"Warning: {marker} is referenced but the line-art-scene skill assets were not found at {src_dir}")
            return
        dest = self.output_dir / 'common' / 'line-art-scene'
        dest.mkdir(parents=True, exist_ok=True)
        for src in src_dir.iterdir():
            if src.is_file() and src.suffix in ('.js', '.css'):
                shutil.copy2(str(src), str(dest / src.name))

    def _copy_referenced_icons(self, html_files: List[str]) -> None:
        """Copy only AWS icons that are actually referenced in HTML files.

        Scans generated HTML for icon references like ./common/aws-icons/{category}/{filename}
        and copies only those files from the source icons directory. Scene modules are
        copied first (see _copy_scene_assets) because every build path calls this method.
        """
        self._copy_scene_assets(html_files)
        scripts_dir = Path(__file__).parent
        skill_dir = scripts_dir.parent  # reactive-presentation/
        icons_dir = skill_dir / 'icons'
        if not icons_dir.exists():
            icons_dir = skill_dir / 'assets' / 'aws-icons'
        if not icons_dir.exists():
            return

        dest = self.output_dir / 'common' / 'aws-icons'
        # Clean existing to remove bulk-extracted leftovers
        if dest.exists():
            shutil.rmtree(str(dest))

        # Collect all icon references from HTML files
        # Pattern matches: ./common/aws-icons/{category}/{filename}, ../common/aws-icons/..., or bare common/aws-icons/...
        icon_pattern = re.compile(r'(?:\.\.?/)?common/aws-icons/([\w-]+)/([^"\'<>\s]+)')
        referenced_icons: Dict[str, set] = {}  # category -> set of filenames

        for html_file in html_files:
            if not os.path.exists(html_file):
                continue
            with open(html_file, 'r', encoding='utf-8') as f:
                content = f.read()
            for match in icon_pattern.finditer(content):
                category = match.group(1)
                filename = match.group(2)
                if category not in referenced_icons:
                    referenced_icons[category] = set()
                referenced_icons[category].add(filename)

        if not referenced_icons:
            return

        # Map category names to source directories
        category_to_source = {
            # Short names (canonical)
            'services': icons_dir / 'Architecture-Service-Icons_07312025',
            'groups': icons_dir / 'Architecture-Group-Icons_07312025',
            'categories': icons_dir / 'Category-Icons_07312025',
            'resources': icons_dir / 'Resource-Icons_07312025',
            'others': icons_dir / 'others',
            # Full dir name aliases (fallback for non-standard paths)
            'Architecture-Service-Icons_07312025': icons_dir / 'Architecture-Service-Icons_07312025',
            'Architecture-Group-Icons_07312025': icons_dir / 'Architecture-Group-Icons_07312025',
            'Category-Icons_07312025': icons_dir / 'Category-Icons_07312025',
            'Resource-Icons_07312025': icons_dir / 'Resource-Icons_07312025',
        }

        # Build filename -> source path index for each category
        for category, filenames in referenced_icons.items():
            if not filenames:
                continue

            source_dir = category_to_source.get(category)
            if not source_dir or not source_dir.exists():
                continue

            # Create destination directory only if we have files to copy
            cat_dest = dest / category
            cat_dest.mkdir(parents=True, exist_ok=True)

            # Build index of available files in source directory
            available_files: Dict[str, Path] = {}
            if category == 'others':
                # others/ has subdirectories, copy entire matching subdirs/files
                for svg_file in source_dir.rglob('*.svg'):
                    available_files[svg_file.name] = svg_file
                for png_file in source_dir.rglob('*.png'):
                    available_files[png_file.name] = png_file
            else:
                # Service/group/category/resource icons are nested, flatten
                for svg_file in source_dir.rglob('*.svg'):
                    available_files[svg_file.name] = svg_file

            # Copy only referenced files
            for filename in filenames:
                if filename in available_files:
                    shutil.copy2(str(available_files[filename]), str(cat_dest / filename))

    def build_all(self) -> List[str]:
        """Full rebuild: merge all blocks into single index.html.

        Individual block HTML files are also generated for debugging/editing.
        """
        built_files = []

        # 0. Copy PPTX theme assets to output/common/pptx-theme/
        self._copy_theme_assets_to_output()

        # 0b. Copy core framework assets (CSS/JS only, icons copied on-demand later)
        self._copy_framework_assets()

        # 1. Build individual block files (for debugging/per-block editing)
        for block_name, block_path in self.blocks.items():
            output_path = self._build_block_file(block_name, block_path)
            if output_path:
                built_files.append(str(output_path))

        # 2. Merge all blocks into single index.html
        index_path = self._build_merged_index()
        if index_path:
            built_files.append(str(index_path))

        # 3. Generate TOC page (toc.html)
        toc_path = self.generate_index()
        if toc_path:
            built_files.append(str(toc_path))

        # 4. Copy only AWS icons that are referenced in the generated HTML
        self._copy_referenced_icons(built_files)

        return built_files

    def _build_merged_index(self) -> Optional[Path]:
        """Merge all blocks into a single index.html."""
        all_slides_html = []
        all_notes: Dict[int, 'Note'] = {}
        all_canvas_scripts: List[str] = []
        slide_offset = 0
        has_mermaid = False

        for block_name, block_path in self.blocks.items():
            with open(block_path, 'r', encoding='utf-8') as f:
                content = f.read()

            parser = RemarpParser(content)
            config, blocks = parser.parse()
            merged_config = {**self.main_config, **config}
            lang = self.lang_override or merged_config.get('lang', 'ko')

            html_gen = RemarpHTMLGenerator(lang=lang, output_dir=str(self.output_dir))
            if self.theme_dir:
                html_gen.theme_dir = str(self.theme_dir)
            html_gen.archify_source_dir = str(block_path.parent)
            html_gen.archify_source_name = block_path.stem
            html_gen.block_key = block_name
            html_gen.block_title = _derive_block_title(
                config, content, block_path.stem)
            # Deck-wide fit default (block frontmatter overrides _presentation.md).
            fm_fit = _normalize_fit(merged_config.get('fit'))
            html_gen.default_fit = fm_fit if fm_fit in FIT_MODES else ''
            html_gen.cover_background = merged_config.get('_cover_background', '')

            for internal_name, slides in blocks.items():
                for slide in slides:
                    # Local source indices restart in each block. Output identities
                    # and CSS selectors must instead be unique in the merged deck.
                    slide.index = slide_offset
                    slide_html = html_gen.slide_to_html(slide)

                    # Check mermaid
                    for elem in slide.canvas_elements:
                        if elem.element_type == 'mermaid':
                            has_mermaid = True

                    # Inject refs
                    refs = slide.directives.get('refs', '')
                    if refs:
                        slide_html = slide_html.replace(
                            '<div class="slide"',
                            f'<div class="slide" data-refs=\'{refs}\'', 1)

                    all_slides_html.append(slide_html)

                    if slide.notes:
                        all_notes[slide_offset] = slide.notes
                    slide_offset += 1

                    # Collect :::script blocks from slide
                    for script_block in slide.script_blocks:
                        all_canvas_scripts.append(f'(function(){{\n{script_block}\n}})();')

            # Collect canvas scripts
            if html_gen.deferred_canvas_scripts:
                all_canvas_scripts.extend(html_gen.deferred_canvas_scripts)

        if not all_slides_html:
            return None

        # Build merged HTML using wrap_html
        title = self.main_config.get('title', 'Presentation')
        merged_config = dict(self.main_config)
        if has_mermaid:
            merged_config['_has_mermaid'] = True
        if self.theme_dir:
            merged_config['_theme_dir'] = str(self.theme_dir)

        lang = self.lang_override or merged_config.get('lang', 'ko')
        html_gen = RemarpHTMLGenerator(lang=lang, output_dir=str(self.output_dir))
        if self.theme_dir:
            html_gen.theme_dir = str(self.theme_dir)

        slides_html = '\n\n'.join(all_slides_html)
        index_html = html_gen.wrap_html(
            title, slides_html, all_notes, merged_config,
            canvas_scripts=all_canvas_scripts,
            source_file='index', block_name='merged')

        index_path = self.output_dir / 'index.html'
        self.output_dir.mkdir(parents=True, exist_ok=True)
        with open(index_path, 'w', encoding='utf-8') as f:
            f.write(index_html)

        return index_path

    def build_block(self, block_name: str) -> Optional[str]:
        """Build a single block."""
        if block_name not in self.blocks:
            return None

        self._copy_theme_assets_to_output()
        self._copy_framework_assets()
        output_path = self._build_block_file(block_name, self.blocks[block_name])
        if output_path:
            self._copy_referenced_icons([str(path) for path in self.output_dir.glob('*.html')])
        return str(output_path) if output_path else None

    def _build_block_file(self, block_name: str, block_path: Path) -> Optional[Path]:
        """Build a single block file."""
        with open(block_path, 'r', encoding='utf-8') as f:
            content = f.read()

        parser = RemarpParser(content)
        config, blocks = parser.parse()

        # Merge with main config
        merged_config = {**self.main_config, **config}

        # Determine language
        lang = self.lang_override or merged_config.get('lang', 'ko')

        html_gen = RemarpHTMLGenerator(lang=lang, output_dir=str(self.output_dir))
        html_gen.archify_source_dir = str(block_path.parent)
        html_gen.archify_source_name = block_path.stem
        html_gen.block_key = block_name
        html_gen.block_title = _derive_block_title(
            config, content, block_path.stem)

        slides = [slide for group in blocks.values() for slide in group]
        if not slides:
            return None
        html_content = html_gen.generate_block(block_name, slides, merged_config,
                                              source_file=block_path.name)
        output_path = self.output_dir / f'{block_name}.html'
        self.output_dir.mkdir(parents=True, exist_ok=True)
        with open(output_path, 'w', encoding='utf-8') as f:
            f.write(html_content)
        return output_path

    def detect_changes(self) -> List[str]:
        """Compare .remarp.md mtime vs .html mtime, return changed blocks."""
        changed = []

        for block_name, block_path in self.blocks.items():
            html_path = self.output_dir / f'{block_name}.html'

            if not html_path.exists():
                changed.append(block_name)
                continue

            md_mtime = block_path.stat().st_mtime
            html_mtime = html_path.stat().st_mtime

            if md_mtime > html_mtime:
                changed.append(block_name)

        return changed

    def generate_index(self) -> Optional[Path]:
        """Generate TOC page linking individual block files (toc.html)."""
        title = self.main_config.get('title', 'Presentation')
        lang = self.main_config.get('lang', 'ko')
        theme_override = ''
        if (self.output_dir / 'common' / 'pptx-theme' / 'theme-override.css').exists():
            theme_override = '\n  <link rel="stylesheet" href="./common/pptx-theme/theme-override.css">'
        body_class = _deck_theme_class(self.main_config).strip()
        body_attr = f' class="{body_class}"' if body_class else ''
        escaped_title = title.replace("'", "\\'")

        block_links = []
        for block_name in sorted(self.blocks.keys()):
            escaped_block = block_name.replace("'", "\\'")
            block_links.append(f'''<div class="block-card">
      <a href="{block_name}.html" class="block-link"><h3>{block_name}</h3></a>
      <div class="block-export-row">
        <button class="btn-sm" onclick="ExportUtils.exportPDF({{title:'{escaped_block}',blocks:['{block_name}.html']}})">PDF</button>
        <button class="btn-sm" onclick="ExportUtils.downloadZIP({{blocks:['{block_name}.html']}})">ZIP</button>
        <button class="btn-sm" onclick="ExportUtils.exportPPTX({{title:'{escaped_block}',blocks:['{block_name}.html']}})">PPTX</button>
      </div>
    </div>''')

        html = f'''<!DOCTYPE html>
<html lang="{lang}">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>{title} - Table of Contents</title>
  <link rel="stylesheet" href="./common/theme.css">{theme_override}
  <style>
    body {{ display: flex; flex-direction: column; min-height: 100vh; background: var(--bg-primary); }}
    .toc-container {{
      flex: 1; display: flex; flex-direction: column;
      align-items: center; justify-content: center;
      padding: 2rem; gap: 1.5rem;
    }}
    .toc-title {{ font-size: 2.5rem; color: var(--text-primary); }}
    .block-grid {{
      display: grid; grid-template-columns: repeat(auto-fit, minmax(200px, 1fr));
      gap: 1rem; max-width: 800px; width: 100%;
    }}
    .block-card {{
      background: var(--bg-card); border: 1px solid var(--border);
      border-radius: .5rem; padding: 1.5rem; text-align: center;
      display: flex; flex-direction: column; gap: 0.5rem;
      transition: all var(--transition-fast);
    }}
    .block-card:hover {{
      border-color: var(--accent); box-shadow: 0 0 20px var(--accent-glow);
    }}
    .block-link {{ text-decoration: none; flex: 1; }}
    .block-card h3 {{ color: var(--text-primary); margin: 0; }}
    .block-export-row {{ display: flex; gap: 0.25rem; justify-content: center; }}
    .btn-sm {{ padding: 0.2rem 0.5rem; font-size: 0.7rem; background: var(--bg-elevated); border: 1px solid var(--border); border-radius: 0.2rem; color: var(--text-secondary); cursor: pointer; }}
    .btn-sm:hover {{ border-color: var(--accent); color: var(--text-primary); }}
    .export-toolbar {{
      display: flex; gap: 0.5rem; margin-top: 1.5rem;
    }}
    .export-toolbar .btn {{
      padding: 0.5rem 1rem; font-size: 0.875rem;
      background: var(--bg-card); border: 1px solid var(--border);
      border-radius: 0.25rem; color: var(--text-primary);
      cursor: pointer; transition: all var(--transition-fast);
    }}
    .export-toolbar .btn:hover {{
      border-color: var(--accent); background: var(--bg-elevated);
    }}
  </style>
</head>
<body{body_attr}>
<div class="toc-container">
  <h1 class="toc-title">{title}</h1>
  <div class="block-grid">
    {chr(10).join("    " + link for link in block_links)}
  </div>
  <div class="export-toolbar">
    <button class="btn" onclick="ExportUtils.exportPDF({{title:'{escaped_title}'}})">Export PDF</button>
    <button class="btn" onclick="ExportUtils.downloadZIP()">Download ZIP</button>
    <button class="btn" onclick="ExportUtils.exportPPTX({{title:'{escaped_title}'}})">Export PPTX</button>
  </div>
</div>
<script src="./common/export-utils.js"></script>
</body>
</html>'''

        toc_path = self.output_dir / 'toc.html'
        self.output_dir.mkdir(parents=True, exist_ok=True)

        with open(toc_path, 'w', encoding='utf-8') as f:
            f.write(html)

        return toc_path


def migrate_marp_to_remarp(marp_file: str, output_dir: str) -> List[str]:
    """Migrate a Marp file to Remarp format."""
    with open(marp_file, 'r', encoding='utf-8') as f:
        content = f.read()

    # Convert marp: true to remarp: true in frontmatter
    content = re.sub(r'^(---\s*\n.*?)marp:\s*true', r'\1remarp: true', content, flags=re.DOTALL)

    # Convert <!-- notes: --> to :::notes blocks
    def convert_notes(match):
        notes = match.group(1)
        return f':::notes\n{notes}\n:::'
    content = re.sub(r'<!--\s*notes:\s*(.*?)\s*-->', convert_notes, content, flags=re.DOTALL)

    # Convert <!-- type: X --> to @type: X
    content = re.sub(r'<!--\s*type:\s*(\w+)\s*-->', r'@type: \1', content)

    # Create output directory
    output_path = Path(output_dir)
    output_path.mkdir(parents=True, exist_ok=True)

    # Write migrated file
    input_name = Path(marp_file).stem
    output_file = output_path / f'{input_name}.md'

    with open(output_file, 'w', encoding='utf-8') as f:
        f.write(content)

    return [str(output_file)]


# ---------------------------------------------------------------------------
# Validate command — Automated Rejection Loop
# ---------------------------------------------------------------------------


def _validate_global_frontmatter(pres_file: Path) -> List[Dict[str, Any]]:
    """Validate _presentation.md global frontmatter for required fields."""
    findings: List[Dict[str, Any]] = []
    with open(pres_file, 'r', encoding='utf-8') as f:
        content = f.read()

    # Extract frontmatter
    fm_match = re.match(r'^---\s*\n(.+?)\n---', content, re.DOTALL)
    if not fm_match:
        findings.append({
            'file': str(pres_file), 'block': '_global', 'slide': 0,
            'title': '_presentation.md', 'severity': 'CRITICAL',
            'rule': 'MISSING_FRONTMATTER',
            'message': '_presentation.md has no valid frontmatter',
            'fix': 'Add --- delimited YAML frontmatter with remarp: true'
        })
        return findings

    fm_text = fm_match.group(1)

    # Check ratio field
    if not re.search(r'^ratio\s*:', fm_text, re.MULTILINE):
        findings.append({
            'file': str(pres_file), 'block': '_global', 'slide': 0,
            'title': '_presentation.md', 'severity': 'WARNING',
            'rule': 'MISSING_RATIO',
            'message': 'Missing `ratio` field — preview aspect ratio will be incorrect',
            'fix': 'Add `ratio: "16:9"` to _presentation.md frontmatter'
        })

    # Check footer
    if 'footer' not in fm_text:
        findings.append({
            'file': str(pres_file), 'block': '_global', 'slide': 0,
            'title': '_presentation.md', 'severity': 'WARNING',
            'rule': 'MISSING_FOOTER',
            'message': 'Missing footer configuration — slides will have empty footer area',
            'fix': 'Add `theme.footer` or top-level `footer` to _presentation.md'
        })

    return findings


def _validate_frontmatter_fit(config: Dict[str, Any], source_file: Path) -> List[Dict[str, Any]]:
    """WARNING INVALID_FIT when a parsed frontmatter `fit` value is not a known mode.

    `fit: off` arrives as YAML boolean False and normalizes to 'off' (valid).
    """
    if not isinstance(config, dict) or 'fit' not in config:
        return []
    raw = config.get('fit')
    if _normalize_fit(raw) in FIT_MODES:
        return []
    return [{
        'file': str(source_file), 'block': '_global', 'slide': 0,
        'title': source_file.name, 'severity': 'WARNING',
        'rule': 'INVALID_FIT',
        'message': f'Unknown frontmatter fit value "{raw}" — expected auto, shrink or off',
        'fix': 'Use `fit: auto|shrink|off` in frontmatter',
    }]


def _validate_deck_tone(
        entries: List[Tuple[Slide, Path, str]]) -> List[Dict[str, Any]]:
    """Validate authored copy after all deck files have been parsed."""
    findings: List[Dict[str, Any]] = []
    label_entries: Dict[str, List[Tuple[Slide, Path, str]]] = {
        label: [] for label in AI_TONE_LABELS
    }

    def add(entry: Tuple[Slide, Path, str], rule: str, message: str, fix: str):
        slide, md_file, block_name = entry
        title_source, _fences = _mask_code_fences(slide.content)
        title_match = re.match(r'^#+\s+(.+)', title_source)
        title = title_match.group(1) if title_match else f'(slide {slide.index + 1})'
        findings.append({
            'file': str(md_file),
            'block': block_name,
            'slide': slide.index + 1,
            'title': title,
            'severity': 'WARNING',
            'rule': rule,
            'message': message,
            'fix': fix,
        })

    for entry in entries:
        slide = entry[0]
        copy_parts = slide.authored_copy_parts or [slide.content]
        visible_parts = [_mask_authored_copy(part) for part in copy_parts]
        detail_parts = []
        for detail in slide.details:
            detail_parts.extend((
                _mask_authored_copy(detail.get('title', '')),
                _mask_authored_copy(detail.get('tip', '')),
                _mask_authored_copy(detail.get('body', '')),
            ))
        visible_parts.extend(detail_parts)
        visible_text = '\n'.join(visible_parts)
        note_text = _mask_authored_copy(slide.notes.content if slide.notes else '')
        authored_text = '\n'.join((visible_text, note_text))

        if _EM_DASH_PATTERN.search(authored_text):
            add(entry, 'EM_DASH',
                'Authored copy contains prohibited dash or middle-dot punctuation',
                'Use a comma, colon, parentheses, or separate sentences')

        audience_match = AUDIENCE_TONE_PATTERN.search(authored_text)
        if audience_match:
            add(entry, 'AUDIENCE_TONE',
                f'Copy tells the audience when not to ask: {audience_match.group(0)}',
                'Drop the line, or invite questions warmly (e.g. a Q&A slot in the agenda)')

        arrow_count = visible_text.count('\u2192')
        if arrow_count > AI_TONE_MAX_ARROWS:
            add(entry, 'AI_TONE',
                f'Visible copy uses {arrow_count} arrow symbols on one slide',
                f'Use at most {AI_TONE_MAX_ARROWS} arrows, or restructure the flow')

        matched_cliches = [
            phrase for phrase in AI_TONE_NOTE_CLICHES if phrase in note_text
        ]
        if matched_cliches:
            add(entry, 'AI_TONE',
                f'Speaker notes use a formulaic phrase: {matched_cliches[0]}',
                'Replace it with direct, topic-specific speaking guidance')

        for label in AI_TONE_LABELS:
            label_entries[label].extend([entry] * visible_text.count(label))

    for label, occurrences in label_entries.items():
        if len(occurrences) <= AI_TONE_MAX_LABEL_REPEATS:
            continue
        add(occurrences[AI_TONE_MAX_LABEL_REPEATS], 'AI_TONE',
            f'Formulaic label "{label}" appears {len(occurrences)} times across the deck',
            f'Use the label no more than {AI_TONE_MAX_LABEL_REPEATS} times')

    return findings


def validate_presentation(input_path: Path, json_output: bool = False) -> List[Dict[str, Any]]:
    """Validate Remarp source for quality issues.

    Implements an automated rejection loop that checks for:
    1. Slide type mismatches (content that looks like agenda/timeline but typed wrong)
    2. Interactive-First violations (4+ bullets should be cards/tabs)
    3. Canvas complexity violations (5+ elements should be :::html)
    4. Fragment ordering issues in multi-column layouts
    5. Missing speaker notes
    6. Content overflow (too many items per slide)
    7. Missing @type directives on specialized slides
    8. Prohibited punctuation and formulaic copy patterns
    """
    all_findings: List[Dict[str, Any]] = []

    def invalid(path, rule, message):
        all_findings.append({
            'file': str(path), 'block': '_input', 'slide': 0, 'title': path.name,
            'severity': 'CRITICAL', 'rule': rule, 'message': message,
            'fix': 'Correct the source and run validation again',
        })

    md_files: List[Path] = []
    try:
        if input_path.is_file():
            md_files = [input_path]
        elif input_path.is_dir():
            md_files = list(_discover_sources(input_path).values())
            main = input_path / '_presentation.md'
            if not main.exists():
                main = input_path / '_presentation.remarp.md'
            if main.exists():
                with open(main, encoding='utf-8') as source:
                    main_config, _main_blocks = RemarpParser(source.read()).parse()
                all_findings.extend(_validate_global_frontmatter(main))
                all_findings.extend(_validate_frontmatter_fit(main_config, main))
        else:
            invalid(input_path, 'INPUT_NOT_FOUND', f'{input_path} not found')
    except (ValueError, OSError, UnicodeError) as exc:
        invalid(input_path, 'INVALID_INPUT', str(exc))

    if not md_files and not any(f['severity'] == 'CRITICAL' for f in all_findings):
        invalid(input_path, 'NO_SOURCES', 'No Remarp source files found')

    merged_canvas_ids = set()
    total_slides = 0
    tone_entries: List[Tuple[Slide, Path, str]] = []
    for md_file in md_files:
        try:
            with open(md_file, 'r', encoding='utf-8') as f:
                content = f.read()
            _config, blocks = RemarpParser(content).parse()
            all_findings.extend(_validate_frontmatter_fit(_config, md_file))
            local_canvas_ids = set()
            file_slide_count = 0
            for block_name, slides in blocks.items():
                for slide in slides:
                    all_findings.extend(_validate_slide(slide, md_file, block_name))
                    tone_entries.append((slide, md_file, block_name))
                    if slide.slide_type == SlideType.CANVAS:
                        local_id = slide.params.get('canvas_id', f'canvas-{slide.index}')
                        merged_id = slide.params.get('canvas_id', f'canvas-{total_slides}')
                        if local_id in local_canvas_ids or merged_id in merged_canvas_ids:
                            invalid(md_file, 'DUPLICATE_CANVAS_ID',
                                    f'Duplicate canvas ID "{local_id}" (merged: "{merged_id}")')
                        local_canvas_ids.add(local_id)
                        merged_canvas_ids.add(merged_id)
                    total_slides += 1
                    file_slide_count += 1
            if not file_slide_count:
                invalid(md_file, 'NO_SLIDES', 'Source has no slides')
        except (ValueError, TypeError, OSError, UnicodeError) as exc:
            invalid(md_file, 'INVALID_SOURCE', str(exc))

    all_findings.extend(_validate_deck_tone(tone_entries))

    if json_output:
        import json as json_mod
        print(json_mod.dumps(all_findings, ensure_ascii=False, indent=2))
    else:
        if all_findings:
            _print_validation_report(all_findings)

    return all_findings


def _validate_slide(slide: Slide, md_file: Path, block_name: str) -> List[Dict[str, Any]]:
    """Run all validation checks on a single slide."""
    findings: List[Dict[str, Any]] = []
    md, _literals = _mask_code_fences(slide.content)
    title_match = re.match(r'^#+\s+(.+)', md)
    title = title_match.group(1) if title_match else f'(slide {slide.index + 1})'

    def add(severity: str, rule: str, message: str, fix: str = ''):
        findings.append({
            'file': str(md_file),
            'block': block_name,
            'slide': slide.index + 1,
            'title': title,
            'severity': severity,  # CRITICAL, WARNING, INFO
            'rule': rule,
            'message': message,
            'fix': fix,
        })

    # --- Rule 0: @fit directive value ---
    if 'fit' in slide.directives:
        raw_fit = slide.directives.get('fit')
        if _normalize_fit(raw_fit) not in FIT_MODES:
            add('WARNING', 'INVALID_FIT',
                f'Unknown @fit value "{raw_fit}" — expected auto, shrink or off',
                'Use @fit: auto|shrink|off')

    # --- Rule 0b: @hidden directive value ---
    if 'hidden' in slide.directives:
        raw_hidden = str(slide.directives.get('hidden')).strip().lower()
        if raw_hidden not in _HIDDEN_TRUE + _HIDDEN_FALSE:
            add('WARNING', 'INVALID_HIDDEN',
                f'Unknown @hidden value "{slide.directives.get("hidden")}" — expected true or false',
                'Use @hidden: true (or remove the directive)')

    detail_ids = [detail['id'] for detail in slide.details]
    duplicates = sorted({
        detail_id for detail_id in detail_ids
        if detail_ids.count(detail_id) > 1
    })
    if duplicates:
        add('CRITICAL', 'DETAIL_REF',
            f'Duplicate detail id: {", ".join(duplicates)}',
            'Use each detail id once per slide')
    for error in slide.detail_errors:
        add('CRITICAL', 'DETAIL_REF', error,
            'Place each valid detail block at the top level of its slide')

    detail_source = slide.raw_source or slide.content
    detail_source, _detail_fences = _mask_code_fences(detail_source)
    detail_source = _remove_remarp_blocks(
        detail_source, ('script', 'css', 'notes'))
    detail_source = RemarpParser.LEGACY_NOTES_PATTERN.sub('', detail_source)
    detail_source, _detail_spans = _mask_code_spans(detail_source)
    # A reference inside an HTML comment never renders, so it cannot be dangling.
    detail_source = re.sub(r'<!--.*?-->', '', detail_source, flags=re.DOTALL)
    # Raw HTML <code>/<pre> bodies are examples and <script>/<style> bodies are
    # code; neither holds references.
    detail_source = re.sub(
        r'(<(code|pre|script|style)\b[^>]*>).*?(</\2\s*>)', r'\1\3',
        detail_source, flags=re.IGNORECASE | re.DOTALL)
    # Inline terms compile wherever they appear, so extract them before the
    # attribute-only text strips below.
    detail_refs = re.findall(r'\{detail=([^}]*)\}', detail_source)
    # URLs and entity-escaped tags render as text, so their data-detail text is
    # not a raw attribute. Both patterns stop at markup and term delimiters.
    detail_source = re.sub(r'https?://[^\s<>\[\]{}]+', '', detail_source)
    detail_source = re.sub(r'&lt;/?[A-Za-z][^&<>\[\]{}\n]*&gt;', '', detail_source)
    malformed_refs = {
        ref for ref in detail_refs
        if not re.fullmatch(r'[A-Za-z0-9_-]+', ref)
    }

    raw_detail_values: List[str] = []
    for match in re.finditer(
            r'\bdata-detail\s*=\s*(?:"([^"]*)"|\'([^\']*)\'|([^\s>]+)|(?=>))',
            detail_source, re.IGNORECASE):
        raw_detail_values.append(next(
            (value for value in match.groups() if value is not None), ''))
    malformed_refs.update(
        value for value in raw_detail_values
        if not re.fullmatch(r'[A-Za-z0-9_-]+', value)
    )
    if malformed_refs:
        shown_refs = ', '.join(
            ref if ref else '(empty)' for ref in sorted(malformed_refs))
        add('CRITICAL', 'DETAIL_REF',
            f'Malformed detail id: {shown_refs}',
            'Use only letters, numbers, underscores, and hyphens in detail ids')
    referenced = {
        ref for ref in detail_refs
        if re.fullmatch(r'[A-Za-z0-9_-]+', ref)
    }
    referenced.update(
        value for value in raw_detail_values
        if re.fullmatch(r'[A-Za-z0-9_-]+', value)
    )
    missing = sorted(referenced - set(detail_ids))
    if missing:
        add('CRITICAL', 'DETAIL_REF',
            f'Missing detail block for: {", ".join(missing)}',
            'Add a matching top-level detail block on this slide')

    # --- Rule 1: Slide Type Mismatch Detection ---
    explicit_type = slide.directives.get('type', '')

    # Agenda detection: numbered list with time durations in parens
    if not explicit_type:
        agenda_pattern = re.findall(r'^\d+\.\s+.*?\(\d+분?\)', md, re.MULTILINE)
        if len(agenda_pattern) >= 3:
            add('WARNING', 'TYPE_MISMATCH',
                f'Slide looks like an agenda ({len(agenda_pattern)} numbered items with durations) '
                f'but has no @type directive — will render as {slide.slide_type.value}',
                'Add @type: agenda')

    # Timeline auto-detected but user might have wanted steps
    if slide.slide_type == SlideType.TIMELINE and not explicit_type:
        add('INFO', 'TYPE_AUTO_DETECTED',
            'Slide auto-detected as timeline — add explicit @type: timeline to confirm intent',
            'Add @type: timeline (or @type: steps if you want step-based rendering)')

    # Compare auto-detected — check if tabs would be better
    if slide.slide_type == SlideType.COMPARE and not explicit_type:
        h3_count = len(re.findall(r'^###\s+', md, re.MULTILINE))
        if h3_count >= 3:
            add('WARNING', 'TYPE_MISMATCH',
                f'{h3_count} subsections detected — auto-detected as compare, but tabs may be better',
                'Add @type: tabs (for tabbed content) or @type: compare (to confirm)')

    # --- Rule 2: Interactive-First Violations ---
    # Count bullet items in content (exclude ::: blocks)
    md_outside_blocks = re.sub(r':::\s*\w+.*?:::', '', md, flags=re.DOTALL)
    bullet_items = re.findall(r'^[-*]\s+', md_outside_blocks, re.MULTILINE)
    if len(bullet_items) >= 4 and not slide.html_blocks:
        add('WARNING', 'INTERACTIVE_FIRST',
            f'{len(bullet_items)} bullet items detected — should use grid cards or tabs instead of bullet list',
            'Convert to :::html grid cards (4+ items) or self-contained tab pattern (3+ categories)')

    if len(bullet_items) >= 8:
        add('CRITICAL', 'CONTENT_OVERFLOW',
            f'{len(bullet_items)} bullet items on one slide — exceeds maximum (8)',
            'Split into multiple slides or use tabs to organize content')

    # --- Rule 3: Canvas Complexity Violations ---
    if slide.canvas_elements:
        # Count non-meta elements (exclude size, bg, preset, step directives)
        visual_elements = [e for e in slide.canvas_elements
                           if e.element_type in ('box', 'circle', 'icon', 'group')]
        arrows = [e for e in slide.canvas_elements if e.element_type == 'arrow']

        if len(visual_elements) >= 8:
            add('CRITICAL', 'CANVAS_COMPLEXITY',
                f'{len(visual_elements)} visual elements in canvas — exceeds limit (max 4 for canvas)',
                'Convert to :::html + :::css with flow utility classes (.flow-h, .flow-group)')
        elif len(visual_elements) >= 5:
            add('WARNING', 'CANVAS_COMPLEXITY',
                f'{len(visual_elements)} visual elements in canvas — recommend :::html + :::css for better alignment',
                'Consider converting to :::html + :::css with flow utilities')

        # Check for branching arrows (one source → multiple targets)
        arrow_sources: Dict[str, int] = {}
        for a in arrows:
            src = a.params.get('from', a.params.get('id', ''))
            if src:
                arrow_sources[src] = arrow_sources.get(src, 0) + 1
        branching = {k: v for k, v in arrow_sources.items() if v >= 2}
        if branching:
            add('WARNING', 'CANVAS_BRANCHING',
                f'Branching arrows detected (sources with 2+ targets: {list(branching.keys())}) — '
                'canvas DSL produces unreliable layouts for branching flows',
                'Convert to :::html + :::css for precise control')

        # Canvas alignment check: detect potential overlaps
        positions: List[Tuple[str, int, int, int, int]] = []  # (id, x, y, w, h)
        for e in slide.canvas_elements:
            p = e.params
            if e.element_type == 'box' and 'x' in p and 'y' in p:
                positions.append((p.get('id', '?'), p['x'], p['y'],
                                  p.get('width', 130), p.get('height', 55)))
            elif e.element_type == 'icon' and 'x' in p and 'y' in p:
                s = p.get('width', 48)
                positions.append((p.get('id', '?'), p['x'], p['y'], s, s))

        for i, (id1, x1, y1, w1, h1) in enumerate(positions):
            for id2, x2, y2, w2, h2 in positions[i + 1:]:
                # Check bounding box overlap with 10px tolerance
                if (x1 < x2 + w2 - 10 and x1 + w1 > x2 + 10 and
                        y1 < y2 + h2 - 10 and y1 + h1 > y2 + 10):
                    add('CRITICAL', 'CANVAS_OVERLAP',
                        f'Elements "{id1}" and "{id2}" overlap at '
                        f'({x1},{y1} {w1}x{h1}) vs ({x2},{y2} {w2}x{h2})',
                        f'Adjust coordinates to maintain at least 40px gap between boxes')

    # --- Rule 4: Fragment Ordering in Multi-Column Layouts ---
    if slide.columns and slide.content.count('{.click}') > 0:
        # Check if fragments have explicit order
        explicit_orders = re.findall(r'\{\.click\s+order=(\d+)', md)
        total_clicks = len(re.findall(r'\{\.click', md))
        if total_clicks > 2 and not explicit_orders:
            add('WARNING', 'FRAGMENT_ORDER',
                f'{total_clicks} fragments in multi-column layout without explicit order — '
                'DOM order may not match visual reading order (top-down, left-right)',
                'Add explicit order=N to each {.click} following top-down left-right reading order')

    # --- Rule 5: Missing Speaker Notes ---
    if slide.slide_type not in (SlideType.COVER, SlideType.THANKYOU):
        if not slide.notes or not slide.notes.content.strip():
            add('WARNING', 'MISSING_NOTES',
                'No speaker notes — all non-cover slides should have :::notes block',
                'Add :::notes block with at least 150 characters of speaking guidance')
        elif len(slide.notes.content.strip()) < 100:
            add('INFO', 'SHORT_NOTES',
                f'Speaker notes only {len(slide.notes.content.strip())} chars — '
                'recommended minimum is 150 chars (300-500 ideal)',
                'Expand notes with timing markers, cues, and supplementary explanations')

    # --- Rule 5b: Structured Speaker-Note Schema ([요약] layer) ---
    # Content-type slides that carry a :::notes block should open with a
    # structured [요약] (one-line bullet summary) layer so the speaker can scan
    # key points at a glance. Skip cover/agenda/quiz slide types and slides
    # with no notes (handled by MISSING_NOTES above). Literal-substring check
    # only — NOT regex — so digits in {timing: 2min} cannot false-positive.
    if (slide.slide_type not in (SlideType.COVER, SlideType.THANKYOU,
                                 SlideType.AGENDA, SlideType.QUIZ, SlideType.TITLE)
            and slide.notes and slide.notes.content.strip()):
        notes_text = slide.notes.content
        if '[요약]' not in notes_text:
            add('WARNING', 'NOTE_STRUCTURE',
                'Speaker notes lack a [요약] summary layer — structured notes open '
                'with 3–5 one-line bullets before the spoken script',
                'Add a [요약] block (3–5 one-line bullets) at the top of :::notes, '
                'then the spoken script in 존댓말')

    # --- Rule 5c: Slide Title Voice (TITLE_LENGTH) ---
    # A slide title should read as a headline with edge (≤28 KO chars), not a
    # long descriptive label. Count code points with len() on the title string.
    # Skip slide types where a heading-length rule does not apply (cover/agenda/
    # quiz render their own layout and don't carry a scannable headline title).
    if (title_match and slide.slide_type not in (SlideType.COVER, SlideType.AGENDA,
                                                 SlideType.QUIZ, SlideType.THANKYOU,
                                                 SlideType.TITLE)):
        title_text = title_match.group(1).strip()
        if len(title_text) > 28:
            add('WARNING', 'TITLE_LENGTH',
                f'Slide title is {len(title_text)} chars — too long for a scannable headline (max 28)',
                'Shorten to a headline ≤28 chars (see Slide Title Voice); '
                'move detail into a subtitle or the body')

    # --- Rule 6: Content Overflow ---
    # Count total visible elements (headings + bullets + paragraphs)
    heading_count = len(re.findall(r'^#{2,4}\s+', md_outside_blocks, re.MULTILINE))
    paragraph_lines = [l for l in md_outside_blocks.strip().split('\n')
                       if l.strip() and not l.strip().startswith(('#', '-', '*', '@', '<', '|', '`'))]
    total_elements = heading_count + len(bullet_items) + len(paragraph_lines)
    if total_elements > 12 and not slide.html_blocks and not slide.tab_blocks:
        add('WARNING', 'CONTENT_OVERFLOW',
            f'{total_elements} visible elements — slide may be too dense',
            'Split into multiple slides, use tabs, or convert to interactive :::html cards')

    # --- Rule 7: Static :::html without Fragments ---
    if slide.html_blocks:
        for idx, html_block in enumerate(slide.html_blocks):
            # Count direct child elements (rough estimate)
            child_elements = len(re.findall(r'<div[^>]*>', html_block))
            has_fragments = 'fragment' in html_block
            if child_elements >= 3 and not has_fragments and _is_ordered_html(html_block):
                add('WARNING', 'STATIC_HTML',
                    f':::html block {idx + 1} shows a flow or steps but has no fragment animations — '
                    'reveal ordered content in speaking order',
                    'Add class="fragment fade-up" data-fragment-index="N" to child elements')

    # --- Rule 8: Design-Token Lint (scan :::html / :::css block content) ---
    # Collect the raw text of every :::html and :::css block on the slide.
    lint_chunks: List[str] = list(slide.html_blocks)
    for css_match in re.finditer(r':::\s*css\b(.*?):::', slide.content, re.DOTALL):
        lint_chunks.append(css_match.group(1))
    # raw_content preserves nested blocks; html_blocks already covers :::html.
    lint_text = '\n'.join(lint_chunks)

    if lint_text.strip():
        # RAW_HEX — #rrggbb or #rgb literal used as a COLOR VALUE inside an
        # html/css block. Anchored to a `:` (CSS property value, e.g.
        # `color:#00d4ff`) via a lookbehind so HTML/CSS ids (`#fff{…}`,
        # `href="#fff"`, `id="abc"`) are not false-positives.
        if re.search(r'(?<=:)\s*#(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{3})\b', lint_text):
            add('WARNING', 'RAW_HEX',
                'Raw hex color literal in :::html/:::css block — bypasses the design-token system',
                'Replace with var(--token) (e.g. var(--color-accent), var(--surface-1))')

        # RAW_RGBA — rgb()/rgba() literal in slide HTML/CSS.
        if re.search(r'\brgba?\(', lint_text):
            add('WARNING', 'RAW_RGBA',
                'Raw rgb()/rgba() literal in :::html/:::css block — bypasses the design-token system',
                'Use var(--token) or color-mix(in srgb, var(--token) N%, transparent)')

        # INLINE_STYLE — style="…" whose value touches color/background/padding/margin/border-radius.
        for style_val in re.findall(r'style\s*=\s*"([^"]*)"', lint_text):
            if re.search(r'(?<![\w-])(?:color|background|padding|margin|border-radius)\s*:', style_val):
                add('WARNING', 'INLINE_STYLE',
                    'Inline style="…" sets color/background/spacing — bypasses token-backed classes',
                    'Move to a token-backed class (e.g. .card-grid, .metric-card) using var(--token)')
                break

        # OFF_SCALE — px/rem spacing value (padding/margin/gap) not on the 8px (4px-step) scale.
        allowed_rem = {'.25', '0.25', '.5', '0.5', '.75', '0.75',
                       '1', '1.5', '2', '3', '4'}
        off_scale_hit = False
        for prop, val in re.findall(
                r'(?<![\w-])(padding|margin|gap)\s*:\s*([^;"\'}]+)', lint_text):
            for num, unit in re.findall(r'(\d*\.?\d+)\s*(px|rem)', val):
                if unit == 'px':
                    try:
                        n = float(num)
                    except ValueError:
                        continue
                    # 0 and multiples of 4 are on-scale; anything else (e.g. 13px) is off.
                    if n != 0 and n % 4 != 0:
                        off_scale_hit = True
                        break
                else:  # rem
                    if num.lstrip('0') not in allowed_rem and num not in allowed_rem:
                        off_scale_hit = True
                        break
            if off_scale_hit:
                break
        if off_scale_hit:
            add('WARNING', 'OFF_SCALE',
                'Off-scale spacing value (not on the 8px / 4px-step scale) in :::html/:::css block',
                'Use var(--space-*) (8px scale) instead of an arbitrary px/rem value')

    # --- Rule: Canvas icon names must resolve to a bundled icon file ---
    # An unknown name silently renders as a floating text label (no icon, arrows
    # pointing at empty space), so fail loudly at validate time instead.
    if _bundled_icon_filenames():
        import difflib
        for elem in slide.canvas_elements:
            if elem.element_type != 'icon':
                continue
            label = str(elem.params.get('label', ''))
            src = str(elem.params.get('src', ''))
            if not label and not src:
                continue  # nothing to resolve — parser produced no reference
            # Only bundle-resolved srcs are checkable; bare labels resolve to
            # ./common/aws-icons/ at parse time. Author-provided paths/URLs
            # (anything else) are the author's own files — skip them.
            if '/' in label or '.' in label:
                continue
            cat_match = re.match(r'\./common/aws-icons/([\w-]+)/', src)
            if src and not cat_match:
                continue
            # Validate against the SAME category dir the build copies from —
            # a filename that only exists in another category still fails at
            # copy time, so a global-set check would be a false negative.
            # (ICON_NAME_MAP is audited to resolve fully within services/.)
            category = cat_match.group(1) if cat_match else 'services'
            bundled = _bundled_icon_filenames(category)
            if not bundled:
                continue  # unknown/empty category — nothing to validate against
            filename = os.path.basename(src) if src else ICON_NAME_MAP.get(label, f'Arch_{label}_48.svg')
            if filename not in bundled:
                # Match against aliases AND filename stems (a long official
                # service name is closer to the stem than to its short alias).
                stem_to_alias = {
                    re.sub(r'^Arch_|_48|\.svg$', '', fname): alias
                    for alias, fname in ICON_NAME_MAP.items()
                }
                pool = list(ICON_NAME_MAP.keys()) + list(stem_to_alias.keys())
                close = difflib.get_close_matches(label, pool, n=3, cutoff=0.4)
                aliases = list(dict.fromkeys(stem_to_alias.get(c, c) for c in close))
                hint = (f"Use one of: {', '.join(aliases)}" if aliases
                        else 'See ICON_NAME_MAP aliases in remarp_to_slides.py or pass an explicit icon path')
                add('CRITICAL', 'UNKNOWN_ICON',
                    f'Canvas icon "{label}" resolves to {filename}, which is not in the bundled AWS icon set '
                    f'— it will render as a floating label with no icon',
                    hint)

    # --- Rule: :::archify block validity (no node, no Archify, no network) ---
    # Order matters: a missing/unparseable file must not also report NO_COMPONENTS,
    # and at most one finding is emitted per block.
    for blk in slide.archify_blocks:
        raw = blk['raw']
        block_label = blk.get('id') or f'(slide {slide.index + 1})'
        if raw.lstrip().startswith('{'):
            try:
                spec = json.loads(raw)
            except json.JSONDecodeError as e:
                add('CRITICAL', 'ARCHIFY_BAD_JSON',
                    f':::archify {block_label} has invalid inline JSON: {e}',
                    'Correct the inline Archify spec JSON')
                continue
        else:
            spec_path = md_file.parent / raw
            if not spec_path.exists():
                add('CRITICAL', 'ARCHIFY_SPEC_MISSING',
                    f':::archify {block_label} references {spec_path} which does not exist',
                    'Create it or point :::archify at the right relative path')
                continue
            try:
                with open(spec_path, encoding='utf-8') as fh:
                    spec_text = fh.read()
                spec = json.loads(spec_text)
            except json.JSONDecodeError as e:
                add('CRITICAL', 'ARCHIFY_SPEC_UNPARSEABLE',
                    f':::archify {block_label} spec file {spec_path} is not valid JSON: {e}',
                    'Fix the JSON syntax in the referenced spec file')
                continue

        # components is the Archify architecture schema's required key; nodes is
        # accepted only as a forward-compat alias (neither present -> CRITICAL).
        components = spec.get('components') if isinstance(spec, dict) else None
        if not components:
            components = spec.get('nodes') if isinstance(spec, dict) else None
        if not components:
            add('CRITICAL', 'ARCHIFY_NO_COMPONENTS',
                f':::archify {block_label} spec has no non-empty "components" list',
                'Add a non-empty components array (the Archify architecture schema\'s required key)')

    return findings


def _print_validation_report(findings: List[Dict[str, Any]]):
    """Print human-readable validation report."""
    critical = [f for f in findings if f['severity'] == 'CRITICAL']
    warnings = [f for f in findings if f['severity'] == 'WARNING']
    infos = [f for f in findings if f['severity'] == 'INFO']

    print('\n' + '=' * 70)
    print(' REMARP VALIDATION REPORT (Rejection Loop)')
    print('=' * 70)

    if critical:
        print(f'\n🔴 CRITICAL ({len(critical)}):')
        for f in critical:
            print(f'  [{f["block"]}] Slide {f["slide"]} "{f["title"]}"')
            print(f'    {f["rule"]}: {f["message"]}')
            if f['fix']:
                print(f'    → Fix: {f["fix"]}')

    if warnings:
        print(f'\n🟡 WARNING ({len(warnings)}):')
        for f in warnings:
            print(f'  [{f["block"]}] Slide {f["slide"]} "{f["title"]}"')
            print(f'    {f["rule"]}: {f["message"]}')
            if f['fix']:
                print(f'    → Fix: {f["fix"]}')

    if infos:
        print(f'\n🔵 INFO ({len(infos)}):')
        for f in infos:
            print(f'  [{f["block"]}] Slide {f["slide"]} "{f["title"]}"')
            print(f'    {f["rule"]}: {f["message"]}')

    # Verdict
    print('\n' + '-' * 70)
    if critical:
        print(f'❌ REJECT — {len(critical)} critical issue(s) must be fixed before build')
    elif len(warnings) > 5:
        print(f'⚠️  REVIEW — {len(warnings)} warning(s) should be addressed')
    elif warnings:
        print(f'⚠️  PASS WITH WARNINGS — {len(warnings)} minor issue(s)')
    else:
        print('✅ PASS — No issues found')
    print('-' * 70)


def main(argv=None):
    parser = argparse.ArgumentParser(
        description='Convert Remarp markdown to reactive-presentation HTML'
    )
    subparsers = parser.add_subparsers(dest='command', help='Available commands')

    # Build command
    build_parser = subparsers.add_parser('build', help='Build presentation(s)')
    build_parser.add_argument('path', help='Input file or project directory')
    build_parser.add_argument('-o', '--output', help='Output directory')
    build_parser.add_argument('--block', help='Build only specific block')
    build_parser.add_argument('--lang', choices=['ko', 'en'], help='Override source language')

    studio_parser = subparsers.add_parser('studio', help='Build isolated editor output and versioned source map')
    studio_parser.add_argument('path', help='Snapshot file or project directory')
    studio_parser.add_argument('-o', '--output', required=True, help='Isolated preview output directory')

    # Sync command
    sync_parser = subparsers.add_parser('sync', help='Rebuild source and all dependent presentation output')
    sync_parser.add_argument('path', help='Project directory')
    sync_parser.add_argument('-o', '--output', help='Output directory')

    # Migrate command
    migrate_parser = subparsers.add_parser('migrate', help='Migrate Marp to Remarp')
    migrate_parser.add_argument('marp_file', help='Input Marp file')
    migrate_parser.add_argument('-o', '--output', required=True, help='Output directory')

    # Issues command
    issues_parser = subparsers.add_parser('issues', help='List all <!-- issue: --> annotations')
    issues_parser.add_argument('path', help='Input file or project directory')
    issues_parser.add_argument('--json', action='store_true', dest='json_output', help='Output as JSON')

    # Validate command — rejection loop checker
    validate_parser = subparsers.add_parser('validate', help='Validate Remarp source for quality issues (rejection loop)')
    validate_parser.add_argument('path', help='Input file or project directory')
    validate_parser.add_argument('--json', action='store_true', dest='json_output', help='Output as JSON')

    args = parser.parse_args(argv)

    if args.command == 'studio':
        # Kept separate from ordinary exports; no editor metadata in published decks.
        spec = importlib.util.spec_from_file_location('remarp_studio', Path(__file__).resolve().with_name('remarp_studio.py'))
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module.export_studio(sys.modules[__name__], Path(args.path), Path(args.output))

    if args.command in ('build', 'sync'):
        findings = validate_presentation(Path(args.path))
        if any(f['severity'] == 'CRITICAL' for f in findings):
            return 1

    if args.command == 'build':
        try:
            input_path = Path(args.path)

            if input_path.is_file():
                # Single file build
                with open(input_path, 'r', encoding='utf-8') as f:
                    content = f.read()

                remarp_parser = RemarpParser(content)
                config, blocks = remarp_parser.parse()

                output_dir = Path(args.output) if args.output else input_path.parent / 'slides'
                output_dir.mkdir(parents=True, exist_ok=True)

                assets = RemarpProjectBuilder(str(input_path.parent), str(output_dir))
                assets.main_config = config
                assets._process_theme_config()
                assets._copy_theme_assets_to_output()
                assets._copy_framework_assets()
                html_gen = RemarpHTMLGenerator(lang=args.lang or config.get('lang', 'ko'), output_dir=str(output_dir))
                html_gen.archify_source_dir = str(input_path.parent)
                html_gen.archify_source_name = input_path.stem

                built = []
                for block_name, slides in blocks.items():
                    html_gen.block_key = block_name
                    html_gen.block_title = (
                        _configured_block_title(config, block_name)
                        or _derive_block_title(config, content, input_path.stem)
                    )
                    html_content = html_gen.generate_block(block_name, slides, config,
                                                           source_file=input_path.name)
                    output_file = output_dir / f'{block_name}.html'

                    with open(output_file, 'w', encoding='utf-8') as f:
                        f.write(html_content)

                    built.append(str(output_file))
                    print(f'Generated: {output_file}')

                assets._copy_referenced_icons([str(path) for path in output_dir.glob('*.html')])
                print(f'\nBuild complete. {len(blocks)} block(s) generated.')

            elif input_path.is_dir():
                # Project build
                builder = RemarpProjectBuilder(str(input_path), args.output)

                if not builder.load_project():
                    print(f'Error: No .md or .remarp.md files found in {input_path}')
                    return 2

                if args.lang:
                    builder.lang_override = args.lang
                    builder.main_config['lang'] = args.lang
                if args.block:
                    output = builder.build_block(args.block)
                    if output:
                        print(f'Generated: {output}')
                    else:
                        print(f'Error: Block "{args.block}" not found', file=sys.stderr)
                        return 2
                else:
                    built = builder.build_all()
                    for f in built:
                        print(f'Generated: {f}')
                    print(f'\nBuild complete. {len(built)} file(s) generated.')
        except (ArchifyBuildError, RemarpInputError, OSError) as e:
            print(f'ERROR: {e}', file=sys.stderr)
            sys.exit(1)

    elif args.command == 'sync':
        # Markdown mtimes cannot describe global config, referenced specs, removed
        # blocks or framework changes. Regenerate all dependencies until a cache
        # with that contract is implemented and tested.
        try:
            builder = RemarpProjectBuilder(args.path, args.output)
            if not builder.load_project():
                return 2
            built = builder.build_all()
            print(f'Sync complete. {len(built)} file(s) rebuilt, including index and TOC.')
        except (ArchifyBuildError, RemarpInputError, OSError) as exc:
            print(f'ERROR: {exc}', file=sys.stderr)
            return 1

    elif args.command == 'issues':
        try:
            input_path = Path(args.path)
            all_issues: List[Dict[str, Any]] = []

            # Collect .md / .remarp.md files
            md_files: List[Path] = []
            if input_path.is_file():
                md_files = [input_path]
            elif input_path.is_dir():
                md_files = list(_discover_sources(input_path).values())
            else:
                raise RemarpInputError(f'{input_path} not found')

            for md_file in md_files:
                with open(md_file, 'r', encoding='utf-8') as f:
                    content = f.read()
                rp = RemarpParser(content)
                _config, blocks = rp.parse()
                for block_name, slides in blocks.items():
                    for slide in slides:
                        if slide.issues:
                            # Extract first heading as slide title
                            title_match = re.match(r'^#+\s+(.+)', slide.content)
                            title = title_match.group(1) if title_match else f'(slide {slide.index + 1})'
                            for issue_text in slide.issues:
                                all_issues.append({
                                    'file': str(md_file),
                                    'block': block_name,
                                    'slide': slide.index + 1,
                                    'title': title,
                                    'issue': issue_text,
                                })

            if not all_issues:
                print('[]' if args.json_output else 'No issues found.')
                return

            if args.json_output:
                import json as json_mod
                print(json_mod.dumps(all_issues, ensure_ascii=False, indent=2))
            else:
                current_file = ''
                for item in all_issues:
                    if item['file'] != current_file:
                        current_file = item['file']
                        print(f'\n## {current_file}')
                    print(f'  [{item["block"]}] Slide {item["slide"]} "{item["title"]}"')
                    print(f'    → {item["issue"]}')
                print(f'\nTotal: {len(all_issues)} issue(s) across {len(md_files)} file(s).')

        except (ValueError, OSError, UnicodeError) as exc:
            if args.json_output:
                print(json.dumps({'error': str(exc)}, ensure_ascii=False))
            else:
                print(f'ERROR: {exc}', file=sys.stderr)
            return 2

    elif args.command == 'validate':
        input_path = Path(args.path)
        findings = validate_presentation(input_path, json_output=args.json_output)
        if not findings and not args.json_output:
            print('\n✅ All slides passed validation.')
        return 1 if any(f['severity'] == 'CRITICAL' for f in findings) else 0

    elif args.command == 'migrate':
        migrated = migrate_marp_to_remarp(args.marp_file, args.output)
        for f in migrated:
            print(f'Migrated: {f}')
        print('\nMigration complete. Review the output and adjust directives as needed.')

    else:
        parser.print_help()


if __name__ == '__main__':
    sys.exit(main())
