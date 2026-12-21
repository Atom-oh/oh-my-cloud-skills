#!/usr/bin/env python3
"""Helper for the remarp-publish skill: find, install and drive the `remarp` CLI safely.

  remarp_publish.py doctor [--json] [--fetch]          where the CLI and publish_check are
  remarp_publish.py install [--update] [--repo URL]     managed sparse clone + ~/.local/bin/remarp
  remarp_publish.py cli -- <remarp arguments>           run the resolved CLI (no PATH needed)
  remarp_publish.py decks [--match TEXT] [--json]       decks you can edit, with titles
  remarp_publish.py prepare <slug> [--workdir DIR]      pull into a new session folder + baseline
  remarp_publish.py changes <deck-dir> [--json]         what publish would change, stray files
  remarp_publish.py check <deck-dir> [--json]           Remarp Mac publish_check score, if present

It never reads, prints or asks for a password or token: sign-in stays `remarp login` in the
user's own terminal. Stdlib only; Python 3.9+.
"""
from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import unicodedata
from pathlib import Path
from typing import Dict, List, Optional

REPO_URL = 'https://github.com/Atom-oh/reactive_presentation.git'
SPARSE = ('/platform/cli/remarp', '/platform/cli/remarp_cli/')
LAUNCHER = Path('platform') / 'cli' / 'remarp'
DEFAULT_BASE_URL = 'https://presentation.atomai.click'
# Files `remarp publish` uploads byte for byte unless the CLI skips them (manifest.py SKIP_*).
CLI_SKIPS = {'.git', '__pycache__', '.DS_Store', '.remarp-manifest.json'}
STRAY = re.compile(r'(\.(bak|orig|rej|swp|tmp|log|pyc)$|~$|^\.omc$|^node_modules$|^\.remarp-(?!manifest\.json$))')
EXIT_NOT_SIGNED_IN = 5
EXIT_NO_CLI = 6


def home() -> Path:
    return Path(os.environ.get('HOME') or os.path.expanduser('~'))


def install_root() -> Path:
    env = os.environ.get('REMARP_CLI_HOME')
    return Path(env) if env else home() / '.local' / 'share' / 'remarp-cli'


def bin_link() -> Path:
    env = os.environ.get('REMARP_BIN_DIR')
    return (Path(env) if env else home() / '.local' / 'bin') / 'remarp'


def managed_clone() -> Path:
    return install_root() / 'reactive_presentation'


def is_launcher(path: Path) -> bool:
    """A remarp launcher: the file itself plus its `remarp_cli` package beside the real path."""
    try:
        real = Path(os.path.realpath(str(path)))
    except OSError:
        return False
    return real.is_file() and (real.parent / 'remarp_cli' / 'cli.py').is_file()


def find_cli() -> Optional[Path]:
    candidates: List[Path] = []
    if os.environ.get('REMARP_CLI'):
        candidates.append(Path(os.environ['REMARP_CLI']))
    which = shutil.which('remarp')
    if which:
        candidates.append(Path(which))
    candidates += [bin_link(), managed_clone() / LAUNCHER]
    for c in candidates:
        if is_launcher(c):
            return Path(os.path.abspath(str(c)))
    return None


def cli_source(cli: Path) -> Path:
    return Path(os.path.realpath(str(cli))).parent


GIT_TIMEOUT = 120


