import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from zipfile import ZipFile


SCRIPT = Path(__file__).with_name("package.py")
EXAMPLE = SCRIPT.parents[2] / "Examples/UIPlugins/ServerStatus"


class PackageTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.example = self.root / "package"
        shutil.copytree(EXAMPLE, self.example)

    def package(self, name="first"):
        target = self.root / f"{name}.sloppy-plugin.zip"
        result = subprocess.run([sys.executable, SCRIPT, self.example, target], capture_output=True, text=True)
        return result, target

    def test_build_reproducibly_without_packaging_private_top_level_files(self):
        (self.example / ".env").write_text("SAMPLE=example")
        first, a = self.package()
        second, b = self.package("second")
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertEqual(a.read_bytes(), b.read_bytes())
        with ZipFile(a) as archive:
            self.assertEqual(set(archive.namelist()), {"manifest.json", "README.md", "web/index.html", "web/assets/app.css", "web/assets/app.js"})
            self.assertIsNone(archive.testzip())

    def test_rejects_symbolic_link(self):
        (self.example / "web" / "asset.js").symlink_to(self.example / "manifest.json")
        result, target = self.package()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("symbolic link", result.stderr)
        self.assertFalse(target.exists())

    def test_rejects_unsupported_capability(self):
        path = self.example / "manifest.json"
        manifest = json.loads(path.read_text())
        manifest["permissions"].append({"capability": "computer.input", "required": True, "reason": "test"})
        path.write_text(json.dumps(manifest))
        result, target = self.package()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unsupported or repeated capability", result.stderr)
        self.assertFalse(target.exists())


if __name__ == "__main__":
    unittest.main()
