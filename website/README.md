# FoldGit 落地页

页面源文件保存在此目录，构建后生成可部署的纯静态网站。共享品牌原图从仓库的相对位置读取，图标、favicon 与低分辨率截图在构建时生成。

```text
index.html        页面结构与中文文案
manual.html       使用手册
templates/changelog.html  更新日志页面模板，源码不保存版本条目
i18n.js           英文文案
styles.css        设计变量、液态玻璃样式、亮暗色与动效
main.js           语言与外观切换、截图同步、滚动动效、Fold 演示
site-glass.js     全站玻璃组件挂载、命令复制与降级
assets/           赞助二维码、高分辨率原始截图、亮暗壁纸与 README 展示图
```

## 构建与本地预览

```sh
python3 -m pip install -r Scripts/build-requirements.txt
python3 Scripts/build-website.py
python3 -m http.server 8765 --directory dist/website
```

然后打开 <http://127.0.0.1:8765/>。

构建命令在仓库根目录执行。脚本从 `Shared/Resources/Branding/Images` 读取与 Windows、README 共用的无损 WebP，生成 `dist/website/assets` 下的图标与 favicon。完整窗口截图只保存 `@2x.webp` 原图，构建时生成对应的 1 倍版本，首页另有宽度为 960 和 1280 像素的截图以及宽度为 960 像素的壁纸。发布后的资源 URL 保持现有路径。构建同时检查更新日志，并复制页面、样式、脚本和实际使用的静态资源。

## Cloudflare Pages 配置

在连接 Git 仓库的 Pages 项目中设置以下内容，生产与预览环境使用相同配置。

| 设置 | 值 |
|---|---|
| 框架预设 | None |
| 根目录 | 仓库根目录，留空 |
| 构建命令 | `python3 -m pip install -r Scripts/build-requirements.txt && python3 Scripts/build-website.py` |
| 构建输出目录 | `dist/website` |
| 环境变量 | `PYTHON_VERSION=3.12` |

构建监控路径可以保留默认设置。如果已配置自定义包含路径，需要覆盖以下构建输入，让共享资源与版本配置修改能够触发网站构建。

```text
website/**
Shared/Resources/Branding/Images/**
Shared/Resources/Updates/**
Scripts/**
Platforms/macOS/Configuration/Base.xcconfig
Platforms/Windows/src/FoldGit.App/Package.appxmanifest
Platforms/Windows/src/FoldGit.App/MainWindow.Dialogs.cs
```

GitHub 的 `Website build` 工作流会独立验证构建结果和页面资源引用。

