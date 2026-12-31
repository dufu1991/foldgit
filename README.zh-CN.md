<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Shared/Resources/Branding/Images/FoldGit-dark.webp">
    <img src="Shared/Resources/Branding/Images/FoldGit.webp" width="128" height="128" alt="FoldGit">
  </picture>
</p>

<h1 align="center">FoldGit</h1>

<p align="center">
  <strong>AI 写代码，你来把关。</strong><br>
  在一个窗口里审查 Git 差异，追溯每行代码，随时翻阅项目文档。<br>
  开源 · 原生 Git 客户端 · 代码与文档阅读器
</p>

<p align="center">
  <a href="https://foldgit.com">官网</a> · <a href="https://foldgit.com/manual">使用手册</a> · <a href="README.md">English</a>
</p>

**Git 视角 · 并排审查提交**

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="website/assets/screenshots/commit-zh-dark@2x.webp">
  <img src="website/assets/screenshots/commit-zh-light@2x.webp" alt="Git 视角同时打开工作区和历史提交，右侧并排展示 Badge.swift 的修改">
</picture>

**源码视角 · Markdown 预览**

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="website/assets/screenshots/directory-zh-dark@2x.webp">
  <img src="website/assets/screenshots/directory-zh-light@2x.webp" alt="源码视角打开两个 Swift 文件和一份 Markdown 发布指南，预览中显示 Mermaid 流程图">
</picture>

## 为什么做 FoldGit

AI 一次能改很多文件。审查时，我想先看它动了哪些地方，再顺着一行代码查到当初的提交，或者翻开 README 核对约定。FoldGit 把这几步放在同一个窗口里。

以上面的 Git 视角截图为例，给徽章加一个图标，会不会改变 VoiceOver 朗读的内容？在「Git 视角」对照 `Badge.swift` 修改前后的代码，切到「源码视角」查看完整实现，再回到刚才的提交继续审查。

## 功能

### 在 macOS 上审查和阅读

- **审查差异。** 在目录树（默认）与平铺列表间切换，用快捷键在文件与更改块间跳转，按文件名或内容筛选提交，并忽略空白改动。单栏和并排布局随窗口宽度切换，支持多语言语法高亮。
- **切换视角。** 默认进入「Git 视角」，可在设置中更改。两个视角各自保留选中的标签页。按 `⌘T` 在 Git 视角新建标签页，在源码视角快速打开文件。
- **追溯一行代码。** 右键选择「查看此行修改」，对照前后版本。切到「追溯」逐行查看作者和提交，或从「文件历史」跳转到完整提交。可复制文件路径和行号。
- **查找文件与命令。** 按 `⌘P` 输入 `Badge.swift:12` 直达第 12 行，按 `⌥⇧⌘F` 搜索仓库中的已跟踪文件，按 `⌘K` 打开命令面板。
- **阅读 Markdown。** 用文档大纲跳转章节，双击放大 Mermaid 图表。预览支持 HTTPS 图片、徽章和动图。选择「预览此版本」可查看历史文档和同一提交中的配图。二进制、非 UTF-8 或超大文件支持十六进制视图、多编码打开、前段预览和快速查看。
- **按需提交。** 全新安装默认关闭提交操作。开启后可按文件、代码块或选中的行暂存和取消暂存，逐块解决合并冲突。可从 Reflog 条目创建分支找回提交。

### 管理仓库和工作树

- **仓库分组。** 导入目录自动成组，或把不同位置的仓库放在同一组，磁盘路径保持不变。不常用的仓库可以折叠。macOS 支持手动调整顺序并撤销。
- **工作树。** 在侧边栏查看分支和状态，创建、移动、锁定和清理工作树，用「完成工作树」合并到目标分支。
- **日常操作。** 管理和比较分支与标签，推送、拉取、贮藏或自动获取更新。可用编辑器或终端打开仓库，支持亮暗外观和八种界面语言。
- **图像差异。** macOS 和 Windows 都支持预览和缩放 SVG，以及切换背景查看透明区域。

## 安装

需要 macOS 26 及以上的 Apple Silicon Mac，并已安装 Git。没有 Git 的话，运行 `xcode-select --install`。

### Homebrew