def git(args: List[str], cwd: Optional[Path] = None, check: bool = True) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(['git'] + args, cwd=str(cwd) if cwd else None, check=check, timeout=GIT_TIMEOUT,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    except subprocess.TimeoutExpired:
        if check:
            raise
        return subprocess.CompletedProcess(args, 124, '', 'git %s: no answer within %d s' % (args[0], GIT_TIMEOUT))


def repo_of(source: Path) -> Optional[Path]:
    r = git(['rev-parse', '--show-toplevel'], cwd=source, check=False)
    return Path(r.stdout.strip()) if r.returncode == 0 and r.stdout.strip() else None


def find_publish_check() -> Optional[Path]:
    env = os.environ.get('REMARP_PUBLISH_CHECK')
    if env:
        return Path(env) if Path(env).is_file() else None
    rel = Path('remarp.app') / 'Contents' / 'Resources' / 'app' / 'publish_check.py'
    for root in (home() / 'Applications', Path('/Applications')):
        if (root / rel).is_file():
            return root / rel
    return None


def base_url(flag: Optional[str] = None) -> str:
    return (flag or os.environ.get('REMARP_BASE_URL') or DEFAULT_BASE_URL).rstrip('/')


def run_cli(cli: Path, args: List[str], capture: bool = True,
            timeout: Optional[int] = None) -> subprocess.CompletedProcess:
    # -I is safe: the launcher puts its own real folder on sys.path before importing remarp_cli.
    cmd = [sys.executable, '-I', str(Path(os.path.realpath(str(cli))))] + args
    try:
        if capture:
            return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=timeout)
        return subprocess.run(cmd, timeout=timeout)
    except subprocess.TimeoutExpired:
        return subprocess.CompletedProcess(cmd, 124, '', 'remarp %s: no answer within %d s' % (args[-1], timeout))


def emit(data: dict, as_json: bool, lines: List[str]) -> None:
    if as_json:
        print(json.dumps(data, ensure_ascii=False, indent=2))
    else:
        print('\n'.join(lines))


# --- doctor ---------------------------------------------------------------------------------

def cmd_doctor(args: argparse.Namespace) -> int:
    cli = find_cli()
    info: Dict[str, object] = {'cli': str(cli) if cli else None, 'base_url': base_url(args.base_url),
                               'python': sys.version.split()[0], 'managed_clone': str(managed_clone())}
    if cli:
        src = cli_source(cli)
        repo = repo_of(src)
        info['source'] = str(src)
        info['managed'] = repo is not None and Path(os.path.realpath(str(repo))) == Path(
            os.path.realpath(str(managed_clone())))
        if repo:
            head = git(['rev-parse', '--short', 'HEAD'], cwd=repo, check=False).stdout.strip()
            info['commit'] = head or None
            if args.fetch and info['managed']:
                f = git(['fetch', '-q', '--depth', '1', 'origin', 'main'], cwd=repo, check=False)
                if f.returncode == 0:
                    latest = git(['rev-parse', '--short', 'FETCH_HEAD'], cwd=repo, check=False).stdout.strip()
                    info['latest'] = latest
                    info['update_available'] = bool(latest) and latest != head
                else:
                    info['fetch_error'] = (f.stderr.strip().splitlines() or ['git fetch failed'])[-1]
        who = run_cli(cli, ['--base-url', base_url(args.base_url), 'whoami'], timeout=60)
        info['signed_in'] = who.returncode == 0
        if who.returncode != 0:
            info['whoami_error'] = (who.stderr.strip().splitlines() or ['whoami failed'])[-1]
    pc = find_publish_check()
    info['publish_check'] = str(pc) if pc else None
    lines = ['cli: %s' % (info['cli'] or 'NOT FOUND (run: remarp_publish.py install)')]
    if cli:
        lines.append('cli source: %s%s' % (info['source'], ' (managed clone)' if info.get('managed') else ''))
        if info.get('commit'):
            lines.append('cli commit: %s' % info['commit'])
        if 'update_available' in info:
            lines.append('update available: %s (latest %s)' % (
                'yes' if info['update_available'] else 'no', info.get('latest')))
        if info.get('fetch_error'):
            lines.append('update check failed: %s' % info['fetch_error'])
        lines.append('signed in to %s: %s' % (info['base_url'], 'yes' if info['signed_in'] else
                                              'no (the user runs: %s login)' % info['cli']))
        if info.get('whoami_error'):
            lines.append('  whoami said: %s' % info['whoami_error'])
    lines.append('publish_check: %s' % (info['publish_check'] or 'not found (quality score will be skipped)'))
    lines.append('python: %s' % info['python'])
    emit(info, args.json, lines)
    return 0 if cli else EXIT_NO_CLI


