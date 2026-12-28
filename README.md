# Rabbit

Rabbit 是一款原生 macOS 本地音乐播放器，支持无缝播放、逐字同步歌词和随专辑封面变色的全屏界面。

添加音乐文件夹后，就能按艺人、专辑或原有目录离线浏览和播放。缺少歌词、封面或歌曲标签时，可以在播放器里搜索并补齐。

[官网](https://rabbit.babudiu.com/) · [下载安装](https://github.com/iuxt/Rabbit/releases) · [反馈问题](https://github.com/iuxt/Rabbit/issues)

由 [张理坤（iuxt）](https://github.com/iuxt) 开发维护。[官网源码与部署说明](website/README.md)

## 特点

- 使用 Swift、SwiftUI 和 AppKit 构建。
- 支持 Apple Music 的 TTML 歌词格式，可逐字高亮、分栏显示对唱歌词，并切换文件中已有的语言版本。
- 可自动下载缺失的歌词和封面，也可以从网易云音乐或 QQ 音乐搜索歌曲标签，确认后保存。
- 调整歌词时间时可实时预览同步效果。
- 不含 AI 功能。

## 界面预览

### 资料库与同步歌词

通过顶部导航切换首页、资料库、播放列表和文件夹，左侧按艺人、专辑等分类筛选，中间查看与搜索歌曲，右侧显示同步歌词。底部播放器集中展示封面、歌曲信息、播放进度和音频格式。

![Rabbit 主窗口：资料库搜索、TTML 对唱歌词与底部播放器](docs/images/library-and-lyrics.png)

### 全屏歌词

大幅专辑封面与滚动歌词并排呈现，背景随封面色彩变化。逐字高亮跟随演唱进度，点击带时间的歌词行可以跳转播放；也能随时切换到播放队列。

右键歌词可下载、重载、复制或调整歌词时间；右键封面可打开当前歌曲的操作菜单，查看信息、编辑标签、搜索封面或添加到播放列表。

![Rabbit 全屏歌词：专辑封面、逐字高亮与封面色彩背景](docs/images/immersive-lyrics.png)

## 主要功能

### 浏览自己的音乐收藏

- **多种浏览方式**：首页提供歌曲、艺人和专辑浏览，资料库可按艺人、专辑、专辑艺人、作曲者、流派、年份和年代筛选。
- **搜索与排序**：搜索资料库中的歌曲，按列表字段排序，并调整歌曲列表的显示密度。
- **文件夹视图**：主窗口默认显示文件夹标签页，可按目录层级浏览音乐，也可在外观设置中隐藏该标签页。
- **固定常用内容**：把常听的艺人、专辑或分类固定到侧边栏；歌曲右键菜单也可直接跳转到相关分类或在 Finder 中显示文件。
- **资料库维护**：定时扫描已添加文件夹，发现新音乐。默认显示所有版本，可在通用设置中开启“隐藏重复歌曲”，优先显示质量更高的版本。
- **重新发现收藏**：首页的“发现”从本地资料库中挑选尚未播放的歌曲。

### 播放与音效

- 支持顺序播放、随机播放、列表循环和单曲循环。
- 通过“下一首播放”和“添加到队列”安排接下来要听的歌曲，支持拖拽调整队列顺序。
- 内置 **10 段均衡器**，提供音效预设、自定义调节、前置增益和立体声扩展。
- 可切换现代与经典播放引擎；现代引擎支持无缝播放，适合连续专辑和现场录音。
- 在播放器中显示编码格式、码率、采样率、声道和无损标识。

### CUE 专辑

将 `.cue` 和对应音频放在已添加的音乐目录中，刷新资料库后会按一张专辑显示分轨，支持独立选曲、拖动进度、循环和加入播放列表，不切割或改写原音频。支持单文件整轨和多文件 CUE，并优先使用 CUE 中的专辑、艺人及曲目信息。

CUE 分轨支持手动和自动下载歌词，分别保存为 `专辑.cue.track01.lrc` / `.ttml`，优先读取分轨歌词，再读取并换算已有整轨歌词。支持重载、复制、语言切换、时间调整和歌词文件管理；操作共享整轨歌词时会提示影响范围。自动下载不会覆盖已有歌词。

CUE 封面按整张专辑管理，下载为 `专辑.cue.jpg`，多文件 CUE 的所有分轨共用。自动下载不会覆盖已有封面，手动替换会提示影响整张专辑。

分轨的标签编辑、保存在线标签和单曲音频删除保持禁用，可通过访达管理原文件。CUE 轨间暂不保证无缝衔接。包含 CUE 分轨的 `.m3u` 使用 Rabbit 的分轨路径约定，供本应用恢复播放。

### 歌词与不同播放界面

- **主窗口歌词面板**：浏览资料库的同时查看当前歌曲的同步歌词。
- **全屏歌词**：默认显示歌词，支持逐字高亮和点击歌词跳转。隐藏歌词或切换到播放队列后，下次进入全屏会保留该选择。
- **迷你播放器**：用独立小窗口显示封面、歌曲信息、播放控制和歌词，可设置始终置顶。
- **菜单栏歌词**：在「设置 → 外观」中开启单行同步歌词，可调节宽度、滚动长句，或在没有同步歌词时显示歌名和艺人。
- **桌面歌词**：用悬浮窗口显示同步歌词，可锁定并让鼠标点击穿透。
- **本地歌词**：读取同名 `.ttml`、`.ksc`、`.lrc`、`.srt` 文件及内嵌歌词；TTML 对唱歌词按演唱者左右排列。
- **歌词管理**：右键菜单提供重载、复制、时间校准和本地歌词文件管理；包含可用语言版本的 TTML 可切换歌词语言。
- **显示偏好**：分别调整侧栏、全屏和桌面歌词的字体与大小。

### 播放列表

- 创建普通播放列表，添加或移除歌曲，并调整歌曲顺序。
- 普通播放列表保存为音乐文件夹下 `playlists/` 目录中的 `.m3u` 文件；也会读取该目录已有的 `.m3u` 和 `.m3u8` 列表。
- 创建智能播放列表，按艺人、流派、年份、播放次数、添加日期等条件筛选，可设置排序和数量限制。

### 标签、歌词与封面补全

| 内容 | 来源 | 使用方式 |
| --- | --- | --- |
| 歌曲标签 | 网易云音乐、QQ 音乐 | 在歌曲属性中搜索，选择要填入的字段，保存后写入音频标签 |
| 同步歌词 | AMLL、网易云音乐、QQ 音乐 | 手动搜索下载，或自动补齐缺失歌词 |
| 专辑封面 | 网易云音乐、QQ 音乐 | 手动搜索下载，或自动补齐缺失封面 |

AMLL 歌词保留为同名 `.ttml`，网易云音乐和 QQ 音乐歌词保存为同名 UTF-8 `.lrc`。下载的封面以 JPEG 保存到音频所在目录，已有的内嵌封面和本地封面也可直接使用。

自动下载歌词和封面**默认均开启**，可在「设置 → 通用」中分别关闭。播放时，Rabbit 会联网匹配并下载缺失的歌词和封面。保存在线标签后也会补齐缺失的封面。自动下载不会覆盖已有歌词或封面。

### macOS 集成与外观

- 菜单栏和 Dock 播放控制，关闭主窗口后可继续在菜单栏运行。
- 支持媒体键、键盘快捷键，以及通过“快捷指令”控制播放或播放指定艺人、专辑和播放列表。
- 浅色、深色或跟随系统的外观，支持中文和英文界面。
- 从专辑封面提取颜色，为背景、播放器和控制按钮着色，也可按偏好关闭。

## 支持的音频格式

| 类型 | 格式 |
| --- | --- |
| 常见格式 | MP3、AAC / M4A、ALAC、WAV、AIFF / AIF |
| 更多压缩格式 | FLAC、APE、WavPack（WV）、Musepack（MPC）、TTA、Ogg Vorbis（OGG / OGA）、Opus、Speex（SPX） |
| DSD | DSF、DFF |
| 其他 | MOD、IT、S3M、XM、AU |

## 安装与开始使用

系统要求：**macOS 15 或更高版本**，支持 Apple Silicon 和 Intel Mac。

1. 从 [GitHub Releases](https://github.com/iuxt/Rabbit/releases) 下载 DMG，将 Rabbit 拖入“应用程序”目录。
2. 打开应用，点击“添加音乐文件夹”，选择自己的音乐目录并等待扫描完成。
3. 在资料库中浏览或搜索歌曲，双击开始播放；使用底部播放器打开歌词、队列、迷你播放器或全屏歌词。
4. 按需在设置中调整外观、扫描频率、歌词字体及自动下载选项。

在 **Rabbit → 检查更新…** 中可查看最新正式版和更新日志。Rabbit 仅在手动检查时请求 GitHub Releases API，不发送资料库或播放信息。点击“更新并重启”后，Sparkle 会下载通用版 DMG、验证签名、安装并重新启动 Rabbit。若 macOS 要求授权，请按系统提示操作。

从没有一键更新功能的旧版升级时，需要先手动安装一次。调试版、缺少签名更新清单的发布版本仍可通过浏览器下载 DMG。

Sparkle 签名仅用于验证更新。新版发布流程使用 Apple Development 开发证书签署应用和 DMG，未经 Apple 公证，macOS 仍可能阻止打开。首次从临时签名版升级时，可能需要重新授权。具体签名方式请查看对应版本的发布说明。

如果提示“Rabbit 已损坏，无法打开”或无法验证开发者，请先将应用拖入“应用程序”目录，确认下载来源可信后，在“终端”中运行：

```bash
sudo xattr -r -d com.apple.quarantine /Applications/Rabbit.app
```

按提示输入 Mac 管理员密码（输入时不会显示字符），完成后重新打开 Rabbit。此命令会移除该应用的下载隔离属性；如果安装在其他位置，请替换命令中的应用路径。

资料库分类依赖歌曲的标题、艺人、专辑等元数据。遇到信息缺失或分类不准确的歌曲，可以通过右键菜单打开歌曲属性，手动编辑或在线补齐标签。

### 使用已有歌词

将歌词与音频放在同一目录，并使用相同文件名，例如：

```text
音乐/
├── Song.flac
└── Song.ttml
```

同名歌词按 **TTML → KSC → LRC → SRT** 的优先级读取，无有效旁车歌词时回退到内嵌歌词。使用本地歌词无需联网。

## 本地文件与隐私

Rabbit 正式版的沙盒标识为 `iuxt.Rabbit`，开发版为 `iuxt.Rabbit.debug`。两者分别使用各自沙盒内的 `Application Support/Rabbit/rabbit.db` 和 `Application Support/Rabbit Dev/rabbit-debug.db`。可在「设置 → 关于 → 应用数据」中打开实际目录。

资料库和播放数据保存在本机，应用通过 macOS 沙盒访问用户选择的目录，不收集使用分析数据，也不上传音频文件。

日常扫描与播放不会改写音频或重新整理文件夹。保存歌曲属性时才写入音频标签；播放列表、下载的歌词和封面作为独立文件保存。将歌曲或播放列表移到废纸篓，以及保存歌词时间调整，均由用户明确操作触发。

在线标签、歌词和封面功能只向所选来源发送匹配所需的歌曲信息或候选 ID。若只想手动搜索，可在「设置 → 通用」中关闭歌词和封面的自动下载。

## 开发

使用 macOS 和 Xcode，打开 `Rabbit.xcodeproj`，选择 `Rabbit` scheme 即可构建：

```bash
xcodebuild -project Rabbit.xcodeproj -scheme Rabbit -configuration Debug build
```

### 本地构建与安装

使用仓库根目录的 [build.sh](build.sh) 构建并安装 Release 版客户端（`iuxt.Rabbit`）：

```bash
./build.sh
```

构建成功后，脚本正常退出正在运行的 Rabbit，将新 App 安装到 `/Applications/Rabbit.app`，清除 `com.apple.quarantine` 属性并启动。应用未能退出时会保留旧版本。可用 `--install-dir <目录>` 更改安装位置，或用 `--no-install` 仅构建 App。构建前会校验版本一致性，可用 `--no-check` 跳过。

本地构建默认使用钥匙串中唯一有效的 Apple Development 签名身份，无需公证。没有有效身份时，请先在 Xcode 的账户设置中创建开发证书。存在多个身份时，必须用 `MACOS_SIGN_IDENTITY` 指定完整名称或 SHA-1 指纹。同名证书请用指纹区分。脚本会优先使用指定的身份，找不到匹配项时停止构建。

```bash
security find-identity -v -p codesigning
MACOS_SIGN_IDENTITY='<上面列出的完整名称或 SHA-1 指纹>' ./build.sh
MACOS_SIGN_IDENTITY=- ./build.sh --no-install  # 显式使用 Ad Hoc 临时签名
```

脚本会在安装前验证整个应用的签名，输出签名详情和指定要求（Designated Requirement，DR）。已有安装时会检查新版是否满足旧版的 DR，`--no-install` 则与同架构上一次构建的产物比较。开发签名使用证书和应用标识来识别 Rabbit。首次从 Ad Hoc 切换或更换签名身份时，macOS 可能要求重新授权。后续请保持签名身份一致，Ad Hoc 的 DR 会随代码哈希变化。

### DMG 打包

`./build.sh --dmg` 将本机架构的未签名 DMG 和 SHA256 校验文件写入 `build/installers/`。可用 `--arm-only`、`--intel-only` 指定单一架构，或用 `--output-dir <目录>` 指定安装包位置。

`./build.sh --dmg --universal --development-signed` 使用与本地构建相同的 Apple Development 身份签署通用版应用和 DMG，禁止回退到 Ad Hoc。此选项与 Developer ID 签名和公证选项 `--signed`、`--bypass-notary` 互斥。

打包脚本按实际卷名生成 Finder 布局，并只读挂载 DMG 核对背景图、布局文件和“应用程序”链接。校验失败会中止打包。修改安装窗口后，可运行 `scripts/test-build-installer-create-dmg-arguments.sh --integration`，用临时测试镜像验证打包流程。

### GitHub Actions 发布签名

[Release 工作流](.github/workflows/release.yml) 在 GitHub 托管的 macOS 运行器上执行上述开发签名打包命令。请在仓库的 **Settings → Secrets and variables → Actions → Repository secrets** 中配置以下两项。

| Secret | 内容 |
| --- | --- |
| `RABBIT_APPLE_DEVELOPMENT_P12_BASE64` | 只包含本地所选 Apple Development 签名身份（证书及对应私钥）的加密 P12 文件的 Base64 内容 |
| `RABBIT_APPLE_DEVELOPMENT_P12_PASSWORD` | 该 P12 的导入密码 |

可用 `base64 -i /path/to/identity.p12 | pbcopy` 复制 Base64 内容。不要将 P12、Base64 内容或密码写入仓库。发布产物的签名会公开证书中的身份信息。Apple Development 用于开发测试，对外正式分发应使用 Developer ID 和公证。

工作流只在构建步骤中使用临时钥匙串。缺少 Secret、导入失败、未找到唯一有效开发身份或验签失败都会中止发布。DMG 签名完成后才计算 SHA256 并执行独立的 Sparkle 签名。

### 版本

根目录 [VERSION](VERSION) 是唯一版本来源。使用 `./scripts/version.py get` 查看，使用 `check` 校验 Xcode、Swift 和 Hugo 的同步值。用 `bump-patch`、`bump-minor` 或 `bump-major` 递增版本，也可以编辑 `VERSION` 后运行 `./scripts/version.py sync`。

将 `VERSION` 的变更推送到 `main` 后，GitHub Actions 会发布同版本号的 Release 并部署官网。GitHub 会在发布时为该提交创建 `x.y.z` 标签。

发布时，工作流会从上一个正式版本标签之后的非合并提交标题生成“更新日志”，跳过单纯的版本号递增提交。提交标题会直接展示给用户，请简明描述变更。安装说明和 SHA256 校验值保留在发布页面。

Release 构建的 `CFBundleVersion` 跟随 `MARKETING_VERSION`，每次发布必须递增版本号。工作流使用 SwiftPM 固定版本的 Sparkle 工具对 DMG 和 `appcast.xml` 签名并随 Release 上传。签名私钥保存在发布者钥匙串的 `iuxt.Rabbit` 账户和仓库 Actions Secret `RABBIT_SPARKLE_PRIVATE_KEY` 中，公钥是 `Configuration/Info.plist` 的 `SUPublicEDKey`。请妥善备份私钥，不要提交到仓库。私钥缺失或与公钥不匹配时会停止发布。

开发与验证约定见 [AGENTS.md](AGENTS.md)。

### 鸣谢

- [SFBAudioEngine](https://github.com/sbooth/SFBAudioEngine) 与 [CrescendoKit](https://github.com/kushalpandya/CrescendoKit)：音频播放与解码。
- [GRDB.swift](https://github.com/groue/GRDB.swift)：本地 SQLite 资料库。
- [AMLL TTML 歌词库](https://github.com/amll-dev/amll-ttml-db)：在线 TTML 歌词来源。

许可证见 [LICENSE](LICENSE)。
