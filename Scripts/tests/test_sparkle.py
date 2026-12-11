"""Verify real Sparkle signatures and fail closed for changed or mismatched updates."""

import base64
import importlib.util
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Scripts"))
CONFIGURED = all(os.environ.get(name) for name in (
    "FOLDGIT_SPARKLE_TEST_APP", "FOLDGIT_SPARKLE_TEST_ARCHIVE", "SPARKLE_TOOLS_DIRECTORY",
    "SPARKLE_EDDSA_PRIVATE_KEY",
))


class SparkleLocalizationTests(unittest.TestCase):
    @staticmethod
    def load_release():
        spec = importlib.util.spec_from_file_location("sparkle_release", ROOT / "Scripts/sparkle.py")
        release = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(release)
        return release

    def test_notes_use_existing_chinese_and_english_for_all_app_languages(self):
        release = self.load_release()
        item = ET.fromstring('<item><description>old bilingual notes</description><enclosure length="42" /></item>')
        history = [
            ({"version": "0.5.2", "zh": ["支持复制仓库路径。"], "en": ["Copy repository paths."]}, "10"),
            ({"version": "0.6.0", "zh": ["支持仓库标签页。"], "en": ["Keep <names> & symbols."]}, "11"),
        ]
        release.localize_notes(item, history)
        item = ET.fromstring(ET.tostring(item, encoding="utf-8"))
        descriptions = item.findall("description")
        languages = {path.stem for path in (ROOT / "Shared/Resources/Localization").glob("*.json")}
        self.assertEqual({node.attrib[release.XML_LANGUAGE] for node in descriptions}, languages)
        self.assertEqual(len(descriptions), len(languages))
        self.assertEqual(descriptions[0].attrib[release.XML_LANGUAGE], "en")
        for node in descriptions:
            language = node.attrib[release.XML_LANGUAGE]
            sections = ET.fromstring(node.text).findall("./body/section")
            self.assertEqual(len(sections), len(history))
            for section, (entry, build) in zip(sections, history):
                self.assertEqual(section.get("data-sparkle-version"), build)
                self.assertEqual(section.findtext("h2"), entry["version"])
                expected = entry["zh" if language.startswith("zh") else "en"]
                self.assertEqual([change.text for change in section.findall("./ul/li")], expected)
            self.assertNotIn(f"{{{release.NAMESPACE['sparkle']}}}format", node.attrib)
        self.assertEqual(item.find("enclosure").attrib, {"length": "42"})

    def test_release_history_orders_from_first_sparkle_release_and_rejects_earlier_versions(self):
        release = self.load_release()
        history = release.release_history("0.6.0", 99)
        self.assertEqual([(entry["version"], build) for entry, build in history], [
            ("0.4.2", "7"),
            ("0.5.0", "8"),
            ("0.5.1", "9"),
            ("0.5.2", "10"),
            ("0.6.0", "99"),
        ])
        with self.assertRaises(ValueError):
            release.release_history("0.4.1", 6)

    def test_release_build_reports_missing_tag(self):
        release = self.load_release()
        with self.assertRaisesRegex(ValueError, "v0.0.0-missing"):
            release.release_build("0.0.0-missing")

    def test_render_notes_supports_dark_mode_and_escapes_html(self):
        release = self.load_release()
        html = release.render_notes([
            ({"version": "1.0<beta>", "zh": ["支持 <标签> & 符号"], "en": ["Support <tags> & symbols"]}, "42"),
        ], "zh")
        self.assertIn(":root { color-scheme: light dark; }", html)
        self.assertIn('<html lang="zh-Hans">', html)
        self.assertIn("<h2>1.0&lt;beta&gt;</h2>", html)
        self.assertIn("<li>支持 &lt;标签&gt; &amp; 符号</li>", html)