# --- install --------------------------------------------------------------------------------

def cmd_install(args: argparse.Namespace) -> int:
    if shutil.which('git') is None:
        print('error: git is required (on macOS: xcode-select --install)', file=sys.stderr)
        return 1
    clone = managed_clone()
    if (clone / '.git').is_dir():
        if args.update:
            before = git(['rev-parse', '--short', 'HEAD'], cwd=clone, check=False).stdout.strip()
            # The checkout refuses rather than discards if someone edited the managed copy.
            for step in (['fetch', '-q', '--depth', '1', 'origin', 'main'], ['checkout', '-q', '--detach', 'FETCH_HEAD']):
                r = git(step, cwd=clone, check=False)
                if r.returncode != 0:
                    print('error: could not update %s (git %s): %s' % (clone, step[0], r.stderr.strip()),
                          file=sys.stderr)
                    return 1
            after = git(['rev-parse', '--short', 'HEAD'], cwd=clone, check=False).stdout.strip()
            print('Updated remarp CLI %s -> %s' % (before, after) if before != after
                  else 'remarp CLI is up to date (%s)' % after)
        else:
            print('remarp CLI already installed in %s (pass --update to update)' % clone)
    else:
        if clone.exists():
            print('error: %s exists but is not a git checkout; move it away first' % clone, file=sys.stderr)
            return 1
        clone.parent.mkdir(parents=True, exist_ok=True)
        for step, cwd in ((['clone', '-q', '--depth', '1', '--filter=blob:none', '--sparse', '--', args.repo,
                            str(clone)], None),
                          (['sparse-checkout', 'set', '--no-cone'] + list(SPARSE), clone)):
            r = git(step, cwd=cwd, check=False)
            if r.returncode != 0:
                shutil.rmtree(str(clone), ignore_errors=True)  # never leave a half-made clone behind
                print('error: git %s failed (sparse checkout needs git 2.35 or later): %s' % (step[0], r.stderr.strip()),
                      file=sys.stderr)
                return 1
        print('Installed remarp CLI %s in %s' % (
            git(['rev-parse', '--short', 'HEAD'], cwd=clone, check=False).stdout.strip(), clone))
    launcher = clone / LAUNCHER
    if not is_launcher(launcher):
        print('error: %s is not a remarp launcher' % launcher, file=sys.stderr)
        return 1
    link = bin_link()
    if link.is_symlink() and os.path.realpath(str(link)) == os.path.realpath(str(launcher)):
        pass
    elif link.exists() or link.is_symlink():
        print('note: %s already exists and was left alone; use %s directly' % (link, launcher))
        link = launcher
    else:
        link.parent.mkdir(parents=True, exist_ok=True)
        link.symlink_to(launcher)
        print('Linked %s -> %s' % (link, launcher))
    r = run_cli(link, ['--help'])
    if r.returncode != 0 or 'publish' not in r.stdout:
        print('error: %s --help failed: %s' % (link, r.stderr.strip()), file=sys.stderr)
        return 1
    on_path = shutil.which('remarp')
    if not on_path or os.path.realpath(on_path) != os.path.realpath(str(launcher)):
        print('note: `remarp` is not on PATH here; call %s, or add %s to PATH' % (link, link.parent))
    return 0


# --- cli passthrough ------------------------------------------------------------------------

