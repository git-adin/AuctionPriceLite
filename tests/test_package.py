"""Verify the install ZIP, stable alias, and checksums in an isolated directory."""
import hashlib
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from zipfile import ZipFile


ROOT = Path(__file__).resolve().parents[1]
ADDON = "AuctionPriceLite"
INSTALL_FILES = {
    "AuctionPriceLite.toc",
    "Core.lua",
    "LICENSE",
    "README.md",
}


class PackageTests(unittest.TestCase):
    def run_packager(self, output, tag):
        return subprocess.run(
            [sys.executable, str(ROOT / "tools/package.py"), "--output-dir", str(output), "--tag", tag],
            capture_output=True,
            text=True,
        )

    def test_zip_inventory_and_checksum_assets(self):
        toc = (ROOT / ADDON / f"{ADDON}.toc").read_text(encoding="utf-8")
        version = re.search(r"^## Version: (\S+)", toc, flags=re.MULTILINE)[1]
        with TemporaryDirectory() as temp:
            output = Path(temp)
            build = self.run_packager(output, f"v{version}")
            self.assertEqual(build.returncode, 0, build.stderr)
            stable = output / f"{ADDON}.zip"
            versioned = output / f"{ADDON}-{version}.zip"
            self.assertEqual(stable.read_bytes(), versioned.read_bytes())
            with ZipFile(stable) as archive:
                self.assertIsNone(archive.testzip())
                self.assertCountEqual(archive.namelist(), [f"{ADDON}/{name}" for name in INSTALL_FILES])
                self.assertEqual(archive.read(f"{ADDON}/{ADDON}.toc").decode().splitlines(), toc.splitlines())
            digest = hashlib.sha256(stable.read_bytes()).hexdigest()
            self.assertEqual((output / "SHA256SUMS.txt").read_text().splitlines(), [
                f"{digest}  {versioned.name}",
                f"{digest}  {stable.name}",
            ])

    def test_mismatched_tag_leaves_no_build_output(self):
        with TemporaryDirectory() as temp:
            output = Path(temp) / "dist"
            build = self.run_packager(output, "v999.0.0")
            self.assertNotEqual(build.returncode, 0)
            self.assertIn("must match TOC version", build.stderr)
            self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main()
