import os
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))
from workspace import agent

class Agents(unittest.TestCase):
    def test_cli_adapters_with_fake_executables(self):
        with tempfile.TemporaryDirectory() as root:
            cli = Path(root) / "provider"
            cli.write_text("""#!/usr/bin/env python3
import sys
from pathlib import Path
args = sys.argv[1:]
assert args[args.index('--model')+1] == 'local-test-model'
if args[0] == 'chat':
    assert '--no-interactive' in args and '발표' in args[-1]
elif args[0] == 'exec':
    assert '발표' in sys.stdin.read()
    Path(args[args.index('--output-last-message')+1]).write_text('changed')
    sys.exit(0)
else:
    assert '--print' in args and '발표' in sys.stdin.read()
print('changed')
""")
            cli.chmod(0o700)
            for name in ("Claude","Codex","Kiro"):
                with self.subTest(provider=name):
                    result = agent(dict(provider=name,executable=str(cli),instruction="발표 원고를 줄여줘",
                                        target="notes",body="발표 내용",model="local-test-model"))
                    self.assertEqual(result,"changed")