def cmd_cli(args: argparse.Namespace) -> int:
    cli = find_cli()
    if not cli:
        print('error: remarp CLI not found; run remarp_publish.py install', file=sys.stderr)
        return EXIT_NO_CLI
    rest = list(args.rest)
    if rest[:1] == ['--']:
        rest = rest[1:]
    words = [w for i, w in enumerate(rest) if not w.startswith('-') and (i == 0 or rest[i - 1] != '--base-url')]
    if words[:1] == ['login']:
        print('error: `remarp login` reads the password from a terminal; the user runs\n  %s login\n'
              'in their own terminal window' % cli, file=sys.stderr)
        return 2
    return run_cli(cli, rest, capture=False).returncode


# --- decks ----------------------------------------------------------------------------------

def load_workspace(cli: Path, url: str) -> dict:
    """GET /api/v1/workspace through the installed CLI's own session code; tokens stay inside it."""
    sys.path.insert(0, str(cli_source(cli)))
    try:
        from remarp_cli.api import Api  # type: ignore
        from remarp_cli.session import NotLoggedIn, Session  # type: ignore
    finally:
        sys.path.pop(0)
    try:
        return Api(Session(url)).get('/api/v1/workspace') or {}
    except NotLoggedIn as e:
        raise SystemExit(_not_signed_in(cli, str(e)))


def _not_signed_in(cli: Path, why: str) -> int:
    print('not signed in: %s\nAsk the user to run, in their own terminal:\n  %s login' % (why, cli), file=sys.stderr)
    return EXIT_NOT_SIGNED_IN


def _norm(text: Optional[str]) -> str:
    return re.sub(r'[\s_\-]+', '', (text or '').casefold())


def cmd_decks(args: argparse.Namespace) -> int:
    cli = find_cli()
    if not cli:
        print('error: remarp CLI not found; run remarp_publish.py install', file=sys.stderr)
        return EXIT_NO_CLI
    url = base_url(args.base_url)
    try:
        ws = load_workspace(cli, url)
    except Exception as e:  # noqa: BLE001 - CliError subclasses come from the CLI package
        print('error: %s' % e, file=sys.stderr)
        return 1
    decks = [d for d in ws.get('decks') or [] if isinstance(d, dict)]
    match = 'all'
    if args.match:
        # A slug counts only when it is exactly the slug; a title when it equals the title apart from case
        # and spacing. Anything else is a candidate the user must choose, even when it is the only one.
        raw = args.match.strip().lower()
        q = _norm(args.match)
        exact = [d for d in decks if (d.get('slug') or '').lower() == raw or (q and _norm(d.get('title')) == q)]
        if exact:
            decks, match = exact, 'exact'
        else:
            decks = [d for d in decks if q and (q in _norm(d.get('slug')) or q in _norm(d.get('title')))]
            match = 'similar' if decks else 'none'
    decks.sort(key=lambda d: (not d.get('editable'), d.get('customer') or '', d.get('slug') or ''))
    rows = []
    for d in decks:
        prefix = '/%s' % d['customer'] if d.get('customer') else ''
        rows.append({'slug': d.get('slug'), 'title': d.get('title'), 'customer': d.get('customer'),
                     'headRev': d.get('headRev'), 'editable': bool(d.get('editable')),
                     'owned': bool(d.get('owned')), 'takenDown': bool(d.get('takenDown')),
                     'url': '%s%s/%s/' % (url, prefix, d.get('slug'))})
    lines = ['%-32s rev %-4s %-12s %s%s' % (r['slug'], r['headRev'], r['customer'] or '(public)', r['title'] or '',
                                            '' if r['editable'] else '  [read-only]') for r in rows]
    if match == 'exact':
        lines.insert(0, 'EXACT MATCH for %r:' % args.match)
    elif match == 'similar':
        lines.insert(0, 'NO EXACT MATCH for %r. Similar decks; show them and let the user choose '
                        '(do not pick one, even if only one is listed):' % args.match)
    elif match == 'none':
        lines = ['NO MATCH for %r; list all decks (decks without --match) and ask the user' % args.match]
    emit({'base_url': url, 'match': match, 'decks': rows}, args.json, lines or ['(no decks)'])
    return 0


