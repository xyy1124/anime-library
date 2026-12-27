<p align="center">
  <img src="flutter/assets/brand/icon-512.png" width="112" alt="番剧库图标" />
</p>

<h1 align="center">番剧库</h1>

<p align="center">本地优先的动画媒体库管理、播放与多端同步应用</p>

<p align="center">
  <a href="https://github.com/xyy1124/anime-library/releases/latest"><img src="https://img.shields.io/github/v/release/xyy1124/anime-library?color=FF5A3C&label=release" alt="Release" /></a>
  <img src="https://img.shields.io/badge/platform-Windows%20%7C%20Android-4C8BF5" alt="Platform" />
  <img src="https://img.shields.io/badge/Flutter-3.x-02569B?logo=flutter&logoColor=white" alt="Flutter" />
</p>

番剧库是一款面向个人动画收藏的跨平台应用：Windows 桌面端扫描本地媒体目录，Android 手机端通过 WebDAV 访问媒体文件，两端可以共享同一套动画库、元数据与观看进度。

## 主要功能

| 模块 | 功能 |
| --- | --- |
| 媒体库与扫描 | 多根目录与分类管理；快速 / 智能 / 深度扫描；多季拆分与合并；搜索、排序、多条件筛选与批量修改收藏状态 |
| 自动匹配 | 扫描后自动匹配 Bangumi 封面、简介、评分、标签与剧集标题；支持手动搜索修正、重命名、移动分类与数据迁移 |
| 播放与画质 | 内嵌 libmpv 播放器，支持 libass 特效字幕、多音轨 / 字幕轨、章节、倍速、截图、跳 OP、连播与迷你播放条；内置 Anime4K 画质档 |
| 弹幕 | 自动搜索并缓存弹弹play 弹幕，支持类型、透明度、字号、行间距、显示区域、时间校准、屏蔽词与正则等设置 |
| AI 辅助 | 可选接入 DeepSeek：智能匹配备选、歧义分类、未匹配补全与联网搜索 |
| Android 手机端 | WebDAV 串流与远程扫描；手机 / 平板自适应布局；可开关的播放手势、系统原生亮度与音量、自定义底栏与更多功能面板 |
| 多端同步 | 可选 S3 同步文库、元数据、封面、观看进度与时长，增量上传，兼容 S3 协议的对象存储 |

## 下载安装

