<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Shared/Resources/Branding/Images/FoldGit-dark.webp">
    <img src="Shared/Resources/Branding/Images/FoldGit.webp" width="128" height="128" alt="FoldGit">
  </picture>
</p>

<h1 align="center">FoldGit</h1>

<p align="center">
  <strong>AI writes. You review.</strong><br>
  Review Git diffs, trace a line of code, and read the project docs in one window.<br>
  Open source · Native Git client · Code and docs reader
</p>

<p align="center">
  <a href="https://foldgit.com">Website</a> · <a href="https://foldgit.com/manual">User guide</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

**Git View · Review a commit side by side**

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="website/assets/screenshots/commit-en-dark@2x.webp">
  <img src="website/assets/screenshots/commit-en-light@2x.webp" alt="Git View with working tree and commit tabs, a commit graph and a side-by-side diff of Badge.swift">
</picture>

**Source View · Markdown preview**

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="website/assets/screenshots/directory-en-dark@2x.webp">
  <img src="website/assets/screenshots/directory-en-light@2x.webp" alt="Source View with two Swift files and a Markdown release guide open in tabs, showing a Mermaid flowchart">
</picture>

## Why FoldGit

An AI agent can change dozens of files in one pass. During review, I want to see what changed, follow a line back to the commit that introduced it, and check the README for the intended behavior. FoldGit keeps those steps in one window.

Take the badge in the Git View screenshot. Does adding an icon change what VoiceOver reads aloud? Compare both sides of `Badge.swift` in Git View, open the full implementation in Source View, then return to the commit to finish reviewing it.

## Features

### Review and read on macOS

- **Review diffs.** Switch between Directory Tree (default) and a flat List, jump across files and hunks with keyboard shortcuts, filter by filename or content, and ignore whitespace. Unified and side-by-side diffs adapt to the window width and highlight syntax across languages.
- **Switch views.** Git View is the default and can be changed in Settings. Each view remembers its selected tab. Press `⌘T` to add a tab in Git View or bring up Quick Open File in Source View.
- **Trace a line.** Right-click and choose *Show Changes to This Line* to compare revisions. Use *Blame* to see authors and commits line by line, or jump from *File History* to the full commit. Copy a file path with its line number to share the location.
- **Find files and commands.** Press `⌘P` and enter `Badge.swift:12` to jump to line 12. Use `⌥⇧⌘F` to search tracked files and `⌘K` for the command palette.
- **Read Markdown.** Jump between headings with the outline and double-click Mermaid diagrams to zoom. Previews support HTTPS images, badges and animations. Choose *Preview This Version* to read a past document with the images from that commit. Inspect binary, non-UTF-8, or oversized files with Hex View, alternate encodings, prefix previews, and Quick Look.
- **Commit when ready.** Commit operations are disabled by default on new installations. Enable them to stage or unstage files, hunks or selected lines and resolve conflicts block by block. Recover a commit by creating a branch from its reflog entry.

### Manage repositories and worktrees

- **Group repositories.** Import a folder as a group or combine repositories from different locations without moving them on disk. Fold away inactive repositories. On macOS, reorder items manually and undo moves.
- **Worktrees.** See branches and status in the sidebar. Create, move, lock and clean up worktrees, or use *Finish Worktree* to merge into a target branch.
- **Everyday Git.** Manage and compare branches and tags, push, pull, stash or fetch automatically. Open a repository in an editor or terminal. Choose from eight interface languages and light or dark appearance.
- **Image diffs.** On macOS and Windows, preview SVGs, zoom in and change the background to inspect transparent areas.

## Install

Requires an Apple Silicon Mac running macOS 26 or later, and Git. If Git is missing, run `xcode-select --install`.

### Homebrew