# --- prepare --------------------------------------------------------------------------------

# The platform's SLUG_PATTERN (platform/api/src/slug.ts).
SLUG = re.compile(r'^[a-z0-9][a-z0-9-]{1,62}$')


def cmd_prepare(args: argparse.Namespace) -> int:
    if not SLUG.match(args.slug):
        print('error: %r is not a deck slug (lowercase letters, digits and hyphens); for a URL use its last '
              'path segment' % args.slug, file=sys.stderr)
        return 2
    cli = find_cli()
    if not cli:
        print('error: remarp CLI not found; run remarp_publish.py install', file=sys.stderr)
        return EXIT_NO_CLI
    stamp = datetime.datetime.now().strftime('%Y%m%d-%H%M%S')
    root = Path(args.workdir).expanduser()
    root.mkdir(parents=True, exist_ok=True)
    session = root / ('%s-%s' % (args.slug, stamp))
    n = 1
    while True:
        try:
            session.mkdir()
            break
        except FileExistsError:
            n += 1
            session = root / ('%s-%s-%d' % (args.slug, stamp, n))
    deck = session / 'deck'
    pull = ['--base-url', base_url(args.base_url), 'pull', args.slug, str(deck)]
    if args.rev is not None:
        pull += ['--rev', str(args.rev)]
    r = run_cli(cli, pull)
    sys.stdout.write(r.stdout)
    if r.returncode != 0:
        shutil.rmtree(str(session), ignore_errors=True)
        if 'not signed in' in r.stderr or 'has ended' in r.stderr:
            return _not_signed_in(cli, r.stderr.strip())
        sys.stderr.write(r.stderr)
        return r.returncode
    shutil.copytree(str(deck), str(session / 'baseline'), symlinks=True)
    (session / 'review').mkdir()
    print('session: %s\ndeck:     %s   (edit and publish this folder)\nbaseline: %s   (read-only copy)\n'
          'review:   %s   (screenshots and reports; never inside deck/)\nkind:     %s'
          % (session, deck, session / 'baseline', session / 'review', deck_kind(deck)))
    return 0


def deck_kind(deck: Path) -> str:
    for md in sorted(deck.rglob('*.md')):
        if md.relative_to(deck).parts[0] in ('common', '_fw'):
            continue
        if md.name == '_presentation.md':
            return 'remarp-source'
        try:
            head = md.read_text(encoding='utf-8', errors='replace')[:400]
        except OSError:
            continue
        if re.search(r'^remarp:\s*true', head, re.M):
            return 'remarp-source'
    index = deck / 'index.html'
    try:
        text = index.read_text(encoding='utf-8', errors='replace')[:4000]
    except OSError:
        return 'other (no index.html)'
    if 'data-rp-format' in text:
        return 'html-v1'
    if 'slide-framework' in text or re.search(r'<meta\s+name="generator"\s+content="remarp', text):
        return 'remarp-built-html'
    return 'plain-html'


# --- changes --------------------------------------------------------------------------------

def scan(folder: Path) -> Dict[str, str]:
    out: Dict[str, str] = {}
    for root, dirs, files in os.walk(str(folder)):
        for d in dirs:
            if os.path.islink(os.path.join(root, d)):
                out[(Path(root) / d).relative_to(folder).as_posix()] = 'dirlink'
        dirs[:] = sorted(d for d in dirs if d not in CLI_SKIPS and not os.path.islink(os.path.join(root, d)))
        for name in files:
            # The same skips as the CLI's manifest.scan_files.
            if name in CLI_SKIPS or name.endswith('.pyc') or name == '.env' or name.startswith('.env.'):
                continue
            p = Path(root) / name
            if not p.is_file():
                continue  # sockets, FIFOs, broken links
            rel = unicodedata.normalize('NFC', p.relative_to(folder).as_posix())
            digest = hashlib.sha256(p.read_bytes()).hexdigest()
            out[rel] = digest if not p.is_symlink() else 'symlink:' + digest
    return out