配置项对应 [Cloudflare Pages 构建配置](https://developers.cloudflare.com/pages/configuration/build-configuration/) 和 [Python 版本设置](https://developers.cloudflare.com/pages/configuration/build-image/)。

- 语言默认跟随浏览器：`zh-*` 显示中文，其他语言一律显示英文。
- 亮暗色默认跟随浏览器，图标、截图和网站图标随之切换。
- 导航栏按钮可手动切换并保存在当前浏览器中；切回与浏览器一致的选项时，会清除保存的选择，重新跟随浏览器。

修改 `styles.css`、`main.js` 或 `i18n.js` 后，把所有页面中引用它们的 `?v=` 版本号加一，避免浏览器使用旧缓存。

## 全站玻璃效果

首页、手册和更新日志共用一套玻璃导航。首页按钮使用 CSS，手册和更新日志中的交互按钮、卡片链接与折叠提示使用 `GlassLayer`。`GlassLens` 用于首页仓库视角及更新日志版本范围的切换，支持点击、拖动和键盘。带有 `data-glass-card` 的悬浮导航和首页 `#why` 三张亮点卡片使用原库的 `GlassCard`，浅色外观采用白色磨砂和柔和外投影；其余内容卡片、目录、手册正文与更新日志条目统一使用纯 CSS 的 `.frosted-card` 磨砂底板，兼顾长文阅读清晰度与滚动性能。首页及手册的命令块用一个图标按钮复制命令，成功时显示对勾。

组件包在浏览器空闲时从站内加载，接近视口的玻璃区域按需懒挂载一次并共用一个 WebGL2 上下文。视口宽度不超过 860 像素、主要使用触摸操作、缺少 WebGL2、不支持 `:has()`、开启减少动态效果或强制色彩时使用 CSS 样式，链接、视角切换、版本筛选和命令复制照常可用。

组件包固定到 [Liquid Glass UI 的上游提交 `54339a3`](https://github.com/bilalgursen/liquid-glass/tree/54339a38f2c8df4fd52243ece1e813cc4eeeaa86)。升级时将下列上游文件原样复制到临时项目的 `src` 目录。入口文件从组件源文件导出 `GlassCard`、`GlassLayer` 和 `GlassLens`，从 `react` 导出 `createElement`，从 `react-dom` 导出 `createPortal`，从 `react-dom/client` 导出 `createRoot`。当前包使用 React 和 React DOM 19.3.0、Scheduler 0.28.0。

```text
engine.ts, dom-snapshot.ts
glass-card.tsx, glass-layer.tsx, glass-lens.tsx
```

```sh
npx esbuild@0.28.2 entry.js --bundle --format=esm --target=es2022 --jsx=automatic \
  --minify --legal-comments=eof '--define:process.env.NODE_ENV="production"' \
  --outfile=liquid-glass.js
```

更新 `assets/vendor/` 中的组件包、版权声明和许可证，并同步 `site-glass.js` 的导入版本以及各页面的脚本缓存参数。日常网站构建继续使用 Python。

## 手册与首页文案

`manual.html` 的中英文内容使用 `show-zh` 和 `show-en` 成对维护。章节按仓库整理、目录树与差异、暂存与提交、历史、源码视角与完整文件、同步、工作树、Git 命令日志和操作失败排查等日常流程编排；操作名称应对照对应语言的实际界面。日志与错误排查说明以 macOS 实现为准，需覆盖读取命令筛选、按当前筛选结果复制或导出、会话保留限制，以及自动获取和工作树警告的查看入口。

首页的审查与暂存说明链接到 `manual.html#review`。首页「源码视角」区块（`#review`）介绍源码视角与工作树状态，分别链接到 `manual.html#browse` 和 `manual.html#worktrees`；该区块使用签名 macOS 构建中采集的 Markdown 阅读区和逐行追溯截图，按中英文和亮暗外观切换。侧边栏示意仍由 HTML 和 CSS 绘制，角标含义需与应用实际界面一致。工作树章节说明状态角标、悬停详情、管理与清理流程，功能变化时同步更新。手册复用 `assets/screenshots/main-*` 的真实截图，通过网站的 `data-lang` 和 `data-scheme` 切换语言与亮暗色，点击可查看原图。更新章节时同步维护目录锚点、快捷键和两种语言，避免把目录展开与差异展开混为同一操作。

## 展示图壁纸

首页用 `.hero::before` 将壁纸铺满首屏，手册用 `.screenshot-wallpaper` 为应用截图添加四周留白和窗口阴影。`assets/wallpapers/landscape-light.webp` 用于亮色，`landscape-dark.webp` 用于暗色。原始截图保存在 `assets/screenshots/`。

首屏直接展示「Git 视角」。聚焦、悬停或选择「源码视角」时加载对应截图，点击窗口查看原图。两张截图共用一条 SVG 波形边界，切换时只放大波面内的窄条区域，反向切换会从当前位置折返。开启减少动态效果时直接切换。移动端特写复用当前截图，替换截图后要检查两种语言下的差异行和 Mermaid 图表是否完整。

仓库演示分为散落、分组和折叠三步，可以点击步骤切换。宽度至少为 861 像素、高度至少为 700 像素且允许动效时，也可以滚动切换。其余情况下演示随页面正常滚动。

中英文 README 与首页共用同一组窗口截图，两处均使用 `assets/screenshots/commit-*` 和 `assets/screenshots/directory-*`，保留语言和深浅色版本。源码视角截图应同时显示选中的 Markdown 文档、文件树和 Mermaid 渲染结果。

旧版展示图使用 `assets/showcases/` 的静态展示图，通过 `<picture>` 跟随阅读器亮暗色。展示图使用网站共用的 CSS，不重绘应用界面。画布为 2176 × 1244，窗口为 1920 × 988，四周各留 128 像素；按 2 倍分辨率导出 WebP。

Open Graph 与 Twitter 分享卡片使用 `assets/og.png`，尺寸 1200 × 630。左侧展示图标、名称和三项核心功能，右侧使用最新版 Git 视角的代码差异与源码视角的 Markdown 图表截图。三个页面的 `og:image` 必须使用 `https://foldgit.com/` 开头的绝对地址；替换卡片后可更改文件名或追加查询参数，促使各平台刷新缓存。

替换原始截图后，同步更新中英文、亮暗色版本以及分享卡片。本地运行 `node website/scripts/render-showcases.mjs` 可导出展示图和分享卡片，需安装 Playwright、Chromium 和 Sharp。网站构建会从共享原图生成图标、favicon 和 1 倍截图。

## 更新日志

顶部导航、首页和使用手册页脚提供更新日志入口。日志按版本倒序排列，跟随网站的中英文、亮暗色设置。

更新日志唯一数据源位于仓库根目录的 `Shared/Resources/Updates/changelog.json`，网页、GitHub Release 与 Sparkle 共用。每次升级版本，只在该文件顶部添加版本号、发布日期及对应的 `zh`、`en` 短句列表。条目只描述该版本的实际变化，不重复安装步骤或旧版本文案。然后在仓库根目录运行：

```sh
python3 Scripts/changelog.py --check  # 检查版本、双语日志与页面模板
python3 Scripts/build-website.py  # 构建包含更新日志的完整网站
python3 Scripts/changelog.py --release 0.2.0  # 输出指定版本的双语 Release 文案
```

页面框架和样式在 `templates/changelog.html`、`styles.css` 中维护。网站构建时从共享日志生成 `dist/website/changelog.html`，浏览时无需额外请求数据。源码不保存生成页面或重复的日志数据。发版工作流从同一份数据读取对应版本的中文与英文，缺少条目、语言或签名校验失败时停止发布。

## Homebrew 安装入口

首屏点击 Homebrew 可查看和复制 `brew install --cask dufu1991/tap/foldgit` 命令，并打开使用手册的安装部分。主脚本不可用时直接进入安装说明。中英文文案分别维护在 `index.html` 和 `i18n.js`，手册同时说明更新命令与首次打开步骤。

安装包仍由 FoldGit 的 GitHub Releases 分发，`dufu1991/homebrew-tap` 每 6 小时自动检查最新稳定版，校验安装包后同步版本号与 SHA-256 校验值。同步使用 tap 自身的 `GITHUB_TOKEN`，无须配置个人令牌；GitHub 调度繁忙时可能延迟。发布流程与手动重试入口见项目根目录的中英文 README。

## 赞助信息

落地页与仓库的中英文 README 共用 `assets/sponsor/` 中的二维码原图。赞助链接和二维码来自 <https://any-tdf.dev/> 右上角的「支持」入口：

- Buy Me a Coffee：<https://www.buymeacoffee.com/dufu1991>。
- PayPal：<https://paypal.me/dufu1991>。
- 微信赞赏：`assets/sponsor/wechat.png`，原图为 <https://any-tdf.dev/assets/fund/wp_code.png>。
- 支付宝收款：`assets/sponsor/alipay.png`，原图为 <https://any-tdf.dev/assets/fund/ap_code.png>。

## 网站图标

首页的通用图标和公共命令复制按钮通过 `<use>` 引用站内的 `assets/vendor/lucide.svg`。仓库视角切换使用同版本的独立 SVG 遮罩，将图标绘制在玻璃过渡画布上方。许可证位于 `assets/vendor/lucide.LICENSE.txt`。[Lucide 1.90.0](https://github.com/lucide-icons/lucide/releases/tag/1.90.0)

第三方产品图标存放在 `assets/product-icons/`。位图缩放为 64 × 64 像素，Meridian 使用官网下载的 SVG。

| 产品 | 来源 |
| --- | --- |
| VS Code | [官方品牌图标](https://code.visualstudio.com/assets/branding/code-stable.png) |
| GitHub Desktop | [官方仓库中的正式版图标](https://github.com/desktop/desktop/blob/development/app/static/logos/prod/icon-logo.ico) |
| Fork | [官网标识](https://git-fork.com/images/logo.png) |
| Changes | [v2.5 发布包中的应用图标](https://github.com/maoyama/Changes/releases/tag/v2.5) |
| gitā | [官网品牌图标](https://getgita.app/media/brand/icon-96.webp) |
| Heres | [官方仓库中的图标](https://github.com/trenchrun/heres/blob/main/plugin/.claude-plugin/icon.png) |
| Grove | [官网发布包中的应用图标](https://houwert.dev/grove/updates/Grove-latest.dmg) |
| Meridian | [官网图标](https://gitmeridian.com/favicon.svg) |
| Snaily | [官网标识](https://snaily.app/assets/logo.png) |

## 对比表核查资料

数据核查日期为 2026 年 12 月 11 日。体积按核查日各产品官方可下载的最新 macOS 完整包计算，优先采用 Apple Silicon 专用包，按十进制 MB 四舍五入。

| 产品 | 下载包与字节数 | 补充技术资料 |
| --- | --- | --- |
| FoldGit | [0.7.1 DMG](https://github.com/dufu1991/foldgit/releases/tag/v0.7.1)，7,948,652 | [应用架构](https://github.com/dufu1991/foldgit/blob/v0.7.1/README.md)、[大文本预览](https://foldgit.com/manual.html#browse) |
| VS Code | [1.150.0 Apple Silicon ZIP](https://code.visualstudio.com/updates/v1_150)，353,217,240 | [应用源码](https://github.com/microsoft/vscode/blob/c1c08d4bc39acf595a956a93846b9cd257d466af/package.json)、[大文件支持](https://code.visualstudio.com/updates/v1_15#_large-file-support) |
| GitHub Desktop | [3.7.2 Apple Silicon ZIP](https://github.com/desktop/desktop/releases/tag/release-3.7.2)，556,135,146 | [应用架构](https://github.com/desktop/desktop/blob/release-3.7.2/README.md)、[差异渲染](https://github.com/desktop/desktop/blob/release-3.7.2/app/src/ui/diff/index.tsx) |
| Fork | [2.72.0 DMG](https://cdn.fork.dev/mac/Fork-2.72.0.dmg)，26,377,997 | [开发团队](https://git-fork.com/about)、[macOS 发布说明](https://fork.dev/releasenotes) |
| Changes | [2.5 ZIP](https://github.com/maoyama/Changes/releases/tag/v2.5)，3,558,638 | [应用架构](https://github.com/maoyama/Changes/blob/v2.5/README.md)、[提交加载](https://github.com/maoyama/Changes/blob/v2.5/GitClient/Models/Observables/LogStore.swift) |
| gitā | [0.3.1 通用 ZIP](https://github.com/clever-mechanisms/gita/releases/tag/v0.3.1)，30,949,789 | [应用架构](https://github.com/clever-mechanisms/gita/blob/v0.3.1/README.md)、[提交加载](https://github.com/clever-mechanisms/gita/blob/v0.3.1/Sources/GitaCore/Git/History/GitService%2BHistoryStream.swift) |
| Heres | [0.3.1 Apple Silicon DMG](https://github.com/trenchrun/heres/releases/tag/v0.3.1)，2,329,748 | [应用架构](https://github.com/trenchrun/heres/blob/v0.3.1/CLAUDE.md)、[文件通知](https://github.com/trenchrun/heres/blob/v0.3.1/Sources/Heres/RepoWatcher.swift) |
| Grove | [0.11.1 DMG](https://houwert.dev/grove/updates/Grove-latest.dmg)，13,131,594 | [应用架构与缓存](https://houwert.dev/grove/) |
| Meridian | [1.6.0 通用 DMG](https://dl.gitmeridian.com/v1.6.0/Meridian_1.6.0_universal.dmg)，22,218,419 | [应用架构与差异渲染](https://gitmeridian.com/) |
| Snaily | [0.11.0 Apple Silicon DMG](https://snailyapp.s3.eu-central-1.amazonaws.com/releases/snaily-0.11.0-darwin-arm64.dmg)，12,988,863 | [语法高亮](https://snaily.app/)、[变更检测](https://snaily.app/changelog) |

## 重新生成截图

截图取自当前代码的 macOS 签名构建。侧栏以两个分组展示四个示例仓库。选中 FoldGit 演示仓库，使用同一份 Swift 代码展示并排差异与逐行追溯。取图使用全新安装的默认配置，提交操作关闭，差异布局为自动。

1. 用 `defaults export com.dufu.foldgit <备份.plist>` 备份偏好。关闭旧实例，使用本机 Apple Development 证书在原有 Debug 路径构建并启动应用。
2. 保持窗口尺寸为 1920 × 988 点。在 Git 视角保留「未提交的更改」标签页，在第二个标签页选中修改 `Badge.swift` 的提交，展开并排差异。源码视角打开 `Badge.swift`、`GlassCard.swift` 和对应语言的发布流程文档，确认 Mermaid 流程图、检查清单、表格和代码块已渲染。切回 `Badge.swift`，选择「追溯」采集代码特写。手册截图展示只读的未提交改动、未跟踪文件和 `GlassCard.swift` 差异。
3. 分别采集中文、英文与亮暗色组合。语言切换后重启应用，核对运行路径和构建版本，并确认截图使用原生标题栏。完整窗口以 3840 × 1976 像素导出为 `assets/screenshots/{commit,directory,main}-<zh|en>-<light|dark>@2x.webp`，构建时生成 1920 × 988 像素的版本。从 Markdown 预览区裁切流程图和清单，从追溯视图裁切作者、时间和对应代码，分别导出为 `markdown-<zh|en>-<light|dark>.webp` 和 `blame-<zh|en>-<light|dark>.webp`。
4. 导出分享卡片并更新截图和卡片的缓存版本参数。退出应用，清除截图会话的临时偏好，用 `defaults import com.dufu.foldgit <备份.plist>` 恢复并核对原有设置，再启动原路径的最新构建。

截图原图和演示仓库保存在本地。应用界面只做裁切、缩放和压缩，成品存入 `assets/screenshots/`。
