# 番剧库 · Flutter 原生版

番剧库 Flutter 原生版开发文档。当前阶段：Phase 5 已完成——内嵌 media_kit（libmpv）播放器、Anime4K 画质档与弹幕已接入；外接 mpv-lazy 仍保留为设置项。此前 Phase 4 已交付 Midnight Archive 2.0 主题与组件库、窗口壳与侧边栏、首页/详情页/扫描/设置/AI 扫描页、外接 mpv-lazy 播放（Windows 命名管道 JSON IPC、复用/新建、同版本续播队列、窗口显示/恢复、弹幕预取、进度实时刷新），以及扫描分层提速、修正匹配/移动后的身份迁移与失配恢复、AI 智能匹配等增强。Android 端已完成 S3 同步、WebDAV 多连接、手机播放器（对齐 NeoPlayer：手势全开关、底栏按钮自定义、画面比例/缩放、方向、循环与随机、原生窗口亮度与系统媒体音量、紧凑 OSD 与设置页）与 APK 包体优化（约 104MB → 28MB）。最近还修复了扫描后自动匹配：待抓取条目优先（新番不再被旧番延迟拖慢）、重扫重试 `noresult`、拆分卡标题清洗与按季选择/关联回退、`meta.json` 追踪合并写入与 AI 兜底前刷新最新元数据。手机播放器同步补强：亮度可拖到 0%（原生窗口亮度与软件兜底下限均改为 0）、横滑进度提示显示 `+N 秒 · 目标时间`、选集抽屉自动滚动并高亮当前播放集且支持点击空白处关闭。Android 端新增 WebDAV 远程扫描：手机无需挂载本地目录，直接通过 WebDAV（PROPFIND）串行读取远程番剧目录、写入文库并自动匹配；手机端 S3 元数据同步增加本地基线（`sync-state.json`），远端未更新时保留手机扫描结果，不被 90 秒同步覆盖。

### Phase 5 — 内嵌播放器、画质档与弹幕

- **内嵌播放核心**：Kazumi 同款 `Predidit/media-kit` fork（固定 commit `cb24ad3ba9b3095ff1f6737d756a5f67cdb0796b`）+ `media_kit_video` / `media_kit_libs_windows_video`（随包 `libmpv-2.dll`）。`lib/services/player/player_engine.dart` 抽象 `PlayerEngine`（生产 `MediaKitPlayerEngine`，测试 `FakePlayerEngine`；提供 `bufferStream` 与 `chaptersStream`/`currentChapters`：缓冲来自 `player.stream.buffer`（mpv `demuxer-cache-time` 绝对位置），章节通过 `observeProperty('chapter-list')` 加打开后的重试 `getProperty('chapter-list')` 解析 mpv 返回的 JSON 数组为 `EngineChapter(start, title)`）；`lib/state/embedded_player_provider.dart` 管理全局 `embeddedPlayerProvider`：打开/续播、同版本正片完整队列（直接打开中间集时「上一集」也可用）、播放完成自动连播（受设置 `autoNext` 控制）、每 5 秒与切换/退出同步写回 `progress.json`（格式与 `mpv/anime_library_bridge.lua` 一致，`{d,p,t,done,plays}`）、弹幕加载、着色器应用、轨道/音量/倍速/截图、缓冲位置 `buffered` 与章节 `chapters` 状态等。音量记忆：`build()` 从 `UiPrefs.playerVolume` 恢复初始音量到 `state.volume` 与 `_lastVolume`，非零音量变化经 250ms 防抖调用 `uiPrefsProvider.notifier.setPlayerVolume` 持久化到 `ui-prefs.json`，`flushForExit()` 与 `ref.onDispose` 会立即同步落盘待写音量；静音（0）不覆盖记忆值，取消静音恢复上次非静音音量。
- **原生 libass 字幕**：`PlayerConfiguration(libass: true)`，`Video` 隐藏 Flutter `SubtitleView`（`subtitleViewConfiguration: SubtitleViewConfiguration(visible: false)`），由 mpv/libass 直接渲染画面内字幕，完整保留 ASS 特效（`\pos`、`\k` 卡拉 OK、动画等）；首次运行把随包 `assets/fonts/LXGWWenKaiMono-Regular.ttf` 复制到 `<dataDir>/fonts` 并设置 `sub-fonts-dir`。默认 mpv 属性对齐 mpv-lazy：`sub-font=LXGW WenKai Mono`、`sub-font-size=55`、`sub-color=#FFD766`、`sub-outline-size=4`、`sub-blur=1`、`sub-margin-y=8`、`sub-ass=yes`、`sub-ass-override=no`（保留特效）、`sub-auto=fuzzy`、`sub-file-paths=sub;subtitles`、`sub-codepage=GB18030`、`slang=chs,sc,zh-cn,chi,zh,zh-tw,cht,zho,ze`、`subs-fallback=yes`、`sub-use-margins=yes`、`sub-ass-force-margins=yes`、`sub-scale-signs=yes`；`EngineSubtitleSettings` 可通过 `configureSubtitles` 在打开前与运行中即时更新（开启 ASS 覆盖时才设 `sub-ass-override=force`）；截图用 `includeLibassSubtitles: true`。
- **播放页 `/player`**（ShellRoute 之外，`NoTransitionPage`）：`Video` 画面 + 贴边圆角玻璃控制层（顶部栏与底部栏分别贴合画面上/下边缘，底部圆角与顶部圆角，不再悬浮留缝；鼠标静止或操作停止约 1.3 秒后自动隐藏、鼠标移出画面立即隐藏、打开弹窗期间不误隐藏且关闭后重新计时；进度拖动、播放/暂停、上下集、静音与音量、倍速 0.5–3×、全屏、截图到 `screenshots/`、音轨/字幕轨与字幕延迟、字幕设置、弹幕开关/设置、选集抽屉「停止播放」）；画面任意位置双击暂停/继续（`player-surface-gesture`；桌面端统一由控制层中央播放键（`player-center-play-button`）反馈：控制层隐藏时双击/空格会短暂唤出控制层并切换图标，不再叠加独立 `_PlayOsd`（仅手机端保留 `_PlayOsd` `player-play-osd`）；中心播放键同样支持双击）、鼠标滚轮调节音量（`Listener.onPointerSignal`，每格 ±5，顶部 `player-action-osd` 操作 OSD 同时承载音量条/百分比、±5 秒跳转、临时倍速与跳过 OP 提示；选集抽屉打开时忽略滚轮）；键盘 `Space`（暂停/继续）、`↑↓`（音量 ±5）、短按 `→` 前进 5 秒 / 短按 `←` 后退 5 秒、长按 `→`（≥380ms）临时 3× 快进并在松开/失焦时恢复原倍速（`KeyDown`/`KeyUp` 处理，`KeyRepeat` 忽略）、`F`/`N`/`P`/`M`/`Esc`；顶栏「跳 OP」按钮（`player-op-skip`，左键跳到 `UiPrefs.opSkipSeconds` 片头结束秒数，右键打开跳过 OP 设置弹窗；设置页「内嵌播放器与画质」也有「跳过 OP 时长」入口）。顶栏（NOW PLAYING 标题、集数胶囊、当前章节胶囊、弹幕胶囊、跳 OP 与画质按钮）、底部贴边玻璃控制栏（时间、自绘进度轨道 `player-progress-track`：缓冲进度、章节交替底纹/分界刻度、渐变已播放进度 + 透明轨道 Slider、主播放键、分组分隔、倍速/章节/字幕/弹幕/截图/选集/全屏）、中心播放键（悬停渐变高亮）、选集抽屉（滑入动画、集数统计、当前集渐变高亮）与空状态卡片均做了视觉统一；页面拆分为 `_PlayerTopBar`/`_PlayerCenterPlayButton`/`_PlayerBottomBar`/`_PlayerDrawer` 等选择性重建组件，避免 time-pos 高频更新重建视频与弹幕层。返回首页后 `MiniPlayerDock` 显示内嵌迷你播放条（继续/暂停、上一集/下一集、展开、进度与时间）。
- **字幕设置**：`showPlayerSubtitleSettingsDialog`（`lib/ui/widgets/player_settings_dialogs.dart`，播放页底部与设置页「字幕样式与特效…」入口）：字体（霞鹜文楷 Mono/微软雅黑/黑体/宋体/楷体）、字号、缩放、颜色 8 色、描边粗细/颜色/模糊、底部边距、自动加载外挂字幕（模糊/仅同名/关闭）、覆盖 ASS 特效字幕样式开关（默认关）、恢复 mpv 默认；改动即时写入 `ui-prefs.json` 并同步到引擎。`UiPrefs` 持久化这些字段，`embeddedPlayerProvider` 通过 `ref.listen` 在修改时调用 `applyCurrentSubtitles()`。
- **Anime4K 画质档与性能**：`assets/shaders/` 随包内置 `Clamp_Highlights`、`Restore_CNN_M/S/VL` 及 `_Compute` 变体；`ShaderAssets` 复制到 `data/shaders/`（字节相同跳过）；档位：关闭 / 效率档（`Clamp_Highlights + Restore_CNN_M + Restore_CNN_S`）/ 质量档（`Clamp_Highlights + Restore_CNN_VL`），着色器类型支持片段/计算；用 `NativePlayer.command(['change-list','glsl-shaders','set', paths.join(';')])` 原子替换着色器链；`windows/runner/main.cpp` 导出 `NvOptimusEnablement` / `AmdPowerXpressRequestHighPerformance` 使双显卡笔记本使用高性能独显，`VideoControllerConfiguration(hwdec: 'auto-copy')` 启用 D3D11VA 硬解拷贝，`gpu-shader-cache-dir=<dataDir>/cache/shader` 持久化着色器缓存；`clamp` 对话框高度适配矮窗口；播放页「画质」弹窗和设置页切换即时生效并保存在 `ui-prefs.json`。
- **弹幕**：`lib/data/player/danmaku_service.dart` 实现弹弹play 兼容接口（`/api/v2/search/anime` → `/api/v2/bangumi/{id}` → `/api/v2/comment/{episodeId}`，直连失败且有代理时重试代理），结果按番名/集号/集名缓存到 `data/danmaku/<sha1>.json`（7 天 TTL，过期离线回退缓存，失败静默降级）；`canvas_danmaku` 叠加渲染，支持开关、滚动/顶部/底部/特殊特效（mode 7 用 `SpecialDanmakuContentItem` 解析高级弹幕，mode ≥8 跳过）、透明度、字号、字重、描边与粗细、行间距、显示区域、顶部/底部边距（`UiPrefs.danmakuMarginTop/danmakuMarginBottom`，0–300px，渲染层通过内边距收缩 `DanmakuScreen` 区域）、滚动时长、顶部/底部停留时长、时间校准、跟随倍速、海量弹幕模式、底部字幕安全区、屏蔽词与正则屏蔽（非法正则忽略）；详情页打开时自动预取弹幕。
- **设置与入口**：`playEpisodeFile` 按 `UiPrefs.playerMode` 分派内嵌/外接 MPV；详情页「开始/继续观看」、首页继续观看、选集抽屉都走同一入口。设置页「内嵌播放器与画质」包含播放方式（内嵌播放器 / 外接 MPV）、画质档、着色器类型、启用内嵌弹幕、「字幕样式与特效…」「弹幕样式与屏蔽词」与「跳过 OP 时长…」。`UiPrefs.opSkipSeconds` 默认 90（5–600），持久化在 `ui-prefs.json`；`UiPrefs.playerVolume` 默认 100（0–100），同样持久化在 `ui-prefs.json`，应用启动及打开播放页时自动恢复上次音量。外接 MPV 代码路径、进度桥与既有测试保持不变。
- **退出保存**：`WindowService.setBeforeExit` 在关闭/托盘退出前调用 `flushForExit()`，同步 finalize 当前进度并递增 `plays`。
- 依赖说明：`media_kit` 新版本通过 Dart native assets build hook 下载/准备 libmpv 预编译包（缓存在 `.dart_tool/hooks_runner/shared/media_kit/build/prebuilt/`）；首次构建/测试如缓存不存在需可访问 GitHub（网络需要代理时请设置 `http_proxy` / `https_proxy`）。

