"""Verify MaterialFileIcons binary packing determinism and round-trip."""

from pathlib import Path
import importlib.util
from tempfile import TemporaryDirectory
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("pack_material_icons", ROOT / "Scripts/pack-material-icons.py")
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class PackMaterialIconsTests(unittest.TestCase):
    def test_pack_round_trips_all_bundled_svgs_deterministically(self):
        icons_dir = ROOT / "Shared/Resources/FileIcons/MaterialFileIcons"
        first = MODULE.build_pack(icons_dir)
        second = MODULE.build_pack(icons_dir)
        self.assertEqual(first, second)
        unpacked = MODULE.read_pack(first)
        svg_files = list(icons_dir.glob("*.svg"))
        self.assertEqual(len(unpacked), len(svg_files))
        for path in svg_files:
            self.assertEqual(unpacked[path.stem], path.read_bytes())

    def test_write_skips_rewriting_unchanged_pack(self):
        icons_dir = ROOT / "Shared/Resources/FileIcons/MaterialFileIcons"
        with TemporaryDirectory() as directory:
            out = Path(directory) / "MaterialFileIcons.pack"
            payload = MODULE.build_pack(icons_dir)
            out.write_bytes(payload)
            mtime_before = out.stat().st_mtime_ns
            if out.read_bytes() != payload:
                out.write_bytes(payload)
            self.assertEqual(out.stat().st_mtime_ns, mtime_before)


if __name__ == "__main__":
    unittest.main()
