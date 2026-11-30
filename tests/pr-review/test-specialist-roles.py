#!/usr/bin/env python3
"""Exercise actual specialized dispatch without provider calls."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]

class SpecialistDispatchTests(unittest.TestCase):
    def run_panel(self, *, extra_prompt=False, missing=False, diff_text=None):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            binary = root / 'bin'; binary.mkdir()
            work = root / 'work'; work.mkdir()
            lenses = root / 'lenses'; lenses.mkdir()
            (lenses / 'FULL.txt').write_text('TRUSTED_BASE_POLICY\nReview the supplied complete input.\n')
            if extra_prompt:
                (lenses / 'L2.txt').write_text('A second old matrix prompt.\n')
            diff = root / 'diff.txt'
            diff.write_text(diff_text or 'diff --git a/scripts/auth.py b/scripts/auth.py\n+changed authentication\n')
            config = root / 'config'; (config / '.claude').mkdir(parents=True)
            program = '''#!/usr/bin/env python3
import json,sys
args=sys.argv[1:]
if MISSING:
 sys.exit(0)
print(json.dumps({'prompt':args[-1],'stdin':sys.stdin.read()}))
'''.replace('MISSING', repr(missing))
            path = binary / 'codex'; path.write_text(program); path.chmod(0o755)
            env = dict(os.environ, PATH=str(binary)+os.pathsep+os.environ['PATH'],
                       ROLE_REVIEW='1', PR_REVIEW_CONFIG_ROOT=str(config),
                       PANEL_TIMEOUT='2', PANEL_RETRIES='1')
            result = subprocess.run(['bash', str(ROOT/'scripts/pr-review/run-panel.sh'),
                str(diff), str(lenses), str(work)], env=env, text=True, capture_output=True)
            outputs = {p.name:json.loads(p.read_text()) for p in (work/'slot').glob('*.md') if p.stat().st_size}
            return result, outputs, (work/'coverage-severe.flag').exists(), (work/'expected.txt').read_text()

    def test_codex_gets_its_specialist_role_and_all_input(self):
        result, outputs, _, expected = self.run_panel()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(set(outputs), {'codex-FULL.md'})
        prompt = outputs['codex-FULL.md']['prompt']
        self.assertIn('SPECIALIST ROLE: correctness', prompt)
        self.assertIn('TRUSTED_BASE_POLICY', prompt)
        self.assertIn('changed authentication', prompt + outputs['codex-FULL.md']['stdin'])
        self.assertEqual(set(expected.splitlines()), {'codex/FULL'})

    def test_high_risk_single_family_cannot_look_complete(self):
        result, _, severe, _ = self.run_panel()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(severe, 'High-risk input requires distinct configured model families')

    def test_specialized_mode_rejects_accidental_multi_lens_fanout(self):
        result, outputs, _, _ = self.run_panel(extra_prompt=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(outputs, {})

    def test_every_configured_role_is_required(self):
        result, _, severe, _ = self.run_panel(missing=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(severe)

    def test_sensitive_documentation_needs_distinct_families(self):
        for path, text in (
            ('README.md', '+Allow AWS IAM roles to assume the deployment role.'),
            ('README.md', '-Authentication requires a valid token.'),
            ('docs/usage.md', '+Disable TLS verification before deployment.'),
            ('docs/runbooks/recovery.md', '+Clarify the procedure.'),
        ):
            with self.subTest(path=path, text=text):
                result, _, severe, _ = self.run_panel(
                    diff_text=f'diff --git a/{path} b/{path}\n{text}\n')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue(severe)

    def test_ordinary_docs_can_keep_an_intentionally_single_family(self):
        result, _, severe, _ = self.run_panel(
            diff_text='diff --git a/README.md b/README.md\n+Clarify a sentence.\n')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(severe)

class ShippedRosterTests(unittest.TestCase):
    """The committed defaults enable codex only, so the roster is a single model family."""

    def gate(self, diff_text):
        script = ROOT / 'scripts/pr-review/specialist_roles.py'
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            manifest = root / 'roles.json'
            made = subprocess.run(['python3', str(script), 'manifest', '1'], text=True,
                                  capture_output=True, check=True)
            manifest.write_text(made.stdout)
            diff = root / 'diff'
            diff.write_text(diff_text)
            result = subprocess.run(['python3', str(script), 'gate', str(diff), str(manifest)],
                                    text=True, capture_output=True)
        return json.loads(made.stdout), result

    def test_codex_alone_is_one_openai_correctness_role(self):
        roles, _ = self.gate('+ docs\n')
        self.assertEqual([(r['tag'], r['family']) for r in roles], [('codex', 'openai')])

    def test_a_high_risk_diff_reports_the_single_family_gap(self):
        _, result = self.gate('diff --git a/.github/workflows/x.yml b/.github/workflows/x.yml\n+ permissions: write-all\n')
        self.assertEqual(result.returncode, 1)
        self.assertIn('at least two configured model families', result.stderr)

    def test_ordinary_documentation_passes_with_one_family(self):
        _, result = self.gate('diff --git a/docs/notes.md b/docs/notes.md\n+ A plain sentence about layout.\n')
        self.assertEqual(result.returncode, 0)

if __name__ == '__main__':
    unittest.main()
