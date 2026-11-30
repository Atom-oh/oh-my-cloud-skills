import sys
import tempfile
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))
from render import resource_files

class ModuleAssets(unittest.TestCase):
    def test_dynamically_loaded_scene_resources(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / "scene.js").write_text("""/* import('./example-only.js') */
import { paint } from './ink.js';
new URL('./layout.css', import.meta.url);
""")
            for name in ("ink.js","layout.css","icon.svg"):
                (folder / name).write_text("")
            html = """<script>import('./scene.js'); const item = {icon:'./icon.svg'};</script>"""
            self.assertEqual(set(resource_files(folder, folder, html)),
                             {"index.html","scene.js","ink.js","layout.css","icon.svg"})

    def test_embedded_notes_cannot_be_published(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaisesRegex(ValueError,":::notes"):
                resource_files(Path(tmp),Path(tmp),'<template class="notes">private</template>')
