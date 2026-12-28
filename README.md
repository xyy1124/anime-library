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

番剧库是一款面向个人动画收藏的跨平台应用：Windows 桌面端管理和播放本地动画，Android 手机端通过 WebDAV 串流与扫描远程目录。支持 Bangumi 自动匹配、AI 辅助补全、Anime4K 画质档、弹幕与 S3 多端同步。

## 功能亮点

- **媒体库与扫描**：多根目录与分类管理，快速 / 智能 / 深度扫描，多季拆分与合并；首页支持搜索、排序、多条件筛选与批量修改 Bangumi 状态。
- **自动匹配**：自动获取 Bangumi 封面、简介、评分、标签与剧集标题；详情页可搜索修正匹配、重命名 / 移动目录并迁移数据，也可用 AI 辅助判断。
- **AI 辅助（可选）**：接入 DeepSeek API 后可智能匹配备选条目、修正歧义分类、补全未匹配番剧，并支持联网搜索。
- **内嵌播放器**：基于 libmpv，支持 ASS 特效字幕、多音轨 / 字幕轨、章节、倍速、截图、跳过 OP、同版本连播、续播与迷你播放条；设置页可切换为外接 mpv-lazy。
- **画质与弹幕**：内置 Anime4K 效率档 / 质量档；自动搜索弹幕，可在设置中配置弹弹play账号以优先获取完整弹幕（未配置或失败时走主接口并直连回退 5dm / Animeko）；首页预热「接着看」首部当前集，打开播放页即与视频并行拉取弹幕，当前集加载后后台预取下一集，支持多种弹幕类型、透明度、字号、行间距、显示区域、时间校准、屏蔽词与正则。
- **Android 手机端**：通过 WebDAV 串流播放并可直接扫描远程番剧目录；支持多连接切换、手机 / 平板自适应界面、可逐项开关的播放手势、系统亮度与音量、自定义底栏按钮，以及锁定、A-B 循环、定时关闭、画面缩放等工具。
- **多端同步（可选）**：使用 S3 协议对象存储同步文库、元数据、封面、观看进度与时长，约每 90 秒自动增量同步；手机端扫描结果不会被未更新的远端数据覆盖。
- **界面**：深色「午夜资料馆」主题与 6 套强调色，桌面与移动端响应式布局，支持键盘快捷键与全局搜索。

## 下载安装