已安装 [Homebrew](https://brew.sh/) 的用户可以直接运行：

```sh
brew install --cask dufu1991/tap/foldgit
```

更新时，先运行 `brew update`，再运行 `brew upgrade --cask dufu1991/tap/foldgit`。

### 下载 DMG

1. 在 [Releases](https://github.com/dufu1991/foldgit/releases/latest) 下载最新的 `FoldGit-macOS-arm64.dmg`。
2. 打开 DMG，把 FoldGit 拖进「应用程序」。

### 首次打开 FoldGit

安装后，在「应用程序」里双击 FoldGit。如果 macOS 提示无法验证该应用，请按以下步骤操作。

1. 在弹窗中点「完成」。
2. 打开「系统设置 → 隐私与安全」，向下找到「安全性」，在 FoldGit 的提示旁点「**仍要打开**」。
3. 确认打开 FoldGit。如果系统要求验证身份，按提示完成验证。

后续可在 FoldGit 中通过「检查更新」安装新版本。通过 DMG 或 Homebrew 替换应用后，macOS 可能再次要求放行。

<details>
<summary>找不到「仍要打开」时</summary>

如果找不到「仍要打开」，或 macOS 提示 FoldGit「已损坏」，先从 FoldGit 官方发布页重新下载并重试。确认应用来源可信且未被篡改后，如果仍无法打开，可在终端执行以下命令，移除这份应用的下载隔离标记，再重新打开 FoldGit。

```sh
xattr -dr com.apple.quarantine /Applications/FoldGit.app
```

</details>

### 使用手册

见 foldgit.com 上的[使用手册](https://foldgit.com/manual)。

## Windows 版

Windows 客户端使用 C#、WinUI 3 和 .NET 10 构建，支持 Windows 11 24H2 及以上的 x64 和 ARM64 设备。支持仓库分组、工作树、提交压缩和 SVG 差异预览。全新安装默认关闭提交操作。详见 [Windows 说明](Platforms/Windows/README.md)。

在 [Releases](https://github.com/dufu1991/foldgit/releases/latest) 下载 Windows x64 或 ARM64 的 EXE，双击安装即可，无需另行下载运行时。

## 支持 FoldGit

FoldGit 由 dufu 独立开发和维护。如果它让你查看代码、管理仓库更轻松，欢迎通过赞助支持后续开发与维护。感谢每一份支持！

- [Buy Me a Coffee](https://www.buymeacoffee.com/dufu1991)
- [PayPal](https://paypal.me/dufu1991)

海外用户可使用上述链接，国内用户可通过微信或支付宝扫码赞助。点击二维码可查看原图。

<table>
  <tr><th>微信赞赏</th><th>支付宝收款</th></tr>
  <tr>
    <td><a href="website/assets/sponsor/wechat.png"><img src="website/assets/sponsor/wechat.png" width="200" alt="微信赞赏二维码"></a></td>
    <td><a href="website/assets/sponsor/alipay.png"><img src="website/assets/sponsor/alipay.png" width="200" alt="支付宝收款二维码"></a></td>
  </tr>
</table>

## 开发

### 目录结构

```text
Package.swift                 共享 Swift Package 入口
Package.resolved              共享依赖锁定
Shared/
  Sources/FoldGitCore/        平台无关的 Git 与业务核心
  Resources/Branding/         共享图标源文件、矢量图层与通用图片
  Resources/FileIcons/        共享文件类型图标与匹配规则
  Resources/Localization/     八种语言的文案源目录
  Resources/Licenses/         项目许可与第三方许可声明
  Fixtures/                   跨语言行为样例
  Testing/                    可复用的临时仓库测试工具
  Tests/FoldGitCoreTests/     独立共享核心测试
Platforms/
  macOS/                      原生 macOS 应用及其全部私有文件
    Sources/                  SwiftUI、AppKit、状态绑定和系统服务
    Resources/                本地化与 Apple 资源目录
    Configuration/            应用标识、签名和导出配置
    Tests/                    macOS 界面与系统集成测试
    FoldGit.xcodeproj/        Xcode 工程
    project.yml               macOS 工程生成配置
  Windows/                    WinUI 3 应用、C# 核心、系统适配与安装包打包
Scripts/                      资源生成、校验与打包工具
website/                      落地页与使用手册（静态页面）
.github/                      共享核心与平台构建工作流
```

共享模块不依赖 AppKit、SwiftUI 或 macOS 偏好存储。macOS 应用通过本地 Swift Package 依赖引用核心，不把共享源码重复编译到应用模块。

### 共享核心

使用 Swift 6.2 或更新版本，并确保 Git 位于 `PATH` 中。在项目根目录执行：

```sh
swift test
python3 Scripts/check-platform-boundaries.py
python3 Scripts/validate-windows.py   # 校验无需 XAML 编译器即可检查的 Windows 输入
```

CI 分别验证共享核心、Windows 共享核心和 macOS 应用。

### macOS 应用

仅支持 Apple Silicon Mac，最低系统版本为 macOS 26，使用 Xcode 27.2 和 Swift 6.4.2 验证。打开 `Platforms/macOS/FoldGit.xcodeproj` 开发。

本地 Debug 构建和测试使用固定的 Apple Development 证书，以便 macOS 在重新构建后继续识别已有的文件访问授权。首次配置时，将 `Platforms/macOS/Configuration/LocalSigning.xcconfig.example` 复制为同目录下的 `LocalSigning.xcconfig`，填写证书的团队标识（证书主题中的 `OU` 字段）。该文件已加入 Git 忽略列表，可以把 `CODE_SIGN_IDENTITY` 设置为证书的 SHA-1 指纹以固定具体证书。开发时保持相同的 Bundle ID 和应用路径，构建命令不要传入 `CODE_SIGNING_ALLOWED=NO`；首次切换签名可能需要重新授权一次。CI 中不启动交互式应用的构建仍可显式禁用签名。

```sh
xcodebuild test -project Platforms/macOS/FoldGit.xcodeproj -scheme FoldGit \
  -configuration Debug -destination 'platform=macOS'

python3 Scripts/validate-localizations.py
```

翻译统一在 `Shared/Resources/Localization` 中维护。Xcode 构建时调用 Python 3，在应用包内生成原生翻译资源。

使用 XcodeGen 2.45 或更新版本重新生成 macOS 工程：

```sh
xcodegen generate --spec Platforms/macOS/project.yml
```

### 图标与本地打包

共享品牌资源位于 `Shared/Resources/Branding`。macOS 直接引用分层图标，Windows、网站构建与 README 共用同目录的无损 WebP 原图。

生成仅含 Apple Silicon（`arm64`）架构的本地 Release 安装包：

```sh
Scripts/package-macos.sh
```

产物位于 `dist/macos`，包含 `FoldGit.app`、以 `macOS-arm64` 命名的 DMG 和 ZIP，以及 SHA-256 校验文件。本地脚本使用 ad hoc 签名，不执行 Apple 公证。

### 发布

用 `python3 Scripts/version.py set <版本号>` 设置版本并推送到 `main`，[发布工作流](.github/workflows/release.yml)会发布 macOS DMG 与 Windows EXE 安装包。Homebrew tap 每 6 小时自动检查新版本，使用自身的 `GITHUB_TOKEN` 更新 Cask，无须配置个人令牌；GitHub 调度繁忙时可能延迟。

macOS 使用 Sparkle 进行应用内更新。CI 必须配置固定的 `SPARKLE_EDDSA_PRIVATE_KEY`，并在构建时生成带签名的 `appcast.xml`，作为 Release 附件发布；更新包与更新源均经过 EdDSA 验证，不使用 Developer ID。日志仅维护在 `Shared/Resources/Updates/changelog.json`，与网站构建共用；中文界面显示中文说明，其余语言暂时显示英文。密钥、发版和实际升级验证说明见 [macOS 更新维护](Platforms/macOS/UPDATES.md)。

### 网站

`website/` 保存落地页与使用手册的源文件，发布在 [foldgit.com](https://foldgit.com)。运行 `python3 Scripts/build-website.py`，从共享资源生成 `dist/website`。构建依赖、Cloudflare Pages 配置、本地预览与截图方式见 [website/README.md](website/README.md)。

## 开源许可

FoldGit 是由 dufu 独立维护的开源项目，采用 [MIT 许可证](LICENSE)，自有代码版权归 dufu 所有。

第三方代码与资源保留各自的版权与许可声明，包括 Sparkle、ShikiSwift（MIT）、Swift Subprocess（Apache-2.0）、Swift System（Apache-2.0，含 Swift Runtime Library Exception）和 Material Icon Theme（MIT）。macOS 发布包随附 ShikiSwift 的全部语法文件、GitHub Light 和 GitHub Dark 两套主题，以及随包资源的许可声明。Windows 还包含 .NET Community Toolkit MVVM、Windows App SDK 和 Win2D。组件清单、来源版本、本地修改说明与许可条款位于 [Shared/Resources/Licenses/LICENSE.txt](Shared/Resources/Licenses/LICENSE.txt)，随两个平台的应用分发，可在设置的「开源许可」中查看。