def cmd_changes(args: argparse.Namespace) -> int:
    deck = Path(args.deck)
    baseline = Path(args.baseline) if args.baseline else deck.parent / 'baseline'
    if not deck.is_dir():
        print('error: not a folder: %s' % deck, file=sys.stderr)
        return 2
    now = scan(deck)
    dirlinks = sorted(p for p, h in now.items() if h == 'dirlink')
    now = {p: h for p, h in now.items() if h != 'dirlink'}
    env_files = sorted(str(p.relative_to(deck)) for p in deck.rglob('.env*') if p.is_file()
                       and (p.name == '.env' or p.name.startswith('.env.')))
    base = scan(baseline) if baseline.is_dir() else None
    if base is not None:
        base = {p: h for p, h in base.items() if h != 'dirlink'}
    state = None
    try:
        state = json.loads((deck / '.remarp-manifest.json').read_text(encoding='utf-8'))
    except (OSError, ValueError):
        pass
    stray = sorted(p for p in now if any(STRAY.search(part) for part in p.split('/')))
    links = sorted(p for p, h in now.items() if h.startswith('symlink:'))
    data: Dict[str, object] = {'deck': str(deck), 'pulled': state, 'files': len(now), 'stray': stray,
                               'symlinks': links, 'directory_symlinks': dirlinks, 'env_files_skipped': env_files}
    lines = ['deck: %s (%d files to upload)' % (deck, len(now))]
    lines.append('pulled from: %s rev %s' % (state.get('slug'), state.get('rev')) if isinstance(state, dict)
                 else 'pulled from: (no .remarp-manifest.json: a new deck, or publish needs --slug/--overwrite)')
    if base is None:
        lines.append('baseline: not found at %s; cannot list changes' % baseline)
    else:
        added = sorted(set(now) - set(base))
        removed = sorted(set(base) - set(now))
        modified = sorted(p for p in set(now) & set(base) if now[p] != base[p])
        common = sorted(p for p in added + removed + modified if p.startswith('common/'))
        fw = sorted(p for p in added + removed + modified if p.startswith('_fw/'))
        data.update(added=added, removed=removed, modified=modified, common_changes=common, framework_changes=fw)
        for label, items in (('modified', modified), ('added', added), ('removed', removed)):
            lines.append('%s (%d): %s' % (label, len(items), ', '.join(items) or '-'))
        if not (added or removed or modified):
            lines.append('NO CHANGES: publish would report "no changes"')
        if common:
            lines.append('COMMON CHANGED: publish stops with exit 3 unless the user approves '
                         '--allow-common-changes: %s' % ', '.join(common))
        if fw:
            lines.append('FRAMEWORK CHANGED (_fw/): do not hand-edit the shared runtime: %s' % ', '.join(fw))
    if stray:
        lines.append('STRAY FILES would be uploaded (move them out of the deck): %s' % ', '.join(stray))
    if links:
        lines.append('SYMLINKS in the deck (publish uploads their targets): %s' % ', '.join(links))
    if dirlinks:
        lines.append('DIRECTORY SYMLINKS: publish refuses these; replace them with real folders: %s'
                     % ', '.join(dirlinks))
    if env_files:
        lines.append('note: the CLI never uploads environment files; move them out anyway: %s' % ', '.join(env_files))
    emit(data, args.json, lines)
    return 0


# --- check ----------------------------------------------------------------------------------