| 平台 | 安装包 | 系统要求 |
| --- | --- | --- |
| Windows | [anime-library-windows-x64-setup-2.0.0.exe](https://github.com/xyy1124/anime-library/releases/download/v2.0.0/anime-library-windows-x64-setup-2.0.0.exe) | Windows 10 / 11 64 位 |
| Android | [anime-library-android-arm64-2.0.0.apk](https://github.com/xyy1124/anime-library/releases/download/v2.0.0/anime-library-android-arm64-2.0.0.apk) | Android 7.0 及以上，arm64-v8a |

更多版本与更新记录见 [Releases](https://github.com/xyy1124/anime-library/releases)。

Windows 安装包默认安装到当前用户目录，并创建桌面与开始菜单快捷方式。Android 端不使用手机本地存储，需要你已有可用的 WebDAV 服务（如 OpenList / AList、NAS 或自建 WebDAV，桌面端本身不提供 WebDAV 服务）。

## 快速上手

### Windows 桌面端

1. 安装并启动「番剧库」。
2. 空库首页点击「去设置媒体目录」，或进入「设置 → 媒体目录」，添加存放动画的文件夹并填写名称、路径与分类（如 `正追`、`完结`）。
3. 回到首页，点击「重新扫描」下拉箭头或「扫描设置…」，选择快速 / 智能 / 深度模式开始扫描；扫描完成后会自动匹配封面、简介与剧集信息。
4. 在首页「接着看」或详情页点击「开始观看 / 继续观看」开始播放，进度会自动保存。

可选配置：

- **Bangumi**：在「设置 → Bangumi 与网络」填写访问令牌，可同步收藏与观看状态。
- **弹弹play 弹幕（可选）**：在「设置 → Bangumi 与网络 → 弹弹play 账号」填写弹弹play 普通账号（邮箱或用户名）和密码，可点「测试登录」校验。配置后优先经 NipaPlay 公共中转获取完整弹弹play弹幕（热门番每集可达数千条）；未配置或账号源不可用时自动回退到公共主接口与 5dm / Animeko 直连源。账号密码仅保存在本机 `data/settings.json`，公开源码与公开安装包不预置任何账号。
- **AI 辅助**：在「AI 扫描」页填写 DeepSeek API Key。
- **多端同步**：在「设置 → 多端同步（S3）」填写 S3 配置。

### Android 手机端

1. 安装并启动 APK。
2. 空库首页点击「去设置 WebDAV 媒体源」，或进入「设置 → WebDAV 媒体源」添加连接（需支持 `PROPFIND` 与 HTTP `Range`）。
3. 填写主机、端口与路径。WebDAV 路径可以指向整个媒体根目录，也可以指向其中一层（例如电脑端为 `Z:\动漫\正追\某番\...`，WebDAV 填 `/dav/115/动漫/`）；扫描时会自动识别对应的电脑目录，无需手动换算。需要固定或纠正映射时，可在连接表单的「对应电脑目录（可选）」填写（如 `Z:\动漫`）。
4. 点击「测试连接」确认可用后保存；可以保存多条连接（如手机本机 OpenList、电脑上的 WebDAV）随时切换。
5. 回到首页点击「重新扫描」或「扫描设置…」（手机横屏、竖屏均可）直接扫描远程番剧目录；打开番剧即可在线播放，同目录外挂字幕会自动匹配。

如需与电脑端同步，在「设置 → 多端同步（S3）」填写相同的 S3 配置。

## 数据与隐私

- 媒体库数据、设置、观看进度、缓存与各类配置都保存在本机。Windows 数据位于安装目录下的 `data/` 与 `covers/`；Android 使用应用私有存储。备份或迁移时复制这两个目录即可。
- 扫描后的自动匹配会访问 Bangumi 及其镜像与封面服务，打开详情页会预取弹幕（配置弹弹play账号后经 NipaPlay 公共中转访问弹弹play，否则使用公共主接口与 5dm / Animeko 直连源）；这些可在设置中关闭。
- 只有填写并启用相应配置后，应用才会使用你的 Bangumi 账号、弹弹play 账号、DeepSeek AI 或 S3 同步；WebDAV 仅连接你配置的地址。
- 访问令牌、弹弹play账号密码与密钥仅保存在本机配置文件中，请勿将 `data/` 目录分享给他人。应用不包含遥测或统计上报。

## 技术栈

| 领域 | 实现 |
| --- | --- |
| 客户端 | Flutter 3 / Dart 3，支持 Windows 与 Android |
| 状态与路由 | Riverpod、go_router |
| 播放与渲染 | media_kit（libmpv）、libass、canvas_danmaku、Anime4K 着色器 |
| 数据与服务 | Dart 数据层、Bangumi / AniList / 弹弹play / DeepSeek API、S3 SigV4、WebDAV |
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

环境要求：Flutter 3.50.3 / Dart 3.14.3、Node.js（用于旧版行为对照测试）、Visual Studio 2022 C++ 桌面开发工作负载（Windows 构建与测试）；Android 构建需要 JDK 17+、Android SDK（platforms;android-36、build-tools;36.0.0、NDK 28.2.13676358）。首次获取依赖与构建需要访问 GitHub。

```powershell
cd flutter
flutter pub get
flutter analyze
flutter test
```

测试使用临时目录与模拟网络，不产生真实 AI 费用。Windows 上首次测试 / 构建会编译 native assets，可能需要几分钟。

```powershell
# 公开构建（默认）：不注入任何本机凭据，产物可分发
powershell -ExecutionPolicy Bypass -File tool\build_windows.ps1
powershell -ExecutionPolicy Bypass -File tool\build_android.ps1

# 生成公开 Windows 安装包：先公开重建并校验产物无凭据，再调用 Inno Setup 6
powershell -ExecutionPolicy Bypass -File tool\build_installer.ps1

# 个人配置构建：仅本机使用，会注入 gitignored 的 config\s3_build.json
# （含 S3 与弹弹play账号），产物含个人凭据，不可上传或分享
powershell -ExecutionPolicy Bypass -File tool\build_windows.ps1 -Personal
powershell -ExecutionPolicy Bypass -File tool\build_android.ps1 -Personal
```

公开构建与公开安装包不预置任何弹弹play账号或 S3 密钥；个人配置版通过 `config/s3_build.json` 在编译期注入（该文件已加入 `.gitignore`，绝不提交）。构建脚本会在构建后扫描产物：公开模式若检出本机凭据会直接报错，个人模式会确认账号已注入，避免误把个人配置产物当公开版发布。

更详细的开发说明、数据格式与测试列表见 [flutter/README.md](flutter/README.md)。

## 常见问题

**Android 连接 WebDAV 失败或扫描为空？**
确认服务支持 `PROPFIND` 与 HTTP `Range`。WebDAV 路径可以指向媒体根目录或其中一层（例如 `/dav/115/动漫/` 对应电脑 `Z:\动漫`），扫描时会自动识别；识别不准确时，在连接编辑里填写「对应电脑目录（可选）」。OpenList 装在手机本机时主机填 `127.0.0.1`；装在电脑上时，手机与电脑需在同一局域网。可先在「设置 → WebDAV 媒体源」点击「测试连接」排查。

**支持哪些 S3 服务？**
所有兼容 S3 协议的对象存储均可使用，例如阿里云 OSS、AWS S3、MinIO 等。同步对象只会写入你配置的前缀下（默认 `anime-library/`）。

**AI 功能收费吗？**
需要自行提供 DeepSeek API Key，费用按 DeepSeek 官方标准按 token 计费；不配置也不影响扫描、匹配与播放。

**Windows 提示「Windows 已保护你的电脑」？**
安装包未购买商业代码签名证书，点击「更多信息 → 仍要运行」即可正常安装。

**Android 安装时提示未知来源或 Play Protect？**
当前安装包使用 Android 调试签名，选择「仍要安装」即可；如后续更换正式签名，可能需要先卸载旧版本。

**怎么使用外接 MPV？**
在「设置 → 播放与画质」将播放方式切换为外接 MPV，并选择 mpv-lazy 的可执行文件即可；不安装也可以使用内嵌播放器。

**支持哪些平台？**
目前支持 Windows 10 / 11 64 位与 Android 7.0 及以上（arm64-v8a）。

## 文档与反馈

- [使用说明.txt](使用说明.txt) — 完整功能与操作说明
- [flutter/README.md](flutter/README.md) — 开发、构建与测试说明
- [Issues](https://github.com/xyy1124/anime-library/issues) — 问题反馈与建议

## 致谢

感谢 Flutter、media_kit / libmpv、canvas_danmaku、Anime4K、Bangumi、DeepSeek 以及所有开源依赖的作者。随包字体为思源宋体（Noto Serif SC）与霞鹜文楷等宽（LXGW WenKai Mono），遵循 SIL OFL 许可。

## 声明

本项目仅用于个人媒体库的管理与播放，不提供、不内置任何音视频资源或字幕；与 Bangumi、弹弹play 等第三方服务无隶属关系。请确保你使用的内容来源合法，并遵守所在地区的法律法规及第三方服务条款。