@unittest.skipUnless(CONFIGURED, "Requires a packaged app and Sparkle signing tools")
class SparkleReleaseTests(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location("sparkle_release", ROOT / "Scripts/sparkle.py")
        self.release = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.release)
        self.app = Path(os.environ["FOLDGIT_SPARKLE_TEST_APP"]).resolve()
        self.archive = Path(os.environ["FOLDGIT_SPARKLE_TEST_ARCHIVE"]).resolve()
        self.tools = Path(os.environ["SPARKLE_TOOLS_DIRECTORY"]).resolve()
        self.key = os.environ["SPARKLE_EDDSA_PRIVATE_KEY"]

    def prepare(self, output, key=None):
        self.release.prepare(self.app, self.archive, output, self.tools,
                             self.key if key is None else key, "https://example.com/updates/")

    def verify(self, path, signature=None):
        arguments = [str(self.tools / "sign_update"), "--ed-key-file", "-", "--verify", str(path)]
        if signature is not None:
            arguments.append(signature)
        return subprocess.run(arguments, input=self.key, text=True, capture_output=True).returncode

    def test_release_matches_bundle_and_keeps_localized_notes(self):
        with TemporaryDirectory() as directory:
            output = Path(directory)
            self.prepare(output)
            feed = output / "appcast.xml"
            info = plistlib.loads((self.app / "Contents/Info.plist").read_bytes())
            items = ET.parse(feed).findall("./channel/item")
            self.assertEqual(len(items), 1)
            item = items[0]
            self.assertEqual(item.findtext("sparkle:version", namespaces=self.release.NAMESPACE),
                             info["CFBundleVersion"])
            self.assertEqual(item.findtext("sparkle:shortVersionString", namespaces=self.release.NAMESPACE),
                             info["CFBundleShortVersionString"])
            self.assertIsNone(item.find("sparkle:deltas", namespaces=self.release.NAMESPACE))
            history = self.release.release_history(info["CFBundleShortVersionString"], info["CFBundleVersion"])
            descriptions = item.findall("description")
            self.assertEqual(len(descriptions), len(list((ROOT / "Shared/Resources/Localization").glob("*.json"))))
            for node in descriptions:
                language = node.attrib[self.release.XML_LANGUAGE]
                expected = self.release.render_notes(history, "zh" if language.startswith("zh") else "en")
                self.assertEqual(node.text, expected)
            self.assertEqual((output / "FoldGit-macOS-arm64.dmg").read_bytes(), self.archive.read_bytes())
            self.assertEqual(self.verify(feed), 0)

    def test_changed_archives_and_feeds_are_rejected(self):
        with TemporaryDirectory() as directory:
            output = Path(directory)
            self.prepare(output)
            feed = output / "appcast.xml"
            signature = ET.parse(feed).find("./channel/item/enclosure").attrib[
                f"{{{self.release.NAMESPACE['sparkle']}}}edSignature"]
            archive = output / "FoldGit-macOS-arm64.dmg"
            archive.write_bytes(archive.read_bytes() + b"tampered")
            self.assertNotEqual(self.verify(archive, signature), 0)
            original = feed.read_text()
            for node in ET.parse(feed).findall("./channel/item/description"):
                language = node.attrib[self.release.XML_LANGUAGE]
                with self.subTest(language=language):
                    pattern = rf'(<description\b[^>]*xml:lang="{re.escape(language)}"[^>]*>)(.*?)(</description>)'
                    changed, count = re.subn(pattern, lambda match: match[1] + match[2] + " tampered" + match[3],
                                             original, count=1, flags=re.DOTALL)
                    self.assertEqual(count, 1)
                    feed.write_text(changed)
                    self.assertNotEqual(self.verify(feed), 0)

    def test_sparkle_selects_notes_for_app_languages_and_secondary_preferences(self):
        with TemporaryDirectory() as directory:
            output = Path(directory)
            self.prepare(output)
            languages = sorted(path.stem for path in (ROOT / "Shared/Resources/Localization").glob("*.json"))
            # Foundation's language matching also considers the host bundle's
            # localizations. Give this headless parser probe the app's languages.
            contents = output / "LanguageProbe.app/Contents"
            probe = contents / "MacOS/language-probe"
            probe.parent.mkdir(parents=True)
            (contents / "Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": "com.dufu.foldgit.language-probe",
                "CFBundleExecutable": "language-probe", "CFBundlePackageType": "APPL",
                "CFBundleDevelopmentRegion": "en", "CFBundleLocalizations": languages,
            }))
            subprocess.run(["xcrun", "clang", str(ROOT / "Scripts/tests/fixtures/SparkleLanguageProbe.m"),
                            "-fobjc-arc", "-F", str(self.tools.parent), "-framework", "Sparkle",
                            "-framework", "Foundation", f"-Wl,-rpath,{self.tools.parent}", "-o", str(probe)],
                           check=True, capture_output=True)
            info = plistlib.loads((self.app / "Contents/Info.plist").read_bytes())
            history = self.release.release_history(info["CFBundleShortVersionString"], info["CFBundleVersion"])
            preferences = [([path.stem], "zh" if path.stem.startswith("zh") else "en")
                           for path in sorted((ROOT / "Shared/Resources/Localization").glob("*.json"))]
            preferences += [(["fr", "zh-Hans"], "en"), (["ja", "zh-Hant"], "en"),
                            (["zh-CN"], "zh"), (["zh-TW"], "zh"), (["zh-HK"], "zh"), (["pt-BR"], "en")]
            for languages, expected_language in preferences:
                with self.subTest(preferences=languages):
                    result = subprocess.run([str(probe), str(output / "appcast.xml"), "-AppleLanguages",
                                             "(" + ", ".join(languages) + ")"], check=True,
                                            capture_output=True, text=True)
                    expected = self.release.render_notes(history, expected_language)
                    self.assertEqual(result.stdout.strip(), expected)

    def test_wrong_private_key_cannot_publish_an_update(self):
        with TemporaryDirectory() as directory:
            output = Path(directory)
            wrong_key = base64.b64encode(bytes(32)).decode()
            with self.assertRaises((ValueError, KeyError, subprocess.CalledProcessError)):
                self.prepare(output, key=wrong_key)
            self.assertEqual(list(output.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