### 多端同步（S3）与 Android 手机端

- **S3 同步**（`lib/core/sync_config.dart`、`lib/services/sync/s3_client.dart`、`lib/services/sync/sync_service.dart`、`lib/state/sync_providers.dart`、`lib/ui/widgets/sync_settings_panel.dart`）：纯 Dart 实现 AWS SigV4（支持 Virtual-hosted-style / Path-style、TLS 校验跳过、HTTP 代理、分页 ListObjectsV2 与 60 秒超时；请求固定 `Accept-Encoding: identity`，避免阿里云 OSS 对大对象透明 gzip 后 HEAD 省略 ETag）。`DataSyncService` 按角色执行：电脑端（`pc`）上传 `library.json`、`meta.json`、`groups.json`、`bangumi-collections.json`（HEAD ETag 与本地 MD5 对比跳过不变文件）与 `covers/*`（按大小对比），并合并/上传 `progress.json`、`durations.json`；手机端（`mobile`）先 HEAD 比对远端 ETag 与本地 MD5，只在变化时下载元数据；封面通过根前缀 `covers-manifest.json`（`{version,files:{name:size}}`，电脑端在封面变化后写入并更新 ETag）拉取缺失/变化封面，双方在同一 `DataSyncService` 实例内缓存清单与 ETag：未变化时每个 90 秒周期仅做 4 次元数据 HEAD + 1 次清单 HEAD 与 progress/durations 小文件 GET，不再重复 GET 数 MB 元数据或 LIST 数百封面；远端无清单（旧版电脑端）时自动回退原来的 LIST 流程并由电脑端建立清单。手机端与电脑端仍合并并回传进度/时长。手机端元数据拉取后会在 `data/sync-state.json` 记录每个共享 JSON 的远端 ETag 与本地 MD5 基线：若远端 ETag 自上次同步未变化而本地内容已变化（例如手机端 WebDAV 扫描重写了 `library.json`/`meta.json`），则保留本地结果直到电脑端更新远端；远端变化时仍拉取覆盖并刷新基线。合并规则：按 `t` 取新（同 t 取较大 `p`），`done` 粘滞，`plays` 取最大，缺失 `d` 互补；时长取最大。所有对象键都在 `SyncConfig.prefix`（默认 `anime-library`）下，不会触碰同桶其它数据。`SyncController` 启动约 3 秒后、每 90 秒以及 `progress` 事件 8 秒防抖后静默同步（电脑端启动时若后台 Bangumi/匹配任务繁忙，首次同步可能顺延到首个周期，首次全量上传后会各文件与本地逐项校验一致），支持手动「立即同步」与只读「测试连接（列前缀）」。编译期默认值来自 `--dart-define` / `--dart-define-from-file`（`S3_ENDPOINT/REGION/BUCKET/PREFIX/ACCESS_KEY/SECRET_KEY/ADDRESSING/TLS_VERIFY_SKIP/TIMEOUT_SEC/CONCURRENCY/PROXY`），源码不含真实密钥；本机 `data/sync.json` 与构建用 `config/s3_build.json` 均含凭据，已在 `.gitignore` 中排除。
- **Android WebDAV 媒体源**（`lib/services/media/webdav_client.dart`、`lib/services/media/media_source.dart`、`lib/core/webdav_connections.dart`、`lib/state/media_source_provider.dart`、`lib/ui/widgets/webdav_settings_panel.dart`）：手机端不挂载本地目录。`WebDavMediaSource` 把电脑扫描出的 Windows 绝对路径去掉盘符与前导斜杠，逐段 `Uri.encodeComponent` 后拼到 WebDAV 基地址，返回带 Basic Auth 头的 `ResolvedMedia`（`remote: true`）；`embeddedPlayerProvider` 将 URL 与 `httpHeaders` 传给 `PlayerEngine.open(path, httpHeaders:)`（media_kit `Media(url, httpHeaders: ...)`）。远程播放时 `discoverSubtitles` 用 PROPFIND（Depth: 1）列出同目录，按 `.ass/.ssa/.srt/.vtt/.sub` 与文件名词干匹配分级（完全相同 0 / 去分隔符相同 1 / 前缀或包含 2-3）排序取前 8，反向调用 `engine.addSubtitleUrl` 使最优字幕最后添加并被选中。未配置 WebDAV 时 `missingReason` 给出可操作提示，不会打开引擎。桌面端仍使用 `FileMediaSource` 读取本地文件。地址兼容 OpenList / AList：`WebDavConfig.normalizeBaseUrl` 去首尾空白/零宽字符并在缺协议头时补 `http://`（加载、保存与路径映射均生效）；`WebDavClient.testConnection()` 返回实际可用基地址，输入网页根地址时自动尝试 `/dav/`、`/webdav/`（OpenList 默认入口），手动跟随 301/302/307/308 重定向并保留 PROPFIND 方法与认证头；允许回环地址（手机上本机部署 OpenList 时填 `127.0.0.1`/`localhost`，换网不受影响；电脑上的 OpenList 则填局域网 IP 且需同一 Wi-Fi）；401/403/404/405、TLS 握手失败、超时与无法连接分别给出带 OpenList 排查建议的中文提示。设置面板在测试连接成功后回填补全后的地址并提示保存。WebDAV 设置改为「连接列表 + 编辑连接表单」：`WebDavConnection` 分开保存协议/名称/主机/端口/路径/匿名访问/用户名/密码/HTTPS/允许自签名，`baseUrl` 由字段拼出；`WebDavConnectionsStore` 读写 `webdav.json`（旧版单地址自动迁移为「默认连接」，`WebDavConfigStore` 仍读写当前生效字段并保留 `connections/activeId`）；`webDavConnectionsProvider` 提供 `setActive/upsert/remove`，切换连接即写回 `webDavConfigProvider` 让媒体源立即生效。编辑表单（手机底部弹层、桌面对话框）支持把完整 URL 粘贴到主机栏自动拆分、端口留空用默认端口、匿名/访客访问隐藏账号密码、HTTPS 开关与自签名开关、测试连接自动补全 `/dav/` 并回填路径；未保存连接点列表即可一键切换（换网场景），当前连接点按或铅笔图标再次编辑。
- **Android WebDAV 扫描**（`lib/services/media/webdav_scan_source.dart`、`lib/data/scanning/scanner.dart`、`lib/data/repository/library_repository.dart`、`lib/state/library_providers.dart`、`lib/state/backend_providers.dart`、`lib/data/api/backend.dart`、`lib/ui/widgets/scan_dialog.dart`）：手机端不挂载本地目录，因此 `LibraryScanner` 新增可注入的目录读取器 `ScanDirLister`（`listDir`），`WebDavScanSource` 用 `WebDavClient` 对 `WebDavMediaSource` 映射后的远程路径发 PROPFIND，按名称排序后供扫描流程复用原有的 quick/smart/deep、拆分合并与局部写库逻辑。`resolveRoots` 依据现有 `library.json` 的盘符/根名/分类模板推断根目录（例如沿用电脑端的 `Z:\正追`→在追、`Z:\完结`→完结），空文库时按 WebDAV 顶层目录自动建根并按目录名猜分类（含「追/新」→在追、含「完结」→完结、否则正剧）；顶层有视频文件时把 WebDAV 根本身作为扫描根；未配置连接或根目录无番剧文件夹时给出中文 `ScanException`。扫描对话框在手机端异步加载 WebDAV 根与子目录（加载中/失败可重试），扫描前 `Backend.requestScan` 用同一来源解析根目录校验 `scanOptions`，失败返回 400；手机端 `_buildSpec` 不传电脑端 `settings.json` 的 `rootNames/rootPaths`，避免扫描结果被电脑端媒体目录白名单过滤。扫描结果使用与电脑端一致的虚拟路径（`Z:\...`）与 id，扫描后自动匹配、封面、进度与 S3 同步照常衔接。
- **Android 平台适配**：`lib/core/platform.dart` 提供 `isMobilePlatform`；`AppEnv.paths` 在 Android 使用 `getApplicationSupportDirectory()`；`SettingsService` 与封面/缓存等本地路径改用 `package:path` 默认上下文（Windows 行为不变）；`main.dart` 在移动端跳过单实例/窗口服务，直接启动 `MediaKit.ensureInitialized()` 与文库监听；`startup.dart` 移动端只启动 S3 自动同步；`app.dart` 在移动端 `paused/detached` 时先 `saveProgressNow()` 再静默同步。Android 工程：包名 `com.animelibrary.anime_library`，应用名「番剧库」，`minSdk 24 / targetSdk 36`，`INTERNET` 权限与 `usesCleartextTraffic=true`（局域网 HTTP WebDAV 与 HTTP S3 端点），复用品牌图标生成各密度 `ic_launcher`，深色启动底色 `#08070B`。
- **手机布局与播放器**：`mobileUiProvider`（测试可覆盖）驱动手机外壳：手机（最短边 <600）使用底部导航（番剧库 / AI 扫描 / 设置）与底部迷你播放条；最短边 ≥600 的安卓平板改用左侧 `SideNav`（`pollExternal: false`，不轮询桌面端外接 MPV，仅内嵌迷你播放器）；`LibraryPage`、`ShowDetailPage`、`SettingsPage`、`player_page.dart` 均提供窄屏/手机分支（`ui/responsive.dart` 提供 `kPhoneWidthBreakpoint=600` / `kTabletShortestSide=600` / `isPhoneWidth` / `isTabletSurface`；首页按内容宽度 <700 展开搜索与操作区，手机/平板封面卡最小列宽 150，390 宽排 2 列、平板竖屏 3 列、横屏 5 列；`_Header` 由页面传入 `narrow`，平板竖屏显示重扫控件、隐藏键盘图标）。`ShowDetailPage` 手机竖屏（宽 <600）使用 `_buildPhoneDetail`：封面 108 + 右侧状态/季度/番名/集数评分，Bangumi 状态只显示一次（`_bgmPillColor` 着色），`_displayTags` 过滤与季度徽章重复的「YYYY年M月」标签；弹幕缓存徽章与题材标签整行排在封面下方；「继续观看」主按钮 `Expanded` 占满整行与「更多」并排；`_EpisodeRow.compact` 两行布局（序号+标题+播放 / 状态+版本+格式+分类）。横屏手机与平板沿用宽屏头部（平板海报 180、矮屏横屏手机 136，标题 `headlineLarge`/`headlineMedium`），宽 ≥900 时 `_buildEpisodeList` 将剧集排成两列 `Wrap`。手机设置页隐藏桌面式 `ArchivePageHeader`，六个分区标签改为 `Wrap` 平铺全部可见，卡片/保存栏使用紧凑内边距；手机横屏（宽 ≥600 且横向）或平板/桌面内容宽度（`LayoutBuilder`）≥760 时切为侧栏布局（侧栏 176/196px），平板竖屏与手机竖屏保留顶部分区标签；「内嵌播放器与画质」新增「手势与控制」「播放器按钮」入口。手机播放页顶栏 `_MobilePlayerTopBar`（返回、标题/集数/章节、跳 OP〔长按设置〕、更多）与底栏 `_MobilePlayerBottomBar`（缓冲/章节进度轨道、时间与按偏好过滤的按钮，按钮行 `SingleChildScrollView` 横向滚动）；底栏按钮由 `MobilePlayerButton`（23 项）与 `UiPrefs.mobilePlayerButtons` 决定，`normalizeMobilePlayerButtons` 按枚举顺序去重并强制保留 `more`，`showPlayerButtonsDialog` 提供开关界面并可恢复默认；「更多」面板 `_MobileMoreSheet` 收纳全部播放器功能（画质与超分、倍速、章节、音轨与字幕、字幕样式、弹幕开关/设置、跳过 OP 设置、截图、选集、手势与控制、锁定屏幕、A-B 循环、定时关闭、画面比例、画面缩放、屏幕方向、循环与随机、播放器按钮）。进入播放页按 `UiPrefs.playerOrientation`（横屏/竖屏/自动旋转，默认横屏）设置方向并 `immersiveSticky`，退出恢复。AI 扫描页 `ai_scan_page.dart` 窄屏（宽度 <700 或状态区 <620）下状态卡片改为单列全宽 `_StatTile(expand:true)`（`Flexible` 文本换行、刷新按钮置顶）、减小页面与面板内边距、服务地址/模型配置改为上下排列，修复「今日用量」文字溢出与卡片参差。
- **手机播放器手势、原生控制与 NeoPlayer 对齐**：`UiPrefs` 新增 `doubleTapSeekSeconds`（5–30，默认 10）、`doubleTapAreaPercent`（20–40，默认 30）、`holdSpeedRate`（2.0–4.0，默认 3.0）、`gestureSeekSwipeSeconds`（60–600，默认 180）、开关 `gestureDoubleTapSeek/gestureDoubleTapPlay/gesturePinchZoom/gestureBrightness/gestureVolume/gestureSwapVolumeBrightness/gestureSwipeSeek/gestureLongPressSpeed/showGestureFeedback`，以及 `PlayerOrientationMode`（横屏/竖屏/自动旋转）、`PlayerVideoAspect`（适应/拉伸/裁剪填充/16:9/4:3/21:9/1:1）、`PlayerRepeatMode`（不循环/列表循环/单集循环）、`playerShuffle`、`mobilePlayerButtons`；`uiPrefsProvider` 增加 `setPlayerGestures`（含新开关）、`setPlayerOrientation/setPlayerAspect/setPlayerRepeatMode/setPlayerShuffle/setMobilePlayerButton/resetMobilePlayerButtons`，全部往返保存在 `ui-prefs.json`。亮度/音量原生通道：`lib/services/device_controls.dart` 的 `DeviceControls` 通过 `MethodChannel('anime_library/device_controls')` 调用 `android/app/src/main/kotlin/com/animelibrary/anime_library/MainActivity.kt` 的 `getBrightness/setBrightness/resetBrightness/getVolume/setVolume`——亮度写 `Window.screenBrightness`（原生窗口亮度，无需权限，退出恢复 `BRIGHTNESS_OVERRIDE_NONE`），音量用 `AudioManager.STREAM_MUSIC` 并带 `FLAG_SHOW_UI` 显示系统音量条，返回实际档位百分比；`DeviceControls.isSupported` 仅在 Android 为 true（桌面与 Windows 测试自动回退旧软件实现，`FakeDeviceControls` 可覆盖测试）。`embedded_playerProvider` 在手机原生路径下将播放器引擎音量固定 100、打开时异步同步系统音量、`setVolume` 直接写系统媒体音量（不写 `playerVolume` 软件偏好），失败时回退旧逻辑；新增 `applyVideoTransform`（`keepaspect`/`panscan`/`video-aspect-override`/`video-zoom`，`PlayerEngine.setProperty`）、`setVideoZoom/resetVideoZoom`（`video-zoom = log2(zoom)`，1–3×），以及 `_handleCompleted`/`_jumpQueue` 的循环/随机逻辑（单集循环重播当前集、列表循环末集回首集、随机选其他索引并用 `_shuffleHistory` 支持“上一集”）。`player_page.dart` 手势层：`_handleMobileTapUp` 单击延迟 280ms 才切换控制层，同一区域 650ms 内连点逐段累加；关闭左右双击跳转后双击暂停/继续扩展到整个画面（含左右两侧），两项双击手势都关闭时才退化为单击切换；`_SeekRipple` 改为屏幕两侧半透明胶囊（白 alpha 0.10、20px 粗体 `+10/-10`）；`Listener` 跟踪多指实现双指缩放（`_pointers`/`_pinchActive`，`gesturePinchZoom` 关闭时不触发）；长按调用 `_beginTempSpeed(boostRate: prefs.holdSpeedRate)`，上下拖动（16px 阈值、34px/档）在 0.25×–4× 档位间调速，桌面保留「快进中」提示；横向拖动进度/亮度/音量与双指缩放结束时通过 `_dismissActionOsdAfter(600ms)` 自动收起提示；控制层显示时叠加 NeoPlayer 风格的全屏上下黑色渐变遮罩 `player-control-scrim`（顶部 0.74、底部 0.80，中间透明），顶栏/底栏渐变加深（0.64→0.24 / 0.74→0.34）并提高次级文字亮度，compact OSD 背景 0.64、锁定条 0.54，手机 `compact` OSD 仍无固定宽度、单行不换行；关闭 `showGestureFeedback` 时隐藏手势 OSD 与边缘提示但手势仍生效；画面比例/循环模式/屏幕方向/随机可通过底栏或「更多」循环切换，另有 `showPlayerAspectDialog`/`showPlayerZoomDialog`/`showPlayerOrientationDialog`/`showPlayerRepeatDialog` 弹窗；`_MobileMoreSheet` 使用 0xFF14111A alpha 0.88 面板；`ArchiveDialog` 增加 `compact` 模式（手机/矮屏隐藏 eyebrow 与副标题、更小内边距与圆角）保证手势设置等长弹窗可滚动。滑块与弹幕设置：`playerSliderTheme` 加粗为 8px 轨道 / 9.5px 滑块半径 / 22px overlay，`_playerSliderRow` 在窄屏（最短边 <600）两侧提供 −/＋ 步进按钮（按 divisions 步长并触发 `onChangeEnd`），数值以描边胶囊显示；手机底栏进度条触控高度 46、轨道 7px、滑块半径 9.5、overlay 24，`PlayerProgressPainter` 新增 `trackInset` 对齐滑块行程（桌面 20 / 手机 24）；弹幕设置新增/突出「每行间距」`danmaku-line-height`（1.0×–3.0×，映射 canvas_danmaku `lineHeight` 控制每行轨道高度，含紧凑 1.2× / 标准 1.5× / 宽松 1.8× / 很宽 2.2× 预设）。锁定由 `_lockControls()` 隐藏控件并忽略手势，底部 `_LockSlider` 显示「滑动解锁」；A-B 循环由 `_handleAbLoop()` 实现设 A → 设 B（须晚于 A 500ms）→ 清除，播放到 B 自动 seek 回 A（700ms 防抖），切换文件重置；定时关闭由 `showPlayerSleepTimerDialog` 提供 15/30/45/60 分钟，到点自动暂停；页面销毁/退出时取消计时器并用缓存字段避免 `dispose` 中访问 `ref`。
- **相关测试**：`test/sync_service_test.dart`（进度/时长合并、`SyncConfig`、`S3Signer` 签名、本地 HTTP 桩验证 `S3Client`、PC+手机端到端同步与二次同步 no-op、封面清单与流量优化：无变化周期仅 HEAD/不 GET 元数据/不 LIST 封面、变化后只下载差异文件与封面、旧版无清单回退 LIST、手机扫描后远端未变化保留本地结果与远端更新后覆盖）、`test/webdav_scan_test.dart`（WebDAV 远程扫描：未配置/远端 404 提示、空文库按顶层目录建根、已有文库沿用根名/分类/盘符并保留旧根、完整扫描写入文库/元数据/路径、`listScanSubdirs` 过滤隐藏目录、单部重扫、`Backend.requestScan` 用 WebDAV 根校验并返回 400/200）、`test/widget_webdav_scan_test.dart`（手机端扫描设置对话框加载 WebDAV 根、展开子目录过滤隐藏项、开始扫描后写入文库并显示卡片）、`test/webdav_media_test.dart`（PROPFIND multistatus 解析、Basic 鉴权头、路径映射/中文编码、未配置提示、字幕分级与排序、地址规范化/缺协议头、`validateBaseUrl` 允许手机本机 OpenList 的 `127.0.0.1`/`localhost`、OpenList 根地址自动补 `/dav/`、401/405 提示、307 重定向保留方法与认证头）、`test/webdav_connections_test.dart`（`WebDavConnection` 的 baseUrl/默认端口/匿名/JSON、主机栏完整 URL 拆分、旧版单地址迁移、多连接保存与 activeId 切换、旧版字段同步且不丢连接列表）、`test/widget_mobile_test.dart`（手机底栏/窄屏文库与详情、设置页紧凑布局与全部标签可见、横屏侧栏、WebDAV 编辑连接与切换、S3 保存且窄屏无溢出、手机播放器控制栏/双击/音量亮度拖动/紧凑 OSD 自动隐藏/横向进度与 `+N 秒` 提示/长按 3×/更多面板/横屏紧凑弹窗、原生窗口亮度可到 0% 与系统媒体音量、选集自动定位当前集与点空白关闭、手势逐项关闭/关闭左右跳转后全屏双击暂停/双指缩放/关闭手势提示、控制栏与状态栏对比度/进度滑块加粗、底栏按钮自定义/画面比例/缩放/方向/循环随机、弹幕每行间距/预设与加减步进按钮、手机详情页新排版（主按钮整行/标签去重/剧集行宽松）与横屏详情、安卓平板横屏（侧栏导航/4 列文库/两列剧集/双栏设置）与竖屏（侧栏/3 列文库/单列剧集/顶部分区标签/AI 扫描无溢出）、连点累加/长按拖动调速/手势设置、锁定滑动解锁/A-B 循环/定时关闭）、`test/ui_prefs_test.dart`（播放手势与循环/比例/方向/按钮列表默认值、往返、非法回退与归一化）、`test/widget_smoke_test.dart`（侧栏切换页面保活保留状态、隐藏页不参与查找）。
- **只读检查远端对象**：`tool/s3_remote_check.dart` 读取 `data/sync.json` 只列出 `anime-library/` 前缀下的对象数量与字节数（不打印凭据）。由于 `dart run` 会触发 Flutter 工程的 native assets 钩子而卡住，直接从 Dart SDK 运行：`D:\flutter\bin\cache\dart-sdk\bin\dart.exe --packages=.dart_tool\package_config.json tool\s3_remote_check.dart ..\data\sync.json`。