With [Homebrew](https://brew.sh/) installed:

```sh
brew install --cask dufu1991/tap/foldgit
```

To update, run `brew update` followed by `brew upgrade --cask dufu1991/tap/foldgit`.

### Download the DMG

1. Download the latest `FoldGit-macOS-arm64.dmg` from [Releases](https://github.com/dufu1991/foldgit/releases/latest).
2. Open the DMG and drag FoldGit into Applications.

### Open FoldGit for the first time

After installing, double-click FoldGit in Applications. If macOS says it can’t verify the app, follow these steps.

1. Click **Done** in the warning.
2. Open **System Settings → Privacy & Security**, scroll to **Security**, and click **Open Anyway** next to the FoldGit message.
3. Confirm that you want to open FoldGit and authenticate if prompted.

For future updates, use **Check for Updates** in FoldGit. macOS may ask you to approve FoldGit again after replacing it from a DMG or through Homebrew.

<details>
<summary>If Open Anyway is unavailable</summary>

If **Open Anyway** is unavailable or macOS reports that FoldGit is damaged, download it again from the official FoldGit release and retry. If you’ve verified the app’s source and integrity and it still won’t open, use this Terminal command to remove the download quarantine from this copy, then reopen FoldGit.

```sh
xattr -dr com.apple.quarantine /Applications/FoldGit.app
```

</details>

### User guide

See the [user guide](https://foldgit.com/manual) on foldgit.com.

## Windows

The Windows client is built with C#, WinUI 3, and .NET 10 for Windows 11 24H2 or later on x64 and ARM64. It includes repository groups, worktrees, commit squashing, and SVG diff previews. New installations start with commit operations off. See the [Windows guide](Platforms/Windows/README.md).

Download the Windows x64 or ARM64 EXE from [Releases](https://github.com/dufu1991/foldgit/releases/latest), then open it to install. Required runtimes are included.

## Support FoldGit

FoldGit is independently developed and maintained by dufu. If it makes reviewing code and managing repositories easier for you, a donation helps support ongoing development and maintenance. Thank you for your support!

- [Buy Me a Coffee](https://www.buymeacoffee.com/dufu1991)
- [PayPal](https://paypal.me/dufu1991)

You can also scan a QR code with WeChat or Alipay. Click an image to view it at full size.

<table>
  <tr><th>WeChat Pay</th><th>Alipay</th></tr>
  <tr>
    <td><a href="website/assets/sponsor/wechat.png"><img src="website/assets/sponsor/wechat.png" width="200" alt="WeChat Pay donation QR code"></a></td>
    <td><a href="website/assets/sponsor/alipay.png"><img src="website/assets/sponsor/alipay.png" width="200" alt="Alipay donation QR code"></a></td>
  </tr>
</table>

## Development

### Repository layout

```text
Package.swift                 Shared Swift package entry
Package.resolved              Shared dependency lock
Shared/
  Sources/FoldGitCore/        Platform-independent Git and domain core
  Resources/Branding/         Shared icon sources, vector layers and images
  Resources/FileIcons/        Shared file type icons and matching rules
  Resources/Localization/     Source strings for eight languages
  Resources/Licenses/         Project and third-party licenses
  Fixtures/                   Cross-language behavior samples
  Testing/                    Reusable temporary-repository test helpers
  Tests/FoldGitCoreTests/     Shared core tests
Platforms/
  macOS/                      Native macOS app and all of its private files
    Sources/                  SwiftUI, AppKit, state and system services
    Resources/                Localizations and Apple asset catalogs
    Configuration/            App identity, signing and export settings
    Tests/                    macOS UI and integration tests
    FoldGit.xcodeproj/        Xcode project
    project.yml               XcodeGen spec
  Windows/                    WinUI 3 app, C# core, system adapters and installer packaging
Scripts/                      Resource generation, validation and packaging tools
website/                      Landing page and user guide (static)
.github/                      Build workflows for the core and each platform
```

The shared module does not depend on AppKit, SwiftUI or macOS preferences. The macOS app consumes it as a local Swift package instead of compiling shared sources into the app target.

### Shared core

Use Swift 6.2 or later with Git on `PATH`. From the repository root:

```sh
swift test
python3 Scripts/check-platform-boundaries.py
python3 Scripts/validate-windows.py   # Windows inputs that can be checked without the XAML compiler
```

CI validates the shared core, the Windows core and the macOS app separately.

### macOS app

Apple Silicon only, macOS 26 minimum. Verified with Xcode 27.2 and Swift 6.4.2. Open `Platforms/macOS/FoldGit.xcodeproj`.

Local Debug builds and tests use a fixed Apple Development certificate, so macOS keeps recognizing existing file access permissions across rebuilds. Copy `Platforms/macOS/Configuration/LocalSigning.xcconfig.example` to `LocalSigning.xcconfig` in the same folder and fill in your team ID (the `OU` field of the certificate subject). The file is git-ignored. You can set `CODE_SIGN_IDENTITY` to the certificate's SHA-1 fingerprint to pin a specific certificate. Keep the same bundle ID and app path while developing, and do not pass `CODE_SIGNING_ALLOWED=NO`; switching signing for the first time may ask for permission once. CI builds that never launch the app may still disable signing.

```sh
xcodebuild test -project Platforms/macOS/FoldGit.xcodeproj -scheme FoldGit \
  -configuration Debug -destination 'platform=macOS'

python3 Scripts/validate-localizations.py
```

Edit translations in `Shared/Resources/Localization`. Xcode uses Python 3 to generate native translations directly in the app bundle during each build.

Regenerate the Xcode project with XcodeGen 2.45 or later:

```sh
xcodegen generate --spec Platforms/macOS/project.yml
```

### Icons and local packaging

Shared brand assets live in `Shared/Resources/Branding`. macOS uses the layered icon directly. Windows, the website build and the READMEs share the lossless WebP exports.

Build a local Apple Silicon (`arm64`) Release package:

```sh
Scripts/package-macos.sh
```

Output goes to `dist/macos`: `FoldGit.app`, a DMG and ZIP named `macOS-arm64`, and SHA-256 checksums. The local script uses ad hoc signing and does not notarize.

### Releases

Set the version with `python3 Scripts/version.py set <version>` and push to `main`; the [release workflow](.github/workflows/release.yml) publishes the macOS DMG and Windows EXE installers. The Homebrew tap automatically checks for new releases every 6 hours and updates the cask using its own `GITHUB_TOKEN`, without a personal access token. GitHub scheduling may delay a run.

macOS uses Sparkle for in-app updates. CI requires a fixed `SPARKLE_EDDSA_PRIVATE_KEY` and generates a signed `appcast.xml` as a release asset. Both update archives and feeds are authenticated with EdDSA, without Developer ID. Release notes come only from `Shared/Resources/Updates/changelog.json`, shared with the website build; Chinese app languages show Chinese notes and other languages currently show English. See [macOS update maintenance](Platforms/macOS/UPDATES.md) for signing, publishing and upgrade verification.

### Website

`website/` contains the landing page and user guide published at [foldgit.com](https://foldgit.com). Run `python3 Scripts/build-website.py` to assemble `dist/website` from the shared assets. See [website/README.md](website/README.md) for dependencies, Cloudflare Pages settings, local preview and screenshot capture.

## License

FoldGit is an open source project independently maintained by dufu, released under the [MIT License](LICENSE). Copyright of the project's own code belongs to dufu.

Third-party code and resources retain their own copyright and license notices. These include Sparkle, ShikiSwift (MIT), Swift Subprocess (Apache-2.0), Swift System (Apache-2.0 with Swift Runtime Library Exception), and Material Icon Theme (MIT). The macOS release ships all ShikiSwift grammars, the GitHub Light and GitHub Dark themes, and the license notices for the bundled resources. Windows additionally includes .NET Community Toolkit MVVM, Windows App SDK and Win2D. The component overview, source revisions, local modification notices and license terms are in [Shared/Resources/Licenses/LICENSE.txt](Shared/Resources/Licenses/LICENSE.txt), which ships with both apps and can be viewed under Open Source Licenses in Settings.
