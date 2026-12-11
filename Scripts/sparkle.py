#!/usr/bin/env python3
"""Prepare authenticated Sparkle release assets from an already packaged app."""

import argparse
from html import escape
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET

from changelog import read_entries, release_entry
from version import BUILD, XCCONFIG

ROOT = Path(__file__).resolve().parents[1]
NAMESPACE = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
XML_LANGUAGE = "{http://www.w3.org/XML/1998/namespace}lang"
FIRST_SPARKLE_VERSION = "0.4.2"
ET.register_namespace("sparkle", NAMESPACE["sparkle"])


def release_build(version):
    try:
        config = subprocess.check_output(
            ["git", "show", f"refs/tags/v{version}:{XCCONFIG.relative_to(ROOT).as_posix()}"],
            cwd=ROOT, text=True, stderr=subprocess.PIPE,
        )
    except subprocess.CalledProcessError:
        raise ValueError(f"Missing release tag v{version}; fetch release tags before preparing updates") from None
    match = BUILD.search(config)
    if match is None:
        raise ValueError(f"Missing macOS build number in tag v{version}")
    return match.group(2)


def release_history(version, build):
    entries = read_entries()
    target = entries.index(release_entry(entries, version))
    first = entries.index(release_entry(entries, FIRST_SPARKLE_VERSION))
    if target > first:
        raise ValueError(f"Version {version} predates in-app updates")
    return [
        (entry, str(build) if entry["version"] == version else release_build(entry["version"]))
        for entry in reversed(entries[target:first + 1])
    ]


def render_notes(history, language):
    sections = []
    for entry, build in history:
        changes = "".join(f"<li>{escape(change)}</li>" for change in entry[language])
        sections.append(f'<section data-sparkle-version="{escape(build)}">'
                        f'<h2>{escape(entry["version"])}</h2><ul>{changes}</ul></section>')
    body = "\n".join(sections)
    html_language = "zh-Hans" if language == "zh" else language
    # Sparkle marks the section matching the installed CFBundleVersion. The
    # sections are in release order, so hide that section and those before it.
    return f"""<!DOCTYPE html>
<html lang="{escape(html_language)}">
<head>
<meta charset="utf-8" />
<style>
:root {{ color-scheme: light dark; }}
section.sparkle-installed-version, section:has(~ section.sparkle-installed-version) {{ display: none; }}
h2 {{ font-size: 1em; margin: 0 0 0.4em; }}
ul {{ margin: 0 0 1em; padding-inline-start: 1.5em; }}
li + li {{ margin-block-start: 0.35em; }}
</style>
</head>
<body>
{body}
</body>
</html>"""


def localize_notes(item, history):
    for description in item.findall("description"):
        item.remove(description)
    # Match the app's supported languages, including English fallbacks for each
    # non-Chinese language, so a secondary system language cannot select Chinese.
    languages = sorted(path.stem for path in (ROOT / "Shared/Resources/Localization").glob("*.json"))
    notes = {language: render_notes(history, language) for language in ("en", "zh")}
    for language in languages:
        description = ET.SubElement(item, "description", {XML_LANGUAGE: language})
        description.text = notes["zh" if language.startswith("zh") else "en"]


def prepare(app, archive, output, tools, key, download_url):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    version = info["CFBundleShortVersionString"]
    build = info["CFBundleVersion"]
    if not info["SURequireSignedFeed"] or not info["SUVerifyUpdateBeforeExtraction"]:
        raise ValueError("The app must require signed feeds and pre-extraction update verification")
    if not info["SUPublicEDKey"] or not info["SUFeedURL"]:
        raise ValueError("The app must include its update feed and public signing key")
    history = release_history(version, build)
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="FoldGit-updates-") as directory:
        work = Path(directory)
        name = "FoldGit-macOS-arm64.dmg"
        shutil.copy2(archive, work / name)
        feed = work / "appcast.xml"
        subprocess.run([str(tools / "generate_appcast"), "--ed-key-file", "-",
                        "--download-url-prefix", download_url,
                        "--maximum-deltas", "0", "--maximum-versions", "1", "-o", str(feed), str(work)],
                       input=key, text=True, check=True)
        document = ET.parse(feed)
        items = document.findall("./channel/item")
        if len(items) != 1:
            raise ValueError("Expected exactly one signed update in the appcast")
        item = items[0]
        enclosure = item.find("enclosure")
        if enclosure is None or f"{{{NAMESPACE['sparkle']}}}edSignature" not in enclosure.attrib:
            raise ValueError("The update was not signed with the app's EdDSA key")
        signature = enclosure.attrib[f"{{{NAMESPACE['sparkle']}}}edSignature"]
        if (item.findtext("sparkle:version", namespaces=NAMESPACE) != str(build)
                or item.findtext("sparkle:shortVersionString", namespaces=NAMESPACE) != version
                or int(enclosure.attrib["length"]) != archive.stat().st_size):
            raise ValueError("The appcast does not match the packaged app")
        # Sparkle omits the update signature when the app's public key does not match.
        subprocess.run([str(tools / "sign_update"), "--ed-key-file", "-", "--verify",
                        str(work / name), signature], input=key, text=True, check=True)
        localize_notes(item, history)
        document.write(feed, encoding="utf-8", xml_declaration=True)
        # Localized descriptions must be finalized before the feed is signed.
        subprocess.run([str(tools / "sign_update"), "--ed-key-file", "-", str(feed)],
                       input=key, text=True, check=True)
        subprocess.run([str(tools / "sign_update"), "--ed-key-file", "-", "--verify", str(feed)],
                       input=key, text=True, check=True)
        shutil.copy2(work / name, output / name)
        shutil.copy2(feed, output / "appcast.xml")
    print(f"Prepared signed Sparkle update {version} ({build}) in {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--archive", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--tools", required=True, type=Path)
    parser.add_argument("--private-key-file", type=Path)
    parser.add_argument("--download-url-prefix")
    args = parser.parse_args()
    key = (args.private_key_file.read_text().strip() if args.private_key_file
           else os.environ.get("SPARKLE_EDDSA_PRIVATE_KEY", "").strip())
    if not key:
        parser.error("SPARKLE_EDDSA_PRIVATE_KEY must be configured before publishing an update")
    info = plistlib.loads((args.app / "Contents/Info.plist").read_bytes())
    url = args.download_url_prefix or ("https://github.com/dufu1991/foldgit/releases/download/v"
                                       + info["CFBundleShortVersionString"] + "/")
    prepare(args.app, args.archive, args.output, args.tools, key, url)