### 扫描速度与匹配保持（相对旧版的行为增强）

- 扫描仍严格串行读取（每次只读一个目录，不并发访问 115 挂载，避免风控/限流）：
  - **快速**：只读各分类根目录；已有有效缓存的番剧完全复用，只扫描根目录下的新增/变化项。
  - **智能**：逐一核对顶层目录列表，缓存仍在信任期（约 7 天）内直接复用；过期才重新读取该番剧。
  - **深度**：每部都核对顶层目录；子目录只有在缓存过期或顶层变化时才重新递归，信任期内同名子目录直接复用 `deepFiles`。
- 修正匹配时改名/移动分类：同步迁移 `library.json` 的条目 id/dir/剧集路径/扫描缓存、`meta.json` 主键（含 `id#…` 拆分键）以及 `progress.json` / `durations.json` 的路径键，目录移动后重扫仍是原匹配，不再变成未匹配。
- 在资源管理器里手动移动番剧文件夹（目录名不变、换了分类）：扫描后按文件夹名把旧 id 下的匹配元数据（含拆分键）带到新 id。
- AI 智能匹配：工具栏「AI 匹配 N」打开面板，AI 先分析片名再检索 Bangumi（必要时联网补充），为每部未匹配番剧列出候选（首位标注「AI 推荐」与理由/相似度）；用户可逐条勾选、改选备选，并可选「同时把本地文件夹重命名为官方名称」，确认后逐部应用并执行上述身份迁移。未启用 AI 时面板会提示先到「AI 扫描」页配置。
- DeepSeek 内置联网搜索：AI 匹配的联网兜底、修正匹配面板的「AI 联网搜索」按钮、AI 扫描/单部「修正歧义分类」均改用 Chat Completions 内置服务端工具 `deepseek_web_search`（`deepseek-flash` 模型；服务端搜索不单独计费，只按模型 token 计费），不再调用按次收费的独立 `/v1/tools/search` 接口；声明工具时按接口要求去掉 `response_format`、改用提示词约束 JSON 输出，网关不支持返回 400 时自动回退普通 JSON 模式，非 `deepseek-flash` 模型继续沿用旧的独立搜索路径。AI 扫描页「今日用量」会显示免费联网搜索次数。
- 修正匹配 AI 联网搜索：修正匹配面板新增「AI 联网搜索」按钮，由 AI 联网核实正式片名/类型/季部序号并在 Bangumi 检索候选，结果列表上方显示 AI 分析理由、建议关键词与置信度，选中候选后照常应用修正；普通「搜索」与打开面板时的自动搜索不会触发 AI。
- 单部 AI 歧义分类：详情页「更多 → AI 修正歧义分类…」复用 AI 扫描页「修正歧义分类」的规则，只对当前这一部番里规则拿不准的文件（正片 / 剧场版 / OVA·特典 / OP·ED / PV / 菜单等）调用 AI（最多 120 个文件）；确认面板显示待判断数量，可勾选「忽略已有 AI 分类缓存重新判断全部剧集」，完成后写入分类缓存并立即刷新剧集分组，结果弹窗列出每个文件的原分类 → AI 分类、置信度和理由。未启用 AI 时提示并可跳转「AI 扫描」页配置。
- 单集手动分类 / AI 重新判断：详情页每一集行新增分类按钮（「修改分类 / AI 重新判断」），可在面板中手动指定为 6 种分类之一（正片 / 剧场版 / OVA·SP·特典 / OP·ED / PV·CM·预告 / 菜单与扫描件，无需启用 AI），也可点「恢复自动判断」清除该集的手动/AI 分类缓存，或点「AI 重新判断」只让 AI 重新分类这一集（置信度 ≥ 70% 才应用并显示结果）。手动分类优先级最高，批量 AI 分类（含「重新判断全部剧集」）会跳过手动指定的条目，不会将其覆盖。
- Bangumi 每集标题：匹配 Bangumi 时同步拉取 `/v0/episodes`（自动翻页、会话内按 bgmId 缓存）写入 meta；详情页每集主标题显示中文集名，原文件名保留在副标题行。映射兼容 `ep`/`sort` 差异（第二季等跨季编号）、本地集号整体平移、多版本同集共用标题、OVA/剧场版/OP·ED/PV 分类映射，以及多个章节子目录共享同一 Bangumi 条目时按子目录标题关键词切片（如《物语系列 第二季》下的倾物语/囮物语）。手动修正匹配、AI 智能匹配应用、AI 扫描补全、自动/拆分/关联/季度匹配都会写入剧集列表；启动后后台为旧文库缺 `episodes` 的 Bangumi 条目自动补全，失败或离线时保持原文件名显示。