| 平台 | 安装包 | 系统要求 |
| --- | --- | --- |
| Windows | [anime-library-windows-x64-setup-2.0.0.exe](https://github.com/xyy1124/anime-library/releases/download/v2.0.0/anime-library-windows-x64-setup-2.0.0.exe) | Windows 10 / 11 64 位 |
| Android | [anime-library-android-arm64-2.0.0.apk](https://github.com/xyy1124/anime-library/releases/download/v2.0.0/anime-library-android-arm64-2.0.0.apk) | Android 7.0+，仅 64 位 ARM（arm64-v8a） |

更多版本与更新记录见 [Releases](https://github.com/xyy1124/anime-library/releases)。

Windows 安装包会按向导安装到当前用户目录，并创建桌面与开始菜单快捷方式。Android 端通过 WebDAV 访问媒体文件，首次启动后按下方步骤完成设置。

## 快速上手

### Windows 桌面端

1. 安装并启动「番剧库」。
2. 打开「设置 → 媒体目录」，添加存放动画的文件夹，并按需要设置分类与标签（例如 `正追`、`完结`）。
3. 回到首页点击「重新扫描」，选择快速 / 智能 / 深度模式。扫描完成后会自动匹配封面、简介与剧集信息。
4. 点击「继续观看」或进入详情页选择剧集开始播放，观看进度会自动保存。

可选配置：

- **Bangumi**：在「设置 → Bangumi 与网络」填写访问令牌，可同步收藏与观看状态。
- **AI 辅助**：在「AI 扫描」页填写 DeepSeek API Key，启用智能匹配与歧义分类。
- **多端同步**：在「设置 → 多端同步（S3）」填写 S3 配置。

### Android 手机端

手机端不扫描本机存储，而是通过 WebDAV 访问媒体文件。

1. 安装并启动 APK。
2. 进入「设置 → WebDAV 媒体源」，添加连接。支持 OpenList / AList 及其他 WebDAV 服务，服务需支持 `PROPFIND` 与 HTTP `Range`。
3. WebDAV 路径应指向与电脑端媒体根目录对应的位置；可以保存多条连接（如手机本机 OpenList、电脑局域网 WebDAV）随时切换。
4. 点击「测试连接」确认可用后，回到首页点击「重新扫描」或「扫描设置…」，即可直接扫描远程番剧目录。
5. 打开番剧即可在线播放，同目录的外挂字幕会自动匹配并加载。

如需与电脑端共享资料与进度，在「设置 → 多端同步（S3）」填写相同的 S3 配置即可。

## 功能说明

### 媒体库与自动匹配

- 严格串行读取目录，对网盘挂载与局域网存储更友好；已缓存的番剧只按需更新，不必每次全量重扫。
- 自动处理多季拆分（`S1` / `S2`）、方括号目录名、`OVA` / `SP` 等常见命名，并优先匹配对应季度。
- 新增番剧会优先匹配，重扫时会重试之前未匹配的条目；后台匹配结果按条目合并，不会互相覆盖。
- 多季、剧场版、正片、OVA、OP / ED / PV 等剧集会自动分组展示，进度与收藏状态一目了然。

### 桌面播放器

- **内嵌播放器**：基于 media_kit（libmpv），支持播放 / 暂停、上下集、进度拖动、音量、倍速、全屏、截图、音轨与字幕轨切换、字幕延迟、章节跳转、缓冲进度与同版本正片连播。
- **字幕**：原生 libass 渲染，完整保留 ASS 特效字幕；可调字体、字号、缩放、颜色、描边、边距，默认保留字幕组原始样式，也可选择覆盖样式。
- **画质档**：内置 Anime4K 效率档与质量档，支持片段 / 计算着色器，播放中切换立即生效。
- **弹幕**：详情页自动预取，播放页可开关并调整样式、显示区域、滚动速度、时间校准、跟随倍速、海量弹幕、屏蔽词与正则屏蔽；支持滚动、顶部、底部与特殊特效弹幕。
- **跳 OP**：顶栏按钮一键跳到片头结束位置，时长可在设置中自定义。
- **外接 MPV**：设置页可切换为外接 mpv-lazy，继续使用熟悉的播放器与脚本。

### 观看记录与收藏

- 观看进度每 5 秒及退出时自动保存，再次打开从上次位置继续播放。
- 支持批量修改 Bangumi 收藏状态。
- 开启自动同步后，观看进度变化会推送到 Bangumi（需填写 Bangumi 令牌）。

### Android 手机端

- **界面**：手机使用底部导航，平板自动切换左侧导航；详情页、设置页、AI 扫描页均适配横竖屏与不同尺寸。
- **WebDAV**：支持多连接、HTTPS 与自签名证书、匿名访问；兼容 OpenList / AList，可只填主机由测试连接自动补全 `/dav/`。
- **播放**：左右区域连点快进 / 快退、双击暂停、横向拖动进度（显示快进秒数与目标时间）、左半屏亮度 / 右半屏音量、双指缩放、长按调速，所有手势均可单独开关。
- **原生控制**：亮度与音量直接调用 Android 系统能力，退出播放后自动恢复。
- **更多面板**：锁定屏幕、滑动解锁、A-B 循环、定时关闭、画面比例、画面缩放、屏幕方向、循环与随机播放、音轨字幕、画质与截图等。
- **播放器按钮**：底栏按钮可自由开关与排序，支持横向滚动。

### 多端同步（S3）

- 电脑端上传文库、元数据、收藏与封面；手机端按需拉取，并双向合并观看进度与时长。
- 约每 90 秒自动同步，同时支持手动「立即同步」；未变化时只做轻量比对，不重复下载大文件。
- 所有同步对象都写入配置的前缀下（默认 `anime-library/`），不会影响同一存储桶中的其他数据。
- 手机端通过 WebDAV 扫描得到的新文库会保留，直到电脑端更新并上传远端数据。

## 数据与隐私

- 媒体库数据、设置、观看进度、缓存与各类令牌都保存在本机。
- Windows 的数据位于安装目录下的 `data/` 与 `covers/`；Android 使用应用私有存储。备份或迁移时复制这两个目录即可。
- 只有在你配置或使用对应功能时，应用才会访问 Bangumi、DeepSeek、弹幕服务、S3、WebDAV 等第三方服务。
- 访问令牌、AI 密钥与 S3 密钥只保存在本机，界面与日志不会回显完整密钥内容。

## 技术栈

| 领域 | 实现 |
| --- | --- |
| 客户端 | Flutter 3 / Dart 3，支持 Windows 与 Android |
| 状态与路由 | Riverpod、go_router |
| 播放与渲染 | media_kit（libmpv）、libass、canvas_danmaku、Anime4K 着色器 |
| 数据与服务 | 纯 Dart 数据层、Bangumi / AniList / 弹弹play / DeepSeek API、S3 SigV4、WebDAV |
| 桌面与移动集成 | window_manager、tray_manager、win32 FFI、Android Kotlin 原生通道 |
| 打包 | Windows MSVC + Inno Setup；Android Gradle（仅 arm64-v8a） |

## 项目结构

```text
anime-library/
├── flutter/             # Flutter 应用源码（Windows + Android）
│   ├── lib/             # 核心逻辑、数据层、状态与界面
│   ├── test/            # 离线单元测试与界面测试
│   ├── tool/            # 构建脚本、字体子集与 Windows 安装包脚本
│   ├── android/         # Android 工程
│   └── windows/         # Windows 工程
├── mpv/                 # 外接 mpv-lazy 进度桥接脚本
├── legacy-node/         # 行为对照测试使用的旧版逻辑（不参与运行）
├── 使用说明.txt          # 详细使用说明
├── 启动番剧库.bat/.vbs   # 便携版启动脚本
└── README.md
```

## 开发与测试

环境要求：Flutter 3.50.x / Dart 3.14.x；Windows 构建需要 Visual Studio 2022 C++ 桌面开发工作负载；Android 构建需要 JDK 17+、Android SDK 36 与 NDK 28.2。

```powershell
cd flutter
flutter pub get
flutter analyze
flutter test
```

测试全部离线运行，使用临时目录与模拟网络，不调用真实网络或付费 AI。

```powershell
# Windows 构建
powershell -ExecutionPolicy Bypass -File tool\build_windows.ps1

# 生成 Windows 安装包（需安装 Inno Setup 6，路径按本机安装位置调整）
& "C:\Program Files (x86)\Inno Setup 6\ISCC.exe" tool\windows_installer.iss

# Android 构建（需设置 ANDROID_HOME 与 JAVA_HOME）
powershell -ExecutionPolicy Bypass -File tool\build_android.ps1
```

更详细的实现说明、数据格式与测试列表见 [flutter/README.md](flutter/README.md)。

## 常见问题

**Android 连接 WebDAV 失败或扫描为空？**
确认 WebDAV 服务支持 `PROPFIND` 与 HTTP `Range`，并且路径指向与电脑端媒体根目录对应的层级。使用 OpenList 且装在手机本机时，主机填 `127.0.0.1`；装在电脑上时，手机与电脑需在同一局域网。可先在「设置 → WebDAV 媒体源」点击「测试连接」排查。

**支持哪些 S3 服务？**
所有兼容 S3 协议的对象存储均可使用，例如阿里云 OSS、AWS S3、MinIO 等。同步对象只会写入你配置的前缀下。

**AI 功能收费吗？**
AI 功能需要自行提供 DeepSeek API Key，费用按 DeepSeek 官方标准按 token 计费；不配置也不影响扫描、匹配与播放。

**Windows 运行时提示未知发布者？**
安装包未购买商业代码签名证书。点击「更多信息 → 仍要运行」即可正常安装。

**支持哪些平台？**
目前支持 Windows 10 / 11 64 位与 Android 7.0 及以上（arm64-v8a）。

**怎么使用外接 MPV？**
在「设置 → 播放器」将播放方式切换为外接 MPV，并选择 mpv-lazy 的可执行文件即可；不安装也可以使用内置播放器。

## 文档与反馈

- [使用说明.txt](使用说明.txt) — 完整功能与操作说明
- [flutter/README.md](flutter/README.md) — 开发、构建与测试说明
- [Issues](https://github.com/xyy1124/anime-library/issues) — 问题反馈与建议

## 致谢

感谢 Flutter、media_kit / libmpv、canvas_danmaku、Anime4K、Bangumi、DeepSeek 以及所有开源依赖的作者。随包字体为思源宋体（Noto Serif SC）与霞鹜文楷等宽（LXGW WenKai Mono），遵循 SIL OFL 许可。

## 声明

本项目仅用于个人媒体库的管理与播放，不提供、不内置任何音视频资源或字幕。请确保你使用的内容来源合法，并遵守所在地区的法律法规及第三方服务的条款。