def cmd_check(args: argparse.Namespace) -> int:
    deck = Path(args.deck)
    if not deck.is_dir():
        print('error: not a folder: %s' % deck, file=sys.stderr)
        return 2
    script = find_publish_check()
    if script is None:
        emit({'status': 'skipped', 'reason': 'publish_check not found'}, args.json,
             ['publish_check: SKIPPED (not found; it ships in the Remarp Mac app from the release that adds the '
              'pre-publish score, at ~/Applications/remarp.app/Contents/Resources/app/publish_check.py, or set '
              'REMARP_PUBLISH_CHECK)'])
        return 0
    try:
        r = subprocess.run([sys.executable, '-I', str(script), str(deck)], stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, text=True, timeout=args.timeout)
    except subprocess.TimeoutExpired:
        emit({'status': 'skipped', 'reason': 'timeout'}, args.json,
             ['publish_check: SKIPPED (no result within %d s)' % args.timeout])
        return 0
    try:
        result = json.loads(r.stdout) if r.returncode == 0 else None
    except ValueError:
        result = None
    if not isinstance(result, dict) or not isinstance(result.get('score'), (int, float)):
        last = (r.stderr.strip().splitlines() or ['no JSON result'])[-1]
        emit({'status': 'skipped', 'reason': last}, args.json, ['publish_check: SKIPPED (%s)' % last])
        return 0
    findings = [f for f in result.get('findings') or [] if isinstance(f, dict)]
    top = [f for f in findings if f.get('severity') in ('critical', 'warning')][:args.limit]
    lines = ['publish_check: %s/%s %s (critical %s, warnings %s)' % (
        result.get('score'), result.get('max', 100), result.get('label', result.get('grade', '')),
        result.get('critical', 0), result.get('warnings', 0))]
    if result.get('rendered') is False:
        lines.append('  note: run outside the Mac app, so the browser render was not measured; the score '
                     'cannot reach GOOD (85+) for that reason alone')
    for cap in result.get('caps') or []:
        lines.append('  cap: %s' % cap)
    for c in result.get('categories') or []:
        if isinstance(c, dict):
            lines.append('  %-10s %s/%s' % (c.get('name'), '-' if c.get('score') is None else c.get('score'),
                                            c.get('max')))
    for f in top:
        slides = f.get('slides') or []
        lines.append('  [%s] %s%s' % (f.get('severity'), f.get('message'),
                                       ' (slides %s)' % ', '.join(map(str, slides[:8])) if slides else ''))
    emit({'status': 'ok', 'script': str(script), 'result': result}, args.json, lines)
    return 0


def main(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog='remarp_publish.py', description=(__doc__ or '').split('\n')[0])
    sub = p.add_subparsers(dest='command', required=True)
    d = sub.add_parser('doctor')
    d.add_argument('--json', action='store_true')
    d.add_argument('--fetch', action='store_true', help='check the managed clone against origin/main')
    d.add_argument('--base-url')
    i = sub.add_parser('install')
    i.add_argument('--update', action='store_true')
    i.add_argument('--repo', default=REPO_URL)
    c = sub.add_parser('cli')
    c.add_argument('rest', nargs=argparse.REMAINDER)
    k = sub.add_parser('decks')
    k.add_argument('--match')
    k.add_argument('--json', action='store_true')
    k.add_argument('--base-url')
    pr = sub.add_parser('prepare')
    pr.add_argument('slug')
    pr.add_argument('--workdir', default=str(home() / 'remarp-work'))
    pr.add_argument('--rev', type=int)
    pr.add_argument('--base-url')
    ch = sub.add_parser('changes')
    ch.add_argument('deck')
    ch.add_argument('--baseline')
    ch.add_argument('--json', action='store_true')
    ck = sub.add_parser('check')
    ck.add_argument('deck')
    ck.add_argument('--json', action='store_true')
    ck.add_argument('--limit', type=int, default=8)
    ck.add_argument('--timeout', type=int, default=120)
    args = p.parse_args(argv)
    return {'doctor': cmd_doctor, 'install': cmd_install, 'cli': cmd_cli, 'decks': cmd_decks,
            'prepare': cmd_prepare, 'changes': cmd_changes, 'check': cmd_check}[args.command](args)


if __name__ == '__main__':
    sys.exit(main())