- Bangumi 搜索线路兜底：代理可用时仍优先经代理访问原站/镜像；本地代理未开启、探测失败或经代理的线路全部无响应时，自动直连社区镜像 `api.bgmapi.com` 搜索（详情/封面下载同样增加直连镜像与 `wsrv.nl` 兜底）。所有线路都连不上时，修正匹配会显示「Bangumi 搜索失败」而不是误报「没有结果」，AI 匹配也会在跳过原因里注明网络不可用。
- 扫描后自动匹配修复：
  - `fetchAllCovers` 先按当前 meta 过滤出真正需要抓取的条目（未匹配、重扫重试 `noresult`、缺 Bangumi 剧集标题），已有封面的旧番不再占用 350ms 间隔；新增番剧即使排在文库末尾也能立即匹配。`fetchAllCovers` 正在运行时再次触发会排队重跑，不会丢掉新扫描加入的条目。
  - 扫描后的封面/元数据任务不再只在 `added/changed > 0` 时执行：每次扫描都会重试仍待抓取的条目（已全部匹配时几乎零开销）。`noresult` 不再永久跳过，`fetchAllCovers` 会重试；Bangumi 主机暂时不可用时不写入 `noresult`（避免一次网络抖动导致以后每次扫描都被跳过）。
  - 拆分卡自动匹配（`matchSplitViaBangumi`）：搜索标题先去掉方括号/圆括号/书名号噪声与尾部 `S1`/`S2`/`第N季`/`第N部`/`OVA/SP` 等后缀；候选按主标题相似度 + 目标季号打分（避免《女神咖啡厅 S2》误选第一季）；候选名称缺少季号标记（如《佐贺偶像是传奇 复仇》）时，通过 Bangumi 关联条目与播出日期排序选出第 N 季；Ova/SP 卡无独立条目时回退主系列条目。`fetchFromBangumi` 搜索词同样支持清理书名号/方括号后的回退查询。
  - 后台并发安全：`LibraryStore.trackMeta` + `writeMeta` 按条目对比快照基线，只把本次真正改动过的条目合并进磁盘最新 meta，不再用旧快照覆盖其他任务或手动修正刚写入的条目；Bangumi 匹配、AI 匹配/补全、修正匹配、rematch、目录迁移等路径均接入。`matchSplitShows` 在 AI 兜底前先落盘本次结果并读取磁盘最新 meta，避免把本轮 `fetchAllCovers` 已匹配的新番再次送 AI 或用 AI 结果覆盖自动匹配。
  - `bgmRequest` / `nextBgmRequest` 在令牌为空时不发送空的 `Authorization: Bearer ` 头，避免部分条目接口因空鉴权头返回 401。

