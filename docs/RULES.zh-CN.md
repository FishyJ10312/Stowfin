[English](RULES.en.md) · 简体中文

# 轻扫清理规则

轻扫只在文件**同时**满足位置和结构两项条件时才把它列为可清理，其余一律归为「需自行确认」或「待辨认」。这一页列出全部规则，源码在 [`Sources/Classification.swift`](../Sources/Classification.swift) 和 [`Sources/KnownCaches.swift`](../Sources/KnownCaches.swift)。

所有清理都只移到废纸篓，按批次记录，可在「清理记录」恢复。素材、照片、文档和项目在任何规则之前先被识别并保护，不会被推荐。

| 规则 | 位置 | 只匹配 | 分类 | 清理影响 | 官方说明 |
| --- | --- | --- | --- | --- | --- |
| 旧安装包 `old-installer` | 下载等扫描范围 | 文件名带版本号、且本机已装更高版本的 `.dmg` / `.pkg`，7 天未修改 | 推荐清理 | 需要回退旧版本时得重新下载 | — |
| pip `cache-pip` | `~/Library/Caches/pip` | `http-v2`、`http` 哈希文件与 `wheels/*.whl`，7 天未修改 | 推荐清理 | 下次安装重新下载或构建 | [pip](https://pip.pypa.io/en/stable/topics/caching/) |
| Homebrew `cache-homebrew` | `~/Library/Caches/Homebrew/downloads` | 以 64 位哈希开头的下载文件，7 天未修改 | 推荐清理 | 重新安装时重新下载 | [Homebrew](https://docs.brew.sh/Manpage#cleanup-options-formulacask-) |
| Go `cache-go-build` | `~/Library/Caches/go-build` | `xx/<64 位哈希>-a/-d`，7 天未修改 | 推荐清理 | 首次编译变慢 | [Go](https://pkg.go.dev/cmd/go#hdr-Build_and_test_caching) |
| Yarn 1 `cache-yarn` | `~/Library/Caches/Yarn/v*` | 以 `npm-` 开头的包目录，7 天未修改 | 推荐清理 | 下次安装重新下载 | [Yarn](https://classic.yarnpkg.com/en/docs/cli/cache) |
| CocoaPods `cache-cocoapods` | `~/Library/Caches/CocoaPods/Pods` | `Release`、`External`、`Specs` 缓存，7 天未修改 | 推荐清理 | 下次 `pod install` 重新下载 | [CocoaPods](https://guides.cocoapods.org/terminal/commands.html#pod_cache_clean) |
| npm `cache-npm` | `~/.npm/_cacache` | `content-v2` 与 `index-v5` 哈希结构 | 推荐清理 | 下次安装重新下载 | [npm](https://docs.npmjs.com/cli/commands/npm-cache) |
| Cargo `cache-cargo` | `~/.cargo/registry/cache` | `.crate` 压缩包 | 推荐清理 | 按需重新下载 | [Cargo](https://doc.rust-lang.org/cargo/guide/cargo-home.html) |
| Gradle `cache-gradle` | `~/.gradle/caches/modules-2/files-2.1` | 依赖文件，30 天未修改 | 推荐清理 | 首次构建重新下载 | [Gradle](https://docs.gradle.org/current/userguide/dependency_caching.html) |
| iOS 模拟器 `cache-simulator` | `~/Library/Developer/CoreSimulator/Caches` | `dyld` 共享缓存 | 可自行选择 | 首次启动模拟器变慢 | — |
| Xcode 中间文件 `cache-xcode-intermediates` | `~/Library/Developer/Xcode/DerivedData` | `*/Build/Intermediates.noindex` | 可自行选择 | 下次完整重新编译 | [Xcode](https://help.apple.com/xcode/mac/current/en.lproj/deva52afe8a4.html) |
| Chrome / Edge `cache-chrome` `cache-edge` | `~/Library/Caches` 下各配置文件 | 网页、代码与 GPU 缓存的哈希文件 | 可自行选择 | 网页资源重新下载；不碰 Cookie、密码、历史 | [Chrome](https://support.google.com/chrome/answer/2392709) |
| Firefox `cache-firefox` | `~/Library/Caches/Firefox` | `cache2/entries` 的 SHA-1 文件 | 可自行选择 | 网页内容重新下载 | [Firefox](https://firefox-source-docs.mozilla.org/networking/cache2/doc.html) |
| Slack / VS Code / Discord | 各自 `Application Support` 下的 `Cache`、`Code Cache`、`GPUCache`、`CachedData` | Chromium / Electron 缓存结构 | 可自行选择 | 应用下次启动重新生成 | — |
| Spotify `cache-spotify` | `~/Library/Caches/com.spotify.client/Data` | 在线播放缓存 | 可自行选择 | 再次播放时重新下载；不含离线歌曲 | — |
| Camera Raw `cache-camera-raw` | `~/Library/Caches/Adobe Camera Raw*` | `Cache_*.dat` | 可自行选择 | 首次打开照片变慢 | [Adobe](https://helpx.adobe.com/camera-raw/desktop/get-started/overview-and-setup/introduction-camera-raw.html) |
| 达芬奇缓存与代理 `resolve-*` | `Movies/CacheClip`、代理目录 | `.dvcc` 与代理视频 | 需自行确认 | 需要重新渲染或生成代理 | — |
| 旧日志 `old-log` | `~/Library/Logs` | 较旧的日志 | 可自行选择 | 排查问题时少了记录 | — |

**规则之外的一切都不推荐。** `~/Library/Caches` 中没有对应规则的文件归为「仅知道位于 Caches」；已知目录里结构不符的文件归为「不符合已核实的缓存结构」；压缩包、未识别的安装介质和其他文件归为「待辨认」。

**清理前还会再检查一遍：** 文件身份与扫描时一致、没有被其他进程打开、相关应用已退出（需要时会先让它正常退出，复核页会列出将退出的应用，也可以跳过这些文件）、相关的安装或编译任务没有在运行。

**只解释、不清理的占用：** 「我的 Mac」中的「系统数据与其他占用」和「工具 → 项目依赖」会列出本地快照、可清除空间、设备备份、Xcode、Docker 和长期未动项目的依赖目录，只说明在哪里处理，不会移动任何文件。

发现规则有误或想补充新规则，欢迎[提交 Issue](https://github.com/FishyJ10312/Stowfin/issues/new?template=bug_report.md)，请附上官方文档链接。
