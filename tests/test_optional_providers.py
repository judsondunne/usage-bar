"""Exercise all icon-installation combinations without requiring either app."""
import importlib.util
import runpy
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]

class OptionalProvidersTests(unittest.TestCase):
    def test_icon_generation_for_every_installation_combination(self):
        for claude, codex in [(False, False), (True, False), (False, True), (True, True)]:
            with self.subTest(claude=claude, codex=codex), tempfile.TemporaryDirectory() as folder:
                src = str(Path(folder) / 'source.png')
                image = Image.new('RGBA', (256, 256), (220, 170, 130, 255))
                def exists(path):
                    return claude if str(path) == src else codex
                with patch.object(Path, 'is_file', exists), patch.object(Image, 'open', return_value=image), patch.object(sys, 'argv', ['icons.py', src, folder]):
                    runpy.run_path(str(ROOT / 'icons.py'), run_name='__main__')
                for filename in ['claude.png', 'codex.png', 'app.png']:
                    self.assertTrue((Path(folder) / filename).is_file())

    def test_no_session_installations_is_an_empty_success(self):
        spec = importlib.util.spec_from_file_location('sessions', ROOT / 'sessions.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as folder:
            module.HOME = Path(folder)
            self.assertEqual(module.snapshot(), {'sessions': [], 'errors': {}})

if __name__ == '__main__':
    unittest.main()