## 环境

- Flutter 3.50.3 / Dart 3.14.3
- Visual Studio 2022 Build Tools（使用 C++ 的桌面开发：MSVC v143 + Windows SDK + CMake + Ninja）

## 开发时使用数据副本

默认数据根目录为 `<root>/data` 与 `<root>/covers`。开发/测试请显式指向副本，避免写真实数据：

```powershell
flutter run -d windows --dart-define=ANIME_LIBRARY_HOME=D:\anime-library-dev-home
```

也支持运行时环境变量 `ANIME_LIBRARY_HOME`（优先级高于 dart-define）。

发布布局：`<root>/app/番剧库.exe`，可执行文件位于 `app/` 时自动取上一级作为数据根目录，`data/`、`covers/` 零迁移沿用。
发布时把产物放入 `app/` 并命名为 `番剧库.exe`，即可直接以真实数据根目录启动；直接运行 `flutter/build/windows/x64/runner/Release/anime_library.exe` 时不会自动找到数据根目录（会以 Release 目录为根得到空库），仅适合配合 `ANIME_LIBRARY_HOME` 使用。

## 常用命令

```powershell
flutter analyze
flutter test
```

### 构建 Windows 版

工程路径含中文时，CMake 的 Visual Studio 生成器会在 `flutter_assemble` 自定义步骤里把
`PROJECT_DIR` 编码弄坏（报 “Unable to read file: ...锟斤拷...”）。构建前把上级目录映射到
一个纯 ASCII 盘符，再从该盘符下的 `flutter` 目录构建：

```powershell
subst W: "D:\anime-library"
cd W:\flutter
flutter build windows --release
```

