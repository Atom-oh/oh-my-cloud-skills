#!/usr/bin/env python3
"""remarp-publish skill helper: unit checks, and an end-to-end run of the real `remarp` CLI.

The end-to-end part drives the CLI launcher as a subprocess against a loopback HTTP shim
around the CLI repository's own `tests/fake_platform.py` (config.json, the deck API, /me,
/workspace and presigned S3 URLs). Sign-in is seeded as an unexpired fake token in a
temporary XDG_CONFIG_HOME: `remarp login` itself talks to a fixed Cognito host and is not
exercised. The CLI source comes from REMARP_CLI_SRC (a `platform/cli` directory) or a
sparse clone of the public repository; without either the part prints SKIPPED-E2E.
"""
from __future__ import annotations

import base64
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / 'plugins/aws-content-plugin/skills/remarp-publish/scripts/remarp_publish.py'
REPO_URL = 'https://github.com/Atom-oh/reactive_presentation.git'
# The CLI commit this test was verified against; bump it deliberately after re-verifying.
CLI_COMMIT = '57ae2ed751d67ad77d60cc0b37db85c47301c2e6'
FAILURES = []


def check(cond, msg, detail=''):
    if not cond:
        FAILURES.append('%s %s' % (msg, detail))


def run(args, env, cwd=None, timeout=60):
    return subprocess.run([sys.executable, '-I', str(HELPER)] + args, env=env, cwd=cwd, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)


def base_env(tmp: Path) -> dict:
    env = {k: v for k, v in os.environ.items() if not k.startswith('REMARP_')}
    env.update(HOME=str(tmp / 'home'), XDG_CONFIG_HOME=str(tmp / 'xdg'), PATH='/usr/bin:/bin')
    (tmp / 'home').mkdir(parents=True, exist_ok=True)
    return env