或直接运行脚本（自动映射 `W:` 后构建）：`powershell -NoProfile -ExecutionPolicy Bypass -File tool\build_windows.ps1`。默认是公开构建（不注入本机凭据）；个人配置版加 `-Personal`（读取 gitignored 的 `config\s3_build.json`，内含 S3 与弹弹play账号，产物不可分发）。脚本构建后会扫描 `Release/data/app.so`：公开模式检出本机凭据会报错，个人模式确认弹弹play账号密码已注入。生成公开 Windows 安装包请用 `tool\build_installer.ps1`（先公开重建并校验，再调用 ISCC；`windows_installer.iss` 也会检查 Release 目录的 `.public_build_ok` 标记）。

其他注意点（已在代码里处理，改动时别破坏）：

- `flutter test` 与 `flutter build` 都会触发 `cnativeapi` 的 native assets 构建钩子，需要
  VS Build Tools 的 `cl.exe`（首次编译约 3–5 分钟，之后缓存）。
- CMake 目标名必须是 ASCII：`BINARY_NAME` 保持 `anime_library`，产物先叫 `anime_library.exe`；
  对外交付的 `番剧库.exe` 在打包到 `anime-library/app/` 时改名（窗口标题与图标已是「番剧库」）。
- `windows/runner/main.cpp` 保持纯 ASCII（窗口标题用 `\u756A\u5267\u5E93` 转义），否则
  MSVC 按系统代码页 936 读取源码会报 C4819/C2001。

### 构建 Android 版（APK）

环境：JDK 17+、Android SDK（platforms;android-36、build-tools;36.0.0、ndk;28.2.13676358）、Gradle 9.5.0 / AGP 9.3.1 / Kotlin 2.4.20。工程路径含中文，必须先映射 ASCII 盘符并从 `W:\flutter` 构建（`android/gradle.properties` 另设 `android.overridePathCheck=true` 兜底）。请先按本机安装位置设置 `ANDROID_HOME`、`JAVA_HOME`、`GRADLE_USER_HOME`，需要代理时自行设置 `http_proxy` / `https_proxy`（以及 Gradle 的 JVM 代理参数）。

```powershell
subst W: "D:\anime-library"
cd W:\flutter
$env:ANDROID_HOME = 'D:\android-sdk'
$env:ANDROID_SDK_ROOT = $env:ANDROID_HOME
$env:GRADLE_USER_HOME = 'D:\gradle-home'
$env:JAVA_HOME = 'C:\Program Files\Eclipse Adoptium\jdk-21'
flutter build apk --release --target-platform android-arm64
```

- 不要加 `--no-pub`：Flutter 只有执行 pub/平台工具链刷新时才会按 release 模式重写 `GeneratedPluginRegistrant.java`（过滤掉 `integration_test` 等 dev 依赖插件），否则 release 编译会报找不到 `IntegrationTestPlugin`。
- 也可运行脚本（自动映射 `W:`、检查 Android SDK/Java 环境；默认公开构建不注入凭据，个人配置版加 `-Personal` 读取 `config\s3_build.json`）：`powershell -NoProfile -ExecutionPolicy Bypass -File tool\build_android.ps1`（需先设置好 `ANDROID_HOME`、`JAVA_HOME` 与代理环境变量）。脚本构建后会解压扫描 APK 内 `libapp.so`：公开模式检出本机凭据会报错，个人模式确认弹弹play账号密码已注入。
- 产物：`build/app/outputs/flutter-apk/app-release.apk`（约 28MB，release 使用调试签名，自用可直接安装；`build/` 在 `.gitignore` 中）。包体优化配置在 `android/app/build.gradle.kts`：`defaultConfig.ndk.abiFilters` 仅保留 `arm64-v8a`（`media_kit_libs_android_video` 的 libmpv jar 虽自带 `arm64-v8a/armeabi-v7a/x86_64`，但不再打入另外两个 ABI），`packaging.jniLibs.useLegacyPackaging = true` 让 APK 内的 `.so` 以 deflate 压缩存储（清单 `extractNativeLibs=true`，安装时解压），实测体积从约 104MB 降到约 28MB。仅支持 64 位 ARM 真机；如需 x86_64 模拟器，临时调整 `abiFilters` 即可。
- 字体与资源优化：`assets/fonts/` 下的 `NotoSerifSC-Variable.ttf` 与 `LXGWWenKaiMono-Regular.ttf` 是常用字子集（ASCII + 常用标点 + GB2312 + JIS X 0208 + `lib/**/*.dart` 实际用字，约 1.1 万字符；衬线 25.1MB→8.8MB、文楷 19.4MB→5.7MB，保留可变字重轴与内部族名），完整原字体保存在 `assets/fonts/full/` 不参与打包；修改字符集后可运行 `python tool/subset_fonts.py` 重新生成（需 `fonttools`）。`pubspec.yaml` 的 `assets:` 仅显式列出 `assets/brand/app_icon.ico` 与 `assets/shaders/`，不再打包未使用的品牌 PNG。
- `config/s3_build.json` 是可选的本机构建注入文件（含 S3 凭据与弹弹play账号密码，已在 `.gitignore` 中排除，绝不提交或写入文档）；公开 Release 构建不传该参数，不包含任何 S3 凭据或弹弹play账号（`DANDANPLAY_ACCOUNT`/`DANDANPLAY_PASSWORD` 默认为空），手机端首次打开需在设置里手动填写 S3 配置与弹弹play账号。`tool/build_guard.ps1` 提供共享的凭据扫描校验。
- `media_kit_libs_android_video` 会在 Gradle 配置阶段从 GitHub 下载 libmpv Android 各 ABI 的 jar 到 `build/media_kit_libs_android_video/output`；`nativeapi_flutter`/`cnativeapi` 的 Android native assets 由 NDK clang 在 Gradle 内编译。
- 安装：把 APK 传到手机（或 `adb install -r ...`）后打开「番剧库」，首次进入「设置 → WebDAV 媒体源」填写局域网 WebDAV 地址，再回到首页点「重新扫描」或「扫描设置…」即可直接读取并扫描远程番剧目录（无需挂载本机存储）；S3 同步在「设置 → 多端同步（S3）」自行配置。
- 原生亮度/音量：`android/app/src/main/kotlin/com/animelibrary/anime_library/MainActivity.kt` 注册 `anime_library/device_controls` 通道（窗口亮度 `screenBrightness` 与 `AudioManager.STREAM_MUSIC` 系统音量），修改后需重新构建 APK（Gradle 自动编译 Kotlin）。APK 内仅含 `lib/arm64-v8a/*.so`，`libapp.so` 包含弹幕每行间距、控制遮罩、手机详情页 `detail-poster`、桌面中央播放键 `player-center-play-button`、同步清单 `covers-manifest.json`、元数据追踪 `metaBaselines`、选集遮罩/定位 `player-drawer-barrier`/`player-drawer-list`，以及 WebDAV 扫描/同步基线 `webdav_scan_source.dart`、`WebDavScanSource`、`resolveScanRoots`、`listScanSubdirs`、`sync-state.json` 标识。当前全量测试 310 项通过，`flutter analyze --no-pub` 无问题。

## 目录

### 与旧版 Node 的行为对照（parity）

`lib/data/` 是纯 Dart 数据层（不依赖 Flutter），迁移期间以旧版 `server.js` 为行为基准：

- `test/parity_functions_test.dart` — 通过 `tool/legacy_oracle.cjs` 在 Node 沙箱里调用旧版纯函数，与 Dart 逐项比对（集号/分类/片源/字幕组/相似度/季度等）。
- `test/parity_scan_test.dart` — 在临时目录树 + 临时数据目录上分别跑旧版与 Dart 扫描（deep/quick/smart、局部扫描、缺失根目录），比对 `/api/library` 响应与磁盘 `library.json`。
- `test/settings_service_test.dart` — 移植 `tests/portable.cjs` 场景（令牌脱敏、目录迁移保留 ID/关联/进度、备份、媒体文件不动），并通过 `tool/legacy_settings_oracle.cjs` 加载旧版 `config.js` 逐场景对照 view/validate/save 与磁盘结果。
- `tool/parity_check.dart library <homeDir> <oracleLibJson>` — 对真实数据副本做只读对照（例如 `D:\oracle-vm-lib.json`，由 `tool/oracle_fetch.cjs` 用旧版离线生成）。
- 真实数据副本对照（`test/library_repository_test.dart`）使用冻结的只读副本 `D:\oracle-vm-home`（dev-home 的数据 JSON + 生成 oracle 时的 mpv 进度快照，mpv 路径为副本内相对路径且不含令牌），与 `D:\oracle-vm-lib.json` 逐字段比较；本机不存在副本时自动跳过。重新生成方式：`node tool/oracle_fetch.cjs D:\oracle-vm-home D:\oracle-vm-lib.json`。这样本机 mpv-lazy 的实时看番进度变化不会影响对照结果。

测试全部离线运行，只用临时目录，不调用网络或 AI。

### Phase 3 测试（本地 mock，无真实网络/AI 费用）

- `test/ai_panel_test.dart` — 真实本地 `HttpServer` + `Backend` 复现 `tests/ai-panel.cjs` 场景（环境变量密钥、状态脱敏、保存热更新、密钥留空保留、校验 400、任务互斥 409、缓存复用、禁用拒绝、日志不含密钥）。
- `test/network_routing_test.dart` — 代理探测/自动切端口/30 秒缓存、Bangumi 原站走代理与镜像直连切换、无代理时搜索/详情直连 `api.bgmapi.com` 兜底并区分网络失败、鉴权头不落日志、封面镜像与 wsrv 兜底、AniList GraphQL、Next API 429 不撞镜像。
- `test/bangumi_match_test.dart` — 搜索/详情/封面写入 meta、弹弹play 兜底与 noresult（Bangumi 主机不可用时不写 noresult，确认网络搜索空才写）、AniList 条目、剧场版平台校验、`fixBaseSeasonShows`、`resolveSeriesByRelations`、`matchSplitShows`（AI 兜底读取磁盘最新 meta，不覆盖并发匹配）、`fetchAllCovers`（仅对待抓取条目请求与延迟、重扫重试 noresult、新增番剧只等自己）；拆分标题清洗（S1/S2、方括号、OVA/SP）与按季号选候选、候选缺季号时按关联条目+播出日期选季；`meta` 基线合并写入并发不覆盖；`/v0/episodes` 写入 meta 与失败降级、已有封面补拉 episodes、`backfillEpisodeTitles` 补全旧文库。
- `test/episode_titles_test.dart` — Bangumi 集标题规范化与翻页缓存、正片/多版本/OVA/OPED/PV 映射、`ep` 与 `sort` 差异、本地集号平移、共享条目按章节标题切片、纯 OVA 条目回退。
- `test/collections_test.dart` — v0/Next 拉取与分页重试、空数据保护与备份、推送（代理 v0 / 无代理 Next / 429 冷却）、`setBgmState`/`pushShowToBangumi`、批量任务（跳过/错误/取消）、`autoSyncBangumi`。
- `test/library_actions_test.dart` — 临时目录树验证 `fixMatch`（改名/移动/分类校验，迁移 `library.json` id 与路径、`meta.json` 主键（含 episodes）、`progress.json`/`durations.json` 路径键，并验证重扫后仍保持匹配）、`tidySeasons`（第一季/第二季整理、进度迁移、冲突跳过、延迟定向重扫）、`rematch`、`openFolder`。
- `test/ai_service_test.dart` — AiService 内置联网搜索：`chatJSONWeb` 声明 `deepseek_web_search`、去掉 `response_format`、解析带围栏 JSON、统计免费搜索次数且不加收独立接口费用；非 `deepseek-flash` 模型回退普通 JSON；网关 400 自动回退；`normalizeTitle` 联网缓存键与 `classifyEpisodes` 默认联网/可关闭验证。
- `test/ai_match_propose_test.dart` — AI 智能匹配候选生成（FakeTransport 模拟 AI 对话与 Bangumi 搜索）：只生成候选不写 meta、备选排序与过滤、无结果记入 skipped、AI 未启用拒绝、中途取消、进度回调；低把握时用内置 `deepseek_web_search` 联网核实（不调用独立收费搜索接口）、修正匹配「AI 联网搜索」返回候选与 AI 提示、`aiAssignShow` 写入 episodes。
- `test/ai_classify_show_test.dart` — 单部番剧 AI 歧义分类：预览待处理数量、只发送歧义文件（请求携带内置联网工具）、写分类缓存并富化为新分组、缓存命中后不重复调用、force 重判全部剧集、AI 未启用/条目不存在/请求失败处理。
- `test/episode_classify_test.dart` — 单集分类：无需启用 AI 的手动分类并落盘为 manual、仓库构建时强制生效、force 批量 AI 分类跳过手动分类、恢复自动判断、单集 AI 重新判断覆盖手动分类、低置信度不覆盖、未启用/找不到剧集/请求失败处理。
- 注：`test/library_repository_test.dart` 的真实数据副本对照显式关闭了 AI 缓存分类，与旧版 oracle 的生成条件（离线且 `AI_ENABLED=0`）一致。

### 扫描缓存与匹配保持测试

- `test/library_repository_test.dart` — 「扫描缓存策略」验证 quick 只读新增目录、smart 跳过信任期内缓存、deep 核对顶层并在子目录缓存过期后重新递归；「移动番剧目录后重扫」验证按文件夹名把匹配元数据（含拆分键）带到新 id。
- `test/parity_scan_test.dart` — 与旧版逐字节对照时把信任期设为 0，让每个目录真正重读以验证扫描规则本身等价。

### Phase 4 测试（界面与桌面体验）

- `test/helpers/app_harness.dart` — widget 测试夹具：临时数据根目录（4 部番、进度/元数据/收藏/设置/封面假文件）、`FakeMpv`（命名管道 IPC 假实现）、`FakeTransport`、`pumpTestApp`（真实 `App` + 覆盖 provider，默认 1600×1100 逻辑尺寸）、`disposeApp`（收尾定时器）。
- `test/format_filter_test.dart` — 进度/时间/角标/扫描文案格式化与筛选排序纯逻辑（分类/状态/追番/题材/季度/年份/月份、`LibraryFilterNotifier`）。
- `test/widget_smoke_test.dart` — 首页外壳与统计、设置页各分区（主题切换落盘、窗口行为、播放器与目录保存、令牌留空保留/移除、校验错误）、AI 扫描页（状态、配置保存、假密钥落盘且不回显）。
- `test/widget_library_test.dart` — 搜索、分类/状态筛选、更多筛选、排序、批量修改、空库/缺失目录/加载错误态、配色切换 Toast（不继承黄色下划线）、扫描设置对话框（模式、展开大量子目录可滚动不溢出、父子勾选、启动与偏好记忆、全部取消）、迷你播放条、快捷键（`Ctrl+K` / `?`）。
- `test/widget_detail_test.dart` — 详情页元数据/分组/折叠/实时进度、Bangumi 集标题主/副标题展示、单集分类面板（手动改分类并刷新分组、未启用 AI 时禁用 AI 按钮、AI 重新判断单集并刷新分组）、继续观看（复用已连接 MPV 并排好队列）、键盘 `↑↓`/`Enter`/`Esc`、修正匹配（自动搜索/应用迁移/失败/AI 联网搜索候选与说明/未启用 AI 提示/`Esc` 关闭）、更多菜单（含「AI 修正歧义分类…」确认 → 分类 → 结果弹窗 → 分组刷新，未启用 AI 时跳转配置）、找不到条目、弹幕预取。
- `test/widget_ai_match_test.dart` — AI 智能匹配面板：工具栏入口 → 分析 → 改选备选 → 勾选重命名 → 应用后目录改名、`library.json` id/路径、`meta.json` 主键与 episodes、`progress.json` 路径键均迁移；未启用 AI 时提示且按钮禁用、不发请求。
- 真实 mpv-lazy 验证脚本：`tool/real_mpv_check.dart`（临时数据副本 + 生成测试音频，验证外部 mpv IPC 与 `progress.json` 写入）。

### Phase 5 测试（内嵌播放器、画质档、弹幕）