def git(args, cwd):
    subprocess.run(['git'] + args, cwd=str(cwd), check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


# --- unit checks (no CLI needed) ---------------------------------------------------------------

def unit_changes(tmp: Path, env: dict):
    s = tmp / 'sess'
    (s / 'deck/common').mkdir(parents=True)
    (s / 'deck/index.html').write_text('<h1>old</h1>')
    (s / 'deck/common/a.css').write_text('a{}')
    (s / 'deck/.remarp-manifest.json').write_text(json.dumps({'slug': 'x', 'rev': 2, 'vid': 'v2'}))
    shutil.copytree(str(s / 'deck'), str(s / 'baseline'))
    r = run(['changes', str(s / 'deck'), '--json'], env)
    data = json.loads(r.stdout)
    check(data['modified'] == [] and data['added'] == [] and data['pulled']['rev'] == 2, 'changes: clean', r.stdout)
    (s / 'deck/index.html').write_text('<h1>new</h1>')
    (s / 'deck/common/a.css').write_text('b{}')
    (s / 'deck/shot.png.bak').write_text('x')
    (s / 'deck/.env').write_text('SECRET=1')
    (s / 'deck/x.pyc').write_bytes(b'x')
    r = run(['changes', str(s / 'deck')], env)
    check('modified (2): common/a.css, index.html' in r.stdout, 'changes: modified listed', r.stdout)
    check('COMMON CHANGED' in r.stdout, 'changes: common flagged', r.stdout)
    check('STRAY FILES' in r.stdout and 'shot.png.bak' in r.stdout, 'changes: stray flagged', r.stdout)
    check('modified (2)' in r.stdout and 'x.pyc' not in r.stdout, 'changes: .env/.pyc not counted, like the CLI',
          r.stdout)
    check('never uploads environment files; move them out anyway: .env' in r.stdout, 'changes: .env noted', r.stdout)
    os.symlink(str(s / 'deck/common'), str(s / 'deck/linked'))
    r = run(['changes', str(s / 'deck')], env)
    check('DIRECTORY SYMLINKS' in r.stdout and 'linked' in r.stdout, 'changes: directory symlink flagged', r.stdout)
    os.unlink(str(s / 'deck/linked'))


def unit_check(tmp: Path, env: dict):
    deck = tmp / 'cdeck'
    deck.mkdir()
    (deck / 'index.html').write_text('<h1>x</h1>')
    r = run(['check', str(deck)], env)
    check(r.returncode == 0 and 'SKIPPED (not found' in r.stdout, 'check: missing -> skipped', r.stdout + r.stderr)
    stub = tmp / 'publish_check.py'
    stub.write_text('import json,sys\nprint(json.dumps({"score":84,"max":100,"label":"검토 권장","critical":0,'
                    '"warnings":1,"rendered":False,"caps":["cap msg"],"categories":[{"name":"구성","score":20,'
                    '"max":20}],"findings":[{"severity":"warning","message":"긴 제목","slides":[3]},'
                    '{"severity":"info","message":"info only"}]}, ensure_ascii=False))\n')
    e = dict(env, REMARP_PUBLISH_CHECK=str(stub))
    r = run(['check', str(deck)], e)
    check('publish_check: 84/100 검토 권장' in r.stdout, 'check: score line', r.stdout + r.stderr)
    check('render was not measured' in r.stdout and '[warning] 긴 제목 (slides 3)' in r.stdout,
          'check: render note and warning', r.stdout)
    check('info only' not in r.stdout, 'check: info findings omitted', r.stdout)
    stub.write_text('import sys\nsys.stderr.write("Traceback...\\nCheckError: 폴더 없음\\n"); sys.exit(1)\n')
    r = run(['check', str(deck)], e)
    check(r.returncode == 0 and 'SKIPPED (CheckError: 폴더 없음)' in r.stdout, 'check: failure -> skipped', r.stdout)


def unit_install(tmp: Path, env: dict):
    """install/update from a local repository shaped like reactive_presentation."""
    src = tmp / 'fake-upstream'
    cli = src / 'platform/cli'
    (cli / 'remarp_cli').mkdir(parents=True)
    (src / 'big-deck').mkdir()
    (src / 'big-deck/index.html').write_text('not needed by the CLI')
    (cli / 'remarp').write_text('#!/usr/bin/env python3\nimport sys\nprint("usage: remarp publish pull v1")\n')
    (cli / 'remarp').chmod(0o755)
    (cli / 'remarp_cli/cli.py').write_text('')
    git(['init', '-q', '-b', 'main'], src)
    git(['-c', 'user.email=t@e', '-c', 'user.name=t', 'add', '-A'], src)
    git(['-c', 'user.email=t@e', '-c', 'user.name=t', 'commit', '-q', '-m', 'one'], src)
    url = 'file://%s' % src
    r = run(['install', '--repo', url], env)
    clone = Path(env['HOME']) / '.local/share/remarp-cli/reactive_presentation'
    link = Path(env['HOME']) / '.local/bin/remarp'
    check(r.returncode == 0 and link.is_symlink(), 'install: clone + link', r.stdout + r.stderr)
    check(not (clone / 'big-deck').exists(), 'install: sparse checkout excludes decks')
    r = run(['doctor', '--json'], env)
    data = json.loads(r.stdout)
    check(data['cli'] == str(link) and data['managed'] is True, 'doctor: finds the managed link', r.stdout)
    (cli / 'remarp').write_text('#!/usr/bin/env python3\nprint("usage: remarp publish pull v2")\n')
    git(['-c', 'user.email=t@e', '-c', 'user.name=t', 'commit', '-q', '-am', 'two'], src)
    r = run(['doctor', '--json', '--fetch'], env)
    check(json.loads(r.stdout).get('update_available') is True, 'doctor --fetch: update seen', r.stdout + r.stderr)
    r = run(['install', '--update'], env)
    check(r.returncode == 0 and 'Updated remarp CLI' in r.stdout, 'install --update', r.stdout + r.stderr)
    check('v2' in (clone / 'platform/cli/remarp').read_text(), 'install --update: new content')
    r = run(['cli', '--', 'login'], env)
    check(r.returncode == 2 and 'own terminal' in r.stderr, 'cli: login refused', r.stderr)
    r = run(['cli', '--', '--base-url', 'https://x.test', 'login'], env)
    check(r.returncode == 2 and 'own terminal' in r.stderr, 'cli: login after --base-url refused', r.stderr)
    # A foreign `remarp` already in ~/.local/bin is left alone.
    shutil.rmtree(str(Path(env['HOME']) / '.local'))
    link.parent.mkdir(parents=True)
    link.write_text('#!/bin/sh\necho other\n')
    r = run(['install', '--repo', url], env)
    check(r.returncode == 0 and 'left alone' in r.stdout and link.read_text().endswith('other\n'),
          'install: existing remarp kept', r.stdout + r.stderr)


# --- end to end ------------------------------------------------------------------------------

def cli_source(tmp: Path):
    src = os.environ.get('REMARP_CLI_SRC')
    if src:
        return Path(src)
    if shutil.which('git') is None:
        return None
    dest = tmp / 'rp'
    dest.mkdir()
    try:
        for cmd in (['init', '-q'], ['remote', 'add', 'origin', REPO_URL],
                    ['sparse-checkout', 'set', '--no-cone', '/platform/cli/'],
                    ['fetch', '-q', '--depth', '1', '--filter=blob:none', 'origin', CLI_COMMIT],
                    ['checkout', '-q', '--detach', 'FETCH_HEAD']):
            subprocess.run(['git'] + cmd, cwd=str(dest), check=True, timeout=90,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except (subprocess.SubprocessError, OSError):
        return None
    return dest / 'platform/cli'


def jwt(exp):
    def seg(obj):
        return base64.urlsafe_b64encode(json.dumps(obj).encode()).rstrip(b'=').decode()
    return '%s.%s.sig' % (seg({'alg': 'none'}), seg({'sub': 'sub-me', 'exp': exp}))


class Shim:
    """Serves FakePlatform over loopback HTTP the way CloudFront + API + S3 answer the CLI."""

    def __init__(self, platform):
        self.platform = platform
        self.token = ''
        shim = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, format, *args):  # noqa: A002
                pass

            def _send(self, status, body=b'', ctype='application/json'):
                self.send_response(status)
                self.send_header('Content-Type', ctype)
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def _handle(self):
                n = int(self.headers.get('Content-Length') or 0)
                body = self.rfile.read(n) if n else None
                path = self.path
                if path == '/config.json':
                    return self._send(200, json.dumps({'apiVersion': 1, 'region': 'ap-northeast-2',
                                                       'userPoolId': 'ap-northeast-2_Fake', 'clientId': 'c'}).encode())
                if path.startswith('/s3/'):
                    status, raw = shim.platform.transport(self.command, 'https://s3.fake/' + path[4:],
                                                          {'x-amz-checksum-sha256': self.headers.get(
                                                              'x-amz-checksum-sha256')} if self.command == 'PUT'
                                                          else {}, body)
                    return self._send(status, raw, 'application/octet-stream')
                if not path.startswith('/api/v1/'):
                    return self._send(404, b'<html>hub 404</html>', 'text/html')
                if self.headers.get('X-Remarp-Token') != shim.token:
                    return self._send(401, json.dumps({'code': 'unauthorized'}).encode())
                try:
                    if path == '/api/v1/me':
                        out = {'sub': 'sub-me', 'name': 'Tester', 'isAdmin': False,
                               'owned': sorted(shim.platform.decks), 'editing': []}
                    elif path == '/api/v1/workspace':
                        out = {'drafts': [], 'canPublish': True, 'folders': [], 'decks': [
                            dict(slug=d['slug'], title=d['title'], headRev=d['headRev'], customer=d.get('customer'),
                                 editable=True, owned=True) for d in shim.platform.decks.values()]}
                    else:
                        out = shim.platform.request(self.command, path, json.loads(body) if body else None)
                except Exception as e:  # noqa: BLE001
                    status = getattr(e, 'status', 500)
                    payload = getattr(e, 'body', None)
                    payload = payload if isinstance(payload, dict) else {'code': getattr(e, 'code', 'error')}
                    return self._send(status, json.dumps(payload).encode())
                raw = json.dumps(out).replace('https://s3.fake/', shim.url + '/s3/')
                return self._send(200, raw.encode())

            do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = _handle

        self.httpd = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.url = 'http://127.0.0.1:%d' % self.httpd.server_address[1]
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()


def e2e(tmp: Path, src: Path):
    sys.path.insert(0, str(src))
    sys.path.insert(0, str(src / 'tests'))
    from fake_platform import FakePlatform, sha  # noqa: E402

    platform = FakePlatform()
    platform.seed('aws-demo', {
        'index.html': '<html><body><section class="slide"><h1>EKS 운영 전략</h1><p>2025년 기준</p></section>'
                      '</body></html>'.encode('utf-8'),
        'common/theme.css': b'.slide{color:#222}',
    }, title='EKS 운영 전략 데모')
    shim = Shim(platform)
    shim.token = jwt(int(time.time()) + 3600)
    env = base_env(tmp)
    launcher = src / 'remarp'
    env.update(REMARP_BASE_URL=shim.url, REMARP_CLI=str(launcher))

    # Not signed in yet: every path says so and points at `remarp login`.
    r = run(['doctor', '--json'], env)
    check(json.loads(r.stdout)['signed_in'] is False, 'e2e: doctor not signed in', r.stdout + r.stderr)
    r = run(['decks'], env)
    check(r.returncode == 5 and 'login' in r.stderr, 'e2e: decks not signed in -> exit 5', r.stderr)
    r = run(['prepare', 'aws-demo', '--workdir', str(tmp / 'nologin')], env)
    check(r.returncode == 5 and r.stderr.count('not signed in to') == 1 and not list((tmp / 'nologin').iterdir()),
          'e2e: prepare not signed in -> exit 5, one message, no folder left', r.stderr)

    creds = Path(env['XDG_CONFIG_HOME']) / 'remarp/credentials.json'
    creds.parent.mkdir(parents=True)
    creds.write_text(json.dumps({shim.url: {'idToken': shim.token, 'refreshToken': 'r',
                                            'expiresAt': int(time.time()) + 3600, 'username': 'tester@example.test'}}))
    r = run(['doctor', '--json'], env)
    check(json.loads(r.stdout)['signed_in'] is True, 'e2e: doctor signed in', r.stdout + r.stderr)
    r = run(['decks', '--match', 'EKS 운영 전략 데모', '--json'], env)
    got = json.loads(r.stdout) if r.returncode == 0 else {}
    check(got.get('match') == 'exact' and [d['slug'] for d in got['decks']] == ['aws-demo'],
          'e2e: decks finds by full title', r.stdout + r.stderr)
    r = run(['decks', '--match', 'aws-demo'], env)
    check(r.stdout.startswith('EXACT MATCH') and 'aws-demo' in r.stdout, 'e2e: decks exact slug', r.stdout)
    # A slug that is not a deck never resolves to a longer one, even when it is the only candidate.
    for partial in ('aws', '운영 전략'):
        r = run(['decks', '--match', partial, '--json'], env)
        got = json.loads(r.stdout) if r.returncode == 0 else {}
        check(got.get('match') == 'similar' and [d['slug'] for d in got['decks']] == ['aws-demo'],
              'e2e: decks %r is a candidate, not a match' % partial, r.stdout + r.stderr)
    r = run(['decks', '--match', 'aws'], env)
    check(r.stdout.startswith('NO EXACT MATCH') and 'let the user choose' in r.stdout, 'e2e: decks similar banner',
          r.stdout)
    r = run(['decks', '--match', 'nothing-like-it', '--json'], env)
    check(r.returncode == 0 and json.loads(r.stdout).get('match') == 'none', 'e2e: decks no match', r.stdout)

    work = tmp / 'work'
    r = run(['prepare', 'aws-demo', '--workdir', str(work)], env)
    check(r.returncode == 0 and 'Pulled aws-demo rev 1' in r.stdout, 'e2e: prepare pulls', r.stdout + r.stderr)
    r2 = run(['prepare', 'aws-demo', '--workdir', str(work)], env)
    r3 = run(['prepare', 'aws-demo', '--workdir', str(work)], env)
    check(r2.returncode == 0 and r3.returncode == 0 and len(list(work.iterdir())) == 3,
          'e2e: repeated prepare gets its own session folder', r2.stderr + r3.stderr)
    session = sorted(work.iterdir())[0]
    deck = session / 'deck'
    check((session / 'baseline/index.html').is_file() and (session / 'review').is_dir(), 'e2e: session layout')

    # The edit the user asked for, in place, design untouched.
    index = deck / 'index.html'
    index.write_text(index.read_text(encoding='utf-8').replace('2025년', '2026년'), encoding='utf-8')
    (deck / '.env').write_text('TOKEN=never-uploaded\n')
    r = run(['changes', str(deck), '--json'], env)
    ch = json.loads(r.stdout)
    check(ch['modified'] == ['index.html'] and not ch['common_changes'] and not ch['stray'],
          'e2e: changes shows the one edit', r.stdout)

    r = run(['cli', '--', 'publish', str(deck)], env)
    check(r.returncode == 0 and 'Published aws-demo rev 2' in r.stdout and 'URL: %s/aws-demo/' % shim.url in r.stdout,
          'e2e: publish rev 2 with URL', r.stdout + r.stderr)
    published = platform.heads.get(('aws-demo', 2), {})
    check(published.get('index.html', ('',))[0] == sha(index.read_bytes()), 'e2e: platform holds the edited bytes')
    check('common/theme.css' in published and '.remarp-manifest.json' not in published and '.env' not in published,
          'e2e: unchanged files kept, state file and .env not uploaded', str(sorted(published)))
    (deck / '.env').unlink()
    for bad in ('../escape', 'a/b', 'Upper'):
        r = run(['prepare', bad, '--workdir', str(tmp / 'bad')], env)
        check(r.returncode == 2 and not (tmp / 'bad').exists() and not (tmp / 'escape').exists(),
              'e2e: prepare refuses slug %r' % bad, r.stderr)

    # exit 3: a common/ change without approval publishes nothing.
    (deck / 'common/theme.css').write_text('.slide{color:#000}')
    r = run(['cli', '--', 'publish', str(deck)], env)
    check(r.returncode == 3 and ('aws-demo', 3) not in platform.heads, 'e2e: common change -> exit 3', r.stderr)
    shutil.copy(str(session / 'baseline/common/theme.css'), str(deck / 'common/theme.css'))

    # exit 4: someone else published after this pull.
    r = run(['prepare', 'aws-demo', '--workdir', str(tmp / 'work2')], env)
    other = next((tmp / 'work2').iterdir()) / 'deck'
    (other / 'index.html').write_text('<h1>other edit</h1>')
    r = run(['cli', '--', 'publish', str(other)], env)
    check(r.returncode == 0 and 'rev 3' in r.stdout, 'e2e: concurrent publish rev 3', r.stdout + r.stderr)
    r = run(['cli', '--', 'publish', str(deck)], env)
    check(r.returncode == 4 and 'nothing was published' in r.stderr, 'e2e: stale base -> exit 4', r.stderr)

    # A customer deck keeps its customer and is reported under /<customer>/.
    platform.customers['acme'] = {}
    platform.seed('acme-deck', {'index.html': b'<h1>acme</h1>'}, customer='acme')
    r = run(['prepare', 'acme-deck', '--workdir', str(tmp / 'work3')], env)
    cdeck = next((tmp / 'work3').iterdir()) / 'deck'
    (cdeck / 'index.html').write_text('<h1>acme v2</h1>')
    r = run(['cli', '--', 'publish', str(cdeck)], env)
    check(r.returncode == 0 and 'URL: %s/acme/acme-deck/' % shim.url in r.stdout, 'e2e: customer URL kept',
          r.stdout + r.stderr)
    # A Remarp source deck is recognised, so the skill picks the source-plus-HTML edit path.
    platform.seed('src-deck', {'_presentation.md': b'---\nremarp: true\ntitle: "Src"\n---\n',
                               '01-intro.md': b'---\nremarp: true\nblock: 01-intro\n---\n# Hi\n',
                               'index.html': b'<h1>Hi</h1>'})
    r = run(['prepare', 'src-deck', '--workdir', str(tmp / 'work4')], env)
    check(r.returncode == 0 and 'kind:     remarp-source' in r.stdout, 'e2e: remarp-source kind', r.stdout + r.stderr)
    shim.httpd.shutdown()


def main():
    tmp = Path(tempfile.mkdtemp(prefix='remarp-publish-test-'))
    try:
        env = base_env(tmp / 'u')
        unit_changes(tmp / 'u', env)
        unit_check(tmp / 'u', env)
        if shutil.which('git'):
            unit_install(tmp / 'i', base_env(tmp / 'i'))
        src = cli_source(tmp)
        if src is None or not (src / 'tests/fake_platform.py').is_file():
            print('SKIPPED-E2E: remarp CLI source unavailable (set REMARP_CLI_SRC)')
        else:
            e2e(tmp / 'e', src)
            print('e2e ran against %s' % src)
    finally:
        shutil.rmtree(str(tmp), ignore_errors=True)
    if FAILURES:
        print('\n'.join('FAIL: ' + f for f in FAILURES))
        return 1
    print('remarp-publish helper: all checks passed')
    return 0


if __name__ == '__main__':
    sys.exit(main())