- `test/helpers/fake_player_engine.dart` — `PlayerEngine` 假实现（记录 open/播放/暂停/seek/轨道/着色器/音量/倍速/属性 `setProperty`/截图/字幕配置与属性调用，可注入打开失败与轨道/位置/完成事件）与 `FakeDeviceControls`（模拟 Android 窗口亮度与系统媒体音量，可注入失败）。
- `test/sync_service_test.dart` / `test/webdav_media_test.dart` / `test/widget_mobile_test.dart` — 见上文「多端同步（S3）与 Android 手机端」。
- `test/player_phase5_test.dart` — 进度存储（续播条件、周期/退出合并写、done 粘滞、plays 递增）、着色器预设链与复制、弹幕服务（搜索→剧集匹配→评论解析排序、缓存命中、过期离线回退、无缓存失败、无结果降级、屏蔽词与正则屏蔽）、内嵌控制器（续播、完整同版本队列与上一集、自动连播与关闭连播、单集/列表循环、随机播放与历史回退、切集/停止 finalize、运行时切换画质、画面比例/缩放属性与换集重置、手机原生音量联动不写软件偏好、弹幕自动加载/禁用/失败降级、音轨/字幕/延迟/音量/静音/倍速/seek/截图、音量记忆（恢复 `playerVolume`、防抖写入、静音不覆盖记忆、`flushForExit` 立即落盘）、字幕样式偏好打开前与运行中同步引擎、打开失败）、`ui-prefs.json` 字幕/弹幕/播放器新字段默认值与持久化。
- `test/widget_player_test.dart` — 内嵌播放页完整交互（续播、控制层 hover 显隐与约 1.3 秒自动隐藏/移出立即隐藏、暂停/播放、下一集、倍速、音轨/字幕与延迟弹窗、画质档+计算着色器、截图、全屏、选集抽屉、收起）、手势（控制层隐藏时双击暂停/继续会唤出控制层中央播放键且不叠加独立 OSD、控制层可见时双击切换中心键图标、鼠标滚轮 ±5 调音量与音量 OSD 自动隐藏）、键盘快捷键（空格暂停、↑↓ 音量、短按 ←→ ±5 秒与 OSD、长按 → 临时 3× 变速并松开恢复且不触发跳转）、音量记忆（启动恢复上次音量、滚轮调节后持久化、重启应用后保持）、跳 OP（默认 90 秒、右键弹窗自定义并持久化）、章节（分段章节刻度、当前章节胶囊、章节列表精准跳转）与缓冲进度绘制、字幕设置（默认对齐 mpv-lazy、选字体/颜色、ASS 覆盖开关、自动加载方式、恢复默认、持久化）、迷你播放条（暂停/继续、上下集、展开、进度）、弹幕（自动加载、开关即时生效、类型/描边/海量/上下边距/每行间距（`danmaku-line-height`→`DanmakuOption.lineHeight`）/屏蔽词/正则设置保存与渲染参数及倍速换算、状态文案）、详情页预取弹幕并写入缓存。
- `integration_test/phase5_real_test.dart` — 真实 Windows 桌面端到端验证（需 `integration_test` 依赖，手动运行）：在临时 `ANIME_LIBRARY_HOME`（含「测试番剧」`EP01.mkv`/`EP02.mkv` 双字幕测试视频：ASS 特效字幕含 `\pos`/`\k` 卡拉 OK 与简/日两轨，及 `data/danmaku` 预置缓存）上，用真实 `media_kit/libmpv` + 真实窗口插件走完：打开播放页、真实播放与进度推进、音轨/字幕轨切换与字幕延迟、原生 libass 字幕属性（`sub-ass=yes`、随包字体与 `data/fonts` 复制、`sub-font-size=55`、`sub-color=#FFD766` 等）、Flutter 树无字幕 `Text`、`sub-text`/`sub-text-ass` 含特效标签、截图 PNG 解码后检测 ASS 特效绿色像素、字幕设置弹窗真实应用（字体/颜色/ASS 覆盖/恢复默认）、弹幕设置弹窗（特殊特效/海量弹幕）与叠加、mpv 截图落盘、画质档效率档应用与 `glsl-shaders` 校验及 2.5 秒采样 `frame-drop-count` ≤10 与播放推进、暂停/继续、选集抽屉切集、上一集、自动连播、全屏切换、迷你播放条（暂停/继续/上下集/展开）、退出前 `flushForExit` 与 `progress.json` 校验。运行方式（工程路径含中文，须从 `subst W:` 后的 W: 盘运行）：
  ```powershell
  subst W: "D:\anime-library"
  cd W:\flutter
  $env:ANIME_LIBRARY_HOME = 'C:\path\to\temp-home'
  $env:ANIME_P5_SHOTS = 'C:\path\to\shots'
  flutter test integration_test/phase5_real_test.dart -d windows
  ```
  该测试不会写真实数据根目录，也不产生真实 AI 费用。

## 目录

- `lib/core/` — 路径解析、格式化（时间/进度/文案）、`ui-prefs.json` 偏好存储
- `lib/data/` — 纯 Dart 数据层：`models/`、`matching/`（集号/分类/片源/标题匹配）、`progress/`（多源进度）、`library/pipeline.dart`（拆并流水线与接口响应）、`library/match_carry.dart`（扫描前后记录/迁移按文件夹名移动的匹配元数据）、`scanning/scanner.dart`（串行扫描 + 分层缓存复用 + 局部合并写库）、`settings/settings_service.dart`（设置校验/脱敏视图/目录迁移/备份）、`repository/library_repository.dart`（文库缓存、Isolate 构建、文件监听、扫描与后台任务调度）、`text/`（ICU 排序、JS 语义辅助）、`json_store.dart`（原子写/备份/日志）、`network/`（Dio 传输层、代理探测与主机路由）、`bangumi/`（匹配服务、收藏同步与 `episode_titles.dart` 每集标题映射/缓存）、`ai/`（配置/对话/缓存/用量、AI 任务与 `aiProposeMatches` 智能匹配候选）、`actions/`（修正匹配含身份迁移、按季整理、打开目录）、`player/`（外接 mpv-lazy：`mpv_pipe.dart` 命名管道 JSON IPC、`external_mpv_service.dart` 播放/复用/队列、`mpv_window.dart` 窗口显示与恢复、`danmaku_prefetch.dart` 弹幕预取；内嵌：`playback_progress.dart` 进度存储、`danmaku_service.dart` 弹弹play 兼容客户端与缓存）、`api/backend.dart`（进程内后端入口：AI 任务互斥、Bangumi、fix/tidy/rematch/openFolder、外部播放器）
- `lib/theme/` — Midnight Archive 2.0 设计系统（6 套强调色、字体、组件主题）
- `lib/services/` — `window_service.dart`（window_manager 原生 API + 托盘：自绘标题栏、最小尺寸、窗口位置记忆、关闭到托盘/退出、退出前回调）、`single_instance.dart`、`player/`（`player_engine.dart` 播放引擎抽象与 `MediaKitPlayerEngine`、`shader_assets.dart` Anime4K 着色器资产准备）
- `lib/state/` — Riverpod providers：`library_providers.dart`（设置服务/文库仓库/静默刷新）、`library_filter.dart`（搜索/筛选/排序/更多筛选状态）、`batch_provider.dart`（批量修改）、`scan_controller.dart`（扫描与进度）、`player_providers.dart`（外接 MPV 轮询、`playEpisodeFile` 内嵌/外接分派）、`embedded_player_provider.dart`（内嵌播放控制器/队列/进度/弹幕/着色器/轨道/截图与相关 providers）、`backend_providers.dart`、`toast_provider.dart`、`ui_prefs_provider.dart`、`search_focus.dart`、`startup.dart`
- `lib/ui/shell/` — 侧边导航、自绘标题栏、应用外壳（全局快捷键）、迷你播放条（内嵌优先）
- `lib/ui/pages/` — 番剧库首页、番剧详情、AI 扫描、设置、内嵌播放页 `player_page.dart`
- `lib/ui/widgets/` — 组件库（背景、按钮/开关/芯片/弹窗、Toast、封面与卡片、扫描设置对话框、修正匹配面板、AI 智能匹配面板 `ai_match_dialog.dart`、单部 AI 歧义分类面板 `ai_classify_dialog.dart`、单集分类面板 `episode_classify_dialog.dart`、播放器弹窗 `player_settings_dialogs.dart`（画质档/倍速 0.25×–4×/音轨与字幕/弹幕设置/手势与控制/播放器按钮/画面比例/画面缩放/屏幕方向/循环与随机/定时关闭）、快捷键帮助）
- `assets/` — 品牌图标（仅 `app_icon.ico` 打包）、Noto Serif SC 与霞鹜文楷等宽字幕字体的子集（完整原字体在 `assets/fonts/full/` 不打包）、Anime4K 着色器
- `tool/build_windows.ps1` — 通过 `subst` ASCII 盘符构建 Windows release（默认公开构建；`-Personal` 注入本机配置并校验注入；公开模式扫描产物无凭据）
- `tool/build_android.ps1` — Android arm64 release 构建（默认公开；`-Personal` 注入本机配置并校验 APK 内 `libapp.so`）
- `tool/build_installer.ps1` — 先生成并校验公开 Windows 产物，再调用 Inno Setup 6 生成安装包
- `tool/build_guard.ps1` — 构建脚本共享的本地凭据扫描/注入校验（只输出键名，不回显值）
- `tool/subset_fonts.py` — 从 `assets/fonts/full/` 完整字体生成随包子集（ASCII + 标点 + GB2312 + JIS X 0208 + 代码用字）
- `tool/legacy_oracle.cjs` / `tool/oracle_fetch.cjs` / `tool/parity_check.dart` — 对照测试工具（Node oracle 加载旧版 `server.js`；Dart 对照 CLI）
- `tool/real_mpv_check.dart` — 真实 mpv-lazy 外部播放 IPC / 进度写入验证脚本
